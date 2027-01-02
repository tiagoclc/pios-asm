# PiOS-ASM v0.13

Sistema operacional bare-metal 100% assembly AArch64 para
Raspberry Pi 3, 4 e 5, com interface moderna estilo macOS.
Desenvolvido por tiagoclc.

**Nada foi testado em hardware real.** Prova: compilação
limpa das três imagens (`make placas`), Unicorn (assembly
real executado no PC) contra modelos e vetores de
referência, QEMU — Pi 3 em `raspi3b`, Pi 4 em `raspi4b`,
Pi 5 por provar (sem máquina QEMU conhecida e sem
hardware) — e verificação do conteúdo das imagens SD.
O QEMU não modela o chip Wi-Fi nem a rede do navegador:
scan/associação/DHCP por Wi-Fi e HTTP/HTTPS do Navegador
estão provados em modelo no PC, não num rádio nem contra
sites reais. Capturas de todas as interfaces em
`screenshots/`, com a origem no nome do arquivo (QEMU real
ou Unicorn rotulado; páginas e redes injetadas no Unicorn
estão rotuladas no nome e na tela); nenhuma é foto de
hardware.

> **Aviso: gravar a imagem SD apaga todo o cartão.**
> Confirme o dispositivo antes de gravar. Na primeira
> inicialização, entre com **`guard` / `1234`** e troque a
> senha quando o sistema pedir.

## O que mudou

### Navegador web próprio (19.º aplicativo de fábrica)

- **Motor completo em assembly próprio**: HTML com layout,
  ligações, imagens, tabelas e formulários básicos
  (`html.S`), CSS com cascata real — seletores de etiqueta,
  classe, `id`, compostos, descendente/filho,
  especificidade, ordem, `!important` e herança
  (`web_css.S`) —, interpretador JavaScript (`js.S`) e rede
  HTTP/1.1 + HTTPS/TLS 1.3 com verificação X.509
  (`browser_net.S`), tudo atrás da interface do Navegador
  (`browser.S`). Guias (até 8), voltar/avançar/recarregar,
  endereço com cadeado, página inicial, favoritos (64),
  histórico (128), localizar, zoom de texto, downloads para
  Downloads (até 1 MiB), cookies persistentes por usuário,
  cache em memória com revalidação, modo privado e
  preferências em Configurações > Navegador (página inicial,
  motor de pesquisa DuckDuckGo/Bing/Google, JavaScript e
  imagens ligáveis/desligáveis). Arquivos `.html`/`.htm`
  abrem no Navegador a partir do Gerenciador de arquivos.
  Certificado inválido é recusado com erro claro, nunca
  aceite nem refeito em HTTP. Guia em
  [`docs/NAVEGADOR.md`](docs/NAVEGADOR.md).
- **Limites ditos, sem fingir a web moderna**: CSS é um
  subconjunto — **sem flex nem grid** (caem para bloco, com
  aviso), sem `float`/`position`, animações, `@media` (as
  regras dentro dele não se aplicam), pseudo-classes,
  `var()`/`calc()` nem `font-family`. JavaScript é um
  subconjunto — sem classes, `async`/`await`, Promises,
  `fetch`, expressões regulares, módulos nem `eval`, e o
  DOM é mínimo (`document.title`,
  `getElementById`/`textContent`/`innerHTML`, `setTimeout`,
  `console.log`); aplicações web modernas, em geral, não
  funcionam. HTML sem `rowspan`, sem vídeo/`iframe`/`canvas`
  na página e com imagens em bloco; formulários `multipart`
  e envio de arquivos recusados com aviso. Rede bloqueante
  (a interface congela até ao prazo de 30 s, sem «parar» a
  meio), só a guia ativa tem documento vivo, página até
  512 KiB, sem HTTP/2 nem proxy. Provado no PC contra
  respostas forjadas e páginas de teste
  (`tools/test_browser_net.py`, `tools/test_web_css.py`,
  `tools/test_js.py`); **nenhum site real foi aberto**.

### pish: shell própria no Terminal e na consola série

- O Terminal deixou de ser uma janela informativa: roda a
  **pish** (`pish.S`, interface em `terminal.S`), shell com
  sintaxe tipo bash sobre o PiOSFS v4 real — listas
  `;`/`&&`/`||`/`&`, pipes e redireções, variáveis e
  expansões `${...}`, aritmética `$((...))`, substituição
  de comando, curingas, `if`/`for`/`while`/`case`, funções,
  `test`/`[ ]`/`[[ ]]`, scripts `.pish`, histórico com
  Ctrl+R, completar com Tab e edição de linha completa.
  **95 comandos internos**: arquivos (`ls`, `cat`, `cp`,
  `mv`, `rm`, `find`, `df`…), texto (`grep`, `wc`, `head`,
  `sort`, `cut`, `tr`…), sistema (`date`, `uptime`, `free`,
  `ps`, `open`, `apps`), rede (`ping`, `ifconfig`, `ip`) e
  trabalhos cooperativos (`jobs`, `fg`, `bg`, `kill`,
  `wait`). A mesma shell roda na consola série, ao lado dos
  comandos de diagnóstico de sempre (`gui`, `net`, `wifi`,
  `nucleo`, `reboot`…). Guia em
  [`docs/PISH.md`](docs/PISH.md).
- **Limites ditos**: não é bash — sem processos Unix nem
  sinais POSIX (trabalhos em fundo são cooperativos), sem
  arrays, heredoc nem substituição de processo, `trap` e
  `getopts` não suportados; PiOSFS sem datas (`ls -l` sem
  data, `touch` não atualiza hora), modo/dono gravados mas
  não impostos, sem ligações simbólicas. Tetos: linha de
  512 B, captura de pipe/substituição de 32 KiB por nível,
  script de 32 KiB. A shell do SSH continua a ser a pequena
  de sempre. Provado no PC sobre PiOSFS v4 real com rede e
  aplicativos simulados (`tools/test_pish.py`).

### ZIP no Gerenciador e na pish

Motor ZIP/DEFLATE próprio (`zip.S`, integração em
`zipfile.S`): `zip`/`unzip` na pish e Compactar (ZIP) /
Extrair aqui no menu do Gerenciador de arquivos, com CRC
verificado e nomes inseguros (`../`, absolutos) recusados.
Sem ZIP64, vários discos nem encriptação; só métodos
*store* e *deflate*. No Gerenciador: ZIP até 1 MiB, dados
totais até 1 MiB e até 128 entradas. Provado nos dois
sentidos contra o `zipfile`/`zlib` do Python, incluindo
arquivos hostis (`tools/test_zip.py`).

### O resto da v0.12 continua

Driver Wi-Fi SDIO/FullMAC com firmware oficial por placa
(redes abertas e WPA2; mista WPA2/WPA3 liga como WPA2;
**WPA3-only não prometido** — SAE externo do anfitrião por
implementar; país fixo PT; um meio de cada vez; SDHOST no
Pi 3), servidor SSH-2 completo, cliente TLS 1.3 com
verificação X.509 contra 120 raízes Mozilla (e-mail seguro
e HTTPS), H.264 (Constrained Baseline e subconjunto CAVLC
I/P de Main/High, áudio AAC/MP3 sincronizado; teto 720p no
Pi 3, 4K no Pi 4/Pi 5), AAC-LC e MP3 completos, usuários
com início de sessão (`guard` e administradores com os
mesmos poderes, pasta de cada usuário invisível para os
outros), 10 fontes livres e instalação de fontes próprias,
e-mail HTML com anexos, multi-placa Pi 3/4/5, depuração
por USB CDC-ACM no Pi 4/5, inglês opcional, barra superior
translúcida fixa e PiOSFS v4 com journaling e expansão
para o cartão inteiro. Agora são **19 aplicativos de
fábrica** em pacotes `.pia` desinstaláveis e restauráveis
(Configurações imutável, nunca desinstala). Detalhe
completo no `README.md`.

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
| `pios-asm-pi3-v0.13-sd.img.xz` | 3.437.300 bytes | `bf46edd77c407b2704ccdb42efc2b790a7d810daef7c5d4f076350adeb3ea68d` |
| `pios-asm-pi4-v0.13-sd.img.xz` | 3.072.312 bytes | `12c3b2793d3a8a459cb60b5e317802c5fd0239e6d2d60fdd7dcf71ace689342b` |
| `pios-asm-pi5-v0.13-sd.img.xz` | 1.760.396 bytes | `3f77fe435f7e64be1a96553d680172e9093b3a836715cdacc749a4fb28858872` |
| `pios-asm-all-v0.13-sd.img.xz` | 3.887.152 bytes | `f62d002b89a494d0e15b5b8168c68cc4f45a7a576f08a7e12326edfff7d704c3` |
| `pios-asm-v0.13.zip` | 24.170.882 bytes | `e4c5b3dba0791bc4e8d91d7b850348bb336717c0b11829f4e512a80e62f3d4a1` |

## Limitações (honesto)

Nada testado em hardware real e Pi 5 por provar por
inteiro (sem vídeo/SD/USB/Ethernet; o Wi-Fi do Pi 5 está
escrito mas bloqueado por essas faltas). Navegador:
**CSS e JavaScript são subconjuntos** — sem flex/grid,
`@media`, classes, `async`, `fetch` nem DOM moderno;
páginas e aplicações web modernas aparecem simplificadas
ou não funcionam; rede bloqueante sem «parar», página até
512 KiB, download até 1 MiB, sem HTTP/2/proxy e nenhum
site real aberto ainda. pish sem processos Unix/sinais
POSIX, arrays, heredoc nem datas do PiOSFS. Wi-Fi:
**WPA3-only não prometido** (SAE externo por implementar;
misto liga como WPA2), sem WEP/Enterprise/OWE, nome oculto
manual, modo AP nem seletor de país (PT fixo), uma rede
conhecida, um meio de cada vez, SDIO por polling sem DMA
e débito por medir. SSH: **um cliente e um canal de cada
vez**, **envios SFTP/SCP até 2 MiB por arquivo**, **sem
reencaminhamento de portas ou X11**, **datas SFTP a zero**
e sem ligações simbólicas. TLS é só cliente e **sem
revogação: sem OCSP nem CRL**; sem CT/SCT; AES por tabela
S-box com fuga por cache possível; **entropia do Pi 5
fraca**; validade depende da data/hora (NTP). H.264 sem
CABAC, fatias B nem transformada 8×8; fps reais e som no
jack por provar em hardware (meta: 480p fluido no Pi 3).
AAC é AAC-LC (HE-AAC/SBR/PS fora, com erro claro). Sem
preempção nem proteção de memória completa; Bluetooth por
provar em hardware; Editor/Planilha/Apresentações
simples, sem `.xlsx`/`.pptx` binários. Detalhe e roadmap
no README.

## Fila depois da v0.13

**Limitações → office grande → CABAC**, nesta ordem:
correção faseada das limitações conhecidas (incluindo
revogação OCSP/CRL, o SAE externo do WPA3 e os
subconjuntos de CSS/JavaScript do Navegador), a melhoria
grande do Editor, da Planilha e das Apresentações e, por
fim, o CABAC do H.264 como última peça do roadmap.

Desenvolvido por tiagoclc.
