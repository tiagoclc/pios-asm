# PiOS-ASM v0.6.2 — Raspberry Pi 3, 100% assembly

Sistema operativo bare-metal em assembly AArch64 para o
Raspberry Pi 3 (BCM2837). Sem C, sem bibliotecas, sem Linux.
(`font.inc` são dados de fonte; `tools/*.py` são ferramentas
de PC, não correm no Pi; os exemplos embutidos em
`tools/examples/embed/` são dados `.incbin`, não código.)

Ficheiros: `boot.S` (arranque, UART, framebuffer, shell),
`gui.S` (ambiente, primitivas de desenho, cursor),
`apps.S` (gestor de janelas, dock/gaveta, apps 0–7 e 17),
`files.S` (apps 18–19: Ficheiros e Lixeira),
`settings.S` (app 20: Configurações),
`media.S` (apps 8–10, 13–16), `mail.S` (apps 11–12),
`net.S` (Ethernet/TCP/Bluetooth), `sound.S` (áudio PWM),
`sd.S`, `fs.S` (PiOSFS), `usb.S` (USB/HID), `font.inc`
(fonte mono do terminal/editor), `font_prop.inc` (dados
tipográficos DejaVu Sans, gerados por `tools/make_font.py`),
`linker.ld`, `config.txt`, `Makefile`, `screens/` (imagens
de todas as interfaces), `files-exemplo/` (ficheiros de
exemplo para a partição 2), `tools/` (mkfs, exemplos,
testes, imagem SD), `licences/`.

## Estado e honestidade sobre testes

**Nada disto foi testado em hardware real** — não há um
Pi 3 físico disponível no ambiente de desenvolvimento.
Níveis de prova, por subsistema (compilação ≠ Unicorn ≠
QEMU ≠ hardware):

- **Compilação**: `make clean && make` (clang + ld.lld)
  passa; `kernel8.img` com 374312 bytes; 38283 linhas de
  assembly `.S`. (O tamanho pode variar ±poucos bytes se
  recompilares com outra versão do clang.)
- **QEMU raspi3b (capturas reais em `screens/`)**: arranque,
  banner e prompt na série, `help` (inclui `tcp`), `info`
  (MIDR 0x410fd034, EL2, framebuffer 0x3c100000), `uptime`,
  comando `gui`, ambiente com o dock por omissão (gaveta +
  Calendário + Calculadora + Terminal | relógio |
  Lixeira sozinha na ponta direita), abrir a Lixeira pelo
  ícone da ponta direita,
  gaveta nas 3 páginas com distintivos de fixado (21 apps,
  Lixeira sem distintivo), fixar/desafixar pela série
  (`f` na gaveta e no dock, capturas 06–07 com o Editor),
  abertura das 21 apps pela gaveta com cursor série,
  Configurações nas 8 secções pela série (`1`–`8`),
  tema Noite aplicado pela série (`5` + `d`, captura
  37b; guardar mostra «Sem PiOSFS» porque o QEMU não tem
  o PiOSFS acessível neste caminho),
  (`w/a/s/d` + espaço), janela maximizada/minimizada,
  mover/redimensionar pela série (`m`/`r`), Alt+Tab série
  (Ctrl-T, Tab, Enter, Esc), relógio do dock a avançar e
  saída com `q` para a shell. Todas as imagens de
  `screens/` desta versão são **capturas QEMU** (screendump
  do monitor do QEMU, convertidas de PPM para PNG sem
  alteração de píxeis) — nenhuma é renderização. A lista
  completa está na secção «Imagens das interfaces».
  O QEMU **não** prova: USB/HID físico (rato/teclado),
  arrastar/redimensionar/Alt+Tab por rato e teclado USB,
  SD real (o cartão do QEMU raspi3b está no SDHOST; o
  driver usa o EMMC, por isso Ficheiros/Lixeira mostram
  «Sem PiOSFS» nas capturas 30/32/39 e a lista/apagar/
  restaurar/esvaziar são provados em Unicorn, abaixo),
  Ethernet LAN9514 (não emulada neste caminho — os
  estados de Rede/Bluetooth nas capturas 33/35 são estados
  do emulador, sem dispositivo), som no jack (o transporte
  da Música muda de faixa e alterna play/pause na UI, mas
  ninguém ouviu o áudio), temperatura real do SoC nem
  tempos reais. A persistência de `settings.cfg`/`dock.cfg`
  em PiOSFS real também não é provada no QEMU pelo mesmo
  motivo do SD; a lógica de leitura/escrita PiOSFS é a
  provada em Unicorn (abaixo) e o guardar sem PiOSFS
  mostra aviso sem bloquear.
  No Monitor, a temperatura por mailbox (tag 0x30006)
  respondeu 25,0 °C no QEMU (captura 18) — é o valor do
  emulador, não prova a leitura no SoC real.
- **Unicorn (assembly real executado no PC, comparado com
  PIL/ffmpeg)**: `tools/test_media.py` — descodificadores
  de imagem (MAD=0 exceto JPEG ≈2–3), FLAC exato
  (maxdiff=0), WAV, MIDI, AVI/MJPEG + corte verificado com
  ffprobe, metadados MP3/AAC/MP4, folha de cálculo
  (SUM), slides, volume/vozes/PCM do motor de áudio e
  desenho/clique/teclas das apps de media sem crash.
  `tools/test_tcp_host.py` — TCP com frames forjados
  (ARP, handshake, dados nos dois sentidos, fora de ordem,
  retransmissão por RTO, FIN, RST, checksum inválido) e
  sessões POP3/SMTP/chat completas contra pares simulados,
  mais desenho/clique/teclas de Email/Mensagens.
  `tools/test_files.py` — fs.S+files.S com disco em
  memória e PiOSFS v2 real: montar, listar 18 ficheiros,
  espaço livre, apagar `ola.txt` para a lixeira
  (`.lixo/ola.txt`), restaurar, duplicar, esvaziar com
  confirmação em 2 passos — PASS. Este teste apanhou e
  corrigiu dois bugs pré-existentes do `fs.S` que
  impediriam o PiOSFS em hardware: `fs_mount` destruía o
  ponteiro da entrada do MBR antes de ler o LBA, e vários
  frames `stp x19,xNN` guardavam só dois registos
  (callees destruíam x20–x26 dos chamadores).
  `tools/mkfs.py --selftest` e
  `tools/make_examples.py --check` também passam.
  Unicorn prova a lógica, **não** o hardware: MMIO, USB,
  SD, rede e som reais ficam por provar.
- **Hardware**: nada. USB, Ethernet, Bluetooth, SD, som
  PWM e arrastar janelas com rato seguem especificações e
  registos conhecidos, com timeouts em todas as esperas,
  mas podem precisar de depuração no primeiro arranque
  real. Ver «Ordem de teste no Pi real».

## O que faz

### Arranque e shell

- Arranque no núcleo 0; os outros três ficam em espera.
  Som de arranque (4 notas) no jack de auscultadores.
- Consola série UART0 (PL011) GPIO 14/15, 115200 8N1.
- Framebuffer HDMI 1024×768×32 via mailbox da GPU.
- Comandos: `help`, `info`, `uptime`, `echo X`, `clear`,
  `gui`, `sdinfo`, `mbr`, `ls`, `cat X`, `write N T`,
  `rm N`, `sdtest`, `usb`, `net`, `bt`,
  `tcp IP PORTA [texto]`, `beep [Hz]`, `som [teste|off]`,
  `reboot`, `halt`.

### GUI e gestor de janelas

`gui` abre o ambiente: fundo azul-petróleo com gradiente e
anéis (3 temas nas Configurações), **ambiente limpo sem
ícones**, janelas com sombra suave em camadas, cantos
arredondados consistentes, título em gradiente por app com
brilho superior, faixa âmbar e botões
minimizar/maximizar/fechar.

**Direção visual moderna (v0.6.2)**: tipografia
proporcional com anti-aliasing — **DejaVu Sans** gerada
como dados (`font_prop.inc`, por `tools/make_font.py`;
12 px pequeno, 15 px corpo, 21 px negrito títulos; ASCII +
Latin-1, acentos portugueses incluídos) e desenhada por
assembly com alpha blending em janelas, dock, gaveta, apps
e Configurações. A fonte mono 8×16 fica só onde a grelha
manda: terminal e área de texto do editor. Licença da
fonte em `licences/DejaVu-LICENSE.txt`. Ícones: sistema de
desenho por código (azulejos com gradiente + sombra suave
+ brilho, círculos/triângulos/linhas anti-serrilha,
escaláveis dock→gaveta) — os 21 ícones das apps, gaveta,
Lixeira e tipos de ficheiro são desenhados por primitivos
em assembly, sem imagens externas nem bitmaps colados.
Dock e gaveta com translucidez simulada (mistura com o
fundo), botões e controlos com estados hover/pressionado,
separadores finos e espaçamento generoso. Movimento:
transições de abrir/minimizar com 6 fotogramas ease-out +
fade simulado, gaveta a aparecer com fade, magnificação do
dock com vizinhos. Sem double buffering: redesenho da cena
inteira por fotograma de transição (sem lixo; no QEMU a
transição é mais lenta que no Pi real). O que ainda tem
cara mais antiga, honestamente: terminal/editor (mono por
desenho), interiores de algumas apps (calculadora,
minesweeper, folha) mantêm grelhas funcionais simples, e o
cursor é uma seta clássica.

- **Gestor de janelas completo**: arrastar pela barra de
  título, botões −/quadrado/X, redimensionar pelas bordas
  direita/inferior e canto (com grip), tamanhos mínimos
  por app, foco e z-order, transição ease-out de 6 fotogramas com fade ao
  abrir/minimizar/restaurar. Maximizada ocupa a área útil
  acima do dock (12,10 1000×662).
- **Dock inferior estilo macOS, personalizável**: cápsula
  flutuante que **encolhe/centra conforme o número de
  ícones**, com a disposição **[gaveta + fixadas/abertas |
  relógio | Lixeira]**. Por omissão (sem `dock.cfg`):
  gaveta de apps + **Calendário + Calculadora + Terminal**,
  separador, relógio de uptime, separador e a **Lixeira
  sozinha na ponta direita, à direita do relógio**;
  nenhuma app abre sozinha. A Lixeira tem **posição fixa
  permanente** nessa extremidade: não entra no
  fixar/desafixar (sem distintivo na gaveta; botão
  direito/`f` sobre ela não fazem nada) nem no
  `dock.cfg` — um `dock.cfg` antigo com o ID 19 é lido
  sem partir e esse ID é simplesmente ignorado.
  **Fixar/desafixar qualquer outro ícone** (incluindo os
  três por omissão): na gaveta, botão direito sobre o
  ícone, tecla `f` com o cursor sobre ele, ou clique no
  distintivo do canto (âmbar `v` = fixado, escuro `+` =
  não fixado); no dock, botão direito ou `f` sobre o
  ícone (desafixar não fecha a app aberta). Apps abertas
  não fixadas aparecem temporariamente no dock enquanto
  abertas e desaparecem ao fechar (estilo macOS) — a
  Lixeira aberta continua só na ponta direita.
  Magnificação com etiqueta e ponto de app aberta
  mantêm-se também na Lixeira; clique abre/restaura,
  clique na app já focada minimiza. A escolha guarda-se
  em **`dock.cfg`** no PiOSFS (IDs decimais separados por
  espaços, ex. `3 4 0`), lido uma vez no arranque da GUI;
  config existente — mesmo vazia — substitui o padrão
  (vazia = só gaveta + relógio + Lixeira). Sem SD/PiOSFS
  v2 a gravação falha em silêncio e os fixados ficam em
  memória até desligar.
- **Gaveta de apps estilo Launchpad** (ícone do dock ou
  tecla `l`): ecrã inteiro, grelha 4×2 em **3 páginas**
  (21 apps), `,`/`.` ou setas mudam de página, pontos e
  setas clicáveis; clique abre e fecha, clique fora/
  `Esc`/`q`/`l` fecha. Linha de ajuda no topo e
  distintivo de fixado em cada ícone exceto a Lixeira
  (posição fixa no dock; a ajuda no topo diz isso).
- **Alt+Tab**: com teclado USB, Alt+Tab mantendo Alt;
  pela série, Ctrl-T ou crase (`` ` ``) abre o overlay,
  Tab/espaço avança, Enter confirma, Esc cancela.
- **Controlos pela série** (sem USB): `w/a/s/d`/setas
  movem o cursor (maiúsculas = rápido), espaço/Enter =
  clique. Com uma janela focada: `m` modo mover, `r` modo
  redimensionar (setas/`w/a/s/d`, maiúsculas rápido,
  Enter/Esc termina), `z` minimizar, `x` maximizar/
  restaurar. Apps de texto (Editor, Email, Mensagens,
  Folha, Slides) são isentas de `m/r/z/x` — as letras são
  texto — e usam os universais Ctrl-G (mover), Ctrl-B
  (redimensionar), Ctrl-N (minimizar), Ctrl-P (maximizar).
  `Esc` larga o foco/fecha a gaveta; `q`/`Ctrl-Q` sai
  para a shell (Ctrl-Q sai sempre, mesmo com app de texto
  focada). Com USB: rato e teclado (por provar em
  hardware; ver estado acima).

### As 21 apps

| ID | App | O que faz |
|---|---|---|
| 0 | Terminal | Janela informativa com os controlos da GUI |
| 1 | Sobre | Versão e resumo do sistema |
| 2 | Editor de Texto | 8 KB, Abrir/Guardar `nota.txt` no PiOSFS |
| 3 | Calendário | Mensal; sem RTC: base 2026-12-31 + uptime, ajustável |
| 4 | Calculadora | 4 operações, resto da divisão, erros explícitos |
| 5 | Relógio | Analógico + digital; base 20:36 + uptime, ajustável |
| 6 | Minesweeper | 9×9/10 minas, primeira casa segura, flood-fill, bandeiras |
| 7 | Monitor de Recursos | CPU estimado (loop da GUI) + gráfico de 60 amostras, memória, uptime, temperatura SoC por mailbox 0x30006, estado SD/USB/rede + IP |
| 8 | MIDI | Player SMF 0/1 polifónico (4 vozes) + piano clicável |
| 9 | Imagens | BMP/PPM/GIF/PNG/JPEG/SVG/PSD (detalhe abaixo), escala bilinear |
| 10 | Música | WAV + FLAC a tocar; transporte circular anterior/play-pause/próxima, progresso clicável (seek), capa gerada por código; MP3/AAC só metadados |
| 11 | Email | SMTP + POP3 texto simples, **sem TLS** (ver abaixo) |
| 12 | Mensagens | Chat LAN por TCP porta 7777 (**não é WhatsApp**) |
| 13 | Vídeo | MJPEG em AVI a tocar + editor; MP4 só metadados |
| 14 | Áudio | Editor WAV: forma de onda, cortar, ganho, fade, guardar |
| 15 | Folha de Cálculo | Grelha 8×12, fórmulas com SUM, CSV |
| 16 | Apresentações | Slides `.prs` (12 slides máx.), navegar/editar |
| 17 | 3D | Cubo rotativo em perspetiva, faces sombreadas, ~20 fps; espaço pausa, `+`/`-` velocidade |
| 18 | Ficheiros | Gestor do PiOSFS redesenhado: barra de ferramentas com ícones, linhas alternadas, ícone por tipo, colunas nome/tipo/tamanho, rodapé usado/livre com barra de ocupação |
| 19 | Lixeira | Restaurar ou esvaziar (com confirmação); ícone cheio/vazio conforme o conteúdo |
| 20 | Configurações | Definições do Sistema estilo macOS: Rede, Wi-Fi, Bluetooth, Som, Aspeto, Data e hora, Armazenamento, Sobre; persiste em `settings.cfg` |

**Ficheiros (18) e Lixeira (19)**: a lista vem da tabela
do PiOSFS (atualizada ao abrir e com **Atualizar**/`u`;
sem SD mostra erro sem bloquear). Navegação por clique,
setas ou `w`/`s`. **Abrir** (Enter/`o` ou botão) manda
pela extensão: texto/config → Editor (carrega esse
ficheiro), `.csv` → Folha, `.prs` → Apresentações,
imagem → Imagens, áudio → Música, MIDI → MIDI, vídeo →
Vídeo; tipo desconhecido mostra aviso. As apps de media
abrem na sua própria lista (o ficheiro exato nem sempre
fica selecionado nelas). **Duplicar** (`c`, máx. 512 KB)
cria `copia-<nome>`. **Apagar** (`d`/Delete ou botão
Lixo) move para a lixeira renomeando a entrada para
**`.lixo/<nome original>`** no PiOSFS v2 — sem pastas
novas, o nome original fica guardado no resto do nome
(limite: nomes originais até 25 carateres; mais longos
são recusados com aviso). A Lixeira lista só essas
entradas (sem o prefixo), **Restaurar** (Enter/`r`)
renomeia de volta (falha com aviso se o nome já existir)
e **Esvaziar** (`e`) apaga de vez após confirmação
(segundo clique/`e`). O ícone da Lixeira no dock/gaveta
mostra papel dentro quando há ficheiros. Renomear livre
não tem UI nesta versão (o mecanismo `fs_rename_file`
existe e é o da lixeira). Rodapé com espaço usado/livre
do PiOSFS (bitmap) e barra de ocupação. Interface
redesenhada na v0.6.2 (barra de ferramentas teal com
botões desenhados por código e hover, cartão da lista com
linhas alternadas, seleção âmbar arredondada, ícone por
tipo de ficheiro — texto/imagem/áudio/MIDI/vídeo/folha/
slides/config/desconhecido —, estados vazio e «Sem PiOSFS»
cuidados), mantendo todos os controlos e teclas.

**Música (10)**: transporte moderno — botões circulares
grandes anterior/play-pause/próxima com ícones
anti-serrilha e estados normal/hover/pressionado, capa
gerada por código, nome da faixa, tempos, forma de onda e
barra de progresso clicável (seek real via
`sound_pcm_seek`; clicar sem tocar começa a tocar nesse
ponto). Anterior/próxima (botões ou teclas `,`/`.`) mudam
de verdade na lista, com volta ao início/fim, e continuam
a tocar se estava a tocar. Play/pause alterna (botão ou
espaço); Parar/Vol−/Vol+/Atualizar nos botões do fundo.
MP3/AAC continuam só metadados, com aviso — não fingem
tocar.

**Configurações (20)**, estilo Definições do Sistema do
macOS: barra lateral com 8 secções e ícones desenhados por
código, painel de detalhe com cartões, interruptores,
slider e botões no tema (teclas `1`–`8` ou `w`/`s` mudam
de secção; `a`/`d` ajustam volume/tema). Secções:
**Rede** (estado Ethernet/LAN9514, MAC, IP/máscara/
gateway/DNS do DHCP, renovar DHCP, ligar/desligar a
interface — desligar pára o `net_poll` da GUI),
**Wi-Fi** (honesto: **não implementado/sem driver** — o
Wi-Fi saiu do âmbito por decisão do utilizador; mostra a
deteção SDIO dormente real do chip e avisa que detetar
desliga o microSD até reiniciar; não finge redes),
**Bluetooth** (estado HCI, endereço, ligar/desligar,
nota do patchram por carregar), **Som** (volume geral com
slider funcional ligado ao `sound.S`, som de arranque e
cliques da GUI ligáveis/desligáveis, botão testar som),
**Aspeto** (3 temas de fundo — Petróleo/Noite/Âmbar —,
magnificação do dock e etiquetas ligáveis/desligáveis;
só controlos que fazem mesmo alguma coisa, aplicados na
hora), **Data e hora** (base ajustável ano/mês/dia/hora/
minuto, sem RTC, ligada ao Calendário/Relógio),
**Armazenamento** (PiOSFS usado/livre com barra, contagem
de ficheiros e da lixeira, atalhos para Ficheiros/
Lixeira) e **Sobre** (PiOS-ASM v0.6.2, BCM2837 Cortex-A53,
AArch64 100% assembly, 1 GB, desenvolvido por PagLev e
Muse, licença MIT do código do PiOS-ASM com nota de que
firmware oficial/licenças de terceiros são separados e
estão na partição de arranque). O que muda comportamento
persiste em **`settings.cfg`** no PiOSFS (`chave=valor`:
volume, arranque, cliques, magnificacao, etiquetas, tema,
rede, bluetooth, ano, mes, dia, relogio_seg), lido no
arranque; sem SD ficam as omissões sensatas (volume 70,
sons ligados, magnificação/etiquetas ligadas, tema
Petróleo, rede ligada, Bluetooth desligado) e guardar
mostra aviso. Preferências de rede/Bluetooth guardadas não
inicializam o hardware sozinhas no arranque: ligar na app
(ou comandos da shell) é que inicializa.

Sem SD ou sem ficheiros, as apps de media usam exemplos
embutidos (`.incbin` de `tools/examples/embed/`) — a GUI
nunca fica vazia por falta de cartão. Com SD, leem e
guardam no PiOSFS; a imagem SD traz exemplos em
`files-exemplo/` já na partição 2 (`tema.mid`,
`escala.mid`, `teste.wav/.flac/.mp3/.bmp/.png/.gif/.jpg/
.svg/.psd`, `video.avi`, `folha.csv`, `slides.prs` e
textos).

### Formatos: suportados e não suportados

- **Imagens**: BMP 8/24/32 bpp sem compressão; PPM/PGM
  P6/P5/P3/P2; GIF87a/89a (LZW, 1.º frame, interlace);
  PNG completo (inflate stored/fixo/dinâmico, filtros,
  tipos 0/2/3/4/6, 1/2/4/8/16 bit) **exceto interlace
  Adam7**; JPEG **baseline** (Huffman, 4:4:4/4:2:2/4:2:0/
  4:1:1, cinzento, restart markers) — **progressivo é
  recusado com mensagem**; SVG subconjunto
  (rect/circle/ellipse/line/text, fill/stroke
  `#rgb`/`#rrggbb`/nomes básicos, viewBox); PSD
  subconjunto (composto achatado, 8 bit, RGB/cinzento,
  raw ou RLE PackBits). Escala bilinear. Limites: ficheiro
  máx. 2 MB, imagem descodificada máx. 1024×768.
- **Música**: WAV PCM 8/16/24 bit mono/estéreo a tocar;
  FLAC completo (8/16/24 bit, mono/estéreo com
  descorrelação, fixed/LPC/verbatim/constante, Rice com
  escape; descodifica para PCM em memória, máx. 524288
  frames estéreo) — provado exato contra ffmpeg
  (maxdiff=0). **MP3 e AAC: só parser de metadados**
  (ID3v2/frames MPEG/Xing, ADTS) — não tocam, e a UI
  diz isso. Descodificador MP3 é o próximo passo viável;
  AAC é muito maior (bancos de filtros + SBR/PS).
- **MIDI**: SMF 0/1, VLQ, running status, mapa de tempo,
  até 4 vozes (seno/quadrada/triângulo com envelope) no
  motor de áudio PWM; piano clicável.
- **Vídeo**: MJPEG em AVI (parse RIFF, frames JPEG,
  play/pause, timeline) com editor: cortar início/fim,
  juntar dois clips, extrair frame `.jpg`, guardar no
  PiOSFS. Frames JPEG soltos também abrem. **MP4: só
  metadados** (caixas, duração, faixas, codec, dimensões).
  **H.264 não é descodificado**: por software é um projeto
  enorme e a GPU só expõe decode via firmware VCHIQ não
  documentado — a UI documenta o bloqueio em vez de fingir.
- **Áudio (editor)**: WAV, forma de onda, cortar
  início/fim, ganho, fade in/out, guardar WAV no PiOSFS.
- **Folha de cálculo**: grelha 8×12, fórmulas
  `=A1+B2` com `- * /` e parênteses, `SUM(A1:B3)`, abrir/
  guardar CSV no PiOSFS. Office parcial: sem formatos
  .xlsx/.ods, sem formatação rica.
- **Apresentações**: formato próprio `.prs` simples
  (título/linhas/imagem `img:nome`), navegar/editar,
  máx. 12 slides. Sem .pptx/.odp.
- **Som**: PWM GPIO40/41 para o jack de 3,5 mm, 48 kHz,
  volume, 4 vozes sintetizadas e PCM fatiado não
  bloqueante (bomba a cada iteração do loop da GUI).
  Áudio HDMI não é viável sem VCHIQ do firmware —
  documentado em `sound.S`.

### Rede, Email e Mensagens

- **Ethernet cabeada** (`net`, LAN9514/SMSC95xx por USB
  interno): deteção 0424:EC00, inicialização por vendor
  control transfers, frames por bulk, ARP com cache,
  IPv4, ICMP echo (ping) e DHCP completo; `net_poll` corre
  na shell e na GUI. Só inicializa com o comando `net`;
  falha reporta e a shell continua. **Wi-Fi fora de
  âmbito por decisão do utilizador** — internet é por
  cabo LAN.
- **TCP cliente completo** (uma ligação de cada vez):
  handshake, janela, retransmissão com RTO e backoff,
  FIN/RST, checksums, cache ARP. Comando de shell
  `tcp IP PORTA [texto]` (corre `net` antes). Provado em
  Unicorn com frames forjados; **não provado em QEMU**
  (não emula o LAN9514 neste caminho) **nem em hardware**.
- **Email (app 11)**: POP3 (USER/PASS/STAT/RETR, até 10
  mensagens) e SMTP (HELO/MAIL FROM/RCPT TO/DATA) em
  **texto simples, sem TLS**. Configuração em `mail.cfg`
  no PiOSFS (editável no ecrã Config), senha em texto
  simples no cartão — **rede local apenas**. Servidores
  reais (Gmail/Outlook/etc.) exigem TLS e recusam texto
  simples; isto serve servidores locais/de teste. Para
  testar no PC: `tools/mail_test_server.py` (SMTP 2525,
  POP3 8110). O que falta para TLS, documentado em
  `mail.S` sem fingir: handshake TLS 1.2/1.3, parsing
  X.509 DER, ECDHE (X25519/P-256) e/ou RSA 2048+,
  verificação de cadeia/validade/nome (sem RTC!), HKDF/
  HMAC-SHA-256, SHA-256, AES-GCM ou ChaCha20-Poly1305 e
  RNG a sério (o BCM2837 tem RNG por hardware, por ligar).
- **Mensagens (app 12)**: chat LAN próprio, linhas de
  texto sobre TCP porta 7777 (configurável em `mail.cfg`:
  `chat_ip`, `chat_port`, `nick`). Servidor para PC:
  `tools/chat_server.py`. **Não é WhatsApp nem se liga ao
  WhatsApp**: não há cliente oficial nem protocolo aberto
  para terceiros, as vias não oficiais violam os Termos
  de Serviço e arriscam o banimento do número, além de
  exigirem registo por telemóvel e cifragem Signal
  completa. Uma ligação TCP de cada vez: começar email
  desliga o chat (com aviso), e vice-versa com erro claro.
- **Bluetooth** (`bt`, BCM43438 por mini-UART GPIO32/33,
  sem mexer na consola PL011): transporte HCI H4, reset,
  versão e endereço. O patchram `BCM43430A1.hcd` vai na
  partição 1 da imagem SD, mas o carregamento ainda é
  **esqueleto documentado** — sem ele, funcionalidade
  limitada. Não afirmar que «funciona».

### SD e PiOSFS

- **SD/EMMC** (`sdinfo`, `mbr`, `sdtest`): polling,
  leitura CMD17/18, escrita CMD24/25, timeouts em tudo.
  `sdtest` escreve/relê em bloco reservado da partição 2,
  nunca no MBR/partição 1. O driver reencaminha GPIO48-53
  para ALT3 (EMMC); o Wi-Fi SDIO (GPIO34-39) fica
  desligado — irrelevante, Wi-Fi está fora de âmbito.
- **PiOSFS** (`ls`, `cat`, `write`, `rm`): leitura e
  escrita na segunda partição (v2 abaixo; v1 legível).
  `dock.cfg` (fixados do dock) e `.lixo/*` (lixeira) são
  entradas normais da tabela — visíveis em `ls`.

## PiOSFS — formato v2 (partição 2)

Blocos de 512 bytes, relativos ao início da partição:

| Onde | Conteúdo |
|---|---|
| bloco 0 | superbloco: magic `PIOSFS02`, u32 versão=2 @8, n.º ficheiros @12, table_lba @16, table_blocks @20, data_start @24, total_blocks @28, bitmap_lba @32, bitmap_blocks @36 |
| table_lba… | tabela 8 blocos: 64 entradas de 64 bytes — nome[32] NUL (vazio = livre), u32 tamanho @32, u32 start_lba @36 |
| bitmap_lba… | bitmap de blocos usados, 1 bit/bloco (LSB primeiro), até 65536 blocos (32 MB geridos) |
| data_start… | dados contíguos de cada ficheiro |

Alocação contígua com bitmap. Limites: máx. 64 ficheiros,
nomes até 31 bytes, sem diretórios. Imagens v1
(`PIOSFS01`, sem bitmap) são lidas, mas escrita exige v2 —
recria a imagem com o `mkfs.py` atual.

Ordem de escrita (minimizar corrupção se a energia cair):
1) dados nos blocos novos, 2) tabela, 3) bitmap,
4) superbloco. Blocos antigos só são libertados no bitmap
depois de a tabela apontar para os novos; queda a meio
pode vazar blocos, mas não deve partir ficheiros
existentes.

Criar/verificar no PC e gravar na partição 2:

    python3 tools/mkfs.py files-exemplo piosfs.img --size-mb 4
    python3 tools/mkfs.py --check piosfs.img
    python3 tools/mkfs.py --selftest
    sudo dd if=piosfs.img of=/dev/sdX2 bs=512 conv=notrunc

(Confirma bem o dispositivo `/dev/sdX2` antes do `dd`.)

## Imagens das interfaces (`screenshots/`)

Regra do projeto: cada versão nova mostra a cara de todas
as interfaces. Nesta versão **todas são capturas reais do
QEMU raspi3b** (screendump), com o kernel compilado desta
versão, abertas pela série (gaveta + cursor `w/a/s/d` +
espaço). Nenhuma é renderização nem fotografia de
hardware. `tools/render_screens.py` é a ferramenta de
renderização da v0.5 e **não** foi usada para estas
imagens; está desatualizada face à GUI atual.

- ![ambiente, dock por omissão (gaveta+Calendário+Calculadora+Terminal | relógio | Lixeira sozinha na ponta direita), tipografia DejaVu Sans](screenshots/01-qemu-ambiente.png)
  ambiente, dock por omissão (gaveta+Calendário+Calculadora+Terminal | relógio | Lixeira sozinha na ponta direita), tipografia DejaVu Sans — **captura QEMU**
- ![hover/magnificação e etiqueta da Lixeira na ponta direita](screenshots/02-qemu-dock-lixeira-hover.png)
  hover/magnificação e etiqueta da Lixeira na ponta direita — **captura QEMU**
- ![gaveta página 1 (apps 0–7, ícones novos, distintivos de fixado)](screenshots/03-qemu-gaveta-pagina1.png)
  gaveta página 1 (apps 0–7, ícones novos, distintivos de fixado) — **captura QEMU**
- ![gaveta página 2 (apps 8–15)](screenshots/04-qemu-gaveta-pagina2.png)
  gaveta página 2 (apps 8–15) — **captura QEMU**
- ![gaveta página 3 (apps 16–20, Ficheiros/Lixeira/Configurações; Lixeira sem distintivo)](screenshots/05-qemu-gaveta-pagina3.png)
  gaveta página 3 (apps 16–20, Ficheiros/Lixeira/Configurações; Lixeira sem distintivo) — **captura QEMU**
- ![Editor fixado pelo utilizador (f na gaveta)](screenshots/06-qemu-dock-personalizado.png)
  Editor fixado pelo utilizador (f na gaveta) — **captura QEMU**
- ![Editor desafixado no dock (f sobre o ícone)](screenshots/07-qemu-dock-desafixado.png)
  Editor desafixado no dock (f sobre o ícone) — **captura QEMU**
- ![janela maximizada (x)](screenshots/08-qemu-janela-maximizada.png)
  janela maximizada (x) — **captura QEMU**
- ![modo mover (Ctrl-G/setas)](screenshots/09-qemu-mover-janela.png)
  modo mover (Ctrl-G/setas) — **captura QEMU**
- ![modo redimensionar (Ctrl-B/setas)](screenshots/10-qemu-redimensionar-janela.png)
  modo redimensionar (Ctrl-B/setas) — **captura QEMU**
- ![overlay Alt+Tab série (Ctrl-T) com ícones grandes](screenshots/11-qemu-alt-tab.png)
  overlay Alt+Tab série (Ctrl-T) com ícones grandes — **captura QEMU**
- ![janela minimizada (z)](screenshots/12-qemu-janela-minimizada.png)
  janela minimizada (z) — **captura QEMU**
- ![app 0 Terminal (mono, por desenho)](screenshots/13-qemu-app00-terminal.png)
  app 0 Terminal (mono, por desenho) — **captura QEMU**
- ![app 1 Sobre (v0.6.2)](screenshots/14-qemu-app01-sobre.png)
  app 1 Sobre (v0.6.2) — **captura QEMU**
- ![app 2 Editor de Texto](screenshots/15-qemu-app02-editor.png)
  app 2 Editor de Texto — **captura QEMU**
- ![app 3 Calendário](screenshots/16-qemu-app03-calendario.png)
  app 3 Calendário — **captura QEMU**
- ![app 4 Calculadora](screenshots/17-qemu-app04-calculadora.png)
  app 4 Calculadora — **captura QEMU**
- ![app 5 Relógio](screenshots/18-qemu-app05-relogio.png)
  app 5 Relógio — **captura QEMU**
- ![app 6 Minesweeper](screenshots/19-qemu-app06-minesweeper.png)
  app 6 Minesweeper — **captura QEMU**
- ![app 7 Monitor de Recursos](screenshots/20-qemu-app07-monitor.png)
  app 7 Monitor de Recursos — **captura QEMU**
- ![app 8 MIDI](screenshots/21-qemu-app08-midi.png)
  app 8 MIDI — **captura QEMU**
- ![app 9 Imagens](screenshots/22-qemu-app09-imagens.png)
  app 9 Imagens — **captura QEMU**
- ![app 10 Música redesenhada (capa, transporte circular, progresso)](screenshots/23-qemu-app10-musica.png)
  app 10 Música redesenhada (capa, transporte circular, progresso) — **captura QEMU**
- ![Música a tocar (play/pause)](screenshots/23b-qemu-musica-a-tocar.png)
  Música a tocar (play/pause) — **captura QEMU**
- ![Música após próxima faixa](screenshots/23c-qemu-musica-proxima.png)
  Música após próxima faixa — **captura QEMU**
- ![app 11 Email](screenshots/24-qemu-app11-email.png)
  app 11 Email — **captura QEMU**
- ![app 12 Mensagens](screenshots/25-qemu-app12-mensagens.png)
  app 12 Mensagens — **captura QEMU**
- ![app 13 Vídeo](screenshots/26-qemu-app13-video.png)
  app 13 Vídeo — **captura QEMU**
- ![app 14 Áudio](screenshots/27-qemu-app14-audio.png)
  app 14 Áudio — **captura QEMU**
- ![app 15 Folha de Cálculo](screenshots/28-qemu-app15-folha-calculo.png)
  app 15 Folha de Cálculo — **captura QEMU**
- ![app 16 Apresentações](screenshots/29-qemu-app16-apresentacoes.png)
  app 16 Apresentações — **captura QEMU**
- ![app 19 Lixeira aberta pelo ícone da ponta direita (sem PiOSFS no QEMU)](screenshots/30-qemu-app19-lixeira.png)
  app 19 Lixeira aberta pelo ícone da ponta direita (sem PiOSFS no QEMU) — **captura QEMU**
- ![app 17 3D](screenshots/31-qemu-app17-3d.png)
  app 17 3D — **captura QEMU**
- ![app 18 Ficheiros redesenhado (estado «Sem PiOSFS» no QEMU)](screenshots/32-qemu-app18-ficheiros.png)
  app 18 Ficheiros redesenhado (estado «Sem PiOSFS» no QEMU) — **captura QEMU**
- ![app 20 Configurações — Rede (estado do emulador: sem LAN9514)](screenshots/33-qemu-app20-configuracoes-rede.png)
  app 20 Configurações — Rede (estado do emulador: sem LAN9514) — **captura QEMU**
- ![Configurações — Wi-Fi (não implementado/sem driver, honesto)](screenshots/34-qemu-config-wifi.png)
  Configurações — Wi-Fi (não implementado/sem driver, honesto) — **captura QEMU**
- ![Configurações — Bluetooth (estado do emulador)](screenshots/35-qemu-config-bluetooth.png)
  Configurações — Bluetooth (estado do emulador) — **captura QEMU**
- ![Configurações — Som (slider de volume, interruptores)](screenshots/36-qemu-config-som.png)
  Configurações — Som (slider de volume, interruptores) — **captura QEMU**
- ![Configurações — Aspeto (temas, magnificação, etiquetas)](screenshots/37-qemu-config-aspeto.png)
  Configurações — Aspeto (temas, magnificação, etiquetas) — **captura QEMU**
- ![Configurações — tema Noite aplicado](screenshots/37b-qemu-config-tema-noite.png)
  Configurações — tema Noite aplicado — **captura QEMU**
- ![Configurações — Data e hora](screenshots/38-qemu-config-data-hora.png)
  Configurações — Data e hora — **captura QEMU**
- ![Configurações — Armazenamento (sem PiOSFS no QEMU)](screenshots/39-qemu-config-armazenamento.png)
  Configurações — Armazenamento (sem PiOSFS no QEMU) — **captura QEMU**
- ![Configurações — Sobre (versão, criadores, licença MIT)](screenshots/40-qemu-config-sobre.png)
  Configurações — Sobre (versão, criadores, licença MIT) — **captura QEMU**

## Instalar num cartão SD

1. Partição 1 FAT32 pequena (arranque), partição 2 para o
   PiOSFS (tipo qualquer, ex. 0x83; >70001 setores para
   poderes correr `sdtest`).
2. Na partição 1: arranque oficial (`bootcode.bin`,
   `start.elf`, `fixup.dat`) + `kernel8.img` + `config.txt`.
   A ROM da GPU só lê FAT32 da primeira partição.
3. Grava a imagem PiOSFS na partição 2 (acima).
4. Adaptador USB-serial 3,3 V nos GPIO 14/15 e GND, 115200.
5. Liga o Pi: banner no HDMI, prompt `pios>` na consola.

## Imagem completa de cartão SD (pronta a gravar)

`pios-asm-pi3-v0.6.2-sd.img` (128 MiB; `.img.xz` comprimida
ao lado) traz as duas partições prontas:

- **Partição 1** FAT32 64 MiB (tipo 0x0C, bootável):
  `bootcode.bin`, `start.elf`, `fixup.dat` oficiais,
  `config.txt`, `kernel8.img`, `BCM43430A1.hcd` (patchram
  Bluetooth) e licenças (`LICENCE.broadcom`,
  `BCM-LEGAL.txt`).
- **Partição 2** 63 MiB (tipo 0x83): PiOSFS v2 de 32 MiB
  com os ficheiros de `files-exemplo/` (textos + exemplos
  de media). O `fs.S` localiza-a pela entrada 2 do MBR;
  >70001 setores permite o `sdtest`.

> **Aviso: gravar a imagem apaga todo o cartão.**
> Confirma o dispositivo antes de gravar — um engano no
> destino apaga o disco errado.

Gravar: Raspberry Pi Imager ou balenaEtcher com o
`.img`/`.img.xz`, ou em Linux
`sudo dd if=pios-asm-pi3-v0.6.2-sd.img of=/dev/sdX bs=4M
conv=fsync status=progress` (sdX = cartão inteiro, sem
número de partição).

Regenerar do zero (FAT32 escrito em Python puro, sem
root): `python3 tools/make_sd_image.py` — descarrega os
ficheiros oficiais para `tools/firmware/` na primeira vez
(se já lá estiverem, não descarrega nada).

### Licenças

- **Código do PiOS-ASM** (`.S`, `tools/`, documentação):
  **MIT**, Copyright (c) 2026 PagLev and Muse —
  texto completo em `licences/LICENSE-MIT-PiOS-ASM.txt`.
- **DejaVu Sans** (dados tipográficos `font_prop.inc`
  gerados por `tools/make_font.py`): licença livre da
  fonte em `licences/DejaVu-LICENSE.txt`.
- **Firmware oficial/terceiros** (abaixo): licenças
  próprias, separadas, incluídas na partição de arranque
  e em `licences/`.

### Origem e licenças dos ficheiros oficiais

- `bootcode.bin`, `start.elf`, `fixup.dat`,
  `LICENCE.broadcom`: repositório oficial
  `raspberrypi/firmware`, branch `stable`, pasta `boot/`.
  Licença Broadcom/Raspberry Pi: redistribuição binária
  permitida para uso em Raspberry Pi, com aviso — incluído
  na imagem e em `licences/`.
- `BCM43430A1.hcd`, `BCM-LEGAL.txt`:
  `RPi-Distro/bluez-firmware` (firmware-nonfree da
  Raspberry Pi OS). Permissão Broadcom de distribuição
  acompanhada do aviso legal — incluído.
- Firmware Wi-Fi **não** vai incluído: Wi-Fi fora de
  âmbito por decisão do utilizador (internet cabeada).

## Compilar e testar no PC

Precisas de `clang` e `ld.lld`:

    make clean && make        # kernel8.img
    python3 tools/mkfs.py --selftest
    python3 tools/make_examples.py --check
    python3 tools/test_media.py      # Unicorn vs PIL/ffmpeg
    python3 tools/test_tcp_host.py   # Unicorn, frames forjados
    python3 tools/test_files.py      # Unicorn, PiOSFS/lixeira

QEMU (raspi3b): `qemu-system-aarch64 -M raspi3b -kernel
kernel8.img -serial stdio` e, noutra janela/monitor,
`screendump` para capturar o framebuffer. Nota: o QEMU
não emula o LAN9514 neste caminho, por isso rede/TCP/
email/chat não se provam no emulador.

## Ordem de teste no Pi real

Nada foi testado em hardware; testa por esta ordem e
reporta a saída do primeiro passo que parar:

1. Grava o cartão (apaga o cartão — ver aviso), liga HDMI
   e série 115200 nos GPIO 14/15. Espera banner v0.6.2 e
   prompt `pios>`. Corre `help`, `info`, `uptime`.
2. `beep` e `som teste` — som no jack de auscultadores.
3. `sdinfo`, `mbr`, `ls`, `cat leia-me.txt`, `sdtest`,
   `write teste.txt ola`, `cat teste.txt`, `rm teste.txt`.
4. `gui` — ambiente com dock por omissão (gaveta +
   Calendário + Calculadora + Terminal | relógio |
   Lixeira sozinha na ponta direita), abrir a Lixeira
   pelo ícone da ponta direita, gaveta (`l`, `,`/`.`),
   fixar/desafixar com `f`, abrir Ficheiros, apagar um
   exemplo para a Lixeira, restaurar, esvaziar;
   reiniciar e confirmar
   que o dock guardou a escolha (`dock.cfg`); `m`/`r`/
   `z`/`x`, Ctrl-T, `q` sai.
   Confirma cores e texto v0.6.2 no HDMI real.
5. `usb` com teclado/rato ligados — depois `gui` e
   arrastar/redimensionar janelas, Alt+Tab com teclado
   USB, magnificação do dock. É a parte menos certa.
6. Cabo LAN ligado: `net` (DHCP), ping ao Pi a partir do
   PC, `tcp` para um servidor de teste no PC
   (`tools/mail_test_server.py`, `tools/chat_server.py`),
   depois Email/Mensagens na GUI com `mail.cfg` a apontar
   para o PC (sem TLS, rede local).
7. `bt` — reset/versão/endereço HCI (patchram ainda é
   esqueleto; funcionalidade limitada é o esperado).
8. Media com som: MIDI, Música (WAV/FLAC), Vídeo MJPEG —
   ouve se o PWM aguenta sem falhas e se o vídeo acompanha.

## Limitações conhecidas (v0.6.2)

- Nada testado em hardware real (ver estado acima).
- Sem scroll na consola de texto; sem interrupções nem
  escalonador; um núcleo só; sem heap/alocador.
- Ficheiros: sem renomear livre na UI; duplicar máx.
  512 KB; lixeira só para nomes até 25 carateres.
- Editor: ASCII sem acentos
  (fonte do sistema é ASCII em todas as apps de texto).
- Calendário/Relógio sem RTC: base fixa ajustável à mão;
  datas/horas de email e certificados TLS sofreriam do
  mesmo problema.
- PiOSFS: sem diretórios, alocação contígua
  (fragmentação), área gerida máx. 32 MB, escrita só em
  v2, máx. 64 ficheiros, nomes até 31 bytes.
- SD: assume SDHC/SDXC. USB: HID boot, sem hotplug, sem
  repetição de tecla ao manter premida; split transactions
  implementadas mas por validar em hardware.
- TCP: uma ligação de cada vez, só cliente (sem listen),
  sem DNS (IP literal), sem TLS.
- Media: limites de 2 MB por ficheiro e 1024×768 por
  imagem; FLAC descodifica inteiro para memória; vídeo
  MJPEG limitado pela descodificação JPEG por software.
- Bluetooth: esqueleto HCI, patchram por carregar.

## Roadmap (pedido original, item a item)

- **Gestor de janelas / dock / gaveta / Alt+Tab**: feito
  na v0.6 (série provado em QEMU; rato/teclado USB por
  provar em hardware). Próximo: validar HID real e
  afinar arrastar/redimensionar com rato.
- **Monitor de recursos**: feito; temperatura por mailbox
  a confirmar em hardware (no QEMU foi inconsistente).
- **Anti-aliasing / 3D**: feito (círculos alfa, linhas Wu,
  cubo em perspetiva). Próximo: mais primitivas AA se
  fizerem falta, sem partir o desenho atual.
- **Imagens (BMP/PPM/GIF/PNG/JPEG/SVG/PSD)**: feito nos
  subconjuntos documentados. Próximo: PNG Adam7 e JPEG
  progressivo, se forem pedidos.
- **MIDI / WAV / FLAC**: feito e provado em Unicorn;
  som real por provar em hardware.
- **MP3**: só metadados. Próximo passo: descodificador
  MP3 completo (Huffman/IMDCT/polyphase) — grande mas
  conhecido; validar contra ffmpeg como o FLAC.
- **AAC**: só metadados. Depois do MP3; bancos de
  filtros + SBR/PS tornam-no muito maior.
- **Vídeo MJPEG + editor**: feito. **MP4/H.264**: só
  metadados; H.264 bloqueado — software é um projeto
  enorme e a GPU só via VCHIQ não documentado. Próximo
  passo realista: manter MJPEG e documentar; H.264 só se
  um dia houver caminho VCHIQ provado.
- **Áudio (editor WAV)**: feito. Próximo: mais efeitos
  apenas se pedidos.
- **Office**: parcial — Folha 8×12 com fórmulas/SUM/CSV e
  Slides `.prs` próprios. Sem .xlsx/.ods/.pptx/.odp nem
  formatação rica; próximo passo seria alargar grelha/
  fórmulas antes de formatos binários do Office.
- **TCP + Email + Mensagens LAN**: feito sem TLS, provado
  em Unicorn; rede real por provar em hardware.
  **TLS**: em falta por inteiro (handshake, X.509, ECDHE/
  RSA, SHA-256, AES-GCM/ChaCha20-Poly1305, RNG, RTC) —
  projeto próprio com auditoria, ponto de extensão
  preparado em `mail.S`. **WhatsApp: bloqueado** — sem
  cliente oficial/protocolo aberto, termos de serviço e
  cifragem Signal; a app é Mensagens LAN e assim fica.
- **Bluetooth**: esqueleto HCI. Próximo: carregar o
  patchram `BCM43430A1.hcd` e só depois perfis.
- **USB/HID e Ethernet em hardware**: o próximo passo
  que destrava quase tudo é o teste no Pi real pela ordem
  acima; corrigir o que o hardware disser.
- **Sistema**: interrupções do timer, escalonador e
  multicore ficam para depois de o básico estar provado
  no Pi.
