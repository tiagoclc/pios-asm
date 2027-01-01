# Depuração por USB (CDC-ACM) e registo em arquivo

Desenvolvido por tiagoclc.

Consola de depuração sem adaptador série GPIO, onde o hardware
permite de verdade: no Pi 4 e no Pi 5 o PiOS-ASM apresenta-se ao
PC como uma porta série USB (CDC-ACM) pelo conector USB-C, com a
mesma shell/log da série GPIO. No Pi 3B/3B+ isso é fisicamente
impossível (ver matriz) e a alternativa real é o registo de
depuração em memória gravável em arquivo no cartão, mais a série
GPIO de sempre.

**Estado honesto: nada disto foi testado em hardware real.**
Protocolo, descritores e programação de registos DWC2 estão
provados em Unicorn com registos simulados
(`tools/test_usbgadget.py`, 31/31) e o arranque em QEMU
`raspi4b`/`raspi3b` (`tools/test_usbgadget_qemu.py`, 7/7, com a
limitação do emulador dita abaixo). Enumeração real — VBUS, PHY,
tempos, o PC a reconhecer a porta — só a placa prova.

## Matriz por placa

| Placa | Gadget CDC-ACM | Porta / controlador | Como arranca |
|---|---|---|---|
| Pi 4 / Pi 400 | Sim (implementado, por provar em hardware) | USB-C; DWC2 do BCM2711 em `0xFE980000`, modo dispositivo forçado (não há pino ID) | Automático no arranque, antes do banner |
| Pi 5 / 500 | Sim (implementado, por provar em hardware) | USB-C; DWC2 do BCM2712 em `0x100480000` (`usb@480000` no DT do firmware). As portas USB-A são xHCI do RP1, outra coisa | Automático no arranque, antes do banner |
| Pi 3B / 3B+ | **Não. Nunca.** | O DWC2 está soldado atrás do hub LAN9514 (portas USB-A + Ethernet, só host) e o micro-USB é só alimentação, sem dados | Não arranca; `usbgadget ligar` recusa e explica |
| Pi Zero / Zero W / Zero 2 W, Pi 3A+ | Sim, explícito (mesmo código, por provar) | Porta micro-USB de dados (não `PWR IN`); DWC2 em `0x3F980000` exposto direto | Só com `usbgadget otg` na shell (ver abaixo) |
| CM4 / CM5 | Não tratado | OTG exposto na placa IO, mas sem prova nem deteção própria | — |

Notas da matriz:

- A deteção de placa (`hal.S`) distingue Pi 3/4/5, mas **não**
  distingue 3B de 3A+/Zero (mesmo SoC). Por isso na imagem Pi 3 o
  gadget nunca arranca sozinho: `usbgadget otg` é o utilizador a
  afirmar «esta placa expõe OTG». Num 3B esse comando ligaria o
  DWC2 atrás do hub em modo dispositivo e partiria o host
  USB/Ethernet sem ganhar porta nenhuma — não o faça num 3B.
- Pi 4: **não** ponha `otg_mode=1` no `config.txt` (troca o
  USB-C para o xHCI host e mata o gadget). `dtoverlay=dwc2` é
  coisa do Linux/device tree; o PiOS-ASM bare-metal não precisa
  nem usa. Os comentários estão no `config.txt`.
- Pi 5: o modo é PIO/slave, sem DMA, de propósito — há relatos
  de DMA de gadget no BCM2712 a falhar nos endpoints OUT, e PIO
  também evita aliases de barramento diferentes por placa. Para
  uma consola de texto, PIO chega de sobra.
- O mesmo DWC2 não pode ser host e gadget ao mesmo tempo. Se o
  gadget estiver ativo, `usb`/`net` recusam roubar o controlador;
  se o host USB/HID já estiver ativo, `usbgadget ligar/otg`
  recusa (reinicie sem executar `usb`/`net`, ou
  `usbgadget desligar` primeiro no sentido inverso). No Pi 4/Pi 5
  isto não afeta teclado/rato nas portas USB-A (xHCI separado,
  ainda sem driver — ver `docs/PLACAS.md`).

## Como usar (Pi 4 / Pi 5)

1. Alimente o Pi de forma a sobrar o USB-C para dados: o
   recomendado é alimentação separada (GPIO 5V/GND ou fonte
   adequada com passagem de dados) e um cabo USB-C **de dados**
   do Pi ao PC. Alimentar só pela porta USB do PC pode não chegar
   (sobretudo Pi 5) e causar reinícios a meio da enumeração. O
   descritor declara-se self-powered (0 mA do barramento) por
   esta razão.
2. Arranque o PiOS-ASM. A linha de arranque diz se a depuração
   USB ficou ativa ou o erro (ver códigos abaixo). O registo de
   arranque fica guardado num anel de 4 KiB e é enviado ao PC
   assim que a porta enumerar — não é preciso estar ligado desde
   o primeiro segundo, mas só ficam os últimos ~4 KiB antes de
   enumerar.
3. No PC aparece uma porta série USB:
   - Linux: `/dev/ttyACM0` (driver `cdc_acm` do sistema);
     `screen /dev/ttyACM0 115200`, `minicom -D /dev/ttyACM0` ou
     `picocom /dev/ttyACM0`. Pode precisar de grupo `dialout`.
   - macOS: `/dev/tty.usbmodem*` (driver CDC-ACM do sistema).
   - Windows: porta COM nova (driver `usbser.sys` do sistema,
     liga pela classe CDC-ACM). Veja no Gestor de Dispositivos.
   O baud rate é decorativo em CDC-ACM (o `SET_LINE_CODING` é
   aceite e guardado, mas não muda velocidade nenhuma); use
   115200 por hábito.
4. O que escreve no terminal USB entra na mesma shell/GUI que a
   série GPIO (incluindo o controlo da GUI por série: setas,
   `q`, etc.), e tudo o que a consola imprime sai pelas duas
   vias. O início de sessão continua a ser exigido para comandos
   da shell, venham de onde vierem.
5. Comandos na shell:
   - `usbgadget` / `usbgadget status` — estado, endereço,
     velocidade enumerada, DTR, contadores (setups, resets,
     bytes enviados/recebidos/descartados) e registos crus
     (`GSNPSID`, `GINTSTS`, `GOTGCTL`, `DSTS`) para depurar.
   - `usbgadget ligar` — (re)liga o gadget (Pi 4/Pi 5).
   - `usbgadget desligar` — soft-disconnect; o PC vê o
     dispositivo sair. A série GPIO e o registo continuam.
   - `usbgadget otg` — só Pi Zero/3A+ (ver matriz).
   - `log`, `log salvar`, `log auto` — registo em arquivo,
     abaixo; funciona em todas as placas.

Estados (`estado=` no status): 0 desligado, 1 aguardando
host/reset, 2 enumerando, 3 configurado (CDC-ACM ativo),
4 erro. Erros (`erro=`): 1 sem controlador (GSNPSID não responde
— domínio de alimentação/clock desligado?), 2 continua em modo
host (QEMU, ou `otg_mode=1` no Pi 4), 3 timeout de reset do
núcleo, 4 FIFO pequena demais, 5 placa detetada não é a da
imagem. Nos comandos, 6 = host USB ativo no mesmo DWC2,
7 = Pi 3 sem confirmação OTG.

VID/PID `0x1209:0x5049` são provisórios (faixa de testes
pid.codes; trocar por PID registado antes de distribuir). Os
drivers do PC ligam pela classe CDC-ACM, não pelo VID/PID.
Produto: «PiOS-ASM Depuracao USB», fabricante «tiagoclc»,
série «pios-asm-0001».

## Pi 3B/3B+: alternativas reais

- **Registo em arquivo (cartão):** tudo o que a consola imprime
  entra num anel de 16 KiB em memória, em todas as placas, desde
  o arranque. `log` mostra estado e cauda; `log salvar` grava
  `depuracao.log` na raiz do PiOSFS (partição 2 do cartão,
  sobrescreve), legível depois no Gerenciador de arquivos ou
  montando o cartão noutro sistema que leia PiOSFS. `log auto`
  liga/desliga gravação automática a cada 30 s quando há dados
  novos (desligado por omissão: escrita no SD tem custo e
  desgaste; se gravar falhar, desliga-se e diz). Limite honesto:
  se o sistema pendurar antes de gravar, o registo em memória
  perde-se — `log auto` encurta essa janela para 30 s, não a
  elimina.
- **Pen USB não serve** para o registo: não há driver de
  armazenamento USB host (só HID e LAN9514). O meio é o cartão.
- **Série GPIO (ao vivo):** UART0 PL011 nos GPIO 14 (TX) /
  15 (RX), 115200 8N1, como sempre. É a única consola ao vivo
  no 3B — o adaptador série continua a ser preciso nessa placa,
  e só nela.
- HDMI + teclado USB continuam a servir para a GUI/shell local.

## Como está implementado (`usbgadget.S`)

- Módulo novo, incluído depois de `usb.S` (host HID). Edições
  cirúrgicas: `boot.S` (arranque após `uart_init`, espelho em
  `uart_putc`, leitura em `uart_try_getc`, comandos `usbgadget`/
  `log`, autosave no ciclo da shell), `hal.S`
  (`HAL_F_USBGADGET`, `HAL_CAP_USBGADGET`,
  `HAL_SUB_USBGADGET`, endereços/estado por placa), `usb.S`
  (guarda contra roubar o DWC2), `Makefile`, `config.txt`
  (comentários).
- DWC2 em modo dispositivo forçado, slave/PIO, polling com
  timeouts e sem interrupções para o CPU. O poll corre com
  travão de ~20 µs a partir dos ciclos que já sondam a série
  (shell/GUI/rede) e quando o anel TX enche durante saída longa.
  Se o controlador não responder, fica o erro registado e o
  sistema segue — nunca pendura o arranque.
- Enumeração completa: reset, EnumDone (HS 512 / FS 64 no bulk),
  descritores device/configuração (IAD + interfaces CDC-ACM e
  dados + funcionais header/call-management/ACM/union),
  strings pt-BR, device qualifier e other-speed, `SET_ADDRESS`
  aplicado só depois do status, `SET_CONFIGURATION`,
  `GET_STATUS`, halt/clear-halt de endpoint com reposição de
  toggle, `SET/GET_LINE_CODING`, `SET_CONTROL_LINE_STATE`
  (DTR/RTS guardados) com notificação `SERIAL_STATE` (DCD+DSR)
  no EP3 interrupt, pedidos inválidos com STALL no EP0.
- Endpoints: EP0 controlo, EP1 IN bulk (consola → PC), EP2 OUT
  bulk (PC → shell, com NAK quando o anel RX está cheio), EP3 IN
  interrupt (notificações). FIFOs dimensionadas pela
  profundidade real lida de `GHWCFG3`.
- Anéis: TX 4 KiB (antes de enumerar descarta o mais antigo —
  fica a cauda do arranque; depois de configurado descarta o
  novo e conta, para não corromper o fluxo), RX 1 KiB, registo
  16 KiB. O DTR não trava o envio: o log sai mesmo sem terminal
  aberto no PC, desde que enumerado.
- A consola assume o núcleo 0 como emissor, como já assumia a
  série GPIO; impressão concorrente de outro núcleo pode perder
  caracteres no registo, tal como já podia baralhar a série.

## Prova e limites

- **Unicorn** (`tools/test_usbgadget.py`, 31/31): assembly real
  contra registos DWC2 simulados com semântica W1C/pop/FIFO.
  Simula a enumeração do PC (reset, EnumDone HS, descritores com
  parse independente, endereço/configuração, line coding,
  DTR + notificação, bulk nos dois sentidos, stall, halt,
  `depuracao.log` com fs simulado) e, na imagem Pi 3, a recusa
  no 3B sem tocar no DWC2, o arranque tipo Zero/3A+ e a recusa
  com host ativo. Prova protocolo e programação de registos;
  **não** prova VBUS/PHY/tempos nem que o PC reconhece a porta.
- **QEMU** (`tools/test_usbgadget_qemu.py`, 7/7): `raspi4b` —
  o DWC2 emulado responde aos registos mas é só host, sem modo
  dispositivo nem forma de enumerar no PC; o resultado é a linha
  de arranque com erro 2 e o sistema a seguir sem pendurar,
  exatamente o comportamento honesto desenhado. `raspi3b` —
  linha do Pi 3B e comandos `usbgadget`/`log`/`help` conduzidos
  pela série. Não há máquina QEMU do Pi 5.
- **Hardware: nada.** Primeira prova real, por ordem: (1) Pi 4
  alimentado à parte, cabo de dados ao PC, linha de arranque
  «ativa»; (2) PC enumera porta série CDC-ACM sem driver extra;
  (3) registo de arranque chega ao terminal; (4) `help` escrito
  no terminal USB executa na shell; (5) desligar/religar o cabo
  e `usbgadget` mostra resets/estado a acompanhar; (6) repetir
  no Pi 5; (7) só depois Zero/3A+ com `usbgadget otg`. Registar
  placa, firmware, cabo/alimentação e a primeira linha que
  falhar — sem esse registo, nada passa a «provado».

## Nota pronta para README/release (integração)

> Depuração por USB: no Pi 4 e no Pi 5 o PiOS-ASM apresenta-se
> ao PC como porta série CDC-ACM pelo USB-C (log de arranque e
> shell sem adaptador série GPIO), com comandos `usbgadget` e
> `log`. No Pi 3B/3B+ não há gadget possível (DWC2 atrás do hub
> LAN9514); fica o registo em memória gravável em
> `depuracao.log` no cartão e a série GPIO. Implementado em
> assembly (`usbgadget.S`), provado em Unicorn com registos DWC2
> simulados e em QEMU; enumeração real por provar em hardware.
> Ver `docs/DEPURACAO-USB.md`. Desenvolvido por tiagoclc.
