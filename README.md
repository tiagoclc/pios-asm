# PiOS-ASM v0.7 — Raspberry Pi 3, 100% assembly

Sistema operacional bare-metal em assembly AArch64 para o
Raspberry Pi 3 (BCM2837). Sem C, sem bibliotecas, sem Linux
no sistema em si. (`font.inc`/`font_prop.inc` são dados de
fonte; `tools/*.py` são ferramentas de PC, não rodam no Pi;
os exemplos embutidos em `tools/examples/embed/` são dados
`.incbin`, não código. Aplicativos de terceiros `.pia`
podem ser escritos em assembly, C ou Rust — ver abaixo.)

Desenvolvido por tiagoclc.

Arquivos: `boot.S` (inicialização, UART, framebuffer, shell),
`gui.S` (ambiente, primitivas de desenho, cursor, ícones
SSAA, botões/toggles, plano de fundo), `apps.S` (gerenciador
de janelas, dock/gaveta, apps 0–7 e 17, janela de apps
`.pia`), `files.S` (apps 18–19: Gerenciador de arquivos e
Lixeira), `settings.S` (app 20: Configurações), `media.S`
(apps 8–10, 13–16; inclui `mp3.S` + `mp3_tables.inc`, o
decodificador MP3), `mail.S` (apps 11–12, leitor `.eml`),
`pia.S` (formato/carregador/instalador `.pia` e API),
`net.S` (Ethernet/TCP/DNS/Bluetooth), `sound.S` (áudio PWM),
`sd.S`, `fs.S` (PiOSFS v3), `usb.S` (USB/HID com repetição
de tecla), `font.inc` (fonte mono do terminal/editor),
`font_prop.inc` (dados tipográficos DejaVu Sans, gerados
por `tools/make_font.py`), `linker.ld`, `config.txt`,
`Makefile`, `screenshots/` (imagens de todas as
interfaces), `screens/` (capturas da v0.6.2, histórico),
`files-exemplo/` (arquivos de exemplo para a partição 2),
`sdk/` (`pios.h`, `pios.rs`, `pia.ld`), `examples/`
(exemplo `.pia` em assembly/C/Rust), `docs/PIA.md`
(formato e API `.pia`), `tools/` (mkfs, exemplos, testes,
imagem SD), `licences/`.

## Novidades da v0.7

- **MP3 completo** em assembly próprio (MPEG-1/2/2.5 Audio
  Layer III): frames, bit reservoir, Huffman,
  requantização, IMDCT, síntese polifásica, estéreo/mono,
  joint stereo (MS/intensidade), blocos curtos/mistos,
  todas as taxas de amostragem e bitrates, VBR, tags
  ID3v2/Xing/Info/VBRI ignoradas. Toca de verdade no app
  Música (anterior/próxima, play/pause, progresso/seek,
  bitrate mostrado). Provado contra o ffmpeg:
  `tools/test_mp3.py`, 13 arquivos variados, erro RMS
  ≤ 0,13 LSB, máximo 1 LSB. AAC continua só metadados
  (é o próximo codec; depois H.264, TLS e navegador,
  nessa ordem).
- **Interface sem serrilha**: ícones renderizados com
  supersampling (4×/3× fora da tela, redução por média,
  alpha derivado, cache LRU), cantos em squircle contínuo
  com raio de 22,4% do lado (proporção dos ícones do
  macOS), gradientes com dither (sem banding). Sistema de
  botões único e moderno em todo o sistema (primário/
  secundário/destrutivo/destaque/ghost, hover/pressionado/
  desativado, ícone+texto) e interruptores em **pílula**
  verdadeira (trilho totalmente arredondado, botão
  circular, transição suave).
- **Plano de fundo personalizável**: Configurações >
  Aparência > Plano de fundo — fundos incluídos (Ondas,
  Noite, Âmbar, Foto exemplo) ou imagem dos arquivos
  (bmp/png/jpg/gif, seletor pelo Gerenciador), escalada
  para preencher a tela com bilinear e cache; botão
  «Fundo» no app Imagens; escolha guardada em
  `settings.cfg` e restaurada na inicialização, com opção
  de voltar ao padrão.
- **Pastas de verdade (PiOSFS v3)**: criar/excluir/
  renomear/mover pastas e arquivos, árvore de diretórios
  com expandir/colapsar, breadcrumb, voltar, duplicar sem
  limite de tamanho (cópia bloco a bloco), lixeira como
  pasta real `.lixo/` sem limite de nome. Exemplos
  organizados em `Documentos/`, `Músicas/`, `Imagens/`,
  `Vídeos/`. Abrir cada arquivo abre o app certo pelo
  tipo (mp3/wav/flac/aac → Música já tocando, mid → MIDI,
  imagens → Imagens, vídeo → Vídeo, txt/md → Editor,
  csv → Planilha, prs/odp/ppt → Apresentações,
  eml → E-mail, pasta → entra; desconhecido avisa).
- **Aplicativos instaláveis `.pia`**: duplo clique num
  `.pia` no Gerenciador pergunta se quer instalar
  (nome/versão/tamanho); instala em `/Aplicativos/` com
  registro, aparece na gaveta (fixável no dock), abre em
  **janela do sistema** (título/botões/sombra/arrastar/
  redimensionar/Alt+Tab/dock do gerenciador — o app só
  desenha no conteúdo e recebe eventos) e desinstala em
  Configurações > Aplicativos. API completa para os apps:
  desenho e widgets do sistema (botões, toggles pílula,
  deslizantes), arquivos/pastas, som, teclado/mouse,
  relógio, rede TCP/DNS/HTTP (HTTPS devolve erro claro
  até existir TLS), Bluetooth esqueleto com erro claro,
  notificações. SDK em três vias: assembly, **C**
  (`sdk/pios.h`, exemplo compilado e provado) e **Rust**
  (`sdk/pios.rs` no_std, receita documentada; sem rustc
  no ambiente de desenvolvimento, não foi compilado
  aqui). Formato e API em `docs/PIA.md`; `exemplo.pia`
  («Olá») vai nos arquivos de exemplo.
- **Limitações corrigidas nesta versão**: renomear livre
  no Gerenciador, duplicar sem limite de 512 KB, lixeira
  sem limite de 25 caracteres, acentos UTF-8 no Editor e
  no texto do sistema (Latin-1 da DejaVu), rolagem
  (scroll) no console de texto, repetição de tecla USB
  (450 ms + ~25/s), DNS no TCP (`tcp nome porta`).
- **Português do Brasil** em toda a interface, console,
  README e notas de release. Configurações > Armazenamento
  mostra MB/GB (não KB). Créditos: Desenvolvido por
  tiagoclc.
- **Preferências persistentes provadas**: volume, tema,
  plano de fundo, ampliação/rótulos do dock, sons, rede/
  Bluetooth, data/hora base — salvar → reiniciar → ler,
  provado em Unicorn (`tools/test_settings.py`,
  `tools/test_wallpaper.py`).

## Estado e honestidade sobre testes

**Nada disto foi testado em hardware real** — não há um
Pi 3 físico disponível no ambiente de desenvolvimento.
Níveis de prova, por subsistema (compilação ≠ Unicorn ≠
QEMU ≠ hardware):

- **Compilação**: `make clean && make` (clang + ld.lld)
  passa; `kernel8.img` com 488520 bytes; 53597 linhas de
  assembly `.S`. (O tamanho pode variar ±poucos bytes se
  recompilar com outra versão do clang.)
- **QEMU raspi3b (capturas reais em `screenshots/`)**:
  inicialização, banner e prompt na serial, `help`,
  `info`, `uptime`, comando `gui`, ambiente com dock,
  gaveta nas 3 páginas, abertura das 21 apps, Música a
  tocar MP3 embutido (transporte muda de faixa e alterna
  play/pause na interface; ninguém ouviu o áudio),
  Configurações nas 9 seções, plano de fundo aplicado,
  Alt+Tab, janelas maximizada/minimizada/mover/
  redimensionar pela serial e saída com `q`. O QEMU
  **não** prova: USB/HID físico, SD real (o cartão do
  QEMU raspi3b está no SDHOST; o driver usa o EMMC, por
  isso Gerenciador/Lixeira mostram «Sem PiOSFS» no QEMU e
  pastas/instalação `.pia`/persistência são provadas em
  Unicorn), Ethernet LAN9514 (não emulada neste caminho),
  som no jack, temperatura real nem tempos reais.
- **Unicorn (assembly real executado no PC)**:
  `tools/test_mp3.py` (MP3 vs ffmpeg, RMS ≤ 0,13 LSB);
  `tools/test_media.py` (imagens vs PIL, FLAC exato, WAV,
  MIDI, AVI/MJPEG, metadados AAC/MP4, planilha, slides);
  `tools/test_fs.py` (PiOSFS v3: árvore, criar/renomear/
  mover/excluir recursivo, lixeira, fragmentação FAT,
  cópia de 700 KB bloco a bloco, compatibilidade v1/v2,
  fsck do mkfs no fim); `tools/test_files.py`
  (Gerenciador/Lixeira com disco em memória);
  `tools/test_pia.py` (69 verificações: formato, instalar/
  listar/desinstalar, janela/widgets/eventos, rede HTTP
  com mock documentado, exemplo em C compilado e aberto);
  `tools/test_piawm.py` (janela `.pia` no gerenciador,
  gaveta com instaladas, dock, Alt+Tab);
  `tools/test_wallpaper.py` e `tools/test_settings.py`
  (plano de fundo e preferências: salvar/restaurar);
  `tools/test_dns.py` e `tools/test_usb_repeat.py`
  (DNS e repetição de tecla com pacotes/reports forjados);
  `tools/test_tcp_host.py` (TCP e sessões POP3/SMTP/chat
  contra pares simulados); `tools/mkfs.py --selftest`.
  Unicorn prova a lógica, **não** o hardware.
- **Hardware**: nada. USB, Ethernet, Bluetooth, SD, som
  PWM e arrastar janelas com mouse seguem especificações
  e registros conhecidos, com timeouts em todas as
  esperas, mas podem precisar de depuração na primeira
  inicialização real. Ver «Ordem de teste no Pi real».

## O que faz

### Inicialização e shell

- Inicialização no núcleo 0; os outros três ficam em
  espera. Som de inicialização (4 notas) no jack de fones.
- Console serial UART0 (PL011) GPIO 14/15, 115200 8N1,
  com rolagem (scroll) no HDMI.
- Framebuffer HDMI 1024×768×32 via mailbox da GPU.
- Comandos: `help`, `info`, `uptime`, `echo X`, `clear`,
  `gui`, `sdinfo`, `mbr`, `ls`, `cat X`, `write N T`,
  `rm N`, `sdtest`, `usb`, `net`, `bt`,
  `tcp IP/NOME PORTA [texto]`, `beep [Hz]`,
  `som [teste|off]`, `reboot`, `halt`.

### GUI e gerenciador de janelas

`gui` abre o ambiente: plano de fundo personalizável
(temas/gradientes/imagem), **ambiente limpo sem ícones**,
janelas com sombra suave, cantos arredondados, título em
gradiente por app e botões minimizar/maximizar/fechar.

**Visual moderno**: tipografia proporcional com
anti-aliasing — **DejaVu Sans** gerada como dados
(`font_prop.inc`, por `tools/make_font.py`; 12/15/21 px;
ASCII + Latin-1, acentos incluídos; texto UTF-8 de
2 bytes para acentos também é decodificado) desenhada
por assembly com alpha blending. A fonte mono 8×16 fica
só no terminal e na área de texto do editor. Licença da
fonte em `licences/DejaVu-LICENSE.txt`. Ícones desenhados
por código com **supersampling anti-serrilha e cantos
squircle de raio 22,4%** (dock, gaveta, Alt+Tab,
Configurações, tipos de arquivo), cache de ícones
renderizados, gradientes com dither. Botões e toggles em
pílula do sistema de widgets único, também exposto aos
apps `.pia`.

- **Gerenciador de janelas completo**: arrastar pela barra
  de título, botões −/quadrado/X, redimensionar pelas
  bordas e canto, tamanhos mínimos por app, foco e
  z-order, transições ease-out. Maximizada ocupa a área
  útil acima do dock (12,10 1000×662).
- **Dock inferior estilo macOS, personalizável**:
  [gaveta + fixadas/abertas | relógio | Lixeira sozinha na
  ponta direita]. Padrão: gaveta + Calendário +
  Calculadora + Terminal. Fixar/desafixar qualquer outro
  ícone (botão direito, tecla `f` ou distintivo na
  gaveta), incluindo o slot genérico de apps `.pia`
  instaladas; escolha guardada em `dock.cfg` no PiOSFS.
  Magnificação com rótulo e ponto de app aberta; clique
  abre/restaura, clique na focada minimiza.
- **Gaveta de apps estilo Launchpad** (ícone do dock ou
  tecla `l`): tela cheia, grade 4×2 paginada — 21 apps
  do sistema + instaladas `.pia` a seguir —, `,`/`.`
  mudam de página, distintivo de fixado (exceto Lixeira).
- **Alt+Tab**: teclado USB ou, pela serial, Ctrl-T/crase,
  Tab/espaço avança, Enter confirma, Esc cancela.
- **Controles pela serial** (sem USB): `w/a/s/d`/setas
  movem o cursor (maiúsculas = rápido), espaço/Enter =
  clique; `m` mover, `r` redimensionar, `z` minimizar,
  `x` maximizar/restaurar (apps de texto usam Ctrl-G/B/
  N/P); `Esc` larga o foco; `q`/`Ctrl-Q` sai para a shell.

### As 21 apps (+ instaladas `.pia`)

| ID | App | O que faz |
|---|---|---|
| 0 | Terminal | Janela informativa com os controles da GUI |
| 1 | Sobre | Versão e resumo do sistema |
| 2 | Editor de Texto | 8 KB, acentos UTF-8, abrir/salvar no PiOSFS |
| 3 | Calendário | Mensal; sem RTC: base ajustável + uptime |
| 4 | Calculadora | 4 operações, resto, erros explícitos |
| 5 | Relógio | Analógico + digital; base ajustável + uptime |
| 6 | Campo Minado | 9×9/10 minas, primeira casa segura, bandeiras |
| 7 | Monitor de Recursos | CPU estimado + gráfico, memória, uptime, temperatura SoC, estado SD/USB/rede |
| 8 | MIDI | Player SMF 0/1 polifônico (4 vozes) + piano clicável |
| 9 | Imagens | BMP/PPM/GIF/PNG/JPEG/SVG/PSD, escala bilinear, botão Fundo |
| 10 | Música | WAV + FLAC + **MP3** tocando; transporte anterior/play-pause/próxima, progresso/seek; AAC só metadados |
| 11 | E-mail | SMTP + POP3 texto simples sem TLS; abre `.eml` |
| 12 | Mensagens | Chat LAN por TCP porta 7777 (**não é WhatsApp**) |
| 13 | Vídeo | MJPEG em AVI tocando + editor; MP4 só metadados |
| 14 | Áudio | Editor WAV: forma de onda, cortar, ganho, fade, salvar |
| 15 | Planilha | Grade 8×12, fórmulas com SUM, CSV |
| 16 | Apresentações | Slides `.prs` (12 máx.), navegar/editar |
| 17 | 3D | Cubo rotativo em perspectiva, ~20 fps |
| 18 | Gerenciador de arquivos | Pastas reais: árvore, breadcrumb, criar/renomear/mover/duplicar/excluir, abrir por tipo, instalar `.pia` |
| 19 | Lixeira | Restaurar ou esvaziar (com confirmação) |
| 20 | Configurações | Rede, Wi-Fi, Bluetooth, Som, Aparência, Data e hora, Armazenamento, Aplicativos, Sobre; persiste em `settings.cfg` |
| 21 | (genérico) | Janela do sistema para o app `.pia` aberto |

**Gerenciador de arquivos (18) e Lixeira (19)**: árvore de
pastas à esquerda (expandir/colapsar, clique navega),
lista à direita (pastas primeiro, ícone por tipo, tamanho
em B/KB/MB/GB), breadcrumb + Voltar, duplo clique entra/
abre. **Nova pasta**, **Renomear** livre, **Mover/Colar
aqui**, **Duplicar** (`copia-<nome>`, sem limite de
tamanho — cópia bloco a bloco), **Excluir** move para a
pasta real `.lixo/` (pasta com conteúdo também, com
confirmação; colisão ganha sufixo `-2`..`-9`), restaurar
e esvaziar recursivo com confirmação. Abrir por tipo:
`.mp3/.wav/.flac/.aac` → Música já tocando esse arquivo;
`.mid` → MIDI; `.bmp/.png/.gif/.jpg/.jpeg/.ppm/.svg/.psd`
→ Imagens; `.mjpeg/.avi/.mov/.mp4` → Vídeo (mp4 só
metadados, honesto); `.txt/.md/.log/.cfg` → Editor;
`.csv` → Planilha; `.prs/.odp/.ppt` → Apresentações
(binários falham com status honesto); `.eml` → E-mail;
`.pia` → diálogo de instalação; pasta → entra;
desconhecido → aviso claro. Rodapé com usado/livre em
MB/GB e barra de ocupação.

**Música (10)**: transporte circular
anterior/play-pause/próxima, capa gerada por código,
nome da faixa, tempos, forma de onda, progresso clicável
(seek real), bitrate do MP3. Anterior/próxima (botões ou
`,`/`.`) mudam de verdade e continuam tocando se estava
tocando. AAC continua só metadados, com aviso — não finge
tocar. É o próximo codec da fila.

**Configurações (20)**, estilo macOS: barra lateral com
9 seções e ícones, cartões, toggles em pílula com
transição, deslizantes e botões do sistema. **Rede**
(estado Ethernet/LAN9514, MAC, IP/máscara/gateway/DNS,
renovar DHCP, ligar/desligar), **Wi-Fi** (honesto: **não
implementado/sem driver** — fora de âmbito por decisão do
usuário; internet é por cabo), **Bluetooth** (estado HCI,
ligar/desligar, patchram por carregar), **Som** (volume,
som de inicialização e cliques, testar), **Aparência**
(temas, **plano de fundo** com miniaturas + escolher
imagem dos arquivos + voltar ao padrão, ampliação e
rótulos do dock), **Data e hora** (base ajustável, sem
RTC), **Armazenamento** (usado/livre em **MB/GB** com
barra proporcional, contagens, atalhos), **Aplicativos**
(instaladas `.pia` com Abrir e Desinstalar) e **Sobre**
(PiOS-ASM v0.7, BCM2837 Cortex-A53, AArch64 100%
assembly, Desenvolvido por tiagoclc, licença MIT).
Preferências persistem em **`settings.cfg`** no PiOSFS
(`chave=valor`: volume, arranque, cliques, magnificacao,
etiquetas, tema, fundo, rede, bluetooth, ano, mes, dia,
relogio_seg), lido na inicialização; sem SD ficam os
padrões e salvar mostra aviso. Rede/Bluetooth guardados
não inicializam o hardware sozinhos: ligar na app (ou
comandos da shell) é que inicializa.

Sem SD ou sem arquivos, as apps de mídia usam exemplos
embutidos — a GUI nunca fica vazia por falta de cartão.
Com SD, leem e salvam no PiOSFS; a imagem SD traz
exemplos organizados em pastas (`Documentos/`,
`Músicas/` com `teste.mp3/.wav/.flac` e MIDIs, `Imagens/`,
`Vídeos/`, `exemplo.pia` e textos na raiz).

### Aplicativos `.pia` (instalar, abrir, desenvolver)

Formato completo em `docs/PIA.md`. Resumo: pacote com
cabeçalho de 256 B (magic `PIA1`, nome, versão, autor,
descrição, ícone opcional, checksum) + código AArch64
independente de posição, carregado em área reservada de
4 MiB (`0x08000000`). Instalar copia para
`/Aplicativos/<nome>.pia` + registro `<nome>.reg`.
A entrada do app registra callbacks (desenhar/clique/
tecla/redimensionar/fechar/tick); a **janela é do
sistema** — título, botões, sombra, arrastar,
redimensionar, Alt+Tab e dock geridos pelo gerenciador,
sem código de janela no app. A API (tabela de ponteiros
versionada) expõe: desenho (retângulo/pixel/texto),
widgets do sistema (botão, alternador pílula,
deslizante, progresso, painel), teclado/mouse,
arquivos/pastas do PiOSFS, som (tom/clique/volume/notas
MIDI/amostras PCM), relógio/data, rede (estado, DNS,
TCP, HTTP GET — `https://` devolve erro -21 até existir
TLS, pela mesma chamada depois), Bluetooth (estado/
sondar; procurar devolve erro -20, esqueleto HCI honesto)
e notificações (toast). Limites honestos: um app aberto
de cada vez, sem proteção de memória (sem MMU — app com
bug pode corromper o sistema), callback que nunca retorna
bloqueia o ambiente (sem preempção).

Desenvolver em três vias, receitas em `docs/PIA.md`:
**assembly** (`examples/ola.S`), **C** (`sdk/pios.h` +
`examples/ola_c.c`, compilado com clang freestanding,
ligado com `sdk/pia.ld`, empacotado com
`tools/make_pia.py` — provado aberto na janela do
sistema) e **Rust** (`sdk/pios.rs` no_std +
`examples/ola_rust.rs`; receita documentada, não
compilado no ambiente atual por falta de rustc).

### Formatos: suportados e não suportados

- **Imagens**: BMP 8/24/32 bpp; PPM/PGM; GIF (1.º frame,
  interlace); PNG completo **exceto Adam7**; JPEG
  **baseline** (progressivo recusado com mensagem); SVG
  e PSD em subconjuntos documentados. Escala bilinear.
  Limites: arquivo máx. 2 MB, imagem máx. 1024×768.
- **Música**: WAV PCM 8/16/24 bit; FLAC completo provado
  exato contra ffmpeg; **MP3 completo** (acima) provado
  contra ffmpeg com RMS ≤ 0,13 LSB. **AAC: só metadados**
  (ADTS) — próximo codec; bancos de filtros + SBR/PS
  tornam-no muito maior que o MP3.
- **MIDI**: SMF 0/1, até 4 vozes no motor PWM; piano.
- **Vídeo**: MJPEG em AVI tocando + editor (cortar,
  juntar, extrair frame, salvar). **MP4: só metadados.
  H.264 não é decodificado** (depois do AAC na fila):
  por software é um projeto enorme e a GPU só expõe
  decode via VCHIQ não documentado — a interface
  documenta em vez de fingir.
- **Áudio (editor)**: WAV, cortar, ganho, fade, salvar.
- **Planilha**: 8×12, fórmulas e `SUM`, CSV. Sem
  .xlsx/.ods nem formatação rica.
- **Apresentações**: `.prs` próprio, máx. 12 slides.
  Sem .pptx/.odp binários.
- **Som**: PWM GPIO40/41 para o jack de 3,5 mm, 48 kHz,
  volume, 4 vozes e PCM fatiado não bloqueante. Áudio
  HDMI não é viável sem VCHIQ — documentado em `sound.S`.

### Rede, E-mail e Mensagens

- **Ethernet cabeada** (`net`, LAN9514/SMSC95xx por USB
  interno): ARP, IPv4, ICMP (ping), DHCP completo e
  **DNS** (registro A, cadeias CNAME, cache com TTL,
  servidor do DHCP ou 8.8.8.8 de reserva documentado).
  **Wi-Fi fora de âmbito por decisão do usuário.**
- **TCP cliente** (uma conexão de cada vez): handshake,
  janela, retransmissão com RTO, FIN/RST, checksums.
  Shell: `tcp IP/NOME PORTA [texto]` (execute `net`
  antes; nome resolve por DNS). Provado em Unicorn; não
  provado em QEMU nem em hardware.
- **E-mail (app 11)**: POP3 e SMTP em **texto simples,
  sem TLS**, configuração em `mail.cfg` (senha em texto
  simples no cartão — **rede local apenas**; servidores
  reais exigem TLS). Abre arquivos `.eml` do PiOSFS
  (Subject/From/corpo; MIME não decodificado). Teste no
  PC: `tools/mail_test_server.py`. TLS está na fila
  depois dos codecs (handshake, X.509, ECDHE/RSA,
  verificação sem RTC, HKDF/SHA-256, AES-GCM ou
  ChaCha20-Poly1305, RNG).
- **Mensagens (app 12)**: chat LAN próprio, TCP porta
  7777 (`tools/chat_server.py` no PC). **Não é WhatsApp**
  nem se liga ao WhatsApp (sem protocolo aberto para
  terceiros; vias não oficiais violam os Termos e
  arriscam banimento).
- **Bluetooth** (`bt`, BCM43438 por mini-UART): HCI H4,
  reset, versão, endereço. Patchram `BCM43430A1.hcd` vai
  na partição 1, mas o carregamento é **esqueleto
  documentado** — funcionalidade limitada, sem fingir.

### SD e PiOSFS

- **SD/EMMC** (`sdinfo`, `mbr`, `sdtest`): polling,
  leitura CMD17/18, escrita CMD24/25, timeouts em tudo.
  `sdtest` escreve/relê em bloco reservado da partição 2.
- **PiOSFS v3** (`ls`, `cat`, `write`, `rm`): pastas,
  leitura e escrita na segunda partição; lê v1/v2,
  escreve v2/v3. `dock.cfg`, `settings.cfg` e `.lixo/`
  são entradas normais.

## PiOSFS — formato v3 (partição 2)

Blocos de 512 bytes, relativos ao início da partição:

| Onde | Conteúdo |
|---|---|
| bloco 0 | superbloco: magic `PIOSFS03`, u32 versão=3 @8, n.º entradas @12, table_lba @16, table_blocks @20, data_start @24, total_blocks @28, bitmap_lba @32, bitmap_blocks @36, fat_lba @40, fat_blocks @44, entry_size=64 @48 |
| table_lba… | tabela 32 blocos: 256 entradas de 64 bytes — nome[32] base (sem `/`), u32 tamanho @32, u32 primeiro bloco @36 (0 = pasta/vazio), u32 pai @40 (0 = raiz), u32 tipo @44 (0 arquivo, 1 pasta) |
| bitmap_lba… | bitmap de blocos usados, 1 bit/bloco, até 65536 blocos (32 MB geridos) |
| fat_lba… | FAT: u32/bloco — 0 livre, `0xFFFFFFFF` fim, senão próximo bloco (alocação encadeada, sem exigir contiguidade) |
| data_start… | dados dos arquivos |

Limites: máx. 256 entradas (arquivos+pastas), nome base
até 31 bytes UTF-8, profundidade até 16, caminho até
255 bytes, área gerida máx. 32 MB. Sem datas/permissões/
links. Imagens v1/v2 continuam legíveis (v2 também
gravável, plano); **para pastas é preciso recriar a
imagem** (a imagem SD da v0.7 já vem em v3) ou converter:
`python3 tools/mkfs.py --convert antiga.img nova.img`
(preserva arquivos; `.lixo/<nome>` antigo vira pasta real).

Ordem de escrita anti-corrupção: dados → FAT/bitmap →
tabela → superbloco → liberar blocos antigos. Queda de
energia no meio pode vazar blocos (o `--check` detecta),
mas não deve quebrar arquivos existentes.

Criar/verificar no PC e gravar na partição 2:

    python3 tools/mkfs.py files-exemplo piosfs.img --size-mb 32
    python3 tools/mkfs.py --check piosfs.img
    python3 tools/mkfs.py --selftest
    sudo dd if=piosfs.img of=/dev/sdX2 bs=512 conv=notrunc

(Confirme bem o dispositivo `/dev/sdX2` antes do `dd`.)

## Imagens das interfaces (`screenshots/`)

Regra do projeto: cada versão nova mostra a cara de todas
as interfaces. As capturas desta versão estão em
`screenshots/` com nomes estáveis; a origem de cada uma
(QEMU ou Unicorn) está indicada na legenda. Nenhuma é
fotografia de hardware real. `screens/` guarda as
capturas da v0.6.2 como histórico.

- ![ambiente, dock padrão (gaveta+Calendário+Calculadora+Terminal | relógio | Lixeira)](screenshots/01-ambiente.png)
  ambiente, dock padrão (gaveta+Calendário+Calculadora+Terminal | relógio | Lixeira) — **captura QEMU**
- ![dock com hover/magnificação e rótulo](screenshots/02-dock-hover.png)
  dock com hover/magnificação e rótulo — **captura QEMU**
- ![gaveta página 1 — ícones squircle SSAA, distintivos de fixado](screenshots/03-gaveta-pagina1.png)
  gaveta página 1 — ícones squircle SSAA, distintivos de fixado — **captura QEMU**
- ![gaveta página 2](screenshots/04-gaveta-pagina2.png)
  gaveta página 2 — **captura QEMU**
- ![gaveta página 3](screenshots/05-gaveta-pagina3.png)
  gaveta página 3 — **captura QEMU**
- ![detalhe ampliado 3× do dock (sem serrilha)](screenshots/06-detalhe-dock-ampliado.png)
  detalhe ampliado 3× do dock (sem serrilha) — **captura QEMU**
- ![detalhe ampliado 3× da gaveta (raio 22,4%)](screenshots/07-detalhe-gaveta-ampliado.png)
  detalhe ampliado 3× da gaveta (raio 22,4%) — **captura QEMU**
- ![Alt+Tab](screenshots/08-alt-tab.png)
  Alt+Tab — **captura QEMU**
- ![janela maximizada](screenshots/09-janela-maximizada.png)
  janela maximizada — **captura QEMU**
- ![janela minimizada](screenshots/10-janela-minimizada.png)
  janela minimizada — **captura QEMU**
- ![app Terminal](screenshots/11-app-terminal.png)
  app Terminal — **captura QEMU**
- ![app Sobre v0.7](screenshots/12-app-sobre.png)
  app Sobre v0.7 — **captura QEMU**
- ![app Editor de Texto](screenshots/13-app-editor.png)
  app Editor de Texto — **captura QEMU**
- ![app Calendário](screenshots/14-app-calendario.png)
  app Calendário — **captura QEMU**
- ![app Calculadora (botões novos)](screenshots/15-app-calculadora.png)
  app Calculadora (botões novos) — **captura QEMU**
- ![app Relógio](screenshots/16-app-relogio.png)
  app Relógio — **captura QEMU**
- ![app Campo Minado](screenshots/17-app-campo-minado.png)
  app Campo Minado — **captura QEMU**
- ![app Monitor de Recursos](screenshots/18-app-monitor.png)
  app Monitor de Recursos — **captura QEMU**
- ![app MIDI](screenshots/19-app-midi.png)
  app MIDI — **captura QEMU**
- ![app Imagens](screenshots/20-app-imagens.png)
  app Imagens — **captura QEMU**
- ![app Música (WAV)](screenshots/21-app-musica.png)
  app Música (WAV) — **captura QEMU**
- ![app Música tocando MP3 (bitrate mostrado)](screenshots/22-app-musica-mp3-a-tocar.png)
  app Música tocando MP3 (bitrate mostrado) — **captura QEMU**
- ![app E-mail](screenshots/23-app-email.png)
  app E-mail — **captura QEMU**
- ![app Mensagens](screenshots/24-app-mensagens.png)
  app Mensagens — **captura QEMU**
- ![app Vídeo (MJPEG)](screenshots/25-app-video.png)
  app Vídeo (MJPEG) — **captura QEMU**
- ![app Áudio (editor WAV)](screenshots/26-app-audio.png)
  app Áudio (editor WAV) — **captura QEMU**
- ![app Planilha](screenshots/27-app-planilha.png)
  app Planilha — **captura QEMU**
- ![app Apresentações](screenshots/28-app-apresentacoes.png)
  app Apresentações — **captura QEMU**
- ![app 3D](screenshots/29-app-3d.png)
  app 3D — **captura QEMU**
- ![Gerenciador de arquivos (Sem PiOSFS no QEMU — estado honesto)](screenshots/30-app-arquivos.png)
  Gerenciador de arquivos (Sem PiOSFS no QEMU — estado honesto) — **captura QEMU**
- ![Lixeira (idem)](screenshots/31-app-lixeira.png)
  Lixeira (idem) — **captura QEMU**
- ![Configurações > Rede (toggle pílula)](screenshots/32-configuracoes-rede.png)
  Configurações > Rede (toggle pílula) — **captura QEMU**
- ![Configurações > Wi-Fi (não implementado, honesto)](screenshots/33-configuracoes-wifi.png)
  Configurações > Wi-Fi (não implementado, honesto) — **captura QEMU**
- ![Configurações > Bluetooth](screenshots/34-configuracoes-bluetooth.png)
  Configurações > Bluetooth — **captura QEMU**
- ![Configurações > Som](screenshots/35-configuracoes-som.png)
  Configurações > Som — **captura QEMU**
- ![Configurações > Aparência (plano de fundo)](screenshots/36-configuracoes-aparencia.png)
  Configurações > Aparência (plano de fundo) — **captura QEMU**
- ![ambiente com fundo Foto exemplo aplicado](screenshots/37-ambiente-fundo-foto-exemplo.png)
  ambiente com fundo Foto exemplo aplicado — **captura QEMU**
- ![Configurações > Data e hora](screenshots/38-configuracoes-data-e-hora.png)
  Configurações > Data e hora — **captura QEMU**
- ![Configurações > Armazenamento (MB/GB; sem PiOSFS no QEMU)](screenshots/39-configuracoes-armazenamento.png)
  Configurações > Armazenamento (MB/GB; sem PiOSFS no QEMU) — **captura QEMU**
- ![Configurações > Aplicativos](screenshots/40-configuracoes-aplicativos.png)
  Configurações > Aplicativos — **captura QEMU**
- ![Configurações > Sobre — Desenvolvido por tiagoclc](screenshots/41-configuracoes-sobre.png)
  Configurações > Sobre — Desenvolvido por tiagoclc — **captura QEMU**
- ![Gerenciador com pastas reais e usado/livre em MB (disco em memória)](screenshots/42-unicorn-arquivos-pastas.png)
  Gerenciador com pastas reais e usado/livre em MB (disco em memória) — **captura Unicorn**
- ![app .pia aberto em janela do sistema (disco em memória)](screenshots/43-unicorn-janela-pia.png)
  app .pia aberto em janela do sistema (disco em memória) — **captura Unicorn**

## Instalar num cartão SD

1. Partição 1 FAT32 pequena (inicialização), partição 2
   para o PiOSFS (tipo qualquer, ex. 0x83; >70001 setores
   para poder rodar `sdtest`).
2. Na partição 1: inicialização oficial (`bootcode.bin`,
   `start.elf`, `fixup.dat`) + `kernel8.img` + `config.txt`.
   A ROM da GPU só lê FAT32 da primeira partição.
3. Grave a imagem PiOSFS na partição 2 (acima).
4. Adaptador USB-serial 3,3 V nos GPIO 14/15 e GND, 115200.
5. Ligue o Pi: banner no HDMI, prompt `pios>` no console.

## Imagem completa de cartão SD (pronta para gravar)

`pios-asm-pi3-v0.7-sd.img` (128 MiB; `.img.xz` comprimida
ao lado) traz as duas partições prontas:

- **Partição 1** FAT32 64 MiB (tipo 0x0C, inicializável):
  `bootcode.bin`, `start.elf`, `fixup.dat` oficiais,
  `config.txt`, `kernel8.img`, `BCM43430A1.hcd` e
  licenças (`LICENCE.broadcom`, `BCM-LEGAL.txt`).
- **Partição 2** 63 MiB (tipo 0x83): **PiOSFS v3** de
  32 MiB com os exemplos organizados em pastas
  (`Documentos/`, `Músicas/`, `Imagens/`, `Vídeos/`,
  `exemplo.pia`, textos). **Recriar o cartão é
  necessário para ter pastas** — imagem antiga v2
  continua funcionando plana, sem pastas.

> **Aviso: gravar a imagem apaga todo o cartão.**
> Confirme o dispositivo antes de gravar — um engano no
> destino apaga o disco errado.

Gravar: Raspberry Pi Imager ou balenaEtcher com o
`.img`/`.img.xz`, ou em Linux
`sudo dd if=pios-asm-pi3-v0.7-sd.img of=/dev/sdX bs=4M
conv=fsync status=progress` (sdX = cartão inteiro, sem
número de partição).

Regenerar do zero (FAT32 escrito em Python puro, sem
root): `python3 tools/make_sd_image.py` — baixa os
arquivos oficiais para `tools/firmware/` na primeira vez
(se já estiverem lá, não baixa nada).

### Licenças

- **Código do PiOS-ASM** (`.S`, `tools/`, documentação,
  SDK e exemplos): **MIT**, Copyright (c) 2026 tiagoclc —
  texto completo em `licences/LICENSE-MIT-PiOS-ASM.txt`.
- **DejaVu Sans** (dados tipográficos `font_prop.inc`):
  licença livre da fonte em `licences/DejaVu-LICENSE.txt`.
- **Tabelas do MP3** (constantes padrão ISO — códigos
  Huffman, bandas, janela de síntese): números de
  referência pública (minimp3, CC0); o decodificador é
  código próprio.
- **Firmware oficial/terceiros**: licenças próprias,
  separadas, incluídas na partição de inicialização e em
  `licences/`.

### Origem e licenças dos arquivos oficiais

- `bootcode.bin`, `start.elf`, `fixup.dat`,
  `LICENCE.broadcom`: repositório oficial
  `raspberrypi/firmware`, branch `stable`, pasta `boot/`.
  Redistribuição binária permitida para uso em Raspberry
  Pi, com aviso — incluído na imagem e em `licences/`.
- `BCM43430A1.hcd`, `BCM-LEGAL.txt`:
  `RPi-Distro/bluez-firmware`. Permissão Broadcom de
  distribuição acompanhada do aviso legal — incluído.
- Firmware Wi-Fi **não** vai incluído: Wi-Fi fora de
  âmbito por decisão do usuário (internet cabeada).

## Compilar e testar no PC

Precisa de `clang` e `ld.lld` (testes Unicorn também de
`unicorn` e, para o MP3/mídia, `ffmpeg`):

    make clean && make        # kernel8.img
    python3 tools/mkfs.py --selftest
    python3 tools/test_mp3.py        # MP3 vs ffmpeg
    python3 tools/test_media.py      # Unicorn vs PIL/ffmpeg
    python3 tools/test_fs.py         # PiOSFS v3
    python3 tools/test_files.py      # Gerenciador/Lixeira
    python3 tools/test_pia.py        # formato/API .pia
    python3 tools/test_piawm.py      # janela .pia/gaveta
    python3 tools/test_wallpaper.py  # plano de fundo
    python3 tools/test_settings.py   # preferências
    python3 tools/test_dns.py        # DNS
    python3 tools/test_usb_repeat.py # repetição de tecla
    python3 tools/test_tcp_host.py   # TCP/e-mail/chat

QEMU (raspi3b): `qemu-system-aarch64 -M raspi3b -kernel
kernel8.img -serial stdio` e, no monitor, `screendump`
para capturar o framebuffer. Nota: o QEMU não emula o
LAN9514 nem põe o SD no controlador EMMC neste caminho,
por isso rede e PiOSFS não se provam no emulador.

## Ordem de teste no Pi real

Nada foi testado em hardware; teste por esta ordem e
reporte a saída do primeiro passo que parar:

1. Grave o cartão (apaga o cartão — ver aviso), ligue
   HDMI e serial 115200 nos GPIO 14/15. Espere banner
   v0.7 e prompt `pios>`. Rode `help`, `info`, `uptime`.
2. `beep` e `som teste` — som no jack de fones.
3. `sdinfo`, `mbr`, `ls`, `cat leia-me.txt`, `sdtest`,
   `write teste.txt ola`, `cat teste.txt`, `rm teste.txt`.
4. `gui` — ambiente com dock, gaveta (`l`, `,`/`.`),
   fixar/desafixar com `f`, Gerenciador de arquivos com
   pastas (criar pasta, renomear, duplicar, excluir para
   a Lixeira, restaurar), Música tocando
   `Músicas/teste.mp3`, instalar `exemplo.pia` pelo
   Gerenciador e abrir pela gaveta, mudar o plano de
   fundo nas Configurações, reiniciar e confirmar que
   dock/preferências/fundo voltaram; `m`/`r`/`z`/`x`,
   Ctrl-T, `q` sai. Confirme cores e texto v0.7 no HDMI.
5. `usb` com teclado/mouse ligados — depois `gui` e
   arrastar/redimensionar janelas, Alt+Tab, magnificação
   do dock, manter tecla pressionada (repetição). É a
   parte menos certa.
6. Cabo LAN ligado: `net` (DHCP), ping ao Pi a partir do
   PC, `tcp` por nome para um servidor de teste no PC,
   depois E-mail/Mensagens na GUI (sem TLS, rede local).
7. `bt` — reset/versão/endereço HCI (patchram ainda é
   esqueleto; funcionalidade limitada é o esperado).
8. Mídia com som: MIDI, Música (WAV/FLAC/MP3), Vídeo
   MJPEG — ouça se o PWM aguenta sem falhas.

## Limitações conhecidas (v0.7)

- Nada testado em hardware real (ver estado acima).
- Sem interrupções nem escalonador; um núcleo só; sem
  heap/alocador geral.
- Calendário/Relógio sem RTC: base fixa ajustável à mão
  (persistida); datas de e-mail e certificados TLS
  sofreriam do mesmo problema.
- PiOSFS: área gerida máx. 32 MB, máx. 256 entradas,
  nomes base até 31 bytes, profundidade até 16, sem
  datas/permissões/links; sobrescrever precisa de espaço
  livre ≥ tamanho novo.
- SD: assume SDHC/SDXC. USB: HID boot, sem hotplug
  (ligar e rodar `usb` de novo); split transactions por
  validar em hardware.
- TCP: uma conexão de cada vez, só cliente (sem listen),
  sem TLS. DNS só A/IPv4, bloqueante.
- Mídia: arquivo máx. 2 MB em memória, imagem máx.
  1024×768; FLAC/MP3 decodificam inteiros para memória
  (MP3 trunca em ~95 s estéreo a 44,1 kHz); MJPEG
  limitado pelo JPEG por software; AAC e H.264/MP4 só
  metadados.
- Apps `.pia`: um aberto de cada vez, máx. 16 listadas
  na gaveta, pin do dock genérico (não por app), sem
  proteção de memória, chamadas bloqueantes param a GUI.
- Bluetooth: esqueleto HCI, patchram por carregar.
- Editor: buffer de 8 KB; acentos UTF-8/Latin-1 sim,
  outros scripts não.

## Roadmap

Ordem combinada dos próximos passos grandes: **AAC →
H.264 → TLS → navegador**, junto com o programa de
corrigir as limitações acima em várias versões:

- **AAC**: decodificador completo (depois do MP3, feito
  na v0.7). **H.264**: baseline por software primeiro;
  GPU só via VCHIQ não documentado. **TLS**: handshake,
  X.509, ECDHE/RSA, HKDF/SHA-256, AES-GCM ou
  ChaCha20-Poly1305, RNG do BCM2837; a API `.pia` já
  reserva a mesma chamada HTTP para HTTPS. **Navegador**:
  básico HTTPS/HTML/CSS depois do TLS; moderno completo
  não é realista neste hardware/âmbito.
- **Núcleo**: interrupções, escalonador, multicore,
  heap/alocador — versões próprias, sem fingir.
- **PiOSFS**: área gerida maior que 32 MB, mais entradas,
  datas; conversão v2→v3 já existe no mkfs.
- **USB**: hotplug de verdade. **Bluetooth**: carregar
  patchram e perfis. **Rede**: listen TCP, mais conexões.
- **Mídia**: PNG Adam7, JPEG progressivo, streaming de
  FLAC/MP3 sem decodificar tudo para memória.
- **Office**: grade maior/fórmulas antes de formatos
  binários .xlsx/.pptx.
- **Hardware**: validar HID/SD/Ethernet/som no Pi real e
  corrigir o que a primeira inicialização mostrar.
