# Plano H.264 — descodificador baseline em assembly

Plano por partes para a fase seguinte da fila (depois do AAC), antes do
TLS e do navegador. Descodificador H.264/AVC **por software, em
assembly AArch64 próprio**, sem GPU/VCHIQ.

**Estado final (v0.9): as fases 1–7 estão fechadas** — Constrained
Baseline (66) e o subconjunto CAVLC I/P dos perfis Main (77) e
High (100), com predição ponderada explícita (`weighted_pred`),
listas de escala 4×4 (`scaling_list`), NEON no caminho quente e
áudio AAC/MP3 sincronizado no MP4, provado quadro a quadro bit a
bit contra o ffmpeg (`tools/test_h264.py`,
`tools/test_h264_audio.py`). Teto de 1280×720; CABAC, fatias
B/SP/SI, entrelaçado e transformada 8×8 devolvem erro claro.
Fps e som no jack continuam por provar em hardware real. O resto
deste documento é o plano tal como foi executado.

**Teto por placa (depois da v0.9):** o teto de 1280×720 fica só
no Pi 3. No Pi 4 e no Pi 5 o descodificador aceita até
**3840×2160** — buffers por macrobloco e DPB (quadro atual + até
4 referências, ≈62 MB a 4K) dimensionados por placa em tempo de
compilação; o BSS do kernel Pi 4/Pi 5 fica abaixo do limite de
256 MB. Provado bit a bit contra o ffmpeg no Unicorn
(`tools/test_h264.py --fase 6 --placa 4|5`): 1920×1080 I/P e
3840×2160 I/P com `ref=4`; acima do teto de cada placa, erro
claro sem quadros. Fluidez/fps continuam por provar em hardware
real — descodificar 4K não é prometer 4K fluido, e amostras
(AU) acima de 4 MB devolvem erro claro. O resto do documento
mantém o registo da v0.9.

Estado de partida (v0.7/v0.8): o MP4 só tem parser de caixas e
metadados (`md_mp4_parse` em `media.S`: duração, faixas, codec,
dimensões); o aplicativo Vídeo toca MJPEG em AVI e mostra metadados
do MP4 sem fingir reprodução. O H.264 entra como módulo novo
(`h264.S`, a criar) ligado ao aplicativo Vídeo, com o mesmo padrão
de prova do MP3/AAC: assembly real executado no Unicorn e comparado
contra o ffmpeg.

## 1. Âmbito: Constrained Baseline primeiro

Alvo inicial: **Constrained Baseline Profile** (`profile_idc=66`,
`constraint_set1_flag=1`), que é o subconjunto que a maioria dos
codificadores gera para compatibilidade máxima (webcams, gravadores,
vídeos antigos de telemóvel, streams simples):

- CAVLC apenas — **sem CABAC** (CABAC é Main/High; fica para fase
  posterior, se valer a pena).
- Fatias I e P apenas — **sem fatias B** (sem reordenação de
  apresentação: ordem de descodificação = ordem de exibição).
- Sem FMO/ASO, sem fatias redundantes, sem `redundant_pic_cnt`.
- 4:2:0, 8 bits por amostra, progressivo
  (`frame_mbs_only_flag=1`); sem MBAFF/campos entrelaçados.
- Sem transformada 8×8, sem matrizes de quantização personalizadas
  obrigatórias na primeira fase (ver §6, fase 3: `scaling_list`
  presente no SPS/PPS deve ser aceite ou recusado com erro claro,
  nunca descodificado mal em silêncio).
- Níveis até 4.0 no papel, mas com teto prático de desempenho:
  **480p fluido é a meta, 720p é o limite plausível, 1080p não se
  promete** no Cortex-A53 do Pi 3 a 1,2 GHz em software puro.

Fora do âmbito desta fase (dito com verdade no README/release):
Main/High Profile, CABAC, fatias B, 4:2:2/4:4:4, 10 bits,
entrelaçado, SVC/MVC, e qualquer aceleração por GPU.

Tudo o que estiver fora do âmbito devolve **erro claro** ao abrir
(ex.: «H.264 High Profile/CABAC ainda não suportado»), nunca imagem
errada nem crash. Entrada malformada idem: limites verificados em
cada leitura, sem leitura fora dos buffers.

## 2. Contentores de entrada

Duas vias, reutilizando o parser de caixas MP4 que já existe:

1. **MP4/MOV (`.mp4`)**: faixa `avc1` com `avcC` (SPS/PPS embutidos,
   `lengthSizeMinusOne` de 1, 2 ou 4 bytes — o comum é 4). É preciso
   acrescentar ao parser atual a leitura das tabelas de amostras:
   `stsz` (tamanhos), `stco`/`co64` (offsets dos chunks), `stsc`
   (amostras por chunk), `stts` (duração de cada amostra → fps e
   relógio), `stss` (amostras-chave, para seek) e `ctts` (deve ser
   zero/sem B; se não for, erro claro nesta fase). Cada amostra é um
   conjunto de NALs com prefixo de comprimento.
2. **Annex B (`.h264`/`.264`)**: fluxo elementar com códigos de
   início `00 00 01` / `00 00 00 01`, SPS/PPS no próprio fluxo.
   Útil para testes e para gravações de câmaras.

Leitura **em fluxo a partir do PiOSFS**, amostra a amostra — não
carregar o arquivo inteiro para memória (limite atual de mídia de
2 MB por arquivo tem de cair para vídeo; ver §7). Seek: saltar para
a amostra-chave anterior (`stss`) e descodificar até ao ponto
pedido.

Áudio do MP4 (AAC/MP3) sincronizado fica para a fase de integração
(§6, fase 7): primeiro vídeo mudo correto, depois relógio comum
áudio/vídeo com o descodificador AAC da v0.8.

## 3. Peças do descodificador

Ordem de construção, da base para cima. Cada peça nasce com teste
próprio (§5) antes de a seguinte depender dela.

### 3.1 Leitor de bits e RBSP

- Leitor de bits MSB-first sobre buffer com fim verificado:
  `u(n)`, `ue(v)` e `se(v)` (Exp-Golomb), `te(v)`, alinhamento
  `rbsp_trailing_bits`.
- Remoção de bytes de emulação: `00 00 03` → `00 00` ao passar de
  EBSP para RBSP, em todos os NALs.
- Cabeçalho NAL: `forbidden_zero_bit`, `nal_ref_idc`,
  `nal_unit_type` (1 = fatia não-IDR, 5 = IDR, 6 = SEI, 7 = SPS,
  8 = PPS, 9 = AUD; restantes ignorados com segurança).

### 3.2 SPS e PPS

- SPS: perfil/nível, `seq_parameter_set_id`, `log2_max_frame_num`,
  `pic_order_cnt_type` (0 e 2 no baseline; tipo 1 aceitar só se
  aparecer nos testes — decidir com dados), `max_num_ref_frames`,
  dimensões em macroblocos, `frame_mbs_only_flag`,
  `direct_8x8_inference_flag`, recorte (`frame_cropping`) para
  larguras/alturas não múltiplas de 16, VUI opcional (timing →
  fps; `video_signal_type` → matriz de cor BT.601/709).
- PPS: `entropy_coding_mode_flag` tem de ser 0 (CAVLC; 1 = erro
  claro), `num_slice_groups` tem de ser 1, referências por omissão,
  `weighted_pred_flag`/`weighted_bipred_idc`, QP inicial,
  `deblocking_filter_control_present_flag`,
  `constrained_intra_pred_flag`, `redundant_pic_cnt_present_flag`
  tem de ser 0.
- Guardar até 32 SPS e 256 PPS por id, como a norma permite, ou um
  teto menor documentado com erro claro ao exceder.

### 3.3 Cabeçalho de fatia

- `first_mb_in_slice`, `slice_type` (I/P, variantes 5/7 «todos»),
  PPS id, `frame_num`, IDR (`idr_pic_id`), POC, marcação de
  referência de curto/longo prazo (`dec_ref_pic_marking`, MMCO),
  `slice_qp_delta`, parâmetros de deblocking por fatia
  (`disable_deblocking_filter_idc`, offsets alfa/beta),
  modificação da lista de referências (`ref_pic_list_modification`).
- Várias fatias por imagem: montar macroblocos por endereço, não
  assumir fatia única — codificadores com `-slices` e câmaras reais
  geram várias.

### 3.4 CAVLC e resíduo

- Tabelas `coeff_token` (4 tabelas conforme `nC`), `total_zeros`,
  `run_before`, prefixos/sufixos de nível com `suffixLength`
  adaptativo — tabelas geradas por script em `tools/`
  (`make_h264_tables.py`, no padrão de `make_mp3_tables.py` /
  `make_aac_tables.py`), nunca escritas à mão.
- `coded_block_pattern` (luma/chroma), `mb_qp_delta`,
  coeficientes DC de chroma (Hadamard 2×2) e AC.
- Requantização (tabelas de escala por QP 0–51, `levelScale`) e
  transformada inversa inteira 4×4 (a da norma, exata), com
  arredondamento e clip 0–255.

### 3.5 Predição intra

- Luma 16×16: 4 modos (vertical, horizontal, DC, plano).
- Luma 4×4: 9 modos (vertical, horizontal, DC, diagonais,
  verticais/horizontais esquerda/direita), com predição do modo
  mais provável a partir dos vizinhos e `prev_intra4x4_pred_mode`.
- Chroma 8×8: 4 modos (DC, horizontal, vertical, plano).
- Disponibilidade de vizinhos por macrobloco/fatia
  (`constrained_intra_pred_flag` respeitado), amostras de fronteira
  substituídas conforme a norma quando o vizinho não existe.

### 3.6 Predição inter (fatias P)

- Tipos de macrobloco P: 16×16, 16×8, 8×16, 8×8 com sub-partições
  8×8/8×4/4×8/4×4, P_Skip e P_8x8ref0.
- Vetores de movimento: predição por mediana dos vizinhos (com as
  regras especiais de 16×8/8×16), `mvd` em Exp-Golomb, índice de
  referência por partição.
- Compensação de movimento luma a **quarto de pixel**: filtro de
  6 taps para meios-pixels, média com arredondamento para quartos.
- Chroma a **oitavo de pixel**: interpolação bilinear.
- Vetores fora da imagem: amostras de borda replicadas (clamp),
  como a norma manda.
- Predição ponderada explícita (`weighted_pred_flag`): fase própria
  (§6, fase 5) — até lá, PPS com ponderação ativa devolve erro
  claro em vez de imagem errada.

### 3.7 Deblocking

- Filtro de desbloqueio dentro do ciclo (as amostras filtradas são
  as que servem de referência — não é pós-processamento opcional).
- Força de fronteira (BS 0–4) por aresta luma/chroma conforme
  intra/inter, coeficientes, referências e vetores.
- Tabelas `alpha`/`beta`/`tc0` por QP com offsets de fatia;
  filtragem forte (BS=4) e normal, nos dois sentidos (vertical e
  horizontal), respeitando `disable_deblocking_filter_idc`.

### 3.8 DPB e saída

- Buffer de imagens descodificadas: referências de curto e longo
  prazo, janela deslizante (`max_num_ref_frames`), marcação MMCO,
  IDR limpa referências. Teto de memória documentado (§4): se o
  fluxo pedir mais referências do que o teto, erro claro.
- Saída YUV 4:2:0 planar; conversão para o framebuffer com matriz
  BT.601 ou BT.709 (do VUI; omissão 601 para SD, 709 para HD),
  gama limitada/completa (`video_full_range_flag`), escala
  bilinear para a janela (reutilizar a do plano de fundo/imagens).
- Relógio de apresentação a partir de `stts`/fps do VUI; frames
  atrasados são descartados, nunca acumulados sem limite.

## 4. Memória e desempenho (Pi 3)

Orçamento por frame 720p (1280×720, macroblocos 80×45):

- YUV 4:2:0: ~1,4 MB por imagem. DPB com imagem atual + até
  4 referências ≈ 7 MB. Para 480p (854×480): ~0,6 MB por imagem.
- Buffers de trabalho: resíduo/coeficientes por macrobloco (pequeno),
  tabelas CAVLC geradas (dezenas de KB), buffer de amostra do MP4
  (maior amostra, com teto e erro claro).
- Sem alocação dinâmica no caminho quente: arenas fixas dimensionadas
  no arranque do descodificador a partir do SPS, libertadas ao fechar.

Desempenho: o caminho quente é compensação de movimento +
transformada + deblocking + conversão YUV→ecrã. A primeira versão
foi escalar e correta; a fase 6 (§6) otimizou as quatro peças com
**NEON** (o A53 tem NEON; o assembly usa-o sem sair do «100%
assembly»), mantendo os caminhos escalares como reserva para
bordas, tamanhos genéricos e casos fora das condições rápidas
(ex.: YUV com escala ou dimensões ímpares, blocos encostados à
borda da referência). O resultado continua **bit a bit** igual ao
ffmpeg na matriz da fase 5.

Números da fase 6, medidos com `tools/bench_h264.py` (contagem de
instruções executadas no Unicorn, mesmos fluxos e mesmos blocos
antes/depois; «antes» é a versão escalar já com predição ponderada
e `scaling_list`):

| Peça | Antes | Depois | Razão |
|---|---:|---:|---:|
| Compensação de movimento luma 16×16 (média das 16 frações) | 111 472 instr/bloco | 3 726 | ~30× menos |
| Compensação de movimento chroma 8×8 (média das 16 frações) | 7 472 instr/bloco | 455 | ~16× menos |
| Predição ponderada 16×16 | 5 008 instr/bloco | 448 | ~11× menos |
| IDCT + requantização + soma 4×4 | 1 109 instr/bloco | 156 | ~7× menos |
| Desvarrer zigzag 4×4 | 118 instr/bloco | 17 | ~7× menos |
| Deblocking 640×480 (BS2 inter / BS4-3 intra / BS0 skip) | 16,6 / 16,3 / 6,3 Minstr/quadro | 8,1 / 7,2 / 2,9 | ~2,1–2,3× menos |
| YUV→ecrã sem escala 640×480 | 79,5 Minstr/quadro | 7,2 | ~11× menos |
| YUV→ecrã sem escala 854×480 | 106,1 Minstr/quadro | 9,7 | ~11× menos |
| Fluxo completo 640×480 (30 quadros, GOP P) | 1 939 Minstr | 460 Minstr (15,3/quadro) | ~4,2× menos |
| Fluxo completo 854×480 (15 quadros, GOP P) | 1 365 Minstr | 322 Minstr (21,5/quadro) | ~4,2× menos |

Depois da fase 6, o custo restante reparte-se sobretudo por
deblocking (~27%), núcleo de bits/cabeçalhos (~20%), predição
intra (~15%), CAVLC (~13%) e resíduo/IDCT (~10%); a compensação
de movimento, que era ~61% do total escalar, fica em ~6%.

Estes números são **comparação relativa de instruções no
emulador, não fps nem tempo de placa**: o Unicorn não modela
cache, largura de memória nem o relógio do Cortex-A53, e uma
instrução NEON não custa o mesmo que uma escalar no Pi real.
Meta honesta continua a ser 480p fluido, com teto de
descodificação de 720p e sem promessa de 1080p; a taxa de
quadros real só a medição em hardware a prova, e até lá nenhuma
promessa de fps é feita.

## 5. Testes contra o ffmpeg

Padrão da casa (`tools/test_h264.py`, novo): compilar `h264.S` com
stubs mínimos, executar o assembly no Unicorn, gerar os fluxos de
referência com o ffmpeg e comparar **frame a frame**.

Diferença importante para o áudio: a descodificação H.264 é inteira
e determinística — um descodificador correto produz **YUV bit a bit
igual** ao do ffmpeg. Tolerância zero: hash (ex.: MD5) de cada frame
YUV420p tem de bater certo. Qualquer diferença é bug nosso, não
«diferença de implementação». (Exceção: ocultação de erros em fluxos
corrompidos, que não se testa por igualdade — testa-se por não
crashar.)

Geração dos fluxos de teste (ffmpeg com libx264, baseline de verdade):

```sh
ffmpeg -f lavfi -i testsrc2=size=640x480:rate=30:duration=2 \
  -c:v libx264 -profile:v baseline -level 3.0 \
  -x264-params cabac=0:bframes=0:ref=2 -pix_fmt yuv420p teste.mp4
ffmpeg -i teste.mp4 -f framemd5 -   # referência frame a frame
```

Matriz mínima de casos, um por comportamento:

- Intra puro (`-g 1`, só IDR) e GOP longo com P; P_Skip dominante
  (imagem parada) e movimento rápido (testsrc2, gradientes).
- Resoluções: 176×144, 320×240, 640×480, 854×480, 1280×720;
  dimensões com recorte (ex.: 640×360, 426×240).
- QP baixo/alto (`-qp 18` / `-qp 40`), CAVLC com muitos coeficientes
  e quase vazios.
- Várias fatias (`-slices 4`), vários SPS/PPS, AUD/SEI presentes,
  Annex B e MP4 do mesmo fluxo (resultado tem de ser idêntico).
- Referências múltiplas (`ref=4`), vetores de movimento grandes,
  deblocking desligado/ajustado (`-x264-params deblock=...` e
  `no-deblock=1`) para isolar o filtro.
- `weighted_pred` ligado (quando a fase 5 chegar; antes, teste de
  erro claro).
- Fluxos inválidos: truncados, NALs corrompidos, SPS de High
  Profile/CABAC, dimensões absurdas — erro claro, sem crash, sem
  escrita fora dos buffers (fuzz curto com mutações aleatórias dos
  fluxos válidos, no padrão dos outros testes).

Cada fase de §6 fecha com os seus casos verdes; a fase só está
«feita» com a matriz inteira a passar, não com um vídeo de exemplo.

## 6. Fases de construção

Cada fase é entregável e honesta por si: o que não estiver feito
aparece como erro claro no aplicativo Vídeo, nunca como reprodução
fingida.

1. **Bits, NAL, SPS/PPS, fatia intra.** Leitor de bits, RBSP,
   cabeçalhos, CAVLC, resíduo, transformada inversa, predição
   intra completa, sem deblocking ainda (fluxos `no-deblock`).
   Prova: frames IDR bit a bit iguais ao ffmpeg.
2. **Deblocking.** Filtro completo dentro do ciclo. Prova: os
   mesmos fluxos com deblocking ligado, bit a bit.
3. **Fatias P.** DPB, listas de referência, MMCO básico (janela
   deslizante), compensação de movimento luma/chroma, P_Skip.
   `scaling_list` e `weighted_pred` ainda com erro claro. Prova:
   GOPs completos 480p bit a bit.
4. **Contentor e aplicativo.** Tabelas de amostras MP4, Annex B,
   leitura em fluxo do PiOSFS, seek por amostra-chave, conversão
   YUV→ecrã com escala, integração no aplicativo Vídeo (biblioteca,
   progresso, anterior/próxima já existentes). Exemplo `.mp4`
   baseline na imagem SD, gerado por nós. Capturas QEMU/Unicorn
   rotuladas como sempre.
5. **Completar o baseline.** Predição ponderada, `scaling_list`,
   POC tipo 1 se os testes o pedirem, várias fatias com ordens
   variadas, recuperação de erros sem crash. Prova: matriz §5
   inteira + fuzz.
6. **Desempenho.** NEON na compensação de movimento (inclui
   predição ponderada), transformada/resíduo, deblocking e
   conversão YUV→ecrã sem escala, com reserva escalar para bordas
   e casos genéricos. Medição relativa por contagem de instruções
   no Unicorn em §4 (`tools/bench_h264.py`): fluxo 640×480/854×480
   com ~4,2× menos instruções que a versão escalar, bit a bit
   mantido. Fps real continua por provar em hardware; sem
   prometer 1080p.
7. **Áudio sincronizado.** AAC/MP3 do mesmo MP4 com relógio comum,
   pausa/seek coerentes entre áudio e vídeo.

Depois do baseline, e só com nova decisão: Main Profile (CABAC +
fatias B) e High Profile (transformada 8×8) são outro projeto do
mesmo tamanho — ficam registados como fase futura, não como promessa
desta.

## 7. Dependências e riscos

- **Limite de mídia de 2 MB / leitura inteira para memória**: vídeo
  exige leitura em fluxo do PiOSFS (amostra a amostra). Se a v0.8
  já tiver resolvido o streaming, reutiliza; se não, é pré-requisito
  da fase 4.
- **PiOSFS**: arquivos de vídeo são grandes; o teto de tamanho
  gerido/entradas da v0.8 condiciona o que cabe no cartão — o plano
  não assume mais do que a v0.8 entregar.
- **Sem interrupções/escalonador maduros** (em ataque na v0.8):
  descodificar e apresentar têm de caber no ciclo da GUI sem
  bloquear rato/teclado; orçamento por frame com descarte de frames
  atrasados é obrigatório, não otimização.
- **Correção antes de velocidade**: bit a bit contra o ffmpeg em
  cada fase; otimizar (fase 6) só sobre código já exato, com a
  matriz §5 a correr depois de cada otimização.
- **Licenças**: implementação própria a partir da norma (ITU-T
  H.264) e de referências abertas estudadas sem copiar código de
  licença incompatível; tabelas CAVLC/deblocking são as da norma,
  geradas por script nosso. Patentes do H.264: o projeto é pessoal/
  educacional, sem distribuição comercial — registar a nota no
  README quando a fase fechar, sem fingir aconselhamento jurídico.

## 8. Critério de fecho da fase H.264

- Matriz de testes §5 verde, bit a bit contra o ffmpeg, incluindo
  fuzz sem crash.
- Aplicativo Vídeo a tocar MP4 baseline real (480p fluido como meta,
  teto medido e dito), seek, pausa, progresso; erro claro para
  Main/High/CABAC/B.
- Capturas de todas as telas novas, README e notas de release
  atualizados em português brasileiro, créditos só
  «Desenvolvido por tiagoclc», estado honesto do não testado em
  hardware real (fps só se prova no Pi).
- Limitações restantes listadas sem enfeite: perfis acima do
  baseline, teto de resolução/fps medido, entrelaçado fora.
