# PiOS-ASM v0.12

Sistema operacional bare-metal 100% assembly AArch64 para
Raspberry Pi 3, 4 e 5, com interface moderna estilo macOS.
Desenvolvido por tiagoclc.

**Nada foi testado em hardware real.** Prova: compilação
limpa das três imagens (`make placas`), Unicorn (assembly
real executado no PC) contra um modelo Python do chip
Wi-Fi e contra vetores criptográficos oficiais, QEMU —
Pi 3 em `raspi3b` (incluindo o cartão no SDHOST), Pi 4 em
`raspi4b`, Pi 5 por provar (sem máquina QEMU conhecida e
sem hardware) — e verificação do conteúdo das imagens SD.
O QEMU não modela o chip Wi-Fi: scan, associação e DHCP
por Wi-Fi estão provados no modelo, não num rádio real.
Capturas de todas as interfaces em `screenshots/`, com a
origem no nome do arquivo (QEMU real ou Unicorn rotulado);
nenhuma é foto de hardware.

> **Aviso: gravar a imagem SD apaga todo o cartão.**
> Confirme o dispositivo antes de gravar. Na primeira
> inicialização, entre com **`guard` / `1234`** e troque a
> senha quando o sistema pedir.

## O que mudou

### Driver Wi-Fi SDIO/FullMAC completo em assembly

- **Driver próprio** (`wifi.S`, integração em `net.S`):
  enumeração SDIO por placa, upload do firmware oficial
  para o chip (firmware + NVRAM + matriz regulatória
  CLM), SDPCM/BCDC, scan assíncrono com nome, ponto de
  acesso, canal, sinal e segurança por rede, associação,
  eventos de ligação/perda e TX/RX de quadros Ethernet
  ligados à pilha IP existente. Depois de associado, o
  chip FullMAC entrega Ethernet: **DHCP ou IP manual**,
  ARP, DNS, NTP, TCP, TLS, e-mail e SSH funcionam sobre
  Wi-Fi sem saber o meio. **Um meio de cada vez**: cabo e
  Wi-Fi não coexistem; o último a ligar ganha, com troca
  de MAC/IP e queda das ligações abertas.
- **Segurança escrita com os limites ditos**: redes
  abertas e WPA2-Personal; rede mista WPA2/WPA3 liga como
  WPA2. No Pi 3B (firmware com `idsup`) o handshake é do
  firmware; nos chips 43455/43456 (sem `idsup`) o
  handshake de 4 vias é do sistema, com criptografia
  própria em `wifi_wpa.S` (SHA-1/HMAC/PBKDF2 para a PMK,
  PTK, MIC HMAC-SHA1/AES-CMAC, GTK com keywrap) provada
  contra vetores oficiais e referências independentes.
  A matemática SAE do WPA3 (H2E e hunting-and-pecking,
  grupo P-256) também está escrita e provada contra
  vetores, mas o transporte de quadros de autenticação
  do anfitrião que estes firmwares pedem (`extsae`)
  ainda não está implementado: **WPA3-only tenta o SAE no
  firmware e pode falhar com erro dito** — não é
  prometido nesta versão. WEP, WPA-Enterprise e OWE não
  são suportados e devolvem erro claro.
- **Interface ligada ao driver**: Configurações > Wi-Fi
  procura de verdade (Atualizar), lista com rolagem,
  sinal e segurança (Aberta/WPA2/WPA2/3/WPA3), senha com
  Mostrar/Ocultar, Ligar, Esquecer rede e Avançado (IP
  manual do Wi-Fi). O estado mostrado é o real (a
  carregar firmware, a procurar, a ligar, handshake, rede
  e IP, ou o erro exato) e o ícone da barra superior
  reflete ligado/pronto/sem driver. A senha guardada
  continua **cifrada** (ChaCha20-Poly1305, chave derivada
  da conta da sessão com HKDF, nunca em texto simples);
  por isso a rede conhecida liga automaticamente **após**
  o início de sessão, não durante o arranque. Cópias da
  senha e PMK/PTK na memória são apagadas ao ligar,
  desligar ou falhar. **País regulatório fixo: PT**
  (Portugal), ainda sem seletor. Guia do usuário em
  `docs/WIFI.md`.
- **Firmware oficial por placa, já na imagem**: cada
  imagem SD traz em `/Sistema/Firmware/` o trio oficial
  do modelo (`.bin` + `.clm_blob` + `.txt`, nome
  específico da placa) e as licenças Cypress/Synaptics —
  Pi 3B com o build 43436s (o genérico antigo, sem WPA3,
  fica de fora), Pi 3B+/4B/5B com 43455, Pi 400 e CM4
  revisão 9 com 43456. Não é código nosso nem MIT;
  origem, versões e hashes em `firmware/WIFI.md`. O MAC
  usado é o único da placa, nunca o placeholder da NVRAM
  oficial. Sem o trio certo, a interface diz «Firmware em
  falta» e não tenta ligar.

### SDHOST no Pi 3: cartão e Wi-Fi ao mesmo tempo

No Pi 3, o microSD saiu do controlador Arasan e passou
para o **SDHOST** (`sd.S`, GPIO48–53), o desenho oficial
da placa, deixando o Arasan (GPIO34–39) exclusivamente
para o Wi-Fi. Cartão e Wi-Fi coexistem por desenho —
guardar a senha, ler o firmware e escrever arquivos com
o Wi-Fi ligado deixam de se excluir. SDHOST só faz cartão
SD (sem SDIO), por polling sem DMA, relógio conservador
de 25 MHz nos dados. Provado contra modelo de registos
(`tools/test_sdhost.py`) e no arranque QEMU `raspi3b`
(onde o cartão está no SDHOST); tempos elétricos e FIFO
real só a placa prova. No Pi 4 nada muda (cartão no
EMMC2, Wi-Fi no Arasan próprio); no Pi 5 continua sem
driver de cartão.

### Limites por placa (o que não prometer)

| Placa | Wi-Fi na v0.12 |
|---|---|
| Pi 3B | CYW43438, só 2,4 GHz; firmware específico com handshake no firmware; SDHOST + Arasan. Por provar em hardware |
| Pi 3B+ | CYW43455, 2,4 + 5 GHz; handshake WPA2 do sistema. Por provar em hardware |
| Pi 4B | CYW43455, 2,4 + 5 GHz; único caminho de rede escrito (GENET e USB-A/xHCI continuam sem driver). Por provar em hardware |
| Pi 400 | CYW43456, firmware próprio; resto como o Pi 4B |
| CM4 | 43455/43456 conforme a revisão; só variantes com módulo wireless (e antena) têm Wi-Fi |
| Pi 5B | Código do SDHCI do Wi-Fi (BCM2712, não RP1) e do WL_ON escrito, mas **não utilizável ainda**: sem driver de cartão SD para ler o firmware e sem driver de vídeo para as Configurações |

### O resto da v0.11 continua

Servidor SSH-2 completo (agora também sobre Wi-Fi, com um
meio de cada vez), cliente TLS 1.3 com verificação X.509
contra 120 raízes Mozilla (e-mail seguro nas portas
465/587/993/143/995 e HTTPS na API `.pia`), H.264
(Constrained Baseline e subconjunto CAVLC I/P de
Main/High, com áudio AAC/MP3 sincronizado no MP4; teto
720p no Pi 3, 4K no Pi 4/Pi 5), 18 aplicativos de fábrica
em pacotes `.pia` desinstaláveis e restauráveis
(Configurações imutável, nunca desinstala), usuários com
início de sessão (`guard` e administradores com os mesmos
poderes, pasta de cada usuário invisível para os outros),
10 fontes livres e instalação de fontes TTF/OTF próprias,
e-mail HTML com anexos e banco único, AAC-LC completo e
MP3 completo na Música, multi-placa Pi 3/4/5 com firmware
por placa, depuração por USB CDC-ACM no Pi 4/5, inglês
opcional, barra superior translúcida fixa e PiOSFS v4
ligado ao kernel com journaling e expansão para o cartão
inteiro na primeira inicialização. Detalhe completo no
`README.md`.

## Pacotes e hashes

Imagens SD mínimas de **42 MiB** (44.040.192 bytes: FAT32
de 33 MiB + PiOSFS de 8 MiB, já com o firmware Wi-Fi da
placa em `/Sistema/Firmware/`) que **expandem para o
cartão inteiro** na primeira inicialização, gravadas em
cartão de 16/32/64/128 GB. `all` junta os três conjuntos
de firmware de arranque, os três kernels e os trios
Wi-Fi de todas as placas no mesmo cartão.

| Pacote | Tamanho | SHA-256 |
|---|---|---|
| `pios-asm-pi3-v0.12-sd.img.xz` | 3.357.992 bytes | `40c0834a309e0c73d2291785e856cfb471f10e1480fec3cd4d22c62f0a793cf3` |
| `pios-asm-pi4-v0.12-sd.img.xz` | 2.994.436 bytes | `e753cdddd74024591e2cc43344ccb41e4b959271b9359389fb56ff40c0878c25` |
| `pios-asm-pi5-v0.12-sd.img.xz` | 1.682.688 bytes | `51149d49e22ac4d9359e8e18f82459ce23a96881f7422ea0caa89abe599dec19` |
| `pios-asm-all-v0.12-sd.img.xz` | 3.778.240 bytes | `83b3759fc85e3c664ad929dbc94c6181789c22f267a717efa1caac61c836ec25` |
| `pios-asm-v0.12.zip` | 22.470.076 bytes | `6977a287f6bdf64cb2dc906045aeff3c2fc37a731ea937f0a510607671e96373` |

## Limitações (honesto)

Nada testado em hardware real e Pi 5 por provar por
inteiro (sem vídeo/SD/USB/Ethernet; o Wi-Fi do Pi 5 está
escrito mas bloqueado por essas faltas). Wi-Fi: **WPA3-only
não prometido** (SAE externo do anfitrião por implementar;
misto liga como WPA2), sem WEP/Enterprise/OWE, sem nome
oculto manual, sem modo AP, país fixo PT sem seletor,
uma rede conhecida guardada, um meio de cada vez, SDIO
por polling sem DMA e débito por medir. SSH: **um cliente
e um canal de sessão de cada vez**, **envios SFTP/SCP até
2 MiB por arquivo** (downloads em fluxo, sem esse limite),
**sem reencaminhamento de portas ou X11**, **datas SFTP a
zero** (o PiOSFS não guarda datas) e sem ligações
simbólicas. TLS é só cliente e **sem revogação: sem OCSP
nem CRL**, um certificado revogado mas dentro da validade
passa; sem CT/SCT; AES por tabela S-box com fuga por
cache possível (sem instruções AES no Pi 3); **entropia
do Pi 5 fraca** (jitter e estado misturado, sem endereço
de RNG de hardware confirmado); a validade dos
certificados depende da data/hora (NTP). H.264 sem CABAC,
sem fatias B e sem transformada 8×8; fps reais e som no
jack por provar em hardware (meta: 480p fluido no Pi 3).
AAC é AAC-LC (HE-AAC/SBR/PS fora, com erro claro). Sem
preempção nem proteção de memória completa; Bluetooth por
provar em hardware; Editor/Planilha/Apresentações
simples, sem `.xlsx`/`.pptx` binários. Detalhe e roadmap
no README.

## Fila depois da v0.12

**Navegador → limitações → office grande**, nesta ordem:
navegador sobre HTTPS (motor HTML/CSS/JavaScript em
assembly, por fases provadas), correção faseada das
limitações conhecidas (incluindo revogação OCSP/CRL e o
SAE externo do WPA3) e, por fim, a melhoria grande do
Editor, da Planilha e das Apresentações.

Desenvolvido por tiagoclc.
