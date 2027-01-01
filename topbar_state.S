.section .text,"ax",@progbits
// ============================================================
// BARRA SUPERIOR: estado real dos indicadores (LAN/Wi-Fi/BT)
// e texto do relogio.
//
// Este arquivo nao tem estado proprio (nem mutavel nem
// constante): cada funcao le as fontes de verdade que ja
// existem e traduz para o codigo que o desenho e os menus
// da barra consomem:
//
//   0 = desligado / sem ligacao
//   1 = ligado / conectado
//   2 = indisponivel (ligado na configuracao mas o hardware
//       nao respondeu, ou nem ha driver para ligar)
//
// Fontes (todas .word, lidas, nunca escritas aqui):
//   cfg_net_on     (settings.S) rede cabeada ativada
//   net_link       (net.S)      link Ethernet de pe (BMSR)
//   wifi_connected (settings.S) Wi-Fi conectado
//   cfg_bt_on      (settings.S) Bluetooth ligado na config.
//   bt_present     (net.S)      controlador BT respondeu HCI
//
// As tres funcoes de estado sao folhas: so usam x0-x2 e nao
// tocam em nenhum registrador callee-saved (x19-x28, x29).
// ============================================================

// topbar_state_lan: -> w0 = 1 se a rede cabeada esta ativada
// nas Configuracoes E o link Ethernet esta de pe; senao 0.
// (Ativada sem cabo e cabo com rede desativada dao os dois
// 0: para a barra, nao ha LAN utilizavel em nenhum dos casos.)
topbar_state_lan:
    ldr     x0, =cfg_net_on
    ldr     w0, [x0]
    cmp     w0, #0
    cset    w2, ne                  // w2 = cfg_net_on != 0
    ldr     x0, =net_link
    ldr     w0, [x0]
    cmp     w0, #0
    cset    w0, ne                  // w0 = net_link != 0
    and     w0, w0, w2
    ret

// topbar_state_wifi: -> w0 = 1 se wifi_connected != 0;
// senao 2 (indisponivel/sem driver).
//
// Honestidade: ainda nao ha driver Wi-Fi funcional. O que
// existe em net.S e a deteccao SDIO do chip (wifi_present =
// CYW43438 respondeu ao CMD5/CIS) e o wifi_fw_load_stub:
// sem o firmware brcmfmac43430-sdio.bin/.txt e sem
// SDPCM/BCDC nao ha scan nem associacao. Por isso
// wifi_present NAO e uma flag de "driver presente" e nao e
// usada aqui: chip detectado sem driver continua sem dar
// para conectar, logo o estado e 2, nunca 0 (que na barra
// significaria "desligado, da para ligar") nem 1 fingido.
// Quando o driver existir, ele deve expor uma flag real de
// driver presente e esta funcao passa a devolver 0 com
// driver presente e nao conectado.
topbar_state_wifi:
    ldr     x0, =wifi_connected
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w0, #1                  // conectado
    ret
1:  mov     w0, #2                  // sem driver: indisponivel
    ret

// topbar_state_bt: -> w0 =
//   0 se cfg_bt_on == 0 (desligado nas Configuracoes,
//     mesmo que o controlador tenha respondido antes);
//   1 se cfg_bt_on != 0 e bt_present != 0 (ligado e o
//     controlador respondeu ao HCI);
//   2 se cfg_bt_on != 0 mas bt_present == 0 (ligado nas
//     Configuracoes, mas o controlador nao respondeu).
topbar_state_bt:
    ldr     x0, =cfg_bt_on
    ldr     w0, [x0]
    cbz     w0, 2f                  // desligado: devolve 0
    ldr     x0, =bt_present
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w0, #1                  // ligado e presente
    ret
1:  mov     w0, #2                  // ligado, sem controlador
    ret
2:  mov     w0, #0
    ret

// topbar_clock_text: x0 = buf (>= 16 bytes) -> escreve
// "HH:MM:SS" com NUL (9 bytes usados), respeitando o
// formato 12/24h das Configuracoes (cfg_hora12, dentro de
// fmt_hora_buf). Preserva todos os callee-saved do chamador,
// incluindo x22.
//
// Por que so x22/x30 vao para a pilha (verificado lendo
// apps.S): clock_now salva/restaura x19/x20 e nao toca em
// x21-x29; fmt_hora_buf recebe o buf em x22 (so le, nao
// altera), salva/restaura x19/x20 e nao toca em x21,
// x23-x29. Logo o unico callee-saved em risco e o x22 do
// chamador, que aqui e emprestado como buf e restaurado
// no fim. x30 vai junto porque ha chamadas (bl).
topbar_clock_text:
    stp     x22, x30, [sp, #-16]!
    mov     x22, x0                 // buf no registrador que
                                    // fmt_hora_buf espera
    bl      clock_now               // w0=hora w1=min w2=seg
    bl      fmt_hora_buf            // w0/w1/w2 + x22=buf
    ldp     x22, x30, [sp], #16
    ret
