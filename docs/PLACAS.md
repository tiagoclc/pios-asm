# PiOS-ASM multi-placa: Pi 3 / Pi 4 / Pi 5 e preparação 4K

Desenvolvido por tiagoclc.

O mesmo código-fonte (100% assembly AArch64) compila três imagens.
**Estado honesto: só o Pi 3 está provado, e só em emulador
(QEMU `raspi3b`). Pi 4 e Pi 5 estão por provar em hardware.**
Nenhuma placa foi testada em hardware real ainda.

## Imagens e arranque

| Placa | SoC / CPU | Imagem | Comando |
|---|---|---|---|
| Raspberry Pi 3 | BCM2837, Cortex-A53 | `kernel8.img` | `make` |
| Raspberry Pi 4 | BCM2711, Cortex-A72 | `kernel8-2711.img` | `make pi4` |
| Raspberry Pi 5 | BCM2712, Cortex-A76 + RP1 | `kernel_2712.img` | `make pi5` |

`make placas` gera as três. As três podem coexistir na partição de
arranque: o `config.txt` usa as secções condicionais do firmware
(`[pi3]`/`[pi4]`/`[pi5]`) para escolher a imagem. Sem a secção
`[pi4]`, o Pi 4 procuraria `kernel8.img` (o nome do Pi 3) — por isso
o nome `kernel8-2711.img` só funciona com `kernel=` explícito, como
está no `config.txt`. No Pi 5, `pciex4_reset=0` mantém o RP1
inicializado pelo firmware (ver abaixo).

### Firmware por placa (`firmware/pi3|pi4|pi5/`)

Cada placa tem a sua pasta com os arquivos oficiais e licenças;
a imagem SD de cada placa monta da sua pasta
(`python3 tools/make_sd_image.py --board pi3|pi4|pi5`, omissão
pi3; `--board all` junta os três conjuntos + três kernels no
mesmo cartão). Manifesto único em `BOARD_FIRMWARE` no
`make_sd_image.py` (descarrega das fontes oficiais para a pasta
da placa na primeira vez; `--no-download` falha se faltar).

| Arquivo | Pi 3 | Pi 4 | Pi 5 |
|---|---|---|---|
| Bootloader cartão | `bootcode.bin` | — (EEPROM) | — (EEPROM) |
| Firmware VideoCore | `start.elf`+`fixup.dat` | `start4.elf`+`fixup4.dat` | — (EEPROM) |
| Device tree | `bcm2710-rpi-3-b[-plus].dtb` | `bcm2711-rpi-4-b/400/cm4.dtb` | `bcm2712-rpi-5-b.dtb` |
| Bluetooth patchram | `BCM43430A1.hcd` | `BCM4345C0.hcd` | `BCM4345C0.hcd` |
| Licenças | `LICENCE.broadcom`, `BCM-LEGAL.txt` | idem | idem |
| Kernel PiOS-ASM | `kernel8.img` | `kernel8-2711.img` | `kernel_2712.img` |
| config.txt | partilhado, secção `[pi3]` | `[pi4]` | `[pi5]`+`pciex4_reset=0` |

KMS futuro precisa de `overlays/vc4-kms-v3d.dtbo` (Pi 4) /
`vc4-kms-v3d-pi5.dtbo` (Pi 5) numa subpasta `overlays/` — o FAT
do `make_sd_image.py` só escreve a raiz; é pré-requisito do
driver KMS, registado aqui para não fingir que já lá está.
`tools/firmware/` é a localização antiga (só Pi 3); a fonte de
verdade passa a ser `firmware/<placa>/`.

Nota de compilação: os `.include` do assembler **não** passam pelo
pré-processador. Por isso `PIOS_BOARD` (macro `-D` do Makefile) só é
usado em `boot.S`, que exporta os equates (`PIOS_BOARD_ASM`,
`PERIPHERAL_BASE`, `EMMC_BASE`, `FB_MAX_W/H`, …) para os módulos
incluídos (`hal.S`, `sd.S`, `gui.S`, …).

## Deteção da placa (`hal.S`)

No arranque, `boot.S` guarda o `x0` que o firmware entrega (ponteiro
do device tree) e chama `hal_detect` depois de limpar o BSS, antes
de UART/framebuffer. Ordem de deteção:

1. **Device tree (FDT)** do firmware: valida magic/tamanhos com
   limites, percorre a estrutura e procura `brcm,bcm2837` /
   `brcm,bcm2711` / `brcm,bcm2712` na propriedade `compatible`.
2. **MIDR_EL1** (parte do núcleo): `0xD03`=A53→Pi 3,
   `0xD08`=A72→Pi 4, `0xD0B`=A76→Pi 5. Funciona sem DT
   (ex.: QEMU `-kernel`).
3. **Placa de compilação** (`PIOS_BOARD`), último recurso.

Variáveis consultáveis por todo o sistema: `hal_board` (3/4/5),
`hal_board_source` (1=DT, 2=MIDR, 3=compilação), `hal_dtb_ptr`,
`hal_midr`, `hal_board_mismatch` (1 se a placa detetada não é a da
imagem compilada — os drivers compilados são os da imagem, e isso é
dito, não escondido). Funções: `hal_board_name`,
`hal_board_source_name`, `hal_print_board`, `hal_field`,
`hal_driver_status`.

Onde se vê: linha `Placa: …` no arranque, comando `placa` e `info`
na shell série, e **Configurações > Sobre** (linha «Processador»
mostra `hal_board_name`). Gancho para o Monitor, quando houver
espaço: chamar `hal_board_name`/`hal_board_source_name` e desenhar
com `set_row_val` (settings.S) ou equivalente em apps.S; a linha da
RAM no Sobre continua estática («1 GB (Raspberry Pi 3)») até haver
deteção de RAM por DT/mailbox — não fingir.

## Camada de hardware (`hal.S`)

Código comum partilhado; diferenças isoladas nas tabelas
`hal_table_pi3/pi4/pi5` (campos `HAL_F_*`: base de periféricos,
GPIO, UART, mailbox, EMMC/SD, USB, Ethernet, controlador de IRQ,
GICC, PM/watchdog, base RP1, capacidades, RAM típica) e nos equates
de compilação em `boot.S`. `hal_driver_status(subsistema)` devolve:
0 implementado, 1 parcial/offset partilhado por provar,
2 estrutura sem driver (erro honesto), 3 não aplicável.

### Endereços (físicos ARM)

| | Pi 3 BCM2837 | Pi 4 BCM2711 | Pi 5 BCM2712/RP1 |
|---|---|---|---|
| Periféricos SoC | `0x3F000000` | `0xFE000000` | `0x107C000000` |
| GPIO | `0x3F200000` | `0xFE200000` | RP1 `0x1F000D0000` |
| UART PL011 | `0x3F201000` | `0xFE201000` | depuração `0x107D001000` |
| Mailbox | `0x3F00B880` | `0xFE00B880` | `0x107C013880` |
| SD | EMMC `0x3F300000` | EMMC2 `0xFE340000` | xdhci `0x107C0FF000` |
| USB | DWC2 `0x3F980000` | DWC2 `0xFE980000` (só USB-C OTG) | xHCI RP1 (PCIe) |
| Ethernet | LAN9514 via USB | GENET `0xFD580000` | GEM no RP1 (PCIe) |
| IRQ | local `0x40000000` | GIC-400 `0xFF841000/0xFF842000` | GIC `0x107FFF9000/0x107FFFA000` |
| Timer | genérico, IRQ local | genérico, PPI 30 via GIC | genérico, PPI 30 via GIC |
| Vídeo | mailbox FB legado | mailbox FB legado / KMS futuro | **sem FB legado; KMS futuro** |
| SMP | spin table `0xE0` | spin table `0xE0` | PSCI (SMC), sem driver ainda |

Pi 5: GPIO do cabeçalho, UART0 do cabeçalho, USB e Ethernet vivem no
**RP1**, atrás de PCIe. A janela `0x1F00000000` é a que o firmware
costuma deixar (com `pciex4_reset=0`); firmware mais novo pode
mover a janela — confirmar no arranque real antes de confiar, e
preferir ler a janela do root complex quando houver driver PCIe.
Os registos GPIO do RP1 **não** são os GPFSEL do BCM: o `uart_init`
do Pi 5 usa a UART de depuracao dedicada e não toca em mux GPIO.

### Matriz de estado por placa

Implementado = código existe; provado = executado e verificado.
«Por provar» = código existe mas nunca correu nessa placa/emulador.

| Subsistema | Pi 3 | Pi 4 | Pi 5 |
|---|---|---|---|
| Deteção (DT/MIDR) | provado QEMU raspi3b + Unicorn | provado QEMU raspi4b (MIDR) + Unicorn | implementado, Unicorn; hardware por provar |
| UART série | provado QEMU | mesmo PL011/offset, por provar | UART depuração, relógio assumido 48 MHz, por provar |
| Framebuffer/GUI | provado QEMU raspi3b 1024×768 | provado QEMU raspi4b (início de sessão); hardware por provar | sem driver (KMS futuro); mailbox com timeout, shell continua |
| IRQ/timer 100 Hz | local BCM2837, provado QEMU | GIC-400 novo (`hal_gic_*`); arranque raspi4b OK, ticks por confirmar na shell | GIC novo, por provar |
| SMP núcleos 1–3 | spin table, provado QEMU raspi3b | spin table, provado QEMU raspi4b 3/3; hardware por provar | sem driver PSCI (só núcleo 0) |
| SD/PiOSFS | EMMC, por provar em hardware | EMMC2 mesmo driver, por provar | sem driver (xdhci) |
| USB HID | DWC2+hub LAN9514, por provar em hardware | portas USB-A são xHCI VL805/PCIe: **sem driver** | xHCI RP1: **sem driver** |
| Depuração USB CDC-ACM | 3B/3B+: impossível (hub LAN9514); registo `depuracao.log` + série GPIO. Zero/3A+: `usbgadget otg` explícito | DWC2 USB-C gadget implementado, por provar em hardware | DWC2 BCM2712 USB-C gadget implementado, por provar em hardware (ver `docs/DEPURACAO-USB.md`) |
| Ethernet | LAN9514 (USB), por provar em hardware | GENET: **sem driver** | GEM RP1: **sem driver** |
| Wi-Fi/Bluetooth | esqueleto/deteção (CYW43438) | sem driver | sem driver |
| Áudio PWM | implementado, por provar em hardware | offsets partilhados, por provar | sem driver (sem jack; HDMI/RP1 futuro) |
| H.264 (software) | até 1280×720, por provar fps em hardware | até 3840×2160, por provar fps em hardware | até 3840×2160, por provar em hardware |

Na imagem Pi 5 o arranque não sonda SD/rede/som (endereços Pi 3/4
seriam errados): deteção + UART + GIC/timer + shell série é o que
está pronto, com mensagem honesta no arranque. Comandos que chamam
drivers inexistentes devem consultar `hal_driver_status` e devolver
erro claro — gancho descrito para `net.S`/`usb.S` quando saírem da
integração (hoje a guarda é o arranque Pi 5 não os chamar).

## Interface e mídia até 4K

- O pedido inicial ao firmware continua **1024×768** em todas as
  placas (resolução do layout atual; Pi 3 provado assim). A
  resolução real devolvida pela mailbox fica em
  `fb_width`/`fb_height` (validada 320–3840 × 240–2160) e as
  primitivas da GUI (`fill_rect`, `blend_pixel`, gradientes, texto,
  SSAA, desktop/launchpad/fade) recortam por ela via macros
  `SCR_W/SCR_H/CMP_SCR_W/CMP_SCR_H` — sem constantes 1024×768 nos
  caminhos principais de desenho. A cache do papel de parede guarda
  e repõe `fb_width/fb_height` ao desenhar fora do ecrã.
- `hal_layout(w,h,saida)` calcula as métricas escaladas para
  qualquer resolução até 3840×2160: escala 16.16
  (`min(w/1024, h/768)`, teto 4×), colunas/linhas de texto, altura
  do dock/título/ícone e bytes do framebuffer/cache. A 3840×2160:
  escala 2,8125×, dock 202 px, título 106 px, ícone 157 px,
  framebuffer 33 177 600 bytes. Provado em Unicorn
  (`tools/test_hal.py`), dito como tal — não é captura de ecrã 4K.
- Buffers: nas imagens Pi 4/Pi 5, `wp_cache` (papel de parede) e
  `md_img_buf` (imagens) estão dimensionados para 3840×2160×4
  (33,2 MB cada) e `MD_IMG_MAXW/H` = 3840×2160. No Pi 3 ficam
  1024×768: **não se promete 4K fluido no Pi 3** (GPU/RAM não
  chegam; o teto prático continua 1024×768 na interface).
- Ainda por ligar para 4K a sério: subir o pedido da mailbox
  (Pi 4) ou KMS (Pi 5), desktop/dock/janelas a usar `hal_layout`
  (hoje desenhados nas coordenadas 1024×768, recortados com
  segurança), `wp_scale_cover`/blit a usar `fb_width/fb_height` e
  pitch real, e fontes/escala de texto por `escala_q16`.
- H.264 por software (`docs/plano-h264.md`), teto por placa em
  `hal_h264_target` e no descodificador: Pi 3: 1280×720 (meta
  fluida 480p em software A53); Pi 4 e Pi 5: **3840×2160**
  (quadro atual + até 4 referências no DPB, ≈62 MB; provado bit a
  bit contra o ffmpeg em 1920×1080 e 3840×2160 no Unicorn).
  Atenção: o BCM2712 **não tem H.264 por hardware** (o bloco de
  vídeo é HEVC); 4K H.264 no Pi 5 é software no Cortex-A76 — sem
  promessa de fluidez até medir em hardware, e o quadro 4K é
  reduzido para a janela enquanto a interface desenhar nas
  coordenadas atuais. Pi 3/Pi 4 têm H.264 HW, mas sem driver
  VCHIQ não conta. Amostras (AU) acima de 4 MB devolvem erro
  claro, mesmo dentro do teto de resolução.

## Emuladores por placa

- Ambiente: QEMU 8.2.2, só até `raspi3b` — é onde o Pi 3 está
  provado (`tools/test_kernel_qemu.py`).
- Pi 4: `raspi4b` existe no QEMU ≥ 9.2. Foi compilado QEMU 9.2.4
  (só `aarch64-softmmu`) em `~/workspace/qemu-raspi4/` sem sudo
  (meson/ninja/libfdt como `.deb` extraídos no workspace; o pip não
  tinha meson — erro exato: `ERROR: Could not find a version that
  satisfies the requirement meson`). Teste:
  `python3 tools/test_raspi4b_qemu.py` — **5/5** no emulador
  `raspi4b` (revisão 1.5): banner, placa detetada Pi 4 por
  MIDR_EL1 sem mismatch, SMP 3/3, GUI de início de sessão por
  mailbox, captura rotulada
  `screens/41-qemu-raspi4b-inicio-sessao.png`. O raspi4b expôs
  duas coisas reais, corrigidas: sem MMU os acessos são Device e
  acessos não alinhados falham (daí `hal_mmu_init`, identidade
  RAM Normal não-cacheável/periféricos Device, também nos
  núcleos secundários) e o gestor de relógios PWM não é modelado
  (áudio fica só Pi 3, erro honesto nas outras). Emulador não é
  hardware: GENET, xHCI, EMMC2 real e mailbox real continuam por
  provar na placa.
- Pi 5: **não há máquina QEMU conhecida** para o Pi 5/BCM2712+RP1.
  `raspi4b` é só aproximação dita com verdade (muda USB, Ethernet,
  GPIO/RP1, vídeo e SMP/PSCI). Pi 5 só se prova em hardware.

## Ordem de teste em hardware (por placa)

1. Cartão com as três imagens + `config.txt`; série 115200 8N1
   ligada antes de alimentar. Esperar banner + linha `Placa: …`
   com deteção por device tree e sem aviso de mismatch.
2. `placa`, `info`, `nucleo` (ticks a avançar = timer/IRQ vivos),
   `heap`, `tarefas`.
3. HDMI: `gui` entra/sai; confirmar resolução e cores.
4. SD: `sdinfo`, `mbr`, `ls` (Pi 4: EMMC2; Pi 5: só depois do
   driver xdhci — hoje deve dar erro honesto, não pendurar).
5. USB/Ethernet só onde há driver (Pi 3); Pi 4/Pi 5 devem falhar
   com erro claro até GENET/xHCI/RP1 existirem.
6. Registar: versão do firmware, fonte de deteção, primeira linha
   que falhar. Sem esse registo, nada passa a «provado».

## Nota pronta para README/release (integração)

> Multi-placa (v0.8): o mesmo código compila `kernel8.img` (Pi 3),
> `kernel8-2711.img` (Pi 4) e `kernel_2712.img` (Pi 5), com deteção
> da placa no arranque (device tree/MIDR), camada de hardware
> `hal.S`, GIC-400 para Pi 4/Pi 5 e interface/buffers preparados
> até 3840×2160 nas imagens Pi 4/Pi 5. Só o Pi 3 está provado, em
> QEMU `raspi3b`; Pi 4/Pi 5 estão por provar em hardware (GENET,
> xHCI, RP1 e KMS ainda sem driver, com erro honesto). Ver
> `docs/PLACAS.md`. Desenvolvido por tiagoclc.
