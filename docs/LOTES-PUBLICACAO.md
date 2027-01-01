# Lotes de publicação da v0.8

Desenvolvido por tiagoclc.

A v0.8 é publicada no GitHub aos poucos, em lotes estáveis, sem
esperar pelo fim da integração. Cada lote só entra com código que
compila (`make placas`) e capturas da v0.8 já revistas. Capturas
antigas da v0.7 nunca se misturam num lote novo: ficam para apagar
na publicação (regra permanente de lançamento: o repositório só
guarda o que a versão atual usa).

Estado honesto: nada foi testado num Raspberry Pi real. Pi 3 está
provado em QEMU `raspi3b`, Pi 4 em QEMU `raspi4b` 9.2.4 (5/5) e
Pi 5 está por provar (sem máquina QEMU conhecida).

## Lote 1 — pronto para publicar

Código-fonte e documentos que compilam neste momento:

- Núcleo e interface em assembly: `boot.S`, `hal.S`, `gui.S`,
  `apps.S`, `files.S`, `settings.S`, `session.S`, `users.S`,
  `fs.S`, `fs4.S`, `sd.S`, `usb.S`, `net.S`, `mail.S`, `html.S`,
  `media.S`, `mp3.S`, `mp3_tables.inc`, `aac.S`,
  `aac_tables.inc`, `fonts.S`, `fonts_data.inc`, `font.inc`,
  `font_prop.inc`, `sound.S`, `pia.S`, `crypto.S`, `ssh.S`,
  `linker.ld`, `Makefile`, `config.txt`.
- Aplicativos de fábrica e SDK: `factory-apps/` (fontes e
  pacotes `.pia`), `sdk/`, `examples/` (assembly, C e Rust).
- Ferramentas e testes: `tools/mkfs.py`, `tools/make_pia.py`,
  `tools/make_sd_image.py`, `tools/piosfs4.py` e os
  `tools/test_*.py` atuais.
- Documentos: `docs/PIA.md`, `docs/PLACAS.md`,
  `docs/PIOSFS-V4-E-USUARIOS.md`, `docs/plano-h264.md`,
  `docs/plano-tls-navegador.md`, `docs/LOTES-PUBLICACAO.md`.
- Licenças: `licences/` completa (MIT do projeto, OFL das
  fontes, Broadcom e DejaVu).
- Firmware oficial redistribuível por placa em `firmware/pi3/`,
  `firmware/pi4/` e `firmware/pi5/`, com as licenças de cada
  placa. Não é código nosso; ver `firmware/README.md`.
- Exemplos e sons atuais: `files-exemplo/` e `sons/alarme.mp3`.

Imagens do núcleo geradas por `make placas` neste lote:

| Arquivo | Placa | Tamanho | SHA-256 |
|---|---|---:|---|
| `kernel8.img` | Pi 3 | 1.464.744 | `07b396bb763fd9319fd9eb297205498a8b14430434915f0327aeefb132f5ec03` |
| `kernel8-2711.img` | Pi 4 | 1.464.824 | `fe85bc460cd1a22b42973ded9c5dff15e02bed0f772c26d97dce6373d39daafe` |
| `kernel_2712.img` | Pi 5 | 1.464.920 | `4b325bd11f7aae2f4175e8583154e3c432071cbf3aadd8d9f36494350788ba8b` |

Capturas v0.8 finais deste lote (revistas ao pixel):

| Arquivo | Origem | Tamanho | SHA-256 |
|---|---|---:|---|
| `screenshots/44-inicio-sessao.png` | QEMU `raspi3b` | 45.247 | `77dbcc30674d7a110453eb7d1a50269d92f302740dc15d31f1b0d8fa92930214` |
| `screenshots/45-trocar-senha-inicial.png` | QEMU `raspi3b` | 49.376 | `f17ae7caa6268661d2714e88fe7b39ef1f67f98131f3b9d768ea9eece656f787` |
| `screenshots/46-configuracoes-usuarios-unicorn.png` | Unicorn rotulado | 130.741 | `003f29b45e504e41d69d3be4500cf663ae23195bbdbc2c6e5fa75fe2cd618266` |
| `screenshots/47-qemu-raspi4b-inicio-sessao.png` | QEMU `raspi4b` | 45.247 | `77dbcc30674d7a110453eb7d1a50269d92f302740dc15d31f1b0d8fa92930214` |

A conta suprema é `guard`, com senha inicial `1234` e aviso para
trocar no primeiro início de sessão. O aplicativo Configurações e
os arquivos de configurações são imutáveis para todos os papéis
(`guard`, administrador e comum): ninguém apaga, renomeia ou move
pelo Gerenciador, pela lixeira ou pelo sistema de arquivos; só o
sistema escreve ao guardar preferências pela interface.

### Firmware: tamanhos para upload pelo navegador

Binários grandes podem precisar de upload pelo navegador:

| Arquivo | Tamanho |
|---|---:|
| `firmware/pi3/start.elf` | 3.029.888 |
| `firmware/pi3/bootcode.bin` | 52.624 |
| `firmware/pi3/fixup.dat` | 7.370 |
| `firmware/pi3/bcm2710-rpi-3-b.dtb` | 34.731 |
| `firmware/pi3/bcm2710-rpi-3-b-plus.dtb` | 35.252 |
| `firmware/pi3/BCM43430A1.hcd` | 30.049 |
| `firmware/pi4/start4.elf` | 2.305.632 |
| `firmware/pi4/fixup4.dat` | 5.499 |
| `firmware/pi4/bcm2711-rpi-4-b.dtb` | 56.407 |
| `firmware/pi4/bcm2711-rpi-400.dtb` | 56.411 |
| `firmware/pi4/bcm2711-rpi-cm4.dtb` | 56.928 |
| `firmware/pi4/BCM4345C0.hcd` | 63.806 |
| `firmware/pi5/bcm2712-rpi-5-b.dtb` | 78.679 |
| `firmware/pi5/BCM4345C0.hcd` | 63.806 |

Cada pasta de placa leva também `config.txt`, `README.md`,
`LICENCE.broadcom` e `BCM-LEGAL.txt`. O Pi 5 não usa
`start*.elf` (firmware na EEPROM); cópias não usadas pelo
manifesto não entram no lote.

### Fora do lote 1

- `screenshots/ssh-configuracoes.png`: captura antiga da secção
  SSH, recortada e com o botão sem rótulo visível. Não publicar;
  recapturar no lote das Configurações. O servidor SSH continua
  por ativar: só as preferências ficam guardadas, e o servidor
  entra depois da fase TLS, com usuário e senha (`guard` e
  administradores), sem chave RSA do cliente.
- Capturas v0.7 em `screenshots/01-*.png` até
  `screenshots/43-*.png`, incluindo Mensagens, Sobre e Áudio, e
  as capturas de teste `00-teste-*.png`: apagar na publicação.
- `screens/` inteiro (capturas históricas v0.6.2): apagar na
  publicação; a captura `raspi4b` atual já vive em
  `screenshots/47-qemu-raspi4b-inicio-sessao.png`.
- `tools/firmware/` antigo, `tools/render_screens.py` legado,
  `RELEASE-v0.7.md`, objetos `boot*.o`, caches `__pycache__/` e
  pastas temporárias `.tmp-*/`: apagar ou não publicar.

## Lotes seguintes

- Lote 2: capturas v0.8 de todas as interfaces (ambiente, dock,
  gaveta, Alt+Tab, aplicativos e as 13 secções das
  Configurações, incluindo SSH recapturada), revistas ao pixel,
  com QEMU `raspi3b` sempre que possível e Unicorn rotulado
  quando o QEMU não monta o SD.
- Lote 3: `README.md` v0.8 e `RELEASE-v0.8.md` finais, zip e
  imagem SD verificados por releitura e hash, com exemplos
  organizados e firmware montado das pastas do repositório.
- Cada lote repete a limpeza: arquivos antigos sem uso são
  listados para apagar, e o repositório fica só com o que a
  versão atual usa.

## Processo de lançamento

Cada versão é preparada com vários agentes em paralelo, cada um
numa frente diferente, comunicando-se para integrar e andar mais
rápido. Quem coordena distribui as frentes sem conflitos de
arquivos, faz a integração e os testes no fim e trata das
capturas e da publicação em lotes estáveis. Ao publicar arquivos
novos, verificar sempre os arquivos antigos sem uso para apagar:
capturas antigas, código morto, exemplos substituídos e
documentos obsoletos.
