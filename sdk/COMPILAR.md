# Compilar aplicativos .pia em C e em Rust

Desenvolvido por tiagoclc

Receitas exatas, provadas na v0.8 por `tools/test_sdk.py`
(compilar + empacotar + instalar + abrir + desenhar +
clicar/som + fechar + desinstalar, no Unicorn com o
carregador real `pia.S` e disco PiOSFS v3 em memória).
O README e `docs/PIA.md` resumem isto; em caso de dúvida,
este arquivo é a receita que foi executada.

Ambiente da prova (01/01/2027):

- Ubuntu clang 23.1.8 / Ubuntu LLD 23.1.8 (`ld.lld`)
- rustc 1.101.0 (4fe83d837 2026-12-22), rustup 1.29.4,
  alvo `aarch64-unknown-none`
- Python 3.12, Unicorn 2.1.4
- Sem `aarch64-linux-gnu-gcc`: não é preciso. O C usa o
  clang com alvo `aarch64-none-elf` e o Rust liga com o
  `rust-lld` que vem com o toolchain.

Os pacotes prontos a instalar, gerados por estas receitas,
estão em `examples/teste-c.pia` («Teste C» 1.0, 3376 bytes)
e `examples/teste-rust.pia` («Teste Rust» 1.0, 1024 bytes):
janela e widgets do sistema, som ao clicar em «Tocar som»
(o de C também testa rede HTTP). Com as mesmas versões de
ferramentas, reconstruir dá arquivos byte a byte iguais
(o `test_sdk.py` imprime essa comparação).

## C (freestanding, sdk/pios.h + sdk/libc_min.c)

Não há libc do sistema: o aplicativo usa a tabela `PiosApi`
e, para as funções que o compilador pode pedir por sua
conta (cópia de estruturas, inicialização de arrays) e as
de texto habituais, a libc mínima do SDK
(`sdk/libc_min.c`: `memcpy`, `memmove`, `memset`,
`memcmp`, `strlen`, `strcpy`, `strncpy`, `strcat`,
`strcmp`, `strncmp`, `strchr`; protótipos no fim de
`sdk/pios.h`). Sem `malloc`/`printf`: estado em variáveis
estáticas (zeradas ao abrir) e serviços pela API.

```sh
clang --target=aarch64-none-elf -O2 -ffreestanding \
    -nostdlib -fno-pic -Wall -Wextra \
    -c examples/ola_c.c -o ola_c.o
clang --target=aarch64-none-elf -O2 -ffreestanding \
    -nostdlib -fno-pic -fno-builtin -Wall -Wextra \
    -c sdk/libc_min.c -o libc_min.o
ld.lld -T sdk/pia.ld ola_c.o libc_min.o -o ola_c.elf
python3 tools/make_pia.py --elf ola_c.elf \
    --nome "Teste C" --versao 1.0 --autor tiagoclc \
    --descricao "Exemplo em C: janela e widgets do sistema, som e rede" \
    --saida examples/teste-c.pia
```

Notas:

- `-fno-builtin` só é preciso ao compilar o próprio
  `libc_min.c` (impede o compilador de transformar os
  laços em chamadas a si próprios; as implementações usam
  acessos `volatile` byte a byte, por isso nem sem a flag
  recursam — só ficam mais lentas).
- O exemplo `ola_c.c` sozinho nem precisava da libc
  mínima (não gera referências a `memcpy`/`memset` em
  `-O0`/`-O1`/`-O2`/`-Os`), mas código C normal precisa;
  ligar `libc_min.o` sempre é a receita segura. Custa
  ~900 bytes no pacote.
- Variante enxuta (provada na sonda do `test_sdk.py`):
  compilar aplicativo e `libc_min.c` com
  `-ffunction-sections -fdata-sections` e ligar com
  `ld.lld --gc-sections -T sdk/pia.ld ...` — as funções
  da libc mínima não usadas saem da imagem.
- A entrada tem de se chamar `pia_entrada`; o
  `sdk/pia.ld` liga em `0x08000000` e o `make_pia.py`
  recusa ELF ligado noutro endereço.
- Textos desenhados em Latin-1; nome/versão/autor/
  descrição do pacote em UTF-8 (versão ASCII).

## Rust (no_std, sdk/pios.rs)

Instalar o rustc sem sudo, só para o utilizador (foi o
que se fez neste ambiente; `~/workspace/.rustup` e
`~/workspace/.cargo` para não tocar no resto):

```sh
export RUSTUP_HOME="$HOME/workspace/.rustup"
export CARGO_HOME="$HOME/workspace/.cargo"
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
    -o /tmp/rustup-init.sh
sh /tmp/rustup-init.sh -y --profile minimal \
    --default-toolchain stable --no-modify-path
"$CARGO_HOME/bin/rustup" target add aarch64-unknown-none
export PATH="$CARGO_HOME/bin:$PATH"
```

(Quem já tem rustup no sítio habitual só precisa do
`rustup target add aarch64-unknown-none`.)

Compilar e empacotar o exemplo:

```sh
rustc --edition 2021 --target aarch64-unknown-none \
    -C panic=abort -C opt-level=2 \
    -C link-arg=-T -C link-arg=sdk/pia.ld \
    examples/ola_rust.rs -o ola_rust.elf
python3 tools/make_pia.py --elf ola_rust.elf \
    --nome "Teste Rust" --versao 1.0 --autor tiagoclc \
    --descricao "Exemplo em Rust: janela e widgets do sistema e som" \
    --saida examples/teste-rust.pia
```

Notas:

- `#![no_std]` **e** `#![no_main]` são obrigatórios: sem
  `no_main`, o rustc falha com
  ``error[E0601]: `main` function not found in crate``.
  É preciso também um `#[panic_handler]` (o exemplo tem
  um que entra em laço) e a entrada `#[no_mangle]
  pub extern "C" fn pia_entrada(...)`.
- Não é preciso linker do sistema nem
  `aarch64-linux-gnu-gcc`: para `aarch64-unknown-none` o
  rustc liga com o `rust-lld` incluído no toolchain, e o
  `-C link-arg=-T -C link-arg=sdk/pia.ld` chega para
  ligar em `0x08000000`.
- `memcpy`/`memset` e afins vêm do `compiler_builtins`
  do Rust; não ligar `libc_min.o` num aplicativo Rust.
- Textos desenhados em Latin-1 com NUL final
  (`b"Ol\xe1, PiOS!\0"`); nome do pacote em UTF-8.
- Estado em `static mut` (edição 2021) ou atomics; sem
  alocador, sem `std`.

## Provar

```sh
python3 tools/test_sdk.py              # salta o Rust se não houver rustc
python3 tools/test_sdk.py --exigir-rust
```

O teste recompila os dois exemplos pelas receitas acima,
empacota com `tools/make_pia.py`, e instala/abre/desenha/
clica (som)/fecha/desinstala, no Unicorn: os pacotes
prontos `examples/teste-c.pia` e `examples/teste-rust.pia`,
as reconstruções, e uma sonda que exercita todas as
funções de `sdk/libc_min.c` (se alguma falhar, a entrada
recusa abrir). Reutiliza o mecanismo de
`tools/test_pia.py` sem o editar.

Limites honestos: a prova é no Unicorn (carregador e API
reais, desenho/som/rede com stubs registados em memória);
nada disto foi executado num Raspberry Pi físico. Na v0.8
a tabela da API tem 448 bytes (`tamanho_tabela=448`),
incluindo `menu_contextual`, `barra_menus`, `idioma`,
`hora12` e `ler_roda` (roda do mouse; callback `roda`
no descritor, offset 80), e há até
4 instâncias .pia abertas ao mesmo tempo, sem proteção
de memória entre elas — ver `docs/PIA.md`.
