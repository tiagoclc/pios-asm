# PiOS-ASM v0.9

Sistema operacional bare-metal 100% assembly AArch64 para
Raspberry Pi 3, 4 e 5, com interface moderna estilo macOS.
Desenvolvido por tiagoclc.

**Nada foi testado em hardware real.** Prova: compilação
limpa das três imagens (`make placas`), Unicorn (assembly
real executado no PC) e QEMU — Pi 3 em `raspi3b`, Pi 4 em
`raspi4b`, Pi 5 por provar (sem máquina QEMU conhecida e
sem hardware). Capturas de todas as interfaces em
`screenshots/`, com a origem no nome do arquivo (QEMU real
ou Unicorn rotulado); nenhuma é foto de hardware. Fps do
H.264 e som no jack não medidos nem ouvidos em placa.

> **Aviso: gravar a imagem SD apaga todo o cartão.**
> Confirme o dispositivo antes de gravar. Na primeira
> inicialização, entre com **`guard` / `1234`** e troque a senha
> quando o sistema pedir.

## O que mudou

### Vídeo H.264 com áudio sincronizado

- **Descodificador H.264 em assembly próprio** (`h264.S`,
  `h264_inter.S`, `h264_deblock.S`, `h264_pslice.S`):
  Constrained Baseline (perfil 66) e o subconjunto CAVLC
  dos perfis Main (77) e High (100) — fatias I e P,
  predição intra e inter com compensação de movimento de
  quarto de pixel, **predição ponderada explícita**
  (`weighted_pred`) em fatias P, **listas de escala 4×4**
  (`scaling_list` no SPS/PPS, com padrões e
  `use_default`), filtro de deblocking e até 4 quadros de
  referência. Toca **MP4** (`.mp4`) e fluxo **Annex B**
  (`.h264`/`.264`) no aplicativo Vídeo, ao lado do MJPEG
  em AVI; exemplos `files-exemplo/video.mp4` e
  `files-exemplo/video.h264` (320×240) vão na imagem SD.
- **Teto de 1280×720 (720p)**; acima disso, erro claro sem
  tentar tocar. **480p fluido é a meta**, mas a taxa de
  quadros real está **por provar em hardware** — emulador
  não mede tempo de placa e nenhuma promessa de fps é
  feita antes dessa medição. Por contagem de instruções no
  Unicorn (`tools/bench_h264.py`), o caminho NEON
  (compensação de movimento, transformada/resíduo,
  deblocking e YUV→ecrã sem escala, com reserva escalar
  para bordas) executa ~4,2× menos instruções que a versão
  escalar em 640×480/854×480 — comparação relativa no
  emulador, **não é fps**, mantendo o resultado bit a bit.
- **Áudio sincronizado no MP4 (AAC-LC ou MP3)**: a faixa de
  áudio é parseada pelas tabelas do contentor e
  descodificada com os descodificadores existentes; o
  áudio é o relógio mestre e o vídeo mostra o quadro cujo
  PTS venceu, descartando quadros atrasados sem perder
  áudio. Pausa, procura (linha do tempo, Início/Fim,
  `,`/`.`), volume (Vol−/Vol+ e `+`/`-`) e mudo (`m`) são
  coerentes nos dois. Sem faixa de áudio, ou com codec
  fora do âmbito (AC-3, HE-AAC…), o vídeo toca **mudo e
  dito** no estado e no painel. O exemplo `video.mp4` já
  traz faixa AAC. **Som no jack por ouvir em hardware
  real.**
- Provado no PC contra o ffmpeg, quadro a quadro **bit a
  bit** (`tools/test_h264.py`, incluindo `weighted_pred` e
  `scaling_list`; sincronia, pausa/procura/volume/mudo e
  streaming com `moov` no fim em
  `tools/test_h264_audio.py`; contentor em
  `tools/test_h264_container.py`).
- Fora do âmbito, com **erro claro** e sem fingir que
  toca: **CABAC**, fatias **B**/SP/SI, entrelaçado,
  transformada **8×8**, FMO/ASO, 4:2:2/4:4:4 e 10 bits —
  os perfis Main/High completos. A captura
  `screenshots/61-unicorn-video-erro-high-cabac.png` mostra
  esse erro.

### O resto da v0.8 continua

18 aplicativos de fábrica em pacotes `.pia` desinstaláveis
e restauráveis (Configurações imutável, nunca desinstala),
usuários com início de sessão (`guard` e administradores
com os mesmos poderes, pasta de cada usuário invisível
para os outros), 10 fontes livres e instalação de fontes
TTF/OTF próprias, e-mail HTML com anexos e banco único,
AAC-LC completo e MP3 completo na Música, multi-placa
Pi 3/4/5 com firmware por placa, depuração por USB
CDC-ACM no Pi 4/5, SSH só preferências (nenhum servidor
escuta), Wi-Fi só interface completa com senha
criptografada (driver depois do TLS), inglês opcional,
barra superior translúcida fixa e PiOSFS v4 ligado ao
kernel com journaling e expansão para o cartão inteiro na
primeira inicialização. Detalhe completo no `README.md`.

## Pacotes e hashes

Imagens SD mínimas de **42 MiB** (44.040.192 bytes: FAT32
de 33 MiB + PiOSFS de 8 MiB) que **expandem para o cartão
inteiro** na primeira inicialização, gravadas em cartão de
16/32/64/128 GB. `all` junta os três conjuntos de firmware
e os três kernels no mesmo cartão.

| Pacote | Tamanho | SHA-256 |
|---|---|---|
| `pios-asm-pi3-v0.9-sd.img.xz` | 2.670.496 bytes | `37d3cb337c7f9ab2a842d1913c2c298bd02e41e92950d21954d5e7d68034a471` |
| `pios-asm-pi4-v0.9-sd.img.xz` | 2.343.888 bytes | `6402fc0125e1de6508568e5233d0c11dce6717da3c197fcdce0165ef9c25548d` |
| `pios-asm-pi5-v0.9-sd.img.xz` | 1.200.324 bytes | `af4b3eb8dc111a9241c61a9735974229c2bde19e371e62c4270fb7e7a1c7c306` |
| `pios-asm-all-v0.9-sd.img.xz` | 2.912.232 bytes | `a46fbb553333af3d097ec7ae136d6c9f3179b94b41ad8b2cca49dd2f3414ca19` |
| `pios-asm-v0.9.zip` | 16.452.146 bytes | `c6a4b0c13d35def5a2cc2d874f98bdb01be798a8fb40c08b56f6ff43f0067083` |

## Limitações (honesto)

Nada testado em hardware real e Pi 5 por provar por
inteiro. H.264 com teto de 720p, sem CABAC, sem fatias B
e sem transformada 8×8; fps reais e som no jack por
provar em hardware (meta: 480p fluido). Áudio
sincronizado só AAC-LC/MP3 em MP4 (AVI e Annex B tocam
mudos, dito), com os tetos de PCM e de amostras descritos
no README. Sem TLS (e-mail/API `.pia` em texto simples,
HTTPS com erro claro), SSH só seção/preferências sem
servidor, Wi-Fi só interface completa sem driver. AAC é
AAC-LC (HE-AAC/SBR/PS fora, com erro claro). Sem preempção
nem proteção de memória completa; Bluetooth por provar em
hardware; Editor/Planilha/Apresentações simples, sem
`.xlsx`/`.pptx` binários. Detalhe e roadmap no README.

## Fila depois da v0.9

**TLS → SSH com senha → driver Wi-Fi → navegador →
limitações → office grande**, nesta ordem: cliente TLS
completo, servidor SSH com autenticação por usuário e
senha do `guard` e dos administradores, driver Wi-Fi
SDIO, navegador sobre HTTPS, correção faseada das
limitações conhecidas e, por fim, a melhoria grande do
Editor, da Planilha e das Apresentações. Main/High
completos (CABAC, fatias B, transformada 8×8) só com nova
decisão.

Desenvolvido por tiagoclc.
