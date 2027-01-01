# PiOS-ASM v0.7

Sistema operacional bare-metal 100% assembly AArch64 para
Raspberry Pi 3, com interface moderna estilo macOS.
Desenvolvido por tiagoclc.

**Nada foi testado em hardware real.** Prova: compilação
limpa, Unicorn (assembly real no PC) e QEMU raspi3b
(capturas em `screenshots/`, 41 QEMU + 2 Unicorn
rotuladas). Som no jack não ouvido. Gravar a imagem SD
**apaga todo o cartão**; para pastas (PiOSFS v3) é preciso
recriar o cartão com esta imagem (imagem antiga v2
continua funcionando plana).

## O que mudou

- **MP3 completo** em assembly próprio (MPEG-1/2/2.5
  Layer III, bit reservoir, Huffman, IMDCT, síntese
  polifásica, joint stereo, VBR, ID3/Xing ignorados),
  tocando no app Música com anterior/próxima/play-pause/
  seek/bitrate. Provado contra ffmpeg (13 casos, RMS
  ≤ 0,13 LSB, máx. 1 LSB). AAC segue só metadados —
  ordem: AAC → H.264 → TLS → navegador.
- **Ícones sem serrilha**: supersampling 4×/3× com cache,
  cantos squircle de raio 22,4% (proporção macOS),
  gradientes com dither. **Botões modernos** únicos em
  todo o sistema e **interruptores em pílula** com
  transição suave.
- **Plano de fundo personalizável** (Configurações >
  Aparência): fundos incluídos ou imagem dos arquivos,
  botão Fundo no app Imagens, guardado em `settings.cfg`.
- **Pastas de verdade (PiOSFS v3)**: árvore com
  expandir/colapsar, breadcrumb, criar/renomear/mover/
  duplicar sem limite de tamanho/excluir para `.lixo/`
  real; FAT encadeada (sem fragmentação impeditiva);
  lê v1/v2, converte com `mkfs.py --convert`. Exemplos
  em `Documentos/`, `Músicas/` (com `teste.mp3`),
  `Imagens/`, `Vídeos/`. Abrir arquivo abre o app certo
  pelo tipo (incl. `.eml` → E-mail, `.pia` → instalar).
- **Aplicativos instaláveis `.pia`**: diálogo de
  instalação no Gerenciador, `/Aplicativos/` + registro,
  gaveta/dock, **janela do sistema** (o app só desenha no
  conteúdo), widgets do sistema, API completa (arquivos,
  som, teclado/mouse, relógio, TCP/DNS/HTTP — HTTPS erro
  claro até TLS, Bluetooth esqueleto com erro claro,
  notificações), desinstalar em Configurações >
  Aplicativos. SDK em **assembly, C e Rust**
  (`sdk/pios.h`, `sdk/pios.rs`, `docs/PIA.md`, exemplos;
  C compilado e provado, Rust receita documentada sem
  rustc no ambiente). `exemplo.pia` nos exemplos.
- **Limitações corrigidas**: renomear livre, duplicar sem
  512 KB, lixeira sem limite de nome, acentos UTF-8 no
  Editor/texto, rolagem no console, repetição de tecla
  USB, DNS no TCP (`tcp nome porta`).
- **Português do Brasil** em tudo; Armazenamento em
  MB/GB; créditos só tiagoclc; README atualizado com
  `screenshots/` referenciadas por caminho relativo.
- **Preferências persistentes** provadas salvar →
  reiniciar → ler (Unicorn): volume, tema, fundo, dock,
  sons, rede/Bluetooth, data/hora base.

## Pacotes e hashes (SHA-256)

- `pios-asm-pi3-v0.7-sd.img`
  `fb781382226dcefcbfcb461b63737c45c970b570ef0d8bf357a40ac7a83d0984`
- `pios-asm-pi3-v0.7-sd.img.xz`
  `8b6269fa2d6e7fd1d50f28e212a17503ae4dd2145f398c2ce3489d31396a06cd`
- `pios-asm-pi3-v0.7.zip` — hash no relatório da entrega
  (o zip contém este arquivo).
- `kernel8.img` 488520 bytes; 53597 linhas de assembly.

## Limitações (honesto)

Sem interrupções/escalonador/multicore/heap; sem RTC;
PiOSFS máx. 32 MB geridos/256 entradas/nomes 31 bytes;
USB sem hotplug; TCP um cliente, sem TLS; mídia máx.
2 MB/1024×768, FLAC/MP3 inteiros para memória; AAC e
H.264/MP4 só metadados; `.pia` um aberto de cada vez, sem
proteção de memória; Bluetooth esqueleto HCI. Detalhe e
roadmap no README.
