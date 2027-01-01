.section .text,"ax",@progbits
// ============================================================
// net.S - Rede do Pi 3: Ethernet USB (LAN9514/SMSC95xx),
// Wi-Fi CYW43438 (SDIO, so deteccao/esqueleto) e Bluetooth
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

.equ NET_GPIO_BASE, 0x3F200000
.equ NET_MBOX_BASE, 0x3F00B880
.equ NET_EMMC_BASE, 0x3F300000
.equ NET_AUX_BASE,  0x3F215000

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

// net_gpio_fsel: w0=pino w1=codigo de funcao
net_gpio_fsel:
    ldr     x2, =NET_GPIO_BASE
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

// net_gpio_pull: w0=pino w1=modo (0 nenhum, 1 pull-down,
// 2 pull-up). Sequencia GPPUD/GPPUDCLK do datasheet.
net_gpio_pull:
    ldr     x2, =NET_GPIO_BASE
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
    ldr     x2, =NET_MBOX_BASE
    ldr     x3, =1000000
1:  ldr     w4, [x2, #0x18]         // STATUS
    tst     w4, #(1 << 31)          // FULL?
    b.eq    2f
    subs    x3, x3, #1
    b.ne    1b
    b       net_mbox_fail
2:  str     w1, [x2, #0x20]         // WRITE
    ldr     x3, =1000000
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
    ldr     w5, =0x80000000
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
    ldr     x2, =net_mbox_gpio_msg
    // reconstruir a mensagem (o firmware pode te-la alterado)
    mov     w3, #32
    str     w3, [x2]                // tamanho total
    str     wzr, [x2, #4]           // pedido
    ldr     w3, =0x00038041         // SET_GPIO_STATE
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
    ldr     x2, =net_mbox_mac_msg
    mov     w3, #32
    str     w3, [x2]
    str     wzr, [x2, #4]
    ldr     w3, =0x00010003         // GET_MAC_ADDRESS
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
    ldr     x2, =net_mbox_mac_msg
    add     x1, x2, #20             // MAC devolvido (6 bytes)
    ldr     x0, =net_mac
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
    ldr     x0, =net_dev_addr
    ldr     w0, [x0]
    ldr     x1, =net_dev_speed
    ldr     w1, [x1]
    ldr     x2, =net_dev_hub
    ldr     w2, [x2]
    ldr     x3, =net_dev_port
    ldr     w3, [x3]
    ldr     x4, =smsc_reg_buf
    mov     w5, #4
    mov     w6, #1                  // IN
    bl      usb_control
    cbnz    w0, 1f
    ldr     x0, =smsc_reg_buf
    ldr     w0, [x0]
    ldr     x1, =smsc_reg_val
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
    ldr     x2, =smsc_reg_buf
    str     w1, [x2]
    mov     w0, #0x40               // OUT | vendor | device
    mov     w1, #0xA0               // WRITE_REGISTER
    mov     w2, #0
    mov     w3, w19
    mov     w4, #4
    bl      make_setup
    ldr     x0, =net_dev_addr
    ldr     w0, [x0]
    ldr     x1, =net_dev_speed
    ldr     w1, [x1]
    ldr     x2, =net_dev_hub
    ldr     w2, [x2]
    ldr     x3, =net_dev_port
    ldr     w3, [x3]
    ldr     x4, =smsc_reg_buf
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
    ldr     x0, =smsc_reg_val
    ldr     w0, [x0]
    tst     w0, #1                  // BUSY limpo?
    b.eq    2f
    subs    w20, w20, #1
    b.ne    1b
    b       smsc_mii_fail
2:  mov     w0, #SMSC_MII_DATA
    bl      smsc_read_reg
    cbnz    w0, smsc_mii_fail
    ldr     x0, =smsc_reg_val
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
    ldr     x0, =smsc_reg_val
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
    ldr     x0, =smsc_reg_val
    ldr     w0, [x0]
    tst     w0, #(1 << 9)           // LOADED: ha EEPROM valida?
    b.eq    smsc_ee_fail
    mov     w0, #SMSC_E2P_CMD
    ldr     w1, =0x80000000
    orr     w1, w1, w19             // BUSY | READ | offset
    bl      smsc_write_reg
    cbnz    w0, smsc_ee_fail
    mov     w20, #200
1:  mov     w0, #SMSC_E2P_CMD
    bl      smsc_read_reg
    cbnz    w0, smsc_ee_fail
    ldr     x0, =smsc_reg_val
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
    ldr     x0, =smsc_reg_val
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
    ldr     x0, =net_ep_in
    ldr     w22, [x0]
    ldr     x0, =net_mps_in
    ldr     w4, [x0]
    ldr     x0, =net_rx_toggle
    ldr     w7, [x0]
    b       2f
1:  ldr     x0, =net_ep_out
    ldr     w22, [x0]
    ldr     x0, =net_mps_out
    ldr     w4, [x0]
    ldr     x0, =net_tx_toggle
    ldr     w7, [x0]
2:  ldr     x0, =net_bulk_mps
    str     w4, [x0]
    sub     sp, sp, #32
    ldr     x0, =net_dev_speed
    ldr     w0, [x0]
    str     w0, [sp]
    ldr     x0, =net_dev_hub
    ldr     w0, [x0]
    str     w0, [sp, #8]
    ldr     x0, =net_dev_port
    ldr     w0, [x0]
    str     w0, [sp, #16]
    ldr     x0, =net_dev_addr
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
    ldr     x0, =usb_xfer_done
    ldr     w0, [x0]
    ldr     x1, =net_bulk_done
    str     w0, [x1]
    // pacotes = done==0 ? 1 : ceil(done/mps)
    cbz     w0, 3f
    ldr     x1, =net_bulk_mps
    ldr     w1, [x1]
    add     w0, w0, w1
    sub     w0, w0, #1
    udiv    w0, w0, w1
    b       4f
3:  mov     w0, #1
4:  and     w0, w0, #1
    cbz     w0, 5f                  // numero par: toggle igual
    cbz     w19, 6f
    ldr     x0, =net_rx_toggle
    b       7f
6:  ldr     x0, =net_tx_toggle
7:  ldr     w1, [x0]
    eor     w1, w1, #1
    str     w1, [x0]
5:  mov     w0, #0
    b       net_bulk_ret
net_bulk_err:
    ldr     x0, =usb_xfer_hcint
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
    ldr     x0, =net_ep_in
    ldr     w20, [x0]
    orr     w20, w20, #0x80
    ldr     x0, =net_rx_toggle
    str     wzr, [x0]
    b       2f
1:  ldr     x0, =net_ep_out
    ldr     w20, [x0]
    ldr     x0, =net_tx_toggle
    str     wzr, [x0]
2:  mov     w0, #0x02               // OUT | standard | endpoint
    mov     w1, #1                  // CLEAR_FEATURE
    mov     w2, #0                  // ENDPOINT_HALT
    mov     w3, w20                 // wIndex = endereco do EP
    mov     w4, #0
    bl      make_setup
    ldr     x0, =net_dev_addr
    ldr     w0, [x0]
    ldr     x1, =net_dev_speed
    ldr     w1, [x1]
    ldr     x2, =net_dev_hub
    ldr     w2, [x2]
    ldr     x3, =net_dev_port
    ldr     w3, [x3]
    ldr     x4, =smsc_reg_buf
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
    ldr     x0, =usb_dev_count
    ldr     w1, [x0]
    ldr     x2, =usb_dev_table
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
    ldr     x7, =net_dev_addr
    str     w6, [x7]
    ldr     w6, [x5, #4]
    ldr     x7, =net_dev_speed
    str     w6, [x7]
    ldr     w6, [x5, #8]
    ldr     x7, =net_dev_hub
    str     w6, [x7]
    ldr     w6, [x5, #12]
    ldr     x7, =net_dev_port
    str     w6, [x7]
    ldr     w6, [x5, #20]
    ldr     x7, =net_dev_pid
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
    ldr     x1, =net_ep_in
    str     w0, [x1]
    mov     w0, #2
    ldr     x1, =net_ep_out
    str     w0, [x1]
    mov     w0, #512
    ldr     x1, =net_mps_in
    str     w0, [x1]
    ldr     x1, =net_mps_out
    str     w0, [x1]
    mov     w0, #1
    ldr     x1, =net_ep_fallback
    str     w0, [x1]
    // cabecalho do config descriptor
    ldr     x0, =net_dev_addr
    ldr     w0, [x0]
    ldr     x1, =net_dev_speed
    ldr     w1, [x1]
    ldr     x2, =net_dev_hub
    ldr     w2, [x2]
    ldr     x3, =net_dev_port
    ldr     w3, [x3]
    mov     w4, #(2 << 8)
    mov     w5, #9
    bl      usb_get_desc
    cbnz    w0, net_parse_done
    ldr     x0, =usb_desc_buf
    ldrh    w19, [x0, #2]           // wTotalLength
    cmp     w19, #256
    b.le    1f
    mov     w19, #256
1:  cmp     w19, #9
    b.lt    net_parse_done
    ldr     x0, =net_dev_addr
    ldr     w0, [x0]
    ldr     x1, =net_dev_speed
    ldr     w1, [x1]
    ldr     x2, =net_dev_hub
    ldr     w2, [x2]
    ldr     x3, =net_dev_port
    ldr     w3, [x3]
    mov     w4, #(2 << 8)
    mov     w5, w19
    bl      usb_get_desc
    cbnz    w0, net_parse_done
    ldr     x20, =usb_desc_buf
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
    ldr     x4, =net_ep_in
    str     w2, [x4]
    ldr     x4, =net_mps_in
    str     w3, [x4]
    orr     w22, w22, #1
    b       net_parse_next
net_parse_out:
    tst     w22, #2
    b.ne    net_parse_next
    and     w2, w2, #0xF
    ldr     x4, =net_ep_out
    str     w2, [x4]
    ldr     x4, =net_mps_out
    str     w3, [x4]
    orr     w22, w22, #2
net_parse_next:
    ldrb    w0, [x20, x21]
    add     w21, w21, w0
    b       net_parse_loop
net_parse_end:
    cmp     w22, #3
    b.ne    net_parse_done
    ldr     x0, =net_ep_fallback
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
    ldr     x0, =net_mac
    bl      net_mac_valid
    cbnz    w0, net_mac_done
net_mac_regs:
    mov     w0, #SMSC_ADDRL
    bl      smsc_read_reg
    cbnz    w0, net_mac_eeprom
    ldr     x0, =smsc_reg_val
    ldr     w19, [x0]               // ADDRL: mac[3..0]
    mov     w0, #SMSC_ADDRH
    bl      smsc_read_reg
    cbnz    w0, net_mac_eeprom
    ldr     x0, =smsc_reg_val
    ldr     w20, [x0]               // ADDRH: mac[5..4] nos bits baixos
    ldr     x0, =net_mac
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
    ldr     x1, =net_mac
    strb    w0, [x1, x19]
    add     w19, w19, #1
    cmp     w19, #6
    b.lt    1b
    ldr     x0, =net_mac
    bl      net_mac_valid
    cbnz    w0, net_mac_done
net_mac_fallback:
    ldr     x0, =net_mac_fallback_bytes
    ldr     x1, =net_mac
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
    ldr     x0, =usb_ready
    ldr     w0, [x0]
    cbnz    w0, 1f
    bl      cmd_usb                 // inicializa DWC2+hub+HID
    ldr     x0, =usb_ready
    ldr     w0, [x0]
    cbz     w0, net_init_nodev
1:  bl      net_find_device
    cbnz    w0, net_init_nodev
    bl      net_parse_endpoints
    // SET_CONFIGURATION 1: repoe toggles bulk a DATA0
    ldr     x0, =net_dev_addr
    ldr     w0, [x0]
    ldr     x1, =net_dev_speed
    ldr     w1, [x1]
    ldr     x2, =net_dev_hub
    ldr     w2, [x2]
    ldr     x3, =net_dev_port
    ldr     w3, [x3]
    mov     w4, #9                  // SET_CONFIGURATION
    mov     w5, #1
    mov     w6, #0
    bl      usb_std_req
    cbnz    w0, net_init_regerr
    ldr     x0, =net_rx_toggle
    str     wzr, [x0]
    ldr     x0, =net_tx_toggle
    str     wzr, [x0]
    // ID_REV: confirmar que responde e guardar chip id
    mov     w0, #SMSC_ID_REV
    bl      smsc_read_reg
    cbnz    w0, net_init_regerr
    ldr     x0, =smsc_reg_val
    ldr     w0, [x0]
    lsr     w0, w0, #16
    ldr     x1, =net_chip_id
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
    ldr     x0, =smsc_reg_val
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
    ldr     x0, =smsc_reg_val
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
    ldr     w1, =SMSC_LED_ALL
    bl      smsc_write_reg
    mov     w0, #SMSC_GPIO_CFG      // ler (sem alterar: nao ha
    bl      smsc_read_reg            // GPIOs nossos neste chip)
    mov     w0, #SMSC_AFC_CFG
    ldr     w1, =SMSC_AFC_DEFAULT
    bl      smsc_write_reg
    mov     w0, #SMSC_HW_CFG
    bl      smsc_read_reg
    cbnz    w0, net_init_regerr
    ldr     x0, =smsc_reg_val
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
    ldr     w1, =0xFFFFFFFF
    bl      smsc_write_reg           // limpar estado interrupt
    // MAC
    bl      net_obtain_mac
    ldr     x0, =net_mac
    ldr     w1, [x0]                // mac[0..3] little-endian
    mov     w0, #SMSC_ADDRL
    bl      smsc_write_reg
    cbnz    w0, net_init_regerr
    ldr     x0, =net_mac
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
    ldr     w1, =0xFFFF0002         // FCPT=0xFFFF | FCEN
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
    // Estado IP/DHCP
    ldr     x0, =net_ready
    str     wzr, [x0]
    ldr     x0, =net_ip
    str     wzr, [x0]
    ldr     x0, =net_mask
    str     wzr, [x0]
    ldr     x0, =net_gw
    str     wzr, [x0]
    ldr     x0, =net_dns
    str     wzr, [x0]
    ldr     x0, =net_link
    str     wzr, [x0]
    // xid DHCP derivado do MAC + tempo (unico o suficiente)
    bl      net_now_ms
    ldr     x1, =net_mac
    ldr     w1, [x1]
    eor     w0, w0, w1
    ldr     x1, =net_dhcp_xid
    str     w0, [x1]
    mov     w0, #1                  // estado: discover
    ldr     x1, =net_dhcp_state
    str     w0, [x1]
    ldr     x0, =net_dhcp_retries
    str     wzr, [x0]
    ldr     x0, =net_dhcp_deadline
    str     xzr, [x0]               // enviar assim que houver link
    ldr     x0, =net_next_link_check
    str     xzr, [x0]
    bl      net_update_link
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
    ldr     x0, =net_dev_addr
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
1:  ldr     x0, =net_speed
    str     w1, [x0]
    ldr     x0, =net_duplex
    str     w20, [x0]
    // MAC_CR FDPX conforme duplex negociado
    mov     w0, #SMSC_MAC_CR
    bl      smsc_read_reg
    cbnz    w0, 4f
    ldr     x0, =smsc_reg_val
    ldr     w1, [x0]
    cbz     w20, 5f
    ldr     w2, =SMSC_MAC_CR_FDPX
    orr     w1, w1, w2
    b       6f
5:  ldr     w2, =SMSC_MAC_CR_FDPX
    bic     w1, w1, w2
6:  mov     w0, #SMSC_MAC_CR
    bl      smsc_write_reg
4:  ldr     x0, =net_link
    ldr     w1, [x0]
    mov     w2, #1
    str     w2, [x0]
    cbnz    w1, 7f                  // ja estava up
    ldr     x0, =net_ready
    ldr     w0, [x0]
    cbnz    w0, 7f
    ldr     x0, =net_dhcp_deadline
    str     xzr, [x0]               // DHCP ja no proximo poll
7:  mov     w0, #1
    b       net_link_ret
net_link_down:
    ldr     x0, =net_link
    str     wzr, [x0]
    ldr     x0, =net_speed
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
net_send_frame:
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
1:  ldr     x21, =net_tx_buf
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
    ldr     x1, =net_mps_out
    ldr     w1, [x1]
    udiv    w2, w0, w1
    msub    w2, w2, w1, w0          // resto
    cbnz    w2, 2f
    mov     w0, #0
    mov     x1, x21
    mov     w2, #0
    bl      net_bulk_xfer
    cbnz    w0, net_send_err
2:  ldr     x0, =net_tx_count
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
    ldr     x19, =net_frame_buf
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
    ldr     x1, =net_mac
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
    ldr     x0, =net_dhcp_xid
    ldr     w0, [x0]
    str     w0, [x19, #46]          // xid (ordem interna nossa)
    mov     w0, #0x80
    strb    w0, [x19, #52]          // flags: broadcast
    add     x0, x19, #70            // chaddr
    ldr     x1, =net_mac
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
    ldr     x1, =net_dhcp_offered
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
    ldr     x1, =net_dhcp_server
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
    ldr     x1, =net_mac
    mov     x2, #6
    bl      net_memcpy
    add     w20, w20, #6
    mov     w0, #55                 // parametros pedidos
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #4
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
    ldr     x19, =net_frame_buf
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
    ldr     x1, =net_mac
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
    ldr     x1, =net_mac
    mov     x2, #6
    bl      net_memcpy
    add     x0, x19, #28
    ldr     x1, =net_ip
    mov     x2, #4
    bl      net_memcpy
    add     x0, x19, #32
    ldr     x1, =net_mac
    mov     x2, #6
    bl      net_memcpy
    add     x0, x19, #38
    ldr     x1, =net_ip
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
1:  ldr     x0, =net_ip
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
    ldr     x1, =net_ip
    mov     x2, #4
    bl      net_mem_eq
    cbz     w0, net_disp_ret
    // construir reply em net_frame_buf a partir do pedido
    ldr     x21, =net_frame_buf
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
    ldr     x1, =net_mac
    mov     x2, #6
    bl      net_memcpy
    mov     w0, #2
    strb    w0, [x21, #21]          // oper=reply
    add     x0, x21, #22
    ldr     x1, =net_mac
    mov     x2, #6
    bl      net_memcpy
    add     x0, x21, #28
    ldr     x1, =net_ip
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
    ldr     x0, =net_ip
    ldr     w0, [x0]
    cbz     w0, net_disp_ret
    add     x0, x19, #30            // dst IP
    ldr     x1, =net_ip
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
    ldr     x21, =net_frame_buf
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
    ldr     x1, =net_mac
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
    ldr     x0, =dns_pending
    ldr     w0, [x0]
    cbz     w0, net_disp_ret
    ldr     w0, [sp, #44]
    ldr     x1, =dns_local_port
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
    ldr     x1, =net_dhcp_xid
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
    ldr     x1, =net_dhcp_offered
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
    ldr     x1, =net_dhcp_server
    str     w0, [x1]
    b       9f
3:  cmp     w1, #1
    b.ne    4f
    ldr     x1, =net_dhcp_mask
    str     w0, [x1]
    b       9f
4:  cmp     w1, #3
    b.ne    5f
    ldr     x1, =net_dhcp_gw
    str     w0, [x1]
    b       9f
5:  cmp     w1, #6
    b.ne    6f
    ldr     x1, =net_dhcp_dns
    str     w0, [x1]
    b       9f
6:  cmp     w1, #51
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
    ldr     x1, =net_dhcp_lease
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
    ldr     x1, =net_dhcp_state
    str     w0, [x1]
    ldr     x0, =net_dhcp_deadline
    str     xzr, [x0]
    b       net_dhcp_parse_ret
net_dhcp_offer:
    ldr     x0, =net_dhcp_state
    ldr     w0, [x0]
    cmp     w0, #1
    b.ne    net_dhcp_parse_ret      // offer fora de tempo
    mov     w0, #2                  // -> request ja no proximo poll
    ldr     x1, =net_dhcp_state
    str     w0, [x1]
    ldr     x0, =net_dhcp_retries
    str     wzr, [x0]
    ldr     x0, =net_dhcp_deadline
    str     xzr, [x0]
    b       net_dhcp_parse_ret
net_dhcp_ack:
    ldr     x0, =net_dhcp_state
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    net_dhcp_parse_ret
    ldr     x0, =net_dhcp_offered
    ldr     w0, [x0]
    cbz     w0, net_dhcp_parse_ret
    ldr     x1, =net_ip
    str     w0, [x1]
    ldr     x0, =net_dhcp_mask
    ldr     w0, [x0]
    ldr     x1, =net_mask
    str     w0, [x1]
    ldr     x0, =net_dhcp_gw
    ldr     w0, [x0]
    ldr     x1, =net_gw
    str     w0, [x1]
    ldr     x0, =net_dhcp_dns
    ldr     w0, [x0]
    ldr     x1, =net_dns
    str     w0, [x1]
    mov     w0, #3
    ldr     x1, =net_dhcp_state
    str     w0, [x1]
    mov     w0, #1
    ldr     x1, =net_ready
    str     w0, [x1]
    bl      dns_cache_clear         // rede nova: cache DNS antiga fora
    ldr     x0, =msg_net_dhcp_ok
    bl      print_string
    ldr     x0, =net_ip
    bl      net_print_ip
    ldr     x0, =msg_net_dhcp_gw
    bl      print_string
    ldr     x0, =net_gw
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
    ldr     x0, =net_dev_addr
    ldr     w0, [x0]
    cbz     w0, net_poll_ret
    bl      net_now_ms
    mov     x20, x0                 // agora (ms)
    ldr     x0, =net_next_link_check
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
    ldr     x1, =net_rx_buf
    mov     w2, #2048
    bl      net_bulk_xfer
    cbnz    w0, net_poll_dhcp       // NAK/erro: nada (mais) p/ ler
    ldr     x0, =net_bulk_done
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
    ldr     x2, =net_rx_buf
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
    ldr     x0, =net_rx_count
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
    ldr     x0, =net_link
    ldr     w0, [x0]
    cbz     w0, net_poll_ret
    ldr     x0, =net_dhcp_state
    ldr     w21, [x0]
    cmp     w21, #1
    b.eq    1f
    cmp     w21, #2
    b.ne    net_poll_ret
1:  bl      net_now_ms
    mov     x20, x0
    ldr     x0, =net_dhcp_deadline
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
    ldr     x0, =net_dhcp_retries
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    sub     w1, w1, #1
    cmp     w1, #3
    b.le    4f
    mov     w1, #3
4:  mov     x2, #2000
    lsl     x2, x2, x1
    ldr     x3, =10000
    cmp     x2, x3
    b.le    5f
    mov     x2, #10000
5:  add     x2, x20, x2
    ldr     x0, =net_dhcp_deadline
    str     x2, [x0]
net_poll_ret:
    bl      tcp_tick                  // retransmissoes TCP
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
    ldr     x0, =net_dev_addr
    ldr     w0, [x0]
    cbz     w0, net_status_none
    ldr     x0, =msg_net_status1
    bl      print_string
    ldr     x0, =net_dev_pid
    ldr     w0, [x0]
    bl      net_print_hex16
    ldr     x0, =msg_net_status_addr
    bl      print_string
    ldr     x0, =net_dev_addr
    ldr     w0, [x0]
    bl      print_dec
    ldr     x0, =msg_net_status_ep
    bl      print_string
    ldr     x0, =net_ep_in
    ldr     w0, [x0]
    bl      print_dec
    ldr     x0, =msg_net_status_ep2
    bl      print_string
    ldr     x0, =net_ep_out
    ldr     w0, [x0]
    bl      print_dec
    ldr     x0, =net_ep_fallback
    ldr     w0, [x0]
    cbz     w0, 1f
    ldr     x0, =msg_net_status_fallback
    bl      print_string
1:  mov     w0, #'\n'
    bl      putc
    ldr     x0, =msg_net_mac
    bl      print_string
    ldr     x0, =net_mac
    bl      net_print_mac
    mov     w0, #'\n'
    bl      putc
    ldr     x0, =msg_net_link
    bl      print_string
    ldr     x0, =net_link
    ldr     w0, [x0]
    cbz     w0, net_status_linkdown
    ldr     x0, =msg_net_linkup
    bl      print_string
    ldr     x0, =net_speed
    ldr     w0, [x0]
    bl      print_dec
    ldr     x0, =msg_net_mbps
    bl      print_string
    ldr     x0, =net_duplex
    ldr     w0, [x0]
    cbz     w0, 2f
    ldr     x0, =msg_net_full
    bl      print_string
    b       3f
2:  ldr     x0, =msg_net_half
    bl      print_string
3:  mov     w0, #'\n'
    bl      putc
    b       net_status_ip
net_status_linkdown:
    ldr     x0, =msg_net_linkdown
    bl      print_string
net_status_ip:
    ldr     x0, =msg_net_ip
    bl      print_string
    ldr     x0, =net_ready
    ldr     w0, [x0]
    cbz     w0, net_status_noip
    ldr     x0, =net_ip
    bl      net_print_ip
    ldr     x0, =msg_net_mask
    bl      print_string
    ldr     x0, =net_mask
    bl      net_print_ip
    ldr     x0, =msg_net_gw
    bl      print_string
    ldr     x0, =net_gw
    bl      net_print_ip
    ldr     x0, =msg_net_dns
    bl      print_string
    ldr     x0, =net_dns
    bl      net_print_ip
    mov     w0, #'\n'
    bl      putc
    b       net_status_counters
net_status_noip:
    ldr     x0, =msg_net_noip
    bl      print_string
    ldr     x0, =net_dhcp_state
    ldr     w0, [x0]
    bl      print_dec
    ldr     x0, =msg_net_noip2
    bl      print_string
net_status_counters:
    ldr     x0, =msg_net_counters
    bl      print_string
    ldr     x0, =net_rx_count
    ldr     w0, [x0]
    bl      print_dec
    ldr     x0, =msg_net_tx
    bl      print_string
    ldr     x0, =net_tx_count
    ldr     w0, [x0]
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    b       net_status_ret
net_status_none:
    ldr     x0, =msg_net_none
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
    ldr     x0, =net_ready
    ldr     w0, [x0]
    cbnz    w0, cmd_net_status
    ldr     x0, =msg_net_start
    bl      print_string
    bl      net_init
    cmp     w0, #1
    b.eq    cmd_net_nodev
    cmp     w0, #2
    b.eq    cmd_net_regerr
    bl      net_now_ms
    ldr     x1, =20000
    add     x19, x0, x1             // prazo
cmd_net_loop:
    bl      net_poll
    ldr     x0, =net_ready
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
    ldr     x0, =msg_net_timeout
    bl      print_string
cmd_net_status:
    bl      net_poll
    bl      net_status_print
    b       cmd_net_ret
cmd_net_nodev:
    ldr     x0, =msg_net_nodev
    bl      print_string
    b       cmd_net_ret
cmd_net_regerr:
    ldr     x0, =msg_net_regerr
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

// ---------- cache ARP ----------
// arp_learn: x0=ip x1=mac
arp_learn:
    ldr     w2, [x0]                  // ip 0.0.0.0 nao aprende
    cbz     w2, 9f
    ldr     x2, =arp_cache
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
    ldr     x3, =arp_victim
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
    ldr     x1, =arp_cache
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
    ldr     x19, =net_frame_buf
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
    ldr     x1, =net_mac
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
    ldr     x1, =net_mac
    mov     x2, #6
    bl      net_memcpy
    add     x0, x19, #28
    ldr     x1, =net_ip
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
    ldr     x1, =net_mask
    ldr     w1, [x1]
    cbz     w1, 9f                    // sem mascara: direto
    ldr     w2, [x0]
    and     w2, w2, w1
    ldr     x3, =net_ip
    ldr     w3, [x3]
    and     w3, w3, w1
    cmp     w2, w3
    b.eq    9f                        // mesma rede
    ldr     x1, =net_gw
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
    ldr     x0, =ipv4_dst_tmp         // guardar dst (x19 muda)
    mov     x1, x19
    mov     x2, #4
    bl      net_memcpy
    ldr     x0, =net_ready
    ldr     w0, [x0]
    cbz     w0, ipv4_err
    mov     x0, x19
    bl      net_next_hop
    bl      arp_lookup                // x0=hop -> mac ou 0
    cbz     x0, ipv4_arp
    // guardar MAC destino na pilha (cache pode mudar? nao aqui)
    str     x0, [sp, #40]
    ldr     x19, =tcp_frame_buf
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
    ldr     x1, =net_mac
    mov     x2, #6
    bl      net_memcpy
    mov     w0, #0x08
    strb    w0, [x19, #12]            // ethertype IPv4
    mov     w0, #0x45
    strb    w0, [x19, #14]            // versao/IHL
    add     w1, w22, #20
    add     x0, x19, #16
    bl      net_store_be16            // comprimento total
    ldr     x0, =net_ip_id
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
    ldr     x1, =net_ip
    mov     x2, #4
    bl      net_memcpy                // IP origem
    // IP destino guardado a entrada
    add     x0, x19, #30
    ldr     x1, =ipv4_dst_tmp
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
    ldr     x0, =ipv4_dst_tmp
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
    ldr     x1, =net_ip
    mov     x2, #4
    bl      net_memcpy
    add     x0, sp, #20
    ldr     x1, =tcp_remote_ip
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
1:  ldr     x0, =tcp_seg_buf
    mov     w1, #0
    mov     x2, #24
    bl      net_memset                // cabecalho a zero
    ldr     x0, =tcp_seg_buf
    ldr     x1, =tcp_local_port
    ldr     w1, [x1]
    bl      net_store_be16            // porta origem
    ldr     x0, =tcp_seg_buf
    add     x0, x0, #2
    ldr     x1, =tcp_remote_port
    ldr     w1, [x1]
    bl      net_store_be16            // porta destino
    ldr     x0, =tcp_seg_buf
    rev     w1, w22
    str     w1, [x0, #4]              // seq big-endian
    ldr     x1, =tcp_rcv_nxt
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
    ldr     x1, =tcp_rx_count
    ldr     w1, [x1]
    mov     w2, #TCP_RX_SIZE
    sub     w1, w2, w1                // janela anunciada
    add     x0, x0, #14
    bl      net_store_be16
    // opcao MSS no SYN
    tst     w19, #TCP_F_SYN
    b.eq    3f
    ldr     x0, =tcp_seg_buf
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
    ldr     x0, =tcp_seg_buf
    add     x0, x0, w2, uxtw
    mov     x1, x20
    mov     w2, w21
    bl      net_memcpy
5:  ldr     w2, [sp, #40]
    add     w2, w2, w21               // len total segmento
    str     w2, [sp, #40]
    ldr     x0, =tcp_seg_buf
    mov     w1, w2
    bl      tcp_csum
    mov     w1, w0
    ldr     x0, =tcp_seg_buf
    add     x0, x0, #16
    bl      net_store_csum
    ldr     x0, =tcp_remote_ip
    mov     w1, #6
    ldr     x2, =tcp_seg_buf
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
    ldr     x3, =tcp_snd_nxt
    ldr     w3, [x3]
    bl      tcp_send_segment
    ldp     x29, x30, [sp], #16
    ret

// tcp_arm_rto: prazo de retransmissao = agora + tcp_rto_ms
tcp_arm_rto:
    stp     x29, x30, [sp, #-16]!
    bl      net_now_ms
    ldr     x1, =tcp_rto_ms
    ldr     w1, [x1]
    add     x0, x0, x1
    ldr     x1, =tcp_rto_deadline
    str     x0, [x1]
    ldp     x29, x30, [sp], #16
    ret

// tcp_try_send: envia o que a janela do par permitir e o
// FIN pendente quando o TX drenar. Sem bloquear.
tcp_try_send:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =tcp_state
    ldr     w0, [x0]
    cmp     w0, #TCP_ESTAB
    b.ne    try_ret
try_loop:
    ldr     x0, =tcp_tx_len
    ldr     w19, [x0]                 // bytes no buffer
    ldr     x0, =tcp_tx_sent
    ldr     w20, [x0]                 // ja enviados (sem ACK)
    cmp     w20, w19
    b.ge    try_fin
    ldr     x0, =tcp_peer_win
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
    ldr     x1, =tcp_tx_buf
    add     x1, x1, w20, uxtw
    ldr     x3, =tcp_snd_una
    ldr     w3, [x3]
    add     w3, w3, w20               // seq
    bl      tcp_send_segment
    cbnz    w0, try_ret               // sem MAC/erro: tick repete
    ldr     w1, [sp, #24]
    ldr     x0, =tcp_tx_sent
    ldr     w2, [x0]
    cbz     w2, 3f
    b       4f
3:  // primeiro byte sem ACK: armar RTO
    str     w1, [sp, #24]
    bl      tcp_arm_rto
    ldr     w1, [sp, #24]
4:  ldr     x0, =tcp_tx_sent
    ldr     w2, [x0]
    add     w2, w2, w1
    str     w2, [x0]
    ldr     x0, =tcp_snd_nxt
    ldr     w2, [x0]
    add     w2, w2, w1
    str     w2, [x0]
    b       try_loop
try_fin:
    ldr     x0, =tcp_fin_pending
    ldr     w0, [x0]
    cbz     w0, try_ret
    ldr     x0, =tcp_tx_len
    ldr     w0, [x0]
    cbnz    w0, try_ret               // esperar ACK de tudo
    ldr     x0, =tcp_fin_sent
    ldr     w0, [x0]
    cbnz    w0, try_ret
    mov     w0, #(TCP_F_FIN | TCP_F_ACK)
    mov     x1, #0
    mov     w2, #0
    ldr     x3, =tcp_snd_nxt
    ldr     w3, [x3]
    bl      tcp_send_segment
    cbnz    w0, try_ret
    ldr     x0, =tcp_fin_sent
    mov     w1, #1
    str     w1, [x0]
    ldr     x0, =tcp_snd_nxt
    ldr     w1, [x0]
    add     w1, w1, #1                // FIN ocupa 1 seq
    str     w1, [x0]
    ldr     x0, =tcp_state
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
    ldr     x0, =tcp_state
    ldr     w0, [x0]
    cbnz    w0, conn_busy
    ldr     x0, =net_ready
    ldr     w0, [x0]
    cbz     w0, conn_noip
    ldr     w0, [x19]
    cbz     w0, conn_badip
    cbz     w20, conn_badip
    // guardar destino
    ldr     x0, =tcp_remote_ip
    mov     x1, x19
    mov     x2, #4
    bl      net_memcpy
    ldr     x0, =tcp_remote_port
    str     w20, [x0]
    // porta local efemera rotativa
    ldr     x0, =tcp_next_port
    ldr     w1, [x0]
    add     w2, w1, #1
    ldr     w3, =61000
    cmp     w2, w3
    b.lt    1f
    mov     w2, #49152
1:  str     w2, [x0]
    ldr     x0, =tcp_local_port
    str     w1, [x0]
    // ISS do contador (nao previsivel o suficiente p/ LAN)
    mrs     x0, cntpct_el0
    lsr     x0, x0, #4
    ldr     x1, =tcp_iss
    str     w0, [x1]
    add     w2, w0, #1
    ldr     x1, =tcp_snd_una
    str     w0, [x1]                  // una=ISS (SYN por confirmar)
    ldr     x1, =tcp_snd_nxt
    str     w2, [x1]                  // nxt=ISS+1
    ldr     x1, =tcp_rcv_nxt
    str     wzr, [x1]
    ldr     x1, =tcp_tx_len
    str     wzr, [x1]
    ldr     x1, =tcp_tx_sent
    str     wzr, [x1]
    ldr     x1, =tcp_rx_head
    str     wzr, [x1]
    ldr     x1, =tcp_rx_tail
    str     wzr, [x1]
    ldr     x1, =tcp_rx_count
    str     wzr, [x1]
    ldr     x1, =tcp_eof
    str     wzr, [x1]
    ldr     x1, =tcp_err
    str     wzr, [x1]
    ldr     x1, =tcp_fin_pending
    str     wzr, [x1]
    ldr     x1, =tcp_fin_sent
    str     wzr, [x1]
    ldr     x1, =tcp_fin_acked
    str     wzr, [x1]
    ldr     x1, =tcp_retries
    str     wzr, [x1]
    ldr     x1, =tcp_rto_ms
    mov     w2, #1000
    str     w2, [x1]
    ldr     x1, =tcp_peer_win
    mov     w2, #TCP_MSS
    str     w2, [x1]
    ldr     x0, =tcp_state
    mov     w1, #TCP_SYN_SENT
    str     w1, [x0]
    // enviar SYN ja (se sem MAC, fica ARP pedido e o tick repete)
    mov     w0, #TCP_F_SYN
    mov     x1, #0
    mov     w2, #0
    ldr     x3, =tcp_iss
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
    ldr     x0, =tcp_state
    ldr     w0, [x0]
    cmp     w0, #TCP_ESTAB
    b.ne    send_none
    ldr     x0, =tcp_fin_pending
    ldr     w0, [x0]
    cbnz    w0, send_none
    ldr     x0, =tcp_tx_len
    ldr     w0, [x0]
    mov     w1, #TCP_TX_SIZE
    sub     w1, w1, w0                // espaco livre
    cmp     w20, w1
    b.le    1f
    mov     w20, w1
1:  cmp     w20, #0
    b.le    send_none
    ldr     x0, =tcp_tx_buf
    ldr     x1, =tcp_tx_len
    ldr     w1, [x1]
    add     x0, x0, w1, uxtw
    mov     x1, x19
    mov     w2, w20
    bl      net_memcpy
    ldr     x0, =tcp_tx_len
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
    ldr     x0, =tcp_rx_count
    ldr     w0, [x0]
    cmp     w20, w0
    b.le    1f
    mov     w20, w0
1:  cmp     w20, #0
    b.le    recv_none
    mov     w2, #0                    // i
2:  cmp     w2, w20
    b.ge    3f
    ldr     x0, =tcp_rx_tail
    ldr     w3, [x0]
    ldr     x1, =tcp_rx_buf
    ldrb    w4, [x1, x3]
    strb    w4, [x19, x2]
    add     w3, w3, #1
    and     w3, w3, #(TCP_RX_SIZE - 1)
    str     w3, [x0]
    add     w2, w2, #1
    b       2b
3:  ldr     x0, =tcp_rx_count
    ldr     w1, [x0]
    sub     w1, w1, w20
    str     w1, [x0]
    // janela reabriu bastante: avisar o par
    cmp     w20, #1024
    b.lt    4f
    ldr     x0, =tcp_state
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
    ldr     x0, =tcp_state
    ldr     w0, [x0]
    cmp     w0, #TCP_ESTAB
    b.eq    1f
    cmp     w0, #TCP_SYN_SENT
    b.ne    2f
    ldr     x0, =tcp_state            // desistir de ligar
    str     wzr, [x0]
    b       2f
1:  ldr     x0, =tcp_fin_pending
    mov     w1, #1
    str     w1, [x0]
    bl      tcp_try_send
2:  ldp     x29, x30, [sp], #16
    ret

// tcp_abort: RST (se houver ligacao) e fecha ja
tcp_abort:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =tcp_state
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w0, #(TCP_F_RST | TCP_F_ACK)
    mov     x1, #0
    mov     w2, #0
    ldr     x3, =tcp_snd_nxt
    ldr     w3, [x3]
    bl      tcp_send_segment
1:  ldr     x0, =tcp_state
    str     wzr, [x0]
    ldp     x29, x30, [sp], #16
    ret

// tcp_tick: retransmissoes com backoff; chamado por net_poll.
// Nunca bloqueia alem de um segmento.
tcp_tick:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =tcp_state
    ldr     w19, [x0]
    cbz     w19, tick_ret
    bl      net_now_ms
    mov     x20, x0                   // agora
    ldr     x0, =tcp_rto_deadline
    ldr     x0, [x0]
    cmp     x20, x0
    b.lt    tick_try
    // prazo esgotado: ha algo por confirmar?
    cmp     w19, #TCP_SYN_SENT
    b.eq    tick_retransmit
    ldr     x0, =tcp_tx_sent
    ldr     w0, [x0]
    cbnz    w0, tick_retransmit
    ldr     x0, =tcp_fin_sent
    ldr     w0, [x0]
    cbz     w0, tick_try
    ldr     x0, =tcp_fin_acked
    ldr     w0, [x0]
    cbnz    w0, tick_try
tick_retransmit:
    ldr     x0, =tcp_retries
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
    ldr     x3, =tcp_iss
    ldr     w3, [x3]
    bl      tcp_send_segment
    b       tick_backoff
1:  ldr     x0, =tcp_tx_sent
    ldr     w2, [x0]
    cbz     w2, 2f
    cmp     w2, #TCP_MSS
    b.le    3f
    mov     w2, #TCP_MSS
3:  mov     w0, #(TCP_F_ACK | TCP_F_PSH)
    ldr     x1, =tcp_tx_buf
    ldr     x3, =tcp_snd_una
    ldr     w3, [x3]
    bl      tcp_send_segment
    b       tick_backoff
2:  // so o FIN por confirmar
    mov     w0, #(TCP_F_FIN | TCP_F_ACK)
    mov     x1, #0
    mov     w2, #0
    ldr     x3, =tcp_snd_nxt
    ldr     w3, [x3]
    sub     w3, w3, #1
    bl      tcp_send_segment
tick_backoff:
    ldr     x0, =tcp_rto_ms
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
    ldr     x0, =tcp_err
    mov     w1, #1
    str     w1, [x0]
    cmp     w19, #TCP_SYN_SENT
    b.ne    5f
    ldr     x0, =tcp_remote_ip
    bl      net_next_hop
    bl      arp_lookup
    cbnz    x0, 5f
    ldr     x0, =tcp_err
    mov     w1, #3                    // ARP sem resposta
    str     w1, [x0]
5:  ldr     x0, =tcp_state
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
    // destino tem de ser o nosso IP
    add     x0, x19, #30
    ldr     x1, =net_ip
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
    ldr     x0, =tcp_state
    ldr     w0, [x0]
    cbz     w0, in_ret
    add     x0, x19, #26
    ldr     x1, =tcp_remote_ip
    mov     x2, #4
    bl      net_mem_eq
    cbz     w0, in_ret
    mov     x0, x22
    bl      net_load_be16             // porta origem
    ldr     x1, =tcp_remote_port
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    in_ret
    add     x0, x22, #2
    bl      net_load_be16             // porta destino
    ldr     x1, =tcp_local_port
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
    ldr     x1, =tcp_peer_win
    str     w0, [x1]                  // janela do par
    // RST: fecha com erro
    tst     w26, #TCP_F_RST
    b.eq    in_no_rst
    ldr     x0, =tcp_err
    mov     w1, #2
    str     w1, [x0]
    ldr     x0, =tcp_state
    str     wzr, [x0]
    b       in_ret
in_no_rst:
    ldr     x0, =tcp_state
    ldr     w0, [x0]
    cmp     w0, #TCP_SYN_SENT
    b.ne    in_estab
    // esperar SYN+ACK com ack == ISS+1
    mov     w1, #(TCP_F_SYN | TCP_F_ACK)
    and     w2, w26, w1
    cmp     w2, w1
    b.ne    in_ret
    ldr     x0, =tcp_iss
    ldr     w0, [x0]
    add     w0, w0, #1
    cmp     w25, w0
    b.ne    in_ret
    add     w0, w24, #1
    ldr     x1, =tcp_rcv_nxt
    str     w0, [x1]
    ldr     x1, =tcp_snd_una
    str     w25, [x1]
    ldr     x1, =tcp_retries
    str     wzr, [x1]
    ldr     x1, =tcp_rto_ms
    mov     w0, #1000
    str     w0, [x1]
    ldr     x1, =tcp_state
    mov     w0, #TCP_ESTAB
    str     w0, [x1]
    bl      tcp_send_ack
    bl      tcp_try_send
    b       in_ret
in_estab:
    // ACK cumulativo valido?
    tst     w26, #TCP_F_ACK
    b.eq    in_data
    ldr     x0, =tcp_snd_una
    ldr     w0, [x0]
    sub     w1, w25, w0               // avanco (com wrap)
    cmp     w1, #0
    b.le    in_data
    ldr     x0, =tcp_snd_nxt
    ldr     w2, [x0]
    sub     w2, w2, w25               // ack nao pode passar nxt
    cmp     w2, #0
    b.lt    in_data
    // avanco de dados: min(w1, tcp_tx_len)
    ldr     x0, =tcp_tx_len
    ldr     w3, [x0]
    cmp     w1, w3
    b.le    1f
    mov     w1, w3
1:  str     w1, [sp, #76]             // bytes confirmados
    ldr     x0, =tcp_snd_una
    str     w25, [x0]
    // FIN confirmado?
    ldr     x0, =tcp_fin_sent
    ldr     w0, [x0]
    cbz     w0, 2f
    ldr     x0, =tcp_snd_nxt
    ldr     w0, [x0]
    cmp     w25, w0
    b.ne    2f
    ldr     x0, =tcp_fin_acked
    mov     w1, #1
    str     w1, [x0]
2:  ldr     w1, [sp, #76]
    cbz     w1, in_ack_done
    // memmove do TX: descartar w1 bytes da frente
    ldr     x0, =tcp_tx_len
    ldr     w3, [x0]
    sub     w3, w3, w1
    str     w3, [x0]                  // novo tx_len
    ldr     x0, =tcp_tx_sent
    ldr     w4, [x0]
    sub     w4, w4, w1
    cmp     w4, #0
    b.ge    3f
    mov     w4, #0
3:  str     w4, [x0]
    cbz     w3, in_ack_done
    ldr     x0, =tcp_tx_buf
    add     x1, x0, w1, uxtw
    mov     w2, w3
    bl      net_memcpy                // sobreposto p/ a frente: ok
in_ack_done:
    ldr     x0, =tcp_retries
    str     wzr, [x0]
    ldr     x0, =tcp_rto_ms
    mov     w1, #1000
    str     w1, [x0]
    bl      tcp_arm_rto
    // fecho completo? FIN nosso confirmado + FIN do par
    ldr     x0, =tcp_fin_acked
    ldr     w0, [x0]
    cbz     w0, in_data
    ldr     x0, =tcp_eof
    ldr     w0, [x0]
    cbz     w0, in_data
    ldr     x0, =tcp_state
    str     wzr, [x0]
    b       in_ret
in_data:
    ldr     w0, [sp, #72]             // hdr len
    sub     w1, w23, w0               // datalen
    str     w1, [sp, #76]
    cbz     w1, in_fin
    ldr     x0, =tcp_rcv_nxt
    ldr     w2, [x0]
    sub     w3, w24, w2                // seq - esperado
    cbnz    w3, in_dup_ack            // duplicado/futuro: ACK ja
    // em sequencia: copiar o que couber no anel
    ldr     x0, =tcp_rx_count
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
    ldr     x0, =tcp_rx_head
    ldr     w7, [x0]
    ldr     x3, =tcp_rx_buf
    strb    w6, [x3, x7]
    add     w7, w7, #1
    and     w7, w7, #(TCP_RX_SIZE - 1)
    str     w7, [x0]
    add     w2, w2, #1
    b       2b
3:  ldr     x0, =tcp_rx_count
    ldr     w3, [x0]
    add     w3, w3, w1
    str     w3, [x0]
    ldr     x0, =tcp_rcv_nxt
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
    ldr     x0, =tcp_rcv_nxt
    ldr     w2, [x0]
    cmp     w1, w2
    b.ne    in_try
    add     w2, w2, #1
    str     w2, [x0]
    ldr     x0, =tcp_eof
    mov     w1, #1
    str     w1, [x0]
    bl      tcp_send_ack
    ldr     x0, =tcp_fin_acked
    ldr     w0, [x0]
    cbz     w0, in_try
    ldr     x0, =tcp_state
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
    ldr     w4, =100000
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
    ldr     x0, =dns_query_name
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
    ldr     x0, =dns_cache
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
    ldr     x1, =dns_cache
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
    ldr     x0, =dns_cache_victim
    ldr     w1, [x0]
    add     w2, w1, #1
    and     w2, w2, #3
    str     w2, [x0]
    mov     w0, #80
    mul     w0, w1, w0
    ldr     x22, =dns_cache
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
    ldr     x20, =dns_query_buf
    // UDP: porta local -> 53, comprimento, checksum depois
    ldr     x0, =dns_local_port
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
    ldr     x0, =dns_id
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
    ldr     x0, =dns_pseudo
    ldr     x1, =net_ip
    mov     x2, #4
    bl      net_memcpy
    ldr     x0, =dns_pseudo
    add     x0, x0, #4
    ldr     x1, =dns_server_ip
    mov     x2, #4
    bl      net_memcpy
    ldr     x0, =dns_pseudo
    strb    wzr, [x0, #8]
    mov     w1, #17
    strb    w1, [x0, #9]
    add     w1, w19, #24            // comprimento UDP total
    add     x0, x0, #10
    bl      net_store_be16
    ldr     x0, =dns_pseudo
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
    ldr     x0, =dns_pending
    ldr     w0, [x0]
    cbz     w0, dns_in_ret
    ldr     x0, =dns_done_code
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
    ldr     x1, =dns_local_port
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
    ldr     x1, =dns_server_ip
    mov     x2, #4
    bl      net_mem_eq
    cbz     w0, dns_in_ret
    add     x24, x22, #8            // mensagem DNS
    mov     x0, x24
    bl      net_load_be16           // ID
    ldr     x1, =dns_id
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
    ldr     x1, =dns_rcode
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
    ldr     x3, =dns_scratch_name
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
    ldr     x0, =dns_scratch_name
    ldr     x1, =dns_query_name
    bl      dns_name_eq_ci
    cbz     w0, dns_in_ret
    add     w26, w26, #4            // inicio dos registos
    // total de registos AN+NS+AR (A pode vir no adicional)
    add     x0, x24, #6
    bl      net_load_be16
    ldr     x1, =dns_rr_total
    str     w0, [x1]
    add     x0, x24, #8
    bl      net_load_be16
    ldr     x1, =dns_rr_total
    ldr     w2, [x1]
    add     w0, w0, w2
    str     w0, [x1]
    add     x0, x24, #10
    bl      net_load_be16
    ldr     x1, =dns_rr_total
    ldr     w2, [x1]
    add     w0, w0, w2
    str     w0, [x1]
    // esperado = nome consultado; seguir CNAME ate 8 saltos
    ldr     x0, =dns_expect_name
    ldr     x1, =dns_query_name
    bl      dns_strcpy
    mov     w25, #0                 // saltos CNAME
dns_in_chain:
    cmp     w25, #8
    b.gt    dns_in_no_a
    ldr     x0, =dns_cname_found
    str     wzr, [x0]
    ldr     x0, =dns_rr_i
    str     wzr, [x0]
    mov     w21, w26                // posicao de varrimento
dns_in_rr:
    ldr     x0, =dns_rr_i
    ldr     w0, [x0]
    ldr     x1, =dns_rr_total
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    dns_in_rr_done
    mov     x0, x24
    mov     w1, w23
    mov     w2, w21
    ldr     x3, =dns_owner_name
    bl      dns_decode_name
    cmp     w0, #0
    b.lt    dns_in_bad
    mov     w21, w0                 // cabecalho do registo
    add     w0, w21, #10
    cmp     w0, w23
    b.gt    dns_in_bad
    add     x0, x24, x21
    bl      net_load_be16           // tipo
    ldr     x1, =dns_rr_type
    str     w0, [x1]
    add     x0, x24, x21
    add     x0, x0, #2
    bl      net_load_be16           // classe
    ldr     x1, =dns_rr_class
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
    ldr     x1, =dns_rr_ttl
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
    ldr     x0, =dns_owner_name
    ldr     x1, =dns_expect_name
    bl      dns_name_eq_ci
    cbz     w0, dns_in_rr_next
    ldr     x0, =dns_rr_class
    ldr     w0, [x0]
    cmp     w0, #1
    b.ne    dns_in_rr_next
    ldr     x0, =dns_rr_type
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
    ldr     x0, =dns_result_ip
    add     x1, x24, x21
    mov     x2, #4
    bl      net_memcpy
    ldr     x0, =dns_rr_ttl
    ldr     w0, [x0]
    ldr     x1, =dns_result_ttl
    str     w0, [x1]
    mov     w0, #1
    b       dns_in_done
dns_in_maybe_cname:
    mov     x0, x24
    mov     w1, w23
    mov     w2, w21
    ldr     x3, =dns_cname_name
    bl      dns_decode_name
    cmp     w0, #0
    b.lt    dns_in_bad
    sub     w0, w0, w21
    ldr     w1, [sp, #72]           // rdlen
    cmp     w0, w1
    b.gt    dns_in_bad
    ldr     x0, =dns_cname_found
    mov     w1, #1
    str     w1, [x0]
    // continuar a varrer: pode haver A do nome atual mais a frente
dns_in_rr_next:
    ldr     w0, [sp, #72]           // rdlen
    add     w21, w21, w0
    ldr     x0, =dns_rr_i
    ldr     w0, [x0]
    add     w0, w0, #1
    ldr     x1, =dns_rr_i
    str     w0, [x1]
    b       dns_in_rr
dns_in_rr_done:
    ldr     x0, =dns_cname_found
    ldr     w0, [x0]
    cbz     w0, dns_in_no_a
    ldr     x0, =dns_cname_name
    ldr     x1, =dns_expect_name
    bl      dns_name_eq_ci
    cbnz    w0, dns_in_no_a         // CNAME para si proprio: ciclo
    ldr     x0, =dns_expect_name
    ldr     x1, =dns_cname_name
    bl      dns_strcpy
    add     w25, w25, #1
    b       dns_in_chain
dns_in_no_a:
dns_in_bad:
    mov     w0, #5
dns_in_done:
    ldr     x1, =dns_done_code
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
    ldr     x1, =dns_tmp_ip
    bl      net_parse_ip
    cbz     x0, dns_res_not_ip
    ldrb    w0, [x0]
    cbnz    w0, dns_res_not_ip      // sobra texto: nao e IP puro
    mov     x0, x20
    ldr     x1, =dns_tmp_ip
    mov     x2, #4
    bl      net_memcpy
    mov     w0, #0
    b       dns_res_ret
dns_res_not_ip:
    ldr     x0, =dns_pending
    ldr     w0, [x0]
    cbnz    w0, dns_res_busy
    // validar/codificar (preenche dns_query_name)
    mov     x0, x19
    ldr     x1, =dns_query_buf
    add     x1, x1, #20
    bl      dns_encode_name
    cbz     w0, dns_res_badname
    mov     w23, w0                 // qname len
    // cache (chave: nome normalizado sem ponto final)
    ldr     x0, =dns_query_name
    mov     x1, x20
    bl      dns_cache_lookup
    cbz     w0, dns_res_nocache
    mov     w0, #0
    b       dns_res_ret
dns_res_nocache:
    ldr     x0, =net_ready
    ldr     w0, [x0]
    cbz     w0, dns_res_nonet
    // servidor: DNS do DHCP ou 8.8.8.8 de reserva
    ldr     x0, =net_dns
    ldr     w0, [x0]
    cbnz    w0, 1f
    ldr     w0, =0x08080808         // 8.8.8.8 em ordem de rede
1:  ldr     x1, =dns_server_ip
    str     w0, [x1]
    // ID e porta efemera variam por resolucao
    ldr     x0, =dns_id_ctr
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
2:  ldr     x0, =dns_id
    str     w1, [x0]
    bl      net_now_ms
    lsr     x0, x0, #4
    mov     w1, #257
    mul     w1, w24, w1
    eor     x0, x0, x1
    and     w0, w0, #0x3FFF
    add     w0, w0, #49152
    ldr     x1, =dns_local_port
    str     w0, [x1]
    ldr     x0, =dns_done_code
    str     wzr, [x0]
    ldr     x0, =dns_rcode
    str     wzr, [x0]
    mov     w0, #1
    ldr     x1, =dns_pending
    str     w0, [x1]
    mov     w0, w23
    bl      dns_build_query
    mov     w23, w0                 // comprimento UDP total
    mov     w21, #0                 // tentativa
dns_res_attempt:
    cmp     w21, #DNS_ATTEMPTS
    b.ge    dns_res_timeout
    ldr     x0, =dns_server_ip
    mov     w1, #17                 // UDP
    ldr     x2, =dns_query_buf
    mov     w3, w23
    bl      net_send_ipv4           // 1=ARP pedido: esperar na mesma
    bl      net_now_ms
    add     x22, x0, #DNS_TIMEOUT_MS
dns_res_wait:
    ldr     x0, =dns_done_code
    ldr     w0, [x0]
    cbnz    w0, dns_res_finish
    bl      net_poll
    ldr     x0, =dns_done_code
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
    ldr     x0, =dns_pending
    str     wzr, [x0]
    cmp     w24, #1
    b.ne    1f
    mov     x0, x20
    ldr     x1, =dns_result_ip
    mov     x2, #4
    bl      net_memcpy
    ldr     x0, =dns_query_name
    mov     x1, x20
    ldr     x2, =dns_result_ttl
    ldr     w2, [x2]
    bl      dns_cache_store
    mov     w0, #0
    b       dns_res_ret
1:  mov     w0, w24
    b       dns_res_ret
dns_res_timeout:
    ldr     x0, =dns_pending
    str     wzr, [x0]
    mov     w0, #3
    b       dns_res_ret
dns_res_cancel:
    ldr     x0, =dns_pending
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
    ldr     x19, =line_buffer
    add     x19, x19, #4              // apos "tcp "
    mov     x0, x19
    ldr     x1, =tcp_cmd_ip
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
    ldr     x1, =tcp_cmd_hostname
    strb    w0, [x1, x21]
    add     w21, w21, #1
    b       1b
2:  cbz     w21, tcp_usage
    ldrb    w0, [x19, x21]
    cmp     w0, #' '
    b.ne    tcp_usage                 // sem porta depois do nome
    ldr     x1, =tcp_cmd_hostname
    strb    wzr, [x1, x21]
    add     x19, x19, x21
    add     x19, x19, #1              // porta
    ldr     x0, =msg_dns_resolvendo
    bl      print_string
    ldr     x0, =tcp_cmd_hostname
    bl      print_string
    ldr     x0, =msg_tcp_dots
    bl      print_string
    ldr     x0, =tcp_cmd_hostname
    ldr     x1, =tcp_cmd_ip
    bl      net_resolve
    cbnz    w0, tcp_dns_error
    ldr     x0, =msg_dns_ok
    bl      print_string
    ldr     x0, =tcp_cmd_hostname
    bl      print_string
    ldr     x0, =msg_dns_eq
    bl      print_string
    ldr     x0, =tcp_cmd_ip
    bl      net_print_ip
    mov     w0, #'\n'
    bl      putc
tcp_cmd_port:
    mov     x0, x19
    bl      net_parse_dec
    cbz     w2, tcp_usage
    ldr     w1, =65535
    cmp     w0, w1
    b.gt    tcp_usage
    mov     w20, w0                   // porta
    mov     x19, x1                   // resto (texto opcional)
    ldr     x0, =tcp_cmd_ip
    mov     w1, w20
    bl      tcp_connect
    cmp     w0, #1
    b.eq    tcp_busy
    cmp     w0, #2
    b.eq    tcp_noip
    cbnz    w0, tcp_usage
    ldr     x0, =msg_tcp_conn
    bl      print_string
    ldr     x0, =tcp_cmd_ip
    bl      net_print_ip
    mov     w0, #':'
    bl      putc
    mov     w0, w20
    bl      print_dec
    ldr     x0, =msg_tcp_dots
    bl      print_string
    bl      net_now_ms
    ldr     x1, =10000
    add     x0, x0, x1                // prazo ligar (pilha:
    str     x0, [sp, #56]             // net_poll destroi x21)
tcp_wait_conn:
    bl      net_poll
    ldr     x0, =tcp_state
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
    ldr     x0, =msg_tcp_ok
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
2:  ldr     x0, =msg_tcp_hello
3:  mov     x22, x0
    mov     w1, #0                    // comprimento
4:  ldrb    w2, [x22, x1]
    cbz     w2, 5f
    add     w1, w1, #1
    b       4b
5:  mov     x0, x22
    bl      tcp_send
    ldr     x0, =msg_tcp_nl
    mov     w1, #2
    bl      tcp_send
    // recolher resposta: ate EOF ou 5s sem dados (max 30s)
    bl      net_now_ms
    ldr     x1, =5000
    add     x2, x0, x1                // prazo sem dados
    str     x2, [sp, #56]
    ldr     x1, =30000
    add     x2, x0, x1                // prazo total
    str     x2, [sp, #64]
tcp_recv_loop:
    bl      net_poll
    ldr     x0, =tcp_cmd_buf
    mov     w1, #512
    bl      tcp_recv
    cbz     w0, tcp_recv_idle
    mov     w2, w0
    ldr     x3, =tcp_cmd_buf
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
    ldr     x1, =5000
    add     x21, x0, x1
    b       tcp_recv_check
tcp_recv_idle:
    ldr     x0, =tcp_eof
    ldr     w0, [x0]
    cbnz    w0, tcp_done
    ldr     x0, =tcp_state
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
    ldr     x1, =2000
    add     x0, x0, x1
    str     x0, [sp, #56]
9:  bl      net_poll
    ldr     x0, =tcp_state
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
    ldr     x0, =msg_tcp_fail
    bl      print_string
    ldr     x0, =tcp_err
    ldr     w0, [x0]
    bl      print_dec
    ldr     x0, =msg_tcp_fail2
    bl      print_string
    bl      tcp_abort
    b       tcp_cmd_ret
tcp_abort_cmd:
    bl      tcp_abort
    ldr     x0, =msg_tcp_abort
    bl      print_string
    b       tcp_cmd_ret
tcp_busy:
    ldr     x0, =msg_tcp_busy
    bl      print_string
    b       tcp_cmd_ret
tcp_noip:
    ldr     x0, =msg_tcp_noip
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
    ldr     x0, =msg_dns_erro7
    b       9f
1:  ldr     x0, =msg_dns_erro1
    b       9f
2:  ldr     x0, =msg_dns_erro2
    b       9f
3:  ldr     x0, =msg_dns_erro3
    b       9f
4:  ldr     x0, =msg_dns_erro4
    bl      print_string
    ldr     x0, =dns_rcode
    ldr     w0, [x0]
    bl      print_dec
    ldr     x0, =msg_dns_erro4b
    b       9f
5:  ldr     x0, =msg_dns_erro5
    b       9f
6:  ldr     x0, =msg_dns_erro6
9:  bl      print_string
    b       tcp_cmd_ret
tcp_usage:
    ldr     x0, =msg_tcp_usage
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
// 2. WI-FI CYW43438 por SDIO (EMMC 0x3F300000, GPIO34-39 ALT3)
// O que esta implementado: alimentacao WL_ON via mailbox,
// reencaminhamento de pinos, CMD0/CMD5/CMD3/CMD7, CMD52
// (CCCR: enable funcoes, largura 4-bit, block size), leitura
// do CIS (vendor/device), CMD53 byte-mode e acesso ao
// backplane (janela funcao 1) com leitura do chip ID.
// O que NAO esta: carregamento de firmware, SDPCM/BCDC,
// scan/associacao. Sem firmware o chip nao faz Wi-Fi; ver
// wifi_fw_load_stub e os comentarios no fim desta seccao.
// ============================================================

// wifi_sdio_cmd: w0=indice w1=arg w2=tipo resposta (0 nenhuma,
// 2=48bit, 3=48bit+busy) w3=flags CMDTM extra (bit21 dados,
// bit5 multi, bit4 leitura, bit1 block-count) w4=verificar
// CRC/indice (0 p/ CMD5: resposta R4 tem indice 63, a
// verificacao de indice do SDHCI rejeitaria-a)
// Devolve w0=0 ok; resposta em wifi_resp.
wifi_sdio_cmd:
    stp     x19, x23, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    ldr     x0, =NET_EMMC_BASE
    ldr     x1, =2000000
1:  ldr     w2, [x0, #0x24]         // STATUS: CMD/DAT inhibit
    tst     w2, #3
    b.eq    2f
    subs    x1, x1, #1
    b.ne    1b
    mov     w0, #10
    b       wifi_cmd_done
2:  ldr     w2, =0xFFFFFFFF
    str     w2, [x0, #0x30]         // INTERRUPT: limpar
    str     w20, [x0, #0x08]        // ARG1
    lsl     w2, w19, #24
    orr     w2, w2, w21, lsl #16
    cbz     w23, 3f
    orr     w2, w2, #(1 << 19)      // CRC check
    orr     w2, w2, #(1 << 20)      // index check
3:  orr     w2, w2, w22
    str     w2, [x0, #0x0C]         // CMDTM
    ldr     x1, =2000000
4:  ldr     w2, [x0, #0x30]
    ldr     w3, =0x017E8000
    tst     w2, w3
    b.ne    wifi_cmd_error
    tst     w2, #1                  // CMD_DONE
    b.ne    5f
    subs    x1, x1, #1
    b.ne    4b
    mov     w0, #11
    b       wifi_cmd_done
wifi_cmd_error:
    ldr     x1, =wifi_last_int
    str     w2, [x1]
    str     w2, [x0, #0x30]
    mov     w0, #12
    b       wifi_cmd_done
5:  str     w2, [x0, #0x30]
    ldr     x1, =wifi_resp
    ldr     w2, [x0, #0x10]
    str     w2, [x1]
    ldr     w2, [x0, #0x14]
    str     w2, [x1, #4]
    mov     w0, #0
wifi_cmd_done:
    ldr     x30, [sp, #32]
    ldp     x19, x23, [sp], #48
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
    ldr     w19, =0x80000000
    orr     w1, w1, w19             // R/W
    and     w3, w3, #0xFF
    orr     w1, w1, w3              // dado a escrever
1:  mov     w0, #52
    mov     w2, #2
    mov     w3, #0
    mov     w4, #1
    bl      wifi_sdio_cmd
    cbnz    w0, wifi_cmd52_ret
    ldr     x0, =wifi_resp
    ldr     w0, [x0]
    and     w1, w0, #0xFF
    ldr     x2, =wifi_cmd52_data
    str     w1, [x2]
    lsr     w0, w0, #8
    and     w0, w0, #0xFF           // flags R5
    ldr     x1, =wifi_cmd52_flags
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
    stp     x19, x23, [sp, #-48]!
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
    ldr     x0, =NET_EMMC_BASE
    ldr     w1, =(1 << 16)
    orr     w1, w1, w23
    str     w1, [x0, #0x04]         // BLKSIZECNT: 1 bloco de len
    lsl     w1, w20, #28
    orr     w1, w1, w21, lsl #9
    ldr     w2, [sp, #40]
    orr     w1, w1, w2, lsl #26      // OP code
    and     w2, w23, #0x1FF         // count (0 = 512)
    orr     w1, w1, w2
    cbz     w19, 1f
    ldr     w2, =0x80000000
    orr     w1, w1, w2               // R/W
1:  mov     w0, #53
    mov     w2, #2
    ldr     w3, =((1 << 21) | (1 << 1))
    cbnz    w19, 2f
    orr     w3, w3, #(1 << 4)       // leitura
2:  mov     w4, #1
    bl      wifi_sdio_cmd
    cbnz    w0, wifi_cmd53_err
    // flags R5
    ldr     x0, =wifi_resp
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
    ldr     x0, =NET_EMMC_BASE
    ldr     x1, =2000000
1:  ldr     w2, [x0, #0x30]
    ldr     w3, =0x017E8000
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
    ldr     x0, =NET_EMMC_BASE
    ldr     x1, =2000000
1:  ldr     w2, [x0, #0x30]
    ldr     w3, =0x017E8000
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
    ldr     x0, =NET_EMMC_BASE
    ldr     x1, =2000000
1:  ldr     w2, [x0, #0x30]
    tst     w2, #2                  // TRANSFER_DONE
    b.ne    2f
    ldr     w3, =0x017E8000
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
    ldp     x19, x23, [sp], #48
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
    ldr     w2, =0x1000A
    lsr     w3, w19, #8
    bl      wifi_cmd52
    cbnz    w0, wifi_bp_win_ret
    mov     w0, #1
    mov     w1, #1
    ldr     w2, =0x1000B
    lsr     w3, w19, #16
    bl      wifi_cmd52
    cbnz    w0, wifi_bp_win_ret
    mov     w0, #1
    mov     w1, #1
    ldr     w2, =0x1000C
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
    ldr     x3, =wifi_bp_buf
    mov     w4, #4
    mov     w5, #1
    bl      wifi_cmd53
    cbnz    w0, wifi_bp_read_ret
    ldr     x0, =wifi_bp_buf
    ldr     w0, [x0]
    ldr     x1, =wifi_bp_val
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
    ldr     x2, =wifi_bp_buf
    str     w1, [x2]
    bl      wifi_bp_set_window
    cbnz    w0, wifi_bp_write_ret
    mov     w0, #1
    mov     w1, #1
    and     w2, w19, #0x7FFF
    orr     w2, w2, #0x8000
    ldr     x3, =wifi_bp_buf
    mov     w4, #4
    mov     w5, #1
    bl      wifi_cmd53
wifi_bp_write_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// wifi_route_pins: EMMC -> GPIO34-39 ALT3 (Wi-Fi); microSD
// GPIO48-53 de volta a ALT0 (SDHOST, parado); pulls CMD/DAT
// para cima; relogio 32.768kHz GPCLK2 no GPIO43 ALT0 (o chip
// precisa dele p/ acordar; o firmware normalmente ja o poe,
// repetimos a programacao conhecida: fonte OSC 19.2MHz,
// divisor 585 + 3840/4096).
// Marca sd_ready=0: o microSD so volta com sd_init.
// ------------------------------------------------------------
wifi_route_pins:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =sd_ready
    str     wzr, [x0]
    mov     w19, #34
1:  mov     w0, w19
    mov     w1, #7                  // ALT3 = SD1/EMMC
    bl      net_gpio_fsel
    add     w19, w19, #1
    cmp     w19, #40
    b.lt    1b
    mov     w19, #48
1:  mov     w0, w19
    mov     w1, #4                  // ALT0 = SDHOST (microSD)
    bl      net_gpio_fsel
    add     w19, w19, #1
    cmp     w19, #54
    b.lt    1b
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
    ldr     x0, =0x3F101080         // CM_GP2CTL
    ldr     w1, =0x5A000000
    str     w1, [x0]                // parar (password, sem ENAB)
    mov     x1, #100
1:  subs    x1, x1, #1
    b.ne    1b
    ldr     x0, =0x3F101084         // CM_GP2DIV
    ldr     w1, =0x5A000000
    mov     w2, #585
    orr     w1, w1, w2, lsl #12     // parte inteira
    mov     w2, #3840
    orr     w1, w1, w2              // parte fracionaria /4096
    str     w1, [x0]
    ldr     x0, =0x3F101080
    ldr     w1, =0x5A000000
    orr     w1, w1, #(1 << 9)       // MASH=1 (fracionario)
    orr     w1, w1, #(1 << 4)       // ENAB
    orr     w1, w1, #1              // fonte = oscilador 19.2MHz
    str     w1, [x0]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// wifi_probe: deteccao SDIO completa ate CIS + chip ID.
// Devolve w0=0 detetado, 1 nao responde, 2 erro parcial
// (respondeu ao CMD5 mas algo falhou depois).
// ATENCAO: desliga o microSD (ver cabecalho).
// ------------------------------------------------------------
wifi_probe:
    stp     x19, x21, [sp, #-48]!
    str     x30, [sp, #32]
    ldr     x0, =wifi_present
    str     wzr, [x0]
    // WL_ON: ciclo de alimentacao via expansor do firmware
    mov     w0, #129
    mov     w1, #0
    bl      net_mbox_set_expander_gpio
    str     w0, [sp, #40]           // guardar resultado mailbox
    mov     x0, #20
    bl      delay_ms
    mov     w0, #129
    mov     w1, #1
    bl      net_mbox_set_expander_gpio
    ldr     w1, [sp, #40]
    orr     w0, w0, w1
    ldr     x1, =wifi_power_ok
    cmp     w0, #0
    mov     w0, #0
    b.ne    1f
    mov     w0, #1
1:  str     w0, [x1]
    mov     x0, #150                // tempo de arranque do chip
    bl      delay_ms
    bl      wifi_route_pins
    // Reset do host EMMC (como sd_init, mas p/ SDIO)
    ldr     x19, =NET_EMMC_BASE
    ldr     w1, [x19, #0x2C]
    orr     w1, w1, #(1 << 24)
    str     w1, [x19, #0x2C]
    ldr     x2, =2000000
1:  ldr     w1, [x19, #0x2C]
    tst     w1, #(1 << 24)
    b.eq    2f
    subs    x2, x2, #1
    b.ne    1b
    mov     w0, #2
    b       wifi_probe_ret
2:  str     wzr, [x19, #0x3C]       // CONTROL2
    ldr     w1, =0xFFFFFFFF
    str     w1, [x19, #0x34]        // IRPT_MASK
    str     wzr, [x19, #0x38]       // IRPT_EN: polling
    mov     w1, #0xF00              // CONTROL0: power 3.3V, 1-bit
    str     w1, [x19, #0x28]
    mov     w0, #64                 // ~325 kHz
    bl      sd_set_clock_div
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
    ldr     w1, =0x00FF8000         // janela de tensao 2.7-3.6V
    mov     w2, #2
    mov     w3, #0
    mov     w4, #0                  // R4: sem check CRC/indice
    bl      wifi_sdio_cmd
    cbnz    w0, wifi_probe_none
    ldr     x0, =wifi_resp
    ldr     w20, [x0]               // OCR R4
    tst     w20, #0x80000000        // ready?
    b.ne    wifi_cmd5_ready
    mov     x0, #10
    bl      delay_ms
    subs    w19, w19, #1
    b.ne    wifi_cmd5_loop
    b       wifi_probe_none
wifi_cmd5_ready:
    ldr     x0, =wifi_ocr
    str     w20, [x0]
    lsr     w0, w20, #28
    and     w0, w0, #7              // numero de funcoes IO
    ldr     x1, =wifi_funcs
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
    ldr     x0, =wifi_resp
    ldr     w0, [x0]
    lsr     w0, w0, #16
    ldr     x1, =wifi_rca
    str     w0, [x1]
    lsl     w1, w0, #16
    mov     w0, #7
    mov     w2, #3                  // R1b (busy)
    mov     w3, #0
    mov     w4, #1
    bl      wifi_sdio_cmd
    cbnz    w0, wifi_probe_partial
    // relogio mais rapido (~20.8 MHz, conservador p/ SDIO)
    mov     w0, #1
    bl      sd_set_clock_div
    // CCCR: enable funcao 1 e 2 (registo 0x02), esperar ready
    mov     w0, #0
    mov     w1, #0
    mov     w2, #2
    mov     w3, #0
    bl      wifi_cmd52
    cbnz    w0, wifi_probe_partial
    ldr     x0, =wifi_cmd52_data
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
    ldr     x0, =wifi_cmd52_data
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
    ldr     x0, =wifi_cmd52_data
    ldr     w3, [x0]
    bic     w3, w3, #3
    orr     w3, w3, #2
    mov     w0, #1
    mov     w1, #0
    mov     w2, #7
    bl      wifi_cmd52
    cbnz    w0, 3f
    ldr     x0, =NET_EMMC_BASE
    ldr     w1, [x0, #0x28]
    orr     w1, w1, #2              // DWIDTH 4-bit
    str     w1, [x0, #0x28]
    mov     w0, #1
    ldr     x1, =wifi_bus4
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
    ldr     x0, =wifi_cmd52_data
    ldr     w0, [x0]
    lsl     w1, w21, #3
    lsl     w0, w0, w1
    orr     w20, w20, w0
    add     w21, w21, #1
    cmp     w21, #3
    b.lt    1b
    ldr     x0, =wifi_cis_addr
    str     w20, [x0]
    bl      wifi_read_cis           // w20 = endereco CIS
    // Chip ID via backplane (chipcommon 0x18000000), nao fatal
    ldr     x0, =0x18000000
    bl      wifi_bp_read32
    cbnz    w0, 4f
    ldr     x0, =wifi_bp_val
    ldr     w0, [x0]
    and     w0, w0, #0xFFFF
    ldr     x1, =wifi_chip_id
    str     w0, [x1]
4:  mov     w0, #1
    ldr     x1, =wifi_present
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
    ldp     x19, x21, [sp], #48
    ret

// wifi_read_cis: w20=endereco CIS; percorre tuplos via CMD52
// (funcao 0), guarda MANFID (0x20) em wifi_vendor/wifi_device.
// Limite de 512 bytes lidos. Erros sao ignorados (best effort).
wifi_read_cis:
    stp     x19, x21, [sp, #-48]!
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
    ldr     x0, =wifi_cmd52_data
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
    ldr     x0, =wifi_cmd52_data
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
    ldr     x0, =wifi_cmd52_data
    ldr     w0, [x0]
    ldr     x1, =wifi_cis_buf
    strb    w0, [x1, x21]
    add     w21, w21, #1
    cmp     w21, #4
    b.lt    1b
    ldr     x0, =wifi_cis_buf
    ldrh    w1, [x0]
    ldr     x2, =wifi_vendor
    str     w1, [x2]
    ldrh    w1, [x0, #2]
    ldr     x2, =wifi_device
    str     w1, [x2]
wifi_cis_skip:
    ldr     w0, [sp, #40]
    add     w19, w19, w0
    b       wifi_cis_loop
wifi_cis_done:
    ldr     x30, [sp, #32]
    ldp     x19, x21, [sp], #48
    ret

// ------------------------------------------------------------
// wifi_fw_load_stub: o que falta p/ Wi-Fi a serio.
// O CYW43438 nao tem firmware em ROM utilizavel: precisa de
//   brcmfmac43430-sdio.bin  (firmware, ~400KB, proprietario)
//   brcmfmac43430-sdio.txt  (NVRAM: calibracao da placa)
// fornecidos pelo utilizador (ex.: de uma instalacao Linux,
// /lib/firmware/brcm/). Nao distribuimos esses blobs.
// Passos que faltam implementar, por ordem:
//  1. Leitor FAT32 da particao 1 (hoje so ha PiOSFS na
//     particao 2; alternativa: gravar os ficheiros no PiOSFS
//     com tools/mkfs.py e le-los com fs.S).
//  2. Parar o core ARM do chip via backplane (enumerar cores
//     em 0x18000000+, core control/reset), escrever o .bin na
//     RAM do chip (base 0) com CMD53 funcao 1 em blocos, e o
//     .txt no fim da RAM com o comprimento no ultimo word.
//  3. Libertar o reset, esperar funcao 2 pronta e o evento
//     de firmware, negociar SDPCM (canais, sequencias) e
//     BCDC (comandos IOCTL/IOVAR: scan, join, chaves WPA...).
//  4. So depois: scan/associacao/DHCP sobre 802.11, reusando
//     a pilha ARP/IP/DHCP da seccao Ethernet com outro
//     transporte de frames.
// Devolve w0=1 (nao implementado) e explica na consola.
// ------------------------------------------------------------
wifi_fw_load_stub:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =msg_wifi_fw_stub
    bl      print_string
    mov     w0, #1
    ldp     x29, x30, [sp], #16
    ret

wifi_status_print:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =wifi_present
    ldr     w0, [x0]
    cbz     w0, wifi_status_none
    ldr     x0, =msg_wifi_ok
    bl      print_string
    ldr     x0, =wifi_vendor
    ldr     w0, [x0]
    bl      net_print_hex16
    mov     w0, #':'
    bl      putc
    ldr     x0, =wifi_device
    ldr     w0, [x0]
    bl      net_print_hex16
    ldr     x0, =msg_wifi_funcs
    bl      print_string
    ldr     x0, =wifi_funcs
    ldr     w0, [x0]
    bl      print_dec
    ldr     x0, =msg_wifi_rca
    bl      print_string
    ldr     x0, =wifi_rca
    ldr     w0, [x0]
    bl      print_dec
    ldr     x0, =msg_wifi_chip
    bl      print_string
    ldr     x0, =wifi_chip_id
    ldr     w0, [x0]
    bl      net_print_hex16
    ldr     x0, =msg_wifi_bus
    bl      print_string
    ldr     x0, =wifi_bus4
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w0, #'4'
    bl      putc
    b       2f
1:  mov     w0, #'1'
    bl      putc
2:  ldr     x0, =msg_wifi_nofw
    bl      print_string
    b       wifi_status_ret
wifi_status_none:
    ldr     x0, =msg_wifi_none
    bl      print_string
wifi_status_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

cmd_wifi:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =msg_wifi_start
    bl      print_string
    bl      wifi_probe
    str     w0, [sp, #-16]!
    bl      wifi_status_print
    ldr     w0, [sp], #16
    cmp     w0, #2
    b.ne    1f
    ldr     x0, =msg_wifi_partial
    bl      print_string
1:  ldp     x29, x30, [sp], #16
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
    ldr     x19, =NET_AUX_BASE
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
    ldr     x1, =NET_AUX_BASE
    ldr     x2, =1000000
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
1:  ldr     x1, =NET_AUX_BASE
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
    ldr     x1, =NET_AUX_BASE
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
    stp     x19, x22, [sp, #-48]!
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     w21, w2
    bl      net_now_ms
    add     x22, x0, w3, uxtw       // prazo
    bl      bt_drain_rx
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
    ldr     x19, =bt_evt_buf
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
    cmp     w20, #250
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
    ldr     x1, =bt_evt_len
    str     w0, [x1]
    ldrb    w0, [x19]
    cmp     w0, #0x0E               // Command Complete?
    b.ne    bt_hci_wait             // outro evento: continuar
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
    ldp     x19, x22, [sp], #48
    ret

// ------------------------------------------------------------
// bt_probe: BT_ON via mailbox, mini-UART, HCI Reset,
// Read Local Version, Read BD_ADDR. w0=0 ok, 1 sem resposta.
// ------------------------------------------------------------
bt_probe:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =bt_present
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
    ldr     x1, =bt_power_ok
    cmp     w0, #0
    mov     w0, #0
    b.ne    1f
    mov     w0, #1
1:  str     w0, [x1]
    bl      bt_uart_init
    mov     x0, #150                // arranque do chip
    bl      delay_ms
    // HCI Reset: 01 03 0C 00
    ldr     x0, =bt_cmd_reset
    mov     w1, #4
    mov     w2, #0x0C03
    mov     w3, #2000
    bl      bt_hci_cmd
    cbnz    w0, bt_probe_fail
    // Read Local Version: 01 01 10 00
    ldr     x0, =bt_cmd_version
    mov     w1, #4
    mov     w2, #0x1001
    mov     w3, #2000
    bl      bt_hci_cmd
    cbnz    w0, bt_probe_fail
    // params: [2]=n cmds [3-4]=opcode [5]=status [6]=hci ver
    // [7-8]=hci rev [9]=lmp ver [10-11]=fabricante [12-13]=subver
    ldr     x19, =bt_evt_buf
    ldr     x0, =bt_evt_len
    ldr     w0, [x0]
    cmp     w0, #14
    b.lt    bt_probe_fail
    ldrb    w0, [x19, #6]
    ldr     x1, =bt_hci_ver
    str     w0, [x1]
    ldrh    w0, [x19, #7]
    ldr     x1, =bt_hci_rev
    str     w0, [x1]
    ldrb    w0, [x19, #9]
    ldr     x1, =bt_lmp_ver
    str     w0, [x1]
    ldrh    w0, [x19, #10]
    ldr     x1, =bt_manufacturer
    str     w0, [x1]
    ldrh    w0, [x19, #12]
    ldr     x1, =bt_lmp_subver
    str     w0, [x1]
    // Read BD_ADDR: 01 09 10 00 (sem patchram pode vir a zero)
    ldr     x0, =bt_cmd_bdaddr
    mov     w1, #4
    mov     w2, #0x1009
    mov     w3, #2000
    bl      bt_hci_cmd
    cbnz    w0, 2f                  // nao fatal
    ldr     x0, =bt_evt_len
    ldr     w0, [x0]
    cmp     w0, #12
    b.lt    2f
    // BD_ADDR vem little-endian em params[4..9] = buf[6..11];
    // guardar em ordem de apresentacao (invertido)
    mov     w19, #0
1:  ldr     x0, =bt_evt_buf
    mov     w1, #11
    sub     w1, w1, w19
    ldrb    w0, [x0, x1]
    ldr     x1, =bt_bdaddr
    strb    w0, [x1, x19]
    add     w19, w19, #1
    cmp     w19, #6
    b.lt    1b
2:  mov     w0, #1
    ldr     x1, =bt_present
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
// bt_patchram_stub: sem distribuir BCM43430A1.hcd (blob do
// utilizador, ex. /lib/firmware/brcm/ de um Linux). Passos:
//  1. Ler o .hcd (precisa de FAT32 na particao 1 ou PiOSFS).
//  2. HCI vendor Download Minidriver (opcode 0xFC2E), esperar
//     Command Complete; o chip entra em modo download.
//  3. Registos do .hcd: cada um e um comando HCI vendor
//     Write RAM (0xFC4C, endereco 32bit + dados) ja formatado
//     no ficheiro; enviar um a um esperando Command Complete
//     (flow control RTS/CTS ajuda aqui; baud pode subir com
//     o vendor command 0xFC18 apos o launch).
//  4. Launch RAM (0xFC4E, endereco do registo final), esperar
//     ~250ms, HCI Reset outra vez e so depois usar a serio
//     (BD_ADDR publico vem do patchram/NVRAM).
// Devolve w0=1 (nao implementado).
// ------------------------------------------------------------
bt_patchram_stub:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =msg_bt_patchram_stub
    bl      print_string
    mov     w0, #1
    ldp     x29, x30, [sp], #16
    ret

bt_status_print:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =bt_present
    ldr     w0, [x0]
    cbz     w0, bt_status_none
    ldr     x0, =msg_bt_ok
    bl      print_string
    ldr     x0, =bt_hci_ver
    ldr     w0, [x0]
    bl      print_dec
    ldr     x0, =msg_bt_rev
    bl      print_string
    ldr     x0, =bt_hci_rev
    ldr     w0, [x0]
    bl      net_print_hex16
    ldr     x0, =msg_bt_lmp
    bl      print_string
    ldr     x0, =bt_lmp_ver
    ldr     w0, [x0]
    bl      print_dec
    ldr     x0, =msg_bt_manuf
    bl      print_string
    ldr     x0, =bt_manufacturer
    ldr     w0, [x0]
    bl      print_dec
    ldr     x0, =msg_bt_addr
    bl      print_string
    ldr     x0, =bt_bdaddr
    bl      net_print_mac
    ldr     x0, =msg_bt_nopatch
    bl      print_string
    b       bt_status_ret
bt_status_none:
    ldr     x0, =msg_bt_none
    bl      print_string
bt_status_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

cmd_bt:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =msg_bt_start
    bl      print_string
    bl      bt_probe
    bl      bt_status_print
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
msg_net_noip:   .asciz "sem IP (DHCP estado "
msg_net_noip2:  .asciz ": 1=discover 2=request 3=ok)\n"
msg_net_counters: .asciz "NET frames RX="
msg_net_tx:     .asciz " TX="
msg_wifi_start: .asciz "WIFI: a sondar CYW43438 por SDIO (desliga o microSD)...\n"
msg_wifi_ok:    .asciz "WIFI: detetado SDIO "
msg_wifi_funcs: .asciz " funcoes="
msg_wifi_rca:   .asciz " RCA="
msg_wifi_chip:  .asciz " chip=0x"
msg_wifi_bus:   .asciz " bus="
msg_wifi_nofw:  .asciz "-bit. Sem firmware: scan/associacao indisponiveis.\n"
msg_wifi_none:  .asciz "WIFI: nao respondeu ao CMD5 (WL_ON/pinos/relogio?).\n"
msg_wifi_partial: .asciz "WIFI: respondeu mas a inicializacao SDIO falhou a meio.\n"
msg_wifi_fw_stub: .asciz "WIFI: falta firmware brcmfmac43430-sdio.bin/.txt do usuario + SDPCM/BCDC (ver net.S).\n"
msg_bt_start:   .asciz "BT: a sondar BCM43438 por HCI/mini-UART...\n"
msg_bt_ok:      .asciz "BT: HCI versao "
msg_bt_rev:     .asciz " rev 0x"
msg_bt_lmp:     .asciz " LMP "
msg_bt_manuf:   .asciz " fabricante "
msg_bt_addr:    .asciz " endereco "
msg_bt_nopatch: .asciz " (sem patchram .hcd: funcionalidade limitada)\n"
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
