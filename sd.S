.section .text,"ax",@progbits
// ============================================================
// Driver SD/EMMC (Arasan SDHCI, 0x3F300000), polling, sem DMA.
// NOTA Pi 3: o microSD arranca ligado ao SDHOST; para usar o
// EMMC e preciso reencaminhar GPIO48-53 para ALT3 (feito aqui).
// Isto desliga o WiFi SDIO enquanto o driver estiver ativo.
// Todos os esperas tem timeout: nunca bloqueia para sempre.
// ============================================================

// EMMC_BASE vem do boot.S conforme a placa (.include nao
// passa pelo pre-processador): Pi3 0x3F300000, Pi4 EMMC2
// 0xFE340000, Pi5 xdhci 0x107C0FF000 (sem driver ainda).
// offsets: ARG2 00 BLKSIZECNT 04 ARG1 08 CMDTM 0C RESP0 10
// DATA 20 STATUS 24 CONTROL0 28 CONTROL1 2C INTERRUPT 30
// IRPT_MASK 34 IRPT_EN 38 CONTROL2 3C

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

// sd_set_clock_div: w0 = valor do campo divisor (divisor real = 2*campo,
// campo 0 = divisor 1). Base ~41.67MHz: campo 64 -> ~325kHz,
// campo 1 -> ~20.8MHz.
sd_set_clock_div:
    ldr     x1, =EMMC_BASE
    ldr     w2, [x1, #0x2C]         // CONTROL1
    bic     w2, w2, #4              // CLK_EN off
    str     w2, [x1, #0x2C]
    bic     w2, w2, #0xFF00
    bic     w2, w2, #0xC0
    orr     w2, w2, w0, lsl #8
    orr     w2, w2, #1              // CLK_INTLEN
    ldr     w3, =0xE0000
    orr     w2, w2, w3              // timeout maximo
    str     w2, [x1, #0x2C]
    ldr     x3, =SD_TIMEOUT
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

// sd_send_cmd: w0=indice w1=arg w2=tipo resposta (0 nenhuma,
// 1=136bit, 2=48bit, 3=48bit+busy) w3=flags extra CMDTM
// (bit21 dados, bit5 multi, bit4 leitura, bit2 auto-CMD12,
//  bit1 block-count). Devolve w0=0 ok, !=0 erro.
// Resposta em sd_resp[0..3].
sd_send_cmd:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    ldr     x0, =EMMC_BASE
    // esperar CMD/DAT inhibit limpar
    ldr     x1, =SD_TIMEOUT
1:  ldr     w2, [x0, #0x24]         // STATUS
    tst     w2, #3
    b.eq    2f
    subs    x1, x1, #1
    b.ne    1b
    mov     w0, #10
    b       sd_cmd_done
2:  // limpar interrupcoes pendentes
    ldr     w2, =0xFFFFFFFF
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
    ldr     x1, =SD_TIMEOUT
4:  ldr     w2, [x0, #0x30]         // INTERRUPT
    ldr     w3, =0x017E8000
    tst     w2, w3                  // erro?
    b.ne    sd_cmd_error
    tst     w2, #1                  // CMD_DONE
    b.ne    5f
    subs    x1, x1, #1
    b.ne    4b
    mov     w0, #11
    b       sd_cmd_done
sd_cmd_error:
    ldr     x1, =sd_last_int
    str     w2, [x1]
    str     w2, [x0, #0x30]
    mov     w0, #12
    b       sd_cmd_done
5:  str     w2, [x0, #0x30]         // limpar
    ldr     x1, =sd_resp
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

// sd_app_cmd: w0=indice w1=arg w2=resp -> CMD55 + ACMD
sd_app_cmd:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    ldr     x0, =sd_rca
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

sd_init:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =sd_ready
    ldr     w0, [x0]
    cbnz    w0, sd_init_ok
    // Reencaminhar GPIO48-53 para ALT3 (EMMC)
    ldr     x0, =GPIO_BASE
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

    ldr     x19, =EMMC_BASE
    // reset do host
    ldr     w1, [x19, #0x2C]
    orr     w1, w1, #(1 << 24)
    str     w1, [x19, #0x2C]
    ldr     x2, =SD_TIMEOUT
1:  ldr     w1, [x19, #0x2C]
    tst     w1, #(1 << 24)
    b.eq    2f
    subs    x2, x2, #1
    b.ne    1b
    mov     w0, #1
    b       sd_init_done
2:  str     wzr, [x19, #0x3C]       // CONTROL2
    ldr     w1, =0xFFFFFFFF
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
    // CMD0
    mov     w0, #0
    mov     w1, #0
    mov     w2, #0
    mov     w3, #0
    bl      sd_send_cmd
    // CMD8 (SD v2)
    mov     w0, #8
    ldr     w1, =0x1AA
    mov     w2, #2
    mov     w3, #0
    bl      sd_send_cmd
    cbnz    w0, sd_init_fail
    ldr     x0, =sd_resp
    ldr     w0, [x0]
    and     w0, w0, #0xFFF
    ldr     w1, =0x1AA
    cmp     w0, w1
    b.ne    sd_init_fail
    // ACMD41 ate OCR ready
    mov     w19, #1000
sd_acmd41:
    mov     w0, #41
    ldr     w1, =0x40FF8000         // HCS + tensoes
    mov     w2, #2
    bl      sd_app_cmd
    cbnz    w0, sd_init_fail
    ldr     x0, =sd_resp
    ldr     w20, [x0]               // OCR
    tst     w20, #(1 << 31)
    b.ne    sd_ocr_ready
    mov     x0, #10
    bl      delay_ms
    subs    w19, w19, #1
    b.ne    sd_acmd41
    b       sd_init_fail
sd_ocr_ready:
    ldr     x0, =sd_ocr
    str     w20, [x0]
    tst     w20, #(1 << 30)         // CCS = SDHC/SDXC
    mov     w0, #0
    b.eq    1f
    mov     w0, #1
1:  ldr     x1, =sd_sdhc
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
    ldr     x0, =sd_resp
    ldr     w0, [x0]
    lsr     w0, w0, #16
    ldr     x1, =sd_rca
    str     w0, [x1]
    // CMD9 SEND_CSD (estado stand-by, antes do CMD7): tamanho
    // real do cartao p/ a expansao do PiOSFS no 1o arranque
    // (fs_expand_if_needed). Falha aqui nao impede o arranque:
    // sd_card_sectors fica 0 = desconhecido, sem expansao.
    // Resposta R2 de 136 bits nos registos RESP0..3 do EMMC:
    // RESP0=CSD[39:8] RESP1=CSD[71:40] RESP2=CSD[103:72]
    // RESP3=(lixo<<24)|CSD[127:104] (ver BCM2835 EMMC RESP).
    // sd_card_sectors/sd_csd vivem no fs.S (harness do fs sem
    // sd.S tem de ligar; 0 = desconhecido).
    ldr     x0, =sd_rca
    ldr     w1, [x0]
    lsl     w1, w1, #16
    mov     w0, #9
    mov     w2, #1                  // resposta 136 bits
    mov     w3, #0
    bl      sd_send_cmd
    cbnz    w0, sd_csd_done
    ldr     x0, =sd_resp
    ldr     x1, =sd_csd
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
    ldr     w3, =0x3FFFFF
    and     w2, w2, w3
    add     x2, x2, #1
    lsl     x2, x2, #10
sd_csd_store:
    ldr     x1, =sd_card_sectors
    str     x2, [x1]
sd_csd_done:
    ldr     x0, =sd_rca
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
    ldr     x0, =EMMC_BASE
    ldr     w1, [x0, #0x28]
    orr     w1, w1, #2              // DWIDTH 4-bit
    str     w1, [x0, #0x28]
2:  // relogio rapido ~20.8 MHz
    mov     w0, #1
    bl      sd_set_clock_div
    mov     w0, #1
    ldr     x1, =sd_ready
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
sd_read_blocks:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    bl      sd_init
    cbnz    w0, sd_read_fail
    ldr     x0, =EMMC_BASE
    // BLKSIZECNT: contagem<<16 | 512
    lsl     w1, w20, #16
    orr     w1, w1, #512
    str     w1, [x0, #0x04]
    // argumento: LBA (SDHC) ou byte offset (SDSC)
    ldr     x1, =sd_sdhc
    ldr     w1, [x1]
    cbnz    w1, 1f
    lsl     x19, x19, #9
1:  cmp     w20, #1
    b.eq    sd_cmd17
    mov     w0, #18
    mov     w1, w19
    mov     w2, #2
    ldr     w3, =((1 << 21) | (1 << 5) | (1 << 4) | (1 << 2) | (1 << 1))
    bl      sd_send_cmd
    b       sd_read_data
sd_cmd17:
    mov     w0, #17
    mov     w1, w19
    mov     w2, #2
    ldr     w3, =((1 << 21) | (1 << 4) | (1 << 1))
    bl      sd_send_cmd
sd_read_data:
    cbnz    w0, sd_read_fail
    mov     w22, #0                 // bloco atual
sd_block_loop:
    cmp     w22, w20
    b.ge    sd_wait_tc
    // esperar READ_RDY (bit5) ou erro
    ldr     x0, =EMMC_BASE
    ldr     x1, =SD_TIMEOUT
1:  ldr     w2, [x0, #0x30]
    ldr     w3, =0x017E8000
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
    ldr     x0, =EMMC_BASE
    ldr     x1, =SD_TIMEOUT
1:  ldr     w2, [x0, #0x30]
    tst     w2, #2                  // TRANSFER_DONE
    b.ne    2f
    ldr     w3, =0x017E8000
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

cmd_sdinfo:
    stp     x29, x30, [sp, #-16]!
    bl      sd_init
    cbnz    w0, 1f
    ldr     x0, =msg_sd_ok
    bl      print_string
    ldr     x0, =sd_rca
    ldr     w0, [x0]
    bl      print_dec
    ldr     x0, =msg_sd_sdhc
    bl      print_string
    ldr     x0, =sd_sdhc
    ldr     w0, [x0]
    bl      print_dec
    ldr     x0, =msg_sd_ocr
    bl      print_string
    ldr     x0, =sd_ocr
    ldr     w0, [x0]
    bl      print_hex
    ldr     x0, =msg_sd_card
    bl      print_string
    ldr     x0, =sd_card_sectors
    ldr     x0, [x0]
    bl      print_dec
    ldr     x0, =msg_sd_card_mb
    bl      print_string
    ldr     x0, =sd_card_sectors
    ldr     x0, [x0]
    lsr     x0, x0, #11             // setores -> MiB
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    b       2f
1:  ldr     x0, =msg_sd_fail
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
    ldr     x2, =sector_buf
    bl      sd_read_blocks
    cbnz    w0, mbr_fail
    ldr     x19, =sector_buf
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
    ldr     x2, =part2_lba
    str     w1, [x2]
    ldr     w1, [x0, #12]
    ldr     x2, =part2_sectors
    str     w1, [x2]
1:  ldr     x0, =msg_part
    bl      print_string
    add     w0, w20, #1
    bl      print_dec
    ldr     x0, =msg_part_type
    bl      print_string
    add     x0, x19, #446
    add     x0, x0, w20, uxtw #4
    ldrb    w0, [x0, #4]
    bl      print_hex
    ldr     x0, =msg_part_lba
    bl      print_string
    add     x0, x19, #446
    add     x0, x0, w20, uxtw #4
    ldr     w0, [x0, #8]
    bl      print_dec
    ldr     x0, =msg_part_size
    bl      print_string
    add     x0, x19, #446
    add     x0, x0, w20, uxtw #4
    ldr     w0, [x0, #12]
    bl      print_dec
    ldr     x0, =msg_part_sectors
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
    ldr     x0, =msg_mbr_fail
    bl      print_string
1:  ldp     x29, x30, [sp], #16
    ret

.section .rodata,"a",@progbits
msg_sd_ok:      .asciz "SD OK. RCA="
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
// CMD24 (1 bloco) / CMD25 (multi + auto CMD12). O controlador
// SDHCI trata do token de resposta de dados (0xE5 aceite);
// rejeicao/CRC aparece como erro de dados no INTERRUPT.
// No fim espera o cartao sair de busy (CMD13: ready + tran).
// ------------------------------------------------------------
sd_write_blocks:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    bl      sd_init
    cbnz    w0, sd_write_fail
    ldr     x0, =EMMC_BASE
    lsl     w1, w20, #16
    orr     w1, w1, #512
    str     w1, [x0, #0x04]         // BLKSIZECNT
    ldr     x1, =sd_sdhc
    ldr     w1, [x1]
    cbnz    w1, 1f
    lsl     x19, x19, #9
1:  cmp     w20, #1
    b.eq    sd_cmd24
    mov     w0, #25
    mov     w1, w19
    mov     w2, #2
    ldr     w3, =((1 << 21) | (1 << 5) | (1 << 2) | (1 << 1))
    bl      sd_send_cmd
    b       sd_write_data
sd_cmd24:
    mov     w0, #24
    mov     w1, w19
    mov     w2, #2
    ldr     w3, =((1 << 21) | (1 << 1))
    bl      sd_send_cmd
sd_write_data:
    cbnz    w0, sd_write_fail
    mov     w22, #0
sd_wblock_loop:
    cmp     w22, w20
    b.ge    sd_write_wait_tc
    ldr     x0, =EMMC_BASE
    ldr     x1, =SD_TIMEOUT
1:  ldr     w2, [x0, #0x30]
    ldr     w3, =0x017E8000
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
    ldr     x0, =EMMC_BASE
    ldr     x1, =SD_TIMEOUT
1:  ldr     w2, [x0, #0x30]
    tst     w2, #2                  // TRANSFER_DONE
    b.ne    2f
    ldr     w3, =0x017E8000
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

// sd_flush: barreira entre fases do diario PiOSFS v4.
// sd_write_blocks ja espera o fim do busy (CMD13 ready+tran)
// em cada escrita; sd_flush repete essa espera como barreira
// explicita. Limite honesto: nao ha comando de flush de cache
// interno do cartao ligado (SD nao expoe um flush generico
// como o eMMC CACHE_CTRL); se o cartao reordenar escritas na
// cache dele, a garantia do diario em hardware real fica por
// provar -- ver docs/PIOSFS-V4-E-USUARIOS.md.
sd_flush:
    ldr     x0, =sd_ready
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
1:  ldr     x0, =sd_rca
    ldr     w1, [x0]
    lsl     w1, w1, #16
    mov     w0, #13
    mov     w2, #2
    mov     w3, #0
    bl      sd_send_cmd
    cbnz    w0, 2f
    ldr     x0, =sd_resp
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
