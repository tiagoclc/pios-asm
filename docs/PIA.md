# Aplicativos .pia — formato, API e SDK (v0.10)

Um aplicativo `.pia` instala-se a partir do gerenciador de arquivos
(diálogo "Instalar aplicativo? Sim/Não"), aparece na gaveta e em
Configurações > Aplicativos, e abre **na janela do sistema**: título,
fechar/minimizar/maximizar, sombra, arrastar, redimensionar, Alt+Tab e
dock são geridos pelo gestor de janelas. O aplicativo **não** desenha
janela nenhuma: só desenha na área de conteúdo (coordenadas relativas
ao conteúdo) e recebe eventos por callbacks. Dentro do conteúdo usa
os **widgets do sistema** (botões, alternador em pílula, deslizante,
progresso, painel, texto) para ficar coerente com o resto do ambiente.

Três vias de desenvolvimento, mesma API:

- **Assembly** AArch64 — `examples/ola.S`
- **C** freestanding — `sdk/pios.h`, exemplo `examples/ola_c.c`
- **Rust** `no_std` — `sdk/pios.rs`, exemplo `examples/ola_rust.rs`

## 1. Formato do pacote `.pia`

Tudo little-endian. Cabeçalho fixo de 256 bytes, ícone opcional,
código AArch64 a seguir (sem bytes a mais no fim).

| Offset | Tipo | Campo |
|---|---|---|
| 0 | char[8] | magic `"PIA1\0\0\0\0"` |
| 8 | u32 | tamanho do cabeçalho = 256 |
| 12 | u32 | versão da API (= 1) |
| 16 | u32 | flags (0; qualquer outro valor é recusado) |
| 20 | u32 | offset da entrada dentro do código (múltiplo de 4) |
| 24 | u32 | offset do código no arquivo (múltiplo de 16) |
| 28 | u32 | tamanho do código (4 … 1 MiB, múltiplo de 4) |
| 32 | u32 | tamanho total do arquivo |
| 36 | u32 | checksum FNV-1a 32 de todo o arquivo, com este campo a zero no cálculo |
| 40 | u32 | offset do ícone (256, ou 0 sem ícone) |
| 44 | u32 | largura do ícone (1…64) |
| 48 | u32 | altura do ícone (1…64) |
| 52 | u32 | formato do ícone: 0 = nenhum, 1 = ARGB8888 |
| 56 | char[32] | nome de exibição, UTF-8 com NUL (1…27 bytes, sem `/`, sem controlos, não começa por `.`) |
| 88 | char[16] | versão, ASCII com NUL (ex.: `"1.0"`) |
| 104 | char[32] | autor, UTF-8 com NUL (pode ser vazio) |
| 136 | char[64] | descrição, UTF-8 com NUL (pode ser vazia) |
| 200 | byte[56] | reservado (zero; ignorado na leitura) |

Ícone: `largura × altura` pixels u32 ARGB8888 (alfa 0 = transparente),
linha a linha, logo após o cabeçalho; o código começa no próximo
múltiplo de 16. Sem ícone, o código começa em 256.

Validação (`pia_parse`): magic, tamanho do cabeçalho, versão da API,
flags, tamanhos (total = tamanho real, código ≤ 1 MiB, sem bytes a
mais), entrada dentro do código, ícone coerente, nome/versão/autor
válidos e checksum. Pacote inválido é recusado com código de erro
negativo, sem crash e sem tocar no disco.

### Memória e entrada

O código é carregado no endereço fixo reservado **`0x08000000`**
(128 MiB), numa área de **4 MiB** (`0x08000000`–`0x08400000`). Fica
acima do kernel (carregado em `0x80000`, BSS até ~36 MiB em v0.6.2) e
abaixo dos periféricos (`0x3F000000`) e da zona da GPU no topo da RAM
do Pi 3. Antes de carregar, a área inteira é zerada (dados do app
começam a zero; `.bss` pode viver depois da imagem). A pilha do app
começa no topo da área (`0x08400000`) e cresce para baixo.

A entrada é chamada **uma vez** ao abrir:

```
entrada(x0 = tabela API, x1 = 0x08000000, w2 = tamanho do código,
        x3 = desc) -> w0 = 0 ok
```

O app preenche `desc` (128 bytes, ver §3) e devolve 0. O código deve
ser posição-independente (`adr`/`adrp` relativos) ou ligado para
`0x08000000` (`sdk/pia.ld` faz isso para C/Rust). Devolver ≠ 0, ou
`desenhar` inválido/fora do código, recusa a abertura (-12).

### Instalação e registo

Instalar copia o pacote para **`/Sistema/Aplicativos/<nome>.pia`** (pasta
criada se preciso; exige PiOSFS v3 com pastas) e grava o registo
**`/Sistema/Aplicativos/<nome>.reg`**, texto `chave=valor` UTF-8:

```
nome=Olá
versao=1.0
autor=PiOS-ASM
api=1
icone=32x32
tamanho=5908
instalado=sem data (o PiOS-ASM nao tem relogio de data)
```

Reinstalar o mesmo nome substitui (atualização). Desinstalar apaga
`.pia` e `.reg`. Não há relógio de data no sistema, por isso o registo
não inventa data.

## 2. Erros

Retornos negativos; `pia_error_text(codigo)` dá o texto em português
(Latin-1) para diálogos.

| Código | Significado |
|---|---|
| -1 | magic inválido |
| -2 | truncado / tamanho inválido / grande demais |
| -3 | versão da API incompatível |
| -4 | checksum não confere |
| -5 | nome inválido |
| -6 | código/entrada/flags inválido |
| -7 | ícone inválido |
| -8 | erro de arquivo (SD/PiOSFS) |
| -9 | não encontrado |
| -11 | app já aberto ou limite de 4 instâncias .pia |
| -13 | aplicativo protegido do sistema (não desinstala) |
| -12 | o app recusou abrir |
| -20 | ainda não suportado (esqueleto) |
| -21 | (antigo: HTTPS indisponível; já não é devolvido) |
| -22 | sem rede/IP |
| -23 | tempo esgotado |
| -24 | pedido/URL/argumento inválido |
| -25 | ocupado (TCP/HTTP) |
| -26 | falha de DNS |
| -27 | ligação recusada/erro TCP |
| -28 | resposta HTTP inválida ou não-200 |
| -29 | certificado expirado ou ainda não válido (verifique a data e a hora) |
| -30 | o certificado não corresponde a este servidor |
| -31 | certificado não confiável (cadeia/assinatura) |
| -32 | falha na conexão segura (TLS) |
| -33 | data/hora por acertar (sem NTP não há verificação de validade do certificado) |

## 3. Callbacks e janela do sistema

`desc` (128 bytes) preenchido na entrada:

| Offset | Campo |
|---|---|
| 0 | u32 tamanho (128, posto pelo sistema) |
| 4 | u32 largura inicial do conteúdo (240…960; fora disso é saneado) |
| 8 | u32 altura inicial do conteúdo (160…620) |
| 12 | u32 largura mínima |
| 16 | u32 altura mínima |
| 20 | u32 flags (bit 0 = quer `tick`) |
| 24 | u32 reservado |
| 32 | `desenhar(api, largura, altura)` — **obrigatório** |
| 40 | `clique(api, x, y, botão, pressionado)` — x/y relativos ao conteúdo; botão 0 esquerdo, 1 direito |
| 48 | `tecla(api, tecla)` — ASCII, 27 Esc, 256–259 setas |
| 56 | `redimensionar(api, largura, altura)` |
| 64 | `fechar(api)` — devolver 1 pode fechar, 0 veta |
| 72 | `tick(api, ms_desde_ultimo)` — só se flags bit 0 |
| 80 | `roda(api, x, y, delta)` — roda do mouse sobre a janela; delta>0 = para cima. Sem este callback, a roda é entregue como setas cima/baixo (3 por clique) ao callback `tecla` |
| 88 | reservado (40 bytes) |

Retornos dos callbacks: `0` ignorou, `1` consumiu/pede redesenho,
`2` pede para fechar a janela. `api.sair(código)` faz o mesmo sem
retornar ao app. Coordenadas de desenho são relativas ao conteúdo:
o sistema põe offset+clip antes de `desenhar`, por isso desenhar em
(0,0) é o canto superior esquerdo do conteúdo e nada sai da janela.

Até 4 apps .pia abertos ao mesmo tempo (v0.8), cada um na sua
janela e área de 4 MiB (bases 0x08000000 + slot*0x400000). Reabrir
o mesmo app foca a janela existente (-11); a 5.ª instância também
devolve -11. Slots >0 exigem código PIC (assembly com `adr`);
pacotes C/Rust ligados absolutamente só são garantidos no slot 0.

## 4. Tabela API v1 (448 bytes na v0.8)

Cabeçalho: `api_versao`@0 (=1), `tamanho_tabela`@4 (=448),
`tela_largura`@8 (=1024), `tela_altura`@12 (=768). Ponteiros de
função de 8 bytes a partir de 16. Cores `0x00RRGGBB`. Textos
desenhados em **Latin-1** (a fonte do sistema não é UTF-8); nomes de
arquivo em UTF-8. Caminhos PiOSFS: `"/Documentos/nota.txt"`.

| Offset | Chamada | Parâmetros → retorno |
|---|---|---|
| 16 | `sair` | `(codigo)` pede fechar; não retorna ao app |
| 24 | `pedir_redesenho` | `()` |
| 32 | `retangulo` | `(x, y, w, h, cor)` |
| 40 | `pixel` | `(x, y, cor)` |
| 48 | `texto` | `(x, y, str Latin-1, cor, tamanho 0 pequeno/1 corpo/2 título)` |
| 56 | `limpar` | `(cor)` pinta todo o conteúdo |
| 64 | `widget_botao` | `(x, y, w, h, rótulo, estilo)` estilo 0 primário, 1 secundário, 2 destrutivo, 3 destaque, 4/5 fantasma escuro/claro; hover automático |
| 72 | `widget_alternador` | `(x, y, ligado)` pílula 52×30 do sistema |
| 80 | `widget_deslizante` | `(x, y, largura, valor 0…100)` altura visual 30 |
| 88 | `widget_progresso` | `(x, y, w, h, porcentagem 0…100)` |
| 96 | `widget_painel` | `(x, y, w, h)` cartão branco |
| 104 | `largura_texto` | `(str, tamanho) -> largura px` |
| 112 | `ler_tecla` | `() -> tecla ou -1` (fila/serial; o caminho principal é o callback `tecla`) |
| 120 | `ler_rato` | `(out[3])` x, y, botões absolutos do ecrã |
| 128 | `arquivo_ler` | `(caminho, buf, max) -> bytes ou -1` |
| 136 | `arquivo_gravar` | `(caminho, buf, tamanho) -> 0 ok` (cria/substitui) |
| 144 | `arquivo_apagar` | `(caminho) -> 0 ok` (arquivo ou pasta recursivo) |
| 152 | `pasta_criar` | `(caminho) -> id ou -1` |
| 160 | `listar_pasta` | `(caminho, out dirents 288B, max) -> n ou -1` |
| 168 | `arquivo_info` | `(caminho, out dirent 288B) -> 0 ou -1` |
| 176 | `som_tom` | `(freq Hz, duração ms) -> 0 ok` (bloqueante, máx. ~2 s) |
| 184 | `som_clique` | `()` clique curto da GUI |
| 192 | `som_volume_definir` | `(0…100)` |
| 200 | `som_volume_obter` | `() -> 0…100` |
| 208 | `som_nota_ligar` | `(nota MIDI, velocidade, onda 0 seno/1 quadrada/2 triângulo) -> slot ou -1` |
| 216 | `som_nota_desligar` | `(nota MIDI)` |
| 224 | `som_amostras` | `(buf, frames, taxa Hz, bits 8/16, canais 1/2) -> 0 ok` (não bloqueante; a bomba de áudio do sistema avança a reprodução) |
| 232 | `som_parar` | `()` para PCM e vozes |
| 240 | `tempo_ms` | `() -> ms desde o arranque (u64)` |
| 248 | `dormir_ms` | `(ms, máx. 10000)` bloqueia; prefira `tick` |
| 256 | `relogio` | `(out16: hora, minuto, segundo, tem_data)` — `tem_data` é sempre 0: não há relógio de data, só hora do dia (base ajustável + uptime) |
| 264 | `rede_estado` | `(out40) -> pronto` campos: pronto, ligação, velocidade, dhcp_estado, ip[4], máscara[4], gateway[4], dns[4], mac[6] |
| 272 | `rede_resolver` | `(nome, ip_out[4]) -> 0 ok` DNS (bloqueia até ~6 s; aceita IP literal) |
| 280 | `rede_tcp_conectar` | `(ip[4], porta) -> 0 a ligar, 1 ocupado, 2 sem IP, 3 inválido` (uma ligação TCP de cada vez, cliente) |
| 288 | `rede_tcp_enviar` | `(buf, tamanho) -> bytes aceites` |
| 296 | `rede_tcp_receber` | `(buf, max) -> bytes lidos (0 = nenhum ainda)` |
| 304 | `rede_tcp_estado` | `(out12: estado 0 fechado/1 a ligar/2 estabelecido/3 a fechar, fim_do_par, erro) -> estado` |
| 312 | `rede_tcp_fechar` | `()` fecho gracioso |
| 320 | `rede_http_get` | `(url, buf, max, timeout_ms) -> bytes do corpo ou erro` HTTP/1.0 sobre DNS+TCP; `https://` usa TLS 1.3 com SNI e verificação do certificado contra o nome do servidor (porta 443 por padrão). Certificado inválido devolve -29/-30/-31, nunca é aceito em silêncio nem refeito em `http://`. Bloqueante até ao timeout (1000…30000 ms) |
| 328 | `bluetooth_estado` | `(out40) -> presente` campos: presente, energia, hci_versão, hci_rev, lmp_versão, fabricante, endereço[6], suporte |
| 336 | `bluetooth_sondar` | `() -> 0 ok, 1 sem resposta HCI` (reset/versão/endereço) |
| 344 | `bluetooth_procurar` | `(out, max) -> -20` esqueleto HCI: sem patchram, sem pareamento nem dados — estado honesto, sem fingir |
| 352 | `notificacao` | `(texto Latin-1) -> 0` fila de 1 mensagem; o gestor mostra e limpa (sobrescreve a pendente) |
| 360 | `janela_origem` | `(out[2])` origem absoluta do conteúdo |
| 368 | `relogio_ajustar` | `(segundos ±86400)` ajusta o relógio do sistema |
| 376 | `data_obter` | `(out[6])` ano, mês, dia, hora, minuto, segundo |
| 384 | `data_definir_base` | `(ano, mês, dia)` base da data (sem RTC) |
| 392 | `menu_contextual` | `(itens[16B]{rótulo,id,flags}, n)` abre no rato; escolha chega ao clique com `lx=id, ly=-2` |
| 400 | `copiar_texto` | `(str)` área de transferência do sistema |
| 408 | `colar_texto` | `(buf, max) -> len` |
| 416 | `barra_menus` | `(x, y, menus[24B]{rótulo,itens,n_itens}, n)` desenha a barra de menus do sistema; abrir dropdown via `menu_contextual` |
| 424 | `idioma` | `() -> 0` pt-BR, `1` English (Configurações > Idioma) |
| 432 | `hora12` | `() -> 0` 24h, `1` 12h (Configurações > Data e hora) |
| 440 | `ler_roda` | `() -> delta` acumulado da roda do mouse desde a última leitura (positivo = para cima); alternativa ao callback `roda`@80 do descritor |

Dirent de 288 bytes (`listar_pasta`/`arquivo_info`, PiOSFS v4):
`nome[256]` UTF-8 (até 255 bytes), `tamanho` u64@256, `id` u32@264,
`tipo` u32@268 (0 arquivo, 1 pasta), `pai` i32@272, `dono` u16@276,
`modo` u16@278, `flags` u32@280 (bit0 = sistema), reservado@284.

Notas de honestidade: rede é Ethernet por cabo (DHCP/ARP/TCP/DNS);
Wi-Fi é só deteção/esqueleto e não é exposto como ligação. Bluetooth
é esqueleto HCI (`suporte=0`). Som é PWM no jack de 3,5 mm (sem áudio
HDMI). Chamadas bloqueantes (`rede_resolver`, `rede_http_get`,
`som_tom`, `dormir_ms`) param o ambiente enquanto correm.

## 5. Símbolos para a UI / gestor de janelas (pia.S)

Incluir `pia.S` em `boot.S` depois de gui/apps/files/sd/fs/usb/net/
sound e chamar **`pia_init_hooks`** uma vez no arranque: regista os
hooks já previstos em `gui.S` (`pia_install_hook`,
`pia_uninstall_hook`, `pia_info_hook`, `pia_app_count_hook`,
`pia_app_open_hook`), usados pelo diálogo de instalação do
gerenciador de arquivos e por Configurações > Aplicativos.

| Símbolo | Assinatura |
|---|---|
| `pia_parse` | `(buf, len, out128 ou 0) -> 0/erro` info: nome[32], versão[16], autor[32], api@80, entrada@84, código_off@88, código_tam@92, total@96, ícone_w@100, ícone_h@104, ícone_off@108, checksum@112, flags@116 |
| `pia_parse_header` | como `pia_parse`, só cabeçalho (sem checksum) |
| `pia_inspect_path` | `(caminho, out128 ou 0) -> 0/erro` lê e valida o arquivo |
| `pia_install` | `(caminho) -> 0 novo, 1 atualizado, erro` |
| `pia_list` | `(out, max) -> n` entrada 96B: nome[32], versão[16], tamanho@48, código_tam@52, ícone_w@56, ícone_h@60, api@64, flags@68; `out=0/max=0` só conta; inválidos ignorados |
| `pia_uninstall` | `(nome) -> 0/-9/-11 se aberto` |
| `pia_read_icon` | `(nome, out, max_bytes) -> (largura<<16)\|altura, 0 sem ícone, erro` |
| `pia_launch` | `(nome) -> 0/erro` carrega e regista callbacks |
| `pia_dispatch_draw` | `(x, y, w, h conteúdo absoluto) -> 1 desenhou, 2 fechar, 0 nada` |
| `pia_dispatch_clique` | `(x, y rel. conteúdo, botão, pressionado) -> 0/1/2` |
| `pia_dispatch_tecla` | `(tecla) -> 0/1/2` |
| `pia_dispatch_redimensionar` | `(nova largura, nova altura) -> 0/1/2` |
| `pia_dispatch_tick` | `(ms) -> 0/1/2` (só com flags bit 0) |
| `pia_dispatch_fechar` | `() -> 1 pode fechar, 0 vetou` |
| `pia_unload` | `() -> 0` depois de fechar aprovado/forçado |
| `pia_key_inject` / `pia_mouse_set` | fila de teclas / posição do rato para `ler_tecla`/`ler_rato` |
| `pia_notification_take` | `(out, max) -> len` gestor mostra o toast e limpa |
| `pia_utf8_para_latin1` | `(src, dst, max) -> bytes` para desenhar nomes |
| `pia_error_text` | `(código) -> texto Latin-1` |
| `pia_running`, `pia_close_requested`, `pia_redraw_requested`, `pia_last_error`, `pia_exit_code`, `pia_content_w/h`, `pia_notification_pending` | palavras de estado |
| `pia_current_info` (128B), `pia_current_desc` (128B), `pia_api_table` | app aberto |

Fluxo do gestor: clique na gaveta → `pia_launch(nome)` → criar janela
com título/ícone de `pia_current_info` (+ `pia_read_icon`) e tamanho
de `pia_current_desc` → desenhar moldura e chamar
`pia_dispatch_draw` no conteúdo → eventos de clique/tecla/resize/tick
via `pia_dispatch_*` (verificar `pia_close_requested` e retorno 2
depois de cada um; redesenhar se retorno 1 ou `pia_redraw_requested`)
→ botão fechar: `pia_dispatch_fechar`; se 1, destruir a janela e
`pia_unload`. O hook `pia_app_open_hook` pré-registado só carrega o
app; criar a janela continua a ser do gestor.

## 6. Empacotar (`tools/make_pia.py`)

```sh
python3 tools/make_pia.py            # exemplo -> files-exemplo/exemplo.pia
python3 tools/make_pia.py --elf app.elf --nome "Meu App" --versao 1.0 \
    --autor "Eu" --descricao "..." --saida meu-app.pia
python3 tools/make_pia.py --codigo app.bin --entrada-offset 0 \
    --nome "Meu App" --saida meu-app.pia
# ícone opcional: --icone icone.argb --icone-largura 32 --icone-altura 32
```

## 7. Assembly

Ver `examples/ola.S` (janela+widgets+som+rede, zero código de
janela). Montar e empacotar:

```sh
clang --target=aarch64-none-elf -c examples/ola.S -o ola.o
ld.lld -T sdk/pia.ld ola.o -o ola.elf
python3 tools/make_pia.py --elf ola.elf --nome "Olá" --versao 1.0 \
    --autor PiOS-ASM --saida exemplo.pia
```

Nos callbacks, `x0` é a tabela API: `ldr x9, [x0, #64]; blr x9` chama
`widget_botao`. Guardar a tabela num registo callee-saved (x19–x28)
durante o callback.

## 8. C

SDK em `sdk/pios.h` (todas as chamadas/constantes/estruturas).
Exemplo completo em `examples/ola_c.c`:

```sh
clang --target=aarch64-none-elf -O2 -ffreestanding -nostdlib -fno-pic \
    -c examples/ola_c.c -o ola_c.o
ld.lld -T sdk/pia.ld ola_c.o -o ola_c.elf
python3 tools/make_pia.py --elf ola_c.elf --nome "Olá C" --versao 1.0 \
    --autor PiOS-ASM --saida exemplo-c.pia
```

Sem libc: nada de `printf`/`malloc`; estado em variáveis estáticas
(zeradas ao abrir). A entrada tem de se chamar `pia_entrada`.

## 9. Rust

SDK em `sdk/pios.rs` (`no_std`, mesmas chamadas, `unsafe` encapsulado
atrás de `Api`). Exemplo em `examples/ola_rust.rs`:

```sh
rustup target add aarch64-unknown-none
rustc --edition 2021 --target aarch64-unknown-none -C panic=abort \
    -C opt-level=2 -C link-arg=-T -C link-arg=sdk/pia.ld \
    examples/ola_rust.rs -o ola_rust.elf
python3 tools/make_pia.py --elf ola_rust.elf --nome "Olá Rust" \
    --versao 1.0 --autor PiOS-ASM --saida exemplo-rust.pia
```

**Não testado** no ambiente de desenvolvimento (sem `rustc`
disponível): receita documentada, sem fingir compilação. Assembly e C
são compilados, empacotados e executados na prova.

## 10. Limites honestos

- Até 4 apps .pia abertos; slots >0 exigem PIC.
- Sem MMU: a API valida ponteiros/buffers/strings dentro da área
  de 4 MiB do app durante callbacks e recusa escrita em /Sistema,
  mas código privilegiado pode escrever fora por instruções
  diretas. Plano: tabelas por app + troca TTBR/TLB no callback,
  com prova em QEMU antes de hardware.
- Callback que nunca retorna bloqueia o ambiente (sem preempção);
  `sair` só funciona dentro de callbacks.
- Bluetooth esqueleto HCI; sem relógio de data (a validade
  do certificado depende da data/hora configuradas e do
  NTP); notificações são fila de 1 para o gestor.
- `rede_http_get` é HTTP/1.0 simples: sem redirecionamentos
  (3xx devolve -28), sem `Transfer-Encoding: chunked`, sem
  cookies nem autenticação; o corpo é truncado ao buffer.
- Nada disto foi testado em hardware real (sem Pi 3 físico no
  ambiente): a prova é em Unicorn (`tools/test_pia.py`), com disco
  PiOSFS v3 em memória e mocks de desenho/som/rede/Bluetooth.
  O QEMU não tem o SD no controlador certo para este caminho.

## 11. Prova

```sh
python3 tools/test_pia.py
python3 tools/test_tls_integracao.py
```

Parse válido/inválido (magic, truncado, API, checksum, nome, entrada,
ícone), instalar/reinstalar/listar/registo/ícone, abrir e desenhar com
widgets, cliques (som, alternador, deslizante, rede HTTP com mock
TCP/DNS), teclas, fechar limpo com registos/pilha preservados,
Bluetooth/notificação/relógio/estado de rede, exemplo em C
compilado+empacotado+aberto, desinstalar e fsck do PiOSFS.
A integração TLS (HTTPS na API, e-mail seguro, imagens
HTTPS e mensagens de certificado) prova-se em
`tools/test_tls_integracao.py`, com a camada TLS substituída
por um dublê que regista as chamadas: prova a integração,
não o handshake nem a verificação de certificados.


## 12. Aplicativos de fábrica v0.10

18 apps de fábrica, todos com pacote `.pia` real em
`factory-apps/pacotes/`, pré-instalados em
`/Sistema/Aplicativos/` (+`.reg`) e com cópia em
`/Sistema/Recuperação/`. Mensagens foi removido (sem WhatsApp),
Sobre virou Configurações > Sobre e Áudio fundiu-se em Música.

Standalone em assembly pela API pública: Editor de Texto,
Calculadora (com `%`: 200+10%=220), Campo Minado e 3D.
Os restantes 14 são pacotes reais geridos pelo sistema
(módulo interno), porque dependem de motores sem API
equivalente (Terminal, Calendário, Relógio, Monitor, MIDI,
Imagens, Música, E-mail, Vídeo, Planilha, Apresentações) ou
são protegidos (Gerenciador, Lixeira, Configurações).

Configurações > Aplicativos lista fábrica + usuário, com
Abrir, Desinstalar com confirmação (some da gaveta e do
dock), Instalar e «Restaurar aplicativos padrão» com
seleção (restaurar só os marcados ou todos). Protegidos
recusam desinstalar (-13) e são reparados se faltarem.

Estrutura: `/Sistema/{Configurações,Fontes,Aplicativos,
Dados,Recuperação,Lixeira,Sons}` só com instalados em
Aplicativos; pacotes por instalar (incl. testes
assembly/C/Rust) ficam em `/Usuário/Downloads`, ao lado de
Documentos/Imagens/Músicas/Vídeos. Migração da v0.7 move
settings/dock/apps/.lixo/pastas sem perder preferências;
IDs antigos do dock são convertidos (Sobre/Mensagens/Áudio
saem). Som padrão de alarme/timer:
`/Sistema/Sons/alarme.mp3` (fonte `sons/alarme.mp3`).

Relógio: abas Relógio/Alarme/Cronômetro/Timer, estilos
analógico/digital/ambos, NTP (toggle/atualizar agora),
alarmes com dias da semana e timer a disparar com o app
fechado via serviço do sistema; preferências em
`/Sistema/Dados/relogio.cfg`. Formato 12h/24h e idioma
(pt-BR/English) ficam em Configurações, não no Relógio.

Nada foi testado num Raspberry Pi real.
