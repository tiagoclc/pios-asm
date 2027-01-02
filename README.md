# PiOS-ASM v0.9 — Raspberry Pi 3, 4 e 5, 100% assembly

Sistema operacional bare-metal em assembly AArch64 para o
Raspberry Pi 3 (BCM2837), o Raspberry Pi 4 (BCM2711) e o
Raspberry Pi 5 (BCM2712 + RP1). O mesmo código-fonte compila
três imagens — `kernel8.img` (Pi 3), `kernel8-2711.img`
(Pi 4) e `kernel_2712.img` (Pi 5) — com `make placas`. Sem
C, sem bibliotecas e sem Linux no sistema em si: kernel,
ambiente gráfico, aplicativos de fábrica e decodificadores
são assembly próprio. (`tools/*.py` são ferramentas de PC e
não rodam no Pi; os `.inc` são dados de fonte e tabelas
padrão. Aplicativos de terceiros `.pia` podem ser escritos
em assembly, C ou Rust — ver o SDK abaixo.)

Desenvolvido por tiagoclc.

## Estado de prova, por placa

**Nada foi testado em hardware real** — não há um Raspberry
Pi físico no ambiente de desenvolvimento. Compilação,
Unicorn (assembly real executado no PC) e QEMU não são
hardware, e o que cada um prova é dito sem exagero:

| Placa | Imagem | Prova |
|---|---|---|
| Raspberry Pi 3 | `kernel8.img` | QEMU `raspi3b` + Unicorn |
| Raspberry Pi 4 | `kernel8-2711.img` | QEMU `raspi4b` + Unicorn; hardware por provar |
| Raspberry Pi 5 | `kernel_2712.img` | Compila; **por provar** (sem máquina QEMU conhecida, sem hardware) |

O firmware oficial redistribuível de cada placa vive em
pastas separadas — `firmware/pi3/`, `firmware/pi4/` e
`firmware/pi5/` — com as licenças de cada uma. Não é código
nosso. A imagem SD de cada placa é montada a partir da sua
pasta (`tools/make_sd_image.py --board pi3|pi4|pi5|all`).
Detalhes multi-placa em [`docs/PLACAS.md`](docs/PLACAS.md).

## Quatro telas de exemplo

As capturas de todas as interfaces estão na pasta
[`screenshots/`](screenshots/) — ambiente, dock, gaveta,
Alt+Tab, cada aplicativo e cada seção das Configurações. A
origem de cada captura está no nome do arquivo (QEMU real
ou Unicorn rotulado); nenhuma é foto de hardware.

- ![ambiente com barra superior](screenshots/54-unicorn-ambiente-barra-superior.png)
  ambiente com barra superior translúcida fixa e dock
  inferior, Lixeira sozinha à direita do relógio (Unicorn
  rotulado)
- ![início de sessão](screenshots/44-qemu-inicio-sessao.png)
  início de sessão, `guard` com senha inicial alterável
- ![Configurações, Aplicativos](screenshots/42-unicorn-configuracoes-aplicativos.png)
  Configurações > Aplicativos: aplicativos de fábrica `.pia`
  desinstaláveis e restauráveis (Unicorn rotulado)
- ![Vídeo H.264 com áudio](screenshots/59-unicorn-video-h264-mp4-audio.png)
  Vídeo a tocar `video.mp4` H.264 com áudio AAC
  sincronizado, botões de ícone e barra superior visível
  (Unicorn rotulado)

O restante das capturas — gaveta, Alt+Tab, cada aplicativo
e cada seção das Configurações — está em
[`screenshots/`](screenshots/).

## O que a v0.9 traz

- **H.264 no aplicativo Vídeo**, em assembly próprio
  (`h264.S`, `h264_inter.S`, `h264_deblock.S`,
  `h264_pslice.S` e tabelas padrão em `h264_tables.inc`):
  Constrained Baseline (perfil 66) e o subconjunto CAVLC
  dos perfis Main (77) e High (100) — fatias I e P,
  predição intra e inter com compensação de movimento de
  quarto de pixel, **predição ponderada explícita**
  (`weighted_pred`) em fatias P, **listas de escala 4×4**
  (`scaling_list` no SPS/PPS, com padrões e `use_default`),
  filtro de deblocking e até 4 quadros de referência. Toca **MP4** (`.mp4`, amostras H.264 pelas
  tabelas do contentor) e fluxo **Annex B** (`.h264`/`.264`),
  ao lado do MJPEG em AVI que já tocava; exemplos
  `files-exemplo/video.mp4` e `files-exemplo/video.h264`
  (320×240). **Teto de 1280×720 (720p)**; acima disso o
  erro é claro, sem tentar tocar. **480p fluido é a meta**,
  mas a taxa de quadros por segundo (fps) real **está por
  provar em hardware** — emulador não mede tempo de placa,
  e nenhuma promessa de fps é feita antes dessa medição.
  Compensação de movimento, transformada/resíduo, deblocking
  e conversão YUV→ecrã sem escala têm caminhos **NEON** (com
  reserva escalar para bordas e casos genéricos), mantendo o
  resultado bit a bit: por contagem de instruções no Unicorn
  (`tools/bench_h264.py`), o fluxo 640×480/854×480 executa
  ~4,2× menos instruções que a versão escalar — comparação
  relativa no emulador, **não é fps**; números por peça em
  `docs/plano-h264.md` §4.
  Provado no PC contra o ffmpeg, quadro a quadro bit a bit
  (`tools/test_h264.py`, incluindo `weighted_pred` e
  `scaling_list`). Fora do âmbito, com erro claro e sem
  fingir que toca: **CABAC**, fatias **B**/SP/SI,
  entrelaçado, transformada **8×8**, FMO/ASO, 4:2:2/4:4:4
  e 10 bits — ou seja, os perfis Main/High completos; o
  subconjunto CAVLC I/P deles (acima) toca.
- **AAC-LC completo** em assembly próprio (`aac.S`): ADTS e
  M4A/MP4 (átomos `moov`/`trak`/`stbl`/`mp4a`/`esds` e
  tabelas de amostras), mono, estéreo e multicanal com
  downmix para estéreo, todas as taxas de amostragem
  (7350–96000 Hz), janelas longa/curta seno e KBD, Huffman
  espectral e de fatores de escala, PNS, TNS, MS e
  intensidade, pulse, PCE, DSE/FIL. Toca no aplicativo
  Música ao lado de MP3 completo, FLAC e WAV. Provado
  contra o ffmpeg (`tools/test_aac.py`, RMS ≤ 0,5 LSB).
  Fora do âmbito, com erro claro e sem fingir: HE-AAC/SBR/PS,
  perfis Main/SSR/LTP, CCE e quadros de 960 amostras.
- **Áudio sincronizado no Vídeo (MP4 H.264 + AAC/MP3)**: a
  faixa de áudio do MP4 é parseada pelas tabelas próprias
  (`mp4a`/`esds`, `stsz`/`stco`/`stsc`/`stts`, `elst` com
  priming do codificador fora) e descodificada com o AAC-LC
  ou o MP3 existentes; o áudio é o relógio mestre e o vídeo
  mostra o quadro cujo PTS venceu, descartando quadros
  atrasados sem perder áudio. Pausa, procura (linha do
  tempo, Início/Fim, `,`/`.`), volume (botões Vol−/Vol+ e
  `+`/`-`) e mudo (`m`) são coerentes nos dois. Sem faixa
  de áudio, ou com codec fora do âmbito (AC-3, HE-AAC…), o
  vídeo toca **mudo e dito** no estado e no painel — nunca
  fingido. O exemplo `files-exemplo/video.mp4` já traz
  faixa AAC. Provado no Unicorn contra o ffmpeg (amostras
  vs `ffprobe`, PCM, sincronia por posição/timestamps,
  pausa/procura/volume/mudo, streaming com `moov` no fim)
  em `tools/test_h264_audio.py`; **som no jack por ouvir em
  hardware real** — emulador não prova a saída física.
- **18 aplicativos de fábrica em pacotes `.pia`**, pré-
  instalados em `/Sistema/Aplicativos/`, escritos em
  assembly, desinstaláveis em Configurações > Aplicativos
  (com confirmação; somem da gaveta e do dock) e
  restauráveis seletivamente a partir da cópia em
  `/Sistema/Recuperação/` («Restaurar aplicativos padrão»,
  só os marcados ou todos). Editor de Texto, Calculadora,
  Campo Minado e 3D são pacotes `.pia` autônomos pela API
  pública; os outros 14 são pacotes reais gerenciados pelo
  sistema, porque dependem de motores internos sem API
  equivalente ou são protegidos. **Configurações não pode
  ser desinstalado nunca, por ninguém** — e os arquivos
  dele e os das configurações são imutáveis: nem `guard`,
  nem administrador, nem usuário comum apaga, renomeia ou
  move; só o sistema escreve neles ao guardar preferências
  pela interface. Gerenciador de arquivos e Lixeira também
  são protegidos contra desinstalação e reparados se
  faltarem. Kernel, ambiente, dock, gaveta e janelas
  continuam no sistema. Até 4 aplicativos `.pia` abertos ao
  mesmo tempo, cada um em janela do sistema.
- **Removidos**: Mensagens saiu (sem WhatsApp), Sobre virou
  Configurações > Sobre e Áudio fundiu-se em Música.
- **Usuários e início de sessão**: o sistema arranca pedindo
  usuário e senha, em tela cheia. A conta suprema chama-se
  **`guard`**, nasce com a senha inicial **`1234`** e aviso
  para trocar no primeiro início de sessão; senhas ficam
  com hash SHA-256 iterado e sal, nunca em texto simples.
  Em Configurações > Usuários criam-se contas com nome,
  senha e papel: **administrador tem os mesmos poderes do
  `guard`** (vê todas as pastas, gere usuários e arquivos
  do sistema; só não exclui o `guard` nem a própria conta);
  usuário comum instala e desinstala os aplicativos dele,
  mas não desinstala os de fábrica nem mexe nos arquivos do
  sistema. A pasta de cada usuário **nem aparece** para
  outro usuário comum — invisível em listas, busca e
  seletores, não é só permissão negada. Terminar sessão
  fecha as janelas e volta à tela de início de sessão.
- **10 fontes livres incluídas** (DejaVu Sans, Carlito,
  Liberation Sans, Liberation Serif, DejaVu Serif, DejaVu
  Sans Mono, Liberation Mono, Noto Sans, Noto Serif e
  Lato), selecionáveis no Editor, na Planilha, nas
  Apresentações e como fonte do sistema em Configurações >
  Aparência, com negrito/itálico reais quando a família tem
  o estilo (sintetizados e marcados quando não tem). Em
  Configurações > Fontes instalam-se fontes TTF/OTF
  próprias com contornos `glyf`, com prévia; duplo clique
  num `.ttf`/`.otf` pergunta antes de instalar. OTF/CFF,
  TTC e WOFF não são suportados e devolvem erro claro.
- **E-mail HTML com anexos e banco único**: leitura de
  `multipart/alternative` com HTML renderizado (títulos,
  negrito/itálico, links clicáveis, listas, tabelas
  simples, imagens embutidas `cid:`/`data:`), editor rico,
  envio `multipart` texto+HTML por SMTP, anexos a enviar e
  a receber (guardados em Downloads) e toda a caixa num
  banco único (`email.db`), em vez de arquivos soltos.
  Subconjunto HTML honesto e documentado em `html.S` — não
  é CSS moderno completo, sem JavaScript. Sem TLS ainda:
  servidores reais esperam pela fase TLS; hoje serve
  servidores locais/de teste sem TLS.
- **Multi-placa**: detecção da placa no inicialização (device
  tree/MIDR), camada de hardware `hal.S`, GIC-400 para
  Pi 4/Pi 5, firmware por placa e interface/buffers
  preparados até 3840×2160 nas imagens Pi 4/Pi 5 — sem
  prometer 4K fluido no Pi 3, cujo teto prático continua
  1024×768. Pi 4 provado em QEMU `raspi4b`; Pi 5 por provar
  (GENET, xHCI, RP1 e KMS ainda sem driver, com erro
  honesto em vez de travar).
- **Depuração por USB no Pi 4/5**: console de depuração
  como porta série USB (CDC-ACM) pelo USB-C, sem adaptador
  GPIO, com comandos `usbgadget` e `log`. No Pi 3B/3B+ isso
  é fisicamente impossível nas portas expostas; a
  alternativa real é o registro em memória gravável em
  `depuracao.log` no cartão, mais a série GPIO 14/15 a
  115200. Matriz completa abaixo e em
  [`docs/DEPURACAO-USB.md`](docs/DEPURACAO-USB.md).
- **SSH só preferências, por enquanto**: a seção SSH das
  Configurações guarda ativar/desativar (desligado por
  padrão) e porta validada, e a política de autenticação já
  está pronta — usuário e senha, só `guard` e
  administradores, sem chave RSA do cliente. **Nada escuta
  em porta nenhuma**: o servidor entra depois da fase TLS,
  e a interface diz isso.
- **Wi-Fi: interface completa, driver depois do TLS**:
  seção Wi-Fi com lista de redes com rolagem, pedido de
  senha, configuração manual e senha guardada
  **criptografada**
  (ChaCha20-Poly1305, chave derivada com HKDF). O driver
  SDIO ainda não está funcional e a interface diz o estado
  com verdade; internet continua por cabo Ethernet.
- **PiOSFS v4 ligado ao kernel** (ver a seção do sistema de
  arquivos): área da partição inteira em GB conforme o
  cartão, journaling com recuperação, nomes até 255 bytes e
  usuários/permissões por cima. **Sem compatibilidade com
  formatos antigos**: nunca foram instalados em máquina
  real; o sistema lê e escreve só o formato atual v4, sem
  conversão.
- **Inglês opcional**: português do Brasil é o padrão;
  Configurações > Idioma oferece English e a opção muda a
  interface para inglês. Documentação e comentários do
  código ficam em português.
- **Barra superior translúcida fixa**: sempre visível no
  topo, com Bluetooth, Wi-Fi, LAN, volume e relógio; cada
  ícone abre um menu translúcido sobreposto às janelas, e
  as janelas ficam limitadas abaixo dela — nem maximizadas
  a tapam.
- **Janelas e menus**: barra de menus do sistema nos
  aplicativos, menu flutuante com botão direito conforme o
  contexto, botões de janela à esquerda (minimizar, tamanho
  padrão, maximizar) e fechar sozinho à direita, minimizar
  para o dock com indicador, Alt+Tab e roda de rolagem do
  mouse em todos os aplicativos e janelas, também exposta
  na API `.pia`. Nos reprodutores (Música, Vídeo, MIDI) e
  em Imagens os botões são de ícone, sem palavras, com
  legenda ao passar o mouse em texto preto no canto
  inferior direito.
- **Relógio novo**: apresentações analógico/digital/ambos,
  abas Relógio, Alarme, Cronômetro e Timer, alarmes com
  dias da semana e soneca, sons de alarme em MP3 (padrão
  incluído ou escolhido dos arquivos), timer que dispara
  com o aplicativo fechado e hora certa por NTP quando há
  Ethernet — o Pi não tem RTC; sem rede vale a hora
  guardada mais o tempo decorrido. Formato 12/24 horas em
  Configurações > Data e hora (não no aplicativo Relógio).
- **Rede cabeada**: Ethernet (LAN9514 no Pi 3), ARP, IPv4,
  ICMP, DHCP, DNS, TCP e configuração manual de LAN (IP,
  máscara, gateway, DNS) guardada nas preferências.
  Bluetooth com procura e pareamento nas Configurações,
  por provar em hardware.
- **Calculadora com `%`** (200+10% = 220), Monitor de
  recursos com gráficos por núcleo, galeria de Imagens com
  miniaturas, biblioteca de Vídeo e de Música com fila,
  capas e busca.

## Os 18 aplicativos de fábrica

| App | O que faz |
|---|---|
| Terminal | Janela informativa com os controles da GUI |
| Editor de Texto | Texto com acentos UTF-8, fontes selecionáveis, abrir/salvar |
| Calendário | Mensal; sem RTC: base ajustável + tempo decorrido |
| Calculadora | Operações, resto, `%`, erros explícitos |
| Relógio | Analógico/digital, alarme, cronômetro, timer, NTP |
| Campo Minado | 9×9/10 minas, primeira casa segura, bandeiras |
| Monitor de Recursos | Núcleos, memória, tempo ligado, temperatura, SD/USB/rede |
| MIDI | Leitor SMF 0/1 polifônico + piano clicável |
| Imagens | Galeria com miniaturas; BMP/PPM/GIF/PNG/JPEG/SVG/PSD |
| Música | WAV, FLAC, MP3 e **AAC-LC** tocando; fila, capas, busca, seek |
| E-mail | POP3/SMTP sem TLS, HTML, anexos, banco único `email.db` |
| Vídeo | Biblioteca e leitor MJPEG em AVI e H.264 (Baseline + subconjunto CAVLC Main/High) em MP4/Annex B, com áudio AAC/MP3 sincronizado (teto 720p) |
| Planilha | Grade com fórmulas e `SUM`, CSV, fontes selecionáveis |
| Apresentações | Slides `.prs`, navegar/editar, fontes selecionáveis |
| 3D | Cubo rotativo em perspectiva |
| Gerenciador de arquivos | Árvore, breadcrumb, menus, abrir por tipo, instalar `.pia` (protegido) |
| Lixeira | Restaurar ou esvaziar, com confirmação (protegido) |
| Configurações | 13 seções (abaixo); **imutável, nunca desinstala** |

Configurações tem 13 seções: Rede, Wi-Fi, Bluetooth, Som,
Aparência, Data e hora, Armazenamento, Aplicativos,
Fontes, Sobre, Idioma, Usuários e SSH. Preferências
persistem no PiOSFS e são restauradas na inicialização;
sem SD ficam os padrões e salvar mostra aviso.

## Estrutura de pastas do sistema

```
/Sistema/
  Configurações/   settings.cfg, usuarios.db, dock.cfg (imutáveis)
  Fontes/          fontes TTF/OTF instaladas pelo usuário
  Aplicativos/     só aplicativos instalados (.pia + .reg)
  Recuperação/     cópia dos 18 aplicativos de fábrica
  Dados/           dados dos aplicativos (ex.: relogio.cfg)
  Lixeira/         arquivos excluídos, restauráveis
  Sons/            som padrão de alarme/timer
/Usuário/<login>/
  Documentos/  Imagens/  Músicas/  Vídeos/  Downloads/
  Aplicativos/     aplicativos do próprio usuário
  Configurações/   preferencias.cfg do usuário
```

Tudo o que é baixado — anexos de e-mail, pacotes `.pia` por
instalar, testes em assembly/C/Rust — vai para Downloads.
Usuário comum só vê a própria pasta e lê `/Sistema` sem
escrever; `guard` e administrador veem tudo. Detalhes e
matriz de permissões em
[`docs/PIOSFS-V4-E-USUARIOS.md`](docs/PIOSFS-V4-E-USUARIOS.md).

## Sistema de arquivos: PiOSFS v4 ligado

O **PiOSFS v4** é o formato atual e único (segunda partição
do cartão), ligado ao kernel atrás da API de sempre: pastas
de verdade, criar/renomear/mover/duplicar/excluir para a
Lixeira, extents copy-on-write sem exigir contiguidade.
Área gerenciada = **partição inteira, em GB conforme o
cartão** (o `mkfs.py` dimensiona; Gerenciador e
Configurações > Armazenamento mostram espaço real em
MB/GB — capturas 52/53 com 1,9 GB livres numa imagem de
2 GiB). Entradas configuráveis no mkfs, de 1024 a 65536
(2 GB → 8192), nomes até **255 bytes UTF-8** validados,
profundidade até 32, tamanho de arquivo u64.

**O sistema de arquivos ocupa o resto do cartão inteiro.**
Pode gravar a imagem mínima de distribuição de **42 MiB**
(44.040.192 bytes: FAT32 de 33 MiB + PiOSFS de 8 MiB) num
cartão de 16/32/64/128 GB: na primeira inicialização o kernel lê o tamanho
real do cartão (CSD, CMD9), alarga a partição 2 no MBR e
expande o PiOSFS para o resto do cartão — tabela de entradas
conforme o tamanho (teto de 65536), bitmap novo, arquivos
intactos, sem mover dados. Corte de energia a meio da
expansão não corrompe: monta o tamanho antigo e a
inicialização seguinte repete (idempotente). Também dá para gerar a imagem
já no tamanho do cartão com
`python3 tools/make_sd_image.py --size-gb 64` (confirmado a
gerar; imagem esparsa). Teto do formato: 2 TiB (MBR e
LBA/extents u32); acima disso seria um formato v5 com GPT.
Detalhes do protocolo em
[`docs/PIOSFS-V4-E-USUARIOS.md`](docs/PIOSFS-V4-E-USUARIOS.md).

Escrita transacional com **journaling**: dados novos
copy-on-write, metadados encenados, diário com CRC,
confirmação atômica e checkpoint; na montagem, transação
confirmada reaplica e rasgada descarta — estado antigo ou
novo, nunca mistura. Limites ditos: metadados acima de 62
blocos confirmam o bitmap em lotes (corte entre fases pode
vazar blocos, nunca corrompe); flush de cache interno do
cartão não está ligado, por isso a garantia em hardware
está por provar. Permissões impostas por caminho (pasta
alheia oculta, sistema só `guard`/admin escreve,
Configurações imutável), com dono/modo guardados por
entrada. **Formatos antigos não são lidos nem
convertidos**: nunca foram instalados em máquina real.
Formato, provas e limites em
[`docs/PIOSFS-V4-E-USUARIOS.md`](docs/PIOSFS-V4-E-USUARIOS.md).

## Aplicativos `.pia` e SDK

Pacote `.pia` = cabeçalho de 256 B + ícone opcional +
código AArch64 independente de posição. Instalar copia para
`/Sistema/Aplicativos/` (ou para a pasta do usuário comum)
com registro `.reg`; duplo clique num `.pia` no Gerenciador
pergunta antes de instalar. O aplicativo abre em **janela
do sistema** — título, botões, sombra, arrastar,
redimensionar, Alt+Tab e dock são do sistema; o aplicativo
só desenha no conteúdo e usa os widgets e menus do sistema
pela API pública: desenho, arquivos, som, teclado/mouse e
roda de rolagem, relógio, rede TCP/DNS/HTTP (HTTPS devolve
erro claro até existir TLS, pela mesma chamada depois),
Bluetooth com estado honesto e notificações. Até 4
aplicativos `.pia` abertos ao mesmo tempo.

SDK em **assembly, C e Rust** (`sdk/pios.h`, `sdk/pios.rs`,
`sdk/pia.ld`), com aplicativos de teste compilados em C e
em Rust prontos a instalar em Downloads; os aplicativos de
fábrica usam só assembly. Formato e API completos em
[`docs/PIA.md`](docs/PIA.md). Limite honesto: sem proteção
de memória completa — a API valida ponteiros dentro dos
callbacks, mas código privilegiado pode escrever fora por
instruções diretas; callback que nunca retorna bloqueia o
ambiente (sem preempção).

## Matriz de placas e depuração USB

| | Pi 3 (BCM2837) | Pi 4 (BCM2711) | Pi 5 (BCM2712 + RP1) |
|---|---|---|---|
| Imagem | `kernel8.img` | `kernel8-2711.img` | `kernel_2712.img` |
| Firmware | `firmware/pi3/` (`bootcode.bin`, `start.elf`) | `firmware/pi4/` (`start4.elf`, EEPROM) | `firmware/pi5/` (EEPROM, sem `start*.elf`) |
| Prova | QEMU `raspi3b` + Unicorn | QEMU `raspi4b` + Unicorn | compila; por provar |
| GUI | framebuffer mailbox 1024×768 | framebuffer mailbox; buffers até 4K | sem driver de vídeo ainda (KMS futuro) |
| SD | EMMC | EMMC2, mesmo driver, por provar | sem driver (xdhci) |
| USB HID | DWC2 + hub LAN9514, por provar | portas USB-A são xHCI: sem driver | xHCI do RP1: sem driver |
| Ethernet | LAN9514 por USB, por provar | GENET: sem driver | GEM no RP1: sem driver |
| Áudio | PWM no jack, por provar | deslocamentos partilhados, por provar | sem driver (sem jack) |
| Depuração USB | impossível no 3B/3B+ (ver abaixo) | CDC-ACM pelo USB-C, por provar | CDC-ACM pelo USB-C, por provar |

Depuração por USB (CDC-ACM), em detalhe:

| Placa | Gadget CDC-ACM | Como |
|---|---|---|
| Pi 4 / Pi 400 | Sim, implementado, por provar em hardware | USB-C (DWC2 do BCM2711), automático no inicialização; não usar `otg_mode=1` |
| Pi 5 / 500 | Sim, implementado, por provar em hardware | USB-C (DWC2 do BCM2712); portas USB-A são outra coisa (RP1) |
| Pi 3B / 3B+ | **Não, nunca** | DWC2 atrás do hub LAN9514 e micro-USB só de alimentação; fica `depuracao.log` no cartão + série GPIO 14/15 |
| Pi Zero / 3A+ | Sim, explícito, por provar | porta micro-USB de dados, só com `usbgadget otg` na shell |

No PC, a porta aparece como série USB comum
(`/dev/ttyACM0`, `/dev/tty.usbmodem*` ou COM nova), sem
driver extra. Enumeração real — VBUS, PHY, tempos, o PC
reconhecer a porta — só a placa prova. Guia completo em
[`docs/DEPURACAO-USB.md`](docs/DEPURACAO-USB.md) e matriz de
subsistemas em [`docs/PLACAS.md`](docs/PLACAS.md).

## Estrutura de pastas do repositório

```
boot.S hal.S gui.S apps.S files.S settings.S session.S
users.S fs.S fs4.S sd.S usb.S usbgadget.S net.S mail.S
html.S media.S mp3.S aac.S h264.S h264_inter.S
h264_deblock.S h264_pslice.S fonts.S sound.S pia.S
crypto.S ssh.S topbar_state.S topbar_draw.S topbar_menu.S
                   código do sistema, 100% assembly AArch64
*.inc              dados: fontes e tabelas padrão MP3/AAC/H.264
Makefile           make / make pi4 / make pi5 / make placas
config.txt         inicialização multi-placa ([pi3]/[pi4]/[pi5])
linker.ld          layout do kernel
factory-apps/      fontes assembly e pacotes .pia de fábrica
sdk/               pios.h (C), pios.rs (Rust), pia.ld
examples/          aplicativo .pia de exemplo em assembly/C/Rust
files-exemplo/     arquivos de exemplo da imagem SD
sons/              som padrão de alarme
firmware/pi3|pi4|pi5/  firmware oficial por placa + licenças
licences/          MIT do projeto, OFL das fontes, Broadcom, DejaVu
screenshots/       capturas de todas as interfaces (origem no nome)
docs/              PIA, PLACAS, DEPURACAO-USB, PIOSFS-V4-E-USUARIOS,
                   planos de TLS/navegador e notas técnicas
tools/             ferramentas de PC: mkfs, make_pia, make_sd_image,
                   piosfs4 (modelo v4), geradores e testes test_*.py
README.md          este arquivo
RELEASE-v0.9.md    notas da versão
```

## Compilar e testar no PC

Precisa de `clang` e `ld.lld` (testes Unicorn também de
`unicorn`; mídia usa `ffmpeg` como referência):

    make placas        # kernel8.img, kernel8-2711.img, kernel_2712.img
    python3 tools/mkfs.py --selftest
    python3 tools/test_h264.py --fase 5  # H.264 baseline vs ffmpeg
    python3 tools/test_aac.py          # AAC-LC vs ffmpeg
    python3 tools/test_h264_audio.py   # MP4 H.264+AAC/MP3 sincronizado
    python3 tools/test_mp3.py          # MP3 vs ffmpeg
    python3 tools/test_factory_pia.py  # 18 aplicativos de fábrica
    python3 tools/test_session.py      # início de sessão e usuários
    python3 tools/test_users.py        # permissões e pastas ocultas
    python3 tools/test_piosfs_v4.py    # modelo v4 e journaling
    python3 tools/test_mail_html.py    # e-mail HTML e anexos
    python3 tools/test_fonts.py        # fontes e instalação TTF
    python3 tools/test_usbgadget.py    # depuração USB CDC-ACM

Há mais testes em `tools/test_*.py` (mídia, arquivos,
`.pia`, rede, Wi-Fi, SSH/criptografia, placas, janela).
QEMU: `qemu-system-aarch64 -M raspi3b -kernel kernel8.img
-serial stdio` (Pi 4: `-M raspi4b -kernel
kernel8-2711.img`). O emulador não prova USB físico, SD
real, Ethernet, som no jack nem tempos reais.

## Imagem de cartão SD

    python3 tools/make_sd_image.py --board pi3|pi4|pi5|all --p1-mb 33 --size-mb 42

Monta a imagem mínima de distribuição de **42 MiB**
(44.040.192 bytes): partição 1 FAT32 de 33 MiB com o
firmware oficial da placa, `config.txt` e o kernel dessa
placa (`all` junta os três conjuntos e os três kernels no
mesmo cartão; o firmware escolhe pela seção do
`config.txt`); partição 2 de 8 MiB com PiOSFS v4 e os exemplos
organizados nas pastas do sistema. Grave com Raspberry Pi
Imager, balenaEtcher ou `dd` no cartão inteiro. Gravada
num cartão maior (16/32/64/128 GB), a imagem expande-se na
primeira inicialização para o resto do cartão inteiro —
ver a seção do PiOSFS v4 acima.

> **Aviso: gravar a imagem apaga todo o cartão.** Confirme
> o dispositivo antes de gravar — um engano no destino
> apaga o disco errado. Na primeira inicialização, entre com
> `guard` / `1234` e troque a senha quando o sistema pedir.

## Pacotes da versão v0.9

| Pacote | Tamanho | SHA-256 |
|---|---|---|
| `pios-asm-pi3-v0.9-sd.img.xz` | 2.670.496 bytes | `37d3cb337c7f9ab2a842d1913c2c298bd02e41e92950d21954d5e7d68034a471` |
| `pios-asm-pi4-v0.9-sd.img.xz` | 2.343.888 bytes | `6402fc0125e1de6508568e5233d0c11dce6717da3c197fcdce0165ef9c25548d` |
| `pios-asm-pi5-v0.9-sd.img.xz` | 1.200.324 bytes | `af4b3eb8dc111a9241c61a9735974229c2bde19e371e62c4270fb7e7a1c7c306` |
| `pios-asm-all-v0.9-sd.img.xz` | 2.912.232 bytes | `a46fbb553333af3d097ec7ae136d6c9f3179b94b41ad8b2cca49dd2f3414ca19` |
| `pios-asm-v0.9.zip` | 16.452.146 bytes | `c6a4b0c13d35def5a2cc2d874f98bdb01be798a8fb40c08b56f6ff43f0067083` |

## Ordem de teste no Pi real

Nada foi testado em hardware; teste por esta ordem e
reporte a saída do primeiro passo que parar:

1. Cartão gravado (apaga o cartão — ver aviso), HDMI e
   série 115200 ligados antes de alimentar: GPIO 14/15 no
   Pi 3, ou cabo USB-C de dados ao PC no Pi 4/Pi 5 para a
   depuração CDC-ACM. Esperar banner, linha `Placa: …` sem
   aviso de incompatibilidade e tela de início de sessão.
2. Entrar com `guard` / `1234`, trocar a senha, confirmar
   a barra superior (Bluetooth/Wi-Fi/LAN/volume/relógio e
   menus sobre as janelas), abrir a gaveta e cada
   aplicativo de fábrica; desinstalar e restaurar um deles
   em Configurações > Aplicativos.
3. SD e arquivos: confirmar em Configurações >
   Armazenamento que a expansão ocupou o cartão inteiro;
   criar pasta, renomear, duplicar, excluir para a Lixeira
   e restaurar; reiniciar e confirmar que preferências,
   dock e usuários voltaram.
4. USB com teclado/mouse: arrastar e redimensionar janelas,
   Alt+Tab, roda de rolagem, magnificação do dock. É a
   parte menos certa no Pi 3; no Pi 4/Pi 5 as portas USB-A
   ainda não têm driver e devem falhar com erro claro.
5. Cabo LAN ligado (Pi 3): DHCP ou configuração manual,
   ping a partir do PC, E-mail contra servidor local sem
   TLS, hora por NTP no Relógio.
6. Mídia com som: Música tocando MP3 e AAC, MIDI, Vídeo
   MJPEG e H.264 (MP4 e Annex B, 480p) — ouvir se o PWM
   aguenta sem falhas (Pi 3) e medir os fps reais do H.264,
   que só a placa prova.
7. Registrar placa, versão do firmware, fonte de detecção
   e a primeira linha que falhar. Sem esse registro, nada
   passa a «provado».

## Limitações conhecidas (v0.9)

- Nada testado em hardware real; Pi 5 por provar por
  inteiro (sem QEMU, sem driver de vídeo/SD/USB/Ethernet).
- PiOSFS v4 ligado: área da partição em GB, journaling com
  recuperação.
  Trocar o cartão por outro com superbloco idêntico sem
  reiniciar não é detectado; garantia do journaling em
  hardware por provar (flush interno do cartão).
- Sem TLS: e-mail e API `.pia` só em texto simples
  (servidores locais/de teste); HTTPS devolve erro claro.
  SSH é só preferências guardadas — nenhum servidor escuta.
  Wi-Fi é só interface e senha criptografada — sem driver.
- H.264 é Constrained Baseline (perfil 66) mais o
  subconjunto CAVLC I/P dos perfis Main (77) e High (100)
  — com predição ponderada explícita e listas de escala
  4×4 — em MP4 e Annex B, com teto de 1280×720 (720p);
  CABAC, fatias B/SP/SI, entrelaçado e transformada 8×8
  devolvem erro claro. Fps reais por provar em hardware
  (meta: 480p fluido); som no jack por ouvir em hardware. AAC é AAC-LC:
  HE-AAC/SBR/PS fora, com erro claro. Áudio sincronizado
  no Vídeo é só AAC-LC/MP3 em MP4 (AVI e Annex B tocam
  mudos, dito), com teto de PCM linear de 8 388 608
  quadros estéreo (~174 s a 48 kHz; depois o vídeo
  continua mudo, dito), MP3 descodificado inteiro ao
  tocar (amostras juntas até 8 MiB) e `elst` só com o
  primeiro segmento real; sem áudio HDMI, só jack PWM,
  por ouvir em hardware.
- Sem escalonador nem preempção completa; aplicativo `.pia`
  que não retorna bloqueia o ambiente; sem proteção de
  memória completa entre aplicativos e sistema.
- Bluetooth por provar em hardware; USB sem hotplug de
  verdade; TCP e DNS com os limites documentados em
  `net.S`.
- Editor, Planilha e Apresentações são simples: sem
  `.xlsx`/`.pptx` binários nem formatação rica completa.
- Fontes instaladas: só TTF/OTF com contornos `glyf`, sem
  hinting, kerning nem ligaduras.
- Sal das senhas vem de contador de tempo + MIDR: sais
  únicos, mas ainda não é gerador criptográfico de hardware.

## Roadmap, nesta fila

Ordem prevista:

1. **TLS** — cliente TLS completo em assembly (plano em
   `docs/plano-tls-navegador.md`), para e-mail, API `.pia` e
   navegador; as primitivas (ChaCha20-Poly1305, X25519,
   SHA-512, HMAC/HKDF) já estão provadas em `crypto.S`.
2. **SSH com senha** — servidor SSH ativável nas
   Configurações, com porta escolhível e autenticação por
   usuário e senha do `guard` e dos administradores, sem
   chave RSA do cliente (a seção e as preferências já
   ficam guardadas).
3. **Driver Wi-Fi** — driver SDIO com o firmware oficial
   redistribuível e pilha WPA2/WPA3 em assembly (a
   interface completa, com lista/rolagem e a senha
   criptografada, já está pronta).
4. **Navegador** — motor HTML/CSS/JavaScript em assembly
   sobre HTTPS, por fases provadas, com abas, favoritos,
   histórico e downloads para Downloads como meta — sem
   prometer a web moderna inteira numa versão só.
5. **Limitações** — corrigir faseadamente as limitações
   conhecidas acima (proteção
   de memória, hotplug USB, Bluetooth completo, streaming
   de mídia, PNG Adam7, JPEG progressivo…), até sobrar só o
   teste em hardware real.
6. **Office** — melhoria grande do Editor de texto, da
   Planilha e das Apresentações: grade maior, fórmulas e
   formatação antes de formatos binários `.xlsx`/`.pptx`.

## Licenças

- **Código do PiOS-ASM**: MIT, Copyright (c) 2026 tiagoclc —
  texto completo em `licences/LICENSE-MIT-PiOS-ASM.txt`.
- **Fontes incluídas**: licenças livres próprias (OFL,
  DejaVu), incluídas em `licences/`.
- **Firmware oficial da Raspberry Pi/Broadcom**:
  redistribuível para uso em Raspberry Pi, com as licenças
  de cada placa em `firmware/pi3/`, `firmware/pi4/` e
  `firmware/pi5/`. Não é código nosso.

Desenvolvido por tiagoclc.
