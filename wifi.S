.section .text,"ax",@progbits
// ============================================================
// wifi.S - Driver Wi-Fi FullMAC Broadcom/Cypress (brcmfmac)
// por SDIO: CYW43438 (Pi 3B/Zero W, familia 43430) e
// CYW43455 (Pi 3B+/4/5, familia 43455/43456). 100% assembly
// AArch64. Desenvolvido por tiagoclc.
//
// ESTADO HONESTO (v0.12, frente C): NAO integrado ainda em
// boot.S/Makefile/net.S/settings.S e NUNCA testado em
// hardware real. O que esta provado e so o modelo Python do
// chip em tools/test_wifi_driver.py (Unicorn): enumeracao de
// cores por EROM, upload firmware+NVRAM+CLM, SDPCM com
// flow-control, BCDC ioctls/iovars, eventos escan/join/link,
// TX/RX de frames Ethernet. Constantes marcadas [HW] seguem
// o brcmfmac do Linux de memoria/documentacao e tem de ser
// confirmadas na placa (registos F1, offsets de wrapper,
// layout wl_bss_info, iovars de seguranca) antes de se dizer
// que funciona num Pi. Sem firmware do utilizador nao ha
// Wi-Fi: o chip nao tem ROM utilizavel e nao distribuimos
// blobs proprietarios (brcmfmac43430-sdio.bin/.txt/.clm_blob
// ou brcmfmac43455-sdio.* conforme a placa).
//
// PRE-REQUISITO: enumeracao SDIO ja feita (net.S wifi_probe:
// WL_ON, pinos GPIO34-39 ALT3 no Pi 3, CMD0/5/3/7, CCCR
// enable F1+F2, 4-bit, block size 512, CIS). Este driver
// comeca dai: chipcommon/backplane -> cores -> firmware ->
// SDPCM/BCDC -> scan/join/dados. No Pi 4 o controlador e o
// EMMC2 (0xFE340000) e os pinos WL sao outros; no Pi 5 o
// SDIO do Wi-Fi vive atras do RP1/PCIe: a camada SDIO
// abstrata abaixo e o sitio onde essas diferencas entram,
// este ficheiro nao toca em registos do SoC.
//
// CAMADA SDIO ABSTRATA/MOCKAVEL (wifi_drv_set_ops):
// tabela de 5 ponteiros (quadwords), ABI AAPCS, w0=0 ok:
//   +0  cmd52(x0=rw 0/1, x1=funcao, x2=endereco 17b,
//             x3=dado a escrever, x4=ptr byte lido ou 0)
//   +8  cmd53(x0=rw, x1=funcao, x2=endereco, x3=buffer,
//             x4=len, x5=incrementar endereco 0/1)
//       len pode passar 512: o adaptador real tem de fazer
//       block-mode ou partir em CMD53 byte-mode <=512 (no
//       FIFO F2 e na janela F1 partir e seguro: endereco
//       fixo/janela ja programada). Buffer com folga ate
//       multiplo de 4 (o DATA port do EMMC le palavras).
//   +16 delay_ms(x0=ms)            (0 = espera ocupada)
//   +24 now_ms() -> x0 ms monotonico (0 = contador interno)
//   +32 rx_cb(x0=frame Ethernet, x1=len) ou 0 = fila interna
// Adaptador futuro para net.S (integracao, fora daqui):
// cmd52 embrulha wifi_cmd52 (byte lido em wifi_cmd52_data),
// cmd53 embrulha wifi_cmd53 partindo len>512; delay_ms de
// sd.S e net_now_ms de net.S servem tal e qual.
//
// API PUBLICA (w0=0 ok ou codigo WIFI_E*; ver equates):
//   wifi_drv_set_ops(x0=tabela)     wifi_drv_clear()
//   wifi_drv_probe_chip()  chipcommon+EROM+cores, familia,
//                          ramsize; globals wifi_drv_chip_*
//   wifi_drv_load_firmware(x0=fw,x1=fw_len,x2=nvram,
//        x3=nvram_len,x4=clm ou 0,x5=clm_len)
//        passive(ARM/D11 em reset) -> fw na RAM base 0 ->
//        NVRAM no fim da RAM + token -> libertar ARM ->
//        esperar F2 ready -> BCDC "ver" -> preinit
//        (event_msgs, mpc=0, cur_etheraddr) -> CLM se houver
//   wifi_drv_up() / wifi_drv_down() / wifi_drv_stop()
//   wifi_drv_set_country(x0="PT")   wifi_drv_set_mac(x0=6B)
//   wifi_drv_scan(x0=timeout_ms)    escan; resultados em
//        wifi_drv_scan_results (entradas de 64B, ver abaixo)
//        e wifi_drv_scan_count; timeout mantem parciais
//   wifi_drv_join(x0=ssid,x1=ssid_len,x2=senha,x3=senha_len,
//        x4=seguranca WIFI_SEC_*,x5=timeout_ms)
//        open/WPA2-PSK/WPA3-SAE/misto; supplicant no firmware
//   wifi_drv_disconnect()
//   wifi_drv_tx(x0=frame Ethernet,x1=len)  nao bloqueia:
//        WIFI_EFLOW se sem credito SDPCM (poll e repetir)
//   wifi_drv_poll(x0=max frames) -> w0 frames processados
//        (eventos + respostas BCDC + dados p/ fila/callback)
//   wifi_drv_recv(x0=buf,x1=cap) -> w0 len ou 0 (fila interna)
//   wifi_drv_ioctl(x0=cmd,x1=set,x2=buf,x3=len,x4=timeout,
//        x5=ptr out_len ou 0)      BCDC generico
//   wifi_drv_iovar_get/set(x0=nome,x1=buf,x2=len,x3=timeout)
//   wifi_drv_get_mac(x0=saida 6B)   wifi_drv_get_rssi()
//        -> w0 dBm (negativo) ou WIFI_E* positivo em erro;
//        distinguir por wifi_drv_last_err
//   wifi_drv_status(x0=saida 64B)   estado/chip/link/contadores
// Estados wifi_drv_state: 0 off,1 probed,2 fw,3 up,
//   4 scanning,5 joining,6 linked,7 erro.
// Entrada de scan (64B): +0 ssid[33] NUL, +33 bssid[6],
//   +39 seguranca WIFI_SEC_*, +40 rssi i16, +42 chanspec u16,
//   +44 capability u16, +46 flags (bit0 ssid oculto),
//   +48 akm_mask u32, +52 cipher_mask u32, resto reservado.
// Seguranca: 0 open,1 WEP,2 WPA2-PSK,3 WPA3-SAE,
//   4 WPA2/WPA3 misto,5 enterprise/outro (join nao suportado).
// ============================================================

// ---- codigos de erro ----
.equ WIFI_OK,        0
.equ WIFI_EINVAL,    1
.equ WIFI_ENODEV,    2    // sem ops / sem chip sondado
.equ WIFI_EIO,       3    // CMD52/53 falhou
.equ WIFI_ETIMEOUT,  4
.equ WIFI_EPROTO,    5    // framing SDPCM/BCDC/evento invalido
.equ WIFI_EFLOW,     6    // sem credito SDPCM / fcmask
.equ WIFI_ENOLINK,   7    // nao esta up/linked
.equ WIFI_EFW,       8    // firmware/NVRAM invalido ou grande
.equ WIFI_ECHIP,     9    // chip/cores desconhecidos
.equ WIFI_EBCDC,     10   // firmware devolveu status de erro
.equ WIFI_EJOIN,     11   // associacao recusada/falhou
.equ WIFI_ENOSPC,    12   // fila RX cheia / scan cheio
.equ WIFI_ESEC,      13   // seguranca/senha nao suportada

.equ WIFI_SEC_OPEN,  0
.equ WIFI_SEC_WEP,   1
.equ WIFI_SEC_WPA2,  2
.equ WIFI_SEC_WPA3,  3
.equ WIFI_SEC_MIXED, 4
.equ WIFI_SEC_OTHER, 5

.equ WIFI_ST_OFF,    0
.equ WIFI_ST_PROBED, 1
.equ WIFI_ST_FW,     2
.equ WIFI_ST_UP,     3
.equ WIFI_ST_SCAN,   4
.equ WIFI_ST_JOIN,   5
.equ WIFI_ST_LINKED, 6
.equ WIFI_ST_ERROR,  7

// ---- SDIO/CCCR/F1 [HW: registos F1 conforme brcmfmac] ----
.equ WIFI_CCCR_IOE,      0x02
.equ WIFI_CCCR_IOR,      0x03
.equ WIFI_CCCR_IEN,      0x04
.equ WIFI_CCCR_INT,      0x05   // pendentes por funcao
.equ WIFI_F1_SBADDRLOW,  0x1000A  // janela backplane bits15-8
.equ WIFI_F1_SBADDRMID,  0x1000B
.equ WIFI_F1_SBADDRHIGH, 0x1000C
.equ WIFI_F1_CHIPCLKCSR, 0x1000E  // [HW]
.equ WIFI_F1_SLEEPCSR,   0x1000F  // [HW] bit0 KSO
.equ WIFI_CLK_HT_REQ,    0x10     // [HW] HT_AVAIL_REQ
.equ WIFI_CLK_HT_AVAIL,  0x80     // [HW]
.equ WIFI_BP_WINDOW,     0x8000   // porto dados F1
.equ WIFI_F2_FRAMEADDR,  0x8000   // [HW] FIFO frames F2

// ---- backplane / cores (AI/DMP) ----
.equ WIFI_CC_BASE,       0x18000000  // chipcommon
.equ WIFI_CC_EROMPTR,    0xFC        // offset eromptr [HW]
.equ WIFI_CORE_CC,       0x800
.equ WIFI_CORE_SOCRAM,   0x80E
.equ WIFI_CORE_D11,      0x812
.equ WIFI_CORE_PMU,      0x827
.equ WIFI_CORE_SDIODEV,  0x829
.equ WIFI_CORE_ARM_CM3,  0x82A
.equ WIFI_CORE_CC_B,     0x837
.equ WIFI_CORE_ARM_CR4,  0x83E
.equ WIFI_CORE_GCI,      0x840
.equ WIFI_CORE_ARM_CA7,  0x847
.equ WIFI_WRAP_IOCTL,    0x408
.equ WIFI_WRAP_IOSTAT,   0x500
.equ WIFI_WRAP_RESETCTL, 0x800
.equ WIFI_IOCTL_CLK_EN,  0x0001
.equ WIFI_IOCTL_FGC,     0x0002
.equ WIFI_IOSTAT_CLK,    0x0001      // [HW]

// ---- SDPCM ----
.equ WIFI_SDPCM_HDR,     12   // frametag4 + swheader8
.equ WIFI_CH_CONTROL,    0
.equ WIFI_CH_EVENT,      1
.equ WIFI_CH_DATA,       2
.equ WIFI_CH_GLOM,      3

// ---- BCDC / ioctls / iovars ----
.equ WIFI_BCDC_HDR,      16
.equ WIFI_BCDC_SET,      0x02
.equ WIFI_BCDC_ERROR,    0x01
.equ WIFI_WLC_UP,        2
.equ WIFI_WLC_DOWN,      3
.equ WIFI_WLC_SET_SSID,  26    // [HW]
.equ WIFI_WLC_DISASSOC,  52    // [HW]
.equ WIFI_WLC_GET_RSSI,  127   // [HW]
.equ WIFI_WLC_GET_VAR,   262
.equ WIFI_WLC_SET_VAR,   263
.equ WIFI_IOCTL_MAX,     8192
.equ WIFI_WSEC_AES,      4
.equ WIFI_WPA_AUTH_PSK2, 0x80      // WPA2-PSK [HW]
.equ WIFI_WPA_AUTH_SAE,  0x40000   // WPA3-SAE [HW]

// ---- eventos WLC_E_* ----
.equ WIFI_E_SET_SSID,    0
.equ WIFI_E_JOIN,        1
.equ WIFI_E_AUTH,        3
.equ WIFI_E_DEAUTH,      5
.equ WIFI_E_ASSOC,       7
.equ WIFI_E_DISASSOC,    11
.equ WIFI_E_LINK,        16
.equ WIFI_E_PSK_SUP,     46    // [HW]
.equ WIFI_E_IF,          54    // [HW]
.equ WIFI_E_ESCAN,       69
.equ WIFI_ESTAT_SUCCESS, 0
.equ WIFI_ESTAT_PARTIAL, 8     // [HW] escan parcial

.equ WIFI_SCAN_MAX,      32
.equ WIFI_SCAN_ENT,      64
.equ WIFI_RXQ_N,         8
.equ WIFI_RXQ_ENT,       1600
.equ WIFI_FRAME_MAX,     2048  // Ethernet + BCDC + SDPCM
.equ WIFI_RXBUF_LEN,     16384 // glom/escan grande

// ============================================================
// Utilitarios internos (nao usam pilha alem do retorno)
// ============================================================
// wmemcpy: x0=dst x1=src x2=len
wmemcpy:
    cbz     x2, 2f
    mov     x3, #0
1:  ldrb    w4, [x1, x3]
    strb    w4, [x0, x3]
    add     x3, x3, #1
    cmp     x3, x2
    b.lt    1b
2:  ret
// wmemset: x0=dst w1=byte x2=len
wmemset:
    cbz     x2, 2f
    mov     x3, #0
1:  strb    w1, [x0, x3]
    add     x3, x3, #1
    cmp     x3, x2
    b.lt    1b
2:  ret
// wstrlen: x0=str -> x0=len (teto 256)
wstrlen:
    mov     x1, #0
1:  cmp     x1, #256
    b.ge    2f
    ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     x1, x1, #1
    b       1b
2:  mov     x0, x1
    ret
// wload32be: x0=ptr -> w0 valor big-endian (eventos)
wload32be:
    ldrb    w1, [x0]
    ldrb    w2, [x0, #1]
    ldrb    w3, [x0, #2]
    ldrb    w4, [x0, #3]
    lsl     w1, w1, #24
    orr     w1, w1, w2, lsl #16
    orr     w1, w1, w3, lsl #8
    orr     w0, w1, w4
    ret
// wload16be: x0=ptr -> w0
wload16be:
    ldrb    w1, [x0]
    ldrb    w2, [x0, #1]
    lsl     w1, w1, #8
    orr     w0, w1, w2
    ret
// wcrc32: x0=buf x1=len -> w0 CRC32 IEEE (CLM) [HW formato]
wcrc32:
    movz    w2, #65535
    movk    w2, #65535, lsl #16
    mov     x3, #0
    movz    w5, #33568
    movk    w5, #60856, lsl #16
1:  cmp     x3, x1
    b.ge    3f
    ldrb    w4, [x0, x3]
    eor     w2, w2, w4
    mov     w6, #8
2:  tst     w2, #1
    lsr     w2, w2, #1
    b.eq    4f
    eor     w2, w2, w5
4:  subs    w6, w6, #1
    b.ne    2b
    add     x3, x3, #1
    b       1b
3:  mvn     w0, w2
    ret

// ============================================================
// Ops SDIO: wrappers com verificacao de tabela
// ============================================================
// wops_fn: w0=indice -> x0=ponteiro ou 0
wops_fn:
    adrp    x1, wifi_ops
    add     x1, x1, :lo12:wifi_ops
    ldr     x1, [x1]
    cbz     x1, 1f
    ldr     x0, [x1, w0, uxtw #3]
    ret
1:  mov     x0, #0
    ret

// wcmd52: x0=rw x1=func x2=addr x3=dado x4=ptr saida -> w0
wcmd52:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    stp     x1, x2, [sp, #-16]!
    stp     x3, x4, [sp, #-16]!
    mov     w0, #0
    bl      wops_fn
    cbz     x0, wcmd52_nodev
    mov     x16, x0
    ldp     x3, x4, [sp], #16
    ldp     x1, x2, [sp], #16
    mov     x0, x19
    blr     x16
    cmp     w0, #0
    mov     w0, #WIFI_EIO
    csel    w0, wzr, w0, eq
    ldp     x19, x30, [sp], #16
    ret
wcmd52_nodev:
    add     sp, sp, #32
    mov     w0, #WIFI_ENODEV
    ldp     x19, x30, [sp], #16
    ret

// wcmd53: x0=rw x1=func x2=addr x3=buf x4=len x5=inc -> w0
wcmd53:
    stp     x19, x30, [sp, #-16]!
    stp     x0, x1, [sp, #-16]!
    stp     x2, x3, [sp, #-16]!
    stp     x4, x5, [sp, #-16]!
    mov     w0, #1
    bl      wops_fn
    cbz     x0, wcmd53_nodev
    mov     x16, x0
    ldp     x4, x5, [sp], #16
    ldp     x2, x3, [sp], #16
    ldp     x0, x1, [sp], #16
    blr     x16
    cmp     w0, #0
    mov     w0, #WIFI_EIO
    csel    w0, wzr, w0, eq
    ldp     x19, x30, [sp], #16
    ret
wcmd53_nodev:
    add     sp, sp, #48
    mov     w0, #WIFI_ENODEV
    ldp     x19, x30, [sp], #16
    ret

// wdelay: x0=ms
wdelay:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    mov     w0, #2
    bl      wops_fn
    cbz     x0, 1f
    mov     x16, x0
    mov     x0, x19
    blr     x16
    ldp     x19, x30, [sp], #16
    ret
1:  // sem delay: avancar relogio interno + espera ocupada curta
    adrp    x0, wifi_fake_ms
    add     x0, x0, :lo12:wifi_fake_ms
    ldr     x1, [x0]
    add     x1, x1, x19
    str     x1, [x0]
    lsl     x19, x19, #12
2:  subs    x19, x19, #1
    b.ne    2b
    ldp     x19, x30, [sp], #16
    ret

// wnow: -> x0 ms
wnow:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #3
    bl      wops_fn
    cbz     x0, 1f
    blr     x0
    ldp     x19, x30, [sp], #16
    ret
1:  adrp    x0, wifi_fake_ms
    add     x0, x0, :lo12:wifi_fake_ms
    ldr     x1, [x0]
    add     x1, x1, #1
    str     x1, [x0]
    mov     x0, x1
    ldp     x19, x30, [sp], #16
    ret

// wdeadline: x0=timeout_ms (0=2000) -> x0 prazo absoluto
wdeadline:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    cbnz    x19, 1f
    mov     x19, #2000
1:  bl      wnow
    add     x0, x0, x19
    ldp     x19, x30, [sp], #16
    ret
// wexpired: x0=prazo -> w0=1 se passou
wexpired:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      wnow
    cmp     x0, x19
    mov     w0, #0
    b.lt    1f
    mov     w0, #1
1:  ldp     x19, x30, [sp], #16
    ret

// wset_err: w0=codigo -> w0 mesmo, guarda wifi_drv_last_err
wset_err:
    adrp    x1, wifi_drv_last_err
    add     x1, x1, :lo12:wifi_drv_last_err
    str     w0, [x1]
    ret
// wset_state: w0=estado
wset_state:
    adrp    x1, wifi_drv_state
    add     x1, x1, :lo12:wifi_drv_state
    str     w0, [x1]
    ret

// ============================================================
// API: ops / limpar estado
// ============================================================
wifi_drv_set_ops:
    cbz     x0, 1f
    adrp    x1, wifi_ops
    add     x1, x1, :lo12:wifi_ops
    str     x0, [x1]
    mov     w0, #WIFI_OK
    ret
1:  mov     w0, #WIFI_EINVAL
    b       wset_err

wifi_drv_clear:
    stp     x19, x30, [sp, #-16]!
    // zerar bloco de estado (wifi_state_begin..end)
    adrp    x0, wifi_state_begin
    add     x0, x0, :lo12:wifi_state_begin
    adrp    x1, wifi_state_end
    add     x1, x1, :lo12:wifi_state_end
    sub     x2, x1, x0
    mov     w1, #0
    bl      wmemset
    adrp    x0, wifi_bp_win
    add     x0, x0, :lo12:wifi_bp_win
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, wifi_drv_tx_max
    add     x0, x0, :lo12:wifi_drv_tx_max
    mov     w1, #1              // credito inicial p/ 1o controlo
    str     w1, [x0]
    adrp    x0, wifi_drv_rssi
    add     x0, x0, :lo12:wifi_drv_rssi
    mov     w1, #-999
    str     w1, [x0]
    ldp     x19, x30, [sp], #16
    mov     w0, #WIFI_OK
    ret

// ============================================================
// Backplane via janela F1 (como net.S wifi_bp_*)
// ============================================================
// wbp_window: x0=endereco -> programa janela se mudou
wbp_window:
    stp     x19, x30, [sp, #-16]!
    and     w19, w0, #0xFFFF8000
    adrp    x1, wifi_bp_win
    add     x1, x1, :lo12:wifi_bp_win
    ldr     w2, [x1]
    cmp     w2, w19
    b.eq    wbp_window_ok
    mov     x0, #1              // rw=1
    mov     x1, #1              // func1
    movz    x2, #10
    movk    x2, #1, lsl #16
    lsr     x3, x19, #8
    and     x3, x3, #0xFF
    mov     x4, #0
    bl      wcmd52
    cbnz    w0, wbp_window_ret
    mov     x0, #1
    mov     x1, #1
    movz    x2, #11
    movk    x2, #1, lsl #16
    lsr     x3, x19, #16
    and     x3, x3, #0xFF
    mov     x4, #0
    bl      wcmd52
    cbnz    w0, wbp_window_ret
    mov     x0, #1
    mov     x1, #1
    movz    x2, #12
    movk    x2, #1, lsl #16
    lsr     x3, x19, #24
    and     x3, x3, #0xFF
    mov     x4, #0
    bl      wcmd52
    cbnz    w0, wbp_window_ret
    adrp    x1, wifi_bp_win
    add     x1, x1, :lo12:wifi_bp_win
    str     w19, [x1]
wbp_window_ok:
    mov     w0, #WIFI_OK
wbp_window_ret:
    ldp     x19, x30, [sp], #16
    ret

// wbp_mem: x0=rw x1=endereco bp x2=buf x3=len
// Parte por fronteira de janela (32K) e blocos de 512.
wbp_mem:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0             // rw
    mov     x20, x1             // addr
    mov     x21, x2             // buf
    mov     x22, x3             // resto
wbp_mem_loop:
    cbz     x22, wbp_mem_ok
    mov     x0, x20
    bl      wbp_window
    cbnz    w0, wbp_mem_ret
    and     x23, x20, #0x7FFF
    mov     x24, #0x8000
    sub     x24, x24, x23       // ate fim da janela
    cmp     x24, x22
    csel    x24, x22, x24, gt
    cmp     x24, #512
    b.le    1f
    mov     x24, #512
1:  mov     x0, x19
    mov     x1, #1
    orr     x2, x23, #WIFI_BP_WINDOW
    mov     x3, x21
    mov     x4, x24
    mov     x5, #1              // incrementar
    bl      wcmd53
    cbnz    w0, wbp_mem_ret
    add     x20, x20, x24
    add     x21, x21, x24
    sub     x22, x22, x24
    b       wbp_mem_loop
wbp_mem_ok:
    mov     w0, #WIFI_OK
wbp_mem_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// wbp_read32: x0=addr -> w0 erro, valor em wifi_bp_tmp
wbp_read32:
    stp     x19, x30, [sp, #-16]!
    mov     x1, x0
    mov     x0, #0
    adrp    x2, wifi_bp_tmp
    add     x2, x2, :lo12:wifi_bp_tmp
    mov     x3, #4
    bl      wbp_mem
    ldp     x19, x30, [sp], #16
    ret
// wbp_write32: x0=addr w1=valor
wbp_write32:
    stp     x19, x30, [sp, #-16]!
    adrp    x2, wifi_bp_tmp
    add     x2, x2, :lo12:wifi_bp_tmp
    str     w1, [x2]
    mov     x1, x0
    mov     x0, #1
    adrp    x2, wifi_bp_tmp
    add     x2, x2, :lo12:wifi_bp_tmp
    mov     x3, #4
    bl      wbp_mem
    ldp     x19, x30, [sp], #16
    ret

// ============================================================
// Cores AI: disable/enable via wrapper [HW offsets]
// ============================================================
// wcore_disable: x0=wrapper (0 = nada) -> w0
wcore_disable:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    cbz     x19, wcore_dis_ok
    add     x0, x19, #WIFI_WRAP_RESETCTL
    bl      wbp_read32
    cbnz    w0, wcore_dis_ret
    adrp    x0, wifi_bp_tmp
    add     x0, x0, :lo12:wifi_bp_tmp
    ldr     w0, [x0]
    tst     w0, #1
    b.ne    wcore_dis_ok        // ja em reset
    add     x0, x19, #WIFI_WRAP_IOCTL
    mov     w1, #0
    bl      wbp_write32
    cbnz    w0, wcore_dis_ret
    add     x0, x19, #WIFI_WRAP_RESETCTL
    mov     w1, #1
    bl      wbp_write32
    cbnz    w0, wcore_dis_ret
    mov     x0, #1
    bl      wdelay
wcore_dis_ok:
    mov     w0, #WIFI_OK
wcore_dis_ret:
    ldp     x19, x30, [sp], #16
    ret

// wcore_enable: x0=wrapper w1=flags ioctl extra -> w0
wcore_enable:
    stp     x19, x20, [sp, #-32]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    cbz     x19, wcore_en_ok
    // se nao esta em reset, por em reset primeiro (brcmfmac)
    add     x0, x19, #WIFI_WRAP_RESETCTL
    bl      wbp_read32
    cbnz    w0, wcore_en_ret
    adrp    x0, wifi_bp_tmp
    add     x0, x0, :lo12:wifi_bp_tmp
    ldr     w0, [x0]
    tst     w0, #1
    b.ne    1f
    mov     x0, x19
    bl      wcore_disable
    cbnz    w0, wcore_en_ret
1:  add     x0, x19, #WIFI_WRAP_IOCTL
    orr     w1, w20, #(WIFI_IOCTL_FGC | WIFI_IOCTL_CLK_EN)
    bl      wbp_write32
    cbnz    w0, wcore_en_ret
    mov     x0, #1
    bl      wdelay
    add     x0, x19, #WIFI_WRAP_RESETCTL
    mov     w1, #0
    bl      wbp_write32
    cbnz    w0, wcore_en_ret
    mov     x0, #1
    bl      wdelay
    add     x0, x19, #WIFI_WRAP_IOCTL
    orr     w1, w20, #WIFI_IOCTL_CLK_EN
    bl      wbp_write32
    cbnz    w0, wcore_en_ret
    // relogio do core: best effort, aviso se nao confirmar
    mov     w21, #10
2:  add     x0, x19, #WIFI_WRAP_IOSTAT
    bl      wbp_read32
    cbnz    w0, wcore_en_ret
    adrp    x0, wifi_bp_tmp
    add     x0, x0, :lo12:wifi_bp_tmp
    ldr     w0, [x0]
    tst     w0, #WIFI_IOSTAT_CLK
    b.ne    wcore_en_ok
    mov     x0, #1
    bl      wdelay
    subs    w21, w21, #1
    b.ne    2b
    adrp    x0, wifi_drv_warn
    add     x0, x0, :lo12:wifi_drv_warn
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
wcore_en_ok:
    mov     w0, #WIFI_OK
wcore_en_ret:
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wkso_ht: KSO on + pedir relogio HT (best effort) [HW]
wkso_ht:
    stp     x19, x30, [sp, #-16]!
    // SLEEPCSR |= KSO
    mov     x0, #0
    mov     x1, #1
    movz    x2, #15
    movk    x2, #1, lsl #16
    mov     x3, #0
    adrp    x4, wifi_cmd52_byte
    add     x4, x4, :lo12:wifi_cmd52_byte
    bl      wcmd52
    cbnz    w0, wkso_ret
    adrp    x0, wifi_cmd52_byte
    add     x0, x0, :lo12:wifi_cmd52_byte
    ldrb    w3, [x0]
    orr     w3, w3, #1
    mov     x0, #1
    mov     x1, #1
    movz    x2, #15
    movk    x2, #1, lsl #16
    mov     x4, #0
    bl      wcmd52
    cbnz    w0, wkso_ret
    // CHIPCLKCSR |= HT_AVAIL_REQ, esperar HT_AVAIL (100ms)
    mov     x0, #0
    mov     x1, #1
    movz    x2, #14
    movk    x2, #1, lsl #16
    mov     x3, #0
    adrp    x4, wifi_cmd52_byte
    add     x4, x4, :lo12:wifi_cmd52_byte
    bl      wcmd52
    cbnz    w0, wkso_ret
    adrp    x0, wifi_cmd52_byte
    add     x0, x0, :lo12:wifi_cmd52_byte
    ldrb    w3, [x0]
    orr     w3, w3, #WIFI_CLK_HT_REQ
    mov     x0, #1
    mov     x1, #1
    movz    x2, #14
    movk    x2, #1, lsl #16
    mov     x4, #0
    bl      wcmd52
    cbnz    w0, wkso_ret
    mov     w19, #100
1:  mov     x0, #0
    mov     x1, #1
    movz    x2, #14
    movk    x2, #1, lsl #16
    mov     x3, #0
    adrp    x4, wifi_cmd52_byte
    add     x4, x4, :lo12:wifi_cmd52_byte
    bl      wcmd52
    cbnz    w0, wkso_ret
    adrp    x0, wifi_cmd52_byte
    add     x0, x0, :lo12:wifi_cmd52_byte
    ldrb    w0, [x0]
    tst     w0, #WIFI_CLK_HT_AVAIL
    b.ne    wkso_ok
    mov     x0, #1
    bl      wdelay
    subs    w19, w19, #1
    b.ne    1b
    adrp    x0, wifi_drv_warn
    add     x0, x0, :lo12:wifi_drv_warn   // HT nao confirmado: seguir
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
wkso_ok:
    mov     w0, #WIFI_OK
wkso_ret:
    ldp     x19, x30, [sp], #16
    ret

// ============================================================
// wifi_drv_probe_chip: chipcommon id + EROM + cores
// Formato DMP [HW]: componente tipo1, partnum bits19:8;
// endereco tipo5/13, base bits31:12, slave type bits7:6
// (0 slave, 2 swrap, 3 mwrap); fim tipo15.
// ============================================================
wifi_drv_probe_chip:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    // ops obrigatorias cmd52/cmd53
    mov     w0, #0
    bl      wops_fn
    cbz     x0, wprobe_nodev
    mov     w0, #1
    bl      wops_fn
    cbz     x0, wprobe_nodev
    bl      wkso_ht
    cbnz    w0, wprobe_ret
    // chipcommon id
    mov     x0, #0x18000000
    bl      wbp_read32
    cbnz    w0, wprobe_ret
    adrp    x0, wifi_bp_tmp
    add     x0, x0, :lo12:wifi_bp_tmp
    ldr     w19, [x0]           // registo id completo
    and     w20, w19, #0xFFFF   // chip id bruto
    lsr     w21, w19, #16
    and     w21, w21, #0xF      // revisao
    adrp    x0, wifi_drv_chip_id
    add     x0, x0, :lo12:wifi_drv_chip_id
    str     w20, [x0]
    adrp    x0, wifi_drv_chip_rev
    add     x0, x0, :lo12:wifi_drv_chip_rev
    str     w21, [x0]
    // familia + ramsize (brcmfmac chip table) [HW]
    mov     w22, #0             // familia
    mov     w23, #0             // ramsize
    movz    w0, #17200
    cmp     w20, w0
    b.ne    1f
    mov     w22, #43430         // CYW43438 Pi3B/ZeroW
    mov     w23, #0x80000
    b       wprobe_family
1:  movz    w0, #17221
    cmp     w20, w0
    b.ne    2f
    mov     w22, #43455         // CYW43455 Pi3B+/4/5
    cmp     w21, #9
    b.ne    11f
    mov     w22, #43456
11: mov     w23, #0xC0000
    b       wprobe_family
2:  movz    w0, #17206
    cmp     w20, w0
    b.ne    wprobe_unknown
    mov     w22, #43436         // Zero 2W [HW confirmar]
    mov     w23, #0x80000
wprobe_family:
    adrp    x0, wifi_drv_chip_family
    add     x0, x0, :lo12:wifi_drv_chip_family
    str     w22, [x0]
    adrp    x0, wifi_drv_ramsize
    add     x0, x0, :lo12:wifi_drv_ramsize
    str     w23, [x0]
    // EROM pointer
    movz    x0, #252
    movk    x0, #6144, lsl #16
    bl      wbp_read32
    cbnz    w0, wprobe_ret
    adrp    x0, wifi_bp_tmp
    add     x0, x0, :lo12:wifi_bp_tmp
    ldr     w24, [x0]           // cursor EROM
    cbz     w24, wprobe_unknown
    mov     w25, #0             // partnum atual
    mov     w26, #128           // teto de descritores
wprobe_erom:
    cbz     w26, wprobe_erom_done
    sub     w26, w26, #1
    mov     x0, x24
    bl      wbp_read32
    cbnz    w0, wprobe_ret
    adrp    x0, wifi_bp_tmp
    add     x0, x0, :lo12:wifi_bp_tmp
    ldr     w19, [x0]           // descritor
    add     w24, w24, #4
    and     w0, w19, #0xF       // tipo
    cmp     w0, #0xF
    b.eq    wprobe_erom_done
    cmp     w0, #1
    b.eq    wprobe_comp
    cmp     w0, #5
    b.eq    wprobe_addr
    cmp     w0, #0xD
    b.eq    wprobe_addr_gt32
    b       wprobe_erom          // descritor desconhecido: saltar
wprobe_comp:
    lsr     w25, w19, #8
    and     w25, w25, #0xFFF    // partnum
    add     w24, w24, #4        // 2a palavra (fabricante etc)
    b       wprobe_erom
wprobe_addr_gt32:
    add     w24, w24, #4        // palavra alta extra [HW]
wprobe_addr:
    and     w20, w19, #0xFFFFF000   // base
    lsr     w21, w19, #6
    and     w21, w21, #3        // slave type
    cmp     w21, #1
    b.eq    wprobe_erom         // bridge: ignorar
    // escolher destino conforme partnum+tipo
    mov     x0, #0              // ptr destino
    cmp     w25, #WIFI_CORE_CC
    b.ne    1f
    adrp    x0, wifi_core_cc
    add     x0, x0, :lo12:wifi_core_cc
    b       wprobe_store
1:  cmp     w25, #WIFI_CORE_SOCRAM
    b.ne    2f
    adrp    x0, wifi_core_socram
    add     x0, x0, :lo12:wifi_core_socram
    b       wprobe_store
2:  cmp     w25, #WIFI_CORE_D11
    b.ne    3f
    adrp    x0, wifi_core_d11
    add     x0, x0, :lo12:wifi_core_d11
    b       wprobe_store
3:  cmp     w25, #WIFI_CORE_SDIODEV
    b.ne    4f
    adrp    x0, wifi_core_sdiodev
    add     x0, x0, :lo12:wifi_core_sdiodev
    b       wprobe_store
4:  cmp     w25, #WIFI_CORE_PMU
    b.ne    5f
    adrp    x0, wifi_core_pmu
    add     x0, x0, :lo12:wifi_core_pmu
    b       wprobe_store
5:  cmp     w25, #WIFI_CORE_ARM_CM3
    b.eq    wprobe_arm
    cmp     w25, #WIFI_CORE_ARM_CR4
    b.eq    wprobe_arm
    cmp     w25, #WIFI_CORE_ARM_CA7
    b.ne    wprobe_erom
wprobe_arm:
    adrp    x0, wifi_drv_arm_core_id
    add     x0, x0, :lo12:wifi_drv_arm_core_id
    str     w25, [x0]
    adrp    x0, wifi_core_arm
    add     x0, x0, :lo12:wifi_core_arm
wprobe_store:
    // cada core guarda base(+0) e wrapper(+4)
    cmp     w21, #2
    b.ne    1f
    add     x0, x0, #4          // swrap
    b       2f
1:  cmp     w21, #0
    b.ne    wprobe_erom         // mwrap/outro: ignorar
2:  str     w20, [x0]
    b       wprobe_erom
wprobe_erom_done:
    // ARM + D11 obrigatorios; SOCRAM desejavel
    adrp    x0, wifi_core_arm
    add     x0, x0, :lo12:wifi_core_arm
    ldr     w0, [x0, #4]        // wrapper ARM
    cbz     w0, wprobe_unknown
    adrp    x0, wifi_core_d11
    add     x0, x0, :lo12:wifi_core_d11
    ldr     w0, [x0, #4]
    cbz     w0, wprobe_unknown
    mov     w0, #WIFI_ST_PROBED
    bl      wset_state
    mov     w0, #WIFI_OK
    b       wprobe_ret
wprobe_nodev:
    mov     w0, #WIFI_ENODEV
    b       wprobe_err
wprobe_unknown:
    mov     w0, #WIFI_ECHIP
wprobe_err:
    bl      wset_err
wprobe_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ============================================================
// SDPCM: framing + flow-control (creditos por janela)
// Cabecalho 12B: len u16 LE, ~len u16 LE, seq u8, canal u8,
// nextlen u8, doffset u8, fcmask u8, janela u8, reservado u16.
// O dongle anuncia em cada frame RX a janela (tx_max): o host
// so pode enviar seq != tx_max (mod 256); fcmask bit0 trava
// dados. Credito inicial 1 para o primeiro controlo [HW].
// ============================================================
// wsdpcm_send: w0=canal x1=len payload (em wifi_tx_buf+12)
wsdpcm_send:
    stp     x19, x20, [sp, #-32]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0             // canal
    mov     x20, x1             // payload len
    add     x21, x20, #WIFI_SDPCM_HDR   // total
    cmp     x21, #WIFI_FRAME_MAX
    b.gt    wsdpcm_einval
    // credito
    adrp    x0, wifi_drv_tx_seq
    add     x0, x0, :lo12:wifi_drv_tx_seq
    ldr     w0, [x0]
    adrp    x1, wifi_drv_tx_max
    add     x1, x1, :lo12:wifi_drv_tx_max
    ldr     w1, [x1]
    cmp     w0, w1
    b.eq    wsdpcm_eflow
    cmp     w19, #WIFI_CH_DATA
    b.ne    1f
    adrp    x0, wifi_fcmask
    add     x0, x0, :lo12:wifi_fcmask
    ldr     w0, [x0]
    tst     w0, #1
    b.ne    wsdpcm_eflow
1:  adrp    x0, wifi_tx_buf
    add     x0, x0, :lo12:wifi_tx_buf
    strh    w21, [x0]           // len
    mvn     w1, w21
    strh    w1, [x0, #2]        // ~len
    adrp    x1, wifi_drv_tx_seq
    add     x1, x1, :lo12:wifi_drv_tx_seq
    ldr     w2, [x1]
    strb    w2, [x0, #4]        // seq
    strb    w19, [x0, #5]       // canal
    strb    wzr, [x0, #6]       // nextlen
    mov     w2, #WIFI_SDPCM_HDR
    strb    w2, [x0, #7]        // doffset
    str     wzr, [x0, #8]       // fcmask/janela/reservado
    mov     x0, #1              // rw=1
    mov     x1, #2              // func2
    mov     x2, #WIFI_F2_FRAMEADDR
    adrp    x3, wifi_tx_buf
    add     x3, x3, :lo12:wifi_tx_buf
    mov     x4, x21
    mov     x5, #0              // FIFO: sem incrementar
    bl      wcmd53
    cbnz    w0, wsdpcm_ret
    adrp    x0, wifi_drv_tx_seq
    add     x0, x0, :lo12:wifi_drv_tx_seq
    ldr     w1, [x0]
    add     w1, w1, #1
    and     w1, w1, #0xFF
    str     w1, [x0]
    adrp    x0, wifi_drv_tx_frames
    add     x0, x0, :lo12:wifi_drv_tx_frames
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w0, #WIFI_OK
    b       wsdpcm_ret
wsdpcm_einval:
    mov     w0, #WIFI_EINVAL
    b       wsdpcm_err
wsdpcm_eflow:
    mov     w0, #WIFI_EFLOW
wsdpcm_err:
    bl      wset_err
wsdpcm_ret:
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wwait_credit: x0=prazo -> w0 0 se ha credito p/ controlo
wwait_credit:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
1:  adrp    x0, wifi_drv_tx_seq
    add     x0, x0, :lo12:wifi_drv_tx_seq
    ldr     w0, [x0]
    adrp    x1, wifi_drv_tx_max
    add     x1, x1, :lo12:wifi_drv_tx_max
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    wwait_ok
    bl      wpoll_one
    cmp     w0, #1
    b.eq    1b                  // processou: reavaliar credito
    mov     x0, x19
    bl      wexpired
    cbnz    w0, wwait_timeout
    mov     x0, #1
    bl      wdelay
    b       1b
wwait_ok:
    mov     w0, #WIFI_OK
    b       wwait_ret
wwait_timeout:
    mov     w0, #WIFI_ETIMEOUT
    bl      wset_err
wwait_ret:
    ldp     x19, x30, [sp], #16
    ret

// ============================================================
// RX: poll F2 gated por interrupcao SDIO pendente (CCCR 0x05
// bit2). [HW] Se o in-band interrupt nao chegar no Pi, a
// integracao tem de trocar isto por OOB/intstatus do core
// SDIOD; ler o FIFO vazio as cegas pode dessincronizar.
// ============================================================
// wpoll_one -> w0: 1 frame, 0 nenhum, >1 codigo WIFI_E*
wpoll_one:
    stp     x19, x20, [sp, #-32]!
    stp     x21, x30, [sp, #16]
    mov     x0, #0
    mov     x1, #0              // func0 CCCR
    mov     x2, #WIFI_CCCR_INT
    mov     x3, #0
    adrp    x4, wifi_cmd52_byte
    add     x4, x4, :lo12:wifi_cmd52_byte
    bl      wcmd52
    cbnz    w0, wpoll_ret
    adrp    x0, wifi_cmd52_byte
    add     x0, x0, :lo12:wifi_cmd52_byte
    ldrb    w0, [x0]
    tst     w0, #4              // F2 pendente
    b.eq    wpoll_none
    // cabecalho SDPCM
    mov     x0, #0
    mov     x1, #2
    mov     x2, #WIFI_F2_FRAMEADDR
    adrp    x3, wifi_rx_buf
    add     x3, x3, :lo12:wifi_rx_buf
    mov     x4, #WIFI_SDPCM_HDR
    mov     x5, #0
    bl      wcmd53
    cbnz    w0, wpoll_ret
    adrp    x0, wifi_rx_buf
    add     x0, x0, :lo12:wifi_rx_buf
    ldrh    w19, [x0]           // len total
    ldrh    w1, [x0, #2]
    mvn     w1, w1
    and     w1, w1, #0xFFFF
    cmp     w1, w19
    b.ne    wpoll_proto
    cmp     w19, #WIFI_SDPCM_HDR
    b.lt    wpoll_proto
    mov     w1, #16384
    cmp     w19, w1
    b.gt    wpoll_drain
    sub     x20, x19, #WIFI_SDPCM_HDR
    cbz     x20, wpoll_process
    mov     x0, #0
    mov     x1, #2
    mov     x2, #WIFI_F2_FRAMEADDR
    adrp    x3, wifi_rx_buf
    add     x3, x3, :lo12:wifi_rx_buf
    add     x3, x3, #WIFI_SDPCM_HDR
    mov     x4, x20
    mov     x5, #0
    bl      wcmd53
    cbnz    w0, wpoll_ret
wpoll_process:
    adrp    x0, wifi_rx_buf
    add     x0, x0, :lo12:wifi_rx_buf
    mov     x1, x19
    bl      wsdpcm_process
    cbnz    w0, wpoll_ret
    mov     w0, #1
    b       wpoll_ret
wpoll_drain:
    // frame valido mas maior que wifi_rx_buf: drenar o resto
    // em blocos e contar erro, sem dessincronizar o FIFO F2
    sub     x20, x19, #WIFI_SDPCM_HDR
1:  cbz     x20, wpoll_proto
    mov     x21, x20
    cmp     x21, #WIFI_RXBUF_LEN
    b.le    2f
    mov     x21, #16384
2:  mov     x0, #0
    mov     x1, #2
    mov     x2, #WIFI_F2_FRAMEADDR
    adrp    x3, wifi_rx_buf
    add     x3, x3, :lo12:wifi_rx_buf
    mov     x4, x21
    mov     x5, #0
    bl      wcmd53
    cbnz    w0, wpoll_ret
    sub     x20, x20, x21
    b       1b
wpoll_none:
    mov     w0, #0
    b       wpoll_ret
wpoll_proto:
    adrp    x0, wifi_drv_rx_errors
    add     x0, x0, :lo12:wifi_drv_rx_errors
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w0, #WIFI_EPROTO
    bl      wset_err
wpoll_ret:
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wsdpcm_process: x0=frame x1=len -> w0 erro
wsdpcm_process:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0             // frame
    mov     x20, x1             // len
    ldrh    w0, [x19]
    cmp     x0, x20
    b.ne    wsdpcm_p_proto
    ldrh    w0, [x19, #2]
    mvn     w0, w0
    and     w0, w0, #0xFFFF
    cmp     x0, x20
    b.ne    wsdpcm_p_proto
    ldrb    w21, [x19, #5]      // canal
    and     w21, w21, #0xF
    ldrb    w22, [x19, #7]      // doffset
    cmp     w22, #WIFI_SDPCM_HDR
    b.lt    wsdpcm_p_proto
    cmp     x22, x20
    b.gt    wsdpcm_p_proto
    // janela/fcmask sempre atualizam flow-control TX
    ldrb    w0, [x19, #9]       // janela
    adrp    x1, wifi_drv_tx_max
    add     x1, x1, :lo12:wifi_drv_tx_max
    str     w0, [x1]
    ldrb    w0, [x19, #8]       // fcmask
    adrp    x1, wifi_fcmask
    add     x1, x1, :lo12:wifi_fcmask
    str     w0, [x1]
    cmp     w21, #WIFI_CH_GLOM
    b.eq    wsdpcm_p_glom
    // sequencia RX (glom: so subframes contam [HW])
    ldrb    w0, [x19, #4]
    adrp    x1, wifi_drv_rx_seq
    add     x1, x1, :lo12:wifi_drv_rx_seq
    ldr     w2, [x1]
    cmp     w0, w2
    b.eq    1f
    adrp    x3, wifi_drv_rx_errors
    add     x3, x3, :lo12:wifi_drv_rx_errors
    ldr     w4, [x3]
    add     w4, w4, #1
    str     w4, [x3]            // dessincronia: contar, aceitar
1:  add     w0, w0, #1
    and     w0, w0, #0xFF
    str     w0, [x1]
    add     x23, x19, x22       // payload
    sub     x24, x20, x22       // payload len
    cmp     w21, #WIFI_CH_CONTROL
    b.eq    wsdpcm_p_control
    cmp     w21, #WIFI_CH_EVENT
    b.eq    wsdpcm_p_event
    cmp     w21, #WIFI_CH_DATA
    b.eq    wsdpcm_p_data
    b       wsdpcm_p_proto
wsdpcm_p_control:
    mov     x0, x23
    mov     x1, x24
    bl      wbcdc_resp_store
    b       wsdpcm_p_ret
wsdpcm_p_event:
    mov     x0, x23
    mov     x1, x24
    bl      wevent_process
    b       wsdpcm_p_ret
wsdpcm_p_data:
    mov     x0, x23
    mov     x1, x24
    bl      wdata_rx
    b       wsdpcm_p_ret
wsdpcm_p_glom:
    mov     x23, x22            // offset subframe
wsdpcm_glom_loop:
    add     x0, x23, #WIFI_SDPCM_HDR
    cmp     x0, x20
    b.gt    wsdpcm_p_ok
    add     x0, x19, x23
    ldrh    w24, [x0]           // sublen
    cmp     w24, #WIFI_SDPCM_HDR
    b.lt    wsdpcm_p_proto
    add     x0, x23, x24
    cmp     x0, x20
    b.gt    wsdpcm_p_proto
    add     x0, x19, x23
    mov     x1, x24
    bl      wsdpcm_process      // recursao (profundidade 1)
    cbnz    w0, wsdpcm_p_ret
    add     x24, x24, #3        // alinhar subframe a 4 [HW]
    and     x24, x24, #~3
    add     x23, x23, x24
    b       wsdpcm_glom_loop
wsdpcm_p_ok:
    mov     w0, #WIFI_OK
    b       wsdpcm_p_ret
wsdpcm_p_proto:
    adrp    x0, wifi_drv_rx_errors
    add     x0, x0, :lo12:wifi_drv_rx_errors
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w0, #WIFI_EPROTO
    bl      wset_err
wsdpcm_p_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// wbcdc_resp_store: x0=payload BCDC x1=len
wbcdc_resp_store:
    stp     x19, x20, [sp, #-32]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #WIFI_BCDC_HDR
    b.lt    wbcdc_store_proto
    cmp     x20, #WIFI_IOCTL_MAX
    b.le    1f
    mov     x20, #WIFI_IOCTL_MAX
1:  adrp    x0, wifi_bcdc_resp
    add     x0, x0, :lo12:wifi_bcdc_resp
    mov     x1, x19
    mov     x2, x20
    bl      wmemcpy
    adrp    x0, wifi_bcdc_resp_len
    add     x0, x0, :lo12:wifi_bcdc_resp_len
    str     w20, [x0]
    ldr     w0, [x19, #8]       // flags
    adrp    x1, wifi_bcdc_resp_flags
    add     x1, x1, :lo12:wifi_bcdc_resp_flags
    str     w0, [x1]
    lsr     w0, w0, #16         // req id
    adrp    x1, wifi_bcdc_resp_id
    add     x1, x1, :lo12:wifi_bcdc_resp_id
    str     w0, [x1]
    ldr     w0, [x19, #12]      // status
    adrp    x1, wifi_bcdc_resp_status
    add     x1, x1, :lo12:wifi_bcdc_resp_status
    str     w0, [x1]
    mov     w0, #WIFI_OK
    b       wbcdc_store_ret
wbcdc_store_proto:
    mov     w0, #WIFI_EPROTO
    bl      wset_err
wbcdc_store_ret:
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wdata_rx: x0=payload (BCDC hdr + Ethernet) x1=len
wdata_rx:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #18            // BCDC4 + Ethernet14 minimo
    b.lt    wdata_proto
    ldrb    w0, [x19, #3]       // data_offset (dwords [HW])
    lsl     x21, x0, #2
    add     x21, x21, #4        // inicio frame Ethernet
    cmp     x21, x20
    b.ge    wdata_proto
    sub     x22, x20, x21       // len Ethernet
    cmp     x22, #14
    b.lt    wdata_proto
    cmp     x22, #(WIFI_RXQ_ENT - 8)
    b.gt    wdata_proto
    adrp    x0, wifi_drv_rx_frames
    add     x0, x0, :lo12:wifi_drv_rx_frames
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    // callback se houver
    mov     w0, #4
    bl      wops_fn
    cbz     x0, wdata_queue
    mov     x16, x0
    add     x0, x19, x21
    mov     x1, x22
    blr     x16
    mov     w0, #WIFI_OK
    b       wdata_ret
wdata_queue:
    adrp    x0, wifi_rxq_head
    add     x0, x0, :lo12:wifi_rxq_head
    ldr     w1, [x0]
    adrp    x0, wifi_rxq_tail
    add     x0, x0, :lo12:wifi_rxq_tail
    ldr     w2, [x0]
    add     w3, w1, #1
    and     w3, w3, #(WIFI_RXQ_N - 1)
    cmp     w3, w2
    b.eq    wdata_full
    // slot = head * WIFI_RXQ_ENT ; +0 len, +8 dados
    mov     x0, #WIFI_RXQ_ENT
    mul     x0, x0, x1
    adrp    x4, wifi_rxq
    add     x4, x4, :lo12:wifi_rxq
    add     x0, x0, x4
    str     w22, [x0]
    add     x0, x0, #8
    add     x1, x19, x21
    mov     x2, x22
    str     w3, [sp, #40]       // wmemcpy destroi x3
    bl      wmemcpy
    ldr     w3, [sp, #40]
    adrp    x0, wifi_rxq_head
    add     x0, x0, :lo12:wifi_rxq_head
    str     w3, [x0]
    mov     w0, #WIFI_OK
    b       wdata_ret
wdata_full:
    adrp    x0, wifi_drv_rx_drops
    add     x0, x0, :lo12:wifi_drv_rx_drops
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w0, #WIFI_ENOSPC
    bl      wset_err
    b       wdata_ret
wdata_proto:
    adrp    x0, wifi_drv_rx_errors
    add     x0, x0, :lo12:wifi_drv_rx_errors
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w0, #WIFI_EPROTO
    bl      wset_err
wdata_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// wifi_drv_poll: x0=max frames -> w0 processados
wifi_drv_poll:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    cbnz    x19, 1f
    mov     x19, #16
1:  mov     x20, #0
2:  cmp     x20, x19
    b.ge    3f
    bl      wpoll_one
    cmp     w0, #1
    b.ne    3f
    add     x20, x20, #1
    b       2b
3:  mov     w0, w20
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wifi_drv_recv: x0=buf x1=cap -> w0 len ou 0
wifi_drv_recv:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    adrp    x0, wifi_rxq_tail
    add     x0, x0, :lo12:wifi_rxq_tail
    ldr     w21, [x0]
    adrp    x0, wifi_rxq_head
    add     x0, x0, :lo12:wifi_rxq_head
    ldr     w0, [x0]
    cmp     w21, w0
    b.eq    wrecv_none
    mov     x0, #WIFI_RXQ_ENT
    mul     x0, x0, x21
    adrp    x1, wifi_rxq
    add     x1, x1, :lo12:wifi_rxq
    add     x0, x0, x1          // slot
    ldr     w2, [x0]            // len
    cmp     x2, x20
    csel    x2, x20, x2, gt     // truncar a cap (dito: len<=cap)
    str     x2, [sp, #32]
    add     x1, x0, #8
    mov     x0, x19
    bl      wmemcpy
    add     w21, w21, #1
    and     w21, w21, #(WIFI_RXQ_N - 1)
    adrp    x0, wifi_rxq_tail
    add     x0, x0, :lo12:wifi_rxq_tail
    str     w21, [x0]
    ldr     w0, [sp, #32]
    b       wrecv_ret
wrecv_none:
    mov     w0, #0
wrecv_ret:
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ============================================================
// BCDC: ioctl/iovar sobre canal de controlo SDPCM.
// Mensagem 16B LE: cmd, len, flags(id<<16|ifidx<<12|set<<1),
// status. Resposta casa pelo id; eventos/dados que cheguem
// durante a espera sao despachados (nao se perdem).
// ============================================================
// wbcdc: x0=cmd x1=set x2=buf x3=len x4=timeout x5=out_len ptr
wbcdc:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0             // cmd
    mov     w20, w1             // set
    mov     x21, x2             // buf
    mov     x22, x3             // len
    mov     x23, x5             // out_len ptr
    mov     x0, x4
    bl      wdeadline
    mov     x24, x0             // prazo
    movz    x0, #8176
    cmp     x22, x0
    b.gt    wbcdc_einval
    cbz     x21, 1f
    b       2f
1:  cbnz    x22, wbcdc_einval
2:  // montar mensagem em wifi_tx_buf+12
    adrp    x0, wifi_tx_buf
    add     x0, x0, :lo12:wifi_tx_buf
    add     x0, x0, #WIFI_SDPCM_HDR
    str     w19, [x0]
    str     w22, [x0, #4]
    adrp    x1, wifi_bcdc_reqid
    add     x1, x1, :lo12:wifi_bcdc_reqid
    ldr     w2, [x1]
    add     w2, w2, #1
    and     w2, w2, #0xFFFF
    cbnz    w2, 3f
    mov     w2, #1
3:  str     w2, [x1]
    mov     w25, w2             // req id
    lsl     w2, w2, #16
    cbz     w20, 4f
    orr     w2, w2, #WIFI_BCDC_SET
4:  str     w2, [x0, #8]        // flags (ifidx 0)
    str     wzr, [x0, #12]      // status
    cbz     x22, 5f
    add     x0, x0, #WIFI_BCDC_HDR
    mov     x1, x21
    mov     x2, x22
    bl      wmemcpy
5:  adrp    x0, wifi_bcdc_resp_id
    add     x0, x0, :lo12:wifi_bcdc_resp_id
    mov     w1, #-1
    str     w1, [x0]
    // enviar (esperar credito se preciso)
wbcdc_send:
    mov     w0, #WIFI_CH_CONTROL
    add     x1, x22, #WIFI_BCDC_HDR
    bl      wsdpcm_send
    cbz     w0, wbcdc_wait
    cmp     w0, #WIFI_EFLOW
    b.ne    wbcdc_ret
    mov     x0, x24
    bl      wwait_credit
    cbnz    w0, wbcdc_ret
    b       wbcdc_send
wbcdc_wait:
    adrp    x0, wifi_bcdc_resp_id
    add     x0, x0, :lo12:wifi_bcdc_resp_id
    ldr     w0, [x0]
    cmp     w0, w25
    b.eq    wbcdc_got
    bl      wpoll_one
    cmp     w0, #1
    b.eq    wbcdc_wait
    mov     x0, x24
    bl      wexpired
    cbnz    w0, wbcdc_timeout
    mov     x0, #1
    bl      wdelay
    b       wbcdc_wait
wbcdc_got:
    adrp    x0, wifi_bcdc_resp_status
    add     x0, x0, :lo12:wifi_bcdc_resp_status
    ldr     w26, [x0]
    adrp    x0, wifi_drv_last_bcdc_status
    add     x0, x0, :lo12:wifi_drv_last_bcdc_status
    str     w26, [x0]
    adrp    x0, wifi_bcdc_resp_flags
    add     x0, x0, :lo12:wifi_bcdc_resp_flags
    ldr     w0, [x0]
    tst     w0, #WIFI_BCDC_ERROR
    b.ne    wbcdc_status_err
    cbnz    w26, wbcdc_status_err
    adrp    x0, wifi_bcdc_resp_len
    add     x0, x0, :lo12:wifi_bcdc_resp_len
    ldr     w0, [x0]
    sub     x26, x0, #WIFI_BCDC_HDR   // payload len
    cmp     x26, #0
    csel    x26, xzr, x26, lt
    cbz     x23, 6f
    str     w26, [x23]
6:  cbz     x21, wbcdc_ok
    cmp     x26, x22
    csel    x2, x22, x26, gt
    mov     x0, x21
    adrp    x1, wifi_bcdc_resp
    add     x1, x1, :lo12:wifi_bcdc_resp
    add     x1, x1, #WIFI_BCDC_HDR
    bl      wmemcpy
wbcdc_ok:
    mov     w0, #WIFI_OK
    b       wbcdc_ret
wbcdc_status_err:
    mov     w0, #WIFI_EBCDC
    b       wbcdc_err
wbcdc_timeout:
    mov     w0, #WIFI_ETIMEOUT
    b       wbcdc_err
wbcdc_einval:
    mov     w0, #WIFI_EINVAL
wbcdc_err:
    bl      wset_err
wbcdc_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// wiovar: x0=nome x1=set x2=data x3=len x4=timeout x5=out ptr
wiovar:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0             // nome
    mov     w20, w1             // set
    mov     x21, x2             // data
    mov     x22, x3             // len
    mov     x23, x4             // timeout
    mov     x24, x5             // out ptr
    mov     x0, x19
    bl      wstrlen
    mov     x25, x0             // nome len
    add     x0, x25, #1
    add     x0, x0, x22
    movz    x1, #8176
    cmp     x0, x1
    b.gt    wiovar_einval
    adrp    x0, wifi_iovar_buf
    add     x0, x0, :lo12:wifi_iovar_buf
    mov     x1, x19
    mov     x2, x25
    bl      wmemcpy
    adrp    x0, wifi_iovar_buf
    add     x0, x0, :lo12:wifi_iovar_buf
    add     x0, x0, x25
    strb    wzr, [x0]
    cbz     x22, 1f
    cbz     x21, 1f
    add     x0, x0, #1
    mov     x1, x21
    mov     x2, x22
    bl      wmemcpy
1:  cbz     w20, 2f
    mov     w0, #WIFI_WLC_SET_VAR
    b       3f
2:  mov     w0, #WIFI_WLC_GET_VAR
3:  mov     x1, x20
    adrp    x2, wifi_iovar_buf
    add     x2, x2, :lo12:wifi_iovar_buf
    add     x3, x25, #1
    add     x3, x3, x22
    mov     x4, x23
    add     x5, sp, #72         // out len local
    bl      wbcdc
    cbnz    w0, wiovar_ret
    ldr     w26, [sp, #72]      // payload resposta
    cbz     x24, 4f
    str     w26, [x24]
4:  cbnz     w20, wiovar_ok     // set: nada a copiar de volta
    cbz     x21, wiovar_ok
    cmp     x26, x22
    csel    x2, x22, x26, gt
    mov     x0, x21
    adrp    x1, wifi_iovar_buf
    add     x1, x1, :lo12:wifi_iovar_buf
    bl      wmemcpy
wiovar_ok:
    mov     w0, #WIFI_OK
    b       wiovar_ret
wiovar_einval:
    mov     w0, #WIFI_EINVAL
    bl      wset_err
wiovar_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// wiovar_int_set: x0=nome w1=valor
wiovar_int_set:
    stp     x19, x30, [sp, #-32]!
    str     w1, [sp, #16]
    mov     x1, #1
    add     x2, sp, #16
    mov     x3, #4
    mov     x4, #2000
    mov     x5, #0
    bl      wiovar
    ldp     x19, x30, [sp], #32
    ret
// wiovar_int_get: x0=nome x1=ptr saida w32
wiovar_int_get:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    str     wzr, [sp, #24]
    mov     x0, x19
    mov     x1, #0
    add     x2, sp, #24
    mov     x3, #4
    mov     x4, #2000
    mov     x5, #0
    bl      wiovar
    cbnz    w0, 1f
    ldr     w1, [sp, #24]
    str     w1, [x20]
1:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// API generica
wifi_drv_ioctl:
    adrp    x6, wifi_drv_state
    add     x6, x6, :lo12:wifi_drv_state
    ldr     w6, [x6]
    cmp     w6, #WIFI_ST_FW
    b.lt    1f
    cmp     w6, #WIFI_ST_LINKED
    b.le    wbcdc               // tail-call, args ja certos
1:
    mov     w0, #WIFI_ENOLINK
    b       wset_err
wifi_drv_iovar_get:
    mov     x5, #0
    mov     x4, x3
    mov     x3, x2
    mov     x2, x1
    mov     x1, #0
    b       wiovar
wifi_drv_iovar_set:
    mov     x5, #0
    mov     x4, x3
    mov     x3, x2
    mov     x2, x1
    mov     x1, #1
    b       wiovar

// ============================================================
// Upload firmware + NVRAM (+CLM) e arranque do firmware
// ============================================================
// wclm_load: x0=clm x1=len -> chunks iovar "clmload" [HW:
// cabecalho flag u16/dlen u16/crc32 u32, flags begin1/end2/
// download4; confirmar formato na placa]
wclm_load:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x23, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     x21, #0             // offset
wclm_loop:
    cmp     x21, x20
    b.ge    wclm_ok
    sub     x22, x20, x21
    cmp     x22, #1024
    b.le    1f
    mov     x22, #1024
1:  mov     w23, #4             // download
    cbnz    x21, 2f
    orr     w23, w23, #1        // begin
2:  add     x0, x21, x22
    cmp     x0, x20
    b.lt    3f
    orr     w23, w23, #2        // end
3:  adrp    x0, wifi_clm_buf
    add     x0, x0, :lo12:wifi_clm_buf
    strh    w23, [x0]
    strh    w22, [x0, #2]
    add     x0, x19, x21
    mov     x1, x22
    bl      wcrc32
    adrp    x1, wifi_clm_buf
    add     x1, x1, :lo12:wifi_clm_buf
    str     w0, [x1, #4]
    add     x0, x1, #8
    add     x1, x19, x21
    mov     x2, x22
    bl      wmemcpy
    adrp    x0, str_clmload
    add     x0, x0, :lo12:str_clmload
    mov     x1, #1
    adrp    x2, wifi_clm_buf
    add     x2, x2, :lo12:wifi_clm_buf
    add     x3, x22, #8
    mov     x4, #2000
    mov     x5, #0
    bl      wiovar
    cbnz    w0, wclm_ret
    add     x21, x21, x22
    b       wclm_loop
wclm_ok:
    mov     w0, #WIFI_OK
wclm_ret:
    ldr     x30, [sp, #48]
    ldr     x23, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// wifi_drv_load_firmware (args no cabecalho)
wifi_drv_load_firmware:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #80]
    mov     x19, x0             // fw
    mov     x20, x1             // fw len
    mov     x21, x2             // nvram
    mov     x22, x3             // nvram len
    mov     x23, x4             // clm
    mov     x24, x5             // clm len
    adrp    x0, wifi_drv_state
    add     x0, x0, :lo12:wifi_drv_state
    ldr     w0, [x0]
    cmp     w0, #WIFI_ST_PROBED
    b.lt    wload_enodev
    cbz     x19, wload_efw
    cbz     x21, wload_efw
    cmp     x20, #1024
    b.lt    wload_efw          // firmware real tem ~400KB+
    cmp     x22, #16
    b.lt    wload_efw
    adrp    x0, wifi_drv_ramsize
    add     x0, x0, :lo12:wifi_drv_ramsize
    ldr     w25, [x0]           // ramsize
    add     x0, x22, #3
    and     x26, x0, #~3        // nvram alinhado
    add     x0, x20, x26
    add     x0, x0, #4          // + token
    cmp     x0, x25
    b.gt    wload_efw
    // passive: D11 e ARM em reset, SOCRAM ligado p/ RAM
    adrp    x0, wifi_core_d11
    add     x0, x0, :lo12:wifi_core_d11
    ldr     w0, [x0, #4]
    bl      wcore_disable
    cbnz    w0, wload_ret
    adrp    x0, wifi_core_arm
    add     x0, x0, :lo12:wifi_core_arm
    ldr     w0, [x0, #4]
    bl      wcore_disable
    cbnz    w0, wload_ret
    adrp    x0, wifi_core_socram
    add     x0, x0, :lo12:wifi_core_socram
    ldr     w0, [x0, #4]
    cbz     w0, 1f
    mov     w1, #0
    bl      wcore_enable
    cbnz    w0, wload_ret
1:  bl      wkso_ht
    cbnz    w0, wload_ret
    // firmware na base da RAM do chip (endereco bp 0)
    mov     x0, #1
    mov     x1, #0
    mov     x2, x19
    mov     x3, x20
    bl      wbp_mem
    cbnz    w0, wload_ret
    // verificar primeira e ultima palavra (leitura de volta)
    mov     x0, #0
    bl      wbp_read32
    cbnz    w0, wload_ret
    adrp    x0, wifi_bp_tmp
    add     x0, x0, :lo12:wifi_bp_tmp
    ldr     w0, [x0]
    ldr     w1, [x19]
    cmp     w0, w1
    b.ne    wload_efw
    sub     x0, x20, #4
    and     x0, x0, #~3
    str     x0, [sp, #88]
    bl      wbp_read32
    cbnz    w0, wload_ret
    adrp    x0, wifi_bp_tmp
    add     x0, x0, :lo12:wifi_bp_tmp
    ldr     w0, [x0]
    ldr     x1, [sp, #88]
    ldr     w1, [x19, x1]
    cmp     w0, w1
    b.ne    wload_efw
    // NVRAM no fim da RAM + token de comprimento
    sub     x0, x25, #4
    sub     x0, x0, x26         // endereco nvram
    str     x0, [sp, #88]
    mov     x1, x0
    mov     x0, #1
    mov     x2, x21
    mov     x3, x22
    bl      wbp_mem
    cbnz    w0, wload_ret
    cmp     x26, x22            // padding zeros ate alinhar
    b.eq    2f
    ldr     x0, [sp, #88]
    add     x1, x0, x22
    mov     x0, #1
    adrp    x2, wifi_zero_buf
    add     x2, x2, :lo12:wifi_zero_buf
    sub     x3, x26, x22
    bl      wbp_mem
    cbnz    w0, wload_ret
2:  sub     x0, x25, #4         // token: len | ~len<<16
    mvn     w1, w26
    lsl     w1, w1, #16
    orr     w1, w1, w26
    bl      wbp_write32
    cbnz    w0, wload_ret
    // sequencias SDPCM/BCDC recomecam com o firmware
    adrp    x0, wifi_drv_tx_seq
    add     x0, x0, :lo12:wifi_drv_tx_seq
    str     wzr, [x0]
    adrp    x0, wifi_drv_tx_max
    add     x0, x0, :lo12:wifi_drv_tx_max
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, wifi_drv_rx_seq
    add     x0, x0, :lo12:wifi_drv_rx_seq
    str     wzr, [x0]
    adrp    x0, wifi_fcmask
    add     x0, x0, :lo12:wifi_fcmask
    str     wzr, [x0]
    // libertar ARM (firmware arranca; D11 e dele)
    adrp    x0, wifi_core_arm
    add     x0, x0, :lo12:wifi_core_arm
    ldr     w0, [x0, #4]
    mov     w1, #0
    bl      wcore_enable
    cbnz    w0, wload_ret
    // esperar F2 ready (CCCR IOR bit2), ate 3s
    mov     x0, #3000
    bl      wdeadline
    mov     x25, x0
wload_f2:
    mov     x0, #0
    mov     x1, #0
    mov     x2, #WIFI_CCCR_IOR
    mov     x3, #0
    adrp    x4, wifi_cmd52_byte
    add     x4, x4, :lo12:wifi_cmd52_byte
    bl      wcmd52
    cbnz    w0, wload_ret
    adrp    x0, wifi_cmd52_byte
    add     x0, x0, :lo12:wifi_cmd52_byte
    ldrb    w0, [x0]
    tst     w0, #4
    b.ne    wload_f2_ok
    mov     x0, x25
    bl      wexpired
    cbnz    w0, wload_timeout
    mov     x0, #5
    bl      wdelay
    b       wload_f2
wload_f2_ok:
    // interrupcoes SDIO in-band F1+F2 + master
    mov     x0, #1
    mov     x1, #0
    mov     x2, #WIFI_CCCR_IEN
    mov     x3, #7
    mov     x4, #0
    bl      wcmd52
    cbnz    w0, wload_ret
    mov     w0, #WIFI_ST_FW
    bl      wset_state
    // "ver": prova BCDC vivo (retry ate 2s no wbcdc)
    adrp    x0, str_ver
    add     x0, x0, :lo12:str_ver
    mov     x1, #0
    adrp    x2, wifi_drv_fw_ver
    add     x2, x2, :lo12:wifi_drv_fw_ver
    mov     x3, #127
    mov     x4, #2000
    add     x5, sp, #88
    bl      wiovar
    cbnz    w0, wload_ret
    ldr     w0, [sp, #88]
    cmp     w0, #127
    b.le    3f
    mov     w0, #127
3:  adrp    x1, wifi_drv_fw_ver
    add     x1, x1, :lo12:wifi_drv_fw_ver
    strb    wzr, [x1, x0]
    // event_msgs ext: ver1 len16 mascara dos eventos usados
    adrp    x0, wifi_evt_mask
    add     x0, x0, :lo12:wifi_evt_mask
    mov     w1, #0
    mov     x2, #18
    bl      wmemset
    adrp    x0, wifi_evt_mask
    add     x0, x0, :lo12:wifi_evt_mask
    mov     w1, #1
    strb    w1, [x0]            // ver
    mov     w1, #16
    strb    w1, [x0, #1]       // len mascara
    // bits: 0,1,3,5,7,11,16,46,54,69
    mov     w1, #0xAA           // 1,3,5,7 (+0 abaixo)
    orr     w1, w1, #1
    strb    w1, [x0, #2]
    mov     w1, #0x08           // 11
    strb    w1, [x0, #3]
    mov     w1, #0x01           // 16
    strb    w1, [x0, #4]
    mov     w1, #0x40           // 46
    strb    w1, [x0, #7]
    mov     w1, #0x40           // 54
    strb    w1, [x0, #8]
    mov     w1, #0x20           // 69
    strb    w1, [x0, #10]
    adrp    x0, str_event_msgs
    add     x0, x0, :lo12:str_event_msgs
    mov     x1, #1
    adrp    x2, wifi_evt_mask
    add     x2, x2, :lo12:wifi_evt_mask
    mov     x3, #18
    mov     x4, #2000
    mov     x5, #0
    bl      wiovar
    cbnz    w0, wload_ret
    adrp    x0, str_mpc
    add     x0, x0, :lo12:str_mpc
    mov     w1, #0              // sem power-save agressivo
    bl      wiovar_int_set
    cbnz    w0, wload_ret
    // MAC do firmware/NVRAM
    adrp    x0, str_cur_etheraddr
    add     x0, x0, :lo12:str_cur_etheraddr
    mov     x1, #0
    adrp    x2, wifi_drv_mac
    add     x2, x2, :lo12:wifi_drv_mac
    mov     x3, #6
    mov     x4, #2000
    mov     x5, #0
    bl      wiovar
    cbnz    w0, wload_ret
    // CLM opcional (43455 precisa p/ canais/regulatorio)
    cbz     x23, wload_ok
    cbz     x24, wload_ok
    mov     x0, x23
    mov     x1, x24
    bl      wclm_load
    cbnz    w0, wload_ret
wload_ok:
    mov     w0, #WIFI_OK
    b       wload_ret
wload_enodev:
    mov     w0, #WIFI_ENODEV
    b       wload_err
wload_efw:
    mov     w0, #WIFI_EFW
    b       wload_err
wload_timeout:
    mov     w0, #WIFI_ETIMEOUT
wload_err:
    bl      wset_err
    mov     x19, x0
    mov     w0, #WIFI_ST_ERROR
    bl      wset_state
    mov     x0, x19
wload_ret:
    ldr     x30, [sp, #80]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ============================================================
// Up/down/stop, pais, MAC, RSSI
// ============================================================
wifi_drv_up:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, wifi_drv_state
    add     x0, x0, :lo12:wifi_drv_state
    ldr     w0, [x0]
    cmp     w0, #WIFI_ST_FW
    b.lt    wup_enolink
    cmp     w0, #WIFI_ST_LINKED
    b.gt    wup_enolink         // ERROR: recarregar firmware
    cmp     w0, #WIFI_ST_LINKED
    b.eq    wup_ok
    mov     w0, #WIFI_WLC_UP
    mov     x1, #1
    mov     x2, #0
    mov     x3, #0
    mov     x4, #2000
    mov     x5, #0
    bl      wbcdc
    cbnz    w0, wup_ret
    adrp    x0, str_infra
    add     x0, x0, :lo12:str_infra
    mov     w1, #1
    bl      wiovar_int_set
    cbnz    w0, wup_ret
    adrp    x0, str_auth
    add     x0, x0, :lo12:str_auth
    mov     w1, #0              // open auth (802.11)
    bl      wiovar_int_set
    cbnz    w0, wup_ret
    mov     w0, #WIFI_ST_UP
    bl      wset_state
wup_ok:
    mov     w0, #WIFI_OK
    b       wup_ret
wup_enolink:
    mov     w0, #WIFI_ENOLINK
    bl      wset_err
wup_ret:
    ldp     x19, x30, [sp], #16
    ret

wifi_drv_down:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, wifi_drv_state
    add     x0, x0, :lo12:wifi_drv_state
    ldr     w0, [x0]
    cmp     w0, #WIFI_ST_FW
    b.lt    wdown_ok
    mov     w0, #WIFI_WLC_DOWN
    mov     x1, #1
    mov     x2, #0
    mov     x3, #0
    mov     x4, #2000
    mov     x5, #0
    bl      wbcdc
    // mesmo se falhar, estado local desce (dito no retorno)
    mov     x19, x0
    adrp    x0, wifi_drv_link
    add     x0, x0, :lo12:wifi_drv_link
    str     wzr, [x0]
    mov     w0, #WIFI_ST_FW
    bl      wset_state
    mov     x0, x19
    b       wdown_ret
wdown_ok:
    mov     w0, #WIFI_OK
wdown_ret:
    ldp     x19, x30, [sp], #16
    ret

wifi_drv_stop:
    stp     x19, x30, [sp, #-16]!
    bl      wifi_drv_down
    adrp    x0, wifi_core_arm
    add     x0, x0, :lo12:wifi_core_arm
    ldr     w0, [x0, #4]
    cbz     w0, 1f
    bl      wcore_disable
1:  mov     w0, #WIFI_ST_PROBED
    bl      wset_state
    mov     w0, #WIFI_OK
    ldp     x19, x30, [sp], #16
    ret

// wifi_drv_set_country: x0="PT" (2 letras)
wifi_drv_set_country:
    stp     x19, x30, [sp, #-48]!
    mov     x19, x0
    cbz     x19, wcountry_einval
    ldrb    w1, [x19]
    cbz     w1, wcountry_einval
    ldrb    w2, [x19, #1]
    cbz     w2, wcountry_einval
    // struct {abbrev[4], rev i32=-1, ccode[4]} [HW]
    add     x0, sp, #16
    mov     w1, #0
    mov     x2, #12
    bl      wmemset
    add     x3, sp, #16
    ldrb    w1, [x19]
    strb    w1, [x3]
    strb    w1, [x3, #8]
    ldrb    w1, [x19, #1]
    strb    w1, [x3, #1]
    strb    w1, [x3, #9]
    mov     w1, #-1
    str     w1, [x3, #4]
    adrp    x0, str_country
    add     x0, x0, :lo12:str_country
    mov     x1, #1
    add     x2, sp, #16
    mov     x3, #12
    mov     x4, #2000
    mov     x5, #0
    bl      wiovar
    b       wcountry_ret
wcountry_einval:
    mov     w0, #WIFI_EINVAL
    bl      wset_err
wcountry_ret:
    ldp     x19, x30, [sp], #48
    ret

// wifi_drv_set_mac: x0=6 bytes (antes de up/join)
wifi_drv_set_mac:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    cbz     x19, wsetmac_einval
    adrp    x0, str_cur_etheraddr
    add     x0, x0, :lo12:str_cur_etheraddr
    mov     x1, #1
    mov     x2, x19
    mov     x3, #6
    mov     x4, #2000
    mov     x5, #0
    bl      wiovar
    cbnz    w0, wsetmac_ret
    adrp    x0, wifi_drv_mac
    add     x0, x0, :lo12:wifi_drv_mac
    mov     x1, x19
    mov     x2, #6
    bl      wmemcpy
    mov     w0, #WIFI_OK
    b       wsetmac_ret
wsetmac_einval:
    mov     w0, #WIFI_EINVAL
    bl      wset_err
wsetmac_ret:
    ldp     x19, x30, [sp], #16
    ret

// wifi_drv_get_mac: x0=saida 6B
wifi_drv_get_mac:
    cbz     x0, 1f
    mov     x2, #6
    adrp    x1, wifi_drv_mac
    add     x1, x1, :lo12:wifi_drv_mac
    b       wmemcpy_tail
1:  mov     w0, #WIFI_EINVAL
    b       wset_err
wmemcpy_tail:
    stp     x30, xzr, [sp, #-16]!
    bl      wmemcpy
    mov     w0, #WIFI_OK
    ldp     x30, xzr, [sp], #16
    ret

// wifi_drv_get_rssi -> w0 dBm; erro: WIFI_E* e last_err
wifi_drv_get_rssi:
    stp     x19, x30, [sp, #-32]!
    adrp    x0, wifi_drv_link
    add     x0, x0, :lo12:wifi_drv_link
    ldr     w0, [x0]
    cbz     w0, wrssi_enolink
    str     wzr, [sp, #16]
    mov     w0, #WIFI_WLC_GET_RSSI
    mov     x1, #0
    add     x2, sp, #16
    mov     x3, #4
    mov     x4, #2000
    mov     x5, #0
    bl      wbcdc
    cbnz    w0, wrssi_ret
    ldr     w0, [sp, #16]
    adrp    x1, wifi_drv_rssi
    add     x1, x1, :lo12:wifi_drv_rssi
    str     w0, [x1]
    adrp    x1, wifi_drv_last_err
    add     x1, x1, :lo12:wifi_drv_last_err
    str     wzr, [x1]
    b       wrssi_ret
wrssi_enolink:
    mov     w0, #WIFI_ENOLINK
    bl      wset_err
wrssi_ret:
    ldp     x19, x30, [sp], #32
    ret

// ============================================================
// Eventos do firmware (canal EVENT): BCDC hdr + Ethernet
// (ethertype 0x886c) + brcmf_event_msg 48B big-endian +
// dados. [HW layout conforme brcmfmac fweh.c]
// ============================================================
// wevent_process: x0=payload x1=len
wevent_process:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #(4 + 14 + 48)
    b.lt    wevent_proto
    ldrb    w0, [x19, #16]      // ethertype 0x88
    cmp     w0, #0x88
    b.ne    wevent_proto
    ldrb    w0, [x19, #17]      // 0x6c
    cmp     w0, #0x6C
    b.ne    wevent_proto
    add     x21, x19, #18       // emsg
    add     x0, x21, #2
    bl      wload16be
    mov     w22, w0             // flags
    add     x0, x21, #4
    bl      wload32be
    mov     w23, w0             // event_type
    add     x0, x21, #8
    bl      wload32be
    mov     w24, w0             // status
    adrp    x0, wifi_drv_last_event
    add     x0, x0, :lo12:wifi_drv_last_event
    str     w23, [x0]
    adrp    x0, wifi_drv_last_event_status
    add     x0, x0, :lo12:wifi_drv_last_event_status
    str     w24, [x0]
    add     x0, x21, #12
    bl      wload32be
    adrp    x1, wifi_drv_last_event_reason
    add     x1, x1, :lo12:wifi_drv_last_event_reason
    str     w0, [x1]
    adrp    x0, wifi_drv_event_count
    add     x0, x0, :lo12:wifi_drv_event_count
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    cmp     w23, #WIFI_E_LINK
    b.eq    wevent_link
    cmp     w23, #WIFI_E_ESCAN
    b.eq    wevent_escan
    cmp     w23, #WIFI_E_DEAUTH
    b.eq    wevent_down
    cmp     w23, #WIFI_E_DISASSOC
    b.eq    wevent_down
    cmp     w23, #WIFI_E_SET_SSID
    b.eq    wevent_joinstep
    cmp     w23, #WIFI_E_JOIN
    b.eq    wevent_joinstep
    cmp     w23, #WIFI_E_AUTH
    b.eq    wevent_joinstep
    cmp     w23, #WIFI_E_ASSOC
    b.eq    wevent_joinstep
    cmp     w23, #WIFI_E_PSK_SUP
    b.eq    wevent_joinstep
    b       wevent_ok            // IF e outros: so contar
wevent_link:
    tst     w22, #1             // LINK flag
    b.eq    wevent_link_down
    cbnz    w24, wevent_link_down
    adrp    x0, wifi_drv_link
    add     x0, x0, :lo12:wifi_drv_link
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, wifi_drv_bssid
    add     x0, x0, :lo12:wifi_drv_bssid
    add     x1, x21, #24        // addr do AP
    mov     x2, #6
    bl      wmemcpy
    adrp    x0, wifi_join_result
    add     x0, x0, :lo12:wifi_join_result
    mov     w1, #1
    str     w1, [x0]
    b       wevent_ok
wevent_link_down:
    adrp    x0, wifi_drv_link
    add     x0, x0, :lo12:wifi_drv_link
    str     wzr, [x0]
    adrp    x0, wifi_drv_state
    add     x0, x0, :lo12:wifi_drv_state
    ldr     w0, [x0]
    cmp     w0, #WIFI_ST_JOIN
    b.ne    wevent_ok
    adrp    x0, wifi_join_result
    add     x0, x0, :lo12:wifi_join_result
    mov     w1, #-1
    str     w1, [x0]
    b       wevent_ok
wevent_down:
    adrp    x0, wifi_drv_link
    add     x0, x0, :lo12:wifi_drv_link
    str     wzr, [x0]
    adrp    x0, wifi_drv_state
    add     x0, x0, :lo12:wifi_drv_state
    ldr     w0, [x0]
    cmp     w0, #WIFI_ST_JOIN
    b.ne    1f
    adrp    x0, wifi_join_result
    add     x0, x0, :lo12:wifi_join_result
    mov     w1, #-1
    str     w1, [x0]
    b       wevent_ok
1:  cmp     w0, #WIFI_ST_LINKED
    b.ne    wevent_ok
    mov     w0, #WIFI_ST_UP
    bl      wset_state
    b       wevent_ok
wevent_joinstep:
    cbz     w24, wevent_ok      // sucesso: seguir
    cmp     w24, #WIFI_ESTAT_PARTIAL
    b.eq    wevent_ok
    adrp    x0, wifi_drv_state
    add     x0, x0, :lo12:wifi_drv_state
    ldr     w0, [x0]
    cmp     w0, #WIFI_ST_JOIN
    b.ne    wevent_ok
    adrp    x0, wifi_join_result
    add     x0, x0, :lo12:wifi_join_result
    mov     w1, #-1
    str     w1, [x0]
    b       wevent_ok
wevent_escan:
    add     x0, x21, #20
    bl      wload32be           // datalen
    mov     x22, x0
    add     x0, x21, #48        // dados escan
    sub     x1, x20, #(4 + 14 + 48)
    cmp     x22, x1
    csel    x1, x1, x22, gt     // datalen limitado ao frame
    mov     w2, w24             // status
    bl      wescan_parse
    b       wevent_ret
wevent_ok:
    mov     w0, #WIFI_OK
    b       wevent_ret
wevent_proto:
    adrp    x0, wifi_drv_rx_errors
    add     x0, x0, :lo12:wifi_drv_rx_errors
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w0, #WIFI_EPROTO
    bl      wset_err
wevent_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ============================================================
// Escan: parse brcmf_escan_result + wl_bss_info [HW layout]
// ============================================================
// wie_security: x0=IEs x1=len w2=capability -> w0 WIFI_SEC_*
// Preenche wifi_ie_akm/wifi_ie_cipher (mascaras de tipos).
wie_security:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     w22, #0             // akm mask
    mov     w23, #0             // cipher mask
    mov     w24, #0             // viu RSN/WPA
    mov     x9, #0              // offset IE
wie_loop:
    add     x0, x9, #2
    cmp     x0, x20
    b.gt    wie_done
    ldrb    w10, [x19, x9]      // id
    add     x11, x9, #1
    ldrb    w11, [x19, x11]     // len
    add     x12, x9, #2
    add     x13, x12, x11       // fim deste IE
    cmp     x13, x20
    b.gt    wie_done            // IE truncado: parar
    cmp     w10, #48            // RSN
    b.eq    wie_rsn
    cmp     w10, #221           // vendor (WPA)
    b.eq    wie_vendor
    b       wie_next
wie_vendor:
    cmp     w11, #4
    b.lt    wie_next
    ldrb    w14, [x19, x12]
    cmp     w14, #0x00
    b.ne    wie_next
    add     x14, x12, #1
    ldrb    w14, [x19, x14]
    cmp     w14, #0x50
    b.ne    wie_next
    add     x14, x12, #2
    ldrb    w14, [x19, x14]
    cmp     w14, #0xF2
    b.ne    wie_next
    add     x14, x12, #3
    ldrb    w14, [x19, x14]
    cmp     w14, #1             // WPA
    b.ne    wie_next
    mov     w24, #1
    orr     w22, w22, #(1 << 2) // tratar como PSK
    b       wie_next
wie_rsn:
    mov     w24, #1
    // ver2 grupo4 pairwise_cnt2 suites akm_cnt2 suites
    add     x14, x12, #6
    cmp     x14, x13
    b.gt    wie_next
    ldrh    w15, [x19, x14]     // pairwise count (LE, alinhado?)
    // leitura byte a byte p/ nao depender de alinhamento
    ldrb    w15, [x19, x14]
    add     x16, x14, #1
    ldrb    w16, [x19, x16]
    orr     w15, w15, w16, lsl #8
    cmp     w15, #8
    b.gt    wie_next
    add     x14, x14, #2
    mov     w17, #0
wie_pair:
    cmp     w17, w15
    b.ge    wie_akm_cnt
    add     x16, x14, #3
    cmp     x16, x13
    b.ge    wie_next
    ldrb    w16, [x19, x16]     // tipo cipher
    cmp     w16, #15
    b.gt    1f
    mov     w18, #1
    lsl     w18, w18, w16
    orr     w23, w23, w18
1:  add     x14, x14, #4
    add     w17, w17, #1
    b       wie_pair
wie_akm_cnt:
    add     x16, x14, #1
    cmp     x16, x13
    b.ge    wie_next
    ldrb    w15, [x19, x14]
    ldrb    w16, [x19, x16]
    orr     w15, w15, w16, lsl #8
    cmp     w15, #8
    b.gt    wie_next
    add     x14, x14, #2
    mov     w17, #0
wie_akm:
    cmp     w17, w15
    b.ge    wie_next
    add     x16, x14, #3
    cmp     x16, x13
    b.ge    wie_next
    // OUI 00-0f-ac?
    ldrb    w16, [x19, x14]
    cbnz    w16, wie_akm_next
    add     x16, x14, #1
    ldrb    w16, [x19, x16]
    cmp     w16, #0x0F
    b.ne    wie_akm_next
    add     x16, x14, #2
    ldrb    w16, [x19, x16]
    cmp     w16, #0xAC
    b.ne    wie_akm_next
    add     x16, x14, #3
    ldrb    w16, [x19, x16]     // AKM: 1 802.1X 2 PSK 8 SAE
    cmp     w16, #15
    b.gt    wie_akm_next
    mov     w18, #1
    lsl     w18, w18, w16
    orr     w22, w22, w18
wie_akm_next:
    add     x14, x14, #4
    add     w17, w17, #1
    b       wie_akm
wie_next:
    mov     x9, x13
    b       wie_loop
wie_done:
    adrp    x0, wifi_ie_akm
    add     x0, x0, :lo12:wifi_ie_akm
    str     w22, [x0]
    adrp    x0, wifi_ie_cipher
    add     x0, x0, :lo12:wifi_ie_cipher
    str     w23, [x0]
    cbz     w24, wie_norsn
    tst     w22, #(1 << 8)      // SAE
    b.eq    1f
    tst     w22, #(1 << 2)      // + PSK = misto
    b.ne    wie_mixed
    mov     w0, #WIFI_SEC_WPA3
    b       wie_ret
1:  tst     w22, #(1 << 2)
    b.ne    wie_wpa2
    tst     w22, #(1 << 6)      // PSK-SHA256
    b.ne    wie_wpa2
    mov     w0, #WIFI_SEC_OTHER // enterprise etc
    b       wie_ret
wie_mixed:
    mov     w0, #WIFI_SEC_MIXED
    b       wie_ret
wie_wpa2:
    mov     w0, #WIFI_SEC_WPA2
    b       wie_ret
wie_norsn:
    tst     w21, #0x10          // capability privacy
    b.eq    2f
    mov     w0, #WIFI_SEC_WEP
    b       wie_ret
2:  mov     w0, #WIFI_SEC_OPEN
wie_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// wescan_parse: x0=dados x1=len w2=status do evento
wescan_parse:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    cmp     x20, #12
    b.lt    wescan_final_check
    ldr     w22, [x19, #8]      // sync_id u16 + bss_count u16
    lsr     w22, w22, #16       // bss_count
    cmp     w22, #64
    b.gt    wescan_proto
    add     x23, x19, #12       // bss_info cursor
    sub     x24, x20, #12       // resto
    mov     w25, #0             // i
wescan_bss:
    cmp     w25, w22
    b.ge    wescan_final_check
    cmp     x24, #172
    b.lt    wescan_proto
    ldr     w26, [x23, #4]      // bss_info length
    cmp     w26, #172
    b.lt    wescan_proto
    cmp     x26, x24
    b.gt    wescan_proto
    // destino: existente por BSSID ou novo slot
    adrp    x0, wifi_drv_scan_count
    add     x0, x0, :lo12:wifi_drv_scan_count
    ldr     w9, [x0]
    mov     x10, #0             // indice procura
    mov     x11, #0             // entrada destino
wescan_find:
    cmp     x10, x9
    b.ge    wescan_new
    mov     x12, #WIFI_SCAN_ENT
    mul     x12, x12, x10
    adrp    x13, wifi_drv_scan_results
    add     x13, x13, :lo12:wifi_drv_scan_results
    add     x12, x12, x13
    // comparar bssid entrada+33 com bss+8
    mov     x14, #0
1:  add     x15, x12, #33
    ldrb    w16, [x15, x14]
    add     x15, x23, #8
    ldrb    w17, [x15, x14]
    cmp     w16, w17
    b.ne    2f
    add     x14, x14, #1
    cmp     x14, #6
    b.lt    1b
    mov     x11, x12            // encontrado
    b       wescan_fill
2:  add     x10, x10, #1
    b       wescan_find
wescan_new:
    cmp     w9, #WIFI_SCAN_MAX
    b.ge    wescan_next_bss     // cheio: ignorar novos
    mov     x12, #WIFI_SCAN_ENT
    mul     x12, x12, x9
    adrp    x13, wifi_drv_scan_results
    add     x13, x13, :lo12:wifi_drv_scan_results
    add     x11, x12, x13
    add     w9, w9, #1
    adrp    x0, wifi_drv_scan_count
    add     x0, x0, :lo12:wifi_drv_scan_count
    str     w9, [x0]
wescan_fill:
    mov     x0, x11
    mov     w1, #0
    mov     x2, #WIFI_SCAN_ENT
    bl      wmemset
    ldrb    w9, [x23, #18]      // SSID_len
    cmp     w9, #32
    b.le    1f
    mov     w9, #32
1:  mov     x0, x11
    add     x1, x23, #19
    mov     x2, x9
    str     x9, [sp, #72]
    bl      wmemcpy
    ldr     x9, [sp, #72]
    strb    wzr, [x11, x9]
    cbz     w9, 2f
    b       3f
2:  mov     w9, #1              // oculto
    strb    w9, [x11, #46]
3:  add     x0, x11, #33
    add     x1, x23, #8
    mov     x2, #6
    bl      wmemcpy
    ldrsh   w9, [x23, #126]     // RSSI i16 [HW offset]
    strh    w9, [x11, #40]
    ldrh    w9, [x23, #120]     // chanspec
    strh    w9, [x11, #42]
    ldrh    w9, [x23, #16]      // capability
    strh    w9, [x11, #44]
    // seguranca pelos IEs
    ldrh    w9, [x23, #164]     // ie_offset [HW]
    ldr     w10, [x23, #168]    // ie_length [HW]
    add     x0, x9, x10
    cmp     x0, x26
    b.gt    wescan_noie
    cbz     w10, wescan_noie
    add     x0, x23, x9
    mov     x1, x10
    ldrh    w2, [x23, #16]
    str     x11, [sp, #72]
    bl      wie_security
    ldr     x11, [sp, #72]
    strb    w0, [x11, #39]
    adrp    x0, wifi_ie_akm
    add     x0, x0, :lo12:wifi_ie_akm
    ldr     w0, [x0]
    str     w0, [x11, #48]
    adrp    x0, wifi_ie_cipher
    add     x0, x0, :lo12:wifi_ie_cipher
    ldr     w0, [x0]
    str     w0, [x11, #52]
    b       wescan_next_bss
wescan_noie:
    ldrh    w2, [x23, #16]
    tst     w2, #0x10
    mov     w0, #WIFI_SEC_OPEN
    b.eq    1f
    mov     w0, #WIFI_SEC_WEP
1:  strb    w0, [x11, #39]
wescan_next_bss:
    add     x23, x23, x26
    sub     x24, x24, x26
    add     w25, w25, #1
    b       wescan_bss
wescan_final_check:
    cmp     w21, #WIFI_ESTAT_SUCCESS
    b.ne    wescan_ok
    // sucesso com count 0 (ou sem dados) = fim do escan
    cmp     x20, #12
    b.lt    wescan_done
    ldr     w0, [x19, #8]
    lsr     w0, w0, #16
    cbnz    w0, wescan_ok       // ainda podem vir mais
wescan_done:
    adrp    x0, wifi_scan_done
    add     x0, x0, :lo12:wifi_scan_done
    mov     w1, #1
    str     w1, [x0]
wescan_ok:
    mov     w0, #WIFI_OK
    b       wescan_ret
wescan_proto:
    mov     w0, #WIFI_EPROTO
    bl      wset_err
wescan_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ============================================================
// wifi_drv_scan
// ============================================================
wifi_drv_scan:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0             // timeout
    cbnz    x19, 1f
    mov     x19, #10000
1:  bl      wifi_drv_up
    cbnz    w0, wscan_ret
    adrp    x0, wifi_drv_link
    add     x0, x0, :lo12:wifi_drv_link
    ldr     w20, [x0]           // estava ligado?
    adrp    x0, wifi_drv_scan_count
    add     x0, x0, :lo12:wifi_drv_scan_count
    str     wzr, [x0]
    adrp    x0, wifi_scan_done
    add     x0, x0, :lo12:wifi_scan_done
    str     wzr, [x0]
    // escan params [HW layout wl_scan_params]
    adrp    x0, wifi_escan_buf
    add     x0, x0, :lo12:wifi_escan_buf
    mov     w1, #0
    mov     x2, #80
    bl      wmemset
    adrp    x0, wifi_escan_buf
    add     x0, x0, :lo12:wifi_escan_buf
    mov     w1, #1
    str     w1, [x0]            // version
    strh    w1, [x0, #4]        // action START
    adrp    x1, wifi_scan_sync
    add     x1, x1, :lo12:wifi_scan_sync
    ldr     w2, [x1]
    add     w2, w2, #1
    str     w2, [x1]
    strh    w2, [x0, #6]        // sync_id
    // bssid broadcast em params+36 = buf+44
    mov     w1, #0xFF
    mov     x2, #44
2:  strb    w1, [x0, x2]
    add     x2, x2, #1
    cmp     x2, #50
    b.lt    2b
    mov     w1, #2
    strb    w1, [x0, #50]       // bss_type any [HW]
    mov     w1, #-1
    str     w1, [x0, #52]       // nprobes default
    str     w1, [x0, #56]       // active_time
    str     w1, [x0, #60]       // passive_time
    str     w1, [x0, #64]       // home_time
    mov     w0, #WIFI_ST_SCAN
    bl      wset_state
    adrp    x0, str_escan
    add     x0, x0, :lo12:str_escan
    mov     x1, #1
    adrp    x2, wifi_escan_buf
    add     x2, x2, :lo12:wifi_escan_buf
    mov     x3, #80             // struct escan completa
    mov     x4, #2000
    mov     x5, #0
    bl      wiovar
    cbnz    w0, wscan_restore_err
    mov     x0, x19
    bl      wdeadline
    mov     x21, x0
wscan_wait:
    adrp    x0, wifi_scan_done
    add     x0, x0, :lo12:wifi_scan_done
    ldr     w0, [x0]
    cbnz    w0, wscan_done
    bl      wpoll_one
    cmp     w0, #1
    b.eq    wscan_wait
    mov     x0, x21
    bl      wexpired
    cbnz    w0, wscan_timeout
    mov     x0, #2
    bl      wdelay
    b       wscan_wait
wscan_done:
    mov     w0, #WIFI_OK
    b       wscan_restore
wscan_timeout:
    // abort best effort (action 2, mesmo sync)
    adrp    x0, wifi_escan_buf
    add     x0, x0, :lo12:wifi_escan_buf
    mov     w1, #2
    strh    w1, [x0, #4]
    adrp    x0, str_escan
    add     x0, x0, :lo12:str_escan
    mov     x1, #1
    adrp    x2, wifi_escan_buf
    add     x2, x2, :lo12:wifi_escan_buf
    mov     x3, #80             // struct escan completa
    mov     x4, #500
    mov     x5, #0
    bl      wiovar
    mov     w0, #WIFI_ETIMEOUT
    bl      wset_err
    b       wscan_restore
wscan_restore_err:
    mov     x19, x0
    mov     w0, w19
wscan_restore:
    mov     x19, x0
    cbz     w20, 3f
    mov     w0, #WIFI_ST_LINKED
    b       4f
3:  mov     w0, #WIFI_ST_UP
4:  bl      wset_state
    mov     x0, x19
wscan_ret:
    ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ============================================================
// wifi_drv_join / disconnect
// Supplicant no firmware (sup_wpa=1): WPA2 via wsec_pmk
// (passphrase), WPA3-SAE via sae_password + mfp=2 [HW iovars]
// ============================================================
wifi_drv_join:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #80]
    mov     x19, x0             // ssid
    mov     x20, x1             // ssid len
    mov     x21, x2             // senha
    mov     x22, x3             // senha len
    mov     w23, w4             // seguranca
    mov     x24, x5             // timeout
    cbnz    x24, 1f
    mov     x24, #15000
1:  cbz     x19, wjoin_einval
    cmp     x20, #1
    b.lt    wjoin_einval
    cmp     x20, #32
    b.gt    wjoin_einval
    cmp     w23, #WIFI_SEC_OPEN
    b.eq    wjoin_sec_ok
    cmp     w23, #WIFI_SEC_WPA2
    b.eq    wjoin_pass_check
    cmp     w23, #WIFI_SEC_WPA3
    b.eq    wjoin_pass_check
    cmp     w23, #WIFI_SEC_MIXED
    b.ne    wjoin_esec          // WEP/enterprise: nao suportado
wjoin_pass_check:
    cbz     x21, wjoin_esec
    cmp     x22, #8
    b.lt    wjoin_esec
    cmp     x22, #63
    b.gt    wjoin_esec
wjoin_sec_ok:
    bl      wifi_drv_up
    cbnz    w0, wjoin_ret
    adrp    x0, wifi_drv_link
    add     x0, x0, :lo12:wifi_drv_link
    ldr     w0, [x0]
    cbz     w0, 2f
    bl      wifi_drv_disconnect
2:  // infra/auth
    adrp    x0, str_infra
    add     x0, x0, :lo12:str_infra
    mov     w1, #1
    bl      wiovar_int_set
    cbnz    w0, wjoin_ret
    adrp    x0, str_auth
    add     x0, x0, :lo12:str_auth
    mov     w1, #0
    bl      wiovar_int_set
    cbnz    w0, wjoin_ret
    // seguranca: wsec / wpa_auth / sup_wpa / mfp
    mov     w25, #0             // wsec
    mov     w26, #0             // wpa_auth
    cmp     w23, #WIFI_SEC_OPEN
    b.eq    wjoin_set_sec
    mov     w25, #WIFI_WSEC_AES
    cmp     w23, #WIFI_SEC_WPA2
    b.ne    3f
    mov     w26, #WIFI_WPA_AUTH_PSK2
    b       wjoin_set_sec
3:  cmp     w23, #WIFI_SEC_WPA3
    b.ne    4f
    mov     w26, #0x40000
    b       wjoin_set_sec
4:  movz    w26, #128
    movk    w26, #4, lsl #16
wjoin_set_sec:
    adrp    x0, str_wsec
    add     x0, x0, :lo12:str_wsec
    mov     w1, w25
    bl      wiovar_int_set
    cbnz    w0, wjoin_ret
    adrp    x0, str_wpa_auth
    add     x0, x0, :lo12:str_wpa_auth
    mov     w1, w26
    bl      wiovar_int_set
    cbnz    w0, wjoin_ret
    adrp    x0, str_sup_wpa
    add     x0, x0, :lo12:str_sup_wpa
    cmp     w23, #WIFI_SEC_OPEN
    mov     w1, #1
    csel    w1, wzr, w1, eq
    bl      wiovar_int_set
    cbnz    w0, wjoin_ret
    adrp    x0, str_mfp
    add     x0, x0, :lo12:str_mfp
    mov     w1, #0
    cmp     w23, #WIFI_SEC_WPA3
    b.ne    5f
    mov     w1, #2              // PMF obrigatorio no SAE
    b       6f
5:  cmp     w23, #WIFI_SEC_MIXED
    b.ne    6f
    mov     w1, #1
6:  bl      wiovar_int_set
    cbnz    w0, wjoin_ret
    // senha: WPA2/misto wsec_pmk; WPA3/misto sae_password
    cmp     w23, #WIFI_SEC_WPA2
    b.eq    wjoin_pmk
    cmp     w23, #WIFI_SEC_MIXED
    b.ne    wjoin_sae_check
wjoin_pmk:
    adrp    x0, wifi_pmk_buf
    add     x0, x0, :lo12:wifi_pmk_buf
    mov     w1, #0
    mov     x2, #68
    bl      wmemset
    adrp    x0, wifi_pmk_buf
    add     x0, x0, :lo12:wifi_pmk_buf
    strh    w22, [x0]           // key_len
    mov     w1, #1              // flags: passphrase [HW]
    strh    w1, [x0, #2]
    add     x0, x0, #4
    mov     x1, x21
    mov     x2, x22
    bl      wmemcpy
    adrp    x0, str_wsec_pmk
    add     x0, x0, :lo12:str_wsec_pmk
    mov     x1, #1
    adrp    x2, wifi_pmk_buf
    add     x2, x2, :lo12:wifi_pmk_buf
    mov     x3, #68
    mov     x4, #2000
    mov     x5, #0
    bl      wiovar
    cbnz    w0, wjoin_ret
wjoin_sae_check:
    cmp     w23, #WIFI_SEC_WPA3
    b.eq    wjoin_sae
    cmp     w23, #WIFI_SEC_MIXED
    b.ne    wjoin_ssid
wjoin_sae:
    adrp    x0, str_sae_password
    add     x0, x0, :lo12:str_sae_password
    mov     x1, #1
    mov     x2, x21
    mov     x3, x22
    mov     x4, #2000
    mov     x5, #0
    bl      wiovar
    cbnz    w0, wjoin_ret
wjoin_ssid:
    // guardar ssid + resultado pendente antes do ioctl
    adrp    x0, wifi_drv_ssid
    add     x0, x0, :lo12:wifi_drv_ssid
    mov     w1, #0
    mov     x2, #33
    bl      wmemset
    adrp    x0, wifi_drv_ssid
    add     x0, x0, :lo12:wifi_drv_ssid
    mov     x1, x19
    mov     x2, x20
    bl      wmemcpy
    adrp    x0, wifi_drv_ssid_len
    add     x0, x0, :lo12:wifi_drv_ssid_len
    str     w20, [x0]
    adrp    x0, wifi_join_result
    add     x0, x0, :lo12:wifi_join_result
    str     wzr, [x0]
    mov     w0, #WIFI_ST_JOIN
    bl      wset_state
    // WLC_SET_SSID: {ssid_len u32, ssid[32]}
    adrp    x0, wifi_ssid_buf
    add     x0, x0, :lo12:wifi_ssid_buf
    mov     w1, #0
    mov     x2, #36
    bl      wmemset
    adrp    x0, wifi_ssid_buf
    add     x0, x0, :lo12:wifi_ssid_buf
    str     w20, [x0]
    add     x0, x0, #4
    mov     x1, x19
    mov     x2, x20
    bl      wmemcpy
    mov     w0, #WIFI_WLC_SET_SSID
    mov     x1, #1
    adrp    x2, wifi_ssid_buf
    add     x2, x2, :lo12:wifi_ssid_buf
    mov     x3, #36
    mov     x4, #2000
    mov     x5, #0
    bl      wbcdc
    cbnz    w0, wjoin_fail_state
    mov     x0, x24
    bl      wdeadline
    mov     x25, x0
wjoin_wait:
    adrp    x0, wifi_join_result
    add     x0, x0, :lo12:wifi_join_result
    ldr     w0, [x0]
    cmp     w0, #1
    b.eq    wjoin_linked
    cmp     w0, #-1
    b.eq    wjoin_refused
    bl      wpoll_one
    cmp     w0, #1
    b.eq    wjoin_wait
    mov     x0, x25
    bl      wexpired
    cbnz    w0, wjoin_timeout
    mov     x0, #2
    bl      wdelay
    b       wjoin_wait
wjoin_linked:
    mov     w0, #WIFI_ST_LINKED
    bl      wset_state
    mov     w0, #WIFI_OK
    b       wjoin_ret
wjoin_refused:
    bl      wifi_drv_disconnect
    mov     w0, #WIFI_EJOIN
    bl      wset_err
    b       wjoin_ret
wjoin_timeout:
    bl      wifi_drv_disconnect
    mov     w0, #WIFI_ETIMEOUT
    bl      wset_err
    b       wjoin_ret
wjoin_fail_state:
    mov     x19, x0
    mov     w0, #WIFI_ST_UP
    bl      wset_state
    mov     x0, x19
    b       wjoin_ret
wjoin_einval:
    mov     w0, #WIFI_EINVAL
    bl      wset_err
    b       wjoin_ret
wjoin_esec:
    mov     w0, #WIFI_ESEC
    bl      wset_err
wjoin_ret:
    ldr     x30, [sp, #80]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

wifi_drv_disconnect:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, wifi_drv_state
    add     x0, x0, :lo12:wifi_drv_state
    ldr     w0, [x0]
    cmp     w0, #WIFI_ST_FW
    b.lt    wdisc_ok
    mov     w0, #WIFI_WLC_DISASSOC
    mov     x1, #1
    adrp    x2, wifi_drv_bssid
    add     x2, x2, :lo12:wifi_drv_bssid
    mov     x3, #6
    mov     x4, #1000
    mov     x5, #0
    bl      wbcdc
    mov     x19, x0             // erro dito, estado desce na mesma
    adrp    x0, wifi_drv_link
    add     x0, x0, :lo12:wifi_drv_link
    str     wzr, [x0]
    adrp    x0, wifi_drv_state
    add     x0, x0, :lo12:wifi_drv_state
    ldr     w0, [x0]
    cmp     w0, #WIFI_ST_FW
    b.le    1f
    mov     w0, #WIFI_ST_UP
    bl      wset_state
1:  mov     x0, x19
    b       wdisc_ret
wdisc_ok:
    mov     w0, #WIFI_OK
wdisc_ret:
    ldp     x19, x30, [sp], #16
    ret

// ============================================================
// Data path TX: Ethernet -> BCDC hdr -> SDPCM DATA
// ============================================================
wifi_drv_tx:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    cbz     x19, wtx_einval
    cmp     x20, #14
    b.lt    wtx_einval
    cmp     x20, #1518
    b.gt    wtx_einval
    adrp    x0, wifi_drv_link
    add     x0, x0, :lo12:wifi_drv_link
    ldr     w0, [x0]
    cbz     w0, wtx_enolink
    adrp    x0, wifi_tx_buf
    add     x0, x0, :lo12:wifi_tx_buf
    add     x0, x0, #(WIFI_SDPCM_HDR + 4)
    mov     x1, x19
    mov     x2, x20
    bl      wmemcpy
    adrp    x0, wifi_tx_buf
    add     x0, x0, :lo12:wifi_tx_buf
    add     x0, x0, #WIFI_SDPCM_HDR
    mov     w1, #0x20           // BCDC ver2<<4 [HW]
    strb    w1, [x0]
    strb    wzr, [x0, #1]       // prioridade
    strb    wzr, [x0, #2]       // flags2 ifidx
    strb    wzr, [x0, #3]       // data_offset
    mov     w0, #WIFI_CH_DATA
    add     x1, x20, #4
    bl      wsdpcm_send
    b       wtx_ret
wtx_einval:
    mov     w0, #WIFI_EINVAL
    bl      wset_err
    b       wtx_ret
wtx_enolink:
    mov     w0, #WIFI_ENOLINK
    bl      wset_err
wtx_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wifi_drv_status: x0=saida 64B
wifi_drv_status:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    cbz     x19, wstatus_einval
    mov     x0, x19
    mov     w1, #0
    mov     x2, #64
    bl      wmemset
    .macro WSTAT off, sym
    adrp    x0, \sym
    add     x0, x0, :lo12:\sym
    ldr     w0, [x0]
    str     w0, [x19, #\off]
    .endm
    WSTAT 0, wifi_drv_state
    WSTAT 4, wifi_drv_chip_id
    WSTAT 8, wifi_drv_chip_rev
    WSTAT 12, wifi_drv_ramsize
    WSTAT 16, wifi_drv_link
    WSTAT 20, wifi_drv_rssi
    WSTAT 24, wifi_drv_tx_seq
    WSTAT 28, wifi_drv_tx_max
    WSTAT 32, wifi_drv_rx_seq
    WSTAT 36, wifi_drv_scan_count
    WSTAT 40, wifi_drv_tx_frames
    WSTAT 44, wifi_drv_rx_frames
    WSTAT 48, wifi_drv_rx_errors
    WSTAT 52, wifi_drv_last_err
    add     x0, x19, #56
    adrp    x1, wifi_drv_mac
    add     x1, x1, :lo12:wifi_drv_mac
    mov     x2, #6
    bl      wmemcpy
    mov     w0, #WIFI_OK
    b       wstatus_ret
wstatus_einval:
    mov     w0, #WIFI_EINVAL
    bl      wset_err
wstatus_ret:
    ldp     x19, x30, [sp], #16
    ret

// ============================================================
// Dados
// ============================================================
.section .rodata,"a",@progbits
str_ver:            .asciz "ver"
str_event_msgs:     .asciz "event_msgs"
str_mpc:            .asciz "mpc"
str_cur_etheraddr:  .asciz "cur_etheraddr"
str_infra:          .asciz "infra"
str_auth:           .asciz "auth"
str_wsec:           .asciz "wsec"
str_wpa_auth:       .asciz "wpa_auth"
str_sup_wpa:        .asciz "sup_wpa"
str_wsec_pmk:       .asciz "wsec_pmk"
str_sae_password:   .asciz "sae_password"
str_mfp:            .asciz "mfp"
str_country:        .asciz "country"
str_clmload:        .asciz "clmload"
str_escan:          .asciz "escan"

.section .bss,"aw",@nobits
.align 3
wifi_ops:           .quad 0     // fora do estado (sobrevive clear)
wifi_fake_ms:       .quad 0
wifi_state_begin:
wifi_drv_state:     .word 0
wifi_drv_last_err:  .word 0
wifi_drv_chip_id:   .word 0
wifi_drv_chip_rev:  .word 0
wifi_drv_chip_family:.word 0
wifi_drv_ramsize:   .word 0
wifi_drv_arm_core_id:.word 0
wifi_drv_link:      .word 0
wifi_drv_rssi:      .word 0
wifi_drv_tx_seq:    .word 0
wifi_drv_tx_max:    .word 0
wifi_drv_rx_seq:    .word 0
wifi_fcmask:        .word 0
wifi_drv_tx_frames: .word 0
wifi_drv_rx_frames: .word 0
wifi_drv_rx_errors: .word 0
wifi_drv_rx_drops:  .word 0
wifi_drv_event_count:.word 0
wifi_drv_last_event:.word 0
wifi_drv_last_event_status:.word 0
wifi_drv_last_event_reason:.word 0
wifi_drv_last_bcdc_status:.word 0
wifi_drv_warn:      .word 0
wifi_drv_scan_count:.word 0
wifi_scan_done:     .word 0
wifi_scan_sync:     .word 0
wifi_join_result:   .word 0
wifi_drv_ssid_len:  .word 0
wifi_bp_win:        .word 0
wifi_bp_tmp:        .word 0
wifi_cmd52_byte:    .byte 0
.align 2
wifi_bcdc_reqid:    .word 0
wifi_bcdc_resp_id:  .word 0
wifi_bcdc_resp_len: .word 0
wifi_bcdc_resp_flags:.word 0
wifi_bcdc_resp_status:.word 0
wifi_ie_akm:        .word 0
wifi_ie_cipher:     .word 0
wifi_rxq_head:      .word 0
wifi_rxq_tail:      .word 0
// cores: base, wrapper por core
wifi_core_cc:       .word 0, 0
wifi_core_socram:   .word 0, 0
wifi_core_d11:      .word 0, 0
wifi_core_sdiodev:  .word 0, 0
wifi_core_pmu:      .word 0, 0
wifi_core_arm:      .word 0, 0
wifi_drv_mac:       .space 8
wifi_drv_bssid:     .space 8
wifi_drv_ssid:      .space 40
wifi_drv_fw_ver:    .space 128
wifi_evt_mask:      .space 24
wifi_zero_buf:      .space 8
wifi_state_end:
.align 3
wifi_drv_scan_results:.space (WIFI_SCAN_MAX * WIFI_SCAN_ENT)
wifi_rxq:           .space (WIFI_RXQ_N * WIFI_RXQ_ENT)
wifi_tx_buf:        .space (WIFI_FRAME_MAX + 64)
wifi_rx_buf:        .space (WIFI_RXBUF_LEN + 64)
wifi_iovar_buf:     .space (WIFI_IOCTL_MAX + 64)
wifi_bcdc_resp:     .space (WIFI_IOCTL_MAX + 64)
wifi_clm_buf:       .space 1088
wifi_escan_buf:     .space 96
wifi_pmk_buf:       .space 80
wifi_ssid_buf:      .space 48
