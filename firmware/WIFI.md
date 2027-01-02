# Firmware Wi-Fi oficial (Broadcom/Cypress/Synaptics)

Desenvolvido por tiagoclc — o PiOS-ASM; os binários desta
página **não são código nosso** nem são MIT. São o firmware
oficial redistribuível do chip Wi-Fi/Bluetooth de cada placa,
necessário para o kernel carregar no chip por SDIO. A presença
dos arquivos não prova o driver: nenhuma placa foi testada em
hardware real ainda.

## Placa, chip e arquivos

| Placa | Chip Wi-Fi | Rádio | Firmware (`.bin`) | Nomes em `firmware/<placa>/` |
|---|---|---|---|---|
| Raspberry Pi 3 Model B | CYW43438 (BCM43438, id 43430a1) | 2,4 GHz, 802.11b/g/n, Bluetooth 4.1 | build 43436s, versão **7.45.96.s1** (2023-06-14), tags `idsup`, `extsae`, `mfp` | `brcmfmac43430-sdio.raspberrypi,3-model-b.{bin,clm_blob,txt}` + genéricos `brcmfmac43430-sdio.{bin,clm_blob,txt}` |
| Raspberry Pi 3 Model B+ | CYW43455 (BCM4345/6) | 2,4 + 5 GHz, 802.11ac, Bluetooth 4.2 | variante *standard*, versão **7.45.265** (2023-08-29), tags `extsae`, `mfp`, sem `idsup` | `brcmfmac43455-sdio.raspberrypi,3-model-b-plus.{bin,clm_blob,txt}` + genéricos `brcmfmac43455-sdio.{bin,clm_blob,txt}` |
| Raspberry Pi 4 Model B | CYW43455 (BCM4345/6) | 2,4 + 5 GHz, 802.11ac, Bluetooth 5.0 | o mesmo 7.45.265 *standard* do 3B+ | `brcmfmac43455-sdio.raspberrypi,4-model-b.{bin,clm_blob,txt}` + genéricos |
| Raspberry Pi 400 e Compute Module 4 (revisão do chip 4345/9) | CYW43456 | 2,4 + 5 GHz, 802.11ac, Bluetooth 5.0 | versão **7.45.96.252** (2026-11-17), tags `extsae`, `mfp`, sem `idsup` | `brcmfmac43456-sdio.raspberrypi,400.{bin,clm_blob,txt}`, `brcmfmac43456-sdio.raspberrypi,4-compute-module.{bin,clm_blob,txt}` + genéricos `brcmfmac43456-sdio.{bin,clm_blob,txt}` |
| Raspberry Pi 5 Model B | CYW43455 (BCM4345/6) | 2,4 + 5 GHz, 802.11ac, Bluetooth 5.0 | o mesmo 7.45.265 *standard* do 3B+/4B | `brcmfmac43455-sdio.raspberrypi,5-model-b.{bin,clm_blob,txt}` + genéricos |

Notas de mapeamento, para não trocar as placas:

- **43456 não é o chip do Pi 4B nem do Pi 5B.** É o do Pi 400
  e de Compute Module 4 com revisão 9 do chip. Como
  `firmware/pi4/` já traz os device trees do Pi 400 e do CM4,
  os arquivos 43456 ficam nessa pasta, junto dos nomes
  `brcmfmac43455-sdio.raspberrypi,4-compute-module.*` para CM4
  com o chip 43455. O kernel decide pelo id/revisão que o chip
  responde no SDIO, não pelo nome da pasta.
- **Pi 3B, Pi 4B e Pi 5B não têm firmware 43456**, e o Pi 5B usa
  exatamente o mesmo `.bin`, `.clm_blob` e `.txt` do 3B+ e do
  4B — só muda o nome específico da placa.
- No Pi 3B, o nome específico da placa
  (`...raspberrypi,3-model-b.bin`) **não** é o binário genérico
  43430: no pacote oficial ele aponta para o build
  `brcmfmac43436s-sdio.bin` 7.45.96.s1. O genérico
  `brcmfmac43430-sdio.bin` é a versão antiga **7.45.98**
  (2021-07-19), com `idsup` mas **sem `extsae`/`mfp`** — ou
  seja, sem WPA3. O kernel deve preferir sempre o nome
  específico da placa e usar o genérico só como último recurso.
- A variante *minimal* do 43455 (mais clientes em modo AP,
  sem 802.11k/v/r, DFS radar, OBSS e diversidade de antena)
  existe na fonte oficial, mas não está incluída: a *standard*
  é a predefinida do pacote (prioridade 50 contra 10 da
  *minimal* no `update-alternatives`).

## Como o kernel escolhe

Cada chip precisa do trio com o mesmo prefixo: `.bin`
(firmware), `.clm_blob` (matriz regulatória de país/canais) e
`.txt` (NVRAM: parâmetros de rádio da placa). A ordem de
escolha é a do driver `brcmfmac` do Linux: primeiro o nome
específico da placa, derivado do `compatible` do device tree
(ex.: `raspberrypi,5-model-b`), e só depois o nome genérico
`brcmfmac<chip>-sdio.*`. Os três arquivos têm de vir do mesmo
conjunto; não misturar `.bin` de um chip com `.txt` de outro.

Na fonte oficial vários nomes são links simbólicos para o
mesmo conteúdo. Aqui estão como cópias reais, porque a
partição de arranque é FAT e não tem links: nomes diferentes
com o mesmo SHA-256 são cópias idênticas de propósito. Os
nomes passam de 8.3 e têm vírgulas, por isso a imagem SD
precisa de nomes longos VFAT para o kernel os encontrar.

## Origem, tamanho, SHA-256 e licença

Fonte única: repositório oficial `RPi-Distro/firmware-nonfree`,
branch `trixie`, commit
`323b1ec66b69c7b8f0f5cfa47e282d085b2e129e` (pacote
`firmware-brcm80211 1:20260519-1~bpo13+1+rpt4`, o que o
Raspberry Pi OS instala), pasta `debian/added-firmware/`.
Cada linha abaixo é o arquivo real de origem; os nomes
específicos de placa são cópias dele, como indicado na tabela
de placas.

| Arquivo de origem | Bytes | SHA-256 | Licença |
|---|---:|---|---|
| [`cypress/cyfmac43430-sdio.bin`](https://raw.githubusercontent.com/RPi-Distro/firmware-nonfree/323b1ec66b69c7b8f0f5cfa47e282d085b2e129e/debian/added-firmware/cypress/cyfmac43430-sdio.bin) | 399344 | `0717f8e798f3962230e76e9d840385ba127a38d31d6a55acd5c97cf53e4acc9d` | Cypress |
| [`cypress/cyfmac43430-sdio.clm_blob`](https://raw.githubusercontent.com/RPi-Distro/firmware-nonfree/323b1ec66b69c7b8f0f5cfa47e282d085b2e129e/debian/added-firmware/cypress/cyfmac43430-sdio.clm_blob) | 4733 | `3376b9c9b32d16bf762e21c7fafb665365070ae240d092498d0d1987c22022aa` | Cypress |
| [`brcm/brcmfmac43430-sdio.txt`](https://raw.githubusercontent.com/RPi-Distro/firmware-nonfree/323b1ec66b69c7b8f0f5cfa47e282d085b2e129e/debian/added-firmware/brcm/brcmfmac43430-sdio.txt) | 1121 | `fc3949a4c32f07c18308e7e145c7615be314158e7d714a80e04e4791f16495f9` | ver NVRAM abaixo |
| [`brcm/brcmfmac43436s-sdio.bin`](https://raw.githubusercontent.com/RPi-Distro/firmware-nonfree/323b1ec66b69c7b8f0f5cfa47e282d085b2e129e/debian/added-firmware/brcm/brcmfmac43436s-sdio.bin) (é o `.bin` do nome `raspberrypi,3-model-b`) | 442211 | `68b9bcc9855d91733cd44c21de4cb507c91b0d32d838c0696def5eb96c99e2de` | Synaptics |
| [`cypress/cyfmac43455-sdio-standard.bin`](https://raw.githubusercontent.com/RPi-Distro/firmware-nonfree/323b1ec66b69c7b8f0f5cfa47e282d085b2e129e/debian/added-firmware/cypress/cyfmac43455-sdio-standard.bin) | 609309 | `d608f866582519c0a28d86db43040f4f1b98dd1d153e72e9752586546b4a36c3` | Cypress |
| [`cypress/cyfmac43455-sdio.clm_blob`](https://raw.githubusercontent.com/RPi-Distro/firmware-nonfree/323b1ec66b69c7b8f0f5cfa47e282d085b2e129e/debian/added-firmware/cypress/cyfmac43455-sdio.clm_blob) | 2676 | `9823842cae9fb9a5dd1e5fb31f595516ec7deee341354bef30bb3026eee29cc1` | Cypress |
| [`brcm/brcmfmac43455-sdio.txt`](https://raw.githubusercontent.com/RPi-Distro/firmware-nonfree/323b1ec66b69c7b8f0f5cfa47e282d085b2e129e/debian/added-firmware/brcm/brcmfmac43455-sdio.txt) | 2074 | `ca709be81a78bdb6932936374f39943acbd7af07fae6151011127599a3ce9e3d` | ver NVRAM abaixo |
| [`brcm/brcmfmac43456-sdio.bin`](https://raw.githubusercontent.com/RPi-Distro/firmware-nonfree/323b1ec66b69c7b8f0f5cfa47e282d085b2e129e/debian/added-firmware/brcm/brcmfmac43456-sdio.bin) | 593869 | `dc4429f13b59f8c271e940c28b2a197455a8e02270fcc7a2f9036aa1e4c739fb` | Synaptics |
| [`brcm/brcmfmac43456-sdio.clm_blob`](https://raw.githubusercontent.com/RPi-Distro/firmware-nonfree/323b1ec66b69c7b8f0f5cfa47e282d085b2e129e/debian/added-firmware/brcm/brcmfmac43456-sdio.clm_blob) | 7163 | `2dbd7d22fc9af0eb560ceab45b19646d211bc7b34a1dd00c6bfac5dd6ba25e8a` | Synaptics |
| [`brcm/brcmfmac43456-sdio.txt`](https://raw.githubusercontent.com/RPi-Distro/firmware-nonfree/323b1ec66b69c7b8f0f5cfa47e282d085b2e129e/debian/added-firmware/brcm/brcmfmac43456-sdio.txt) | 2053 | `44e0bb322dc1f39a4b0a89f30ffdd28bc93f7d7aaf534d06d229fe56f6198194` | ver NVRAM abaixo |

A atribuição de licença por arquivo é a do
[`debian/copyright`](https://raw.githubusercontent.com/RPi-Distro/firmware-nonfree/323b1ec66b69c7b8f0f5cfa47e282d085b2e129e/debian/copyright)
desse commit: padrões `*43430*` e `*43455*` são Cypress
(`binary-redist-Cypress`), padrões `*43436*` e `*43456*` são
Synaptics. Os textos completos estão em
`LICENCE.cypress-wifi.txt` e `LICENCE.synaptics-wifi.txt`,
nesta pasta, e têm de acompanhar qualquer imagem ou cópia
que inclua estes binários.

### A licença permite redistribuir? Sim, com limites claros

As duas licenças permitem reproduzir e distribuir o software
**em forma binária (código-objeto), sem modificações, apenas
para uso com os circuitos integrados do respetivo fabricante**
(Cypress ou Synaptics). É isso que autoriza estes arquivos
numa imagem SD para placas Raspberry Pi com esses chips.
Fora disso, não é permitido:

- não é software livre nem MIT: licença não exclusiva e
  **intransferível**, sem direito a modificar, adaptar, criar
  derivados, descompilar ou fazer engenharia reversa;
- não remover avisos de copyright; manter os textos de
  licença junto dos binários;
- sem garantia e sem suporte do fabricante; restrições de
  exportação e de uso em sistemas de suporte de vida;
- usar o firmware noutro chip, ou distribuir uma versão
  alterada, fica fora da licença.

## NVRAM (`.txt`): o que lá está e o que o kernel tem de corrigir

Os três `.txt` foram lidos por completo. Pontos que o driver
não pode ignorar:

- **`macaddr` é um placeholder, não é o MAC da placa.**
  43430: `macaddr=00:90:4c:c5:12:38` e
  `il0macaddr=00:90:4c:c5:12:38`. 43455 e 43456:
  `macaddr=b8:27:eb:74:f2:6c`, o mesmo em todas as placas.
  Se o kernel carregar a NVRAM tal como está, todas as placas
  apresentam o mesmo endereço MAC. O kernel tem de substituir
  o MAC pelo endereço único da placa (OTP/device tree) antes
  ou logo após carregar o firmware, como faz o Linux.
- **Não há NVRAM distinta por modelo no 43455.** No pacote
  oficial, 3B+, 4B, CM4, 5B e 500 apontam todos para o mesmo
  `brcmfmac43455-sdio.txt` (`boardtype=0x6e4`,
  `boardrev=0x1304`, `xtalfreq=37400`, `btc_mode=1` repetido
  duas vezes). O nome específico da placa existe para o
  kernel escolher, não porque o conteúdo mude.
- O `.txt` do 43456 é quase igual ao do 43455: mudam os
  parâmetros de amplificador (`AvVmid_c0`, `pa2ga0/a1`,
  `pa5ga0/a1`) e falta o `btc_params50`. O do 43430 é outro
  conjunto (`boardtype=0x0726`, `boardrev=0x1202`, só 2,4 GHz)
  e é o único com `ccode=ALL`.
- **País/regulação:** 43455 e 43456 não trazem `ccode` nem
  `regrev`. O país tem de ser definido pelo kernel a partir
  da configuração do utilizador e aplicado com o `.clm_blob`;
  sem isso, canais e potências podem ficar errados ou
  ilegais para o país. O `ccode=ALL` do 43430 também não
  dispensa definir o país real.
- Licença dos `.txt`: o `debian/copyright` tem duas entradas
  que se sobrepõem — os padrões `brcm/brcmfmac43430*.txt` e
  `brcm/brcmfmac43455-sdio.*.txt` estão atribuídos a
  Linaro/Raspberry Pi sob GPL-2, e os padrões
  `debian/added-firmware/*/*43430*`/`*43455*`/`*43456*` às
  licenças Cypress/Synaptics. Nas duas leituras a
  redistribuição é permitida; manter a atribuição e não
  apresentar os `.txt` como código nosso.

## WPA3: limites por firmware

O histórico oficial do pacote
([`debian/changelog`](https://raw.githubusercontent.com/RPi-Distro/firmware-nonfree/323b1ec66b69c7b8f0f5cfa47e282d085b2e129e/debian/changelog))
regista, em 2026-11-23 (rpt3), «Add WPA3 support for 3B, Zero
W, Zero 2 W, Pi 400» e a subida do 43455 para 7.45.286; e, em
2026-12-09 (rpt4), a **reversão do 43455 para 7.45.265** por
problemas de Wi-Fi reportados com o 7.45.286. Os arquivos
acima são os do rpt4, já revertidos — não usar o 7.45.286.

- **Pi 3B (7.45.96.s1):** tem `extsae` (SAE por autenticação
  externa), `mfp` (quadros de gestão protegidos) e `idsup`
  (handshake WPA2 dentro do firmware). WPA3-Personal depende
  de o kernel implementar a parte SAE do lado do anfitrião.
  O binário genérico 7.45.98 não tem `extsae`: com ele, só
  WPA2.
- **Pi 3B+/4B/5B (43455, 7.45.265):** tem `extsae` e `mfp`,
  mas **não tem `idsup`** — o handshake de 4 vias WPA2/WPA3 e
  a renovação de chaves de grupo têm de ser feitos pelo
  kernel/anfitrião, não pelo chip. No Raspberry Pi OS, o
  pacote instala ainda `roamoff=1 feature_disable=0x282000`
  (`debian/rpi-brcmfmac.conf`), que desliga o SAE e o
  handshake feitos pelo firmware e entrega esse trabalho ao
  `wpa_supplicant`, por estabilidade em redes mistas
  WPA2/WPA3; isso não desliga o WPA3, muda quem o executa.
  No PiOS-ASM não há `wpa_supplicant`: SAE, PMF e o handshake
  são trabalho do kernel. SAE sem PMF é uma combinação
  inválida — WPA3 exige PMF ligado.
- **Pi 400/CM4 (43456, 7.45.96.252):** `extsae` e `mfp`, sem
  `idsup`, com referências a SAE H2E no binário. As mesmas
  obrigações do lado do kernel que no 43455.
- **OWE / Wi-Fi Enhanced Open: não prometido em nenhum
  deles.** Nem o changelog nem as tags do firmware provam
  suporte a OWE nestas versões (uma versão antiga do 43455,
  7.45.234, rejeitava o AKM de OWE). Só afirmar OWE depois de
  teste em hardware real contra um AP OWE.
- WPA3-Enterprise, FT-SAE e modo AP com WPA3 não estão
  provados por estes arquivos; tratá-los como por fazer até
  haver teste em placa real.
