.section .text,"ax",@progbits
// ============================================================
// USB host DWC2 (0x3F980000) + HID boot protocol, polling.
// DEFENSIVO: so inicializa com o comando `usb`; todos os
// esperas tem timeout; se falhar, a shell/GUI continuam.
// NUNCA TESTADO EM HARDWARE (sem Pi fisico disponivel).
//
// Pi 3: as portas externas estao atras do hub onboard
// (LAN9514, high-speed). Teclado/rato sao full/low-speed,
// logo precisam de split transactions via TT do hub -
// implementado em usb_xfer (HCSPLT), mas por validar.
//
// v0.7: repeticao de tecla ao manter premida (delay inicial
// 450 ms, depois a cada 40 ms = ~25/s; ver usb_poll_gui).
// SEM hotplug de proposito: enumerar so acontece no comando
// `usb`. Ligar/desligar em quente exigiria sondar o estado
// das portas do hub e re-enumerar so a porta mudada, sem
// perturbar o Ethernet LAN9514 nem o canal 0 partilhado do
// DWC2 (HID + bulk da rede), libertar endereco/slots/toggles
// do dispositivo que saiu e nao colidir enderecos com os que
// ficam. Meia-implementacao aqui arriscava partir o caminho
// HID/rede que ja existe; fica para depois do teste em
// hardware. Por agora: ligar teclado/rato e correr `usb`
// outra vez (e `net` a seguir, se a rede estava ativa).
// ============================================================

.equ USB_BASE, 0x3F980000
.equ USB_TIMEOUT, 500000

// usb_xfer: transferencia num canal 0.
//  w0=devaddr w1=endpoint w2=tipo(0 ctrl,3 intr) w3=dir_in
//  w4=mps x5=buffer w6=len w7=pid(0 D0,1 D1,3 SETUP)
//  pilha: [sp]=speed(0 HS,1 FS,2 LS) [sp+8]=hubaddr [sp+16]=porta
// Devolve w0=0 ok, !=0 erro; bytes transferidos em usb_xfer_done.
usb_xfer:
    stp     x19, x28, [sp, #-80]!
    str     x30, [sp, #64]
    // argumentos extra (antes do push estavam em sp original)
    ldr     w19, [sp, #80]          // speed
    ldr     w20, [sp, #88]          // hubaddr
    ldr     w21, [sp, #96]          // porta
    mov     w22, w0                 // dev
    mov     w23, w1                 // ep
    mov     w24, w2                 // tipo
    mov     w25, w3                 // dir
    mov     w26, w4                 // mps
    mov     x27, x5                 // buf
    mov     w28, w6                 // len
    // pid guardado em memoria (registos esgotados)
    ldr     x0, =usb_cur_pid
    str     w7, [x0]
    ldr     x9, =USB_BASE
    // limpar HCINT
    ldr     w0, =0xFFFFFFFF
    str     w0, [x9, #0x508]
    str     wzr, [x9, #0x50C]       // HCINTMSK off (polling)
    // HCSPLT
    str     wzr, [x9, #0x504]
    cbz     w20, usb_no_split
    cmp     w19, #0
    b.eq    usb_no_split            // HS nao precisa split
    mov     w0, w21                 // prtaddr
    orr     w0, w0, w20, lsl #7     // hubaddr
    orr     w0, w0, #(3 << 14)      // xactpos = all
    ldr     w1, =0x80000000
    orr     w0, w0, w1              // spltena
    str     w0, [x9, #0x504]
usb_no_split:
    // HCTSIZ: tamanho, pacotes, pid
    cbz     w28, 1f
    add     w0, w28, w26
    sub     w0, w0, #1
    udiv    w0, w0, w26             // pktcnt
    b       2f
1:  mov     w0, #1
2:  lsl     w0, w0, #19
    orr     w0, w0, w28
    ldr     x1, =usb_cur_pid
    ldr     w1, [x1]
    orr     w0, w0, w1, lsl #29
    str     w0, [x9, #0x510]
    // HCDMA: endereco de barramento (alias coerente Pi 3)
    ldr     x0, =0xC0000000
    orr     x0, x0, x27
    str     w0, [x9, #0x514]
    // HCCHAR
    mov     w0, w26                 // mps
    orr     w0, w0, w23, lsl #11    // epnum
    orr     w0, w0, w25, lsl #15    // epdir
    cmp     w19, #2
    b.ne    1f
    orr     w0, w0, #(1 << 17)      // lsdev
1:  orr     w0, w0, w24, lsl #18    // eptype
    orr     w0, w0, #(1 << 20)      // mcnt = 1
    orr     w0, w0, w22, lsl #22    // devaddr
    // oddfrm para transferencias periodicas (interrupt)
    cmp     w24, #3
    b.ne    1f
    ldr     w1, [x9, #0x408]        // HFNUM
    and     w1, w1, #1
    eor     w1, w1, #1
    orr     w0, w0, w1, lsl #29
1:  ldr     w1, =0x80000000
    orr     w0, w0, w1              // chen
    str     w0, [x9, #0x500]

    // polling HCINT com timeout; split: NYET -> complete-split
    ldr     x10, =USB_TIMEOUT
usb_xfer_wait:
    ldr     w0, [x9, #0x508]        // HCINT
    tst     w0, #1                  // xfercomp
    b.ne    usb_xfer_ok
    tst     w0, #(1 << 6)           // nyet (split)
    b.ne    usb_xfer_nyet
    tst     w0, #(1 << 1)           // chhltd
    b.ne    usb_xfer_halted
    // [net.S] bulk IN com NAK = sem dados: sair ja em vez de
    // esperar o timeout (o DWC2 pode ficar a repetir o IN).
    // So bulk IN: control/bulk OUT continuam com retry, e o
    // toggle nao avanca porque nenhum pacote foi transferido.
    cmp     w24, #2                 // tipo bulk?
    b.ne    1f
    cmp     w25, #1                 // direcao IN?
    b.ne    1f
    tst     w0, #(1 << 4)           // nak
    b.ne    usb_xfer_error
1:  subs    x10, x10, #1
    b.ne    usb_xfer_wait
    b       usb_xfer_error
usb_xfer_nyet:
    // complete-split: compsplt=1 e reativar canal
    str     w0, [x9, #0x508]
    ldr     w0, [x9, #0x504]
    orr     w0, w0, #(1 << 16)
    str     w0, [x9, #0x504]
    ldr     w0, [x9, #0x500]
    ldr     w1, =0x80000000
    orr     w0, w0, w1
    bic     w0, w0, #(1 << 30)
    str     w0, [x9, #0x500]
    ldr     x10, =USB_TIMEOUT
    b       usb_xfer_wait
usb_xfer_halted:
    tst     w0, #1
    b.ne    usb_xfer_ok
    // erros: stall(3) xacterr(7) babble(8) datatglerr(10)
    b       usb_xfer_error
usb_xfer_ok:
    // [net.S] guardar HCINT final: permite distinguir NAK/STALL
    ldr     x1, =usb_xfer_hcint
    str     w0, [x1]
    str     w0, [x9, #0x508]
    // bytes = len - restante em HCTSIZ
    ldr     w0, [x9, #0x510]
    ldr     w1, =0x7FFFF
    and     w0, w0, w1
    sub     w0, w28, w0
    ldr     x1, =usb_xfer_done
    str     w0, [x1]
    mov     w0, #0
    b       usb_xfer_ret
usb_xfer_error:
    // [net.S] guardar HCINT do erro (bit3 STALL, bit4 NAK, ...)
    ldr     x1, =usb_xfer_hcint
    str     w0, [x1]
    // desativar canal
    ldr     w0, [x9, #0x500]
    orr     w0, w0, #(1 << 30)      // chdis
    ldr     w1, =0x80000000
    orr     w0, w0, w1
    str     w0, [x9, #0x500]
    ldr     x10, =100000
1:  ldr     w0, [x9, #0x508]
    tst     w0, #(1 << 1)
    b.ne    2f
    subs    x10, x10, #1
    b.ne    1b
2:  ldr     w0, =0xFFFFFFFF
    str     w0, [x9, #0x508]
    mov     w0, #1
usb_xfer_ret:
    ldr     x30, [sp, #64]
    ldp     x19, x28, [sp], #80
    ret

// usb_control: setup ja construido em usb_setup_buf.
//  w0=dev w1=speed w2=hub w3=porta x4=data buf w5=len w6=dir_in
// Devolve w0=0 ok.
usb_control:
    stp     x19, x24, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     x23, x4
    mov     w24, w5
    ldr     x0, =usb_ctrl_dir
    str     w6, [x0]
    // SETUP stage
    sub     sp, sp, #32
    str     w20, [sp]
    str     w21, [sp, #8]
    str     w22, [sp, #16]
    mov     w0, w19
    mov     w1, #0
    mov     w2, #0
    mov     w3, #0
    mov     w4, #8
    ldr     x5, =usb_setup_buf
    mov     w6, #8
    mov     w7, #3                  // SETUP pid
    bl      usb_xfer
    add     sp, sp, #32
    cbnz    w0, usb_ctrl_fail
    cbz     w24, usb_ctrl_status
    // DATA stage, pid DATA1, mps 8 no addr0 / 64 depois
    sub     sp, sp, #32
    str     w20, [sp]
    str     w21, [sp, #8]
    str     w22, [sp, #16]
    mov     w0, w19
    mov     w1, #0
    mov     w2, #0
    ldr     x3, =usb_ctrl_dir
    ldr     w3, [x3]
    mov     w4, #64
    cbz     w19, 1f
    b       2f
1:  mov     w4, #8
2:  mov     x5, x23
    mov     w6, w24
    mov     w7, #1                  // DATA1
    bl      usb_xfer
    add     sp, sp, #32
    cbnz    w0, usb_ctrl_fail
usb_ctrl_status:
    sub     sp, sp, #32
    str     w20, [sp]
    str     w21, [sp, #8]
    str     w22, [sp, #16]
    mov     w0, w19
    mov     w1, #0
    mov     w2, #0
    ldr     x3, =usb_ctrl_dir
    ldr     w3, [x3]
    eor     w3, w3, #1              // direcao oposta
    cbz     w24, 1f
    b       2f
1:  mov     w3, #1                  // sem dados: status IN
2:  mov     w4, #64
    cbz     w19, 1f
    b       2f
1:  mov     w4, #8
2:  mov     x5, x23
    mov     w6, #0
    mov     w7, #1
    bl      usb_xfer
    add     sp, sp, #32
    cbnz    w0, usb_ctrl_fail
    mov     w0, #0
    b       usb_ctrl_ret
usb_ctrl_fail:
    mov     w0, #1
usb_ctrl_ret:
    ldr     x30, [sp, #32]
    ldp     x19, x24, [sp], #48
    ret

// make_setup: w0=bmRequestType w1=bRequest w2=wValue w3=wIndex w4=wLength
make_setup:
    ldr     x5, =usb_setup_buf
    strb    w0, [x5]
    strb    w1, [x5, #1]
    strh    w2, [x5, #2]
    strh    w3, [x5, #4]
    strh    w4, [x5, #6]
    ret

// usb_get_desc: w0=dev w1=speed w2=hub w3=porta w4=tipo<<8|indice
//               w5=len -> buffer usb_desc_buf, w0=0 ok
usb_get_desc:
    stp     x19, x23, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w5
    mov     w0, #0x80
    mov     w1, #6                  // GET_DESCRIPTOR
    mov     w2, w4
    mov     w3, #0
    mov     w4, w23
    bl      make_setup
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    ldr     x4, =usb_desc_buf
    mov     w5, w23
    mov     w6, #1
    bl      usb_control
    ldr     x30, [sp, #32]
    ldp     x19, x23, [sp], #48
    ret

// usb_set_address / set_config / set_protocol genericos:
// w0=dev w1=speed w2=hub w3=porta w4=request w5=wValue w6=wIndex
usb_std_req:
    stp     x19, x22, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w0, #0
    mov     w1, w4
    mov     w2, w5
    mov     w3, w6
    mov     w4, #0
    bl      make_setup
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    ldr     x4, =usb_desc_buf
    mov     w5, #0
    mov     w6, #0
    bl      usb_control
    ldr     x30, [sp, #32]
    ldp     x19, x22, [sp], #48
    ret

// Alimentacao USB via mailbox VideoCore (device 3 = USB HCD)
usb_power_on:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =usb_mbox_msg
    orr     x1, x0, #0xC0000000
    orr     x1, x1, #8
    ldr     x2, =MBOX_BASE
    ldr     x3, =USB_TIMEOUT
1:  ldr     w4, [x2, #0x18]
    tst     w4, #(1 << 31)
    b.eq    2f
    subs    x3, x3, #1
    b.ne    1b
    b       9f
2:  str     w1, [x2, #0x20]
    ldr     x3, =USB_TIMEOUT
3:  ldr     w4, [x2, #0x18]
    tst     w4, #(1 << 30)
    b.ne    4f
    ldr     w4, [x2, #0x00]
    and     w4, w4, #0xF
    cmp     w4, #8
    b.eq    9f
4:  subs    x3, x3, #1
    b.ne    3b
9:  ldp     x29, x30, [sp], #16
    ret

usb_core_init:
    stp     x29, x30, [sp, #-16]!
    // [net.S] nova enumeracao: limpar tabela de dispositivos
    // e marcar USB como nao pronto ate cmd_usb terminar
    ldr     x0, =usb_dev_count
    str     wzr, [x0]
    ldr     x0, =usb_ready
    str     wzr, [x0]
    // nova enumeracao: sem tecla premida nem repeticao antiga
    ldr     x0, =usb_kb_last
    str     wzr, [x0]
    ldr     x0, =usb_kb_mods
    str     wzr, [x0]
    ldr     x0, =usb_kb_err_count
    str     wzr, [x0]
    ldr     x0, =usb_alt_prev
    str     wzr, [x0]
    ldr     x0, =usb_kb_repeat_at
    str     xzr, [x0]
    bl      usb_power_on
    mov     x0, #100
    bl      delay_ms
    ldr     x9, =USB_BASE
    // forcar modo host
    ldr     w0, [x9, #0x0C]         // GUSBCFG
    bic     w0, w0, #(1 << 30)      // nao device
    orr     w0, w0, #(1 << 29)      // force host
    bic     w0, w0, #(1 << 6)       // PHY HS
    str     w0, [x9, #0x0C]
    mov     x0, #50
    bl      delay_ms
    // soft reset
    ldr     x1, =USB_TIMEOUT
1:  ldr     w0, [x9, #0x10]         // GRSTCTL
    tst     w0, #(1 << 31)          // AHB idle
    b.ne    2f
    subs    x1, x1, #1
    b.ne    1b
    b       usb_core_fail
2:  orr     w0, w0, #1              // CSFTRST
    str     w0, [x9, #0x10]
    ldr     x1, =USB_TIMEOUT
3:  ldr     w0, [x9, #0x10]
    tst     w0, #1
    b.eq    4f
    subs    x1, x1, #1
    b.ne    3b
    b       usb_core_fail
4:  mov     x0, #100
    bl      delay_ms
    // DMA ligado, sem interrupcoes globais
    mov     w0, #(1 << 5) | (3 << 1)
    str     w0, [x9, #0x08]         // GAHBCFG
    // FIFOs
    mov     w0, #1024
    str     w0, [x9, #0x24]         // GRXFSIZ
    ldr     w0, =(1024 << 16) | 1024
    str     w0, [x9, #0x28]         // GNPTXFSIZ
    ldr     w0, =(1024 << 16) | 2048
    str     w0, [x9, #0x100]        // HPTXFSIZ
    // flush FIFOs
    mov     w0, #(1 << 4)
    str     w0, [x9, #0x10]
    mov     w0, #(1 << 5) | (0x10 << 6)
    str     w0, [x9, #0x10]
    mov     x0, #10
    bl      delay_ms
    // HCFG: relogio PHY 48MHz
    mov     w0, #1
    str     w0, [x9, #0x400]
    str     wzr, [x9, #0x18]        // GINTMSK off
    str     wzr, [x9, #0x418]       // HAINTMSK off
    // HPRT: ligar alimentacao da porta raiz
    ldr     w0, [x9, #0x440]
    orr     w0, w0, #(1 << 12)      // prtpwr
    bic     w0, w0, #2
    bic     w0, w0, #4
    bic     w0, w0, #8
    bic     w0, w0, #32           // nao escrever bits W1C
    str     w0, [x9, #0x440]
    mov     x0, #200
    bl      delay_ms
    // dispositivo ligado?
    ldr     w0, [x9, #0x440]
    tst     w0, #1                  // prtconnsts
    b.eq    usb_core_fail
    // reset da porta raiz 60ms
    orr     w0, w0, #(1 << 8)
    bic     w0, w0, #2
    bic     w0, w0, #4
    bic     w0, w0, #8
    bic     w0, w0, #32
    str     w0, [x9, #0x440]
    mov     x0, #60
    bl      delay_ms
    ldr     w0, [x9, #0x440]
    bic     w0, w0, #(1 << 8)
    bic     w0, w0, #2
    bic     w0, w0, #4
    bic     w0, w0, #8
    bic     w0, w0, #32
    str     w0, [x9, #0x440]
    mov     x0, #100
    bl      delay_ms
    ldr     w0, [x9, #0x440]
    lsr     w0, w0, #17
    and     w0, w0, #3              // velocidade raiz
    ldr     x1, =usb_root_speed
    str     w0, [x1]
    mov     w0, #0
    b       usb_core_ret
usb_core_fail:
    mov     w0, #1
usb_core_ret:
    ldp     x29, x30, [sp], #16
    ret

// Parse config descriptor em usb_desc_buf (len em w0):
// procura interfaces HID boot (classe3 sub1 proto1/2) e o
// endpoint interrupt IN seguinte. Guarda em usb_kb_*/usb_mouse_*
// com dev/speed/hub/porta passados em w1..w4.
usb_parse_config:
    stp     x19, x26, [sp, #-64]!
    str     x30, [sp, #48]
    mov     w19, w0                 // len total
    mov     w20, w1                 // dev
    mov     w21, w2                 // speed
    mov     w22, w3                 // hub
    mov     w23, w4                 // porta
    ldr     x24, =usb_desc_buf
    mov     w25, #0                 // offset
    mov     w26, #0                 // proto atual (0 nenhum)
usb_parse_loop:
    add     w0, w25, #2
    cmp     w0, w19
    b.ge    usb_parse_done
    ldrb    w0, [x24, x25]          // bLength
    cbz     w0, usb_parse_done
    add     x1, x24, x25
    ldrb    w1, [x1, #1]            // bDescriptorType
    cmp     w1, #4                  // interface
    b.ne    usb_parse_ep
    mov     w26, #0
    add     x1, x24, x25
    ldrb    w2, [x1, #5]            // classe
    cmp     w2, #3
    b.ne    usb_parse_next
    ldrb    w2, [x1, #6]            // subclasse boot=1
    cmp     w2, #1
    b.ne    usb_parse_next
    ldrb    w26, [x1, #7]           // protocolo 1 kb, 2 rato
    ldrb    w2, [x1, #2]            // numero interface
    ldr     x3, =usb_cur_iface
    str     w2, [x3]
    b       usb_parse_next
usb_parse_ep:
    cmp     w1, #5                  // endpoint
    b.ne    usb_parse_next
    cbz     w26, usb_parse_next
    add     x1, x24, x25
    ldrb    w2, [x1, #2]            // endereco
    tst     w2, #0x80
    b.eq    usb_parse_next          // so IN
    ldrb    w3, [x1, #3]            // atributos
    and     w3, w3, #3
    cmp     w3, #3                  // interrupt
    b.ne    usb_parse_next
    and     w2, w2, #0xF
    ldrh    w3, [x1, #4]            // wMaxPacketSize
    cmp     w26, #1
    b.eq    usb_save_kb
    cmp     w26, #2
    b.eq    usb_save_mouse
    b       usb_parse_next
usb_save_kb:
    ldr     x0, =usb_kb_dev
    str     w20, [x0]
    ldr     x0, =usb_kb_ep
    str     w2, [x0]
    ldr     x0, =usb_kb_mps
    str     w3, [x0]
    ldr     x0, =usb_kb_speed
    str     w21, [x0]
    ldr     x0, =usb_kb_hub
    str     w22, [x0]
    ldr     x0, =usb_kb_port
    str     w23, [x0]
    ldr     x0, =usb_cur_iface
    ldr     w0, [x0]
    ldr     x1, =usb_kb_iface
    str     w0, [x1]
    mov     w26, #0
    b       usb_parse_next
usb_save_mouse:
    ldr     x0, =usb_mouse_dev
    str     w20, [x0]
    ldr     x0, =usb_mouse_ep
    str     w2, [x0]
    ldr     x0, =usb_mouse_mps
    str     w3, [x0]
    ldr     x0, =usb_mouse_speed
    str     w21, [x0]
    ldr     x0, =usb_mouse_hub
    str     w22, [x0]
    ldr     x0, =usb_mouse_port
    str     w23, [x0]
    ldr     x0, =usb_cur_iface
    ldr     w0, [x0]
    ldr     x1, =usb_mouse_iface
    str     w0, [x1]
    mov     w26, #0
usb_parse_next:
    ldrb    w0, [x24, x25]
    add     w25, w25, w0
    b       usb_parse_loop
usb_parse_done:
    ldr     x30, [sp, #48]
    ldp     x19, x26, [sp], #64
    ret

// usb_enumerate_device: w0=addr a atribuir w1=speed w2=hub w3=porta
// Devolve w0=classe do dispositivo ou -1 em erro.
usb_enumerate_device:
    stp     x19, x23, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    // device descriptor parcial no endereco 0
    mov     w0, #0
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #(1 << 8)
    mov     w5, #8
    bl      usb_get_desc
    cbnz    w0, usb_enum_fail
    // SET_ADDRESS
    mov     w0, #0
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #5
    mov     w5, w19
    mov     w6, #0
    bl      usb_std_req
    cbnz    w0, usb_enum_fail
    mov     x0, #10
    bl      delay_ms
    // device descriptor completo
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #(1 << 8)
    mov     w5, #18
    bl      usb_get_desc
    cbnz    w0, usb_enum_fail
    ldr     x0, =usb_desc_buf
    ldrb    w23, [x0, #4]           // bDeviceClass
    // [net.S] registar VID/PID/endereco na tabela de dispositivos
    // (o config descriptor abaixo sobrescreve usb_desc_buf)
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    bl      usb_dev_table_record
    // config descriptor (cabecalho, depois completo ate 256)
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #(2 << 8)
    mov     w5, #9
    bl      usb_get_desc
    cbnz    w0, usb_enum_fail
    ldr     x0, =usb_desc_buf
    ldrh    w0, [x0, #2]            // wTotalLength
    cmp     w0, #256
    b.le    1f
    mov     w0, #256
1:  ldr     x1, =usb_cfg_len
    str     w0, [x1]
    mov     w5, w0
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #(2 << 8)
    bl      usb_get_desc
    cbnz    w0, usb_enum_fail
    // SET_CONFIGURATION 1
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #9
    mov     w5, #1
    mov     w6, #0
    bl      usb_std_req
    // procurar HID (mesmo que set_config tenha falhado, tenta)
    ldr     x0, =usb_cfg_len
    ldr     w0, [x0]
    mov     w1, w19
    mov     w2, w20
    mov     w3, w21
    mov     w4, w22
    bl      usb_parse_config
    mov     w0, w23
    b       usb_enum_ret
usb_enum_fail:
    mov     w0, #-1
usb_enum_ret:
    ldr     x30, [sp, #32]
    ldp     x19, x23, [sp], #48
    ret

// [net.S] Tabela de dispositivos enumerados (max 8 entradas
// de 32 bytes), para outros drivers (ex.: Ethernet SMSC95xx
// atras do hub) encontrarem o seu dispositivo por VID:PID:
//   +0 endereco  +4 velocidade  +8 hub  +12 porta
//   +16 VID      +20 PID        +24 classe
//   +28 subclasse | protocolo<<8
// usb_dev_table_record: w0=endereco w1=velocidade w2=hub
// w3=porta; VID/PID/classe lidos de usb_desc_buf (device
// descriptor completo). Preserva x19-x28. Sem chamadas.
usb_dev_table_record:
    ldr     x4, =usb_dev_table
    ldr     x5, =usb_dev_count
    ldr     w6, [x5]                // entradas atuais
    mov     w7, #0                  // indice
1:  cmp     w7, w6
    b.ge    2f
    lsl     w8, w7, #5              // entrada = tabela + i*32
    add     x8, x4, w8, uxtw
    ldr     w9, [x8]
    cmp     w9, w0
    b.eq    3f                      // mesmo endereco: substituir
    add     w7, w7, #1
    b       1b
2:  cmp     w6, #8
    b.ge    9f                      // tabela cheia: ignorar
    lsl     w8, w6, #5
    add     x8, x4, w8, uxtw
    add     w6, w6, #1
    str     w6, [x5]
3:  str     w0, [x8]
    str     w1, [x8, #4]
    str     w2, [x8, #8]
    str     w3, [x8, #12]
    ldr     x9, =usb_desc_buf
    ldrh    w10, [x9, #8]           // idVendor
    str     w10, [x8, #16]
    ldrh    w10, [x9, #10]          // idProduct
    str     w10, [x8, #20]
    ldrb    w10, [x9, #4]           // bDeviceClass
    str     w10, [x8, #24]
    ldrb    w10, [x9, #5]           // bDeviceSubClass
    ldrb    w11, [x9, #6]           // bDeviceProtocol
    orr     w10, w10, w11, lsl #8
    str     w10, [x8, #28]
9:  ret

// Pedidos de hub: w0=hubaddr w1=request-type w2=request
// w3=wValue w4=wIndex(porta) w5=len dados IN ou 0
usb_hub_req:
    stp     x19, x21, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w5
    mov     w0, w1
    mov     w1, w2
    mov     w2, w3
    mov     w3, w4
    mov     w4, w5
    bl      make_setup
    mov     w0, w19
    mov     w1, #0                  // hub HS
    mov     w2, #0
    mov     w3, #0
    ldr     x4, =usb_desc_buf
    mov     w5, w20
    cbz     w20, 1f
    mov     w6, #1
    b       2f
1:  mov     w6, #0
2:  bl      usb_control
    ldr     x30, [sp, #16]
    ldp     x19, x21, [sp], #32
    ret

cmd_usb:
    stp     x19, x23, [sp, #-48]!
    str     x30, [sp, #32]
    ldr     x0, =msg_usb_start
    bl      print_string
    bl      usb_core_init
    cbnz    w0, usb_cmd_fail
    ldr     x0, =msg_usb_root
    bl      print_string
    ldr     x0, =usb_root_speed
    ldr     w0, [x0]
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    // enumerar dispositivo raiz como endereco 1
    mov     w0, #1
    ldr     x1, =usb_root_speed
    ldr     w1, [x1]
    mov     w2, #0
    mov     w3, #0
    bl      usb_enumerate_device
    cmp     w0, #0
    b.lt    usb_cmd_fail
    cmp     w0, #9                  // hub?
    b.ne    usb_cmd_hid_setup
    ldr     x0, =msg_usb_hub
    bl      print_string
    // hub descriptor: n portas em byte 2
    mov     w0, #1
    mov     w1, #0xA0
    mov     w2, #6
    mov     w3, #(0x29 << 8)
    mov     w4, #0
    mov     w5, #9
    bl      usb_hub_req
    cbnz    w0, usb_cmd_fail
    ldr     x0, =usb_desc_buf
    ldrb    w19, [x0, #2]           // n portas
    cmp     w19, #8
    b.le    1f
    mov     w19, #8
1:  mov     w20, #1                 // porta
    mov     w23, #2                 // proximo endereco
usb_port_loop:
    cmp     w20, w19
    b.gt    usb_cmd_hid_setup
    // SET_PORT_FEATURE PORT_POWER (8)
    mov     w0, #1
    mov     w1, #0x23
    mov     w2, #3
    mov     w3, #8
    mov     w4, w20
    mov     w5, #0
    bl      usb_hub_req
    add     w20, w20, #1
    b       usb_port_loop
usb_cmd_hid_setup:
    // (a enumeracao downstream completa esta em usb_scan_hub,
    //  chamada abaixo se houve hub)
    bl      usb_scan_hub
    bl      usb_hid_boot_setup
    ldr     x0, =usb_kb_dev
    ldr     w0, [x0]
    ldr     x1, =msg_usb_kb
    bl      usb_report_dev
    ldr     x0, =usb_mouse_dev
    ldr     w0, [x0]
    ldr     x1, =msg_usb_mouse
    bl      usb_report_dev
    mov     w0, #1
    ldr     x1, =usb_ready
    str     w0, [x1]
    ldr     x0, =msg_usb_done
    bl      print_string
    b       usb_cmd_ret
usb_cmd_fail:
    ldr     x0, =msg_usb_fail
    bl      print_string
usb_cmd_ret:
    ldr     x30, [sp, #32]
    ldp     x19, x23, [sp], #48
    ret

// usb_report_dev: w0=dev x1=rotulo
usb_report_dev:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    mov     x0, x20
    bl      print_string
    cbz     w19, 1f
    ldr     x0, =msg_usb_found
    bl      print_string
    mov     w0, w19
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    b       2f
1:  ldr     x0, =msg_usb_notfound
    bl      print_string
2:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// Varre portas do hub (endereco 1): power, status, reset,
// enumerar cada dispositivo ligado.
usb_scan_hub:
    stp     x19, x23, [sp, #-48]!
    str     x30, [sp, #32]
    // so se a raiz era hub: usb_hub_ports guardado em cmd_usb?
    // aqui reler hub descriptor de forma defensiva
    mov     w0, #1
    mov     w1, #0xA0
    mov     w2, #6
    mov     w3, #(0x29 << 8)
    mov     w4, #0
    mov     w5, #9
    bl      usb_hub_req
    cbnz    w0, usb_scan_ret
    ldr     x0, =usb_desc_buf
    ldrb    w19, [x0, #2]
    cmp     w19, #8
    b.le    1f
    mov     w19, #8
1:  mov     x0, #200
    bl      delay_ms                // power-on-good
    mov     w20, #1
    mov     w23, #2
usb_scan_loop:
    cmp     w20, w19
    b.gt    usb_scan_ret
    // GET_PORT_STATUS
    mov     w0, #1
    mov     w1, #0xA3
    mov     w2, #0
    mov     w3, #0
    mov     w4, w20
    mov     w5, #4
    bl      usb_hub_req
    cbnz    w0, usb_scan_next
    ldr     x0, =usb_desc_buf
    ldrh    w21, [x0]               // wPortStatus
    tst     w21, #1                 // ligado?
    b.eq    usb_scan_next
    // velocidade: bit9 LS, bit10 HS, senao FS
    mov     w22, #1
    tst     w21, #(1 << 9)
    b.eq    1f
    mov     w22, #2
1:  tst     w21, #(1 << 10)
    b.eq    1f
    mov     w22, #0
1:  // SET_PORT_FEATURE PORT_RESET (4)
    mov     w0, #1
    mov     w1, #0x23
    mov     w2, #3
    mov     w3, #4
    mov     w4, w20
    mov     w5, #0
    bl      usb_hub_req
    mov     x0, #100
    bl      delay_ms
    // enumerar (split se FS/LS, via hub=1)
    mov     w0, w23
    mov     w1, w22
    mov     w2, #1
    mov     w3, w20
    bl      usb_enumerate_device
    add     w23, w23, #1
usb_scan_next:
    add     w20, w20, #1
    b       usb_scan_loop
usb_scan_ret:
    ldr     x30, [sp, #32]
    ldp     x19, x23, [sp], #48
    ret

// SET_PROTOCOL boot + SET_IDLE nos HID encontrados
usb_hid_boot_setup:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =usb_kb_dev
    ldr     w0, [x0]
    cbz     w0, 1f
    ldr     x1, =usb_kb_speed
    ldr     w1, [x1]
    ldr     x2, =usb_kb_hub
    ldr     w2, [x2]
    ldr     x3, =usb_kb_port
    ldr     w3, [x3]
    ldr     x4, =usb_kb_iface
    ldr     w4, [x4]
    bl      usb_set_boot
1:  ldr     x0, =usb_mouse_dev
    ldr     w0, [x0]
    cbz     w0, 2f
    ldr     x1, =usb_mouse_speed
    ldr     w1, [x1]
    ldr     x2, =usb_mouse_hub
    ldr     w2, [x2]
    ldr     x3, =usb_mouse_port
    ldr     w3, [x3]
    ldr     x4, =usb_mouse_iface
    ldr     w4, [x4]
    bl      usb_set_boot
2:  ldp     x29, x30, [sp], #16
    ret

// usb_set_boot: w0=dev w1=speed w2=hub w3=porta w4=interface
usb_set_boot:
    stp     x19, x23, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    mov     w0, #0x21
    mov     w1, #0x0B               // SET_PROTOCOL
    mov     w2, #0                  // boot
    mov     w3, w23
    mov     w4, #0
    bl      make_setup
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    ldr     x4, =usb_desc_buf
    mov     w5, #0
    mov     w6, #0
    bl      usb_control
    mov     w0, #0x21
    mov     w1, #0x0A               // SET_IDLE
    mov     w2, #0
    mov     w3, w23
    mov     w4, #0
    bl      make_setup
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    ldr     x4, =usb_desc_buf
    mov     w5, #0
    mov     w6, #0
    bl      usb_control
    ldr     x30, [sp, #32]
    ldp     x19, x23, [sp], #48
    ret

// usb_now_ms: -> x0 = milissegundos desde o arranque
// (contador generico; o mesmo relogio do throttle do poll).
usb_now_ms:
    mrs     x0, cntpct_el0
    mrs     x1, cntfrq_el0
    mov     x2, #1000
    udiv    x1, x1, x2              // ticks por ms
    cbz     x1, 1f                  // sem frequencia: 0 (sem repeat)
    udiv    x0, x0, x1
    ret
1:  mov     x0, #0
    ret

// ------------------------------------------------------------
// Repeticao de tecla (v0.7): manter premida repete apos
// 450 ms e depois a cada 40 ms (~25/s). O teclado HID boot
// com SET_IDLE 0 so reporta mudancas: enquanto a tecla esta
// premida, o interrupt IN responde NAK (sem dados). Por isso
// a repeticao e gerada aqui, a partir do ultimo report
// conhecido + relogio, tanto em reports repetidos (teclados
// que reportam sempre) como em NAK. Erros que nao sejam NAK
// (xacterr/stall/timeout: desligado?) nao repetem; 5 seguidos
// limpam o estado p/ nao ficar tecla presa a repetir.
// Nao repetem: Esc (41) nem Alt+Tab (nao ciclar janelas sem
// querer); Tab sem Alt repete como tecla normal.
// So a primeira tecla do report e seguida (como antes):
// premir outra enquanto a primeira esta premida so conta
// quando ela passa a ser a primeira do report.
// ------------------------------------------------------------
.equ USB_KB_REPEAT_DELAY_MS, 450
.equ USB_KB_REPEAT_MS, 40

// usb_kb_note_press: w0=usage w1=modifiers x2=agora_ms.
// Arma a repeticao (ou desarma p/ Esc e Alt+Tab).
usb_kb_note_press:
    ldr     x3, =usb_kb_last
    str     w0, [x3]
    ldr     x3, =usb_kb_mods
    str     w1, [x3]
    ldr     x3, =usb_kb_err_count
    str     wzr, [x3]
    ldr     x3, =usb_kb_repeat_at
    cmp     w0, #41                 // Esc nao repete
    b.eq    1f
    cmp     w0, #0x2B               // Tab com Alt nao repete
    b.ne    2f
    mov     w4, #0x44
    tst     w1, w4
    b.ne    1f
2:  add     x2, x2, #USB_KB_REPEAT_DELAY_MS
    str     x2, [x3]
    ret
1:  str     xzr, [x3]
    ret

// usb_kb_note_release: sem tecla premida; para a repeticao.
usb_kb_note_release:
    ldr     x0, =usb_kb_last
    str     wzr, [x0]
    ldr     x0, =usb_kb_repeat_at
    str     xzr, [x0]
    ldr     x0, =usb_kb_err_count
    str     wzr, [x0]
    ret

// usb_kb_repeat_due: x0=agora_ms -> w0=1 se deve repetir ja
// (e agenda a proxima daqui a 40 ms; sem rajada de atraso
// se a GUI tiver estado parada: no maximo uma por poll).
usb_kb_repeat_due:
    ldr     x1, =usb_kb_last
    ldr     w1, [x1]
    cbz     w1, 1f
    ldr     x1, =usb_kb_repeat_at
    ldr     x2, [x1]
    cbz     x2, 1f                  // desarmado (Esc/Alt+Tab)
    cmp     x0, x2
    b.lt    1f
    add     x0, x0, #USB_KB_REPEAT_MS
    str     x0, [x1]
    mov     w0, #1
    ret
1:  mov     w0, #0
    ret

// usb_kb_emit: w0=usage w1=modifiers w2=1 se e premir novo
// (Alt+Tab so no premir; na repeticao nao cicla janelas).
usb_kb_emit:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w1                 // modifiers
    cmp     w0, #0x2B               // Tab
    b.ne    1f
    mov     w3, #0x44
    tst     w19, w3                 // com Alt?
    b.eq    1f                      // sem Alt: Tab normal
    cbz     w2, 2f                  // repeticao: nao fazer nada
    bl      gui_alttab_usb_tab
    b       2f
1:  mov     w3, #0x22
    and     w1, w19, w3             // shift
    bl      hid_to_ascii
    cbz     w0, 2f
    bl      gui_key
2:  ldp     x19, x30, [sp], #16
    ret

// Polling HID dentro da GUI (max ~100Hz). No-op sem USB.
usb_poll_gui:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    ldr     x0, =usb_ready
    ldr     w0, [x0]
    cbz     w0, usb_poll_ret
    bl      usb_now_ms
    str     x0, [sp, #32]           // agora_ms p/ a repeticao
    cbz     x0, usb_poll_mouse      // sem relogio: sem throttle
    ldr     x1, =usb_last_poll_ms
    ldr     x2, [x1]
    sub     x3, x0, x2
    cmp     x3, #10                 // max ~100Hz
    b.lt    usb_poll_ret
    str     x0, [x1]
usb_poll_mouse:
    // rato
    ldr     x0, =usb_mouse_dev
    ldr     w0, [x0]
    cbz     w0, usb_poll_kb
    ldr     x0, =usb_mouse_dev
    ldr     w0, [x0]
    ldr     x1, =usb_mouse_ep
    ldr     w1, [x1]
    ldr     x2, =usb_mouse_mps
    ldr     w4, [x2]
    cmp     w4, #8
    b.le    1f
    mov     w4, #8
1:  ldr     x2, =usb_mouse_speed
    ldr     w2, [x2]
    ldr     x3, =usb_mouse_hub
    ldr     w3, [x3]
    ldr     x5, =usb_mouse_port
    ldr     w5, [x5]
    bl      usb_hid_read            // -> usb_report_buf, w0=0 ok
    cbnz    w0, usb_poll_kb
    ldr     x0, =usb_report_buf
    ldrsb   w1, [x0, #1]            // dx
    ldrsb   w2, [x0, #2]            // dy
    lsl     w1, w1, #1
    lsl     w2, w2, #1
    cbz     w1, 1f
    b       2f
1:  cbz     w2, 3f
2:  mov     w0, w1
    mov     w1, w2
    bl      gui_move
3:  ldr     x0, =usb_report_buf
    ldrb    w0, [x0]
    and     w0, w0, #3
    ldr     x1, =usb_mouse_btn
    ldr     w2, [x1]
    str     w0, [x1]
    and     w3, w0, #1
    and     w4, w2, #1
    cbz     w3, 1f
    cbnz    w4, 1f
    stp     w0, w2, [sp, #-16]!
    bl      gui_mouse_down
    ldp     w0, w2, [sp], #16
    b       2f
1:  cbnz    w3, 2f
    cbz     w4, 2f
    stp     w0, w2, [sp, #-16]!
    bl      gui_mouse_up
    ldp     w0, w2, [sp], #16
2:  and     w3, w0, #2
    and     w4, w2, #2
    cbz     w3, usb_poll_kb
    cbnz    w4, usb_poll_kb
    bl      gui_click_right
usb_poll_kb:
    ldr     x0, =usb_kb_dev
    ldr     w0, [x0]
    cbz     w0, usb_poll_ret
    ldr     x0, =usb_kb_dev
    ldr     w0, [x0]
    ldr     x1, =usb_kb_ep
    ldr     w1, [x1]
    ldr     x2, =usb_kb_mps
    ldr     w4, [x2]
    cmp     w4, #8
    b.le    1f
    mov     w4, #8
1:  ldr     x2, =usb_kb_speed
    ldr     w2, [x2]
    ldr     x3, =usb_kb_hub
    ldr     w3, [x3]
    ldr     x5, =usb_kb_port
    ldr     w5, [x5]
    bl      usb_hid_read
    cbnz    w0, usb_kb_read_fail
    // report novo: erro consecutivo a zero
    ldr     x0, =usb_kb_err_count
    str     wzr, [x0]
    // modifier byte: bit2=LAlt bit6=RAlt (HID boot)
    ldr     x19, =usb_report_buf
    ldrb    w20, [x19]              // modifiers completos
    ldr     x0, =usb_kb_mods
    str     w20, [x0]               // p/ repeticao (shift atual)
    mov     w2, #0x44
    and     w2, w20, w2
    ldr     x0, =usb_alt_prev
    ldr     w1, [x0]
    str     w2, [x0]
    cbnz    w2, 2f
    cbz     w1, 2f
    bl      gui_alttab_usb_release  // largou o Alt: confirma
2:  // primeira tecla premida (bytes 2..7)
    mov     w21, #2
1:  cmp     w21, #8
    b.ge    usb_kb_none
    ldrb    w0, [x19, x21]
    cbnz    w0, usb_kb_key
    add     w21, w21, #1
    b       1b
usb_kb_none:
    bl      usb_kb_note_release
    b       usb_poll_ret
usb_kb_key:
    ldr     x1, =usb_kb_last
    ldr     w2, [x1]
    cmp     w0, w2
    b.eq    usb_kb_held             // mesma tecla: so repeticao
    // tecla nova (ou mudanca): armar repeticao e emitir ja
    mov     w1, w20
    ldr     x2, [sp, #32]
    str     w0, [sp, #40]           // usage (note_press mexe x0-x3)
    bl      usb_kb_note_press
    ldr     w0, [sp, #40]
    mov     w1, w20
    mov     w2, #1                  // premir novo
    bl      usb_kb_emit
    b       usb_poll_ret
usb_kb_held:
    // report repetido da mesma tecla: repetir se ja for tempo
    // (modifiers ja atualizados acima: shift a meio conta)
    ldr     x0, [sp, #32]
    bl      usb_kb_repeat_due
    cbz     w0, usb_poll_ret
    ldr     x0, =usb_kb_last
    ldr     w0, [x0]
    mov     w1, w20
    mov     w2, #0                  // repeticao
    bl      usb_kb_emit
    b       usb_poll_ret
usb_kb_read_fail:
    // Sem report novo. NAK = teclado vivo, sem mudanca (e o
    // caso normal com tecla premida): repetir pelo relogio.
    ldr     x0, =usb_xfer_hcint
    ldr     w0, [x0]
    tst     w0, #(1 << 4)           // NAK?
    b.eq    usb_kb_read_error
    ldr     x0, =usb_kb_err_count
    str     wzr, [x0]
    ldr     x0, [sp, #32]
    bl      usb_kb_repeat_due
    cbz     w0, usb_poll_ret
    ldr     x0, =usb_kb_last
    ldr     w0, [x0]
    ldr     x1, =usb_kb_mods
    ldr     w1, [x1]
    mov     w2, #0                  // repeticao
    bl      usb_kb_emit
    b       usb_poll_ret
usb_kb_read_error:
    // Erro a serio (xacterr/stall/timeout): nao repetir.
    // 5 seguidos (~50 ms de polls) = provavelmente desligado:
    // limpar estado p/ nao ficar tecla/Alt presos. O slot do
    // dispositivo fica (sem hotplug; `usb` outra vez re-enumera).
    ldr     x0, =usb_kb_err_count
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    cmp     w1, #5
    b.lt    usb_poll_ret
    bl      usb_kb_note_release
    ldr     x0, =usb_alt_prev
    ldr     w1, [x0]
    str     wzr, [x0]
    cbz     w1, usb_poll_ret
    bl      gui_alttab_usb_release
    b       usb_poll_ret

// hid_to_ascii: w0=usage, w1=shift(!=0) -> w0=ASCII/256..259/0
hid_to_ascii:
    cmp     w0, #4
    b.lt    hid_special
    cmp     w0, #29
    b.gt    hid_digits
    sub     w0, w0, #4
    add     w0, w0, #'a'
    cbz     w1, 1f
    sub     w0, w0, #32
1:  ret
hid_digits:
    cmp     w0, #30
    b.lt    hid_special
    cmp     w0, #39
    b.gt    hid_special
    sub     w2, w0, #30
    cbz     w1, 2f
    ldr     x3, =hid_shift_digits
    ldrb    w0, [x3, x2]
    ret
2:  cmp     w2, #9
    b.eq    3f
    add     w0, w2, #'1'
    ret
3:  mov     w0, #'0'
    ret
hid_special:
    cmp     w0, #40
    b.eq    hid_enter
    cmp     w0, #41
    b.eq    hid_esc
    cmp     w0, #42
    b.eq    hid_bksp
    cmp     w0, #43
    b.eq    hid_tab
    cmp     w0, #44
    b.eq    hid_space
    cmp     w0, #82
    b.eq    hid_up
    cmp     w0, #81
    b.eq    hid_down
    cmp     w0, #80
    b.eq    hid_left
    cmp     w0, #79
    b.eq    hid_right
    cmp     w0, #45
    b.lt    hid_none
    cmp     w0, #56
    b.gt    hid_none
    sub     w2, w0, #45
    cbz     w1, 1f
    ldr     x3, =hid_shift_punct
    b       2f
1:  ldr     x3, =hid_punct
2:  ldrb    w0, [x3, x2]
    ret
hid_enter: mov w0, #13
    ret
hid_esc:   mov w0, #27
    ret
hid_bksp:  mov w0, #8
    ret
hid_tab:   mov w0, #9
    ret
hid_space: mov w0, #' '
    ret
hid_up:    mov w0, #256
    ret
hid_down:  mov w0, #257
    ret
hid_left:  mov w0, #258
    ret
hid_right: mov w0, #259
    ret
hid_none:  mov w0, #0
    ret

usb_poll_ret:
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// usb_hid_read: w0=dev w1=ep w2=speed w3=hub w4=mps w5=porta
usb_hid_read:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    sub     sp, sp, #32
    str     w2, [sp]
    str     w3, [sp, #8]
    str     w5, [sp, #16]
    mov     w2, #3                  // interrupt
    mov     w3, #1                  // IN
    // w4 = mps (ja), buffer/len/pid:
    mov     w6, w4
    ldr     x5, =usb_report_buf
    // toggle DATA0/DATA1 simplificado: alterna global
    mov     w19, w0
    mov     w20, w1
    ldr     x7, =usb_hid_toggle
    ldr     w7, [x7]
    eor     w7, w7, #1
    str     w7, [x7]
    mov     w0, w19
    mov     w1, w20
    bl      usb_xfer
    add     sp, sp, #32
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

.section .rodata,"a",@progbits
hid_shift_digits: .ascii "!@#$%^&*()"
hid_punct: .byte 45,61,91,93,92,59,39,96,44,46,47
hid_shift_punct: .byte 95,43,123,125,124,58,34,126,60,62,63
msg_usb_start:  .asciz "USB: a inicializar DWC2 (pode demorar)...\n"
msg_usb_root:   .asciz "USB: porta raiz ligada, velocidade="
msg_usb_hub:    .asciz "USB: hub onboard detetado, a varrer portas...\n"
msg_usb_kb:     .asciz "USB teclado: "
msg_usb_mouse:  .asciz "USB mouse: "
msg_usb_found:  .asciz "encontrado, endereco "
msg_usb_notfound: .asciz "nao encontrado\n"
msg_usb_done:   .asciz "USB: pronto. Entra na GUI com 'gui'.\n"
msg_usb_fail:   .asciz "USB: falhou (timeout/sem dispositivo). Shell continua.\n"

.section .data,"aw",@progbits
.align 4
usb_mbox_msg:
    .word usb_mbox_end - usb_mbox_msg
    .word 0
    .word 0x00028001                // SET_POWER_STATE
    .word 8
    .word 0
    .word 3                         // device id: USB HCD
    .word 3                         // on + wait
    .word 0
usb_mbox_end:

.section .bss,"aw",@nobits
.align 4
usb_ready:      .word 0
usb_root_speed: .word 0
usb_cur_pid:    .word 0
usb_ctrl_dir:   .word 0
usb_cur_iface:  .word 0
usb_cfg_len:    .word 0
usb_xfer_done:  .word 0
usb_hid_toggle: .word 0
usb_mouse_btn:  .word 0
usb_kb_last:    .word 0
usb_kb_mods:    .word 0
usb_kb_err_count: .word 0
usb_alt_prev:   .word 0
.align 3
usb_last_poll_ms: .quad 0
usb_kb_repeat_at: .quad 0
usb_kb_dev:     .word 0
usb_kb_ep:      .word 0
usb_kb_mps:     .word 0
usb_kb_speed:   .word 0
usb_kb_hub:     .word 0
usb_kb_port:    .word 0
usb_kb_iface:   .word 0
usb_mouse_dev:  .word 0
usb_mouse_ep:   .word 0
usb_mouse_mps:  .word 0
usb_mouse_speed: .word 0
usb_mouse_hub:  .word 0
usb_mouse_port: .word 0
usb_mouse_iface: .word 0
.align 4
usb_setup_buf:  .space 64
usb_report_buf: .space 64
usb_desc_buf:   .space 512
// [net.S] HCINT da ultima transferencia e tabela de dispositivos
usb_xfer_hcint: .word 0
usb_dev_count:  .word 0
.align 4
usb_dev_table:  .space 256          // 8 entradas x 32 bytes
