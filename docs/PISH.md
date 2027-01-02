# pish — a shell do PiOS-ASM

A **pish** é a shell própria do PiOS-ASM, em assembly
AArch64, na v0.13. Roda no aplicativo **Terminal** e na
consola série (GPIO 14/15 no Pi 3, USB-C CDC-ACM no Pi 4/5).
Não é bash e não finge ser: é uma shell com sintaxe tipo
bash sobre as APIs reais do sistema — PiOSFS v4, rede,
janelas e aplicativos. O que o sistema não tem (processos
Unix, sinais POSIX, datas no PiOSFS) é dito como limite,
nunca simulado.

O prompt é `usuário@PiOS:~/pasta$`. Escreva `help` para a
lista de comandos e `help <comando>` para o detalhe de cada
um; `man <comando>` faz o mesmo.

## Sintaxe

- Listas: `;`, `&&`, `||`, `&` (fundo), `!`, `{ ...; }` e
  `( ... )` em subshell.
- Pipes `|` e redireções `>`, `>>`, `<`, `2>`, `2>>`,
  `2>&1`, `1>`, `&>`, `&>>` e `<<<palavra`. Sem heredoc.
- Variáveis: `$VAR`, `${VAR}`, `${#VAR}`, `${VAR:-padrão}`,
  `${VAR:=padrão}`, `${VAR:+alt}`, `${VAR:?mensagem}`,
  `${VAR#padrão}`, `${VAR%padrão}`, `$?`, `$$`, `$!`, `$#`,
  `$@`, `$*`, `$0`..`$9`; atribuição `VAR=valor`, `export`,
  `unset`, `set`, `alias`/`unalias`.
- Aritmética `$((...))`, comando `((...))` e `let`.
- Substituição de comando `$(...)` e `` `...` ``.
- Curingas `*`, `?`, `[abc]`, `[!abc]`, `[a-z]` contra o
  PiOSFS; aspas simples/duplas, escapes e comentários `#`.
- `~`, `~/pasta`, `~usuário`, `~+`, `~-`.
- `if`/`elif`/`else`/`fi`, `for`/`do`/`done`,
  `while`/`until`, `case`/`esac`, funções
  `nome() { ...; }` com `local`, `return` e `shift`.
- `test`, `[ ... ]` e `[[ ... ]]` (inclui `==` com curinga
  e `=~` com expressão regular básica).
- Scripts `.pish`: `source arquivo.pish`, `. arquivo.pish`
  ou executar pelo caminho. Código de saída como no bash:
  0 ok, 1 erro, 2 uso/sintaxe, 126 não executável, 127 não
  encontrado, 130 Ctrl+C, 143 `kill`, 137 `kill -9`.

## Edição de linha

Histórico com setas cima/baixo, `!!`, `!n`, `!prefixo` e
Ctrl+R (busca reversa); completar com Tab (comandos e
caminhos); Ctrl+A/E/K/U/W/L/C/D, Home/End/Delete e
Ctrl+esquerda/direita. No Terminal, a saída fica num
histórico de rolagem de 48 KiB, sem cores ANSI — as
sequências de escape são retiradas, dito.

## Comandos (95 internos)

- **Arquivos**: `ls`, `cat`, `mkdir`, `rmdir`, `rm`, `cp`,
  `mv`, `touch`, `stat`, `du`, `df`, `find`, `pwd`, `cd`,
  `pushd`, `popd`, `dirs`, `chmod`, `chown`, `ln`, `zip`,
  `unzip` (ZIP com DEFLATE próprio; ver limites).
- **Texto**: `echo`, `printf`, `grep`, `wc`, `head`, `tail`,
  `sort`, `uniq`, `tee`, `cut`, `tr`, `basename`, `dirname`,
  `rev`, `seq`, `xargs`.
- **Shell**: `help`, `man`, `history`, `clear`, `exit`,
  `logout`, `export`, `env`, `printenv`, `unset`, `set`,
  `alias`, `unalias`, `type`, `which`, `command`, `eval`,
  `source`, `.`, `read`, `shift`, `local`, `declare`,
  `typeset`, `let`, `return`, `break`, `continue`, `test`,
  `[`, `true`, `false`, `:`, `exec`, `umask`.
- **Sistema**: `whoami`, `hostname`, `uname`, `id`, `date`,
  `uptime`, `free`, `ps`, `sleep`, `open` (abre aplicativo
  ou arquivo), `apps` (lista os aplicativos).
- **Rede**: `ping`, `ifconfig`, `ip`.
- **Trabalhos**: `jobs`, `fg`, `bg`, `wait`, `disown`,
  `kill` — cooperativos, ver limites.

Na consola série, os comandos de diagnóstico de sempre
(`gui`, `net`, `wifi`, `bt`, `nucleo`, `heap`, `tarefas`,
`ntp`, `usbgadget`, `log`, `placa`, `info`, `reboot`,
`halt`, entre outros) continuam acessíveis ao lado da pish.
A shell do SSH é outra, mais pequena — ver
[`SSH.md`](SSH.md).

## ZIP

`zip` e `unzip` usam um motor ZIP/DEFLATE próprio
(`zip.S`), o mesmo do Gerenciador de arquivos (comprimir e
extrair pelo menu). Formato clássico, métodos *store* e
*deflate*, CRC verificado e nomes inseguros (`../`,
absolutos) recusados na extração. No Gerenciador: arquivo
ZIP até 1 MiB, dados totais até 1 MiB e até 128 entradas.

## Limites (honesto)

- **Sem processos Unix**: trabalhos em fundo são
  cooperativos — `sleep` em fundo corre por prazo, outros
  comandos correm no próximo momento livre da interface;
  Ctrl+Z suspende `sleep`/`ping` em frente. Sem sinais
  POSIX reais; `trap` e `getopts` não são suportados.
- **Sem arrays**, sem heredoc, sem substituição de processo
  `<(...)`.
- **PiOSFS sem datas**: `ls -l` não mostra data, `touch` não
  atualiza hora e `test -nt`/`-ot` não são suportados. Modo
  e dono ficam gravados mas não são impostos pelo sistema
  de arquivos — `chmod`/`chown` dizem isso. Sem ligações
  simbólicas: `ln` não cria ligações no PiOSFS.
- Tetos: linha de 512 B, 128 argumentos, captura de
  pipe/redireção/substituição de 32 KiB por nível (`cat`
  direto, sem captura, não tem esse teto), script de
  32 KiB, 40 variáveis (nome até 31 B, valor até 159 B),
  histórico de 32, 8 trabalhos, 8 funções (corpo de 1 KiB)
  e 16 aliases.
- ZIP sem ZIP64 (arquivo e totais abaixo de ~4 GiB), sem
  vários discos, sem encriptação e só métodos *store* e
  *deflate*; outros casos devolvem erro claro.
- **Nada foi testado num Raspberry Pi real**: a prova é no
  PC, com o assembly a correr em emulação sobre um PiOSFS
  v4 real e rede/aplicativos simulados
  (`tools/test_pish.py`, `tools/test_zip.py`).

Desenvolvido por tiagoclc.
