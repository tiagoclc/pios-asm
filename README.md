# PiOS-ASM — Raspberry Pi 3, 4 e 5, 100% assembly

> **v0.8 em construção.** Este README é intermédio: o código da
> v0.8 já está a ser publicado em lotes estáveis, mas a versão
> ainda não fechou. Faltam as capturas de todas as interfaces
> revistas ao pixel, as notas finais da versão (`RELEASE-v0.8.md`),
> o zip e as imagens SD finais verificados por releitura e hash,
> e a release publicada. Até lá, o que está aqui descreve o
> estado real do repositório, sem prometer o fecho.

Sistema operacional bare-metal em assembly AArch64 para o
Raspberry Pi 3 (BCM2837), o Raspberry Pi 4 (BCM2711) e o
Raspberry Pi 5 (BCM2712 + RP1). O mesmo código-fonte compila
três imagens: `kernel8.img` (Pi 3), `kernel8-2711.img` (Pi 4)
e `kernel_2712.img` (Pi 5), com `make placas`. Sem C, sem
bibliotecas e sem Linux no sistema em si; aplicativos de
terceiros `.pia` podem ser escritos em assembly, C ou Rust
(ver SDK abaixo). A interface está preparada para resoluções
até 4K, sem prometer 4K fluido no Pi 3.

Desenvolvido por tiagoclc.

## Estado de prova, por placa

**Nada foi testado em hardware real** — não há um Pi físico no
ambiente de desenvolvimento. Compilação, Unicorn (assembly real
executado no PC) e QEMU não são hardware:

| Placa | Imagem | Prova |
|---|---|---|
| Raspberry Pi 3 | `kernel8.img` | QEMU `raspi3b` + Unicorn |
| Raspberry Pi 4 | `kernel8-2711.img` | QEMU `raspi4b` + Unicorn |
| Raspberry Pi 5 | `kernel_2712.img` | Compila; **por provar** (sem máquina QEMU conhecida, sem hardware) |

O firmware oficial redistribuível de cada placa vive em pastas
separadas — `firmware/pi3/`, `firmware/pi4/` e `firmware/pi5/` —
com as licenças de cada uma. Não é código nosso; ver
`firmware/README.md`. A imagem SD de cada placa monta-se da sua
pasta. Detalhes multi-placa em `docs/PLACAS.md`.

## O que a v0.8 traz (em construção)

- **Aplicativos de fábrica em `.pia` desinstaláveis**: os
  aplicativos que vêm com o sistema são pacotes `.pia`
  separados, pré-instalados, escritos em assembly usando a API
  pública, e desinstaláveis em Configurações > Aplicativos,
  com restauração seletiva dos aplicativos nativos. A exceção
  é o aplicativo **Configurações, que não pode ser
  desinstalado nunca, por ninguém** — e os arquivos dele e os
  das configurações são imutáveis: ninguém apaga, renomeia ou
  move; só o sistema escreve neles ao guardar preferências.
  Kernel, ambiente, dock, gaveta e janelas continuam no
  sistema. Aplicativos `.pia` abrem em janela do sistema
  (título, botões, sombra, arrastar, redimensionar, Alt+Tab,
  minimizar para o dock), com menus e widgets do sistema.
- **Usuários e início de sessão**: o sistema arranca a pedir
  usuário e senha. A conta suprema chama-se **`guard`**, nasce
  com a senha inicial `1234` e aviso para trocar no primeiro
  início de sessão; senhas ficam com hash e sal, nunca em
  texto simples. Em Configurações > Usuários criam-se contas
  com nome, senha e papel: **administrador tem os mesmos
  poderes do `guard`**; utilizador comum instala e desinstala
  os aplicativos dele, mas não desinstala os de fábrica nem
  mexe nos arquivos do sistema. Cada usuário tem a sua pasta
  (Documentos, Imagens, Músicas, Vídeos, Downloads) que **nem
  aparece** para outro usuário comum — não é só permissão
  negada, é invisível em listas, busca e seletores.
- **AAC**: descodificador AAC em assembly próprio integrado
  no aplicativo Música, ao lado do MP3 completo da v0.7
  (provado contra o ffmpeg), FLAC e WAV. O âmbito exato
  (perfis e contentores) e as provas ficam nas notas finais
  da v0.8; o que ficar de fora é dito, não fingido.
- **E-mail HTML**: leitura de `multipart/alternative` com
  HTML renderizado (títulos, negrito/itálico, links, listas,
  tabelas simples, imagens embutidas), editor rico, envio
  multipart texto+HTML por SMTP, anexos a enviar e a receber
  (guardados em Downloads) e base de dados única do correio
  em vez de arquivos soltos. Subconjunto HTML honesto e
  documentado — não é CSS moderno completo. Sem TLS ainda:
  servidores reais esperam pela fase TLS.
- **Fontes**: cerca de dez fontes livres selecionáveis
  (equivalentes livres dos clássicos, com licenças incluídas)
  no Editor, Planilha, Apresentações e como fonte do sistema
  em Configurações > Aparência. Em Configurações > Fontes
  instalam-se fontes TTF/OTF próprias, com prévia; duplo
  clique num `.ttf`/`.otf` pergunta antes de instalar.
- **Sistema de arquivos novo em preparação**: o PiOSFS v4
  (área gerida em GB, muito mais entradas, nomes até cerca de
  255 bytes, journaling com recuperação e permissões por dono)
  está provado como modelo e em assembly, mas **ainda não
  está ligado ao kernel** — o caminho de escrita atual é o
  PiOSFS v3 com os usuários por cima. Sem conversão de
  formatos antigos: nunca foi instalado em máquina real.
  Detalhes em `docs/PIOSFS-V4-E-USUARIOS.md`.
- **Menus e janelas**: barra de menus do sistema nos
  aplicativos, menu flutuante com botão direito conforme o
  contexto, botões de janela à esquerda (minimizar, tamanho
  padrão, maximizar) e fechar sozinho à direita, minimizar
  para o dock com indicador, e roda de rolagem do mouse em
  todos os aplicativos e janelas, também exposta na API
  `.pia`.
- **Relógio novo**: apresentações escolhíveis (analógico,
  digital ou ambos), secções Relógio, Alarme, Cronômetro e
  Timer, alarmes com dias da semana e soneca, sons de alarme
  em MP3 (padrão incluído ou escolhido dos arquivos) e hora
  certa por NTP quando há Ethernet — o Pi não tem RTC; sem
  rede vale a hora guardada mais o tempo decorrido. Formato
  12/24 horas nas Configurações > Data e hora.
- **Rede e Bluetooth**: configuração manual de LAN (IP,
  máscara, gateway, DNS, sem DHCP) guardada nas preferências;
  secção Wi-Fi com lista de redes, pedido de senha e senha
  guardada criptografada — mas **o driver Wi-Fi ainda não
  está funcional** (entra na fila depois do TLS; a interface
  diz o estado com verdade). Bluetooth com procura e
  pareamento nas Configurações, por provar em hardware.
- **Depuração por USB no Pi 4/5**: consola de depuração como
  porta série USB (CDC-ACM) pelo USB-C, sem adaptador GPIO.
  No Pi 3 isso é fisicamente impossível nas portas expostas;
  a alternativa é a série GPIO 14/15 a 115200 e o registo em
  arquivo. Matriz completa em `docs/DEPURACAO-USB.md`. Nada
  disto foi provado em hardware real.
- **Língua**: português do Brasil por padrão, com opção de
  inglês para toda a interface nas Configurações. A
  documentação e os comentários do código ficam em português.
- **Estrutura de pastas**: `/Sistema` com Configurações,
  Fontes e Aplicativos (só instalados); pasta do usuário com
  Documentos, Imagens, Músicas, Vídeos e Downloads. Tudo o
  que é baixado vai para Downloads.
- **Calculadora com `%`**, Monitor de recursos com gráficos
  por núcleo, galeria de Imagens com miniaturas, biblioteca
  de Vídeo e de Música com fila, capas e busca.

## Capturas

Quatro telas da v0.8 já finais abaixo. **As capturas de todas
as interfaces vão para a pasta [`screenshots/`](screenshots/)
no fecho da v0.8**; por enquanto a pasta só tem estas quatro,
e a origem de cada uma está no nome (QEMU real ou Unicorn
rotulado).

- ![início de sessão](screenshots/44-inicio-sessao.png)
  início de sessão (QEMU `raspi3b`)
- ![trocar a senha inicial do guard](screenshots/45-trocar-senha-inicial.png)
  trocar a senha inicial da conta `guard` (QEMU `raspi3b`)
- ![Configurações > Usuários](screenshots/46-configuracoes-usuarios-unicorn.png)
  Configurações > Usuários (disco em memória, rotulado)
- ![início de sessão no Pi 4](screenshots/47-qemu-raspi4b-inicio-sessao.png)
  início de sessão (QEMU `raspi4b`)

## SDK `.pia`

Aplicativos instaláveis `.pia` usam a API pública do sistema:
desenho, widgets, menus, arquivos, som, teclado/mouse e roda
de rolagem, relógio, rede TCP/DNS/HTTP (HTTPS devolve erro
claro até existir TLS, pela mesma chamada depois),
Bluetooth com estado honesto e notificações. SDK em
**Assembly, C e Rust** (`sdk/pios.h`, `sdk/pios.rs`,
`sdk/pia.ld`), com aplicativos de teste compilados em C e em
Rust prontos a instalar; os aplicativos de fábrica usam só
assembly. Formato e API em `docs/PIA.md`.

## Fila depois da v0.8

Ordem combinada: **H.264 → TLS → SSH → Wi-Fi → navegador**,
e só depois a melhoria grande do Editor de texto, Planilha e
Apresentações.

- **H.264**: descodificador por software próprio, baseline
  primeiro (plano em `docs/plano-h264.md`), com caminho para
  4K no Pi 5 e sem prometer 4K fluido no Pi 3. Até lá, MP4
  continua só com metadados, dito com verdade.
- **TLS**: cliente TLS completo em assembly (plano em
  `docs/plano-tls-navegador.md`), para e-mail, API `.pia` e
  navegador.
- **SSH**: servidor SSH ativável nas Configurações, com
  porta escolhível e autenticação por **usuário e senha** do
  `guard` e dos administradores — sem chave RSA do cliente.
  A secção SSH já guarda as preferências; o servidor entra
  depois do TLS.
- **Wi-Fi**: driver SDIO para o chip do Pi, carregando o
  firmware oficial redistribuível e com a pilha WPA2/WPA3
  escrita em assembly. A interface já está pronta à espera.
- **Navegador**: motor HTML/CSS/JavaScript em assembly sobre
  HTTPS, construído por fases provadas, com abas, favoritos,
  histórico, downloads para Downloads e o resto das funções
  dos navegadores atuais como meta — sem prometer a web
  moderna inteira numa versão só.

As limitações conhecidas vão sendo corrigidas faseadamente
até sobrar só o teste em hardware real.

## Compilar e testar no PC

Precisa de `clang` e `ld.lld` (testes Unicorn também de
`unicorn`; mídia usa `ffmpeg` como referência):

    make placas        # kernel8.img, kernel8-2711.img, kernel_2712.img
    python3 tools/mkfs.py --selftest
    python3 tools/test_mp3.py     # MP3 vs ffmpeg
    python3 tools/test_aac.py     # AAC vs ffmpeg
    python3 tools/test_session.py # início de sessão e usuários
    python3 tools/test_users.py   # permissões e pastas ocultas

Há mais testes em `tools/test_*.py` (mídia, arquivos, `.pia`,
fontes, e-mail HTML, rede, USB, depuração USB, placas).
QEMU: `qemu-system-aarch64 -M raspi3b -kernel kernel8.img
-serial stdio` (Pi 4: `-M raspi4b -kernel kernel8-2711.img`).
O emulador não prova USB físico, SD real, Ethernet, som no
jack nem tempos reais.

## Licenças

- **Código do PiOS-ASM**: MIT, Copyright (c) 2026 tiagoclc —
  texto completo em `licences/`.
- **Fontes**: licenças livres próprias, incluídas em
  `licences/`.
- **Firmware oficial da Raspberry Pi**: redistribuível para
  uso em Raspberry Pi, com as licenças de cada placa em
  `firmware/pi3/`, `firmware/pi4/` e `firmware/pi5/`. Não é
  código nosso.

Desenvolvido por tiagoclc.
