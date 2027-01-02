# PiOS-ASM v0.13 — Raspberry Pi 3, 4 e 5, 100% assembly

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

O Wi-Fi segue a mesma regra: driver escrito e provado no
PC contra um modelo do chip e vetores criptográficos,
**nenhuma ligação a rede real ainda** — e no Pi 5 ainda
nem é utilizável (sem driver de cartão para ler o firmware
e sem vídeo para as Configurações). Limites por placa em
[`docs/WIFI.md`](docs/WIFI.md). O Navegador da v0.13 idem:
motor HTML/CSS/JavaScript e HTTP/HTTPS provados no PC
contra respostas forjadas, **nenhum site real aberto** —
CSS e JavaScript são subconjuntos honestos (sem flex/grid,
sem classes/`async`/`fetch`), ver
[`docs/NAVEGADOR.md`](docs/NAVEGADOR.md).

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
- ![Navegador](screenshots/67-unicorn-navegador-https-injetado.png)
  Navegador com guia, cadeado e endereço HTTPS (Unicorn
  rotulado; página injetada no emulador, sem rede real,
  não prova TLS)
- ![Terminal com a pish](screenshots/08-unicorn-terminal.png)
  Terminal com a shell pish: `ls`, redireção e `zip`
  reais (Unicorn rotulado)
- ![início de sessão](screenshots/44-qemu-inicio-sessao.png)
  início de sessão, `guard` com senha inicial alterável

O restante das capturas — gaveta, Alt+Tab, cada aplicativo
e cada seção das Configurações — está em
[`screenshots/`](screenshots/).

## O que a v0.13 traz

- **Navegador web próprio, o 19.º aplicativo de fábrica**
  (`browser.S`, `browser_net.S`, `html.S`, `web_css.S`,
  `js.S`): motor HTML com layout/ligações/imagens/tabelas/
  formulários básicos, CSS com cascata real (seletores de
  etiqueta/classe/`id`/compostos/descendente/filho,
  especificidade, `!important`, herança), interpretador
  JavaScript próprio e HTTP/1.1 + HTTPS/TLS 1.3 com
  verificação X.509. Guias (8), voltar/avançar/recarregar,
  endereço com cadeado, página inicial, favoritos (64),
  histórico (128), localizar, zoom de texto, downloads para
  Downloads (até 1 MiB), cookies persistentes por usuário,
  cache em memória com revalidação, modo privado e
  preferências em Configurações > Navegador (pesquisa
  DuckDuckGo/Bing/Google; JavaScript e imagens
  ligáveis/desligáveis). `.html`/`.htm` abrem no Navegador
  a partir do Gerenciador de arquivos. **Limites ditos**:
  CSS é subconjunto — **sem flex nem grid** (caem para
  bloco, com aviso), sem `float`/`position`, animações,
  `@media`, pseudo-classes, `var()`/`calc()` nem
  `font-family`; JavaScript é subconjunto — sem classes,
  `async`/`await`, Promises, `fetch`, expressões regulares,
  módulos nem `eval`, DOM mínimo (`document.title`,
  `getElementById`/`textContent`/`innerHTML`, `setTimeout`,
  `console.log`); aplicações web modernas, em geral, não
  funcionam. Rede bloqueante (interface congela até ao
  prazo de 30 s, sem «parar» a meio), só a guia ativa tem
  documento vivo, página até 512 KiB, sem HTTP/2/proxy,
  formulários `multipart`/envio de arquivos recusados com
  aviso e certificado inválido recusado sem descer para
  HTTP. Provado no PC contra respostas forjadas e páginas
  de teste (`tools/test_browser_net.py`,
  `tools/test_web_css.py`, `tools/test_js.py`); **nenhum
  site real foi aberto**. Guia em
  [`docs/NAVEGADOR.md`](docs/NAVEGADOR.md).
- **pish: shell própria no Terminal e na consola série**
  (`pish.S`, `terminal.S`): sintaxe tipo bash sobre o
  PiOSFS v4 real — listas `;`/`&&`/`||`/`&`, pipes e
  redireções, variáveis/expansões `${...}`, aritmética
  `$((...))`, substituição de comando, curingas,
  `if`/`for`/`while`/`case`, funções, `test`/`[ ]`/`[[ ]]`,
  scripts `.pish`, histórico com Ctrl+R, completar com Tab
  e edição de linha completa. **95 comandos internos**
  (arquivos, texto, sistema, `ping`/`ifconfig`/`ip`,
  trabalhos cooperativos `jobs`/`fg`/`bg`/`kill`/`wait`).
  Na série, os comandos de diagnóstico de sempre (`gui`,
  `net`, `wifi`, `nucleo`, `reboot`…) continuam acessíveis
  ao lado; a shell do SSH continua a pequena. **Limites
  ditos**: não é bash — sem processos Unix nem sinais
  POSIX, sem arrays/heredoc/substituição de processo,
  `trap`/`getopts` não suportados, PiOSFS sem datas
  (`ls -l` sem data), modo/dono não impostos e sem
  ligações simbólicas; linha de 512 B, captura de
  pipe/substituição de 32 KiB por nível, script de 32 KiB.
  Provado no PC sobre PiOSFS v4 real com rede/aplicativos
  simulados (`tools/test_pish.py`). Guia em
  [`docs/PISH.md`](docs/PISH.md).
- **ZIP próprio** (`zip.S`, `zipfile.S`): `zip`/`unzip` na
  pish e Compactar (ZIP)/Extrair aqui no Gerenciador de
  arquivos, com DEFLATE próprio, CRC verificado e nomes
  inseguros recusados. Sem ZIP64, vários discos nem
  encriptação; só *store* e *deflate*. No Gerenciador: ZIP
  até 1 MiB, dados totais até 1 MiB, até 128 entradas.
  Provado nos dois sentidos contra `zipfile`/`zlib` do
  Python, incluindo arquivos hostis (`tools/test_zip.py`).
- **Driver Wi-Fi SDIO/FullMAC completo em assembly
  próprio** (`wifi.S`, integração em `net.S`,
  criptografia em `wifi_wpa.S`): enumeração SDIO por
  placa, upload do **firmware oficial de cada placa**
  (trio `.bin` + `.clm_blob` + `.txt` com nome específico
  do modelo, já incluído na imagem em
  `/Sistema/Firmware/` com as licenças Cypress/Synaptics
  — não é código nosso; origem e hashes em
  `firmware/WIFI.md`), SDPCM/BCDC, **scan** assíncrono
  com nome/ponto de acesso/canal/sinal/segurança,
  associação e TX/RX Ethernet ligados à pilha IP:
  **DHCP ou IP manual** por Wi-Fi e, com IP, e-mail, NTP,
  TLS e SSH sobre Wi-Fi. **Um meio de cada vez** — cabo e
  Wi-Fi não coexistem; o último a ligar ganha, com troca
  de MAC/IP e queda das ligações abertas. **País
  regulatório fixo PT** (Portugal), ainda sem seletor.
  Segurança com os limites ditos: redes abertas e
  WPA2-Personal (handshake do firmware no Pi 3B; do
  sistema, com PMK/PTK/MIC/GTK próprios, nos chips
  43455/43456), rede mista WPA2/WPA3 liga como WPA2, e
  **WPA3-only não é prometido** — a matemática SAE está
  escrita e provada contra vetores, mas o transporte de
  quadros de autenticação do anfitrião que estes
  firmwares pedem (`extsae`) ainda não está
  implementado, por isso a tentativa pode falhar com
  erro dito. WEP, WPA-Enterprise e OWE devolvem erro
  claro. A senha guardada fica **cifrada**
  (ChaCha20-Poly1305, chave derivada da conta da sessão
  com HKDF, nunca em texto simples), logo a rede
  conhecida liga automaticamente **após** o início de
  sessão; cópias da senha e PMK/PTK são apagadas da
  memória ao ligar/desligar/falhar. No **Pi 3 o cartão
  microSD passou para o SDHOST** e o Arasan ficou só
  para o Wi-Fi: os dois coexistem por desenho. Provado
  no PC: driver contra **modelo Python do chip** no
  Unicorn (`tools/test_wifi_driver.py`), criptografia
  contra **vetores oficiais** e referências
  independentes (`tools/test_wifi_wpa.py`), firmware nas
  imagens (`tools/test_wifi_firmware_imagem.py`) e
  SDHOST contra modelo de registos e no QEMU `raspi3b`
  (`tools/test_sdhost.py`). **Nada disto ligou a uma rede
  real**: rádio, firmware real e DHCP por Wi-Fi só a
  placa prova. Guia do usuário e limites por placa
  (Pi 3B só 2,4 GHz; Pi 3B+/4B 43455; Pi 400/CM4 43456;
  CM4 só com módulo wireless; Pi 5 ainda não utilizável)
  em [`docs/WIFI.md`](docs/WIFI.md).
O restante continua das versões anteriores:

- **Servidor SSH-2 completo em assembly próprio**
  (`ssh.S`): desligado por padrão, ativável e com porta
  escolhível em Configurações > SSH (estado real na
  interface: desligado, a aguardar rede, a escutar ou
  cliente ligado). Autenticação **só com usuário e senha**,
  apenas `guard` e administradores — sem login por chave
  do cliente, usuários comuns recusados e senha inicial
  por trocar recusada; máximo de 6 tentativas e um cliente
  de cada vez. Shell interativo com terminal, execução de
  comandos com código de saída, **SFTP v3** e **SCP**
  (moderno sobre SFTP e legado com `-O`), sempre com as
  permissões do PiOSFS da conta ligada. Criptografia:
  troca de chaves `curve25519-sha256`, chave do anfitrião
  `ssh-ed25519` gerada uma vez e guardada protegida em
  `/Sistema/SSH/`, cifra `aes256-gcm@openssh.com` (ou
  `aes128-gcm@openssh.com`), strict key exchange e rekey
  pedido pelo cliente. Envios até 2 MiB por arquivo;
  downloads em fluxo. Provado contra o cliente OpenSSH
  real no PC (`tools/test_ssh_openssh.py`: `guard` e
  administrador entram, comum e senha errada são
  recusados, shell/exec/SFTP/SCP conferem byte a byte) e
  assinatura Ed25519 contra vetores RFC 8032
  (`tools/test_ssh_crypto.py`). Guia em
  [`docs/SSH.md`](docs/SSH.md). É preciso rede com IP
  (cabo ou Wi-Fi, um meio de cada vez); nada disto foi
  testado em hardware real.

- **Cliente TLS 1.3 completo em assembly próprio**
  (`tls.S`, `tls_crypto.S`, `tls_x509.S` e as raízes em
  `tls_roots.inc`): as três suites do TLS 1.3
  (ChaCha20-Poly1305-SHA256, AES-128-GCM-SHA256 e
  AES-256-GCM-SHA384), grupos X25519 e secp256r1 com
  HelloRetryRequest, SNI, ALPN, KeyUpdate, alertas e
  `close_notify`. Primitivas próprias: SHA-256/384/512,
  HMAC/HKDF, AES-GCM, P-256/P-384 (ECDH e ECDSA), RSA
  PKCS#1 v1.5 e PSS (só verificação, 2048–4096 bits) e
  Ed25519. **Verificação X.509 a sério**: parser DER
  defensivo, cadeia até uma das **120 raízes Mozilla**
  embutidas (geradas de `ca-certificates` por
  `tools/make_tls_roots.py`; seleção Mozilla sob MPL-2.0,
  certificados públicos das autoridades), validade com a
  data/hora do sistema, nome do servidor no SAN (wildcard
  de um rótulo), basicConstraints/pathLen, EKU/KU e
  assinaturas — certificado expirado, com nome errado ou
  fora da loja de raízes é recusado com erro claro, nunca
  aceite em silêncio nem refeito em texto simples. Sem
  relógio acertado (NTP) a ligação segura falha fechada:
  sem data não há como verificar validade. Limites
  honestos: **sem revogação (sem OCSP nem CRL)** — um
  certificado revogado mas dentro da validade passa; sem
  CT/SCT; AES por tabela S-box (fuga por cache possível,
  sem instruções AES no Cortex-A53 do Pi 3); entropia do
  Pi 5 fraca (sem endereço de RNG confirmado: jitter e
  estado misturado, assinalado no estado de entropia);
  nada disto foi testado em hardware real. Provado no PC:
  vetores NIST/RFC das primitivas
  (`tools/test_tls_crypto.py`), cadeias boas e más geradas
  com openssl (`tools/test_tls_x509.py`), handshakes contra
  `openssl s_server` local (`tools/test_tls.py`), a
  integração no e-mail e na API `.pia`
  (`tools/test_tls_integracao.py`) e um teste fim-a-fim com
  TLS+X.509+criptografia reais contra `openssl s_server`
  com cadeia raiz→intermédio→folha e negativos de nome,
  validade e confiança (`tools/test_tls_e2e.py`).
- **E-mail seguro e HTTPS na API `.pia`**: envio na porta
  465 é SMTPS (TLS desde o início) e na 587 exige STARTTLS
  antes de autenticação/dados; receber na 993 é IMAPS, na
  143 exige STARTTLS antes do login e na 995 é POP3S —
  se o TLS ou o certificado falharem, a sessão termina com
  erro claro e a senha nunca sai em texto simples. Outras
  portas (25/110/…) continuam em texto simples para
  servidor local/de teste. Sem OAuth2: provedores que o
  exigem precisam de senha de aplicativo quando a oferecem.
  Na API `.pia`, `rede_http_get` aceita `https://` (porta
  443 por padrão, ALPN `http/1.1`, verificação contra o
  nome do servidor) com erros próprios -29 (validade), -30
  (nome), -31 (confiança), -32 (falha TLS) e -33 (data/hora
  por acertar); imagens `https:` no HTML do e-mail usam o
  mesmo caminho. O teto H.264 por placa da v0.9 fica:
  Pi 3 até 1280×720, Pi 4/Pi 5 até 3840×2160.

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
  (320×240). **Teto por placa: Pi 3 até 1280×720 (720p),
  Pi 4 e Pi 5 até 3840×2160 (4K)** — provado bit a bit contra
  o ffmpeg em 1920×1080 e 3840×2160; acima do teto de cada
  placa o erro é claro, sem tentar tocar, e amostras acima de
  4 MB também devolvem erro claro. **480p fluido é a meta no
  Pi 3** (4K no Pi 4/Pi 5 descodifica, sem promessa de
  fluidez),
  mas a taxa de quadros por segundo (fps) real **está por
  provar em hardware** — emulador não mede tempo de placa,
  e nenhuma promessa de fps é feita antes dessa medição.
  Compensação de movimento, transformada/resíduo, deblocking
  e conversão YUV→tela sem escala têm caminhos **NEON** (com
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
- **19 aplicativos de fábrica em pacotes `.pia`**, pré-
  instalados em `/Sistema/Aplicativos/`, escritos em
  assembly, desinstaláveis em Configurações > Aplicativos
  (com confirmação; somem da gaveta e do dock) e
  restauráveis seletivamente a partir da cópia em
  `/Sistema/Recuperação/` («Restaurar aplicativos padrão»,
  só os marcados ou todos). Editor de Texto, Calculadora,
  Campo Minado e 3D são pacotes `.pia` autônomos pela API
  pública; os outros 15 são pacotes reais gerenciados pelo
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
  é CSS moderno completo, sem JavaScript. Com TLS 1.3 nas
  portas seguras (465/587 STARTTLS, 993/143 STARTTLS, 995;
  ver acima) serve servidores reais; portas simples ficam
  para servidor local/de teste.
- **Multi-placa**: detecção da placa no inicialização (device
  tree/MIDR), camada de hardware `hal.S`, GIC-400 para
  Pi 4/Pi 5, firmware por placa e interface/buffers
  preparados até 3840×2160 nas imagens Pi 4/Pi 5 — sem
  prometer 4K fluido no Pi 3, cujo teto prático continua
  1024×768. Pi 4 provado em QEMU `raspi4b`; Pi 5 por provar
  (GENET, xHCI, RP1 e KMS ainda sem driver, com erro
  honesto em vez de travar). Wi-Fi por placa: Arasan
  SDIO no Pi 3 (cartão no SDHOST) e no Pi 4 (cartão no
  EMMC2), SDHCI do BCM2712 escrito no Pi 5 mas ainda não
  utilizável sem SD/vídeo nessa placa.
- **Depuração por USB no Pi 4/5**: console de depuração
  como porta série USB (CDC-ACM) pelo USB-C, sem adaptador
  GPIO, com comandos `usbgadget` e `log`. No Pi 3B/3B+ isso
  é fisicamente impossível nas portas expostas; a
  alternativa real é o registro em memória gravável em
  `depuracao.log` no cartão, mais a série GPIO 14/15 a
  115200. Matriz completa abaixo e em
  [`docs/DEPURACAO-USB.md`](docs/DEPURACAO-USB.md).
- **SSH**: servidor completo acima; a seção SSH das
  Configurações mostra o estado real e aplica ativar,
  desligar e trocar a porta de imediato.
- **Wi-Fi ligado à interface**: seção Wi-Fi com scan
  real, lista com rolagem (sinal e segurança por rede),
  senha com Mostrar/Ocultar, Ligar/Esquecer, IP manual
  avançado e estado real do driver; ícone e menu da
  barra superior com estado ligado/pronto/sem driver.
  Driver, firmware, país PT, um meio de cada vez e
  limites por placa no item do Wi-Fi acima e em
  [`docs/WIFI.md`](docs/WIFI.md).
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
- **Rede**: Ethernet (LAN9514 no Pi 3; GENET do Pi 4 e
  GEM do Pi 5 ainda sem driver) e Wi-Fi (acima), um meio
  de cada vez, com ARP, IPv4, ICMP, DHCP, DNS, TCP e
  configuração manual de IP por meio (IP, máscara,
  gateway, DNS) guardada nas preferências. Bluetooth com
  procura e pareamento nas Configurações, por provar em
  hardware.
- **Calculadora com `%`** (200+10% = 220), Monitor de
  recursos com gráficos por núcleo, galeria de Imagens com
  miniaturas, biblioteca de Vídeo e de Música com fila,
  capas e busca.

## Os 19 aplicativos de fábrica

| App | O que faz |
|---|---|
| Terminal | Shell pish completa (95 comandos, pipes, scripts `.pish`) |
| Navegador | HTML/CSS/JavaScript próprios, HTTP/HTTPS, guias, favoritos, downloads (subconjuntos honestos) |
| Editor de Texto | Texto com acentos UTF-8, fontes selecionáveis, abrir/salvar |
| Calendário | Mensal; sem RTC: base ajustável + tempo decorrido |
| Calculadora | Operações, resto, `%`, erros explícitos |
| Relógio | Analógico/digital, alarme, cronômetro, timer, NTP |
| Campo Minado | 9×9/10 minas, primeira casa segura, bandeiras |
| Monitor de Recursos | Núcleos, memória, tempo ligado, temperatura, SD/USB/rede |
| MIDI | Leitor SMF 0/1 polifônico + piano clicável |
| Imagens | Galeria com miniaturas; BMP/PPM/GIF/PNG/JPEG/SVG/PSD |
| Música | WAV, FLAC, MP3 e **AAC-LC** tocando; fila, capas, busca, seek |
| E-mail | POP3/IMAP/SMTP com TLS 1.3 nas portas seguras (465/587/993/143/995), HTML, anexos, banco único `email.db` |
| Vídeo | Biblioteca e leitor MJPEG em AVI e H.264 (Baseline + subconjunto CAVLC Main/High) em MP4/Annex B, com áudio AAC/MP3 sincronizado (teto 720p no Pi 3, 4K no Pi 4/Pi 5) |
| Planilha | Grade com fórmulas e `SUM`, CSV, fontes selecionáveis |
| Apresentações | Slides `.prs`, navegar/editar, fontes selecionáveis |
| 3D | Cubo rotativo em perspectiva |
| Gerenciador de arquivos | Árvore, breadcrumb, menus, abrir por tipo, instalar `.pia` (protegido) |
| Lixeira | Restaurar ou esvaziar, com confirmação (protegido) |
| Configurações | 14 seções (abaixo); **imutável, nunca desinstala** |

Configurações tem 14 seções: Rede, Wi-Fi, Bluetooth, Som,
Aparência, Data e hora, Armazenamento, Aplicativos,
Fontes, Sobre, Idioma, Usuários, SSH e Navegador. Preferências
persistem no PiOSFS e são restauradas na inicialização;
sem SD ficam os padrões e salvar mostra aviso.

## Estrutura de pastas do sistema

```
/Sistema/
  Configurações/   settings.cfg, usuarios.db, dock.cfg (imutáveis)
  Fontes/          fontes TTF/OTF instaladas pelo usuário
  Aplicativos/     só aplicativos instalados (.pia + .reg)
  Recuperação/     cópia dos 19 aplicativos de fábrica
  Firmware/        firmware Wi-Fi oficial da placa + licenças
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
blocos confirmam o bitmap em etapas (corte entre fases pode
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
roda de rolagem, relógio, rede TCP/DNS/HTTP e HTTPS
(TLS 1.3 com verificação de certificado; erros -29 a -33),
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
| SD | SDHOST (Arasan livre p/ Wi-Fi), por provar em hardware | EMMC2, por provar | sem driver (SDHCI BCM2712 por fazer) |
| USB HID | DWC2 + hub LAN9514, por provar | portas USB-A são xHCI: sem driver | xHCI do RP1: sem driver |
| Ethernet | LAN9514 por USB, por provar | GENET: sem driver | GEM no RP1: sem driver |
| Wi-Fi | Arasan SDIO, CYW43438 (3B, 2,4 GHz) / CYW43455 (3B+), escrito, por provar | Arasan SDIO, CYW43455 (4B) / CYW43456 (400/CM4), escrito, por provar | SDHCI BCM2712 escrito, **não utilizável** sem SD/vídeo |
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
html.S web_css.S js.S browser.S browser_net.S pish.S
terminal.S zip.S zipfile.S media.S mp3.S aac.S h264.S
h264_inter.S h264_deblock.S h264_pslice.S fonts.S
sound.S pia.S crypto.S tls_crypto.S tls_x509.S tls.S
tls_roots.inc ssh.S wifi.S wifi_wpa.S
topbar_state.S topbar_draw.S topbar_menu.S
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
docs/              PIA, PLACAS, WIFI, SSH, NAVEGADOR, PISH,
                   DEPURACAO-USB,
                   PIOSFS-V4-E-USUARIOS e notas técnicas
tools/             ferramentas de PC: mkfs, make_pia, make_sd_image,
                   piosfs4 (modelo v4), geradores e testes test_*.py
README.md          este arquivo
RELEASE-v0.13.md   notas da versão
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
    python3 tools/test_factory_pia.py  # 19 aplicativos de fábrica
    python3 tools/test_session.py      # início de sessão e usuários
    python3 tools/test_users.py        # permissões e pastas ocultas
    python3 tools/test_piosfs_v4.py    # modelo v4 e journaling
    python3 tools/test_mail_html.py    # e-mail HTML e anexos
    python3 tools/test_tls_crypto.py   # primitivas TLS (vetores)
    python3 tools/test_tls_x509.py     # cadeias X.509 vs openssl
    python3 tools/test_tls.py          # TLS 1.3 vs openssl s_server
    python3 tools/test_tls_integracao.py # e-mail seguro + https .pia
    python3 tools/test_tls_e2e.py      # fim-a-fim real vs openssl
    python3 tools/test_fonts.py        # fontes e instalação TTF
    python3 tools/test_usbgadget.py    # depuração USB CDC-ACM
    python3 tools/test_wifi_driver.py  # driver Wi-Fi vs modelo do chip
    python3 tools/test_wifi_wpa.py     # WPA2/WPA3 vs vetores oficiais
    python3 tools/test_wifi_firmware_imagem.py # firmware Wi-Fi nas imagens
    python3 tools/test_sdhost.py       # SDHOST Pi 3 / EMMC2 Pi 4 (modelo)
    python3 tools/test_browser_net.py  # HTTP/HTTPS do Navegador (modelo)
    python3 tools/test_web_css.py      # CSS/cascata (flex/grid fora, dito)
    python3 tools/test_js.py           # interpretador JavaScript
    python3 tools/test_pish.py         # shell pish sobre PiOSFS v4 real
    python3 tools/test_zip.py          # ZIP/DEFLATE vs zipfile/zlib

Há mais testes em `tools/test_*.py` (mídia, arquivos,
`.pia`, rede, Wi-Fi, SSH/criptografia, placas, janela).
QEMU: `qemu-system-aarch64 -M raspi3b -kernel kernel8.img
-serial stdio` (Pi 4: `-M raspi4b -kernel
kernel8-2711.img`). O emulador não prova USB físico, SD
real, Ethernet, Wi-Fi (o chip não é modelado), som no
jack nem tempos reais.

## Imagem de cartão SD

    python3 tools/make_sd_image.py --board pi3|pi4|pi5|all --p1-mb 33 --size-mb 42

Monta a imagem mínima de distribuição de **42 MiB**
(44.040.192 bytes): partição 1 FAT32 de 33 MiB com o
firmware oficial de arranque da placa, `config.txt` e o
kernel dessa placa (`all` junta os três conjuntos e os
três kernels no mesmo cartão; o firmware escolhe pela
seção do `config.txt`); partição 2 de 8 MiB com PiOSFS v4,
os exemplos organizados nas pastas do sistema e, em
`/Sistema/Firmware/`, o trio de firmware Wi-Fi oficial
do modelo com as licenças (`all` junta os trios de todas
as placas). Grave com Raspberry Pi
Imager, balenaEtcher ou `dd` no cartão inteiro. Gravada
num cartão maior (16/32/64/128 GB), a imagem expande-se na
primeira inicialização para o resto do cartão inteiro —
ver a seção do PiOSFS v4 acima.

> **Aviso: gravar a imagem apaga todo o cartão.** Confirme
> o dispositivo antes de gravar — um engano no destino
> apaga o disco errado. Na primeira inicialização, entre com
> `guard` / `1234` e troque a senha quando o sistema pedir.

## Pacotes da versão v0.13

| Pacote | Tamanho | SHA-256 |
|---|---|---|
| `pios-asm-pi3-v0.13-sd.img.xz` | 3.437.300 bytes | `bf46edd77c407b2704ccdb42efc2b790a7d810daef7c5d4f076350adeb3ea68d` |
| `pios-asm-pi4-v0.13-sd.img.xz` | 3.072.312 bytes | `12c3b2793d3a8a459cb60b5e317802c5fd0239e6d2d60fdd7dcf71ace689342b` |
| `pios-asm-pi5-v0.13-sd.img.xz` | 1.760.396 bytes | `3f77fe435f7e64be1a96553d680172e9093b3a836715cdacc749a4fb28858872` |
| `pios-asm-all-v0.13-sd.img.xz` | 3.887.152 bytes | `f62d002b89a494d0e15b5b8168c68cc4f45a7a576f08a7e12326edfff7d704c3` |
| `pios-asm-v0.13.zip` | 24.170.882 bytes | `e4c5b3dba0791bc4e8d91d7b850348bb336717c0b11829f4e512a80e62f3d4a1` |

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
   ping a partir do PC, hora por NTP no Relógio (sem data
   certa o TLS recusa, de propósito) e E-mail contra
   servidor real nas portas seguras 465/993 — certificado
   mau tem de dar erro claro, nunca cair para texto simples.
6. Wi-Fi (Pi 3B/3B+/4B/400/CM4 com wireless; no Pi 5 é
   esperado não utilizável nesta versão): em
   Configurações > Wi-Fi, Atualizar e confirmar que a
   lista real aparece (no Pi 3B só 2,4 GHz); ligar a uma
   rede WPA2 e a uma aberta, confirmar estado, IP por
   DHCP, ping, NTP e que guardar arquivos continua a
   funcionar com o Wi-Fi ligado (no Pi 3 é o teste do
   SDHOST + Arasan ao mesmo tempo); reiniciar, entrar e
   confirmar o auto-ligar após o início de sessão; rede
   mista WPA2/WPA3 deve ligar como WPA2 e WPA3-only deve
   falhar com erro dito, nunca fingir. Registrar o estado
   exato de cada falha — é a primeira prova de rádio.
7. SSH (Pi 3 com LAN ou Wi-Fi; Pi 4 só por Wi-Fi): ativar
   em Configurações > SSH, ligar do PC com
   `ssh guard@<ip>` conferindo a impressão digital da
   chave do anfitrião, confirmar que usuário comum é
   recusado e que `sftp`/`scp` movem um arquivo nos dois
   sentidos.
8. Navegador e pish (com rede e hora certa por NTP):
   abrir uma página HTTPS simples e uma HTTP, confirmar
   cadeado/erro de certificado dito, favoritos/histórico,
   download para Downloads e o aviso de CSS não suportado
   numa página com flex/grid — sem esperar a web moderna.
   No Terminal, `help`, um pipe com redireção, um script
   `.pish`, `zip`/`unzip` de uma pasta e Ctrl+R.
9. Mídia com som: Música tocando MP3 e AAC, MIDI, Vídeo
   MJPEG e H.264 (MP4 e Annex B, 480p) — ouvir se o PWM
   aguenta sem falhas (Pi 3) e medir os fps reais do H.264,
   que só a placa prova.
10. Registrar placa, versão do firmware, fonte de detecção
   e a primeira linha que falhar. Sem esse registro, nada
   passa a «provado».

## Limitações conhecidas (v0.13)

- Nada testado em hardware real; Pi 5 por provar por
  inteiro (sem QEMU, sem driver de vídeo/SD/USB/Ethernet).
- Navegador: **CSS e JavaScript são subconjuntos** — sem
  flex/grid, `float`/`position`, `@media`, pseudo-classes,
  `var()`/`calc()`; sem classes, `async`/`await`, Promises,
  `fetch`, expressões regulares, módulos, `eval` e DOM além
  de `title`/`getElementById`/`textContent`/`innerHTML`.
  Páginas/aplicações web modernas aparecem simplificadas ou
  não funcionam. Rede bloqueante sem «parar» (prazo de
  30 s), só a guia ativa tem documento vivo, página até
  512 KiB, download até 1 MiB, sem HTTP/2/proxy/IPv6
  literal, cookies sem lista de sufixos públicos e cache
  só em memória. Nenhum site real aberto ainda.
- pish sem processos Unix nem sinais POSIX (trabalhos
  cooperativos), sem arrays/heredoc/substituição de
  processo, `trap`/`getopts` não suportados e PiOSFS sem
  datas/modo imposto/ligações simbólicas. ZIP sem ZIP64,
  vários discos nem encriptação.
- PiOSFS v4 ligado: área da partição em GB, journaling com
  recuperação.
  Trocar o cartão por outro com superbloco idêntico sem
  reiniciar não é detectado; garantia do journaling em
  hardware por provar (flush interno do cartão).
- TLS 1.3 é só cliente (sem servidor, sem certificado de
  cliente, sem PSK/0-RTT/retoma de sessão) e **sem
  revogação: sem OCSP nem CRL**, um certificado revogado
  mas dentro da validade passa; sem CT/SCT; AES por tabela
  S-box com fuga por cache possível; entropia do Pi 5
  fraca (jitter/estado, sem RNG de hardware confirmado);
  validade depende da data/hora (NTP). SSH: um cliente e
  um canal de cada vez, envios até 2 MiB por arquivo, sem
  reencaminhamento de portas/X11 e datas SFTP a zero (o
  PiOSFS não guarda datas). Wi-Fi escrito mas **nunca
  ligado a rede real**: WPA3-only não prometido (SAE
  externo do anfitrião por implementar; misto liga como
  WPA2), sem WEP/Enterprise/OWE, sem nome oculto manual,
  sem modo AP, país fixo PT sem seletor, uma rede
  conhecida, um meio de cada vez, SDIO por polling sem
  DMA, débito por medir e Pi 5 ainda não utilizável (sem
  SD/vídeo); SDHOST do Pi 3 por provar em hardware
  (PIO sem DMA, 25 MHz conservadores).
- H.264 é Constrained Baseline (perfil 66) mais o
  subconjunto CAVLC I/P dos perfis Main (77) e High (100)
  — com predição ponderada explícita e listas de escala
  4×4 — em MP4 e Annex B, com teto por placa (Pi 3:
  1280×720; Pi 4/Pi 5: 3840×2160);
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

Ordem prevista (o navegador entrou na v0.13):

1. **Limitações** — corrigir faseadamente as limitações
   conhecidas acima (SAE externo do WPA3, seletor de país,
   revogação OCSP/CRL, subconjuntos de CSS/JavaScript do
   Navegador, proteção de memória, hotplug USB, Bluetooth
   completo, streaming de mídia, PNG Adam7, JPEG
   progressivo…), até sobrar só o teste em hardware real.
2. **Office** — melhoria grande do Editor de texto, da
   Planilha e das Apresentações: grade maior, fórmulas e
   formatação antes de formatos binários `.xlsx`/`.pptx`.
3. **CABAC** — por fim, o CABAC do H.264 (com fatias B e
   transformada 8×8 no mesmo horizonte), fechando os
   perfis Main/High; é a última peça do roadmap.

## Licenças

- **Código do PiOS-ASM**: MIT, Copyright (c) 2026 tiagoclc —
  texto completo em `licences/LICENSE-MIT-PiOS-ASM.txt`.
- **Fontes incluídas**: licenças livres próprias (OFL,
  DejaVu), incluídas em `licences/`.
- **Raízes de confiança Mozilla** (`tls_roots.inc`, 120
  certificados gerados do pacote `ca-certificates` por
  `tools/make_tls_roots.py`): a lista/seleção da Mozilla é
  licenciada sob a Mozilla Public License 2.0 (MPL-2.0),
  https://www.mozilla.org/en-US/MPL/2.0/; os certificados
  em si são dados públicos das autoridades emissoras.
- **Firmware oficial da Raspberry Pi/Broadcom** (arranque):
  redistribuível para uso em Raspberry Pi, com as licenças
  de cada placa em `firmware/pi3/`, `firmware/pi4/` e
  `firmware/pi5/`. Não é código nosso.
- **Firmware Wi-Fi oficial** (Broadcom/Cypress/Synaptics,
  em `/Sistema/Firmware/` na imagem e em `firmware/pi3|pi4|pi5/`):
  binário redistribuível sem modificações, só para uso
  com os chips do respetivo fabricante, com os textos em
  `firmware/LICENCE.cypress-wifi.txt` e
  `firmware/LICENCE.synaptics-wifi.txt`. Não é software
  livre nem MIT. Origem, versões e hashes em
  `firmware/WIFI.md`.

Desenvolvido por tiagoclc.
