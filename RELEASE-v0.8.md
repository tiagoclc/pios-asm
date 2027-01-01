# PiOS-ASM v0.8

Sistema operacional bare-metal 100% assembly AArch64 para
Raspberry Pi 3, 4 e 5, com interface moderna estilo macOS.
Desenvolvido por tiagoclc.

**Nada foi testado em hardware real.** Prova: compilação
limpa das três imagens (`make placas`), Unicorn (assembly
real executado no PC) e QEMU — Pi 3 em `raspi3b`, Pi 4 em
`raspi4b`, Pi 5 por provar (sem máquina QEMU conhecida e
sem hardware). Capturas de todas as interfaces em
`screenshots/`, com a origem no nome do arquivo (QEMU real
ou Unicorn rotulado); nenhuma é foto de hardware. Som no
jack não ouvido.

> **Aviso: gravar a imagem SD apaga todo o cartão.**
> Confirme o dispositivo antes de gravar. Na primeira
> inicialização, entre com **`guard` / `1234`** e troque a senha
> quando o sistema pedir.

## O que mudou

### Mídia

- **AAC-LC completo** em assembly próprio: ADTS e M4A/MP4,
  mono, estéreo e multicanal com downmix para estéreo,
  todas as taxas de amostragem (7350–96000 Hz), janelas
  longa/curta seno e KBD, Huffman espectral e de fatores de
  escala, PNS, TNS, MS e intensidade, pulse, PCE, DSE/FIL.
  Toca no aplicativo Música ao lado de MP3 completo, FLAC e
  WAV, com fila, capas, busca e seek. Provado contra o
  ffmpeg (`tools/test_aac.py`, RMS ≤ 0,5 LSB). Fora do
  âmbito, com erro claro: HE-AAC/SBR/PS, perfis
  Main/SSR/LTP, CCE e quadros de 960 amostras.
- Biblioteca de Vídeo e de Música com fila, capas e busca;
  galeria de Imagens com miniaturas.

### Aplicativos de fábrica e sistema

- **18 aplicativos de fábrica em pacotes `.pia`** pré-
  instalados em `/Sistema/Aplicativos/`, escritos em
  assembly: Terminal, Editor de Texto, Calendário,
  Calculadora, Relógio, Campo Minado, Monitor de Recursos,
  MIDI, Imagens, Música, E-mail, Vídeo, Planilha,
  Apresentações, 3D, Gerenciador de arquivos, Lixeira e
  Configurações. Desinstaláveis em Configurações >
  Aplicativos, com confirmação, e **restauráveis
  seletivamente** a partir de `/Sistema/Recuperação/`.
  Editor, Calculadora, Campo Minado e 3D são pacotes `.pia`
  autônomos pela API pública; os outros 14 são pacotes
  reais gerenciados pelo sistema (motores internos sem API
  equivalente ou protegidos).
- **Configurações é imutável**: não desinstala nunca, por
  ninguém, e os arquivos dele e os das configurações não
  podem ser apagados, renomeados nem movidos por nenhum
  papel — só o sistema escreve neles ao guardar
  preferências. Gerenciador de arquivos e Lixeira também
  são protegidos contra desinstalação e reparados se
  faltarem.
- **Removidos**: Mensagens (sem WhatsApp), Sobre (virou
  Configurações > Sobre) e Áudio (fundiu-se em Música).
- Até **4 aplicativos `.pia` abertos ao mesmo tempo**, cada
  um em janela do sistema; barra de menus do sistema, menu
  flutuante com botão direito conforme o contexto, botões
  de janela à esquerda e fechar sozinho à direita,
  minimizar para o dock com indicador, Alt+Tab e **roda de
  rolagem do mouse** em todos os aplicativos, também na API
  `.pia`. Nos reprodutores (Música, Vídeo, MIDI) e em
  Imagens os botões são de ícone, sem palavras, com legenda
  ao passar o mouse em texto preto no canto inferior
  direito.
- **Barra superior translúcida fixa**, sempre visível no
  topo, com Bluetooth, Wi-Fi, LAN, volume e relógio; cada
  ícone abre um menu translúcido sobreposto às janelas, e
  as janelas ficam limitadas abaixo dela — nem maximizadas
  a tapam.
- **Calculadora com `%`** (200+10% = 220); Monitor de
  recursos com gráficos por núcleo.
- **Relógio novo**: analógico/digital/ambos, abas Relógio,
  Alarme, Cronômetro e Timer, alarmes com dias da semana e
  soneca, sons de alarme em MP3, timer que dispara com o
  aplicativo fechado, hora por NTP com Ethernet e formato
  12/24 horas em Configurações > Data e hora (não no
  aplicativo Relógio).

### Usuários, pastas e permissões

- **Início de sessão** em tela cheia no inicialização. Conta
  suprema **`guard`** com senha inicial **`1234`**, aviso
  para trocar no primeiro início de sessão e hash SHA-256
  iterado com sal (nunca texto simples).
- Configurações > Usuários cria contas com nome, senha e
  papel: **administrador tem os mesmos poderes do
  `guard`**; usuário comum instala/desinstala os
  aplicativos dele, mas não os de fábrica nem os arquivos
  do sistema.
- **Pasta própria por usuário**
  (`/Usuário/<login>/` com Documentos, Imagens, Músicas,
  Vídeos, Downloads, Aplicativos e Configurações) que **nem
  aparece** para outro usuário comum — invisível em listas,
  busca e seletores. Tudo o que é baixado vai para
  Downloads.
- Estrutura do sistema: `/Sistema/` com Configurações,
  Fontes, Aplicativos (só instalados), Recuperação, Dados,
  Lixeira e Sons.

### Fontes

- **10 fontes livres incluídas** (DejaVu Sans, Carlito,
  Liberation Sans/Serif/Mono, DejaVu Serif, DejaVu Sans
  Mono, Noto Sans, Noto Serif, Lato), selecionáveis no
  Editor, na Planilha, nas Apresentações e como fonte do
  sistema, com negrito/itálico reais ou sintetizados e
  marcados.
- **Instalar fontes TTF/OTF próprias** (contornos `glyf`)
  em Configurações > Fontes, com prévia; duplo clique num
  `.ttf`/`.otf` pergunta antes. OTF/CFF, TTC e WOFF
  devolvem erro claro.

### E-mail

- Leitura de `multipart/alternative` com **HTML
  renderizado** (títulos, negrito/itálico, links, listas,
  tabelas simples, imagens embutidas), editor rico e envio
  `multipart` texto+HTML por SMTP.
- **Anexos a enviar e a receber**, guardados em Downloads.
- **Banco único** da caixa (`email.db`) em vez de arquivos
  soltos. Subconjunto HTML honesto, sem JavaScript nem CSS
  moderno completo. **Sem TLS ainda**: servidores reais
  esperam pela fase TLS.

### Placas, firmware e depuração

- **Multi-placa**: o mesmo código compila `kernel8.img`
  (Pi 3), `kernel8-2711.img` (Pi 4) e `kernel_2712.img`
  (Pi 5), com detecção da placa no inicialização (device
  tree/MIDR), camada de hardware `hal.S`, GIC-400 no
  Pi 4/Pi 5 e interface/buffers preparados até 3840×2160
  nas imagens Pi 4/Pi 5, sem prometer 4K fluido no Pi 3.
- **Firmware por placa** em `firmware/pi3/`, `firmware/pi4/`
  e `firmware/pi5/`, com as licenças de cada uma; imagem SD
  por placa ou cartão multi-placa com
  `tools/make_sd_image.py --board pi3|pi4|pi5|all`.
- **Depuração por USB (CDC-ACM) no Pi 4/Pi 5**: console e
  shell como porta série USB pelo USB-C, sem adaptador
  GPIO, com comandos `usbgadget` e `log`. No Pi 3B/3B+ é
  fisicamente impossível (DWC2 atrás do hub LAN9514);
  fica o registro `depuracao.log` no cartão e a série GPIO
  14/15 a 115200. Implementado e provado em Unicorn/QEMU;
  enumeração real por provar em hardware.
- Pi 4 provado em QEMU `raspi4b`; **Pi 5 por provar**
  (GENET, xHCI, RP1 e KMS ainda sem driver, com erro
  honesto).

### Rede, SSH, Wi-Fi e idioma

- Configuração manual de LAN (IP, máscara, gateway, DNS)
  guardada nas preferências, além de DHCP/DNS/TCP por cabo
  Ethernet. Bluetooth com procura e pareamento nas
  Configurações, por provar em hardware.
- **SSH: só preferências por enquanto** — seção nas
  Configurações com ativar/desativar (desligado por padrão)
  e porta validada, autenticação decidida por usuário e
  senha (`guard` e administradores, sem chave RSA do
  cliente). **Nenhum servidor escuta ainda**; o servidor
  entra depois da fase TLS.
- **Wi-Fi: interface completa, driver depois do TLS** —
  lista de redes com rolagem, pedido de senha, configuração
  manual e senha guardada **criptografada**
  (ChaCha20-Poly1305 com chave HKDF). **Sem driver ainda**:
  o driver SDIO entra na fila depois do TLS, e a interface
  diz isso com verdade.
- Primitivas criptográficas em assembly provadas contra
  vetores públicos (`crypto.S`): ChaCha20-Poly1305, X25519,
  SHA-512, HMAC/HKDF — base para a fase TLS.
- **Inglês opcional**: português do Brasil é o padrão;
  Configurações > Idioma oferece English e a opção muda a
  interface para inglês. Documentação e comentários do
  código ficam em português.

### Sistema de arquivos

- **PiOSFS v4 ligado ao kernel**: área da partição inteira
  em GB conforme o cartão (Gerenciador e Armazenamento
  mostram espaço real; capturas 52/53 com 1,9 GB livres em
  imagem de 2 GiB), entradas 1024..65536 conforme a área
  (2 GB → 8192), nomes até 255 bytes UTF-8, extents
  copy-on-write, dono/modo por entrada.
- **Journaling com recuperação**: escrita transacional com
  diário e CRC; na montagem, confirmado reaplica e rasgado
  descarta. Limites: metadados >62 blocos em lotes (corte
  pode vazar blocos, nunca corrompe); flush interno do
  cartão por provar em hardware.
- **Imagem mínima de distribuição de 42 MiB
  (44.040.192 bytes: FAT32 de 33 MiB + PiOSFS de 8 MiB)
  que expande para o cartão inteiro**: gravada num cartão
  de 16/32/64/128 GB,
  na primeira inicialização o kernel lê o tamanho real do
  cartão, alarga a partição 2 e expande o PiOSFS para o
  resto do cartão, sem mover dados e sem corromper se a
  energia cair a meio (a inicialização seguinte repete).
- Usuários e permissões ligados sobre a v4. **Sem
  compatibilidade com formatos antigos**: só o formato
  atual é lido/escrito, sem conversão.

### Processo de lançamento

- Versão preparada com **vários agentes em paralelo**, cada
  um numa frente, com o coordenador a distribuir as frentes
  sem conflitos de arquivos e a integrar e testar no fim.
- Publicação em **lotes incrementais estáveis** e **limpeza
  de obsoletos** em cada lote: capturas antigas, código
  morto, exemplos substituídos e documentos sem uso são
  apagados; o repositório guarda só o que a versão atual
  usa.

## Pacotes e hashes

| Pacote | Tamanho | SHA-256 |
|---|---|---|
| `pios-asm-pi3-v0.8-sd.img.xz` | 2.530.308 bytes | `90eaf84a46551ef7f374905c3f3d6820d66c4020194190dc4fa223f993dac47b` |
| `pios-asm-pi4-v0.8-sd.img.xz` | 2.204.976 bytes | `f1fdf765f296d5020025dfb2d7c5238688bfe70e8fa6ce4f467553b4bf827160` |
| `pios-asm-pi5-v0.8-sd.img.xz` | 1.057.640 bytes | `bd4a5fba377adc1dbc054fdf7cc35b73554656f1db37e66de7084300d5bf4382` |
| `pios-asm-all-v0.8-sd.img.xz` | 2.768.288 bytes | `43615a03fcd57cae34d72d5f5c8e85f6f74a770c369f01f7e837b391bc6465b5` |
| `pios-asm-v0.8.zip` | 15.441.361 bytes | `58504da7e0eaf093e47fd10689855d5ef239c11e7dc01311a2606be0e2dc0c42` |

## Limitações (honesto)

Nada testado em hardware real e Pi 5 por provar por
inteiro. PiOSFS v4 ligado com journaling; garantia em
hardware por provar.
Sem TLS (e-mail/API `.pia` em texto simples, HTTPS com erro
claro), SSH só seção/preferências sem servidor, Wi-Fi só
interface completa sem driver. H.264/MP4 só metadados; AAC
é AAC-LC (HE-AAC/SBR/PS fora, com erro claro). Sem
preempção nem proteção de memória completa; Bluetooth por
provar em hardware; Editor/Planilha/Apresentações simples,
sem `.xlsx`/`.pptx` binários. Detalhe e roadmap no README.

## Fila depois da v0.8

**H.264 → TLS → SSH com senha → driver Wi-Fi → navegador →
limitações → office grande**, nesta ordem: decodificador
H.264 por software, cliente TLS completo, servidor SSH com
autenticação por usuário e senha do `guard` e dos
administradores, driver Wi-Fi SDIO, navegador sobre HTTPS,
correção faseada das limitações conhecidas e, por fim, a
melhoria grande do Editor, da Planilha e das Apresentações.

Desenvolvido por tiagoclc.
