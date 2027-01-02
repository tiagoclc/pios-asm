.section .text,"ax",@progbits
// ============================================================
// pish.S - pish: a shell propria do PiOS-ASM (v0.13, frente
// pish). 100% assembly AArch64, como o resto do sistema.
// NAO e bash e nao finge ser: e uma shell compativel no
// essencial (sintaxe tipo bash) sobre as APIs reais do PiOS:
// PiOSFS v4 (fs.S), rede (net.S), janelas/apps (apps.S),
// tarefas do nucleo (boot.S) e sessao (users.S). O que o
// sistema nao tem (processos Unix, sinais POSIX, mtime no
// PiOSFS, permissoes impostas por modo) e dito como limite,
// nunca simulado. Desenvolvido por tiagoclc.
//
// INTEGRACAO (feita pelo integrador na v0.13; este ficheiro
// nao edita boot.S nem apps.S):
//   1. boot.S: .include "zip.S", "zipfile.S" e "pish.S"
//      DEPOIS de pia.S (usa fs.S, net.S, apps.S, users.S e
//      boot.S: putc, uart_try_getc, usb_hotplug_poll,
//      heap_stats, sched_tasks...); terminal.S a seguir.
//      Makefile: zip.S zipfile.S pish.S nas dependencias.
//   2. Consola serie: trocar shell_loop/exec_command por
//      bl pish_repl  (prompt utilizador@PiOS:~$, edicao,
//      historico, Tab, Ctrl+C/D/Z/L/A/E/K/U/W/R...).
//      Comandos antigos da shell serie (gui, net, wifi, bt,
//      nucleo, heap, tarefas, ntp, eco, tcp, beep, som,
//      usbgadget, log, sdinfo, mbr, usb, placa, info,
//      reboot, halt) NAO sao reimplementados aqui: quem
//      integrar deve mante-los acessiveis (ex.: pish chama
//      um gancho opcional pish_set_legacy_hook com
//      fn(x0=linha)->w0 (0 nao tratou; >0 codigo+1)) ou migrar
//      cada um para builtin. Sem isso, perde-se acesso a
//      eles na serie - dito, nao escondido.
//   3. Terminal GUI (apps.S, app 0): deixar de ser janela
//      informativa e passar a: pish_init uma vez;
//      pish_set_output(cb) com cb(w0=carater) a acrescentar
//      ao scrollback; desenhar pish_prompt()+pish_line com
//      cursor em pish_cursor; cada tecla -> pish_feed_key
//      (codigos abaixo); Enter devolve PISH_FEED_EXEC e a
//      GUI chama pish_exec_line(pish_line) (a linha ja vem
//      com expansao !!/!n feita); a cada tick do loop GUI
//      chamar pish_jobs_poll; respeitar pish_clear_req
//      (Ctrl+L/clear) e pish_want_exit (exit/Ctrl+D).
//      pish_set_poll_hook(cb) com cb()->w0=tecla ou -1:
//      chamado durante sleep/ping/for/while para a GUI
//      bombear eventos e entregar Ctrl+C/Ctrl+Z sem bloquear
//      o ambiente. Sem hook, sleep/ping leem o UART.
//   4. Apps .pia: ainda NAO ha entradas pish na tabela API
//      de pia.S (nao editado aqui). Assinaturas prontas a
//      acrescentar a tabela (sdk/pios.h):
//        int  pish_exec(const char *linha);   // codigo saida
//        int  pish_run_script(const char *caminho);
//        const char *pish_cwd(void);
//        int  pish_last_status(void);
//      A saida vai para o callback registado; uma .pia que
//      queira capturar deve registar o seu com
//      pish_set_output antes e repor depois (sem isolamento:
//      e o modelo atual das .pia, dito em docs/PIA.md).
//   5. ping: net.S responde a echo request mas descarta
//      echo reply. Para o ping receber respostas, net.S
//      precisa de 5 linhas em net_disp_icmp: se type==0,
//      chamar pish_icmp_notify(w0=id, w1=seq, x2=src_ip_ptr)
//      e retornar. Sem isso o ping envia pedidos reais e
//      reporta "sem resposta" honestamente (nunca inventa
//      RTT). O teste tools/test_pish.py simula esse gancho.
//
// API PUBLICA:
//   pish_init            inicializa (cwd=casa do utilizador
//                        via users_home_path, variaveis
//                        HOME/USER/PWD/SHELL/HOSTNAME/PATH,
//                        historico/jobs limpos). Idempotente
//                        so na 1a vez por sessao: chamadas
//                        seguintes nao apagam estado (use
//                        pish_reset para forcar).
//   pish_reset           forca reinicializacao completa.
//   pish_repl            loop interativo UART/USB-CDC ate
//                        exit/Ctrl+D; devolve codigo de saida.
//   pish_exec_line       x0=linha -> w0=codigo de saida.
//                        Executa listas ; && || &, pipes,
//                        redirecoes, construtos, scripts.
//   pish_run_script      x0=caminho -> w0=codigo. Script
//                        .pish (ou sem extensao); $0=caminho,
//                        sem argumentos (com args: chamar
//                        pela linha de comando da pish).
//   pish_feed_key        w0=tecla -> w0=flags (abaixo).
//                        Edicao de linha completa p/ GUI.
//   pish_prompt          x0=buf w1=max -> w0=bytes escritos
//                        "utilizador@PiOS:~/pasta$ " (sem cor;
//                        a serie acrescenta ANSI). Em modo
//                        Ctrl+R devolve o prompt de busca.
//   pish_set_output      x0=fn(w0=carater) ou 0=putc.
//   pish_set_poll_hook   x0=fn()->w0 tecla/-1 ou 0=UART.
//   pish_set_legacy_hook x0=fn(x0=linha)->w0: 0 nao tratou,
//                        >0 codigo de saida + 1.
//   pish_jobs_poll       avanca jobs em fundo (sleep com
//                        prazo, fila cooperativa) e imprime
//                        notificacoes; chamar no idle.
//   pish_icmp_notify     w0=id w1=seq x2=src (gancho net.S).
//   pish_interrupt       pede interrupcao (Ctrl+C externo).
// Globais: pish_line[512], pish_cursor, pish_line_len,
//   pish_cwd[512], pish_last_status, pish_want_exit,
//   pish_exit_code, pish_clear_req, pish_searching (Ctrl+R),
//   pish_complete_list (candidatos do ultimo Tab, texto).
// Teclas pish_feed_key: ASCII/UTF-8 byte a byte, controlos
//   1..26 (Ctrl+A..Z), 8/127 backspace, 9 Tab, 10/13 Enter,
//   256 cima 257 baixo 258 esquerda 259 direita 260 Home
//   261 End 262 Delete 263 PgUp 264 PgDn 270 Ctrl+esquerda
//   271 Ctrl+direita, 300+letra = Alt+letra (b/f/d/y/.).
// Flags devolvidas: 1 redesenhar, 2 executar pish_line,
//   4 limpar tela, 8 sair (exit/Ctrl+D), 16 lista de
//   completacao em pish_complete_list p/ mostrar,
//   32 interrompido com Ctrl+C na edicao (linha limpa).
//
// SINTAXE (tipo bash, subconjunto honesto):
//   listas ;  &&  ||  &  !  { ...; }  ( ... ) subshell
//   pipes | (captura ate 32 KiB por estagio) e redirecoes
//   > >> < 2> 2>> 2>&1 1> &> &>> <<<palavra (sem heredoc)
//   variaveis $VAR ${VAR} ${#VAR} ${VAR:-def} ${VAR:=def}
//   ${VAR:+alt} ${VAR:?msg} ${VAR#pad} ${VAR%pad} $? $$ $!
//   $# $@ $* $0..$9, atribuicao VAR=valor, export/unset/set
//   expansao aritmetica $((...)) e comando ((...)) / let
//   substituicao de comando $(...) e `...` (profund. 4)
//   curingas * ? [abc] [!abc] [a-z] contra o PiOSFS
//   aspas '...' "..." escapes \x, comentarios #
//   ~ ~/pasta ~utilizador ~+ ~-, brace {a,b} {1..9} {01..09}
//   set -e/-x/-u basicos e set -o pipefail; printf %f decimal
//   if/elif/else/fi, for/do/done, while/until, case/esac,
//   funcoes nome() { ...; } com local/return/shift,
//   test/[ ] e [[ ]] (== com curinga, =~ regex basica)
//   historico !! !n !prefixo, Ctrl+R busca reversa
//   jobs: cmd & jobs fg bg kill wait (cooperativos: sem
//   processos Unix; sleep em fundo corre por prazo, outros
//   comandos correm no proximo pish_jobs_poll/idle - dito
//   em `help jobs`; Ctrl+Z suspende sleep/ping em frente)
// Codigos de saida tipo bash: 0 ok, 1 erro generico,
//   2 uso/sintaxe, 126 nao executavel, 127 nao encontrado,
//   128+sinais simulados: 130 Ctrl+C, 143 kill, 137 kill -9.
//
// LIMITES DITOS: linha 512 B; argv 128; captura pipe/
// redirecao/substituicao 32 KiB por nivel (cat direto sem
// captura nao tem esse teto); script 32 KiB; variaveis 40
// (nome 31 B, valor 159 B); historico 32; jobs 8; funcoes
// 8 (corpo 1 KiB); aliases 16; sem heredoc, sem process
// substitution <(...), sem arrays, sem trap/getopts, sem
// sinais POSIX reais, PiOSFS sem mtime (ls -l sem data,
// touch nao atualiza hora, test -nt/-ot nao suportado),
// modo/dono gravados mas nao impostos pelo fs (chmod/chown
// dizem isso), ln sem ligacoes no PiOSFS. Nada testado em
// Pi real: prova em tools/test_pish.py (Unicorn + PiOSFS
// real de mkfs.py, stubs de rede/apps/sessao).
// ============================================================

    .global pish_init, pish_reset, pish_repl, pish_exec_line
    .global pish_run_script, pish_feed_key, pish_prompt
    .global pish_set_output, pish_set_poll_hook
    .global pish_set_legacy_hook, pish_jobs_poll
    .global pish_icmp_notify, pish_interrupt, pish_putc
.equ PISH_LINE_MAX, 512
.equ PISH_HIST_N, 32
.equ PISH_VAR_N, 40
.equ PISH_VAR_SIZE, 208        // nome[32] valor[160] exp@192
.equ PISH_ALIAS_N, 16
.equ PISH_ALIAS_SIZE, 288      // nome[32] texto[256]
.equ PISH_FUNC_N, 8
.equ PISH_FUNC_SIZE, 1056      // nome[32] corpo[1024]
.equ PISH_JOB_N, 8
.equ PISH_JOB_SIZE, 640        // cmd[512] + campos @512..
.equ PISH_CAP_SIZE, 32768
.equ PISH_CAP_N, 8
.equ PISH_STDIN_N, 4
.equ PISH_EXEC_DEPTH, 5
.equ PISH_LIST_SIZE, 32768
.equ PISH_ARG_SIZE, 8192
.equ PISH_ARGV_MAX, 128
.equ PISH_PATH_MAX, 512

.equ PISH_FEED_REDRAW, 1
.equ PISH_FEED_EXEC, 2
.equ PISH_FEED_CLEAR, 4
.equ PISH_FEED_EXIT, 8
.equ PISH_FEED_LIST, 16

.equ PISH_KEY_UP, 256
.equ PISH_KEY_DOWN, 257
.equ PISH_KEY_LEFT, 258
.equ PISH_KEY_RIGHT, 259
.equ PISH_KEY_HOME, 260
.equ PISH_KEY_END, 261
.equ PISH_KEY_DEL, 262
.equ PISH_KEY_PGUP, 263
.equ PISH_KEY_PGDN, 264
.equ PISH_KEY_CLEFT, 270
.equ PISH_KEY_CRIGHT, 271

// Estados de job
.equ PISH_JOB_FREE, 0
.equ PISH_JOB_RUNNING, 1       // sleep com prazo / a correr
.equ PISH_JOB_QUEUED, 2        // espera pish_jobs_poll
.equ PISH_JOB_STOPPED, 3
.equ PISH_JOB_DONE, 4

// ---------- utilidades de string (preservam x19-x28) ----------
psh_strlen:                         // x0=str -> x0=len (preserva x2,x3)
    mov     x1, #0
1:  ldrb    w9, [x0, x1]
    cbz     w9, 2f
    add     x1, x1, #1
    b       1b
2:  mov     x0, x1
    ret

psh_streq:                          // x0=a x1=b -> w0=1/0
1:  ldrb    w2, [x0], #1
    ldrb    w3, [x1], #1
    cmp     w2, w3
    b.ne    9f
    cbnz    w2, 1b
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// psh_strieq: igual sem caso (ASCII) -> w0=1/0
psh_strieq:
1:  ldrb    w2, [x0], #1
    ldrb    w3, [x1], #1
    cmp     w2, #'A'
    b.lt    2f
    cmp     w2, #'Z'
    b.gt    2f
    add     w2, w2, #32
2:  cmp     w3, #'A'
    b.lt    3f
    cmp     w3, #'Z'
    b.gt    3f
    add     w3, w3, #32
3:  cmp     w2, w3
    b.ne    9f
    cbnz    w2, 1b
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// psh_startswith: x0=str x1=prefixo -> w0=1/0
psh_startswith:
1:  ldrb    w3, [x1], #1
    cbz     w3, 8f
    ldrb    w2, [x0], #1
    cmp     w2, w3
    b.ne    9f
    b       1b
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// psh_endswith: x0=str x1=sufixo -> w0=1/0
psh_endswith:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    bl      psh_strlen
    mov     x2, x0                  // len str
    mov     x0, x20
    bl      psh_strlen
    cmp     x0, x2
    b.gt    9f
    sub     x0, x2, x0
    add     x0, x19, x0
    mov     x1, x20
    bl      psh_streq
    b       8f
9:  mov     w0, #0
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_memcpy:                         // x0=dst x1=src x2=len
    mov     x3, #0
1:  cmp     x3, x2
    b.ge    2f
    ldrb    w4, [x1, x3]
    strb    w4, [x0, x3]
    add     x3, x3, #1
    b       1b
2:  ret

psh_memmove:                        // x0=dst x1=src x2=len
    cmp     x0, x1
    b.le    psh_memcpy
    mov     x3, x2
1:  cbz     x3, 2f
    sub     x3, x3, #1
    ldrb    w4, [x1, x3]
    strb    w4, [x0, x3]
    b       1b
2:  ret

psh_memset:                         // x0=dst w1=val x2=len
    mov     x3, #0
1:  cmp     x3, x2
    b.ge    2f
    strb    w1, [x0, x3]
    add     x3, x3, #1
    b       1b
2:  ret

// psh_strcpy_lim: x0=dst x1=src w2=max(incl NUL) -> x0=len
psh_strcpy_lim:
    mov     x3, #0
    sub     w2, w2, #1
1:  cmp     x3, x2
    b.ge    2f
    ldrb    w4, [x1, x3]
    cbz     w4, 2f
    strb    w4, [x0, x3]
    add     x3, x3, #1
    b       1b
2:  strb    wzr, [x0, x3]
    mov     x0, x3
    ret

// psh_strcat_lim: x0=dst x1=src w2=max -> x0=len total
psh_strcat_lim:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     w3, w2
    bl      psh_strlen
    sub     w2, w3, w0
    cmp     w2, #1
    b.le    9f
    add     x0, x19, x0
    mov     x1, x20
    bl      psh_strcpy_lim
    mov     x1, x0
    mov     x0, x19
    bl      psh_strlen
    b       8f
9:  mov     x0, x19
    bl      psh_strlen
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_is_space:                       // w0 -> w0=1/0 (espaco/tab)
    cmp     w0, #' '
    b.eq    8f
    cmp     w0, #9
    b.eq    8f
    cmp     w0, #13
    b.eq    8f
    mov     w0, #0
    ret
8:  mov     w0, #1
    ret

psh_is_name_start:                  // w0 -> w0=1/0
    cmp     w0, #'_'
    b.eq    8f
    cmp     w0, #'A'
    b.lt    9f
    cmp     w0, #'Z'
    b.le    8f
    cmp     w0, #'a'
    b.lt    9f
    cmp     w0, #'z'
    b.gt    9f
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

psh_is_name_char:                   // w0 -> w0=1/0
    cmp     w0, #'0'
    b.lt    psh_is_name_start
    cmp     w0, #'9'
    b.gt    psh_is_name_start
    mov     w0, #1
    ret

psh_is_digit:                       // w0 -> w0=1/0
    cmp     w0, #'0'
    b.lt    9f
    cmp     w0, #'9'
    b.gt    9f
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// psh_parse_i64: x0=str -> x0=valor, x1=fim, w2=1 se leu
// Aceita sinal, 0x hex, 0 octal (como bash em $(( ))).
psh_parse_i64:
    mov     x1, x0
    mov     x0, #0
    mov     w2, #0
    mov     w3, #1                  // sinal
    ldrb    w4, [x1]
    cmp     w4, #'-'
    b.ne    1f
    mov     w3, #-1
    add     x1, x1, #1
    b       2f
1:  cmp     w4, #'+'
    b.ne    2f
    add     x1, x1, #1
2:  ldrb    w4, [x1]
    cmp     w4, #'0'
    b.ne    5f
    ldrb    w4, [x1, #1]
    cmp     w4, #'x'
    b.eq    3f
    cmp     w4, #'X'
    b.ne    4f
3:  add     x1, x1, #2              // hex
31: ldrb    w4, [x1]
    cmp     w4, #'0'
    b.lt    9f
    cmp     w4, #'9'
    b.le    32f
    cmp     w4, #'a'
    b.lt    33f
    cmp     w4, #'f'
    b.gt    9f
    sub     w4, w4, #('a' - 10)
    b       34f
33: cmp     w4, #'A'
    b.lt    9f
    cmp     w4, #'F'
    b.gt    9f
    sub     w4, w4, #('A' - 10)
    b       34f
32: sub     w4, w4, #'0'
34: lsl     x0, x0, #4
    add     x0, x0, x4
    mov     w2, #1
    add     x1, x1, #1
    b       31b
4:  // octal se mais digitos, senao zero
    ldrb    w4, [x1, #1]
    cmp     w4, #'0'
    b.lt    5f
    cmp     w4, #'9'
    b.gt    5f
41: ldrb    w4, [x1]
    cmp     w4, #'0'
    b.lt    9f
    cmp     w4, #'7'
    b.gt    9f
    sub     w4, w4, #'0'
    lsl     x0, x0, #3
    add     x0, x0, x4
    mov     w2, #1
    add     x1, x1, #1
    b       41b
5:  ldrb    w4, [x1]                // decimal
    cmp     w4, #'0'
    b.lt    9f
    cmp     w4, #'9'
    b.gt    9f
    sub     w4, w4, #'0'
    mov     x5, #10
    madd    x0, x0, x5, x4
    mov     w2, #1
    add     x1, x1, #1
    b       5b
9:  cmp     w3, #0
    b.ge    91f
    neg     x0, x0
91: ret

// psh_atoi: x0=str -> x0=valor (0 se invalido)
psh_atoi:
    b       psh_parse_i64

// psh_fmt_i64: x0=valor x1=buf(>=24) -> x0=len
psh_fmt_i64:
    add     x2, x1, #23
    strb    wzr, [x2]
    mov     x3, x0
    cmp     x3, #0
    b.ge    1f
    neg     x3, x3
1:  cbnz    x3, 2f
    sub     x2, x2, #1
    mov     w4, #'0'
    strb    w4, [x2]
    b       4f
2:  mov     x5, #10
    udiv    x6, x3, x5
    msub    x7, x6, x5, x3
    add     w7, w7, #'0'
    sub     x2, x2, #1
    strb    w7, [x2]
    mov     x3, x6
    cbnz    x3, 2b
4:  mov     x9, #0
4:  cmp     x0, x9
    b.ge    5f
    sub     x2, x2, #1
    mov     w4, #'-'
    strb    w4, [x2]
5:  mov     x3, #0                  // mover p/ buf
6:  ldrb    w4, [x2, x3]
    strb    w4, [x1, x3]
    cbz     w4, 7f
    add     x3, x3, #1
    b       6b
7:  mov     x0, x3
    ret

// psh_fmt_u64: idem sem sinal
psh_fmt_u64:
    add     x2, x1, #23
    strb    wzr, [x2]
    mov     x3, x0
    cbnz    x3, 2f
    sub     x2, x2, #1
    mov     w4, #'0'
    strb    w4, [x2]
    b       4f
2:  mov     x5, #10
    udiv    x6, x3, x5
    msub    x7, x6, x5, x3
    add     w7, w7, #'0'
    sub     x2, x2, #1
    strb    w7, [x2]
    mov     x3, x6
    cbnz    x3, 2b
4:  mov     x3, #0
6:  ldrb    w4, [x2, x3]
    strb    w4, [x1, x3]
    cbz     w4, 7f
    add     x3, x3, #1
    b       6b
7:  mov     x0, x3
    ret

// ---------- relogio ----------
// pish_clock_ms e fraco: testes Unicorn definem relogio falso;
// no kernel usa o contador generico (como net_now_ms).
.weak pish_clock_ms
psh_now_ms:                         // -> x0=ms desde arranque
    adrp    x0, pish_clock_ms
    add     x0, x0, :lo12:pish_clock_ms
    cbz     x0, 1f
    br      x0
1:  mrs     x0, cntpct_el0
    mrs     x1, cntfrq_el0
    cbz     x1, 2f
    mov     x2, #1000
    mul     x0, x0, x2
    udiv    x0, x0, x1
    ret
2:  mov     x0, #0
    ret

// ---------- saida (callback / captura / erro) ----------
// Pilha de captura: entradas de 32 B {buf, len, max, tipo}
// tipo 0=stdout 1=stderr. pish_putc escreve no topo stdout
// se existir, senao no callback (ou putc do kernel).
// pish_eputc idem para stderr; sem captura de erro cai no
// stdout (terminal unico, como 2>&1 por omissao).
pish_set_output:
    adrp    x1, pish_out_cb
    add     x1, x1, :lo12:pish_out_cb
    str     x0, [x1]
    ret
pish_set_poll_hook:
    adrp    x1, pish_poll_cb
    add     x1, x1, :lo12:pish_poll_cb
    str     x0, [x1]
    ret
pish_set_legacy_hook:
    adrp    x1, pish_legacy_cb
    add     x1, x1, :lo12:pish_legacy_cb
    str     x0, [x1]
    ret

// psh_cap_push: x0=buf x1=max w2=tipo -> w0=0/-1
psh_cap_push:
    adrp    x3, psh_cap_depth
    add     x3, x3, :lo12:psh_cap_depth
    ldr     w4, [x3]
    cmp     w4, #PISH_CAP_N
    b.ge    9f
    adrp    x5, psh_cap_stack
    add     x5, x5, :lo12:psh_cap_stack
    add     x5, x5, w4, uxtw #4
    add     x5, x5, w4, uxtw #4
    str     x0, [x5]
    str     xzr, [x5, #8]
    str     x1, [x5, #16]
    str     w2, [x5, #24]
    add     w4, w4, #1
    str     w4, [x3]
    mov     w0, #0
    ret
9:  mov     w0, #-1
    ret

// psh_cap_pop -> x0=len capturado (buf fica com NUL)
psh_cap_pop:
    adrp    x3, psh_cap_depth
    add     x3, x3, :lo12:psh_cap_depth
    ldr     w4, [x3]
    cbz     w4, 9f
    sub     w4, w4, #1
    str     w4, [x3]
    adrp    x5, psh_cap_stack
    add     x5, x5, :lo12:psh_cap_stack
    add     x5, x5, w4, uxtw #4
    add     x5, x5, w4, uxtw #4
    ldr     x0, [x5]                // buf (0 = alias >&2/2>&1)
    ldr     x1, [x5, #8]            // len
    cbz     x0, 8f
    strb    wzr, [x0, x1]
8:
    mov     x0, x1
    ret
9:  mov     x0, #0
    ret

// psh_cap_top: w0=tipo -> x0=entrada ou 0
psh_cap_top:
    adrp    x3, psh_cap_depth
    add     x3, x3, :lo12:psh_cap_depth
    ldr     w4, [x3]
1:  cbz     w4, 9f
    sub     w4, w4, #1
    adrp    x5, psh_cap_stack
    add     x5, x5, :lo12:psh_cap_stack
    add     x5, x5, w4, uxtw #4
    add     x5, x5, w4, uxtw #4
    ldr     w6, [x5, #24]
    cmp     w0, #0
    b.ne    2f
    cmp     w6, #0
    b.eq    3f
    cmp     w6, #2
    b.ne    1b
    b       3f
2:  cmp     w6, #1
    b.eq    3f
    cmp     w6, #3
    b.ne    1b
3:
    mov     x0, x5
    ret
9:  mov     x0, #0
    ret

// psh_cap_putc: x0=entrada w1=carater
psh_cap_putc:
    ldr     x2, [x0, #8]            // len
    ldr     x3, [x0, #16]           // max
    sub     x3, x3, #1
    cmp     x2, x3
    b.ge    9f                      // trunca (limite dito)
    ldr     x4, [x0]
    strb    w1, [x4, x2]
    add     x2, x2, #1
    str     x2, [x0, #8]
9:  ret

pish_putc:                          // w0=carater (stdout)
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    mov     w0, #0
    bl      psh_cap_top
    cbz     x0, 1f
    ldr     w1, [x0, #24]
    cmp     w1, #2                  // 1>&2
    b.ne    3f
    mov     w0, w19
    bl      pish_eputc
    b       9f
3:
    mov     w1, w19
    bl      psh_cap_putc
    b       9f
1:  adrp    x0, pish_out_cb
    add     x0, x0, :lo12:pish_out_cb
    ldr     x0, [x0]
    cbz     x0, 2f
    mov     w0, w19
    adrp    x1, pish_out_cb
    add     x1, x1, :lo12:pish_out_cb
    ldr     x1, [x1]
    blr     x1
    b       9f
2:  mov     w0, w19
    bl      putc                    // consola serie/HDMI
9:  ldp     x19, x30, [sp], #16
    ret

pish_eputc:                         // w0=carater (stderr)
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    mov     w0, #1
    bl      psh_cap_top
    cbz     x0, 1f
    ldr     w1, [x0, #24]
    cmp     w1, #3                  // 2>&1
    b.ne    3f
    mov     w0, w19
    bl      pish_putc
    b       9f
3:
    mov     w1, w19
    bl      psh_cap_putc
    b       9f
1:  mov     w0, w19
    bl      psh_out_raw
9:  ldp     x19, x30, [sp], #16
    ret

// psh_out_raw: w0=carater direto no callback/putc
psh_out_raw:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    adrp    x1, pish_out_cb
    add     x1, x1, :lo12:pish_out_cb
    ldr     x1, [x1]
    cbz     x1, 2f
    mov     w0, w19
    blr     x1
    b       9f
2:  mov     w0, w19
    bl      putc
9:  ldp     x19, x30, [sp], #16
    ret

psh_print:                          // x0=str -> stdout
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
1:  ldrb    w0, [x19], #1
    cbz     w0, 9f
    bl      pish_putc
    b       1b
9:  ldp     x19, x30, [sp], #16
    ret

psh_eprint:                         // x0=str -> stderr
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
1:  ldrb    w0, [x19], #1
    cbz     w0, 9f
    bl      pish_eputc
    b       1b
9:  ldp     x19, x30, [sp], #16
    ret

psh_printn:                         // x0=buf x1=len
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
1:  cbz     x20, 9f
    ldrb    w0, [x19], #1
    bl      pish_putc
    sub     x20, x20, #1
    b       1b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_eprintn:                        // x0=buf x1=len -> stderr
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
1:  cbz     x20, 9f
    ldrb    w0, [x19], #1
    bl      pish_eputc
    sub     x20, x20, #1
    b       1b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_nl:
    stp     x29, x30, [sp, #-16]!
    mov     w0, #'\n'
    bl      pish_putc
    ldp     x29, x30, [sp], #16
    ret

psh_print_dec:                      // x0=com sinal
    stp     x19, x30, [sp, #-48]!
    mov     x1, sp
    add     x1, x1, #16
    bl      psh_fmt_i64
    add     x0, sp, #16
    bl      psh_print
    ldp     x19, x30, [sp], #48
    ret

psh_print_u64:                      // x0=sem sinal
    stp     x19, x30, [sp, #-48]!
    mov     x1, sp
    add     x1, x1, #16
    bl      psh_fmt_u64
    add     x0, sp, #16
    bl      psh_print
    ldp     x19, x30, [sp], #48
    ret

psh_print_pad2:                     // w0=0..99
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cmp     w19, #10
    b.ge    1f
    mov     w0, #'0'
    bl      pish_putc
1:  mov     x0, x19
    bl      psh_print_dec
    ldp     x19, x30, [sp], #16
    ret

psh_print_ip:                       // x0=ptr 4 bytes rede
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, #0
1:  cmp     w20, #4
    b.ge    9f
    cbz     w20, 2f
    mov     w0, #'.'
    bl      pish_putc
2:  ldrb    w0, [x19, x20]
    bl      psh_print_dec
    add     w20, w20, #1
    b       1b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_print_mac:                      // x0=ptr 6 bytes
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, #0
1:  cmp     w20, #6
    b.ge    9f
    cbz     w20, 2f
    mov     w0, #':'
    bl      pish_putc
2:  ldrb    w0, [x19, x20]
    lsr     w1, w0, #4
    and     w1, w1, #15
    cmp     w1, #10
    b.lt    3f
    add     w1, w1, #('a' - 10)
    b       4f
3:  add     w1, w1, #'0'
4:  mov     w0, w1
    bl      pish_putc
    ldrb    w0, [x19, x20]
    and     w0, w0, #15
    cmp     w0, #10
    b.lt    5f
    add     w0, w0, #('a' - 10)
    b       6f
5:  add     w0, w0, #'0'
6:  bl      pish_putc
    add     w20, w20, #1
    b       1b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// psh_err_cmd: x0=comando x1=mensagem -> "pish: cmd: msg\n"
psh_err_cmd:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    adrp    x0, psh_str_pish_colon
    add     x0, x0, :lo12:psh_str_pish_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    mov     x0, x20
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// psh_fs_err_text: -> x0=texto do fs_last_error
psh_fs_err_text:
    adrp    x0, fs_last_error
    add     x0, x0, :lo12:fs_last_error
    ldr     w0, [x0]
    cmp     w0, #10
    b.hi    9f
    adrp    x1, psh_fs_errs
    add     x1, x1, :lo12:psh_fs_errs
    ldr     x0, [x1, w0, uxtw #3]
    ret
9:  adrp    x0, psh_fs_err_x
    add     x0, x0, :lo12:psh_fs_err_x
    ret

// psh_err_path: x0=cmd x1=caminho -> erro com fs_last_error
psh_err_path:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    adrp    x0, psh_str_pish_colon
    add     x0, x0, :lo12:psh_str_pish_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    mov     x0, x20
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    bl      psh_fs_err_text
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- stdin (pilha de buffers) ----------
// Entradas 32 B {buf,len,pos,0}; buffers da piscina por
// profundidade. Sem entrada: stdin vazio (terminal: read
// le do teclado via hook; cat sem arquivo le stdin vazio
// em script e do teclado no interativo - ver builtin cat).
psh_stdin_push:                     // x0=buf x1=len -> w0=0/-1
    adrp    x3, psh_stdin_depth
    add     x3, x3, :lo12:psh_stdin_depth
    ldr     w4, [x3]
    cmp     w4, #PISH_STDIN_N
    b.ge    9f
    adrp    x5, psh_stdin_stack
    add     x5, x5, :lo12:psh_stdin_stack
    add     x5, x5, w4, uxtw #4
    add     x5, x5, w4, uxtw #4
    str     x0, [x5]
    str     x1, [x5, #8]
    str     xzr, [x5, #16]
    add     w4, w4, #1
    str     w4, [x3]
    mov     w0, #0
    ret
9:  mov     w0, #-1
    ret

psh_stdin_pop:
    adrp    x3, psh_stdin_depth
    add     x3, x3, :lo12:psh_stdin_depth
    ldr     w4, [x3]
    cbz     w4, 9f
    sub     w4, w4, #1
    str     w4, [x3]
9:  ret

// psh_stdin_cur -> x0=buf x1=len_restante x2=entrada ou 0
psh_stdin_cur:
    adrp    x3, psh_stdin_depth
    add     x3, x3, :lo12:psh_stdin_depth
    ldr     w4, [x3]
    cbz     w4, 9f
    sub     w4, w4, #1
    adrp    x5, psh_stdin_stack
    add     x5, x5, :lo12:psh_stdin_stack
    add     x5, x5, w4, uxtw #4
    add     x5, x5, w4, uxtw #4
    ldr     x0, [x5]
    ldr     x1, [x5, #16]           // pos
    add     x0, x0, x1
    ldr     x1, [x5, #8]
    ldr     x2, [x5, #16]
    sub     x1, x1, x2
    mov     x2, x5
    ret
9:  adrp    x0, psh_empty
    add     x0, x0, :lo12:psh_empty
    mov     x1, #0
    mov     x2, #0
    ret

// psh_stdin_consume: x0=n bytes
psh_stdin_consume:
    adrp    x3, psh_stdin_depth
    add     x3, x3, :lo12:psh_stdin_depth
    ldr     w4, [x3]
    cbz     w4, 9f
    sub     w4, w4, #1
    adrp    x5, psh_stdin_stack
    add     x5, x5, :lo12:psh_stdin_stack
    add     x5, x5, w4, uxtw #4
    add     x5, x5, w4, uxtw #4
    ldr     x1, [x5, #16]
    add     x1, x1, x0
    ldr     x2, [x5, #8]
    cmp     x1, x2
    b.le    1f
    mov     x1, x2
1:  str     x1, [x5, #16]
9:  ret

// psh_stdin_buf_for_depth -> x0=buffer da piscina (nivel
// atual de stdin) p/ pipes/redirecoes encherem
psh_stdin_pool_buf:
    adrp    x0, psh_stdin_depth
    add     x0, x0, :lo12:psh_stdin_depth
    ldr     w0, [x0]
    cmp     w0, #PISH_STDIN_N
    b.lt    1f
    mov     w0, #(PISH_STDIN_N - 1)
1:  mov     x1, #PISH_CAP_SIZE
    mul     x0, x0, x1
    adrp    x1, psh_stdin_pool
    add     x1, x1, :lo12:psh_stdin_pool
    add     x0, x0, x1
    ret

psh_cap_pool_buf:                   // -> x0=buffer captura livre
    adrp    x0, psh_cap_depth
    add     x0, x0, :lo12:psh_cap_depth
    ldr     w0, [x0]
    cmp     w0, #PISH_CAP_N
    b.lt    1f
    mov     w0, #(PISH_CAP_N - 1)
1:  mov     x1, #PISH_CAP_SIZE
    mul     x0, x0, x1
    adrp    x1, psh_cap_pool
    add     x1, x1, :lo12:psh_cap_pool
    add     x0, x0, x1
    ret

// ---------- variaveis ----------
// psh_var_find: x0=nome -> x0=entrada ou 0
psh_var_find:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, #0
1:  cmp     w20, #PISH_VAR_N
    b.ge    9f
    mov     x0, #PISH_VAR_SIZE
    mul     x0, x20, x0
    adrp    x1, psh_vars
    add     x1, x1, :lo12:psh_vars
    add     x0, x0, x1
    ldrb    w1, [x0]
    cbz     w1, 2f
    mov     x1, x19
    stp     x0, x20, [sp, #-16]!
    bl      psh_streq
    ldp     x1, x20, [sp], #16
    cbnz    w0, 8f
2:  add     w20, w20, #1
    b       1b
8:  mov     x0, x1
    b       7f
9:  mov     x0, #0
7:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// psh_var_get: x0=nome -> x0=valor ou "" (especiais incluidos
// em psh_expand_dollar; aqui so tabela + PWD/HOME vivos)
psh_var_get:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    adrp    x1, psh_str_PWD
    add     x1, x1, :lo12:psh_str_PWD
    bl      psh_streq
    cbnz    w0, 1f
    mov     x0, x19
    adrp    x1, psh_str_OLDPWD
    add     x1, x1, :lo12:psh_str_OLDPWD
    bl      psh_streq
    cbnz    w0, 2f
    mov     x0, x19
    bl      psh_var_find
    cbz     x0, 9f
    add     x0, x0, #32
    b       8f
1:  adrp    x0, pish_cwd
    add     x0, x0, :lo12:pish_cwd
    b       8f
2:  adrp    x0, pish_oldpwd
    add     x0, x0, :lo12:pish_oldpwd
    b       8f
9:  adrp    x0, psh_empty
    add     x0, x0, :lo12:psh_empty
8:  ldp     x19, x30, [sp], #16
    ret

// psh_var_set: x0=nome x1=valor w2=export(-1 manter) -> w0=0/-1
psh_var_set:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    // PWD/OLDPWD vivem nos buffers proprios
    adrp    x1, psh_str_PWD
    add     x1, x1, :lo12:psh_str_PWD
    bl      psh_streq
    cbnz    w0, 5f
    mov     x0, x19
    adrp    x1, psh_str_OLDPWD
    add     x1, x1, :lo12:psh_str_OLDPWD
    bl      psh_streq
    cbnz    w0, 6f
    mov     x0, x19
    bl      psh_var_find
    cbnz    x0, 3f
    // procurar livre
    mov     w22, #0
1:  cmp     w22, #PISH_VAR_N
    b.ge    9f
    mov     x0, #PISH_VAR_SIZE
    mul     x0, x22, x0
    adrp    x1, psh_vars
    add     x1, x1, :lo12:psh_vars
    add     x0, x0, x1
    ldrb    w1, [x0]
    cbz     w1, 2f
    add     w22, w22, #1
    b       1b
2:  strb    wzr, [x0, #192]         // export=0 novo
3:  mov     x22, x0                 // entrada
    mov     x1, x19
    mov     w2, #32
    bl      psh_strcpy_lim
    add     x0, x22, #32
    mov     x1, x20
    mov     w2, #160
    bl      psh_strcpy_lim
    cmp     w21, #0
    b.lt    8f
    strb    w21, [x22, #192]
    b       8f
5:  adrp    x0, pish_cwd
    add     x0, x0, :lo12:pish_cwd
    mov     x1, x20
    mov     w2, #PISH_PATH_MAX
    bl      psh_strcpy_lim
    b       8f
6:  adrp    x0, pish_oldpwd
    add     x0, x0, :lo12:pish_oldpwd
    mov     x1, x20
    mov     w2, #PISH_PATH_MAX
    bl      psh_strcpy_lim
8:  mov     w0, #0
    b       7f
9:  mov     w0, #-1
7:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_var_unset:                      // x0=nome -> w0=0/-1
    stp     x19, x30, [sp, #-16]!
    bl      psh_var_find
    cbz     x0, 9f
    strb    wzr, [x0]
    strb    wzr, [x0, #32]
    mov     w0, #0
    b       8f
9:  mov     w0, #-1
8:  ldp     x19, x30, [sp], #16
    ret

// ---------- parametros posicionais ----------
// psh_pos: 10 ponteiros ($0..$9) + psh_pos_argc ($# = argc-1
// util; guardamos contagem de $1..). Pilha de 4 niveis p/
// funcoes/scripts aninhados: guardar/restaurar 88 B.
psh_pos_save:                       // x0=destino 88 B
    adrp    x1, psh_pos
    add     x1, x1, :lo12:psh_pos
    mov     x2, #80
    stp     x0, x30, [sp, #-16]!
    bl      psh_memcpy
    ldp     x0, x30, [sp], #16
    adrp    x1, psh_pos_argc
    add     x1, x1, :lo12:psh_pos_argc
    ldr     w1, [x1]
    str     w1, [x0, #80]
    ret

psh_pos_restore:                    // x0=origem 88 B
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    adrp    x0, psh_pos
    add     x0, x0, :lo12:psh_pos
    mov     x1, x19
    mov     x2, #80
    bl      psh_memcpy
    ldr     w1, [x19, #80]
    adrp    x0, psh_pos_argc
    add     x0, x0, :lo12:psh_pos_argc
    str     w1, [x0]
    ldp     x19, x30, [sp], #16
    ret

// psh_pos_set: x0=argc x1=argv (argv[0]=$0)
psh_pos_set:
    mov     w2, #0
    adrp    x3, psh_pos
    add     x3, x3, :lo12:psh_pos
1:  cmp     w2, #10
    b.ge    2f
    cmp     w2, w0
    b.ge    3f
    ldr     x4, [x1, w2, uxtw #3]
    str     x4, [x3, w2, uxtw #3]
    add     w2, w2, #1
    b       1b
3:  adrp    x4, psh_empty
    add     x4, x4, :lo12:psh_empty
    str     x4, [x3, w2, uxtw #3]
    add     w2, w2, #1
    b       1b
2:  sub     w0, w0, #1
    cmp     w0, #0
    b.ge    4f
    mov     w0, #0
4:  adrp    x3, psh_pos_argc
    add     x3, x3, :lo12:psh_pos_argc
    str     w0, [x3]
    ret

// ---------- caminhos ----------
// psh_resolve: x0=caminho x1=out w2=max -> w0=0/-1
// Absoluto normalizado: junta cwd se relativo, resolve
// "." e ".." textualmente (o fs tambem resolve, mas o cwd
// logico precisa da forma canonica p/ prompt/pwd).
psh_resolve:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                 // entrada
    mov     x20, x1                 // out
    mov     w21, w2                 // max
    // tmp = caminho absoluto bruto em psh_path_tmp
    adrp    x22, psh_path_tmp
    add     x22, x22, :lo12:psh_path_tmp
    ldrb    w0, [x19]
    cmp     w0, #'/'
    b.eq    1f
    cbz     w0, 1f                  // vazio = cwd
    mov     x0, x22
    adrp    x1, pish_cwd
    add     x1, x1, :lo12:pish_cwd
    mov     w2, #PISH_PATH_MAX
    bl      psh_strcpy_lim
    mov     x0, x22
    adrp    x1, psh_str_slash
    add     x1, x1, :lo12:psh_str_slash
    mov     w2, #PISH_PATH_MAX
    bl      psh_strcat_lim
    mov     x0, x22
    mov     x1, x19
    mov     w2, #PISH_PATH_MAX
    bl      psh_strcat_lim
    b       2f
1:  cbz     w0, 11f
    mov     x0, x22
    mov     x1, x19
    mov     w2, #PISH_PATH_MAX
    bl      psh_strcpy_lim
    b       2f
11: mov     x0, x22
    adrp    x1, pish_cwd
    add     x1, x1, :lo12:pish_cwd
    mov     w2, #PISH_PATH_MAX
    bl      psh_strcpy_lim
2:  // normalizar componente a componente p/ out
    mov     w0, #'/'
    strb    w0, [x20]
    strb    wzr, [x20, #1]
    mov     x23, x22                // cursor tmp
3:  ldrb    w0, [x23]               // saltar '/'
    cmp     w0, #'/'
    b.ne    4f
    add     x23, x23, #1
    b       3b
4:  cbz     w0, 8f
    mov     x24, x23                // inicio componente
5:  ldrb    w0, [x23]
    cbz     w0, 6f
    cmp     w0, #'/'
    b.eq    6f
    add     x23, x23, #1
    b       5b
6:  sub     x2, x23, x24            // len componente
    cmp     x2, #1
    b.ne    61f
    ldrb    w0, [x24]
    cmp     w0, #'.'
    b.eq    3b
61: mov     x9, #2
61: cmp     x2, x9
    b.ne    62f
    ldrb    w0, [x24]
    cmp     w0, #'.'
    b.ne    62f
    ldrb    w0, [x24, #1]
    cmp     w0, #'.'
    b.ne    62f
    // "..": cortar ultimo componente de out
    mov     x0, x20
    bl      psh_strlen
    cmp     x0, #1
    b.le    3b                      // ja na raiz
    sub     x1, x0, #1
63: mov     x9, #0
63: cmp     x1, x9
    b.le    64f
    ldrb    w0, [x20, x1]
    cmp     w0, #'/'
    b.eq    64f
    sub     x1, x1, #1
    b       63b
64: mov     x9, #0
64: cmp     x1, x9
    b.gt    65f
    mov     x1, #1                  // fica "/"
65: strb    wzr, [x20, x1]
    b       3b
62: // acrescentar /componente (sem duplicar '/' da raiz)
    mov     x0, x20
    bl      psh_strlen
    cmp     x0, #1
    b.le    66f
    mov     x0, x20
    adrp    x1, psh_str_slash
    add     x1, x1, :lo12:psh_str_slash
    mov     w2, w21
    bl      psh_strcat_lim
66: mov     x0, x20
    bl      psh_strlen
    mov     x1, x0                  // pos escrita
    sub     x2, x23, x24            // len comp
    mov     x3, #0
67: cmp     x3, x2
    b.ge    68f
    add     x4, x1, x3
    sub     w5, w21, #1
    cmp     x4, x5
    b.ge    68f
    ldrb    w0, [x24, x3]
    strb    w0, [x20, x4]
    add     x3, x3, #1
    b       67b
68: add     x4, x1, x3
    strb    wzr, [x20, x4]
    b       3b
8:  mov     w0, #0
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_stat: x0=caminho(resolvido ou nao) x1=out288 -> w0=0/-1
psh_stat:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    mov     x19, x1
    add     x1, sp, #16             // nao: usar buffer global
    adrp    x1, psh_path_buf2
    add     x1, x1, :lo12:psh_path_buf2
    mov     w2, #PISH_PATH_MAX
    bl      psh_resolve
    adrp    x0, psh_path_buf2
    add     x0, x0, :lo12:psh_path_buf2
    mov     x1, x19
    bl      fs_stat_path
    ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #48
    ret

// psh_is_dir / psh_exists: x0=caminho -> w0=1/0
psh_is_dir:
    stp     x29, x30, [sp, #-16]!
    sub     sp, sp, #288
    mov     x1, sp
    bl      psh_stat
    cbnz    w0, 9f
    ldr     w0, [sp, #268]          // tipo
    cmp     w0, #1
    cset    w0, eq
    b       8f
9:  mov     w0, #0
8:  add     sp, sp, #288
    ldp     x29, x30, [sp], #16
    ret

psh_exists:
    stp     x29, x30, [sp, #-16]!
    sub     sp, sp, #288
    mov     x1, sp
    bl      psh_stat
    cmp     w0, #0
    cset    w0, eq
    add     sp, sp, #288
    ldp     x29, x30, [sp], #16
    ret

// psh_basename: x0=caminho -> x0=ultimo componente (no sitio)
psh_basename:
    mov     x1, x0
    mov     x2, x0
1:  ldrb    w3, [x1], #1
    cbz     w3, 2f
    cmp     w3, #'/'
    b.ne    1b
    mov     x2, x1
    b       1b
2:  mov     x0, x2
    ret

// ---------- inicializacao / prompt ----------
pish_init:
    adrp    x0, psh_inited
    add     x0, x0, :lo12:psh_inited
    ldr     w0, [x0]
    cbnz    w0, 9f
    b       pish_reset
9:  ret

pish_reset:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    // limpar tabelas
    adrp    x0, psh_vars
    add     x0, x0, :lo12:psh_vars
    mov     w1, #0
    mov     x2, #(PISH_VAR_N * PISH_VAR_SIZE)
    bl      psh_memset
    adrp    x0, psh_aliases
    add     x0, x0, :lo12:psh_aliases
    mov     w1, #0
    mov     x2, #(PISH_ALIAS_N * PISH_ALIAS_SIZE)
    bl      psh_memset
    adrp    x0, psh_funcs
    add     x0, x0, :lo12:psh_funcs
    mov     w1, #0
    mov     x2, #(PISH_FUNC_N * PISH_FUNC_SIZE)
    bl      psh_memset
    adrp    x0, psh_jobs
    add     x0, x0, :lo12:psh_jobs
    mov     w1, #0
    mov     x2, #(PISH_JOB_N * PISH_JOB_SIZE)
    bl      psh_memset
    adrp    x0, psh_history
    add     x0, x0, :lo12:psh_history
    mov     w1, #0
    mov     x2, #(PISH_HIST_N * PISH_LINE_MAX)
    bl      psh_memset
    adrp    x0, psh_hist_count
    add     x0, x0, :lo12:psh_hist_count
    str     wzr, [x0]
    adrp    x0, psh_hist_nav
    add     x0, x0, :lo12:psh_hist_nav
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    strb    wzr, [x0]
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    str     wzr, [x0]
    adrp    x0, pish_line_len
    add     x0, x0, :lo12:pish_line_len
    str     wzr, [x0]
    adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    str     wzr, [x0]
    adrp    x0, pish_want_exit
    add     x0, x0, :lo12:pish_want_exit
    str     wzr, [x0]
    adrp    x0, pish_clear_req
    add     x0, x0, :lo12:pish_clear_req
    str     wzr, [x0]
    adrp    x0, psh_job_seq
    add     x0, x0, :lo12:psh_job_seq
    str     wzr, [x0]
    adrp    x0, psh_last_bg_pid
    add     x0, x0, :lo12:psh_last_bg_pid
    str     wzr, [x0]
    adrp    x0, psh_cap_depth
    add     x0, x0, :lo12:psh_cap_depth
    str     wzr, [x0]
    adrp    x0, psh_stdin_depth
    add     x0, x0, :lo12:psh_stdin_depth
    str     wzr, [x0]
    adrp    x0, psh_exec_depth
    add     x0, x0, :lo12:psh_exec_depth
    str     wzr, [x0]
    adrp    x0, psh_interrupt_flag
    add     x0, x0, :lo12:psh_interrupt_flag
    str     wzr, [x0]
    adrp    x0, psh_suspend_flag
    add     x0, x0, :lo12:psh_suspend_flag
    str     wzr, [x0]
    adrp    x0, pish_searching
    add     x0, x0, :lo12:pish_searching
    str     wzr, [x0]
    // casa do utilizador
    adrp    x0, psh_home
    add     x0, x0, :lo12:psh_home
    mov     w1, #256
    bl      users_home_path         // "Usuario/<login>" UTF-8
    cmp     w0, #0
    b.ge    1f
    adrp    x0, psh_home
    add     x0, x0, :lo12:psh_home
    adrp    x1, psh_str_slash
    add     x1, x1, :lo12:psh_str_slash
    mov     w2, #256
    bl      psh_strcpy_lim
1:  // psh_home absoluto
    adrp    x0, psh_home
    add     x0, x0, :lo12:psh_home
    ldrb    w0, [x0]
    cmp     w0, #'/'
    b.eq    2f
    adrp    x0, psh_path_tmp
    add     x0, x0, :lo12:psh_path_tmp
    adrp    x1, psh_str_slash
    add     x1, x1, :lo12:psh_str_slash
    mov     w2, #PISH_PATH_MAX
    bl      psh_strcpy_lim
    adrp    x0, psh_path_tmp
    add     x0, x0, :lo12:psh_path_tmp
    adrp    x1, psh_home
    add     x1, x1, :lo12:psh_home
    mov     w2, #PISH_PATH_MAX
    bl      psh_strcat_lim
    adrp    x0, psh_home
    add     x0, x0, :lo12:psh_home
    adrp    x1, psh_path_tmp
    add     x1, x1, :lo12:psh_path_tmp
    mov     w2, #256
    bl      psh_strcpy_lim
2:  adrp    x0, pish_cwd
    add     x0, x0, :lo12:pish_cwd
    adrp    x1, psh_home
    add     x1, x1, :lo12:psh_home
    mov     w2, #PISH_PATH_MAX
    bl      psh_strcpy_lim
    adrp    x0, pish_oldpwd
    add     x0, x0, :lo12:pish_oldpwd
    strb    wzr, [x0]
    // variaveis de ambiente
    adrp    x0, psh_str_HOME
    add     x0, x0, :lo12:psh_str_HOME
    adrp    x1, psh_home
    add     x1, x1, :lo12:psh_home
    mov     w2, #1
    bl      psh_var_set
    adrp    x0, psh_str_USER
    add     x0, x0, :lo12:psh_str_USER
    adrp    x1, session_name
    add     x1, x1, :lo12:session_name
    ldrb    w0, [x1]
    cbnz    w0, 3f
    adrp    x1, psh_str_guard
    add     x1, x1, :lo12:psh_str_guard
3:  adrp    x0, psh_str_USER
    add     x0, x0, :lo12:psh_str_USER
    mov     w2, #1
    bl      psh_var_set
    adrp    x0, psh_str_LOGNAME
    add     x0, x0, :lo12:psh_str_LOGNAME
    adrp    x1, psh_str_USER
    add     x1, x1, :lo12:psh_str_USER
    bl      psh_var_get
    mov     x1, x0
    adrp    x0, psh_str_LOGNAME
    add     x0, x0, :lo12:psh_str_LOGNAME
    mov     w2, #1
    bl      psh_var_set
    adrp    x0, psh_str_SHELL
    add     x0, x0, :lo12:psh_str_SHELL
    adrp    x1, psh_str_shell_path
    add     x1, x1, :lo12:psh_str_shell_path
    mov     w2, #1
    bl      psh_var_set
    adrp    x0, psh_str_HOSTNAME
    add     x0, x0, :lo12:psh_str_HOSTNAME
    adrp    x1, psh_str_PiOS
    add     x1, x1, :lo12:psh_str_PiOS
    mov     w2, #1
    bl      psh_var_set
    adrp    x0, psh_str_PATH
    add     x0, x0, :lo12:psh_str_PATH
    adrp    x1, psh_str_path_val
    add     x1, x1, :lo12:psh_str_path_val
    mov     w2, #1
    bl      psh_var_set
    adrp    x0, psh_str_LANG
    add     x0, x0, :lo12:psh_str_LANG
    adrp    x1, psh_str_lang_val
    add     x1, x1, :lo12:psh_str_lang_val
    mov     w2, #1
    bl      psh_var_set
    adrp    x0, psh_str_PISH_VERSION
    add     x0, x0, :lo12:psh_str_PISH_VERSION
    adrp    x1, psh_str_version
    add     x1, x1, :lo12:psh_str_version
    mov     w2, #0
    bl      psh_var_set
    adrp    x0, psh_str_PS1
    add     x0, x0, :lo12:psh_str_PS1
    adrp    x1, psh_str_ps1_val
    add     x1, x1, :lo12:psh_str_ps1_val
    mov     w2, #0
    bl      psh_var_set
    // $0 = pish, sem parametros
    sub     sp, sp, #16
    adrp    x0, psh_str_pish
    add     x0, x0, :lo12:psh_str_pish
    str     x0, [sp]
    mov     x0, #1
    mov     x1, sp
    bl      psh_pos_set
    add     sp, sp, #16
    adrp    x0, psh_inited
    add     x0, x0, :lo12:psh_inited
    mov     w1, #1
    str     w1, [x0]
    ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #48
    ret

// pish_prompt: x0=buf w1=max -> w0=len
pish_prompt:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    strb    wzr, [x19]
    adrp    x0, pish_searching
    add     x0, x0, :lo12:pish_searching
    ldr     w0, [x0]
    cbz     w0, 1f
    // (reverse-i-search)`consulta': linha
    mov     x0, x19
    adrp    x1, psh_str_rsearch1
    add     x1, x1, :lo12:psh_str_rsearch1
    mov     w2, w20
    bl      psh_strcpy_lim
    mov     x0, x19
    adrp    x1, psh_search_query
    add     x1, x1, :lo12:psh_search_query
    mov     w2, w20
    bl      psh_strcat_lim
    mov     x0, x19
    adrp    x1, psh_str_rsearch2
    add     x1, x1, :lo12:psh_str_rsearch2
    mov     w2, w20
    bl      psh_strcat_lim
    b       8f
1:  mov     x0, x19
    adrp    x1, session_name
    add     x1, x1, :lo12:session_name
    ldrb    w0, [x1]
    cbnz    w0, 2f
    adrp    x1, psh_str_guard
    add     x1, x1, :lo12:psh_str_guard
2:  mov     x0, x19
    mov     w2, w20
    bl      psh_strcpy_lim
    mov     x0, x19
    adrp    x1, psh_str_at_pios
    add     x1, x1, :lo12:psh_str_at_pios
    mov     w2, w20
    bl      psh_strcat_lim
    // cwd com ~ para casa
    adrp    x0, pish_cwd
    add     x0, x0, :lo12:pish_cwd
    adrp    x1, psh_home
    add     x1, x1, :lo12:psh_home
    bl      psh_streq
    cbnz    w0, 5f
    adrp    x0, pish_cwd
    add     x0, x0, :lo12:pish_cwd
    adrp    x1, psh_home
    add     x1, x1, :lo12:psh_home
    bl      psh_startswith
    cbz    w0, 6f
    adrp    x0, psh_home
    add     x0, x0, :lo12:psh_home
    bl      psh_strlen
    adrp    x1, pish_cwd
    add     x1, x1, :lo12:pish_cwd
    ldrb    w2, [x1, x0]
    cmp     w2, #'/'
    b.ne    6f
    mov     x0, x19
    adrp    x1, psh_str_tilde
    add     x1, x1, :lo12:psh_str_tilde
    mov     w2, w20
    bl      psh_strcat_lim
    adrp    x0, psh_home
    add     x0, x0, :lo12:psh_home
    bl      psh_strlen
    adrp    x1, pish_cwd
    add     x1, x1, :lo12:pish_cwd
    add     x1, x1, x0
    mov     x0, x19
    mov     w2, w20
    bl      psh_strcat_lim
    b       7f
5:  mov     x0, x19
    adrp    x1, psh_str_tilde
    add     x1, x1, :lo12:psh_str_tilde
    mov     w2, w20
    bl      psh_strcat_lim
    b       7f
6:  mov     x0, x19
    adrp    x1, pish_cwd
    add     x1, x1, :lo12:pish_cwd
    mov     w2, w20
    bl      psh_strcat_lim
7:  mov     x0, x19
    adrp    x1, psh_str_dollar_sp
    add     x1, x1, :lo12:psh_str_dollar_sp
    mov     w2, w20
    bl      psh_strcat_lim
8:  mov     x0, x19
    bl      psh_strlen
    ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #48
    ret

pish_interrupt:
    adrp    x0, psh_interrupt_flag
    add     x0, x0, :lo12:psh_interrupt_flag
    mov     w1, #1
    str     w1, [x0]
    ret

// psh_poll_key -> w0=tecla ou -1 (hook GUI ou UART+net)
psh_poll_key:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, pish_poll_cb
    add     x0, x0, :lo12:pish_poll_cb
    ldr     x0, [x0]
    cbz     x0, 1f
    blr     x0
    b       9f
1:  bl      net_poll
    bl      usb_hotplug_poll
    bl      uart_try_getc
9:  ldp     x29, x30, [sp], #16
    ret

// psh_check_interrupt_key: w0=tecla -> w0=1 se Ctrl+C,
// 2 se Ctrl+Z (poe flags), 0 resto
psh_check_interrupt_key:
    cmp     w0, #3                  // Ctrl+C
    b.ne    1f
    adrp    x0, psh_interrupt_flag
    add     x0, x0, :lo12:psh_interrupt_flag
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #1
    ret
1:  cmp     w0, #26                 // Ctrl+Z
    b.ne    2f
    adrp    x0, psh_suspend_flag
    add     x0, x0, :lo12:psh_suspend_flag
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #2
    ret
2:  mov     w0, #0
    ret

// ---------- curingas (glob) ----------
// psh_glob_match: x0=padrao x1=texto -> w0=1/0
// * ? [abc] [!abc] [a-z] \x
psh_glob_match:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // padrao
    mov     x20, x1                 // texto
1:  ldrb    w0, [x19]
    cbz     w0, 2f
    cmp     w0, #'*'
    b.eq    3f
    ldrb    w1, [x20]
    cbz     w1, 9f
    cmp     w0, #'?'
    b.eq    4f
    cmp     w0, #'['
    b.eq    5f
    cmp     w0, #'\\'
    b.ne    6f
    ldrb    w0, [x19, #1]
    cbz     w0, 9f
    add     x19, x19, #1
6:  cmp     w0, w1
    b.ne    9f
4:  add     x19, x19, #1
    add     x20, x20, #1
    b       1b
2:  ldrb    w0, [x20]
    cmp     w0, #0
    cset    w0, eq
    b       8f
3:  // *: saltar * repetidos, tentar resto em cada posicao
    add     x19, x19, #1
    ldrb    w0, [x19]
    cmp     w0, #'*'
    b.eq    3b
    cbz     w0, 7f                  // * no fim: casa tudo
    mov     x21, x20
31: mov     x0, x19
    mov     x1, x21
    bl      psh_glob_match
    cbnz    w0, 7f
    ldrb    w0, [x21]
    cbz     w0, 9f
    add     x21, x21, #1
    b       31b
7:  mov     w0, #1
    b       8f
5:  // [conjunto]
    add     x19, x19, #1
    mov     w21, #0                 // negacao
    ldrb    w0, [x19]
    cmp     w0, #'!'
    b.eq    51f
    cmp     w0, #'^'
    b.ne    52f
51: mov     w21, #1
    add     x19, x19, #1
52: mov     w22, #0                 // casou?
    ldrb    w0, [x19]
    cmp     w0, #']'                // ] literal primeiro
    b.ne    53f
    cmp     w1, #']'
    b.ne    54f
    mov     w22, #1
54: add     x19, x19, #1
53: ldrb    w0, [x19]
    cbz     w0, 9f
    cmp     w0, #']'
    b.eq    57f
    ldrb    w2, [x19, #1]
    cmp     w2, #'-'
    b.ne    55f
    ldrb    w2, [x19, #2]
    cbz     w2, 55f
    cmp     w2, #']'
    b.eq    55f
    cmp     w1, w0
    b.lt    56f
    cmp     w1, w2
    b.gt    56f
    mov     w22, #1
56: add     x19, x19, #3
    b       53b
55: cmp     w1, w0
    b.ne    58f
    mov     w22, #1
58: add     x19, x19, #1
    b       53b
57: add     x19, x19, #1            // passar ]
    eor     w22, w22, w21
    cbz     w22, 9f
    add     x20, x20, #1
    b       1b
9:  mov     w0, #0
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- regex basica (grep / =~) ----------
// . * + ? [..] ^ $ \x ; procura em qualquer posicao.
// psh_regex_here: x0=padrao x1=texto -> w0=1/0 (ancorado)
psh_regex_here:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
1:  ldrb    w0, [x19]
    cbz     w0, 7f
    cmp     w0, #'$'
    b.ne    2f
    ldrb    w0, [x19, #1]
    cbnz    w0, 2f
    ldrb    w0, [x20]
    cmp     w0, #0
    cset    w0, eq
    b       8f
2:  // quantificador a seguir?
    mov     x21, x19                // fim do atomo
    cmp     w0, #'\\'
    b.ne    21f
    add     x21, x21, #1
    b       22f
21: cmp     w0, #'['
    b.ne    22f
    add     x21, x21, #1
    ldrb    w0, [x21]
    cmp     w0, #'^'
    b.ne    23f
    add     x21, x21, #1
23: ldrb    w0, [x21]
    cbz     w0, 9f
    add     x21, x21, #1
    cmp     w0, #']'
    b.ne    23b
    sub     x21, x21, #1
22: add     x21, x21, #1            // depois do atomo
    ldrb    w22, [x21]              // quantificador?
    cmp     w22, #'*'
    b.eq    3f
    cmp     w22, #'+'
    b.eq    3f
    cmp     w22, #'?'
    b.eq    3f
    // atomo simples
    mov     x0, x19
    mov     x1, x20
    bl      psh_regex_atom
    cbz     w0, 9f
    mov     x19, x21
    add     x20, x20, #1
    b       1b
3:  // repeticao gulosa com retrocesso
    mov     w23, #0                 // contagem
    mov     x24, x20
31: mov     x0, x19
    mov     x1, x24
    bl      psh_regex_atom
    cbz     w0, 32f
    add     x24, x24, #1
    add     w23, w23, #1
    cmp     w22, #'?'
    b.eq    32f
    b       31b
32: cmp     w22, #'+'
    b.ne    33f
    cbz     w23, 9f
33: // tentar resto com k = contagem .. 0
    add     x0, x21, #1
    mov     x1, x24
    bl      psh_regex_here
    cbnz    w0, 7f
    cbz     w23, 9f
    sub     w23, w23, #1
    sub     x24, x24, #1
    b       33b
7:  mov     w0, #1
    b       8f
9:  mov     w0, #0
8:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_regex_atom: x0=padrao x1=texto -> w0=1 se 1 carater casa
psh_regex_atom:
    ldrb    w2, [x1]
    cbz     w2, 9f
    ldrb    w0, [x0]
    cmp     w0, #'.'
    b.eq    7f
    cmp     w0, #'\\'
    b.ne    1f
    ldrb    w0, [x0, #1]
    cmp     w0, #'d'
    b.ne    11f
    cmp     w2, #'0'
    b.lt    9f
    cmp     w2, #'9'
    b.gt    9f
    b       7f
11: cmp     w0, #'w'
    b.ne    12f
    cmp     w2, #'_'
    b.eq    7f
    cmp     w2, #'0'
    b.lt    9f
    cmp     w2, #'9'
    b.le    7f
    cmp     w2, #'A'
    b.lt    9f
    cmp     w2, #'Z'
    b.le    7f
    cmp     w2, #'a'
    b.lt    9f
    cmp     w2, #'z'
    b.gt    9f
    b       7f
12: cmp     w0, #'s'
    b.ne    13f
    cmp     w2, #' '
    b.eq    7f
    cmp     w2, #9
    b.eq    7f
    b       9f
13: cmp     w0, w2
    b.eq    7f
    b       9f
1:  cmp     w0, #'['
    b.ne    2f
    // reutilizar glob: construir padrao "[...]" ja esta em x0
    // mas glob exige fim de texto; testar com texto de 1 char
    stp     x19, x30, [sp, #-32]!
    sub     sp, sp, #272
    mov     x19, sp
    mov     w3, #0
14: ldrb    w4, [x0, x3]
    strb    w4, [x19, x3]
    add     x3, x3, #1
    cmp     w4, #']'
    b.eq    15f
    cmp     x3, #250
    b.lt    14b
15: strb    wzr, [x19, x3]
    strb    w2, [x19, #256]
    strb    wzr, [x19, #257]
    mov     x0, x19
    add     x1, x19, #256
    bl      psh_glob_match
    add     sp, sp, #272
    ldp     x19, x30, [sp], #32
    ret
2:  cmp     w0, w2
    b.eq    7f
9:  mov     w0, #0
    ret
7:  mov     w0, #1
    ret

// psh_regex_match: x0=padrao x1=texto -> w0=1/0
psh_regex_match:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    ldrb    w0, [x19]
    cmp     w0, #'^'
    b.ne    1f
    add     x0, x19, #1
    mov     x1, x20
    bl      psh_regex_here
    b       8f
1:  mov     x0, x19
    mov     x1, x20
    bl      psh_regex_here
    cbnz    w0, 8f
    ldrb    w0, [x20]
    cbz     w0, 8f
    add     x20, x20, #1
    b       1b
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- aritmetica $((...)) ----------
// Parser recursivo; psh_arith_ptr cursor, psh_arith_err.
psh_arith_skip:
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    ldr     x1, [x0]
1:  ldrb    w2, [x1]
    cmp     w2, #' '
    b.eq    2f
    cmp     w2, #9
    b.ne    3f
2:  add     x1, x1, #1
    b       1b
3:  str     x1, [x0]
    ret

// psh_arith_eval: x0=str -> x0=valor w1=erro(0/1)
psh_arith_eval:
    stp     x19, x30, [sp, #-16]!
    adrp    x1, psh_arith_ptr
    add     x1, x1, :lo12:psh_arith_ptr
    str     x0, [x1]
    adrp    x1, psh_arith_err
    add     x1, x1, :lo12:psh_arith_err
    str     wzr, [x1]
    adrp    x1, psh_arith_depth
    add     x1, x1, :lo12:psh_arith_depth
    str     wzr, [x1]
    bl      psh_arith_assign
    mov     x19, x0
    adrp    x0, psh_arith_err
    add     x0, x0, :lo12:psh_arith_err
    ldr     w1, [x0]
    mov     x0, x19
    ldp     x19, x30, [sp], #16
    ret

psh_arith_assign:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      psh_arith_skip
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    ldr     x19, [x0]               // possivel nome
    ldrb    w0, [x19]
    bl      psh_is_name_start
    cbz     w0, 5f
    mov     x20, x19
1:  ldrb    w0, [x20]
    bl      psh_is_name_char
    cbz     w0, 2f
    add     x20, x20, #1
    b       1b
2:  mov     x21, x20                // saltar espacos
21: ldrb    w0, [x21]
    cmp     w0, #' '
    b.ne    22f
    add     x21, x21, #1
    b       21b
22: ldrb    w0, [x21]
    cmp     w0, #'='
    b.eq    3f
    // op= : + - * / % & | ^
    cmp     w0, #'+'
    b.eq    23f
    cmp     w0, #'-'
    b.eq    23f
    cmp     w0, #'*'
    b.eq    23f
    cmp     w0, #'/'
    b.eq    23f
    cmp     w0, #'%'
    b.eq    23f
    cmp     w0, #'&'
    b.eq    23f
    cmp     w0, #'|'
    b.eq    23f
    cmp     w0, #'^'
    b.ne    5f
23: ldrb    w1, [x21, #1]
    cmp     w1, #'='
    b.ne    5f
    mov     w22, w0                 // operador composto
    add     x21, x21, #2
    b       4f
3:  ldrb    w1, [x21, #1]
    cmp     w1, #'='               // == nao e atribuicao
    b.eq    5f
    mov     w22, #0
    add     x21, x21, #1
4:  // nome em [x19,x20), cursor apos =
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    str     x21, [x0]
    sub     sp, sp, #64             // nome copiado
    sub     x2, x20, x19
    cmp     x2, #31
    b.le    41f
    mov     x2, #31
41: mov     x0, sp
    mov     x1, x19
    bl      psh_memcpy
    strb    wzr, [sp, x2]
    bl      psh_arith_assign        // valor (assoc. direita)
    mov     x19, x0
    cbz     w22, 42f
    mov     x0, sp
    bl      psh_var_get
    bl      psh_parse_i64
    // x0=antigo x19=novo w22=op
    cmp     w22, #'+'
    b.ne    43f
    add     x19, x0, x19
    b       42f
43: cmp     w22, #'-'
    b.ne    44f
    sub     x19, x0, x19
    b       42f
44: cmp     w22, #'*'
    b.ne    45f
    mul     x19, x0, x19
    b       42f
45: cmp     w22, #'/'
    b.ne    46f
    cbz     x19, 47f
    sdiv    x19, x0, x19
    b       42f
46: cmp     w22, #'%'
    b.ne    48f
    cbz     x19, 47f
    sdiv    x1, x0, x19
    msub    x19, x1, x19, x0
    b       42f
48: cmp     w22, #'&'
    b.ne    49f
    and     x19, x0, x19
    b       42f
49: cmp     w22, #'|'
    b.ne    50f
    orr     x19, x0, x19
    b       42f
50: eor     x19, x0, x19
    b       42f
47: adrp    x0, psh_arith_err
    add     x0, x0, :lo12:psh_arith_err
    mov     w1, #1
    str     w1, [x0]
    mov     x19, #0
42: mov     x0, x19
    add     x1, sp, #32
    bl      psh_fmt_i64
    mov     x0, sp
    add     x1, sp, #32
    mov     w2, #-1
    bl      psh_var_set
    add     sp, sp, #64
    mov     x0, x19
    b       8f
5:  bl      psh_arith_ternary
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_arith_ternary:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      psh_arith_or
    mov     x19, x0
    bl      psh_arith_skip
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    ldr     x1, [x0]
    ldrb    w2, [x1]
    cmp     w2, #'?'
    b.ne    6f
    add     x1, x1, #1
    str     x1, [x0]
    bl      psh_arith_assign
    mov     x20, x0
    bl      psh_arith_skip
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    ldr     x1, [x0]
    ldrb    w2, [x1]
    cmp     w2, #':'
    b.ne    9f
    add     x1, x1, #1
    str     x1, [x0]
    bl      psh_arith_assign
    cbz     x19, 8f                 // falso: x0 = ramo else
    mov     x0, x20
    b       8f
6:  mov     x0, x19
    b       8f
9:  adrp    x0, psh_arith_err
    add     x0, x0, :lo12:psh_arith_err
    mov     w1, #1
    str     w1, [x0]
    mov     x0, #0
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// Niveis binarios: cada um chama o seguinte e dobra a esquerda.
.macro PSH_ARITH_LEVEL name, next
\name:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      \next
    mov     x19, x0
1:  bl      psh_arith_skip
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    ldr     x20, [x0]
    ldrb    w0, [x20]
    ldrb    w1, [x20, #1]
    bl      psh_arith_op_\name
    cbz     w0, 8f
    // w0=codigo op, w1=comprimento
    mov     w20, w0
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    ldr     x2, [x0]
    add     x2, x2, x1
    str     x2, [x0]
    bl      \next
    mov     x1, x0
    mov     x0, x19
    mov     w2, w20
    bl      psh_arith_combine
    mov     x19, x0
    b       1b
8:  mov     x0, x19
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
.endm

// Codigos de operador p/ psh_arith_combine
.equ PSH_OP_OR, 1
.equ PSH_OP_AND, 2
.equ PSH_OP_BITOR, 3
.equ PSH_OP_XOR, 4
.equ PSH_OP_BITAND, 5
.equ PSH_OP_EQ, 6
.equ PSH_OP_NE, 7
.equ PSH_OP_LT, 8
.equ PSH_OP_LE, 9
.equ PSH_OP_GT, 10
.equ PSH_OP_GE, 11
.equ PSH_OP_SHL, 12
.equ PSH_OP_SHR, 13
.equ PSH_OP_ADD, 14
.equ PSH_OP_SUB, 15
.equ PSH_OP_MUL, 16
.equ PSH_OP_DIV, 17
.equ PSH_OP_MOD, 18
.equ PSH_OP_POW, 19

// psh_arith_combine: x0=a x1=b w2=op -> x0
psh_arith_combine:
    cmp     w2, #PSH_OP_OR
    b.ne    1f
    orr     x0, x0, x1
    cmp     x0, #0
    cset    x0, ne
    ret
1:  cmp     w2, #PSH_OP_AND
    b.ne    2f
    cbz     x0, 21f
    cmp     x1, #0
    cset    x0, ne
    ret
21: mov     x0, #0
    ret
2:  cmp     w2, #PSH_OP_BITOR
    b.ne    3f
    orr     x0, x0, x1
    ret
3:  cmp     w2, #PSH_OP_XOR
    b.ne    4f
    eor     x0, x0, x1
    ret
4:  cmp     w2, #PSH_OP_BITAND
    b.ne    5f
    and     x0, x0, x1
    ret
5:  cmp     w2, #PSH_OP_EQ
    b.ne    6f
    cmp     x0, x1
    cset    x0, eq
    ret
6:  cmp     w2, #PSH_OP_NE
    b.ne    7f
    cmp     x0, x1
    cset    x0, ne
    ret
7:  cmp     w2, #PSH_OP_LT
    b.ne    8f
    cmp     x0, x1
    cset    x0, lt
    ret
8:  cmp     w2, #PSH_OP_LE
    b.ne    9f
    cmp     x0, x1
    cset    x0, le
    ret
9:  cmp     w2, #PSH_OP_GT
    b.ne    10f
    cmp     x0, x1
    cset    x0, gt
    ret
10: cmp     w2, #PSH_OP_GE
    b.ne    11f
    cmp     x0, x1
    cset    x0, ge
    ret
11: cmp     w2, #PSH_OP_SHL
    b.ne    12f
    lsl     x0, x0, x1
    ret
12: cmp     w2, #PSH_OP_SHR
    b.ne    13f
    asr     x0, x0, x1
    ret
13: cmp     w2, #PSH_OP_ADD
    b.ne    14f
    add     x0, x0, x1
    ret
14: cmp     w2, #PSH_OP_SUB
    b.ne    15f
    sub     x0, x0, x1
    ret
15: cmp     w2, #PSH_OP_MUL
    b.ne    16f
    mul     x0, x0, x1
    ret
16: cmp     w2, #PSH_OP_DIV
    b.ne    17f
    cbz     x1, 19f
    sdiv    x0, x0, x1
    ret
17: cmp     w2, #PSH_OP_POW
    b.ne    18f
    cmp     x1, #0
    b.lt    19f
    mov     x2, #1
171:cbz     x1, 172f
    mul     x2, x2, x0
    sub     x1, x1, #1
    b       171b
172:mov     x0, x2
    ret
18: cbz     x1, 19f
    sdiv    x2, x0, x1
    msub    x0, x2, x1, x0
    ret
19: adrp    x0, psh_arith_err
    add     x0, x0, :lo12:psh_arith_err
    mov     w1, #1
    str     w1, [x0]
    mov     x0, #0
    ret

// Reconhecedores de operador por nivel: w0=c1 w1=c2 ->
// w0=codigo (0=nao) w1=comprimento
psh_arith_op_psh_arith_or:
    cmp     w0, #'|'
    b.ne    9f
    cmp     w1, #'|'
    b.ne    9f
    mov     w0, #PSH_OP_OR
    mov     w1, #2
    ret
9:  mov     w0, #0
    ret
psh_arith_op_psh_arith_and:
    cmp     w0, #'&'
    b.ne    9f
    cmp     w1, #'&'
    b.ne    9f
    mov     w0, #PSH_OP_AND
    mov     w1, #2
    ret
9:  mov     w0, #0
    ret
psh_arith_op_psh_arith_bitor:
    cmp     w0, #'|'
    b.ne    9f
    cmp     w1, #'|'
    b.eq    9f
    mov     w0, #PSH_OP_BITOR
    mov     w1, #1
    ret
9:  mov     w0, #0
    ret
psh_arith_op_psh_arith_xor:
    cmp     w0, #'^'
    b.ne    9f
    mov     w0, #PSH_OP_XOR
    mov     w1, #1
    ret
9:  mov     w0, #0
    ret
psh_arith_op_psh_arith_bitand:
    cmp     w0, #'&'
    b.ne    9f
    cmp     w1, #'&'
    b.eq    9f
    mov     w0, #PSH_OP_BITAND
    mov     w1, #1
    ret
9:  mov     w0, #0
    ret
psh_arith_op_psh_arith_eq:
    cmp     w0, #'='
    b.ne    1f
    cmp     w1, #'='
    b.ne    9f
    mov     w0, #PSH_OP_EQ
    mov     w1, #2
    ret
1:  cmp     w0, #'!'
    b.ne    9f
    cmp     w1, #'='
    b.ne    9f
    mov     w0, #PSH_OP_NE
    mov     w1, #2
    ret
9:  mov     w0, #0
    ret
psh_arith_op_psh_arith_rel:
    cmp     w0, #'<'
    b.ne    1f
    cmp     w1, #'='
    b.ne    2f
    mov     w0, #PSH_OP_LE
    mov     w1, #2
    ret
2:  cmp     w1, #'<'
    b.eq    9f
    mov     w0, #PSH_OP_LT
    mov     w1, #1
    ret
1:  cmp     w0, #'>'
    b.ne    9f
    cmp     w1, #'='
    b.ne    3f
    mov     w0, #PSH_OP_GE
    mov     w1, #2
    ret
3:  cmp     w1, #'>'
    b.eq    9f
    mov     w0, #PSH_OP_GT
    mov     w1, #1
    ret
9:  mov     w0, #0
    ret
psh_arith_op_psh_arith_shift:
    cmp     w0, #'<'
    b.ne    1f
    cmp     w1, #'<'
    b.ne    9f
    mov     w0, #PSH_OP_SHL
    mov     w1, #2
    ret
1:  cmp     w0, #'>'
    b.ne    9f
    cmp     w1, #'>'
    b.ne    9f
    mov     w0, #PSH_OP_SHR
    mov     w1, #2
    ret
9:  mov     w0, #0
    ret
psh_arith_op_psh_arith_add:
    cmp     w0, #'+'
    b.ne    1f
    cmp     w1, #'+'
    b.eq    9f
    cmp     w1, #'='
    b.eq    9f
    mov     w0, #PSH_OP_ADD
    mov     w1, #1
    ret
1:  cmp     w0, #'-'
    b.ne    9f
    cmp     w1, #'-'
    b.eq    9f
    cmp     w1, #'='
    b.eq    9f
    mov     w0, #PSH_OP_SUB
    mov     w1, #1
    ret
9:  mov     w0, #0
    ret
psh_arith_op_psh_arith_mul:
    cmp     w0, #'*'
    b.ne    1f
    cmp     w1, #'*'
    b.eq    2f
    cmp     w1, #'='
    b.eq    9f
    mov     w0, #PSH_OP_MUL
    mov     w1, #1
    ret
2:  mov     w0, #PSH_OP_POW         // ** potencia (assoc. esq.)
    mov     w1, #2
    ret
1:  cmp     w0, #'/'
    b.ne    3f
    cmp     w1, #'='
    b.eq    9f
    mov     w0, #PSH_OP_DIV
    mov     w1, #1
    ret
3:  cmp     w0, #'%'
    b.ne    9f
    cmp     w1, #'='
    b.eq    9f
    mov     w0, #PSH_OP_MOD
    mov     w1, #1
    ret
9:  mov     w0, #0
    ret

PSH_ARITH_LEVEL psh_arith_or, psh_arith_and
PSH_ARITH_LEVEL psh_arith_and, psh_arith_bitor
PSH_ARITH_LEVEL psh_arith_bitor, psh_arith_xor
PSH_ARITH_LEVEL psh_arith_xor, psh_arith_bitand
PSH_ARITH_LEVEL psh_arith_bitand, psh_arith_eq
PSH_ARITH_LEVEL psh_arith_eq, psh_arith_rel
PSH_ARITH_LEVEL psh_arith_rel, psh_arith_shift
PSH_ARITH_LEVEL psh_arith_shift, psh_arith_add
PSH_ARITH_LEVEL psh_arith_add, psh_arith_mul
PSH_ARITH_LEVEL psh_arith_mul, psh_arith_unary

psh_arith_unary:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      psh_arith_skip
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    ldr     x19, [x0]
    ldrb    w0, [x19]
    ldrb    w1, [x19, #1]
    // ++var / --var
    cmp     w0, #'+'
    b.ne    1f
    cmp     w1, #'+'
    b.eq    5f
    add     x19, x19, #1
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    str     x19, [x0]
    bl      psh_arith_unary
    b       8f
1:  cmp     w0, #'-'
    b.ne    2f
    cmp     w1, #'-'
    b.eq    6f
    add     x19, x19, #1
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    str     x19, [x0]
    bl      psh_arith_unary
    neg     x0, x0
    b       8f
2:  cmp     w0, #'!'
    b.ne    3f
    cmp     w1, #'='
    b.eq    4f
    add     x19, x19, #1
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    str     x19, [x0]
    bl      psh_arith_unary
    cmp     x0, #0
    cset    x0, eq
    b       8f
3:  cmp     w0, #'~'
    b.ne    4f
    add     x19, x19, #1
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    str     x19, [x0]
    bl      psh_arith_unary
    mvn     x0, x0
    b       8f
5:  mov     w20, #1
    b       7f
6:  mov     w20, #-1
7:  add     x19, x19, #2
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    str     x19, [x0]
    bl      psh_arith_skip
    bl      psh_arith_read_name     // x0=nome em psh_arith_name
    cbz     x0, 9f
    bl      psh_var_get
    bl      psh_parse_i64
    add     x0, x0, x20
    mov     x19, x0
    add     x1, sp, #24
    // fmt precisa buf 24: usar pilha extra
    sub     sp, sp, #32
    mov     x1, sp
    bl      psh_fmt_i64
    adrp    x0, psh_arith_name
    add     x0, x0, :lo12:psh_arith_name
    mov     x1, sp
    mov     w2, #-1
    bl      psh_var_set
    add     sp, sp, #32
    mov     x0, x19
    b       8f
4:  bl      psh_arith_primary
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
9:  adrp    x0, psh_arith_err
    add     x0, x0, :lo12:psh_arith_err
    mov     w1, #1
    str     w1, [x0]
    mov     x0, #0
    b       8b

// psh_arith_read_name -> x0=psh_arith_name ou 0; avanca cursor
psh_arith_read_name:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    ldr     x19, [x0]
    ldrb    w0, [x19]
    cmp     w0, #'$'
    b.ne    1f
    add     x19, x19, #1
1:  ldrb    w0, [x19]
    bl      psh_is_name_start
    cbz     w0, 9f
    mov     x20, #0
2:  ldrb    w0, [x19, x20]
    bl      psh_is_name_char
    cbz     w0, 3f
    cmp     x20, #31
    b.ge    3f
    adrp    x1, psh_arith_name
    add     x1, x1, :lo12:psh_arith_name
    ldrb    w0, [x19, x20]
    strb    w0, [x1, x20]
    add     x20, x20, #1
    b       2b
3:  adrp    x1, psh_arith_name
    add     x1, x1, :lo12:psh_arith_name
    strb    wzr, [x1, x20]
    add     x19, x19, x20
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    str     x19, [x0]
    adrp    x0, psh_arith_name
    add     x0, x0, :lo12:psh_arith_name
    b       8f
9:  mov     x0, #0
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_arith_primary:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      psh_arith_skip
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    ldr     x19, [x0]
    ldrb    w0, [x19]
    cmp     w0, #'('
    b.ne    1f
    add     x19, x19, #1
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    str     x19, [x0]
    bl      psh_arith_assign
    mov     x19, x0
    bl      psh_arith_skip
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    ldr     x1, [x0]
    ldrb    w2, [x1]
    cmp     w2, #')'
    b.ne    9f
    add     x1, x1, #1
    str     x1, [x0]
    mov     x0, x19
    b       7f
1:  bl      psh_is_digit
    cbz     w0, 2f
    mov     x0, x19
    bl      psh_parse_i64
    mov     x19, x0
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    str     x1, [x0]
    mov     x0, x19
    b       7f
2:  // nome ou $nome ou $? etc.
    ldrb    w0, [x19]
    cmp     w0, #'$'
    b.ne    3f
    ldrb    w0, [x19, #1]
    cmp     w0, #'?'
    b.ne    21f
    add     x19, x19, #2
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    str     x19, [x0]
    adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    ldr     w0, [x0]
    b       7f
21: cmp     w0, #'#'
    b.ne    22f
    add     x19, x19, #2
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    str     x19, [x0]
    adrp    x0, psh_pos_argc
    add     x0, x0, :lo12:psh_pos_argc
    ldr     w0, [x0]
    b       7f
22: cmp     w0, #'0'
    b.lt    3f
    cmp     w0, #'9'
    b.gt    3f
    sub     w0, w0, #'0'
    add     x19, x19, #2
    adrp    x1, psh_arith_ptr
    add     x1, x1, :lo12:psh_arith_ptr
    str     x19, [x1]
    adrp    x1, psh_pos
    add     x1, x1, :lo12:psh_pos
    ldr     x0, [x1, w0, uxtw #3]
    cbz     x0, 23f
    bl      psh_parse_i64
    b       7f
23: mov     x0, #0
    b       7f
3:  bl      psh_arith_read_name
    cbz     x0, 9f
    // copiar nome (read_name reutiliza buffer em recursao)
    sub     sp, sp, #64
    mov     x1, x0
    mov     x0, sp
    mov     w2, #32
    bl      psh_strcpy_lim
    mov     x0, sp
    bl      psh_var_get
    mov     x19, x0                 // valor texto
    // valor pode ser outra expressao/nome: avaliar se nao
    // for numero puro (bash faz recursao), com trava
    mov     x0, x19
    bl      psh_parse_i64
    mov     x20, x0
    ldrb    w0, [x1]
    cbz     w0, 4f
    // sobra texto: tentar avaliar como expressao
    adrp    x0, psh_arith_depth
    add     x0, x0, :lo12:psh_arith_depth
    ldr     w0, [x0]
    cmp     w0, #8
    b.ge    4f
    add     w0, w0, #1
    adrp    x1, psh_arith_depth
    add     x1, x1, :lo12:psh_arith_depth
    str     w0, [x1]
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    ldr     x21, [x0]               // guardar cursor
    str     x19, [x0]
    bl      psh_arith_assign
    mov     x20, x0
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    str     x21, [x0]
    adrp    x1, psh_arith_depth
    add     x1, x1, :lo12:psh_arith_depth
    ldr     w0, [x1]
    sub     w0, w0, #1
    str     w0, [x1]
4:  add     sp, sp, #64
    mov     x0, x20
    // posfixo ++/--
    mov     x19, x0
    bl      psh_arith_skip
    adrp    x0, psh_arith_ptr
    add     x0, x0, :lo12:psh_arith_ptr
    ldr     x1, [x0]
    ldrb    w2, [x1]
    ldrb    w3, [x1, #1]
    cmp     w2, #'+'
    b.ne    5f
    cmp     w3, #'+'
    b.ne    6f
    mov     w22, #1
    b       61f
5:  cmp     w2, #'-'
    b.ne    6f
    cmp     w3, #'-'
    b.ne    6f
    mov     w22, #-1
61: add     x1, x1, #2
    str     x1, [x0]
    // nome perdeu-se (buffer libertado): posfixo so vale se
    // o nome ainda estiver em psh_arith_name
    adrp    x0, psh_arith_name
    add     x0, x0, :lo12:psh_arith_name
    ldrb    w0, [x0]
    cbz     w0, 6f
    add     x0, x19, x22
    sub     sp, sp, #32
    mov     x1, sp
    bl      psh_fmt_i64
    adrp    x0, psh_arith_name
    add     x0, x0, :lo12:psh_arith_name
    mov     x1, sp
    mov     w2, #-1
    bl      psh_var_set
    add     sp, sp, #32
6:  mov     x0, x19
    b       7f
9:  adrp    x0, psh_arith_err
    add     x0, x0, :lo12:psh_arith_err
    mov     w1, #1
    str     w1, [x0]
    mov     x0, #0
7:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- construtor de palavras / argv ----------
// Piscinas por profundidade de execucao: $(...), funcoes e
// scripts aninhados nao pisam o argv exterior.
psh_arg_base:                       // -> x0=base arg pool
    adrp    x0, psh_exec_depth
    add     x0, x0, :lo12:psh_exec_depth
    ldr     w0, [x0]
    cmp     w0, #PISH_EXEC_DEPTH
    b.lt    1f
    mov     w0, #(PISH_EXEC_DEPTH - 1)
1:  mov     x1, #PISH_ARG_SIZE
    mul     x0, x0, x1
    adrp    x1, psh_arg_pool
    add     x1, x1, :lo12:psh_arg_pool
    add     x0, x0, x1
    ret

psh_argv_base:                      // -> x0=base argv pool
    adrp    x0, psh_exec_depth
    add     x0, x0, :lo12:psh_exec_depth
    ldr     w0, [x0]
    cmp     w0, #PISH_EXEC_DEPTH
    b.lt    1f
    mov     w0, #(PISH_EXEC_DEPTH - 1)
1:  mov     x1, #(PISH_ARGV_MAX * 8)
    mul     x0, x0, x1
    adrp    x1, psh_argv_pool
    add     x1, x1, :lo12:psh_argv_pool
    add     x0, x0, x1
    ret

psh_depth_idx:                      // -> w0=indice seguro
    adrp    x0, psh_exec_depth
    add     x0, x0, :lo12:psh_exec_depth
    ldr     w0, [x0]
    cmp     w0, #PISH_EXEC_DEPTH
    b.lt    1f
    mov     w0, #(PISH_EXEC_DEPTH - 1)
1:  ret

psh_stage_reset:
    stp     x19, x30, [sp, #-16]!
    bl      psh_depth_idx
    mov     w19, w0
    adrp    x0, psh_argc_pool
    add     x0, x0, :lo12:psh_argc_pool
    str     wzr, [x0, w19, uxtw #2]
    bl      psh_arg_base
    adrp    x1, psh_arg_cursor
    add     x1, x1, :lo12:psh_arg_cursor
    str     x0, [x1, w19, uxtw #3]
    ldp     x19, x30, [sp], #16
    ret

psh_argc_cur:                       // -> w0=argc atual
    stp     x29, x30, [sp, #-16]!
    bl      psh_depth_idx
    adrp    x1, psh_argc_pool
    add     x1, x1, :lo12:psh_argc_pool
    ldr     w0, [x1, w0, uxtw #2]
    ldp     x29, x30, [sp], #16
    ret

psh_argv_add:                       // x0=ptr
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      psh_depth_idx
    mov     w1, w0
    adrp    x2, psh_argc_pool
    add     x2, x2, :lo12:psh_argc_pool
    ldr     w3, [x2, w1, uxtw #2]
    cmp     w3, #PISH_ARGV_MAX
    b.ge    9f
    stp     x1, x3, [sp, #-16]!
    bl      psh_argv_base
    ldp     x1, x3, [sp], #16
    str     x19, [x0, w3, uxtw #3]
    add     w3, w3, #1
    adrp    x2, psh_argc_pool
    add     x2, x2, :lo12:psh_argc_pool
    str     w3, [x2, w1, uxtw #2]
9:  ldp     x19, x30, [sp], #16
    ret

// psh_arg_alloc_str: x0=str -> x0=copia na piscina (avanca)
psh_arg_alloc_str:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    bl      psh_depth_idx
    mov     w20, w0
    adrp    x1, psh_arg_cursor
    add     x1, x1, :lo12:psh_arg_cursor
    ldr     x21, [x1, w20, uxtw #3] // destino
    bl      psh_arg_base
    add     x0, x0, #PISH_ARG_SIZE
    sub     x2, x0, x21             // espaco restante
    cmp     x2, #1
    b.le    9f
    mov     x0, x21
    mov     x1, x19
    bl      psh_strcpy_lim
    add     x0, x0, #1
    add     x0, x21, x0
    adrp    x1, psh_arg_cursor
    add     x1, x1, :lo12:psh_arg_cursor
    str     x0, [x1, w20, uxtw #3]
    mov     x0, x21
    b       8f
9:  adrp    x0, psh_empty
    add     x0, x0, :lo12:psh_empty
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_wb_begin:
    stp     x29, x30, [sp, #-16]!
    bl      psh_depth_idx
    adrp    x1, psh_arg_cursor
    add     x1, x1, :lo12:psh_arg_cursor
    ldr     x0, [x1, w0, uxtw #3]
    adrp    x1, psh_wb_ptr
    add     x1, x1, :lo12:psh_wb_ptr
    str     x0, [x1]
    adrp    x1, psh_wb_len
    add     x1, x1, :lo12:psh_wb_len
    str     xzr, [x1]
    adrp    x1, psh_wb_glob
    add     x1, x1, :lo12:psh_wb_glob
    str     wzr, [x1]
    adrp    x1, psh_wb_started
    add     x1, x1, :lo12:psh_wb_started
    str     wzr, [x1]
    adrp    x1, psh_wb_no_commit
    add     x1, x1, :lo12:psh_wb_no_commit
    str     wzr, [x1]
    ldp     x29, x30, [sp], #16
    ret

psh_wb_putc:                        // w0=carater
    adrp    x1, psh_wb_ptr
    add     x1, x1, :lo12:psh_wb_ptr
    ldr     x1, [x1]
    adrp    x2, psh_wb_len
    add     x2, x2, :lo12:psh_wb_len
    ldr     x3, [x2]
    cmp     x3, #1023
    b.ge    9f
    strb    w0, [x1, x3]
    add     x3, x3, #1
    str     x3, [x2]
    adrp    x1, psh_wb_started
    add     x1, x1, :lo12:psh_wb_started
    mov     w0, #1
    str     w0, [x1]
9:  ret

// psh_wb_append: x0=str w1=dividir(1=word splitting)
psh_wb_append:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
1:  ldrb    w0, [x19], #1
    cbz     w0, 9f
    cbz     w20, 2f
    cmp     w0, #' '
    b.eq    3f
    cmp     w0, #9
    b.eq    3f
    cmp     w0, #10
    b.ne    2f
3:  bl      psh_wb_commit
    b       1b
2:  bl      psh_wb_putc
    b       1b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// psh_wb_commit: fecha palavra atual (glob se marcado)
psh_wb_commit:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, psh_wb_started
    add     x0, x0, :lo12:psh_wb_started
    ldr     w0, [x0]
    cbz     w0, 9f
    adrp    x0, psh_wb_no_commit
    add     x0, x0, :lo12:psh_wb_no_commit
    ldr     w0, [x0]
    cbnz    w0, 7f                  // buffer: espaco separador
    adrp    x19, psh_wb_ptr
    add     x19, x19, :lo12:psh_wb_ptr
    ldr     x19, [x19]
    adrp    x0, psh_wb_len
    add     x0, x0, :lo12:psh_wb_len
    ldr     x0, [x0]
    strb    wzr, [x19, x0]
    // avancar cursor da piscina
    bl      psh_depth_idx
    mov     w20, w0
    adrp    x0, psh_wb_len
    add     x0, x0, :lo12:psh_wb_len
    ldr     x0, [x0]
    add     x0, x0, #1
    add     x0, x19, x0
    adrp    x1, psh_arg_cursor
    add     x1, x1, :lo12:psh_arg_cursor
    str     x0, [x1, w20, uxtw #3]
    adrp    x0, psh_wb_glob
    add     x0, x0, :lo12:psh_wb_glob
    ldr     w0, [x0]
    cbz     w0, 5f
    adrp    x0, psh_no_glob
    add     x0, x0, :lo12:psh_no_glob
    ldr     w0, [x0]
    cbnz    w0, 5f
    mov     x0, x19
    bl      psh_glob_expand
    cbnz    w0, 6f
5:  mov     x0, x19
    bl      psh_argv_add
6:  bl      psh_wb_begin
    b       9f
7:  mov     w0, #' '
    bl      psh_wb_putc
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// psh_glob_expand: x0=padrao -> w0=n adicionados
psh_glob_expand:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // padrao
    // ultimo '/'
    mov     x20, #0                 // posicao do ultimo /
    mov     x1, x19
1:  ldrb    w0, [x1], #1
    cbz     w0, 2f
    cmp     w0, #'/'
    b.ne    1b
    sub     x20, x1, #1
    b       1b
2:  cbz     x20, 3f
    // dir = padrao[..x20) ou "/" se x20==padrao
    sub     x2, x20, x19
    cbnz    x2, 21f
    mov     x2, #1
21: adrp    x0, psh_glob_dir
    add     x0, x0, :lo12:psh_glob_dir
    mov     x1, x19
    bl      psh_memcpy
    adrp    x0, psh_glob_dir
    add     x0, x0, :lo12:psh_glob_dir
    strb    wzr, [x0, x2]
    add     x21, x20, #1            // padrao base
    sub     x22, x20, x19
    add     x22, x22, #1            // prefixo len (com /)
    b       4f
3:  adrp    x0, psh_glob_dir
    add     x0, x0, :lo12:psh_glob_dir
    adrp    x1, psh_str_dot
    add     x1, x1, :lo12:psh_str_dot
    mov     w2, #PISH_PATH_MAX
    bl      psh_strcpy_lim
    mov     x21, x19
    mov     x22, #0
4:  adrp    x0, psh_glob_dir
    add     x0, x0, :lo12:psh_glob_dir
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    bl      psh_resolve
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    mov     w2, #128
    bl      fs_list_path
    cmp     w0, #0
    b.le    9f
    mov     w23, w0                 // n entradas
    mov     w24, #0                 // n casadas
    mov     w25, #0                 // i
5:  cmp     w25, w23
    b.ge    6f
    mov     x0, #288
    mul     x0, x25, x0
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    add     x26, x0, x1             // entrada (nome @0)
    ldrb    w0, [x26]
    cmp     w0, #'.'
    b.ne    51f
    ldrb    w0, [x21]
    cmp     w0, #'.'
    b.ne    52f                     // oculto nao casa
51: mov     x0, x21
    mov     x1, x26
    bl      psh_glob_match
    cbz     w0, 52f
    adrp    x0, psh_glob_idx
    add     x0, x0, :lo12:psh_glob_idx
    str     w25, [x0, w24, uxtw #2]
    add     w24, w24, #1
52: add     w25, w25, #1
    b       5b
6:  cbz     w24, 9f
    // ordenar indices por nome (bolha, n<=128)
    mov     w25, #0
61: cmp     w25, w24
    b.ge    7f
    mov     w26, #0
62: sub     w0, w24, #1
    cmp     w26, w0
    b.ge    63f
    adrp    x0, psh_glob_idx
    add     x0, x0, :lo12:psh_glob_idx
    ldr     w1, [x0, w26, uxtw #2]
    add     w2, w26, #1
    ldr     w3, [x0, w2, uxtw #2]
    mov     x4, #288
    mul     x1, x1, x4
    mul     x3, x3, x4
    adrp    x4, psh_dirent_buf
    add     x4, x4, :lo12:psh_dirent_buf
    add     x1, x1, x4
    add     x3, x3, x4
    // strcmp x1 vs x3 -> w0>0 se x1>x3
    stp     x1, x3, [sp, #-16]!
    mov     x0, x1
    mov     x1, x3
    bl      psh_strcmp_sign
    ldp     x1, x3, [sp], #16
    cmp     w0, #0
    b.le    64f
    adrp    x0, psh_glob_idx
    add     x0, x0, :lo12:psh_glob_idx
    ldr     w1, [x0, w26, uxtw #2]
    add     w2, w26, #1
    ldr     w3, [x0, w2, uxtw #2]
    str     w3, [x0, w26, uxtw #2]
    str     w1, [x0, w2, uxtw #2]
64: add     w26, w26, #1
    b       62b
63: add     w25, w25, #1
    b       61b
7:  // construir palavras prefixo+nome
    mov     w25, #0
71: cmp     w25, w24
    b.ge    8f
    adrp    x0, psh_glob_idx
    add     x0, x0, :lo12:psh_glob_idx
    ldr     w0, [x0, w25, uxtw #2]
    mov     x1, #288
    mul     x0, x0, x1
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    add     x26, x0, x1
    // destino = cursor piscina
    bl      psh_depth_idx
    mov     w23, w0
    adrp    x1, psh_arg_cursor
    add     x1, x1, :lo12:psh_arg_cursor
    ldr     x0, [x1, w23, uxtw #3]
    mov     x1, x19
    mov     x2, x22
    stp     x0, x23, [sp, #-16]!
    bl      psh_memcpy
    ldp     x0, x23, [sp], #16
    add     x0, x0, x22
    mov     x1, x26
    mov     w2, #256
    bl      psh_strcpy_lim
    adrp    x1, psh_arg_cursor
    add     x1, x1, :lo12:psh_arg_cursor
    ldr     x0, [x1, w23, uxtw #3]
    stp     x0, x23, [sp, #-16]!
    bl      psh_argv_add
    ldp     x0, x23, [sp], #16
    stp     x0, x23, [sp, #-16]!
    bl      psh_strlen
    ldp     x1, x23, [sp], #16
    add     x0, x0, #1
    add     x0, x1, x0
    adrp    x1, psh_arg_cursor
    add     x1, x1, :lo12:psh_arg_cursor
    str     x0, [x1, w23, uxtw #3]
    add     w25, w25, #1
    b       71b
8:  mov     w0, w24
    b       10f
9:  mov     w0, #0
10: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// psh_strcmp_sign: x0=a x1=b -> w0=-1/0/1
psh_strcmp_sign:
1:  ldrb    w2, [x0], #1
    ldrb    w3, [x1], #1
    cmp     w2, w3
    b.lt    8f
    b.gt    9f
    cbnz    w2, 1b
    mov     w0, #0
    ret
8:  mov     w0, #-1
    ret
9:  mov     w0, #1
    ret

// ---------- expansao ----------
// psh_wb_append_exp: x0=str w1=entre_aspas
psh_wb_append_exp:
    cmp     w1, #0
    cset    w1, eq                  // dividir se nao aspas
    b       psh_wb_append

// psh_expand_string: x0=str x1=buf w2=max -> expande $ e
// aspas simples/duplas/escapes sem dividir (p/ ${VAR:-...},
// atribuicoes, case). Devolve len.
psh_expand_string:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // cursor
    mov     x20, x1                 // buf
    mov     w21, w2
    // guardar estado do construtor
    adrp    x0, psh_wb_ptr
    add     x0, x0, :lo12:psh_wb_ptr
    ldr     x22, [x0]
    adrp    x0, psh_wb_len
    add     x0, x0, :lo12:psh_wb_len
    ldr     x23, [x0]
    adrp    x0, psh_wb_started
    add     x0, x0, :lo12:psh_wb_started
    ldr     w24, [x0]
    adrp    x0, psh_wb_glob
    add     x0, x0, :lo12:psh_wb_glob
    ldr     w25, [x0]
    adrp    x0, psh_wb_no_commit
    add     x0, x0, :lo12:psh_wb_no_commit
    ldr     w26, [x0]
    adrp    x0, psh_wb_ptr
    add     x0, x0, :lo12:psh_wb_ptr
    str     x20, [x0]
    adrp    x0, psh_wb_len
    add     x0, x0, :lo12:psh_wb_len
    str     xzr, [x0]
    adrp    x0, psh_wb_started
    add     x0, x0, :lo12:psh_wb_started
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, psh_wb_glob
    add     x0, x0, :lo12:psh_wb_glob
    str     wzr, [x0]
    adrp    x0, psh_wb_no_commit
    add     x0, x0, :lo12:psh_wb_no_commit
    mov     w1, #1
    str     w1, [x0]
1:  ldrb    w0, [x19]
    cbz     w0, 8f
    cmp     w0, #'\\'
    b.ne    2f
    ldrb    w0, [x19, #1]
    cbz     w0, 8f
    bl      psh_wb_putc
    add     x19, x19, #2
    b       1b
2:  cmp     w0, #39                 // aspas simples
    b.ne    3f
    add     x19, x19, #1
21: ldrb    w0, [x19]
    cbz     w0, 8f
    cmp     w0, #39
    b.eq    22f
    bl      psh_wb_putc
    add     x19, x19, #1
    b       21b
22: add     x19, x19, #1
    b       1b
3:  cmp     w0, #'"'
    b.ne    4f
    add     x19, x19, #1
31: ldrb    w0, [x19]
    cbz     w0, 8f
    cmp     w0, #'"'
    b.eq    32f
    cmp     w0, #'$'
    b.eq    33f
    cmp     w0, #'\\'
    b.ne    34f
    ldrb    w0, [x19, #1]
    cmp     w0, #'$'
    b.eq    35f
    cmp     w0, #'"'
    b.eq    35f
    cmp     w0, #'\\'
    b.ne    34f
35: bl      psh_wb_putc
    add     x19, x19, #2
    b       31b
34: ldrb    w0, [x19]
    bl      psh_wb_putc
    add     x19, x19, #1
    b       31b
33: add     x0, x19, #1
    mov     w1, #1
    bl      psh_expand_dollar
    mov     x19, x0
    b       31b
32: add     x19, x19, #1
    b       1b
4:  cmp     w0, #'$'
    b.ne    5f
    add     x0, x19, #1
    mov     w1, #1                  // sem dividir aqui
    bl      psh_expand_dollar
    mov     x19, x0
    b       1b
5:  cmp     w0, #'`'
    b.ne    6f
    add     x0, x19, #1
    mov     w1, #1
    bl      psh_expand_backtick
    mov     x19, x0
    b       1b
6:  bl      psh_wb_putc
    add     x19, x19, #1
    b       1b
8:  adrp    x0, psh_wb_len
    add     x0, x0, :lo12:psh_wb_len
    ldr     x0, [x0]
    cmp     x0, x21
    b.lt    81f
    sub     x0, x21, #1
81: strb    wzr, [x20, x0]
    mov     x19, x0
    // repor construtor
    adrp    x0, psh_wb_ptr
    add     x0, x0, :lo12:psh_wb_ptr
    str     x22, [x0]
    adrp    x0, psh_wb_len
    add     x0, x0, :lo12:psh_wb_len
    str     x23, [x0]
    adrp    x0, psh_wb_started
    add     x0, x0, :lo12:psh_wb_started
    str     w24, [x0]
    adrp    x0, psh_wb_glob
    add     x0, x0, :lo12:psh_wb_glob
    str     w25, [x0]
    adrp    x0, psh_wb_no_commit
    add     x0, x0, :lo12:psh_wb_no_commit
    str     w26, [x0]
    mov     x0, x19
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// psh_find_close: x0=ptr apos '(' -> x0=ptr do ')' que fecha
// (respeita aspas e parenteses aninhados) ou fim da string
psh_find_close:
    mov     x1, #1                  // profundidade
    mov     x2, x0
1:  ldrb    w3, [x2]
    cbz     w3, 9f
    cmp     w3, #39
    b.eq    2f
    cmp     w3, #'"'
    b.eq    3f
    cmp     w3, #'\\'
    b.eq    4f
    cmp     w3, #'('
    b.ne    5f
    add     x1, x1, #1
    b       6f
5:  cmp     w3, #')'
    b.ne    6f
    sub     x1, x1, #1
    cbz     x1, 9f
6:  add     x2, x2, #1
    b       1b
2:  add     x2, x2, #1              // aspas simples
21: ldrb    w3, [x2]
    cbz     w3, 9f
    add     x2, x2, #1
    cmp     w3, #39
    b.ne    21b
    b       1b
3:  add     x2, x2, #1              // aspas duplas
31: ldrb    w3, [x2]
    cbz     w3, 9f
    cmp     w3, #'\\'
    b.ne    32f
    add     x2, x2, #2
    b       31b
32: add     x2, x2, #1
    cmp     w3, #'"'
    b.ne    31b
    b       1b
4:  add     x2, x2, #2
    b       1b
9:  mov     x0, x2
    ret

// psh_cmdsubst: x0=texto comando w1=aspas -> executa com
// captura e acrescenta ao construtor (sem \n finais)
psh_cmdsubst:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     w20, w1
    // guardar construtor + ultimo codigo em [sp,#56..]
    adrp    x0, psh_wb_ptr
    add     x0, x0, :lo12:psh_wb_ptr
    ldr     x0, [x0]
    str     x0, [sp, #56]
    adrp    x0, psh_wb_len
    add     x0, x0, :lo12:psh_wb_len
    ldr     x0, [x0]
    str     x0, [sp, #64]
    adrp    x0, psh_wb_started
    add     x0, x0, :lo12:psh_wb_started
    ldr     w0, [x0]
    str     w0, [sp, #72]
    adrp    x0, psh_wb_glob
    add     x0, x0, :lo12:psh_wb_glob
    ldr     w0, [x0]
    str     w0, [sp, #76]
    adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    ldr     w24, [x0]
    bl      psh_cap_pool_buf
    mov     x21, x0                 // buf captura
    mov     x1, #PISH_CAP_SIZE
    mov     w2, #0
    bl      psh_cap_push
    mov     x0, x19
    bl      psh_exec_text_cstr
    bl      psh_cap_pop             // x0=len
    mov     x1, x0
2:  cbz     x1, 3f
    sub     x2, x1, #1
    ldrb    w0, [x21, x2]
    cmp     w0, #10
    b.ne    3f
    mov     x1, x2
    b       2b
3:  strb    wzr, [x21, x1]
    adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    str     w24, [x0]
    // repor construtor
    ldr     x0, [sp, #56]
    adrp    x1, psh_wb_ptr
    add     x1, x1, :lo12:psh_wb_ptr
    str     x0, [x1]
    ldr     x0, [sp, #64]
    adrp    x1, psh_wb_len
    add     x1, x1, :lo12:psh_wb_len
    str     x0, [x1]
    ldr     w0, [sp, #72]
    adrp    x1, psh_wb_started
    add     x1, x1, :lo12:psh_wb_started
    str     w0, [x1]
    ldr     w0, [sp, #76]
    adrp    x1, psh_wb_glob
    add     x1, x1, :lo12:psh_wb_glob
    str     w0, [x1]
    mov     x0, x21
    mov     w1, w20
    bl      psh_wb_append_exp
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// psh_expand_backtick: x0=ptr apos ` w1=aspas -> x0=novo ptr
psh_expand_backtick:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x19
1:  ldrb    w0, [x21]
    cbz     w0, 2f
    cmp     w0, #'`'
    b.eq    2f
    cmp     w0, #'\\'
    b.ne    11f
    add     x21, x21, #1
11: add     x21, x21, #1
    b       1b
2:  sub     x2, x21, x19
    cmp     x2, #511
    b.le    21f
    mov     x2, #511
21: adrp    x0, psh_subst_buf
    add     x0, x0, :lo12:psh_subst_buf
    mov     x1, x19
    stp     x21, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x21, x20, [sp], #16
    sub     x2, x21, x19
    cmp     x2, #511
    b.le    22f
    mov     x2, #511
22: adrp    x0, psh_subst_buf
    add     x0, x0, :lo12:psh_subst_buf
    strb    wzr, [x0, x2]
    ldrb    w0, [x21]
    cbz     w0, 23f
    add     x21, x21, #1
23: adrp    x0, psh_subst_buf
    add     x0, x0, :lo12:psh_subst_buf
    mov     w1, w20
    stp     x21, x30, [sp, #-16]!
    bl      psh_cmdsubst
    ldp     x21, x30, [sp], #16
    mov     x0, x21
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// psh_expand_dollar: x0=ptr apos $ w1=aspas -> x0=novo ptr
psh_expand_dollar:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     w20, w1
    ldrb    w0, [x19]
    cbz     w0, 90f
    cmp     w0, #'('
    b.eq    10f
    cmp     w0, #'{'
    b.eq    20f
    cmp     w0, #'?'
    b.eq    30f
    cmp     w0, #'$'
    b.eq    31f
    cmp     w0, #'!'
    b.eq    32f
    cmp     w0, #'#'
    b.eq    33f
    cmp     w0, #'@'
    b.eq    34f
    cmp     w0, #'*'
    b.eq    35f
    cmp     w0, #'-'
    b.eq    36f
    bl      psh_is_digit
    cbnz    w0, 37f
    ldrb    w0, [x19]
    bl      psh_is_name_start
    cbnz    w0, 38f
90: mov     w0, #'$'                // $ literal
    bl      psh_wb_putc
    mov     x0, x19
    b       99f
10: // $(...) ou $((...))
    ldrb    w0, [x19, #1]
    cmp     w0, #'('
    b.ne    11f
    // aritmetica: encontrar ))
    add     x0, x19, #2
    bl      psh_find_close          // fecha 1o (
    mov     x21, x0
    ldrb    w0, [x21]
    cmp     w0, #')'
    b.ne    11f
    ldrb    w0, [x21, #1]
    cmp     w0, #')'
    b.ne    11f
    add     x1, x19, #2
    sub     x2, x21, x1
    cmp     x2, #1023
    b.le    101f
    mov     x2, #1023
101:adrp    x0, psh_subst_buf
    add     x0, x0, :lo12:psh_subst_buf
    stp     x21, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x21, x20, [sp], #16
    add     x1, x19, #2
    sub     x2, x21, x1
    cmp     x2, #1023
    b.le    102f
    mov     x2, #1023
102:adrp    x0, psh_subst_buf
    add     x0, x0, :lo12:psh_subst_buf
    strb    wzr, [x0, x2]
    adrp    x0, psh_subst_buf
    add     x0, x0, :lo12:psh_subst_buf
    bl      psh_arith_eval
    cbnz    w1, 103f
    sub     sp, sp, #32
    mov     x1, sp
    bl      psh_fmt_i64
    mov     x0, sp
    mov     w1, w20
    bl      psh_wb_append_exp
    add     sp, sp, #32
    b       104f
103:adrp    x0, psh_str_arith_err
    add     x0, x0, :lo12:psh_str_arith_err
    bl      psh_eprint
    adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    mov     w1, #1
    str     w1, [x0]
104:add     x0, x21, #2
    b       99f
11: add     x0, x19, #1
    bl      psh_find_close
    mov     x21, x0
    add     x1, x19, #1
    sub     x2, x21, x1
    cmp     x2, #511
    b.le    111f
    mov     x2, #511
111:adrp    x0, psh_subst_buf
    add     x0, x0, :lo12:psh_subst_buf
    stp     x21, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x21, x20, [sp], #16
    add     x1, x19, #1
    sub     x2, x21, x1
    cmp     x2, #511
    b.le    112f
    mov     x2, #511
112:adrp    x0, psh_subst_buf
    add     x0, x0, :lo12:psh_subst_buf
    strb    wzr, [x0, x2]
    adrp    x0, psh_subst_buf
    add     x0, x0, :lo12:psh_subst_buf
    mov     w1, w20
    stp     x21, x30, [sp, #-16]!
    bl      psh_cmdsubst
    ldp     x21, x30, [sp], #16
    ldrb    w0, [x21]
    cbz     w0, 113f
    add     x21, x21, #1
113:mov     x0, x21
    b       99f
20: // ${...}
    add     x0, x19, #1
    mov     w1, w20
    bl      psh_expand_brace
    b       99f
30: adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    ldr     w0, [x0]
    b       40f
31: mov     x0, #1                  // $$ pid da pish
    b       40f
32: adrp    x0, psh_last_bg_pid
    add     x0, x0, :lo12:psh_last_bg_pid
    ldr     w0, [x0]
    b       40f
33: adrp    x0, psh_pos_argc
    add     x0, x0, :lo12:psh_pos_argc
    ldr     w0, [x0]
40: sub     sp, sp, #32
    mov     x1, sp
    bl      psh_fmt_i64
    mov     x0, sp
    mov     w1, w20
    bl      psh_wb_append_exp
    add     sp, sp, #32
    add     x0, x19, #1
    b       99f
34: // $@
    mov     w21, #1
    adrp    x0, psh_pos_argc
    add     x0, x0, :lo12:psh_pos_argc
    ldr     w22, [x0]
341:cmp     w21, w22
    b.gt    349f
    cmp     w21, #1
    b.eq    342f
    cbz     w20, 343f
    bl      psh_wb_commit           // "$@" separa palavras
    b       342f
343:mov     w0, #' '
    bl      psh_wb_putc
342:adrp    x0, psh_pos
    add     x0, x0, :lo12:psh_pos
    ldr     x0, [x0, w21, uxtw #3]
    mov     w1, w20
    stp     x21, x22, [sp, #-16]!
    bl      psh_wb_append_exp
    ldp     x21, x22, [sp], #16
    add     w21, w21, #1
    b       341b
349:cbz     w22, 348f
    b       347f
348:cbz     w20, 347f
    // "$@" vazio: nenhuma palavra (nao marcar started)
347:add     x0, x19, #1
    b       99f
35: // $* junto com espacos
    mov     w21, #1
    adrp    x0, psh_pos_argc
    add     x0, x0, :lo12:psh_pos_argc
    ldr     w22, [x0]
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    strb    wzr, [x0]
351:cmp     w21, w22
    b.gt    352f
    cmp     w21, #1
    b.eq    353f
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    adrp    x1, psh_str_space
    add     x1, x1, :lo12:psh_str_space
    mov     w2, #1024
    bl      psh_strcat_lim
353:adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    adrp    x1, psh_pos
    add     x1, x1, :lo12:psh_pos
    ldr     x1, [x1, w21, uxtw #3]
    mov     w2, #1024
    stp     x21, x22, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x21, x22, [sp], #16
    add     w21, w21, #1
    b       351b
352:adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    mov     w1, w20
    bl      psh_wb_append_exp
    add     x0, x19, #1
    b       99f
36: adrp    x0, psh_str_dash_flags
    add     x0, x0, :lo12:psh_str_dash_flags  // $- = "i" interativo
    adrp    x1, psh_interactive
    add     x1, x1, :lo12:psh_interactive
    ldr     w1, [x1]
    cbnz    w1, 361f
    adrp    x0, psh_empty
    add     x0, x0, :lo12:psh_empty
361:mov     w1, w20
    bl      psh_wb_append_exp
    add     x0, x19, #1
    b       99f
37: ldrb    w0, [x19]
    sub     w0, w0, #'0'
    adrp    x1, psh_pos
    add     x1, x1, :lo12:psh_pos
    ldr     x0, [x1, w0, uxtw #3]
    mov     w1, w20
    bl      psh_wb_append_exp
    add     x0, x19, #1
    b       99f
38: // $NOME
    mov     x21, x19
381:ldrb    w0, [x21]
    bl      psh_is_name_char
    cbz     w0, 382f
    add     x21, x21, #1
    b       381b
382:sub     x2, x21, x19
    cmp     x2, #31
    b.le    383f
    mov     x2, #31
383:sub     sp, sp, #48
    mov     x0, sp
    mov     x1, x19
    stp     x21, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x21, x20, [sp], #16
    sub     x2, x21, x19
    cmp     x2, #31
    b.le    384f
    mov     x2, #31
384:strb    wzr, [sp, x2]
    mov     x0, sp
    bl      psh_var_find
    cbnz    x0, 386f
    mov     x0, sp
    adrp    x1, psh_str_PWD
    add     x1, x1, :lo12:psh_str_PWD
    bl      psh_streq
    cbnz    w0, 386f
    mov     x0, sp
    adrp    x1, psh_str_OLDPWD
    add     x1, x1, :lo12:psh_str_OLDPWD
    bl      psh_streq
    cbnz    w0, 386f
    adrp    x1, psh_opt_nounset
    add     x1, x1, :lo12:psh_opt_nounset
    ldr     w1, [x1]
    cbz     w1, 387f
    adrp    x0, psh_str_pish_colon
    add     x0, x0, :lo12:psh_str_pish_colon
    bl      psh_eprint
    mov     x0, sp
    bl      psh_eprint
    adrp    x0, psh_str_unbound
    add     x0, x0, :lo12:psh_str_unbound
    bl      psh_eprint
    adrp    x0, psh_abort_code
    add     x0, x0, :lo12:psh_abort_code
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    str     w1, [x0]
    adrp    x0, psh_empty
    add     x0, x0, :lo12:psh_empty
    b       385f
386:mov     x0, sp
    bl      psh_var_get
    b       385f
387:adrp    x0, psh_empty
    add     x0, x0, :lo12:psh_empty
385:mov     w1, w20
    stp     x21, x30, [sp, #-16]!
    bl      psh_wb_append_exp
    ldp     x21, x30, [sp], #16
    add     sp, sp, #48
    mov     x0, x21
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_expand_brace: x0=ptr apos ${ w1=aspas -> x0=novo ptr
// ${VAR} ${#VAR} ${VAR:-d} ${VAR:=d} ${VAR:+a} ${VAR:?m}
// ${VAR-d} etc, ${VAR#pad} ${VAR##pad} ${VAR%pad} ${VAR%%pad}
// ${VAR/pat/rep} ${VAR//pat/rep} ${VAR:off:len} ${VAR^^}
// ${VAR,,} ${!VAR} ${@} ${#@} ${1} ...
psh_expand_brace:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     w20, w1
    // encontrar } correspondente (aninhamento ${ })
    mov     x21, x19
    mov     w22, #1
1:  ldrb    w0, [x21]
    cbz     w0, 2f
    cmp     w0, #'$'
    b.ne    11f
    ldrb    w0, [x21, #1]
    cmp     w0, #'{'
    b.ne    11f
    add     w22, w22, #1
    add     x21, x21, #2
    b       1b
11: cmp     w0, #'}'
    b.ne    12f
    sub     w22, w22, #1
    cbz     w22, 2f
12: add     x21, x21, #1
    b       1b
2:  sub     x2, x21, x19
    cmp     x2, #1023
    b.le    21f
    mov     x2, #1023
21: adrp    x0, psh_param_buf
    add     x0, x0, :lo12:psh_param_buf
    mov     x1, x19
    stp     x21, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x21, x20, [sp], #16
    sub     x2, x21, x19
    cmp     x2, #1023
    b.le    22f
    mov     x2, #1023
22: adrp    x0, psh_param_buf
    add     x0, x0, :lo12:psh_param_buf
    strb    wzr, [x0, x2]
    ldrb    w0, [x21]
    cbz     w0, 23f
    add     x21, x21, #1
23: str     x21, [sp, #72]          // retorno
    adrp    x23, psh_param_buf
    add     x23, x23, :lo12:psh_param_buf     // cursor dentro
    mov     w24, #0                 // comprimento pedido?
    ldrb    w0, [x23]
    cmp     w0, #'#'
    b.ne    3f
    ldrb    w0, [x23, #1]
    cbz     w0, 3f                  // ${#} = $#
    cmp     w0, #'}'
    b.eq    3f
    mov     w24, #1
    add     x23, x23, #1
3:  ldrb    w0, [x23]
    cmp     w0, #'!'
    b.ne    31f
    ldrb    w0, [x23, #1]
    bl      psh_is_name_start
    cbz     w0, 31f
    // ${!VAR} indireto
    add     x23, x23, #1
    mov     x0, x23
    bl      psh_param_name          // nome em psh_param_name
    mov     x23, x0
    adrp    x0, psh_param_name_buf
    add     x0, x0, :lo12:psh_param_name_buf
    bl      psh_var_get
    mov     x1, x0
    adrp    x0, psh_param_name2
    add     x0, x0, :lo12:psh_param_name2
    mov     w2, #32
    bl      psh_strcpy_lim
    adrp    x0, psh_param_name2
    add     x0, x0, :lo12:psh_param_name2
    bl      psh_var_get
    b       60f                      // valor em x0, resto ignorado
31: // nome / especial / digito
    mov     x0, x23
    bl      psh_param_name
    mov     x23, x0                 // resto apos nome
    adrp    x0, psh_param_name_buf
    add     x0, x0, :lo12:psh_param_name_buf
    ldrb    w0, [x0]
    cbz     w0, 90f
    // especiais de 1 carater
    adrp    x0, psh_param_name_buf
    add     x0, x0, :lo12:psh_param_name_buf
    ldrb    w0, [x0]
    cmp     w0, #'@'
    b.eq    32f
    cmp     w0, #'*'
    b.eq    32f
    cmp     w0, #'#'
    b.eq    33f
    cmp     w0, #'?'
    b.eq    34f
    cmp     w0, #'$'
    b.eq    35f
    cmp     w0, #'!'
    b.eq    36f
    bl      psh_is_digit
    cbnz    w0, 37f
    adrp    x0, psh_param_name_buf
    add     x0, x0, :lo12:psh_param_name_buf
    bl      psh_var_get
    mov     x25, x0                 // valor
    adrp    x0, psh_param_name_buf
    add     x0, x0, :lo12:psh_param_name_buf
    bl      psh_var_find
    cmp     x0, #0
    cset    w26, ne                 // definida?
    // PWD/OLDPWD contam definidas
    adrp    x0, psh_param_name_buf
    add     x0, x0, :lo12:psh_param_name_buf
    adrp    x1, psh_str_PWD
    add     x1, x1, :lo12:psh_str_PWD
    bl      psh_streq
    cbnz    w0, 38f
    adrp    x0, psh_param_name_buf
    add     x0, x0, :lo12:psh_param_name_buf
    adrp    x1, psh_str_OLDPWD
    add     x1, x1, :lo12:psh_str_OLDPWD
    bl      psh_streq
    cbz     w0, 39f
38: mov     w26, #1
39: b       50f
32: cbnz    w24, 33f                // ${#@}
    // ${@}/${*}: reutilizar logica simples join
    mov     x0, x23
    // tratar como $@: chamar expand_dollar com "@" sintetico
    adrp    x0, psh_str_at
    add     x0, x0, :lo12:psh_str_at
    mov     w1, w20
    bl      psh_expand_dollar
    b       99f
33: adrp    x0, psh_pos_argc
    add     x0, x0, :lo12:psh_pos_argc
    ldr     w0, [x0]
    b       40f
34: adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    ldr     w0, [x0]
    b       40f
35: mov     x0, #1
    b       40f
36: adrp    x0, psh_last_bg_pid
    add     x0, x0, :lo12:psh_last_bg_pid
    ldr     w0, [x0]
40: sub     sp, sp, #32
    mov     x1, sp
    bl      psh_fmt_i64
    mov     x0, sp
    mov     w1, w20
    bl      psh_wb_append_exp
    add     sp, sp, #32
    b       99f
37: adrp    x0, psh_param_name_buf
    add     x0, x0, :lo12:psh_param_name_buf
    ldrb    w0, [x0]
    sub     w0, w0, #'0'
    adrp    x1, psh_pos
    add     x1, x1, :lo12:psh_pos
    ldr     x0, [x1, w0, uxtw #3]
    mov     x25, x0
    mov     w26, #1
    ldrb    w0, [x25]
    cbnz    w0, 50f
    mov     w26, #0
50: // valor x25, definida w26, resto x23, len? w24
    cbnz    w24, 51f
    ldrb    w0, [x23]
    cbz     w0, 60f
    b       52f
51: mov     x0, x25
    bl      psh_strlen
    sub     sp, sp, #32
    mov     x1, sp
    bl      psh_fmt_i64
    mov     x0, sp
    mov     w1, w20
    bl      psh_wb_append_exp
    add     sp, sp, #32
    b       99f
60: mov     x0, x25
    mov     w1, w20
    bl      psh_wb_append_exp
    b       99f
52: // operadores
    ldrb    w0, [x23]
    cmp     w0, #':'
    b.eq    53f
    cmp     w0, #'-'
    b.eq    54f
    cmp     w0, #'='
    b.eq    54f
    cmp     w0, #'+'
    b.eq    54f
    cmp     w0, #'?'
    b.eq    54f
    cmp     w0, #'#'
    b.eq    70f
    cmp     w0, #'%'
    b.eq    71f
    cmp     w0, #'/'
    b.eq    72f
    cmp     w0, #'^'
    b.eq    73f
    cmp     w0, #','
    b.eq    74f
    cmp     w0, #'['
    b.eq    60b                     // ${VAR[0]} = VAR
    b       60b
53: ldrb    w0, [x23, #1]
    cmp     w0, #'-'
    b.eq    54f
    cmp     w0, #'='
    b.eq    54f
    cmp     w0, #'+'
    b.eq    54f
    cmp     w0, #'?'
    b.eq    54f
    // substring ${VAR:off[:len]} (espaco apos : p/ negativo)
    add     x23, x23, #1
    mov     x0, x23
    adrp    x1, psh_param_word
    add     x1, x1, :lo12:psh_param_word
    mov     w2, #512
    bl      psh_expand_string
    adrp    x0, psh_param_word
    add     x0, x0, :lo12:psh_param_word
    bl      psh_parse_i64
    mov     x22, x0                 // offset
    mov     x23, x1                 // resto
    mov     x24, #-1                // comprimento
    ldrb    w0, [x23]
    cmp     w0, #':'
    b.ne    531f
    add     x0, x23, #1
    bl      psh_parse_i64
    mov     x24, x0
531:mov     x0, x25
    bl      psh_strlen
    mov     x1, x0                  // len valor
    cmp     x22, #0
    b.ge    532f
    add     x22, x1, x22
    cmp     x22, #0
    b.ge    532f
    mov     x22, #0
532:cmp     x22, x1
    b.le    533f
    mov     x22, x1
533:sub     x2, x1, x22             // disponivel
    cmp     x24, #0
    b.lt    534f
    cmp     x24, x2
    b.ge    534f
    mov     x2, x24
534:adrp    x0, psh_param_val
    add     x0, x0, :lo12:psh_param_val
    add     x1, x25, x22
    stp     x2, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x2, x20, [sp], #16
    adrp    x0, psh_param_val
    add     x0, x0, :lo12:psh_param_val
    strb    wzr, [x0, x2]
    adrp    x0, psh_param_val
    add     x0, x0, :lo12:psh_param_val
    mov     w1, w20
    bl      psh_wb_append_exp
    b       99f
54: // :- := :+ :? - = + ?
    mov     w22, #0                 // com dois pontos?
    ldrb    w0, [x23]
    cmp     w0, #':'
    b.ne    541f
    mov     w22, #1
    add     x23, x23, #1
541:ldrb    w24, [x23]              // operador
    add     x23, x23, #1
    // vazia ou indefinida?
    mov     w0, #0
    cbz     w26, 542f
    cbz     w22, 543f
    ldrb    w0, [x25]
    cbnz    w0, 543f
542:mov     w0, #1                  // falta
543:mov     w26, w0
    cmp     w24, #'+'
    b.eq    55f
    cbz     w26, 60b                // tem valor: usar
    cmp     w24, #'?'
    b.eq    56f
    // - ou = : expandir palavra
    mov     x0, x23
    adrp    x1, psh_param_word
    add     x1, x1, :lo12:psh_param_word
    mov     w2, #512
    bl      psh_expand_string
    cmp     w24, #'='
    b.ne    544f
    adrp    x0, psh_param_name_buf
    add     x0, x0, :lo12:psh_param_name_buf
    adrp    x1, psh_param_word
    add     x1, x1, :lo12:psh_param_word
    mov     w2, #-1
    bl      psh_var_set
544:adrp    x0, psh_param_word
    add     x0, x0, :lo12:psh_param_word
    mov     w1, w20
    bl      psh_wb_append_exp
    b       99f
55: cbnz    w26, 99f                // falta: nada
    mov     x0, x23
    adrp    x1, psh_param_word
    add     x1, x1, :lo12:psh_param_word
    mov     w2, #512
    bl      psh_expand_string
    adrp    x0, psh_param_word
    add     x0, x0, :lo12:psh_param_word
    mov     w1, w20
    bl      psh_wb_append_exp
    b       99f
56: adrp    x0, psh_str_pish_colon
    add     x0, x0, :lo12:psh_str_pish_colon
    bl      psh_eprint
    adrp    x0, psh_param_name_buf
    add     x0, x0, :lo12:psh_param_name_buf
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    mov     x0, x23
    adrp    x1, psh_param_word
    add     x1, x1, :lo12:psh_param_word
    mov     w2, #512
    bl      psh_expand_string
    adrp    x0, psh_param_word
    add     x0, x0, :lo12:psh_param_word
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    mov     w1, #1
    str     w1, [x0]
    b       99f
70: mov     w22, #0                 // # prefixo curto
    add     x23, x23, #1
    ldrb    w0, [x23]
    cmp     w0, #'#'
    b.ne    701f
    mov     w22, #1                  // ## longo
    add     x23, x23, #1
701:mov     x0, x23
    adrp    x1, psh_param_word
    add     x1, x1, :lo12:psh_param_word
    mov     w2, #512
    bl      psh_expand_string
    mov     x0, x25
    adrp    x1, psh_param_word
    add     x1, x1, :lo12:psh_param_word
    mov     w2, w22
    mov     w3, #0                  // prefixo
    bl      psh_param_strip
    mov     w1, w20
    bl      psh_wb_append_exp
    b       99f
71: mov     w22, #0
    add     x23, x23, #1
    ldrb    w0, [x23]
    cmp     w0, #'%'
    b.ne    711f
    mov     w22, #1
    add     x23, x23, #1
711:mov     x0, x23
    adrp    x1, psh_param_word
    add     x1, x1, :lo12:psh_param_word
    mov     w2, #512
    bl      psh_expand_string
    mov     x0, x25
    adrp    x1, psh_param_word
    add     x1, x1, :lo12:psh_param_word
    mov     w2, w22
    mov     w3, #1                  // sufixo
    bl      psh_param_strip
    mov     w1, w20
    bl      psh_wb_append_exp
    b       99f
72: // substituicao
    mov     x0, x25
    mov     x1, x23
    bl      psh_param_subst          // -> psh_param_val
    adrp    x0, psh_param_val
    add     x0, x0, :lo12:psh_param_val
    mov     w1, w20
    bl      psh_wb_append_exp
    b       99f
73: mov     w22, #1                  // ^ maiuscula
    b       75f
74: mov     w22, #0                  // , minuscula
75: // ^^ / ,, todos; ^ / , so primeiro
    ldrb    w0, [x23, #1]
    cmp     w0, w0
    ldrb    w1, [x23]
    cmp     w0, w1
    cset    w24, eq                 // duplo?
    adrp    x0, psh_param_val
    add     x0, x0, :lo12:psh_param_val
    mov     x1, x25
    mov     w2, #512
    bl      psh_strcpy_lim
    adrp    x0, psh_param_val
    add     x0, x0, :lo12:psh_param_val
    mov     x1, #0
751:ldrb    w2, [x0, x1]
    cbz     w2, 752f
    cbz     x1, 753f
    cbz     w24, 752f
753:cbz     w22, 754f
    cmp     w2, #'a'
    b.lt    755f
    cmp     w2, #'z'
    b.gt    755f
    sub     w2, w2, #32
    strb    w2, [x0, x1]
    b       755f
754:cmp     w2, #'A'
    b.lt    755f
    cmp     w2, #'Z'
    b.gt    755f
    add     w2, w2, #32
    strb    w2, [x0, x1]
755:add     x1, x1, #1
    b       751b
752:adrp    x0, psh_param_val
    add     x0, x0, :lo12:psh_param_val
    mov     w1, w20
    bl      psh_wb_append_exp
    b       99f
90: adrp    x0, psh_str_param_err
    add     x0, x0, :lo12:psh_str_param_err
    bl      psh_eprint
99: ldr     x0, [sp, #72]
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// psh_param_name: x0=ptr -> nome em psh_param_name, x0=resto
psh_param_name:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    ldrb    w0, [x19]
    bl      psh_is_digit
    cbnz    w0, 5f
    ldrb    w0, [x19]
    cmp     w0, #'@'
    b.eq    5f
    cmp     w0, #'*'
    b.eq    5f
    cmp     w0, #'#'
    b.eq    5f
    cmp     w0, #'?'
    b.eq    5f
    cmp     w0, #'$'
    b.eq    5f
    cmp     w0, #'!'
    b.eq    5f
    cmp     w0, #'-'
    b.eq    5f
    mov     x20, #0
1:  ldrb    w0, [x19, x20]
    bl      psh_is_name_char
    cbz     w0, 2f
    cmp     x20, #31
    b.ge    2f
    adrp    x1, psh_param_name_buf
    add     x1, x1, :lo12:psh_param_name_buf
    ldrb    w0, [x19, x20]
    strb    w0, [x1, x20]
    add     x20, x20, #1
    b       1b
2:  adrp    x1, psh_param_name_buf
    add     x1, x1, :lo12:psh_param_name_buf
    strb    wzr, [x1, x20]
    add     x0, x19, x20
    b       8f
5:  adrp    x1, psh_param_name_buf
    add     x1, x1, :lo12:psh_param_name_buf
    ldrb    w0, [x19]
    strb    w0, [x1]
    strb    wzr, [x1, #1]
    add     x0, x19, #1
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// psh_param_strip: x0=valor x1=padrao w2=longo w3=sufixo
// -> x0=psh_param_val
psh_param_strip:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     w22, w3
    bl      psh_strlen
    mov     x23, x0                 // len valor
    mov     x24, #-1                // corte escolhido
    mov     x25, #0                 // k
1:  cmp     x25, x23
    b.gt    4f
    // candidato: prefixo [0,k) ou sufixo [len-k,len)
    cbz     w22, 2f
    sub     x1, x23, x25
    add     x1, x19, x1
    b       3f
2:  adrp    x0, psh_param_tmp
    add     x0, x0, :lo12:psh_param_tmp
    mov     x1, x19
    mov     x2, x25
    stp     x25, x23, [sp, #-16]!
    bl      psh_memcpy
    ldp     x25, x23, [sp], #16
    adrp    x1, psh_param_tmp
    add     x1, x1, :lo12:psh_param_tmp
    strb    wzr, [x1, x25]
3:  mov     x0, x20
    stp     x25, x23, [sp, #-16]!
    bl      psh_glob_match
    ldp     x25, x23, [sp], #16
    cbz     w0, 31f
    mov     x24, x25
    cbz     w21, 4f                 // curto: primeiro
31: add     x25, x25, #1
    b       1b
4:  mov     x9, #0
4:  cmp     x24, x9
    b.ge    5f
    mov     x24, #0
5:  cbz     w22, 6f
    sub     x2, x23, x24            // manter [0,len-k)
    adrp    x0, psh_param_val
    add     x0, x0, :lo12:psh_param_val
    mov     x1, x19
    bl      psh_memcpy
    adrp    x0, psh_param_val
    add     x0, x0, :lo12:psh_param_val
    strb    wzr, [x0, x2]
    b       8f
6:  add     x1, x19, x24            // manter [k..)
    adrp    x0, psh_param_val
    add     x0, x0, :lo12:psh_param_val
    mov     w2, #512
    bl      psh_strcpy_lim
    adrp    x0, psh_param_val
    add     x0, x0, :lo12:psh_param_val
8:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// psh_param_subst: x0=valor x1="/pat/rep" ou "//pat/rep"
// -> psh_param_val
psh_param_subst:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // valor
    mov     x20, x1                 // /...
    mov     w21, #0                 // global?
    add     x20, x20, #1
    ldrb    w0, [x20]
    cmp     w0, #'/'
    b.ne    1f
    mov     w21, #1
    add     x20, x20, #1
1:  // padrao ate '/' nao escapado
    mov     x22, x20
11: ldrb    w0, [x22]
    cbz     w0, 12f
    cmp     w0, #'/'
    b.eq    12f
    cmp     w0, #'\\'
    b.ne    111f
    add     x22, x22, #1
111:add     x22, x22, #1
    b       11b
12: sub     x2, x22, x20
    cmp     x2, #255
    b.le    121f
    mov     x2, #255
121:adrp    x0, psh_param_pat
    add     x0, x0, :lo12:psh_param_pat
    mov     x1, x20
    stp     x22, x21, [sp, #-16]!
    bl      psh_memcpy
    ldp     x22, x21, [sp], #16
    sub     x2, x22, x20
    cmp     x2, #255
    b.le    122f
    mov     x2, #255
122:adrp    x0, psh_param_pat
    add     x0, x0, :lo12:psh_param_pat
    strb    wzr, [x0, x2]
    ldrb    w0, [x22]
    cbz     w0, 13f
    add     x22, x22, #1
13: mov     x0, x22
    adrp    x1, psh_param_rep
    add     x1, x1, :lo12:psh_param_rep
    mov     w2, #256
    bl      psh_expand_string
    // expandir padrao tambem ($)
    adrp    x0, psh_param_pat
    add     x0, x0, :lo12:psh_param_pat
    adrp    x1, psh_param_tmp
    add     x1, x1, :lo12:psh_param_tmp
    mov     w2, #512
    bl      psh_expand_string
    adrp    x0, psh_param_pat
    add     x0, x0, :lo12:psh_param_pat
    adrp    x1, psh_param_tmp
    add     x1, x1, :lo12:psh_param_tmp
    mov     w2, #256
    bl      psh_strcpy_lim
    // construir resultado
    adrp    x0, psh_param_val
    add     x0, x0, :lo12:psh_param_val
    strb    wzr, [x0]
    mov     x23, #0                 // pos no valor
    mov     x0, x19
    bl      psh_strlen
    mov     x24, x0                 // len
    mov     w25, #0                 // ja substituiu?
2:  cmp     x23, x24
    b.gt    8f
    cbz     w21, 21f
    b       22f
21: cbnz     w25, 7f                // so primeira: copiar resto
22: // tentar casamento mais longo em x23
    sub     x26, x24, x23           // comprimento tentado
23: mov     x9, #1
23: cmp     x26, x9
    b.lt    6f
    adrp    x0, psh_param_tmp
    add     x0, x0, :lo12:psh_param_tmp
    add     x1, x19, x23
    mov     x2, x26
    stp     x23, x26, [sp, #-16]!
    bl      psh_memcpy
    ldp     x23, x26, [sp], #16
    adrp    x0, psh_param_tmp
    add     x0, x0, :lo12:psh_param_tmp
    strb    wzr, [x0, x26]
    adrp    x0, psh_param_pat
    add     x0, x0, :lo12:psh_param_pat
    adrp    x1, psh_param_tmp
    add     x1, x1, :lo12:psh_param_tmp
    stp     x23, x26, [sp, #-16]!
    bl      psh_glob_match
    ldp     x23, x26, [sp], #16
    cbnz    w0, 5f
    sub     x26, x26, #1
    b       23b
5:  adrp    x0, psh_param_val
    add     x0, x0, :lo12:psh_param_val
    adrp    x1, psh_param_rep
    add     x1, x1, :lo12:psh_param_rep
    mov     w2, #512
    stp     x23, x26, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x23, x26, [sp], #16
    add     x23, x23, x26
    mov     w25, #1
    b       2b
6:  cmp     x23, x24
    b.ge    8f
    // copiar 1 carater
    adrp    x0, psh_param_val
    add     x0, x0, :lo12:psh_param_val
    bl      psh_strlen
    cmp     x0, #510
    b.ge    8f
    adrp    x1, psh_param_val
    add     x1, x1, :lo12:psh_param_val
    ldrb    w2, [x19, x23]
    strb    w2, [x1, x0]
    add     x0, x0, #1
    strb    wzr, [x1, x0]
    add     x23, x23, #1
    b       2b
7:  add     x1, x19, x23
    adrp    x0, psh_param_val
    add     x0, x0, :lo12:psh_param_val
    mov     w2, #512
    bl      psh_strcat_lim
8:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ---------- palavra (aspas/expansao/curinga/chaves) ----------
// psh_word_end: x0=ptr -> x0=fim da palavra crua
psh_word_end:
    mov     x1, x0
1:  ldrb    w2, [x1]
    cbz     w2, 9f
    cmp     w2, #' '
    b.eq    9f
    cmp     w2, #9
    b.eq    9f
    cmp     w2, #10
    b.eq    9f
    cmp     w2, #';'
    b.eq    9f
    cmp     w2, #'&'
    b.eq    9f
    cmp     w2, #'|'
    b.eq    9f
    cmp     w2, #'<'
    b.eq    9f
    cmp     w2, #'>'
    b.eq    9f
    cmp     w2, #'\\'
    b.ne    2f
    add     x1, x1, #2
    b       1b
2:  cmp     w2, #39
    b.ne    3f
    add     x1, x1, #1
21: ldrb    w2, [x1]
    cbz     w2, 9f
    add     x1, x1, #1
    cmp     w2, #39
    b.ne    21b
    b       1b
3:  cmp     w2, #'"'
    b.ne    4f
    add     x1, x1, #1
31: ldrb    w2, [x1]
    cbz     w2, 9f
    cmp     w2, #'\\'
    b.ne    32f
    add     x1, x1, #2
    b       31b
32: cmp     w2, #'$'
    b.ne    33f
    ldrb    w2, [x1, #1]
    cmp     w2, #'('
    b.ne    33f
    stp     x1, x30, [sp, #-16]!
    add     x0, x1, #2
    bl      psh_find_close
    mov     x1, x0
    ldp     x0, x30, [sp], #16
    ldrb    w2, [x1]
    cbz     w2, 9f
    add     x1, x1, #1
    b       31b
33: add     x1, x1, #1
    cmp     w2, #'"'
    b.ne    31b
    b       1b
4:  cmp     w2, #'$'
    b.ne    5f
    ldrb    w2, [x1, #1]
    cmp     w2, #'('
    b.ne    41f
    stp     x1, x30, [sp, #-16]!
    add     x0, x1, #2
    bl      psh_find_close
    mov     x1, x0
    ldp     x0, x30, [sp], #16
    ldrb    w2, [x1]
    cbz     w2, 9f
    add     x1, x1, #1
    // $((...)) tem segundo )
    ldrb    w2, [x1]
    cmp     w2, #')'
    b.ne    1b
    // so consumir se era $(( : verificar para tras nao da;
    // consumir ) extra apenas se proximo nao for operador
    // (echo $((1))x) - heuristica: consumir sempre aqui
    // porque find_close fechou o ( interior de $( (.
    add     x1, x1, #1
    b       1b
41: cmp     w2, #'{'
    b.ne    5f
    add     x1, x1, #2
    mov     w3, #1
42: ldrb    w2, [x1]
    cbz     w2, 9f
    cmp     w2, #'$'
    b.ne    43f
    ldrb    w2, [x1, #1]
    cmp     w2, #'{'
    b.ne    43f
    add     w3, w3, #1
    add     x1, x1, #2
    b       42b
43: cmp     w2, #'}'
    b.ne    44f
    sub     w3, w3, #1
    add     x1, x1, #1
    cbz     w3, 1b
    b       42b
44: add     x1, x1, #1
    b       42b
5:  add     x1, x1, #1
    b       1b
9:  mov     x0, x1
    ret

// psh_parse_word: x0=ptr -> x0=novo ptr, w1=argc adicionado
psh_parse_word:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    bl      psh_argc_cur
    mov     w24, w0
    mov     x0, x19
    bl      psh_word_end
    mov     x20, x0                 // fim cru
    // expansao de chaves {a,b} {1..5}?
    mov     x0, x19
    mov     x1, x20
    bl      psh_brace_expand
    cbnz    w0, 98f
    bl      psh_wb_begin
    mov     x21, x19                // cursor
    mov     w22, #1                 // inicio da palavra?
1:  cmp     x21, x20
    b.ge    8f
    ldrb    w0, [x21]
    cmp     w0, #'~'
    b.ne    2f
    cbz     w22, 2f
    // ~ ~/... ~utilizador ~+ ~-
    ldrb    w0, [x21, #1]
    cbz     w0, 11f
    cmp     w0, #'/'
    b.eq    11f
    cmp     w0, #' '
    b.eq    11f
    cmp     w0, #9
    b.eq    11f
    cmp     w0, #';'
    b.eq    11f
    cmp     w0, #'|'
    b.eq    11f
    cmp     w0, #'&'
    b.eq    11f
    cmp     w0, #')'
    b.eq    11f
    cmp     w0, #10
    b.eq    11f
    cmp     w0, #'+'
    b.eq    12f
    cmp     w0, #'-'
    b.eq    13f
    // ~nome -> /Usuario/nome (prefixo da casa)
    adrp    x0, psh_home
    add     x0, x0, :lo12:psh_home
    bl      psh_basename
    // casa = /Usuario/login: pai = ate ultimo /
    adrp    x1, psh_home
    add     x1, x1, :lo12:psh_home
    sub     x2, x0, x1              // len pai com /
    adrp    x0, psh_tilde_buf
    add     x0, x0, :lo12:psh_tilde_buf
    mov     x1, x1
    stp     x21, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x21, x20, [sp], #16
    adrp    x0, psh_home
    add     x0, x0, :lo12:psh_home
    bl      psh_basename
    adrp    x1, psh_home
    add     x1, x1, :lo12:psh_home
    sub     x2, x0, x1
    adrp    x0, psh_tilde_buf
    add     x0, x0, :lo12:psh_tilde_buf
    strb    wzr, [x0, x2]
    adrp    x0, psh_tilde_buf
    add     x0, x0, :lo12:psh_tilde_buf
    mov     w1, #1
    bl      psh_wb_append
    add     x21, x21, #1
    b       19f
11: adrp    x0, psh_home
    add     x0, x0, :lo12:psh_home
    mov     w1, #1
    bl      psh_wb_append
    add     x21, x21, #1
    b       19f
12: adrp    x0, pish_cwd
    add     x0, x0, :lo12:pish_cwd
    mov     w1, #1
    bl      psh_wb_append
    add     x21, x21, #2
    b       19f
13: adrp    x0, pish_oldpwd
    add     x0, x0, :lo12:pish_oldpwd
    ldrb    w0, [x0]
    cbnz    w0, 131f
    adrp    x0, psh_home
    add     x0, x0, :lo12:psh_home
131:mov     w1, #1
    bl      psh_wb_append
    add     x21, x21, #2
    b       19f
2:  cmp     w0, #'\\'
    b.ne    3f
    ldrb    w0, [x21, #1]
    cbz     w0, 8f
    cmp     w0, #10
    b.eq    21f
    bl      psh_wb_putc
21: add     x21, x21, #2
    b       19f
3:  cmp     w0, #39
    b.ne    4f
    adrp    x0, psh_wb_started
    add     x0, x0, :lo12:psh_wb_started
    mov     w1, #1
    str     w1, [x0]
    add     x21, x21, #1
31: cmp     x21, x20
    b.ge    8f
    ldrb    w0, [x21]
    cmp     w0, #39
    b.eq    32f
    bl      psh_wb_putc
    add     x21, x21, #1
    b       31b
32: add     x21, x21, #1
    b       19f
4:  cmp     w0, #'"'
    b.ne    5f
    adrp    x0, psh_wb_started
    add     x0, x0, :lo12:psh_wb_started
    mov     w1, #1
    str     w1, [x0]
    add     x21, x21, #1
41: cmp     x21, x20
    b.ge    8f
    ldrb    w0, [x21]
    cmp     w0, #'"'
    b.eq    42f
    cmp     w0, #'$'
    b.eq    43f
    cmp     w0, #'`'
    b.eq    44f
    cmp     w0, #'\\'
    b.ne    45f
    ldrb    w0, [x21, #1]
    cmp     w0, #'$'
    b.eq    46f
    cmp     w0, #'`'
    b.eq    46f
    cmp     w0, #'"'
    b.eq    46f
    cmp     w0, #'\\'
    b.eq    46f
    cmp     w0, #10
    b.eq    47f
    mov     w0, #'\\'
    bl      psh_wb_putc
    add     x21, x21, #1
    b       41b
46: bl      psh_wb_putc
    add     x21, x21, #2
    b       41b
47: add     x21, x21, #2
    b       41b
45: bl      psh_wb_putc
    add     x21, x21, #1
    b       41b
43: add     x0, x21, #1
    mov     w1, #1
    bl      psh_expand_dollar
    mov     x21, x0
    b       41b
44: add     x0, x21, #1
    mov     w1, #1
    bl      psh_expand_backtick
    mov     x21, x0
    b       41b
42: add     x21, x21, #1
    b       19f
5:  cmp     w0, #'$'
    b.ne    6f
    add     x0, x21, #1
    mov     w1, #0
    bl      psh_expand_dollar
    mov     x21, x0
    b       19f
6:  cmp     w0, #'`'
    b.ne    7f
    add     x0, x21, #1
    mov     w1, #0
    bl      psh_expand_backtick
    mov     x21, x0
    b       19f
7:  cmp     w0, #'*'
    b.eq    71f
    cmp     w0, #'?'
    b.eq    71f
    cmp     w0, #'['
    b.ne    72f
71: adrp    x1, psh_wb_glob
    add     x1, x1, :lo12:psh_wb_glob
    mov     w2, #1
    str     w2, [x1]
72: bl      psh_wb_putc
    add     x21, x21, #1
19: mov     w22, #0
    b       1b
8:  bl      psh_wb_commit
98: bl      psh_argc_cur
    sub     w1, w0, w24
    mov     x0, x20
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_brace_expand: x0=inicio x1=fim -> w0=1 se expandiu
// (e ja acrescentou palavras via psh_parse_word recursivo)
psh_brace_expand:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    str     x27, [sp, #88]
    mov     x27, #0                 // largura zero-pad
    mov     x19, x0
    mov     x20, x1
    // procurar { nao citado com , ou .. dentro
    mov     x21, x19
    mov     w22, #0                 // aspas simples?
    mov     w23, #0                 // aspas duplas?
1:  cmp     x21, x20
    b.ge    90f
    ldrb    w0, [x21]
    cbnz    w22, 11f
    cbnz    w23, 12f
    cmp     w0, #39
    b.ne    13f
    mov     w22, #1
    b       19f
13: cmp     w0, #'"'
    b.ne    14f
    mov     w23, #1
    b       19f
14: cmp     w0, #'\\'
    b.ne    15f
    add     x21, x21, #2
    b       1b
15: cmp     w0, #'$'
    b.ne    16f
    ldrb    w0, [x21, #1]
    cmp     w0, #'{'
    b.ne    16f
    // saltar ${...}
    add     x21, x21, #2
    mov     w24, #1
151:cmp     x21, x20
    b.ge    90f
    ldrb    w0, [x21]
    cmp     w0, #'}'
    b.ne    152f
    sub     w24, w24, #1
    add     x21, x21, #1
    cbz     w24, 1b
    b       151b
152:add     x21, x21, #1
    b       151b
16: cmp     w0, #'{'
    b.eq    2f
    b       19f
11: cmp     w0, #39
    b.ne    19f
    mov     w22, #0
    b       19f
12: cmp     w0, #'"'
    b.ne    19f
    mov     w23, #0
19: add     x21, x21, #1
    b       1b
2:  // x21 = '{' ; encontrar '}' correspondente
    mov     x24, x21
    mov     w25, #0
    mov     w26, #0                 // tem virgula/range?
21: add     x24, x24, #1
    cmp     x24, x20
    b.ge    90f
    ldrb    w0, [x24]
    cmp     w0, #'\\'
    b.ne    22f
    add     x24, x24, #1
    b       21b
22: cmp     w0, #'{'
    b.ne    23f
    add     w25, w25, #1
    b       21b
23: cmp     w0, #'}'
    b.ne    24f
    cbz     w25, 3f
    sub     w25, w25, #1
    b       21b
24: cbnz    w25, 21b
    cmp     w0, #','
    b.ne    25f
    mov     w26, #1
    b       21b
25: cmp     w0, #'.'
    b.ne    21b
    ldrb    w0, [x24, #1]
    cmp     w0, #'.'
    b.ne    21b
    mov     w26, #2
    b       21b
3:  cbz     w26, 90f
    // x21={ x24=} ; prefixo [x19,x21) sufixo (x24,x20)
    cmp     w26, #2
    b.eq    5f
    // alternativas por virgula nivel 0
    add     x25, x21, #1            // inicio alternativa
    mov     x26, x25
4:  cmp     x26, x24
    b.gt    49f
    ldrb    w0, [x26]
    cmp     x26, x24
    b.eq    41f
    cmp     w0, #'{'
    b.ne    42f
    // saltar grupo aninhado
    mov     w1, #1
43: add     x26, x26, #1
    cmp     x26, x24
    b.ge    41f
    ldrb    w0, [x26]
    cmp     w0, #'{'
    b.ne    44f
    add     w1, w1, #1
    b       43b
44: cmp     w0, #'}'
    b.ne    43b
    sub     w1, w1, #1
    cbnz    w1, 43b
    add     x26, x26, #1
    b       4b
42: cmp     w0, #','
    b.ne    45f
41: // alternativa [x25,x26)
    sub     sp, sp, #1024
    mov     x0, sp
    mov     x1, x19
    sub     x2, x21, x19
    stp     x25, x26, [sp, #-16]!
    bl      psh_memcpy
    ldp     x25, x26, [sp], #16
    sub     x2, x21, x19
    add     x0, sp, x2
    mov     x1, x25
    sub     x2, x26, x25
    stp     x25, x26, [sp, #-16]!
    bl      psh_memcpy
    ldp     x25, x26, [sp], #16
    sub     x2, x21, x19
    sub     x3, x26, x25
    add     x2, x2, x3
    add     x0, sp, x2
    add     x1, x24, #1
    sub     x2, x20, x1
    stp     x25, x26, [sp, #-16]!
    bl      psh_memcpy
    ldp     x25, x26, [sp], #16
    sub     x2, x21, x19
    sub     x3, x26, x25
    add     x2, x2, x3
    add     x3, x24, #1
    sub     x3, x20, x3
    add     x2, x2, x3
    cmp     x2, #1023
    b.le    46f
    mov     x2, #1023
46: strb    wzr, [sp, x2]
    mov     x0, sp
    stp     x25, x26, [sp, #-16]!
    bl      psh_parse_word
    ldp     x25, x26, [sp], #16
    add     sp, sp, #1024
    cmp     x26, x24
    b.ge    49f
    add     x26, x26, #1
    mov     x25, x26
    b       4b
45: add     x26, x26, #1
    b       4b
49: mov     w0, #1
    b       99f
5:  // intervalo {a..b[..passo]} numerico ou letra
    add     x0, x24, #1
    str     x0, [sp, #80]           // sufixo
    add     x0, x21, #1
    bl      psh_parse_i64
    mov     x25, x0                 // inicio (se numero)
    mov     x26, x1
    ldrb    w0, [x26]
    cmp     w0, #'.'
    b.eq    51f
    // letras
    add     x0, x21, #1
    ldrb    w25, [x0]
    ldrb    w9, [x0, #1]
    cmp     w9, #'.'
    b.ne    90f
    ldrb    w26, [x0, #3]           // letra fim
    mov     w22, #1
    cmp     w26, w25
    b.ge    52f
    mov     w22, #-1
52: mov     w23, w25
521:sub     sp, sp, #1024
    mov     x0, sp
    mov     x1, x19
    sub     x2, x21, x19
    stp     x23, x26, [sp, #-16]!
    bl      psh_memcpy
    ldp     x23, x26, [sp], #16
    sub     x2, x21, x19
    strb    w23, [sp, x2]
    add     x2, x2, #1
    add     x0, sp, x2
    add     x1, x24, #1
    sub     x2, x20, x1
    stp     x23, x26, [sp, #-16]!
    bl      psh_memcpy
    ldp     x23, x26, [sp], #16
    sub     x2, x21, x19
    add     x2, x2, #1
    add     x3, x24, #1
    sub     x3, x20, x3
    add     x2, x2, x3
    strb    wzr, [sp, x2]
    mov     x0, sp
    stp     x23, x26, [sp, #-16]!
    bl      psh_parse_word
    ldp     x23, x26, [sp], #16
    add     sp, sp, #1024
    cmp     w23, w26
    b.eq    49b
    add     w23, w23, w22
    b       521b
51: // numerico: fim apos ..
    // largura zero-pad se inicio/fim com zero a esquerda
    add     x9, x21, #1             // inicio token
    sub     x10, x26, x9            // len inicio
    str     x10, [sp, #72]
    ldrb    w11, [x9]
    cmp     w11, #'-'
    b.ne    511f
    add     x9, x9, #1
    sub     x10, x10, #1
511:mov     x27, #0
    ldrb    w11, [x9]
    cmp     w11, #'0'
    b.ne    515f
    cmp     x10, #2
    b.lt    515f
    mov     x27, x10
515:
    add     x0, x26, #2
    mov     x9, x0                  // inicio token fim
    stp     x9, x26, [sp, #-16]!
    bl      psh_parse_i64
    ldp     x9, x26, [sp], #16
    sub     x10, x1, x9             // len fim
    ldrb    w11, [x9]
    cmp     w11, #'-'
    b.ne    512f
    add     x9, x9, #1
    sub     x10, x10, #1
512:ldrb    w11, [x9]
    cmp     w11, #'0'
    b.ne    514f
    cmp     x10, #2
    b.lt    514f
    cmp     x10, x27
    b.le    514f
    mov     x27, x10
514:mov     x26, x0                 // fim
    mov     x22, #1                 // passo
    ldrb    w0, [x1]
    cmp     w0, #'.'
    b.ne    53f
    add     x0, x1, #2
    bl      psh_parse_i64
    cbz     x0, 53f
    cmp     x0, #0
    b.ge    531f
    neg     x0, x0
531:mov     x22, x0
53: cmp     x26, x25
    b.ge    54f
    neg     x22, x22
54: mov     x23, x25
    mov     w24, #0                 // contador trava
541:cmp     w24, #1000
    b.ge    49b
    sub     sp, sp, #1024
    mov     x0, sp
    mov     x1, x19
    sub     x2, x21, x19
    stp     x23, x26, [sp, #-16]!
    bl      psh_memcpy
    ldp     x23, x26, [sp], #16
    sub     x2, x21, x19
    strb    wzr, [sp, x2]
    mov     x0, x23
    add     x1, sp, #512
    stp     x23, x26, [sp, #-16]!
    bl      psh_fmt_i64
    ldp     x23, x26, [sp], #16
    cbz     x27, 543f
    add     x9, sp, #512            // numero formatado
    mov     x10, #0                 // len
544:ldrb    w11, [x9, x10]
    cbz     w11, 545f
    add     x10, x10, #1
    b       544b
545:mov     x11, #0                 // offset sinal
    ldrb    w12, [x9]
    cmp     w12, #'-'
    b.ne    546f
    mov     x11, #1
546:sub     x12, x10, x11           // digitos
    cmp     x12, x27
    b.ge    543f
    sub     x13, x27, x12           // zeros a inserir
    // deslocar digitos para a direita
    mov     x14, x10
547:cmp     x14, x11
    b.le    548f
    sub     x14, x14, #1
    ldrb    w15, [x9, x14]
    add     x16, x14, x13
    strb    w15, [x9, x16]
    b       547b
548:add     x14, x10, x13
    strb    wzr, [x9, x14]
    mov     x14, x11
549:cmp     x13, #0
    b.le    543f
    mov     w15, #'0'
    strb    w15, [x9, x14]
    add     x14, x14, #1
    sub     x13, x13, #1
    b       549b
543:mov     x0, sp
    add     x1, sp, #512
    mov     w2, #1024
    stp     x23, x26, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x23, x26, [sp], #16
    // sufixo apos } (frame esta 1024 acima: [sp,#1104])
    mov     x0, sp
    stp     x23, x26, [sp, #-16]!
    bl      psh_strlen
    ldp     x23, x26, [sp], #16
    str     x0, [sp, #1112]         // len prefixo+numero
    add     x0, sp, x0
    ldr     x1, [sp, #1104]
    sub     x2, x20, x1
    stp     x23, x26, [sp, #-16]!
    bl      psh_memcpy
    ldp     x23, x26, [sp], #16
    ldr     x0, [sp, #1112]
    ldr     x1, [sp, #1104]
    sub     x2, x20, x1
    add     x0, x0, x2
    strb    wzr, [sp, x0]
    mov     x0, sp
    stp     x23, x26, [sp, #-16]!
    bl      psh_parse_word
    ldp     x23, x26, [sp], #16
    add     sp, sp, #1024
    cmp     x23, x26
    b.eq    49b
    add     x23, x23, x22
    add     w24, w24, #1
    // parar se passou do fim
    cmp     x22, #0
    b.gt    542f
    cmp     x23, x26
    b.lt    49b
    b       541b
542:cmp     x23, x26
    b.gt    49b
    b       541b
90: mov     w0, #0
99: ldr     x27, [sp, #88]
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// psh_tokenize_words: x0=str -> w0=argc (argv piscina atual,
// sem reset: quem chama faz psh_stage_reset antes)
psh_tokenize_words:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
1:  ldrb    w0, [x19]
    cbz     w0, 9f
    cmp     w0, #' '
    b.eq    2f
    cmp     w0, #9
    b.eq    2f
    cmp     w0, #10
    b.eq    2f
    cmp     w0, #'#'
    b.eq    9f
    cmp     w0, #';'
    b.eq    9f
    cmp     w0, #'&'
    b.eq    9f
    cmp     w0, #'|'
    b.eq    9f
    mov     x0, x19
    bl      psh_parse_word
    cmp     x0, x19
    b.ne    3f
    add     x0, x0, #1              // progresso garantido
3:
    mov     x19, x0
    b       1b
2:  add     x19, x19, #1
    b       1b
9:  bl      psh_argc_cur
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// psh_is_assignment: x0=ptr -> w0=1 se NOME=... (nome valido)
// e x1=ptr do '='
psh_is_assignment:
    mov     x1, x0
    ldrb    w0, [x1]
    stp     x1, x30, [sp, #-16]!
    bl      psh_is_name_start
    ldp     x1, x30, [sp], #16
    cbz     w0, 9f
1:  add     x1, x1, #1
    ldrb    w0, [x1]
    stp     x1, x30, [sp, #-16]!
    bl      psh_is_name_char
    ldp     x1, x30, [sp], #16
    cbnz    w0, 1b
    ldrb    w0, [x1]
    cmp     w0, #'='
    b.ne    9f
    ldrb    w0, [x1, #1]
    cmp     w0, #'='
    b.eq    9f
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// psh_parse_assignment: x0=ptr x1=nome_out(32) x2=valor_out(512)
// -> x0=novo ptr. Valor sem divisao/curinga; ~ apos = e :
psh_parse_assignment:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    bl      psh_is_assignment
    mov     x22, x1                 // '='
    sub     x2, x22, x19
    cmp     x2, #31
    b.le    1f
    mov     x2, #31
1:  mov     x0, x20
    mov     x1, x19
    stp     x22, x21, [sp, #-16]!
    bl      psh_memcpy
    ldp     x22, x21, [sp], #16
    sub     x2, x22, x19
    cmp     x2, #31
    b.le    11f
    mov     x2, #31
11: strb    wzr, [x20, x2]
    add     x23, x22, #1            // valor cru
    mov     x0, x23
    bl      psh_word_end
    mov     x24, x0                 // fim
    sub     x2, x24, x23
    cmp     x2, #511
    b.le    2f
    mov     x2, #511
2:  adrp    x0, psh_assign_raw
    add     x0, x0, :lo12:psh_assign_raw
    mov     x1, x23
    stp     x24, x21, [sp, #-16]!
    bl      psh_memcpy
    ldp     x24, x21, [sp], #16
    sub     x2, x24, x23
    cmp     x2, #511
    b.le    21f
    mov     x2, #511
21: adrp    x0, psh_assign_raw
    add     x0, x0, :lo12:psh_assign_raw
    strb    wzr, [x0, x2]
    // ~ inicial no valor
    adrp    x0, psh_assign_raw
    add     x0, x0, :lo12:psh_assign_raw
    ldrb    w0, [x0]
    cmp     w0, #'~'
    b.ne    3f
    adrp    x0, psh_assign_raw
    add     x0, x0, :lo12:psh_assign_raw
    ldrb    w0, [x0, #1]
    cbz     w0, 22f
    cmp     w0, #'/'
    b.ne    3f
22: mov     x0, x21
    adrp    x1, psh_home
    add     x1, x1, :lo12:psh_home
    mov     w2, #512
    bl      psh_strcpy_lim
    adrp    x0, psh_assign_raw
    add     x0, x0, :lo12:psh_assign_raw
    add     x0, x0, #1
    adrp    x1, psh_param_word
    add     x1, x1, :lo12:psh_param_word
    mov     w2, #512
    bl      psh_expand_string
    mov     x0, x21
    adrp    x1, psh_param_word
    add     x1, x1, :lo12:psh_param_word
    mov     w2, #512
    bl      psh_strcat_lim
    b       8f
3:  adrp    x0, psh_assign_raw
    add     x0, x0, :lo12:psh_assign_raw
    mov     x1, x21
    mov     w2, #512
    bl      psh_expand_string
8:  mov     x0, x24
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- executor: listas e construtos ----------
// psh_scan_stmt: x0=inicio x1=fim -> x0=fim_stmt w1=separador
// separador: 0=fim ';' '\n' '&' 256='&&' 257='||'
// Respeita aspas, $(...), ${...}, parenteses, { grupo; } e
// profundidade de construtos if/for/while/until/case.
psh_scan_stmt:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // cursor
    mov     x20, x1                 // fim
    mov     w21, #0                 // profundidade construto
    mov     w22, #0                 // parenteses
    mov     w23, #0                 // chaves grupo
    mov     w24, #1                 // posicao de comando?
1:  cmp     x19, x20
    b.ge    90f
    ldrb    w0, [x19]
    cmp     w0, #'\\'
    b.ne    2f
    add     x19, x19, #2
    mov     w24, #0
    b       1b
2:  cmp     w0, #39
    b.ne    3f
    add     x19, x19, #1
21: cmp     x19, x20
    b.ge    90f
    ldrb    w0, [x19]
    add     x19, x19, #1
    cmp     w0, #39
    b.ne    21b
    mov     w24, #0
    b       1b
3:  cmp     w0, #'"'
    b.ne    4f
    add     x19, x19, #1
31: cmp     x19, x20
    b.ge    90f
    ldrb    w0, [x19]
    cmp     w0, #'\\'
    b.ne    32f
    add     x19, x19, #2
    b       31b
32: add     x19, x19, #1
    cmp     w0, #'"'
    b.ne    31b
    mov     w24, #0
    b       1b
4:  cmp     w0, #'#'
    b.ne    5f
    cbz     w24, 41f
    // comentario ate fim da linha
42: cmp     x19, x20
    b.ge    90f
    ldrb    w0, [x19]
    cmp     w0, #10
    b.eq    1b
    add     x19, x19, #1
    b       42b
41: add     x19, x19, #1
    b       1b
5:  cmp     w0, #'$'
    b.ne    6f
    ldrb    w0, [x19, #1]
    cmp     w0, #'('
    b.ne    51f
    add     x0, x19, #2
    stp     x19, x20, [sp, #-16]!
    bl      psh_find_close
    mov     x19, x0
    ldp     x0, x20, [sp], #16
    cmp     x19, x20
    b.ge    90f
    add     x19, x19, #1
    ldrb    w0, [x19]
    cmp     w0, #')'
    b.ne    52f
    // possivel segundo ) de $((: consumir se anterior era ((
    ldrb    w0, [x0, #2]
    cmp     w0, #'('
    b.ne    52f
    add     x19, x19, #1
52: mov     w24, #0
    b       1b
51: cmp     w0, #'{'
    b.ne    6f
    add     x19, x19, #2
    mov     w25, #1
53: cmp     x19, x20
    b.ge    90f
    ldrb    w0, [x19]
    cmp     w0, #'$'
    b.ne    54f
    ldrb    w0, [x19, #1]
    cmp     w0, #'{'
    b.ne    54f
    add     w25, w25, #1
    add     x19, x19, #2
    b       53b
54: cmp     w0, #'}'
    b.ne    55f
    sub     w25, w25, #1
    add     x19, x19, #1
    cbz     w25, 56f
    b       53b
55: add     x19, x19, #1
    b       53b
56: mov     w24, #0
    b       1b
6:  cmp     w0, #'('
    b.ne    61f
    add     w22, w22, #1
    add     x19, x19, #1
    mov     w24, #1
    b       1b
61: cmp     w0, #')'
    b.ne    62f
    cbz     w22, 611f
    sub     w22, w22, #1
611:add     x19, x19, #1
    mov     w24, #0
    b       1b
62: cmp     w0, #'{'
    b.ne    63f
    cbnz    w24, 620f
    // { de grupo/funcao: " { " ou ") {" (nao {a,b})
    ldrb    w0, [x19, #1]
    cmp     w0, #' '
    b.eq    620f
    cmp     w0, #9
    b.eq    620f
    cmp     w0, #10
    b.eq    620f
    cmp     w0, #';'
    b.ne    621f
620:add     w23, w23, #1
621:add     x19, x19, #1
    mov     w24, #1
    b       1b
63: cmp     w0, #'}'
    b.ne    64f
    cbz     w23, 631f
    sub     w23, w23, #1
631:add     x19, x19, #1
    mov     w24, #0
    b       1b
64: // separadores so no nivel 0
    cbnz    w21, 7f
    cbnz    w22, 7f
    cbnz    w23, 7f
    cmp     w0, #';'
    b.eq    80f
    cmp     w0, #10
    b.eq    80f
    cmp     w0, #'&'
    b.ne    65f
    ldrb    w0, [x19, #-1]
    cmp     w0, #'>'
    b.eq    7f                      // >&2 / 2>&1 redirecao
    ldrb    w0, [x19, #1]
    cmp     w0, #'&'
    b.eq    81f
    cmp     w0, #'>'
    b.eq    7f                      // &> redirecao
    mov     w1, #'&'
    mov     x0, x19
    b       99f
65: cmp     w0, #'|'
    b.ne    7f
    ldrb    w0, [x19, #1]
    cmp     w0, #'|'
    b.eq    82f
    b       7f                      // pipe: dentro do stmt
80: ldrb    w1, [x19]
    mov     x0, x19
    b       99f
81: mov     w1, #256
    mov     x0, x19
    b       99f
82: mov     w1, #257
    mov     x0, x19
    b       99f
7:  // palavra? verificar palavras-chave em posicao comando
    ldrb    w0, [x19]
    bl      psh_is_name_start
    cbz     w0, 71f
    mov     x25, x19
72: cmp     x25, x20
    b.ge    73f
    ldrb    w0, [x25]
    bl      psh_is_name_char
    cbz     w0, 73f
    add     x25, x25, #1
    b       72b
73: cbz     w24, 74f
    // copiar palavra p/ psh_kw_buf e comparar
    sub     x2, x25, x19
    cmp     x2, #15
    b.gt    74f
    adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    mov     x1, x19
    stp     x25, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x25, x20, [sp], #16
    sub     x2, x25, x19
    adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    strb    wzr, [x0, x2]
    adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    adrp    x1, psh_kw_open
    add     x1, x1, :lo12:psh_kw_open
    bl      psh_word_in_list
    cbz     w0, 75f
    add     w21, w21, #1
    b       74f
75: adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    adrp    x1, psh_kw_close
    add     x1, x1, :lo12:psh_kw_close
    bl      psh_word_in_list
    cbz     w0, 76f
    cbz     w21, 74f
    sub     w21, w21, #1
    b       74f
76: adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    adrp    x1, psh_kw_cmdpos
    add     x1, x1, :lo12:psh_kw_cmdpos
    bl      psh_word_in_list
    cbz     w0, 74f
    mov     x19, x25
    mov     w24, #1
    b       1b
74: mov     x19, x25
    mov     w24, #0
    b       1b
71: ldrb    w0, [x19]
    cmp     w0, #' '
    b.eq    711f
    cmp     w0, #9
    b.eq    711f
    cmp     w0, #';'
    b.eq    712f
    cmp     w0, #10
    b.eq    712f
    cmp     w0, #'|'
    b.eq    712f
    cmp     w0, #'&'
    b.eq    712f
    cmp     w0, #'!'
    b.eq    712f
    mov     w24, #0
    add     x19, x19, #1
    b       1b
711:add     x19, x19, #1
    b       1b
712:mov     w24, #1
    add     x19, x19, #1
    b       1b
90: mov     x0, x20
    mov     w1, #0
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// psh_word_in_list: x0=palavra x1=lista "a b c" -> w0=1/0
psh_word_in_list:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
1:  ldrb    w0, [x20]
    cbz     w0, 9f
    mov     x1, x20
2:  ldrb    w0, [x1]
    cbz     w0, 3f
    cmp     w0, #' '
    b.eq    3f
    add     x1, x1, #1
    b       2b
3:  sub     x2, x1, x20
    mov     x0, x19
    bl      psh_strlen
    cmp     x0, x2
    b.ne    4f
    mov     x0, x19
    mov     x1, x20
    // comparar x2 bytes
    mov     x3, #0
31: cmp     x3, x2
    b.ge    8f
    ldrb    w0, [x19, x3]
    ldrb    w1, [x20, x3]
    cmp     w0, w1
    b.ne    4f
    add     x3, x3, #1
    b       31b
4:  add     x20, x20, x2
    ldrb    w0, [x20]
    cbz     w0, 9f
    add     x20, x20, #1
    b       1b
8:  mov     w0, #1
    b       7f
9:  mov     w0, #0
7:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// psh_trim: x0=ptr x1=fim -> x0=inicio x1=fim (espacos/;/\n)
psh_trim:
1:  cmp     x0, x1
    b.ge    3f
    ldrb    w2, [x0]
    cmp     w2, #' '
    b.eq    2f
    cmp     w2, #9
    b.eq    2f
    cmp     w2, #10
    b.eq    2f
    cmp     w2, #13
    b.ne    3f
2:  add     x0, x0, #1
    b       1b
3:  cmp     x1, x0
    b.le    9f
    sub     x2, x1, #1
    ldrb    w2, [x2]
    cmp     w2, #' '
    b.eq    4f
    cmp     w2, #9
    b.eq    4f
    cmp     w2, #10
    b.eq    4f
    cmp     w2, #13
    b.eq    4f
    cmp     w2, #';'
    b.ne    9f
4:  sub     x1, x1, #1
    b       3b
9:  ret

// psh_first_word: x0=ptr x1=fim x2=buf -> w0=len palavra
psh_first_word:
    mov     x3, #0
1:  add     x4, x0, x3
    cmp     x4, x1
    b.ge    2f
    ldrb    w4, [x4]
    cmp     w4, #' '
    b.eq    2f
    cmp     w4, #9
    b.eq    2f
    cmp     w4, #10
    b.eq    2f
    cmp     w4, #';'
    b.eq    2f
    cmp     w4, #'('
    b.eq    2f
    cmp     w4, #')'
    b.eq    2f
    cmp     x3, #63
    b.ge    2f
    strb    w4, [x2, x3]
    add     x3, x3, #1
    b       1b
2:  strb    wzr, [x2, x3]
    mov     w0, w3
    ret

// psh_find_kw: x0=inicio x1=fim x2=palavra-chave ->
// x0=ptr da palavra ou 0. So nivel 0 (construtos aninhados
// contam), posicao de comando, fora de aspas/$(...).
// Aceita lista separada por | em x2 ("elif|else|fi") e
// devolve tambem w1=indice da alternativa que casou.
psh_find_kw:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     w22, #0                 // profundidade
    mov     w23, #1                 // posicao comando
1:  cmp     x19, x20
    b.ge    90f
    ldrb    w0, [x19]
    cmp     w0, #'\\'
    b.ne    2f
    add     x19, x19, #2
    mov     w23, #0
    b       1b
2:  cmp     w0, #39
    b.ne    3f
    add     x19, x19, #1
21: cmp     x19, x20
    b.ge    90f
    ldrb    w0, [x19]
    add     x19, x19, #1
    cmp     w0, #39
    b.ne    21b
    mov     w23, #0
    b       1b
3:  cmp     w0, #'"'
    b.ne    4f
    add     x19, x19, #1
31: cmp     x19, x20
    b.ge    90f
    ldrb    w0, [x19]
    cmp     w0, #'\\'
    b.ne    32f
    add     x19, x19, #2
    b       31b
32: add     x19, x19, #1
    cmp     w0, #'"'
    b.ne    31b
    mov     w23, #0
    b       1b
4:  cmp     w0, #'$'
    b.ne    5f
    ldrb    w0, [x19, #1]
    cmp     w0, #'('
    b.ne    41f
    add     x0, x19, #2
    stp     x19, x20, [sp, #-16]!
    bl      psh_find_close
    mov     x19, x0
    ldp     x0, x20, [sp], #16
    cmp     x19, x20
    b.ge    90f
    add     x19, x19, #1
    mov     w23, #0
    b       1b
41: cmp     w0, #'{'
    b.ne    5f
    add     x19, x19, #2
    mov     w24, #1
42: cmp     x19, x20
    b.ge    90f
    ldrb    w0, [x19]
    cmp     w0, #'}'
    b.ne    43f
    sub     w24, w24, #1
    add     x19, x19, #1
    cbz     w24, 1b
    b       42b
43: add     x19, x19, #1
    b       42b
5:  ldrb    w0, [x19]
    bl      psh_is_name_start
    cbz     w0, 6f
    mov     x24, x19
51: cmp     x24, x20
    b.ge    52f
    ldrb    w0, [x24]
    bl      psh_is_name_char
    cbz     w0, 52f
    add     x24, x24, #1
    b       51b
52: cbz     w23, 59f
    sub     x2, x24, x19
    cmp     x2, #15
    b.gt    59f
    adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    mov     x1, x19
    stp     x24, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x24, x20, [sp], #16
    sub     x2, x24, x19
    adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    strb    wzr, [x0, x2]
    // profundidade: abertura/fecho antes de casar alvo?
    // (alvo no nivel 0; fi/done do proprio construto estao
    //  no nivel 0 desta procura porque comecamos dentro)
    cbnz    w22, 53f
    // casar com lista x21 separada por |
    mov     x25, x21
    mov     w26, #0
54: mov     x27, x25
55: ldrb    w0, [x27]
    cbz     w0, 56f
    cmp     w0, #'|'
    b.eq    56f
    add     x27, x27, #1
    b       55b
56: sub     x2, x27, x25
    adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    bl      psh_strlen
    cmp     x0, x2
    b.ne    57f
    mov     x3, #0
561:cmp     x3, x2
    b.ge    58f
    adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    ldrb    w0, [x0, x3]
    ldrb    w1, [x25, x3]
    cmp     w0, w1
    b.ne    57f
    add     x3, x3, #1
    b       561b
58: mov     x0, x19
    mov     w1, w26
    b       99f
57: ldrb    w0, [x27]
    cbz     w0, 53f
    add     x25, x27, #1
    add     w26, w26, #1
    b       54b
53: adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    adrp    x1, psh_kw_open
    add     x1, x1, :lo12:psh_kw_open
    bl      psh_word_in_list
    cbz     w0, 531f
    add     w22, w22, #1
    b       59f
531:adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    adrp    x1, psh_kw_close
    add     x1, x1, :lo12:psh_kw_close
    bl      psh_word_in_list
    cbz     w0, 532f
    cbz     w22, 59f
    sub     w22, w22, #1
    b       59f
532:adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    adrp    x1, psh_kw_cmdpos
    add     x1, x1, :lo12:psh_kw_cmdpos
    bl      psh_word_in_list
    cbz     w0, 59f
    mov     x19, x24
    mov     w23, #1
    b       1b
59: mov     x19, x24
    mov     w23, #0
    b       1b
6:  ldrb    w0, [x19]
    cmp     w0, #' '
    b.eq    61f
    cmp     w0, #9
    b.eq    61f
    cmp     w0, #';'
    b.eq    62f
    cmp     w0, #10
    b.eq    62f
    cmp     w0, #'|'
    b.eq    62f
    cmp     w0, #'&'
    b.eq    62f
    cmp     w0, #'('
    b.eq    62f
    cmp     w0, #'{'
    b.eq    62f
    cmp     w0, #'!'
    b.eq    62f
    mov     w23, #0
    add     x19, x19, #1
    b       1b
61: add     x19, x19, #1
    b       1b
62: mov     w23, #1
    add     x19, x19, #1
    b       1b
90: mov     x0, #0
    mov     w1, #-1
99: ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// psh_exec_text_cstr: x0=str -> w0=codigo
psh_exec_text_cstr:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      psh_strlen
    mov     x1, x0
    mov     x0, x19
    bl      psh_exec_text
    ldp     x19, x30, [sp], #16
    ret

// psh_exec_text: x0=ptr x1=len -> w0=codigo da lista
psh_exec_text:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    adrp    x2, psh_exec_depth
    add     x2, x2, :lo12:psh_exec_depth
    ldr     w23, [x2]               // nivel
    cmp     w23, #PISH_EXEC_DEPTH
    b.lt    1f
    adrp    x0, psh_str_too_deep
    add     x0, x0, :lo12:psh_str_too_deep
    bl      psh_eprint
    mov     w0, #1
    b       99f
1:  mov     x19, x0
    mov     x20, x1
    mov     x9, #(PISH_LIST_SIZE - 1)
    cmp     x20, x9
    b.le    11f
    mov     x20, #(PISH_LIST_SIZE - 1)
11: mov     x0, #PISH_LIST_SIZE
    mul     x0, x23, x0
    adrp    x1, psh_list_pool
    add     x1, x1, :lo12:psh_list_pool
    add     x21, x0, x1             // buffer do nivel
    mov     x0, x21
    mov     x1, x19
    mov     x2, x20
    bl      psh_memcpy
    strb    wzr, [x21, x20]
    add     x22, x21, x20           // fim
    add     w0, w23, #1
    adrp    x1, psh_exec_depth
    add     x1, x1, :lo12:psh_exec_depth
    str     w0, [x1]
    mov     x19, x21                // cursor
    mov     w24, #';'               // separador anterior
    adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    ldr     w25, [x0]               // codigo corrente
2:  cmp     x19, x22
    b.ge    8f
    // saltar separadores/espacos entre comandos
    ldrb    w0, [x19]
    cmp     w0, #' '
    b.eq    21f
    cmp     w0, #9
    b.eq    21f
    cmp     w0, #10
    b.eq    21f
    cmp     w0, #';'
    b.eq    21f
    cmp     w0, #13
    b.ne    3f
21: add     x19, x19, #1
    b       2b
3:  mov     x0, x19
    mov     x1, x22
    bl      psh_scan_stmt
    mov     x26, x0                 // fim stmt
    str     w1, [sp, #72]           // separador seguinte
    str     wzr, [sp, #80]          // correu? (set -e)
    // decidir correr pela condicao anterior
    cmp     w24, #256               // &&
    b.ne    31f
    cbnz    w25, 6f
    b       4f
31: cmp     w24, #257               // ||
    b.ne    4f
    cbz     w25, 6f
4:  ldr     w0, [sp, #72]
    cmp     w0, #'&'
    b.eq    5f
    mov     w0, #1
    str     w0, [sp, #80]
    adrp    x0, psh_opt_xtrace
    add     x0, x0, :lo12:psh_opt_xtrace
    ldr     w0, [x0]
    cbz     w0, 41f
    adrp    x0, psh_str_xtrace
    add     x0, x0, :lo12:psh_str_xtrace
    bl      psh_eprint
    mov     x0, x19
    sub     x1, x26, x19
    bl      psh_eprintn
    mov     w0, #'\n'
    bl      pish_eputc
41: mov     x0, x19
    sub     x1, x26, x19
    bl      psh_exec_statement
    mov     w25, w0
    b       6f
5:  // fundo: criar job com o texto do comando
    mov     x0, x19
    sub     x1, x26, x19
    bl      psh_job_create
    mov     w25, w0
6:  adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    str     w25, [x0]
    // fluxo (break/continue/return) ou exit param a lista
    adrp    x0, psh_flow
    add     x0, x0, :lo12:psh_flow
    ldr     w0, [x0]
    cbnz    w0, 8f
    adrp    x0, pish_want_exit
    add     x0, x0, :lo12:pish_want_exit
    ldr     w0, [x0]
    cbnz    w0, 8f
    adrp    x1, psh_interrupt_flag
    add     x1, x1, :lo12:psh_interrupt_flag
    ldr     w0, [x1]
    cbz     w0, 612f
    str     wzr, [x1]
    mov     w25, #130
    adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    str     w25, [x0]
    b       8f
612:adrp    x1, psh_abort_code
    add     x1, x1, :lo12:psh_abort_code
    ldr     w0, [x1]
    cbz     w0, 611f
    str     wzr, [x1]
    mov     w25, w0
    adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    str     w25, [x0]
    b       8f
611:adrp    x0, psh_opt_errexit
    add     x0, x0, :lo12:psh_opt_errexit
    ldr     w0, [x0]
    cbz     w0, 61f
    cbz     w25, 61f
    ldr     w0, [sp, #80]
    cbz     w0, 61f
    ldr     w0, [sp, #72]
    cmp     w0, #256
    b.eq    61f
    cmp     w0, #257
    b.eq    61f
    cmp     w24, #256
    b.eq    61f
    cmp     w24, #257
    b.eq    61f
    b       8f
61: ldr     w24, [sp, #72]          // separador p/ proximo
    mov     x19, x26
    cmp     w24, #256
    b.eq    62f
    cmp     w24, #257
    b.eq    62f
    cbz     w24, 8f
    add     x19, x19, #1
    b       2b
62: add     x19, x19, #2
    b       2b
8:  adrp    x0, psh_exec_depth
    add     x0, x0, :lo12:psh_exec_depth
    str     w23, [x0]
    mov     w0, w25
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// pish_exec_line: x0=linha -> w0=codigo (API publica)
pish_exec_line:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      pish_init
    mov     x0, x19
    bl      psh_history_add
    adrp    x1, psh_flow
    add     x1, x1, :lo12:psh_flow
    str     wzr, [x1]
    mov     x0, x19
    bl      psh_exec_text_cstr
    mov     w19, w0
    adrp    x0, psh_flow
    add     x0, x0, :lo12:psh_flow
    str     wzr, [x0]
    mov     w0, w19
    ldp     x19, x30, [sp], #16
    ret

// psh_exec_statement: x0=ptr x1=len -> w0=codigo
psh_exec_statement:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    add     x1, x0, x1
    bl      psh_trim
    mov     x19, x0
    mov     x20, x1
    cmp     x19, x20
    b.ge    90f
    ldrb    w0, [x19]
    cmp     w0, #'#'
    b.eq    90f
    // primeira palavra
    sub     sp, sp, #80
    mov     x0, x19
    mov     x1, x20
    mov     x2, sp
    bl      psh_first_word
    // ! negacao
    ldrb    w0, [x19]
    cmp     w0, #'!'
    b.ne    1f
    ldrb    w0, [x19, #1]
    cmp     w0, #'='
    b.eq    1f
    add     x0, x19, #1
    sub     x1, x20, x0
    bl      psh_exec_statement
    cmp     w0, #130
    b.eq    91f
    cmp     w0, #0
    cset    w0, eq
    b       91f
1:  mov     x0, sp
    adrp    x1, psh_kw_if
    add     x1, x1, :lo12:psh_kw_if
    bl      psh_streq
    cbnz    w0, 10f
    mov     x0, sp
    adrp    x1, psh_kw_for
    add     x1, x1, :lo12:psh_kw_for
    bl      psh_streq
    cbnz    w0, 11f
    mov     x0, sp
    adrp    x1, psh_kw_while
    add     x1, x1, :lo12:psh_kw_while
    bl      psh_streq
    cbnz    w0, 12f
    mov     x0, sp
    adrp    x1, psh_kw_until
    add     x1, x1, :lo12:psh_kw_until
    bl      psh_streq
    cbnz    w0, 13f
    mov     x0, sp
    adrp    x1, psh_kw_case
    add     x1, x1, :lo12:psh_kw_case
    bl      psh_streq
    cbnz    w0, 14f
    mov     x0, sp
    adrp    x1, psh_kw_function
    add     x1, x1, :lo12:psh_kw_function
    bl      psh_streq
    cbnz    w0, 15f
    mov     x0, sp
    adrp    x1, psh_kw_time
    add     x1, x1, :lo12:psh_kw_time
    bl      psh_streq
    cbnz    w0, 16f
    // { grupo; }
    ldrb    w0, [x19]
    cmp     w0, #'{'
    b.ne    2f
    ldrb    w0, [x19, #1]
    cmp     w0, #' '
    b.eq    17f
    cmp     w0, #10
    b.eq    17f
    cmp     w0, #';'
    b.eq    17f
2:  cmp     w0, #'('
    b.ne    3f
    ldrb    w0, [x19, #1]
    cmp     w0, #'('
    b.eq    18f                     // (( aritmetica
    b       19f                     // ( subshell
3:  cmp     w0, #'['
    b.ne    4f
    ldrb    w0, [x19, #1]
    cmp     w0, #'['
    b.eq    20f
4:  // definicao de funcao nome() { ... } ?
    mov     x0, x19
    mov     x1, x20
    bl      psh_try_func_def
    cmp     w0, #0
    b.ge    91f
    // alias na primeira palavra?
    adrp    x0, psh_skip_alias
    add     x0, x0, :lo12:psh_skip_alias
    ldr     w0, [x0]
    cbz     w0, 41f
    adrp    x0, psh_skip_alias
    add     x0, x0, :lo12:psh_skip_alias
    str     wzr, [x0]
    b       5f
41: mov     x0, sp
    bl      psh_alias_find
    cbz     x0, 5f
    mov     x21, x0                 // texto alias
    // nao reexpandir se comeca pela mesma palavra
    mov     x0, x21
    add     x1, x21, #256
    add     x2, sp, #64
    // (buf pequeno reutilizado: usar psh_kw_buf)
    adrp    x2, psh_kw_buf
    add     x2, x2, :lo12:psh_kw_buf
    bl      psh_first_word
    adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    mov     x1, sp
    bl      psh_streq
    cbnz    w0, 5f
    adrp    x0, psh_alias_depth
    add     x0, x0, :lo12:psh_alias_depth
    ldr     w0, [x0]
    cmp     w0, #8
    b.ge    5f
    add     w0, w0, #1
    adrp    x1, psh_alias_depth
    add     x1, x1, :lo12:psh_alias_depth
    str     w0, [x1]
    // montar alias + resto em buffer de nivel
    bl      psh_stmt_buf
    mov     x22, x0
    mov     x1, x21
    mov     w2, #8192
    bl      psh_strcpy_lim
    // resto apos primeira palavra
    mov     x0, x19
    mov     x1, x20
    mov     x2, sp
    bl      psh_first_word
    add     x23, x19, x0
    mov     x0, x22
    mov     x1, x23
    sub     x2, x20, x23
    // acrescentar resto (com espaco ja no texto)
    stp     x22, x23, [sp, #-16]!
    bl      psh_strlen_x22
    ldp     x22, x23, [sp], #16
    add     x0, x22, x0
    mov     x1, x23
    sub     x2, x20, x23
    bl      psh_memcpy
    mov     x0, x22
    bl      psh_strlen
    // comprimento total = len alias + len resto
    mov     x1, x22
    // NUL no fim: alias_len+resto_len
    mov     x0, x21
    bl      psh_strlen
    sub     x1, x20, x23
    add     x0, x0, x1
    strb    wzr, [x22, x0]
    mov     x0, x22
    bl      psh_exec_text_cstr
    mov     w21, w0
    adrp    x1, psh_alias_depth
    add     x1, x1, :lo12:psh_alias_depth
    ldr     w0, [x1]
    sub     w0, w0, #1
    str     w0, [x1]
    mov     w0, w21
    b       91f
5:  mov     x0, x19
    sub     x1, x20, x19
    bl      psh_exec_pipeline
    b       91f
10: mov     x0, x19
    mov     x1, x20
    bl      psh_exec_if
    b       91f
11: mov     x0, x19
    mov     x1, x20
    bl      psh_exec_for
    b       91f
12: mov     w2, #0
    b       121f
13: mov     w2, #1
121:mov     x0, x19
    mov     x1, x20
    bl      psh_exec_while
    b       91f
14: mov     x0, x19
    mov     x1, x20
    bl      psh_exec_case
    b       91f
15: mov     x0, x19
    mov     x1, x20
    bl      psh_exec_function_kw
    b       91f
16: // time comando
    bl      psh_now_ms
    mov     x21, x0
    add     x0, x19, #4
    sub     x1, x20, x0
    bl      psh_exec_statement
    mov     w22, w0
    bl      psh_now_ms
    sub     x0, x0, x21
    mov     x21, x0
    adrp    x0, psh_str_time1
    add     x0, x0, :lo12:psh_str_time1
    bl      psh_eprint
    mov     x0, x21
    // imprimir ms em stderr via buffer
    sub     sp, sp, #32
    mov     x1, sp
    bl      psh_fmt_i64
    mov     x0, sp
    bl      psh_eprint
    add     sp, sp, #32
    adrp    x0, psh_str_time2
    add     x0, x0, :lo12:psh_str_time2
    bl      psh_eprint
    mov     w0, w22
    b       91f
17: // grupo: interior ate } final
    sub     x1, x20, #1
    ldrb    w0, [x1]
    cmp     w0, #'}'
    b.ne    171f
    add     x0, x19, #1
    sub     x1, x1, x0
    bl      psh_exec_text
    b       91f
171:adrp    x0, psh_str_syntax_group
    add     x0, x0, :lo12:psh_str_syntax_group
    bl      psh_eprint
    mov     w0, #2
    b       91f
18: // (( expr )) [redirecoes ignoradas? nao: so expr]
    add     x0, x19, #2
    bl      psh_find_close
    mov     x21, x0
    add     x1, x19, #2
    sub     x2, x21, x1
    cmp     x2, #1023
    b.le    181f
    mov     x2, #1023
181:adrp    x0, psh_subst_buf
    add     x0, x0, :lo12:psh_subst_buf
    stp     x21, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x21, x20, [sp], #16
    add     x1, x19, #2
    sub     x2, x21, x1
    cmp     x2, #1023
    b.le    182f
    mov     x2, #1023
182:adrp    x0, psh_subst_buf
    add     x0, x0, :lo12:psh_subst_buf
    strb    wzr, [x0, x2]
    adrp    x0, psh_subst_buf
    add     x0, x0, :lo12:psh_subst_buf
    bl      psh_arith_eval
    cbnz    w1, 183f
    cmp     x0, #0
    cset    w0, eq
    b       91f
183:adrp    x0, psh_str_arith_err
    add     x0, x0, :lo12:psh_str_arith_err
    bl      psh_eprint
    mov     w0, #1
    b       91f
19: // subshell
    mov     x0, x19
    mov     x1, x20
    bl      psh_exec_subshell
    b       91f
20: mov     x0, x19
    mov     x1, x20
    bl      psh_exec_test2
    b       91f
90: adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    ldr     w0, [x0]
    b       99f
91: add     sp, sp, #80
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

psh_strlen_x22:                     // len de x22 (aux alias)
    mov     x0, x22
    b       psh_strlen

// psh_stmt_buf -> buffer temporario por nivel (8192)
psh_stmt_buf:
    stp     x29, x30, [sp, #-16]!
    bl      psh_depth_idx
    mov     x1, #8192
    mul     x0, x0, x1
    adrp    x1, psh_stmt_pool
    add     x1, x1, :lo12:psh_stmt_pool
    add     x0, x0, x1
    ldp     x29, x30, [sp], #16
    ret

// psh_exec_if: x0=inicio x1=fim
psh_exec_if:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    add     x0, x19, #2             // apos "if"
    mov     x1, x20
    adrp    x2, psh_kw_then
    add     x2, x2, :lo12:psh_kw_then
    bl      psh_find_kw
    cbz     x0, 90f
    mov     x21, x0                 // then
    add     x0, x19, #2
    sub     x1, x21, x0
    bl      psh_exec_text
    cbnz    w0, 5f
    // ramo then: ate elif/else/fi
    add     x0, x21, #4
    mov     x1, x20
    adrp    x2, psh_kw_elif_else_fi
    add     x2, x2, :lo12:psh_kw_elif_else_fi
    bl      psh_find_kw
    cbz     x0, 90f
    mov     x22, x0
    add     x0, x21, #4
    sub     x1, x22, x0
    bl      psh_exec_text
    b       99f
5:  add     x0, x21, #4
    mov     x1, x20
    adrp    x2, psh_kw_elif_else_fi
    add     x2, x2, :lo12:psh_kw_elif_else_fi
    bl      psh_find_kw
    cbz     x0, 90f
    mov     x22, x0
    mov     w23, w1                 // 0 elif 1 else 2 fi
    cmp     w23, #2
    b.eq    91f
    cmp     w23, #1
    b.eq    6f
    // elif: reescrever como if ...
    bl      psh_stmt_buf
    mov     x24, x0
    adrp    x1, psh_kw_if_sp
    add     x1, x1, :lo12:psh_kw_if_sp
    mov     w2, #8192
    bl      psh_strcpy_lim
    mov     x0, x24
    bl      psh_strlen
    add     x0, x24, x0
    add     x1, x22, #4
    sub     x2, x20, x1
    mov     x9, #8000
    cmp     x2, x9
    b.le    51f
    mov     x2, #8000
51: stp     x24, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x24, x20, [sp], #16
    mov     x0, x24
    bl      psh_strlen
    // NUL: 3 + resto (memcpy nao pos NUL se resto sem)
    add     x1, x22, #4
    sub     x2, x20, x1
    mov     x9, #8000
    cmp     x2, x9
    b.le    52f
    mov     x2, #8000
52: add     x0, x2, #3
    strb    wzr, [x24, x0]
    mov     x0, x24
    bl      psh_exec_text_cstr
    b       99f
6:  // else: ate fi
    add     x0, x22, #4
    mov     x1, x20
    adrp    x2, psh_kw_fi
    add     x2, x2, :lo12:psh_kw_fi
    bl      psh_find_kw
    cbz     x0, 90f
    mov     x23, x0
    add     x0, x22, #4
    sub     x1, x23, x0
    bl      psh_exec_text
    b       99f
91: mov     w0, #0                  // sem ramo: 0 como bash
    b       99f
90: adrp    x0, psh_str_syntax_if
    add     x0, x0, :lo12:psh_str_syntax_if
    bl      psh_eprint
    mov     w0, #2
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// psh_exec_while: x0=inicio x1=fim w2=until?
psh_exec_while:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     w25, w2
    // saltar palavra while/until
    mov     x0, x19
    mov     x1, x20
    sub     sp, sp, #80
    mov     x2, sp
    bl      psh_first_word
    add     x21, x19, x0            // apos palavra
    add     sp, sp, #80
    mov     x0, x21
    mov     x1, x20
    adrp    x2, psh_kw_do
    add     x2, x2, :lo12:psh_kw_do
    bl      psh_find_kw
    cbz     x0, 90f
    mov     x22, x0                 // do
    add     x0, x22, #2
    mov     x1, x20
    adrp    x2, psh_kw_done
    add     x2, x2, :lo12:psh_kw_done
    bl      psh_find_kw
    cbz     x0, 90f
    mov     x23, x0                 // done
    mov     w24, #0                 // codigo
    mov     x26, #0                 // iteracoes
1:  movz    x9, #34464
    movk    x9, #1, lsl #16
    cmp     x26, x9
    b.ge    91f
    add     x26, x26, #1
    mov     x0, x21
    sub     x1, x22, x0
    bl      psh_exec_text
    cbz     w25, 2f
    cmp     w0, #0                  // until: inverte
    cset    w0, ne
2:  cbnz    w0, 8f
    add     x0, x22, #2
    sub     x1, x23, x0
    bl      psh_exec_text
    mov     w24, w0
    bl      psh_flow_consume_loop
    cmp     w0, #1                  // break
    b.eq    8f
    adrp    x0, psh_interrupt_flag
    add     x0, x0, :lo12:psh_interrupt_flag
    ldr     w0, [x0]
    cbnz    w0, 92f
    adrp    x0, pish_want_exit
    add     x0, x0, :lo12:pish_want_exit
    ldr     w0, [x0]
    cbnz    w0, 8f
    b       1b
92: mov     w24, #130
    b       8f
91: adrp    x0, psh_str_loop_limit
    add     x0, x0, :lo12:psh_str_loop_limit
    bl      psh_eprint
    mov     w24, #1
8:  mov     w0, w24
    b       99f
90: adrp    x0, psh_str_syntax_while
    add     x0, x0, :lo12:psh_str_syntax_while
    bl      psh_eprint
    mov     w0, #2
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// psh_flow_consume_loop -> w0=1 break, 2 continue, 0 outro
// (limpa break/continue; return fica)
psh_flow_consume_loop:
    adrp    x0, psh_flow
    add     x0, x0, :lo12:psh_flow
    ldr     w0, [x0]
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    1f
    mov     w0, #0
    ret
1:  adrp    x1, psh_flow
    add     x1, x1, :lo12:psh_flow
    str     wzr, [x1]
    ret

// psh_exec_for: x0=inicio x1=fim
psh_exec_for:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     x20, x1
    add     x21, x19, #3            // apos for
    // saltar espacos
1:  cmp     x21, x20
    b.ge    90f
    ldrb    w0, [x21]
    cmp     w0, #' '
    b.eq    11f
    cmp     w0, #9
    b.ne    2f
11: add     x21, x21, #1
    b       1b
2:  cmp     w0, #'('
    b.eq    50f                     // for ((...))
    // variavel
    mov     x0, x21
    mov     x1, x20
    adrp    x2, psh_for_var
    add     x2, x2, :lo12:psh_for_var
    bl      psh_first_word
    cbz     w0, 90f
    add     x21, x21, x0
    mov     x0, x21
    mov     x1, x20
    adrp    x2, psh_kw_do
    add     x2, x2, :lo12:psh_kw_do
    bl      psh_find_kw
    cbz     x0, 90f
    mov     x22, x0                 // do
    add     x0, x22, #2
    mov     x1, x20
    adrp    x2, psh_kw_done
    add     x2, x2, :lo12:psh_kw_done
    bl      psh_find_kw
    cbz     x0, 90f
    mov     x23, x0                 // done
    // cabecalho [x21,x22): [in palavras]
    mov     x0, x21
    sub     x1, x22, x21
    cmp     x1, #511
    b.le    21f
    mov     x1, #511
21: adrp    x0, psh_for_head
    add     x0, x0, :lo12:psh_for_head
    mov     x1, x21
    sub     x2, x22, x21
    cmp     x2, #511
    b.le    22f
    mov     x2, #511
22: stp     x22, x23, [sp, #-16]!
    bl      psh_memcpy
    ldp     x22, x23, [sp], #16
    sub     x2, x22, x21
    cmp     x2, #511
    b.le    23f
    mov     x2, #511
23: adrp    x0, psh_for_head
    add     x0, x0, :lo12:psh_for_head
    strb    wzr, [x0, x2]
    bl      psh_stage_reset
    adrp    x24, psh_for_head
    add     x24, x24, :lo12:psh_for_head
    // saltar espacos/; e "in" opcional
24: ldrb    w0, [x24]
    cmp     w0, #' '
    b.eq    241f
    cmp     w0, #9
    b.eq    241f
    cmp     w0, #10
    b.eq    241f
    cmp     w0, #';'
    b.ne    25f
241:add     x24, x24, #1
    b       24b
25: ldrb    w0, [x24]
    cbz     w0, 26f                 // sem in: posicionais
    mov     x0, x24
    add     x1, x24, #64
    adrp    x2, psh_kw_buf
    add     x2, x2, :lo12:psh_kw_buf
    bl      psh_first_word
    adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    adrp    x1, psh_kw_in
    add     x1, x1, :lo12:psh_kw_in
    bl      psh_streq
    cbz     w0, 26f
    add     x24, x24, #2
    mov     x0, x24
    bl      psh_tokenize_words
    b       27f
26: // posicionais $1..
    mov     w25, #1
    adrp    x0, psh_pos_argc
    add     x0, x0, :lo12:psh_pos_argc
    ldr     w26, [x0]
261:cmp     w25, w26
    b.gt    27f
    adrp    x0, psh_pos
    add     x0, x0, :lo12:psh_pos
    ldr     x0, [x0, w25, uxtw #3]
    bl      psh_arg_alloc_str
    bl      psh_argv_add
    add     w25, w25, #1
    b       261b
27: bl      psh_argc_cur
    mov     w24, w0                 // n palavras
    mov     w25, #0                 // i
    mov     w26, #0                 // codigo
3:  cmp     w25, w24
    b.ge    8f
    bl      psh_argv_base
    ldr     x1, [x0, w25, uxtw #3]
    adrp    x0, psh_for_var
    add     x0, x0, :lo12:psh_for_var
    mov     w2, #-1
    stp     x24, x25, [sp, #-16]!
    bl      psh_var_set
    ldp     x24, x25, [sp], #16
    add     x0, x22, #2
    sub     x1, x23, x0
    stp     x24, x25, [sp, #-16]!
    bl      psh_exec_text
    ldp     x24, x25, [sp], #16
    mov     w26, w0
    bl      psh_flow_consume_loop
    cmp     w0, #1
    b.eq    8f
    adrp    x0, psh_interrupt_flag
    add     x0, x0, :lo12:psh_interrupt_flag
    ldr     w0, [x0]
    cbnz    w0, 92f
    adrp    x0, pish_want_exit
    add     x0, x0, :lo12:pish_want_exit
    ldr     w0, [x0]
    cbnz    w0, 8f
    add     w25, w25, #1
    b       3b
92: mov     w26, #130
8:  mov     w0, w26
    b       99f
50: // for ((init;cond;passo)) ; do corpo ; done
    add     x0, x21, #2
    bl      psh_find_close
    mov     x24, x0                 // ) interior
    mov     x0, x24
    mov     x1, x20
    adrp    x2, psh_kw_do
    add     x2, x2, :lo12:psh_kw_do
    bl      psh_find_kw
    cbz     x0, 90f
    mov     x22, x0
    add     x0, x22, #2
    mov     x1, x20
    adrp    x2, psh_kw_done
    add     x2, x2, :lo12:psh_kw_done
    bl      psh_find_kw
    cbz     x0, 90f
    mov     x23, x0
    add     x1, x21, #2
    sub     x2, x24, x1
    cmp     x2, #1023
    b.le    51f
    mov     x2, #1023
51: adrp    x0, psh_for_head
    add     x0, x0, :lo12:psh_for_head
    stp     x22, x23, [sp, #-16]!
    bl      psh_memcpy
    ldp     x22, x23, [sp], #16
    add     x1, x21, #2
    sub     x2, x24, x1
    cmp     x2, #1023
    b.le    52f
    mov     x2, #1023
52: adrp    x0, psh_for_head
    add     x0, x0, :lo12:psh_for_head
    strb    wzr, [x0, x2]
    // dividir init;cond;passo em psh_for_parts[3]
    adrp    x24, psh_for_head
    add     x24, x24, :lo12:psh_for_head
    mov     w25, #0
53: adrp    x0, psh_for_parts
    add     x0, x0, :lo12:psh_for_parts
    str     x24, [x0, w25, uxtw #3]
    cmp     w25, #2
    b.ge    54f
    mov     x0, x24
531:ldrb    w0, [x0]
    cbz     w0, 54f
    cmp     w0, #';'
    b.eq    532f
    add     x0, x0, #1
    b       531b
532:strb    wzr, [x0]
    add     x24, x0, #1
    add     w25, w25, #1
    b       53b
54: adrp    x0, psh_for_parts
    add     x0, x0, :lo12:psh_for_parts
    ldr     x0, [x0]
    bl      psh_arith_eval
    mov     w26, #0
    mov     x27, #0
55: movz    x9, #34464
    movk    x9, #1, lsl #16
    cmp     x27, x9
    b.ge    91f
    add     x27, x27, #1
    adrp    x0, psh_for_parts
    add     x0, x0, :lo12:psh_for_parts
    ldr     x0, [x0, #8]
    ldrb    w0, [x0]
    cbz     w0, 56f
    adrp    x0, psh_for_parts
    add     x0, x0, :lo12:psh_for_parts
    ldr     x0, [x0, #8]
    bl      psh_arith_eval
    cbz     x0, 8b
56: add     x0, x22, #2
    sub     x1, x23, x0
    bl      psh_exec_text
    mov     w26, w0
    bl      psh_flow_consume_loop
    cmp     w0, #1
    b.eq    8b
    adrp    x0, psh_interrupt_flag
    add     x0, x0, :lo12:psh_interrupt_flag
    ldr     w0, [x0]
    cbnz    w0, 92b
    adrp    x0, psh_for_parts
    add     x0, x0, :lo12:psh_for_parts
    ldr     x0, [x0, #16]
    bl      psh_arith_eval
    b       55b
91: adrp    x0, psh_str_loop_limit
    add     x0, x0, :lo12:psh_str_loop_limit
    bl      psh_eprint
    mov     w26, #1
    b       8b
90: adrp    x0, psh_str_syntax_for
    add     x0, x0, :lo12:psh_str_syntax_for
    bl      psh_eprint
    mov     w0, #2
99: ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// psh_alias_find: x0=nome -> x0=texto ou 0
psh_alias_find:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, #0
1:  cmp     w20, #PISH_ALIAS_N
    b.ge    9f
    mov     x0, #PISH_ALIAS_SIZE
    mul     x0, x20, x0
    adrp    x1, psh_aliases
    add     x1, x1, :lo12:psh_aliases
    add     x0, x0, x1
    ldrb    w1, [x0]
    cbz     w1, 2f
    mov     x1, x19
    stp     x0, x20, [sp, #-16]!
    bl      psh_streq
    ldp     x1, x20, [sp], #16
    cbnz    w0, 8f
2:  add     w20, w20, #1
    b       1b
8:  add     x0, x1, #32
    b       7f
9:  mov     x0, #0
7:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// psh_func_find: x0=nome -> x0=entrada ou 0
psh_func_find:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, #0
1:  cmp     w20, #PISH_FUNC_N
    b.ge    9f
    mov     x0, #PISH_FUNC_SIZE
    mul     x0, x20, x0
    adrp    x1, psh_funcs
    add     x1, x1, :lo12:psh_funcs
    add     x0, x0, x1
    ldrb    w1, [x0]
    cbz     w1, 2f
    mov     x1, x19
    stp     x0, x20, [sp, #-16]!
    bl      psh_streq
    ldp     x1, x20, [sp], #16
    cbnz    w0, 8f
2:  add     w20, w20, #1
    b       1b
8:  mov     x0, x1
    b       7f
9:  mov     x0, #0
7:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// psh_func_define: x0=nome x1=corpo_inicio x2=corpo_fim
psh_func_define:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    bl      psh_func_find
    cbnz    x0, 3f
    mov     w22, #0
1:  cmp     w22, #PISH_FUNC_N
    b.ge    9f
    mov     x0, #PISH_FUNC_SIZE
    mul     x0, x22, x0
    adrp    x1, psh_funcs
    add     x1, x1, :lo12:psh_funcs
    add     x0, x0, x1
    ldrb    w1, [x0]
    cbz     w1, 3f
    add     w22, w22, #1
    b       1b
3:  mov     x22, x0
    mov     x1, x19
    mov     w2, #32
    bl      psh_strcpy_lim
    sub     x2, x21, x20
    cmp     x2, #1023
    b.le    4f
    mov     x2, #1023
4:  add     x0, x22, #32
    mov     x1, x20
    stp     x22, x21, [sp, #-16]!
    bl      psh_memcpy
    ldp     x22, x21, [sp], #16
    sub     x2, x21, x20
    cmp     x2, #1023
    b.le    5f
    mov     x2, #1023
5:  add     x0, x22, #32
    strb    wzr, [x0, x2]
    mov     w0, #0
    b       8f
9:  adrp    x0, psh_str_func_full
    add     x0, x0, :lo12:psh_str_func_full
    bl      psh_eprint
    mov     w0, #1
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_try_func_def: x0=inicio x1=fim -> w0>=0 se definiu
psh_try_func_def:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    sub     sp, sp, #80
    mov     x2, sp
    bl      psh_first_word
    cbz     w0, 90f
    add     x21, x19, x0
    // saltar espacos, esperar ( )
1:  cmp     x21, x20
    b.ge    90f
    ldrb    w0, [x21]
    cmp     w0, #' '
    b.ne    2f
    add     x21, x21, #1
    b       1b
2:  cmp     w0, #'('
    b.ne    90f
    add     x21, x21, #1
3:  cmp     x21, x20
    b.ge    90f
    ldrb    w0, [x21]
    cmp     w0, #' '
    b.ne    4f
    add     x21, x21, #1
    b       3b
4:  cmp     w0, #')'
    b.ne    90f
    add     x21, x21, #1
    // corpo: { ... } ou comando simples ate fim
5:  cmp     x21, x20
    b.ge    90f
    ldrb    w0, [x21]
    cmp     w0, #' '
    b.eq    51f
    cmp     w0, #10
    b.ne    6f
51: add     x21, x21, #1
    b       5b
6:  cmp     w0, #'{'
    b.ne    7f
    // ultimo } do texto
    sub     x22, x20, #1
61: cmp     x22, x21
    b.le    90f
    ldrb    w0, [x22]
    cmp     w0, #'}'
    b.eq    62f
    sub     x22, x22, #1
    b       61b
62: add     x1, x21, #1
    mov     x2, x22
    mov     x0, sp
    bl      psh_func_define
    b       91f
7:  mov     x0, sp
    mov     x1, x21
    mov     x2, x20
    bl      psh_func_define
91: add     sp, sp, #80
    b       99f
90: add     sp, sp, #80
    mov     w0, #-1
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_exec_function_kw: function nome [()] { corpo }
psh_exec_function_kw:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    add     x21, x19, #8
1:  cmp     x21, x20
    b.ge    90f
    ldrb    w0, [x21]
    cmp     w0, #' '
    b.ne    2f
    add     x21, x21, #1
    b       1b
2:  // reescrever "nome() resto" se nao houver ()
    mov     x0, x21
    sub     x1, x20, x21
    bl      psh_exec_statement_try2
    b       99f
90: mov     w0, #2
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// aux: tenta func_def; se falhar, insere () apos nome
psh_exec_statement_try2:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    add     x1, x0, x1
    bl      psh_try_func_def
    cmp     w0, #0
    b.ge    99f
    // montar nome + "() " + resto
    bl      psh_stmt_buf
    mov     x21, x0
    mov     x0, x19
    add     x1, x19, x20
    sub     sp, sp, #80
    mov     x2, sp
    bl      psh_first_word
    mov     x22, x0
    mov     x0, x21
    mov     x1, sp
    mov     w2, #8192
    bl      psh_strcpy_lim
    add     sp, sp, #80
    mov     x0, x21
    adrp    x1, psh_str_parens_sp
    add     x1, x1, :lo12:psh_str_parens_sp
    mov     w2, #8192
    bl      psh_strcat_lim
    mov     x0, x21
    bl      psh_strlen
    add     x0, x21, x0
    add     x1, x19, x22
    sub     x2, x20, x22
    mov     x9, #8000
    cmp     x2, x9
    b.le    1f
    mov     x2, #8000
1:  stp     x21, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x21, x20, [sp], #16
    mov     x0, x21
    bl      psh_strlen
    sub     x1, x20, x22
    mov     x9, #8000
    cmp     x1, x9
    b.le    2f
    mov     x1, #8000
2:  add     x0, x0, x1
    // strlen ja inclui resto parcial; NUL seguro no fim
    mov     x9, #8191
    cmp     x0, x9
    b.le    3f
    mov     x0, #8191
3:  strb    wzr, [x21, x0]
    mov     x0, x21
    add     x1, x21, x0
    bl      psh_try_func_def
    cmp     w0, #0
    b.ge    99f
    adrp    x0, psh_str_syntax_func
    add     x0, x0, :lo12:psh_str_syntax_func
    bl      psh_eprint
    mov     w0, #2
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_exec_subshell: ( lista ) [redirecoes nao suportadas aqui]
psh_exec_subshell:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    // fim: ultimo ) ; resto deve ser vazio/redirecao simples
    sub     x21, x20, #1
1:  cmp     x21, x19
    b.le    90f
    ldrb    w0, [x21]
    cmp     w0, #')'
    b.eq    2f
    sub     x21, x21, #1
    b       1b
2:  // guardar cwd/oldpwd/variaveis/posicionais
    bl      psh_depth_idx
    mov     x1, #9216
    mul     x0, x0, x1
    adrp    x1, psh_subshell_pool
    add     x1, x1, :lo12:psh_subshell_pool
    add     x22, x0, x1             // save buf
    mov     x0, x22
    adrp    x1, pish_cwd
    add     x1, x1, :lo12:pish_cwd
    mov     x2, #512
    bl      psh_memcpy
    add     x0, x22, #512
    adrp    x1, pish_oldpwd
    add     x1, x1, :lo12:pish_oldpwd
    mov     x2, #512
    bl      psh_memcpy
    add     x0, x22, #1024
    adrp    x1, psh_vars
    add     x1, x1, :lo12:psh_vars
    mov     x2, #(PISH_VAR_N * PISH_VAR_SIZE)
    bl      psh_memcpy
    mov     x9, #(1024 + PISH_VAR_N * PISH_VAR_SIZE)
    add     x0, x22, x9
    bl      psh_pos_save
    add     x0, x19, #1
    sub     x1, x21, x0
    bl      psh_exec_text
    mov     w23, w0
    // repor (exit dentro de subshell nao sai da pish)
    adrp    x0, pish_want_exit
    add     x0, x0, :lo12:pish_want_exit
    str     wzr, [x0]
    adrp    x0, psh_flow
    add     x0, x0, :lo12:psh_flow
    str     wzr, [x0]
    adrp    x0, pish_cwd
    add     x0, x0, :lo12:pish_cwd
    mov     x1, x22
    mov     x2, #512
    bl      psh_memcpy
    adrp    x0, pish_oldpwd
    add     x0, x0, :lo12:pish_oldpwd
    add     x1, x22, #512
    mov     x2, #512
    bl      psh_memcpy
    adrp    x0, psh_vars
    add     x0, x0, :lo12:psh_vars
    add     x1, x22, #1024
    mov     x2, #(PISH_VAR_N * PISH_VAR_SIZE)
    bl      psh_memcpy
    mov     x9, #(1024 + PISH_VAR_N * PISH_VAR_SIZE)
    add     x0, x22, x9
    bl      psh_pos_restore
    mov     w0, w23
    b       99f
90: adrp    x0, psh_str_syntax_sub
    add     x0, x0, :lo12:psh_str_syntax_sub
    bl      psh_eprint
    mov     w0, #2
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// psh_find_token: x0=inicio x1=fim x2=palavra -> x0=ptr/0
// Procura token de nome isolado (qualquer posicao), saltando
// aspas simples/duplas e $(...)/${...} de forma simples.
psh_find_token:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
1:  cmp     x19, x20
    b.ge    90f
    ldrb    w0, [x19]
    cmp     w0, #39
    b.eq    2f
    cmp     w0, #'"'
    b.eq    3f
    bl      psh_is_name_start
    cbz     w0, 4f
    mov     x22, x19
5:  cmp     x22, x20
    b.ge    6f
    ldrb    w0, [x22]
    bl      psh_is_name_char
    cbz     w0, 6f
    add     x22, x22, #1
    b       5b
6:  sub     x2, x22, x19
    cmp     x2, #15
    b.gt    7f
    adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    mov     x1, x19
    stp     x22, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x22, x20, [sp], #16
    sub     x2, x22, x19
    adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    strb    wzr, [x0, x2]
    adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    mov     x1, x21
    bl      psh_streq
    cbnz    w0, 8f
7:  mov     x19, x22
    b       1b
2:  add     x19, x19, #1
21: cmp     x19, x20
    b.ge    90f
    ldrb    w0, [x19]
    add     x19, x19, #1
    cmp     w0, #39
    b.ne    21b
    b       1b
3:  add     x19, x19, #1
31: cmp     x19, x20
    b.ge    90f
    ldrb    w0, [x19]
    add     x19, x19, #1
    cmp     w0, #'"'
    b.ne    31b
    b       1b
4:  add     x19, x19, #1
    b       1b
8:  mov     x0, x19
    b       99f
90: mov     x0, #0
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_exec_case: case PALAVRA in pad) corpo ;; esac
psh_exec_case:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    add     x21, x19, #4
    mov     x0, x21
    mov     x1, x20
    adrp    x2, psh_kw_in
    add     x2, x2, :lo12:psh_kw_in
    bl      psh_find_token
    cbz     x0, 90f
    mov     x22, x0                 // in
    // palavra entre case e in, expandida
    mov     x0, x21
    sub     x1, x22, x21
    cmp     x1, #511
    b.le    1f
    mov     x1, #511
1:  adrp    x0, psh_case_raw
    add     x0, x0, :lo12:psh_case_raw
    mov     x1, x21
    sub     x2, x22, x21
    cmp     x2, #511
    b.le    11f
    mov     x2, #511
11: stp     x22, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x22, x20, [sp], #16
    sub     x2, x22, x21
    cmp     x2, #511
    b.le    12f
    mov     x2, #511
12: adrp    x0, psh_case_raw
    add     x0, x0, :lo12:psh_case_raw
    strb    wzr, [x0, x2]
    // aparar espacos da palavra crua
    adrp    x0, psh_case_raw
    add     x0, x0, :lo12:psh_case_raw
    bl      psh_strlen
    adrp    x1, psh_case_raw
    add     x1, x1, :lo12:psh_case_raw
    add     x1, x1, x0
    adrp    x0, psh_case_raw
    add     x0, x0, :lo12:psh_case_raw
    bl      psh_trim
    strb    wzr, [x1]
    adrp    x1, psh_case_word
    add     x1, x1, :lo12:psh_case_word
    mov     w2, #512
    bl      psh_expand_string
    add     x23, x22, #2            // apos in
    mov     w24, #0                 // codigo
2:  // saltar espacos/;/newline e '(' opcional
    cmp     x23, x20
    b.ge    8f
    ldrb    w0, [x23]
    cmp     w0, #' '
    b.eq    21f
    cmp     w0, #9
    b.eq    21f
    cmp     w0, #10
    b.eq    21f
    cmp     w0, #';'
    b.eq    21f
    cmp     w0, #'('
    b.ne    3f
21: add     x23, x23, #1
    b       2b
3:  // esac?
    mov     x0, x23
    mov     x1, x20
    sub     sp, sp, #80
    mov     x2, sp
    bl      psh_first_word
    mov     x0, sp
    adrp    x1, psh_kw_esac
    add     x1, x1, :lo12:psh_kw_esac
    bl      psh_streq
    add     sp, sp, #80
    cbnz    w0, 8f
    // padrao ate ')'
    mov     x25, x23
31: cmp     x25, x20
    b.ge    90f
    ldrb    w0, [x25]
    cmp     w0, #')'
    b.eq    32f
    add     x25, x25, #1
    b       31b
32: // corpo ate ;; ou esac
    add     x26, x25, #1
    mov     x0, x26
    mov     x1, x20
    bl      psh_case_body_end       // x0=fim corpo x1=proximo
    str     x0, [sp, #72]
    str     x1, [sp, #80]
    // padrao casa?
    mov     x0, x23
    sub     x1, x25, x23
    bl      psh_case_match
    cbz     w0, 4f
    add     x0, x25, #1
    ldr     x1, [sp, #72]
    sub     x1, x1, x0
    bl      psh_exec_text
    mov     w24, w0
    b       8f
4:  ldr     x23, [sp, #80]
    b       2b
8:  mov     w0, w24
    b       99f
90: adrp    x0, psh_str_syntax_case
    add     x0, x0, :lo12:psh_str_syntax_case
    bl      psh_eprint
    mov     w0, #2
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// psh_case_body_end: x0=inicio x1=fim -> x0=fim corpo,
// x1=ptr apos ;; (ou no esac)
psh_case_body_end:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x19
    mov     w22, #0                 // profundidade construto
1:  cmp     x21, x20
    b.ge    8f
    ldrb    w0, [x21]
    cmp     w0, #';'
    b.ne    2f
    ldrb    w0, [x21, #1]
    cmp     w0, #';'
    b.ne    2f
    cbnz    w22, 2f
    mov     x0, x21
    add     x1, x21, #2
    // ;& / ;;& : saltar extras (w9: nao destruir x0)
    ldrb    w9, [x1]
    cmp     w9, #'&'
    b.ne    11f
    add     x1, x1, #1
11: ldrb    w9, [x1]
    cmp     w9, #';'
    b.ne    9f
    ldrb    w9, [x1, #1]
    cmp     w9, #'&'
    b.ne    9f
    add     x1, x1, #2
    b       9f
2:  // palavra-chave esac no nivel 0?
    ldrb    w0, [x21]
    bl      psh_is_name_start
    cbz     w0, 3f
    mov     x0, x21
    mov     x1, x20
    sub     sp, sp, #80
    mov     x2, sp
    stp     x21, x22, [sp, #-16]!
    bl      psh_first_word
    ldp     x21, x22, [sp], #16
    mov     x0, sp
    adrp    x1, psh_kw_esac
    add     x1, x1, :lo12:psh_kw_esac
    stp     x21, x22, [sp, #-16]!
    bl      psh_streq
    ldp     x21, x22, [sp], #16
    add     sp, sp, #80
    cbz     w0, 21f
    cbz     w22, 8f
21: // profundidade por palavras abertura/fecho simples:
    mov     x0, x21
    mov     x1, x20
    sub     sp, sp, #80
    mov     x2, sp
    stp     x21, x22, [sp, #-16]!
    bl      psh_first_word
    ldp     x21, x22, [sp], #16
    mov     x0, sp
    adrp    x1, psh_kw_open
    add     x1, x1, :lo12:psh_kw_open
    stp     x21, x22, [sp, #-16]!
    bl      psh_word_in_list
    ldp     x21, x22, [sp], #16
    cbz     w0, 22f
    add     w22, w22, #1
    b       23f
22: mov     x0, sp
    adrp    x1, psh_kw_close
    add     x1, x1, :lo12:psh_kw_close
    stp     x21, x22, [sp, #-16]!
    bl      psh_word_in_list
    ldp     x21, x22, [sp], #16
    cbz     w0, 23f
    cbz     w22, 23f
    sub     w22, w22, #1
23: add     sp, sp, #80
    // avancar palavra
24: cmp     x21, x20
    b.ge    8f
    ldrb    w0, [x21]
    bl      psh_is_name_char
    cbz     w0, 1b
    add     x21, x21, #1
    b       24b
3:  add     x21, x21, #1
    b       1b
8:  mov     x0, x21
    mov     x1, x21
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// psh_case_match: x0=padroes ptr x1=len -> w0=1 se algum
// casa com psh_case_word (alternativas separadas por |)
psh_case_match:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    add     x20, x0, x1
    mov     x21, x19
1:  mov     x22, x21
11: cmp     x22, x20
    b.ge    2f
    ldrb    w0, [x22]
    cmp     w0, #'|'
    b.eq    2f
    add     x22, x22, #1
    b       11b
2:  sub     x2, x22, x21
    cmp     x2, #511
    b.le    21f
    mov     x2, #511
21: adrp    x0, psh_case_raw
    add     x0, x0, :lo12:psh_case_raw
    mov     x1, x21
    stp     x22, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x22, x20, [sp], #16
    sub     x2, x22, x21
    cmp     x2, #511
    b.le    22f
    mov     x2, #511
22: adrp    x0, psh_case_raw
    add     x0, x0, :lo12:psh_case_raw
    strb    wzr, [x0, x2]
    adrp    x0, psh_case_raw
    add     x0, x0, :lo12:psh_case_raw
    bl      psh_strlen
    adrp    x1, psh_case_raw
    add     x1, x1, :lo12:psh_case_raw
    add     x1, x1, x0
    adrp    x0, psh_case_raw
    add     x0, x0, :lo12:psh_case_raw
    bl      psh_trim
    strb    wzr, [x1]
    adrp    x1, psh_case_pat
    add     x1, x1, :lo12:psh_case_pat
    mov     w2, #512
    bl      psh_expand_string
    adrp    x0, psh_case_pat
    add     x0, x0, :lo12:psh_case_pat
    adrp    x1, psh_case_word
    add     x1, x1, :lo12:psh_case_word
    stp     x22, x20, [sp, #-16]!
    bl      psh_glob_match
    ldp     x22, x20, [sp], #16
    cbnz    w0, 8f
    cmp     x22, x20
    b.ge    9f
    add     x21, x22, #1
    b       1b
8:  mov     w0, #1
    b       7f
9:  mov     w0, #0
7:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_exec_test2: [[ expr ]] -> w0=0/1/2
psh_exec_test2:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    sub     x21, x20, #2
    ldrb    w0, [x21]
    cmp     w0, #']'
    b.ne    90f
    ldrb    w0, [x21, #1]
    cmp     w0, #']'
    b.ne    90f
    add     x0, x19, #2
    sub     x1, x21, x0
    cmp     x1, #2047
    b.le    1f
    mov     x1, #2047
1:  adrp    x0, psh_test2_buf
    add     x0, x0, :lo12:psh_test2_buf
    add     x1, x19, #2
    sub     x2, x21, x1
    cmp     x2, #2047
    b.le    11f
    mov     x2, #2047
11: stp     x21, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x21, x20, [sp], #16
    add     x1, x19, #2
    sub     x2, x21, x1
    cmp     x2, #2047
    b.le    12f
    mov     x2, #2047
12: adrp    x0, psh_test2_buf
    add     x0, x0, :lo12:psh_test2_buf
    strb    wzr, [x0, x2]
    // tokenizar sem glob (padroes ficam), com expansao:
    // reutilizar tokenize mas desligar glob via aspas? O
    // glob expandiria * p/ arquivos: marcar flag global.
    adrp    x0, psh_no_glob
    add     x0, x0, :lo12:psh_no_glob
    mov     w1, #1
    str     w1, [x0]
    bl      psh_stage_reset
    adrp    x0, psh_test2_buf
    add     x0, x0, :lo12:psh_test2_buf
    bl      psh_tokenize_words
    mov     w21, w0
    adrp    x0, psh_no_glob
    add     x0, x0, :lo12:psh_no_glob
    str     wzr, [x0]
    bl      psh_argv_base
    mov     x1, x0
    mov     w0, w21
    bl      psh_test_eval
    b       99f
90: adrp    x0, psh_str_syntax_test2
    add     x0, x0, :lo12:psh_str_syntax_test2
    bl      psh_eprint
    mov     w0, #2
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- test / [[ ]] ----------
// psh_test_eval: w0=argc x1=argv -> w0=0 verdadeiro 1 falso
// Suporta !, -a, -o, &&, || (esq. p/ dir.), -e -f -d -s -r
// -w -x -z -n, = == != < > =~ (glob/regex), -eq..-ge,
// string sozinha, -v VAR.
psh_test_eval:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0                 // argc
    mov     x20, x1                 // argv
    mov     w21, #0                 // i
    mov     w22, #1                 // resultado (1=falso)
    mov     w23, #0                 // ja tem resultado?
    mov     w24, #0                 // operador pendente 0/1=a 2=o
1:  cmp     w21, w19
    b.ge    8f
    // avaliar primario a partir de i -> w0, avanca w21
    mov     w0, w21
    mov     w1, w19
    mov     x2, x20
    bl      psh_test_primary
    mov     w21, w1
    // combinar
    cbz     w23, 2f
    cmp     w24, #1
    b.ne    3f
    // AND: falso se algum falso
    cbnz    w22, 4f
    cbnz    w0, 4f
    mov     w22, #0
    b       4f
3:  // OR
    cbz     w22, 4f
    mov     w22, w0
    b       4f
2:  mov     w22, w0
    mov     w23, #1
4:  cmp     w21, w19
    b.ge    8f
    ldr     x0, [x20, w21, uxtw #3]
    adrp    x1, psh_str_dash_a
    add     x1, x1, :lo12:psh_str_dash_a
    bl      psh_streq
    cbnz    w0, 5f
    ldr     x0, [x20, w21, uxtw #3]
    adrp    x1, psh_str_andand
    add     x1, x1, :lo12:psh_str_andand
    bl      psh_streq
    cbnz    w0, 5f
    ldr     x0, [x20, w21, uxtw #3]
    adrp    x1, psh_str_dash_o
    add     x1, x1, :lo12:psh_str_dash_o
    bl      psh_streq
    cbnz    w0, 6f
    ldr     x0, [x20, w21, uxtw #3]
    adrp    x1, psh_str_oror
    add     x1, x1, :lo12:psh_str_oror
    bl      psh_streq
    cbnz    w0, 6f
    b       90f
5:  mov     w24, #1
    add     w21, w21, #1
    b       1b
6:  mov     w24, #2
    add     w21, w21, #1
    b       1b
8:  mov     w0, w22
    b       99f
90: adrp    x0, psh_str_test_usage
    add     x0, x0, :lo12:psh_str_test_usage
    bl      psh_eprint
    mov     w0, #2
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_test_primary: w0=i w1=argc x2=argv -> w0=0/1 w1=novo i
psh_test_primary:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     w20, w1
    mov     x21, x2
    cmp     w19, w20
    b.ge    91f
    ldr     x22, [x21, w19, uxtw #3]
    adrp    x0, psh_str_bang
    add     x0, x0, :lo12:psh_str_bang
    mov     x1, x22
    // streq(x0=!,x1=arg) ordem trocada nao importa
    bl      psh_streq
    cbz     w0, 1f
    add     w0, w19, #1
    mov     w1, w20
    mov     x2, x21
    bl      psh_test_primary
    cmp     w0, #0
    cset    w0, eq
    b       99f
1:  // parenteses simples: ( expr ) nao suportado em [ ]
    // unario -x arg
    ldrb    w0, [x22]
    cmp     w0, #'-'
    b.ne    5f
    ldrb    w0, [x22, #1]
    cbz     w0, 5f
    ldrb    w0, [x22, #2]
    cbnz    w0, 5f                  // nao e -x de 1 letra
    add     w0, w19, #1
    cmp     w0, w20
    b.ge    5f
    ldr     x23, [x21, w0, uxtw #3] // operando
    ldrb    w24, [x22, #1]          // letra
    add     w19, w19, #2
    cmp     w24, #'z'
    b.ne    11f
    ldrb    w0, [x23]
    cmp     w0, #0
    cset    w0, eq
    b       98f
11: cmp     w24, #'n'
    b.ne    12f
    ldrb    w0, [x23]
    cmp     w0, #0
    cset    w0, ne
    b       98f
12: cmp     w24, #'v'
    b.ne    13f
    mov     x0, x23
    bl      psh_var_find
    cmp     x0, #0
    cset    w0, ne
    b       98f
13: // arquivos: stat
    sub     sp, sp, #288
    mov     x0, x23
    mov     x1, sp
    bl      psh_stat
    cbnz    w0, 14f
    cmp     w24, #'e'
    b.eq    15f
    cmp     w24, #'a'
    b.eq    15f
    cmp     w24, #'f'
    b.ne    131f
    ldr     w0, [sp, #268]
    cmp     w0, #0
    cset    w0, eq
    b       16f
131:cmp     w24, #'d'
    b.ne    132f
    ldr     w0, [sp, #268]
    cmp     w0, #1
    cset    w0, eq
    b       16f
132:cmp     w24, #'s'
    b.ne    133f
    ldr     x0, [sp, #256]
    cmp     x0, #0
    cset    w0, ne
    b       16f
133:cmp     w24, #'r'
    b.ne    134f
    add     x9, sp, #256
    ldr     w0, [x9, #22]          // modo
    tst     w0, #0x100              // 0400 dono ler
    cset    w0, ne
    b       16f
134:cmp     w24, #'w'
    b.ne    135f
    add     x9, sp, #256
    ldr     w0, [x9, #22]
    tst     w0, #0x80               // 0200
    cset    w0, ne
    b       16f
135:cmp     w24, #'x'
    b.ne    14f
    add     x9, sp, #256
    ldr     w0, [x9, #22]
    tst     w0, #0x40               // 0100
    cset    w0, ne
    b       16f
15: mov     w0, #1
16: add     sp, sp, #288
    b       98f                      // w0: 1=verdadeiro
14: add     sp, sp, #288
    mov     w0, #0                  // falso
    b       98f
5:  // binario ou string sozinha
    add     w0, w19, #2
    cmp     w0, w20
    b.gt    6f
    add     w0, w19, #1
    ldr     x23, [x21, w0, uxtw #3] // operador
    add     w0, w19, #2
    ldr     x24, [x21, w0, uxtw #3] // direita
    // reconhecer operador
    mov     x0, x23
    adrp    x1, psh_str_eq
    add     x1, x1, :lo12:psh_str_eq
    bl      psh_streq
    cbnz    w0, 51f
    mov     x0, x23
    adrp    x1, psh_str_eqeq
    add     x1, x1, :lo12:psh_str_eqeq
    bl      psh_streq
    cbnz    w0, 51f
    mov     x0, x23
    adrp    x1, psh_str_ne
    add     x1, x1, :lo12:psh_str_ne
    bl      psh_streq
    cbnz    w0, 52f
    mov     x0, x23
    adrp    x1, psh_str_regex_op
    add     x1, x1, :lo12:psh_str_regex_op
    bl      psh_streq
    cbnz    w0, 53f
    mov     x0, x23
    adrp    x1, psh_str_lt
    add     x1, x1, :lo12:psh_str_lt
    bl      psh_streq
    cbnz    w0, 54f
    mov     x0, x23
    adrp    x1, psh_str_gt
    add     x1, x1, :lo12:psh_str_gt
    bl      psh_streq
    cbnz    w0, 55f
    // numericos -eq -ne -lt -le -gt -ge
    ldrb    w0, [x23]
    cmp     w0, #'-'
    b.ne    6f
    mov     x0, x22
    bl      psh_parse_i64
    mov     x25, x0
    mov     x0, x24
    bl      psh_parse_i64
    mov     x26, x0
    add     w19, w19, #3
    mov     x0, x23
    adrp    x1, psh_str_dash_eq
    add     x1, x1, :lo12:psh_str_dash_eq
    bl      psh_streq
    cbnz    w0, 561f
    mov     x0, x23
    adrp    x1, psh_str_dash_ne
    add     x1, x1, :lo12:psh_str_dash_ne
    bl      psh_streq
    cbnz    w0, 562f
    mov     x0, x23
    adrp    x1, psh_str_dash_lt
    add     x1, x1, :lo12:psh_str_dash_lt
    bl      psh_streq
    cbnz    w0, 563f
    mov     x0, x23
    adrp    x1, psh_str_dash_le
    add     x1, x1, :lo12:psh_str_dash_le
    bl      psh_streq
    cbnz    w0, 564f
    mov     x0, x23
    adrp    x1, psh_str_dash_gt
    add     x1, x1, :lo12:psh_str_dash_gt
    bl      psh_streq
    cbnz    w0, 565f
    mov     x0, x23
    adrp    x1, psh_str_dash_ge
    add     x1, x1, :lo12:psh_str_dash_ge
    bl      psh_streq
    cbnz    w0, 566f
    b       91f
561:cmp     x25, x26
    cset    w0, eq
    b       97f
562:cmp     x25, x26
    cset    w0, ne
    b       97f
563:cmp     x25, x26
    cset    w0, lt
    b       97f
564:cmp     x25, x26
    cset    w0, le
    b       97f
565:cmp     x25, x26
    cset    w0, gt
    b       97f
566:cmp     x25, x26
    cset    w0, ge
    b       97f
51: add     w19, w19, #3
    mov     x0, x24
    mov     x1, x22
    bl      psh_glob_match
    b       97f
52: add     w19, w19, #3
    mov     x0, x24
    mov     x1, x22
    bl      psh_glob_match
    cmp     w0, #0
    cset    w0, eq
    b       97f
53: add     w19, w19, #3
    mov     x0, x24
    mov     x1, x22
    bl      psh_regex_match
    b       97f
54: add     w19, w19, #3
    mov     x0, x22
    mov     x1, x24
    bl      psh_strcmp_sign
    cmp     w0, #0
    cset    w0, lt
    b       97f
55: add     w19, w19, #3
    mov     x0, x22
    mov     x1, x24
    bl      psh_strcmp_sign
    cmp     w0, #0
    cset    w0, gt
97: b       98f                      // w0: 1=verdadeiro
6:  // string sozinha: nao vazia = verdadeiro
    add     w19, w19, #1
    ldrb    w0, [x22]
    cmp     w0, #0
    cset    w0, ne
98: cmp     w0, #0                  // 1=verdadeiro -> 0
    cset    w0, eq
    mov     w1, w19
    b       99f
91: mov     w0, #2
    mov     w1, w19
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ---------- pipeline / estagio / despacho ----------
// psh_exec_pipeline: x0=ptr x1=len -> w0=codigo
psh_exec_pipeline:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    add     x20, x0, x1
    // dividir estagios por | simples nivel 0
    sub     sp, sp, #256            // ptrs[8] lens[8] flags[8]
    mov     w21, #0                 // n estagios
    mov     x22, x19                // inicio estagio
    mov     x23, x19                // cursor
    mov     w24, #0                 // parenteses
    mov     w25, #0                 // chaves
1:  cmp     x23, x20
    b.ge    2f
    ldrb    w0, [x23]
    cmp     w0, #'\\'
    b.ne    11f
    add     x23, x23, #2
    b       1b
11: cmp     w0, #39
    b.ne    12f
    add     x23, x23, #1
111:cmp     x23, x20
    b.ge    2f
    ldrb    w0, [x23]
    add     x23, x23, #1
    cmp     w0, #39
    b.ne    111b
    b       1b
12: cmp     w0, #'"'
    b.ne    13f
    add     x23, x23, #1
121:cmp     x23, x20
    b.ge    2f
    ldrb    w0, [x23]
    cmp     w0, #'\\'
    b.ne    122f
    add     x23, x23, #2
    b       121b
122:add     x23, x23, #1
    cmp     w0, #'"'
    b.ne    121b
    b       1b
13: cmp     w0, #'$'
    b.ne    14f
    ldrb    w0, [x23, #1]
    cmp     w0, #'('
    b.ne    131f
    add     x0, x23, #2
    stp     x23, x20, [sp, #-16]!
    bl      psh_find_close
    mov     x23, x0
    ldp     x0, x20, [sp], #16
    cmp     x23, x20
    b.ge    2f
    add     x23, x23, #1
    b       1b
131:cmp     w0, #'{'
    b.ne    14f
    add     x23, x23, #2
    mov     w26, #1
132:cmp     x23, x20
    b.ge    2f
    ldrb    w0, [x23]
    cmp     w0, #'}'
    b.ne    133f
    sub     w26, w26, #1
    add     x23, x23, #1
    cbz     w26, 1b
    b       132b
133:add     x23, x23, #1
    b       132b
14: cmp     w0, #'('
    b.ne    141f
    add     w24, w24, #1
    b       19f
141:cmp     w0, #')'
    b.ne    142f
    cbz     w24, 19f
    sub     w24, w24, #1
    b       19f
142:cmp     w0, #'{'
    b.ne    143f
    add     w25, w25, #1
    b       19f
143:cmp     w0, #'}'
    b.ne    144f
    cbz     w25, 19f
    sub     w25, w25, #1
    b       19f
144:cmp     w0, #'|'
    b.ne    19f
    cbnz    w24, 19f
    cbnz    w25, 19f
    ldrb    w0, [x23, #1]
    cmp     w0, #'|'
    b.eq    19f                     // || nao devia vir aqui
    cmp     w21, #7
    b.ge    19f
    str     x22, [sp, w21, uxtw #3]
    sub     x0, x23, x22
    add     x1, sp, #64
    str     x0, [x1, w21, uxtw #3]
    mov     w0, #0
    ldrb    w1, [x23, #1]
    cmp     w1, #'&'
    b.ne    145f
    mov     w0, #1                  // |& stderr tambem
145:add     x1, sp, #128
    str     w0, [x1, w21, uxtw #2]
    add     w21, w21, #1
    add     x23, x23, #1
    ldrb    w0, [x23]
    cmp     w0, #'&'
    b.ne    146f
    add     x23, x23, #1
146:mov     x22, x23
    b       1b
19: add     x23, x23, #1
    b       1b
2:  str     x22, [sp, w21, uxtw #3]
    sub     x0, x20, x22
    add     x1, sp, #64
    str     x0, [x1, w21, uxtw #3]
    add     x1, sp, #128
    str     wzr, [x1, w21, uxtw #2]
    add     w21, w21, #1
    // executar estagios
    mov     w22, #0                 // i
    mov     w23, #0                 // codigo ultimo
    mov     w24, #0                 // codigo pipefail
    mov     x25, #0                 // stdin buf pendente
    mov     x26, #0                 // stdin len
    mov     w27, #0                 // stdin empurrado?
3:  cmp     w22, w21
    b.ge    8f
    cbz     w27, 31f
    mov     x0, x25
    mov     x1, x26
    bl      psh_stdin_push
31: sub     w0, w21, #1
    cmp     w22, w0
    b.ge    32f
    // capturar stdout (e stderr se |&)
    bl      psh_cap_pool_buf
    mov     x28, x0
    mov     x1, #PISH_CAP_SIZE
    mov     w2, #0
    bl      psh_cap_push
    add     x0, sp, #128
    ldr     w0, [x0, w22, uxtw #2]
    cbz     w0, 32f
    mov     x0, x28
    mov     x1, #PISH_CAP_SIZE
    mov     w2, #3                  // stderr -> stdout captura
    bl      psh_cap_push
32: ldr     x0, [sp, w22, uxtw #3]
    add     x1, sp, #64
    ldr     x1, [x1, w22, uxtw #3]
    stp     x22, x21, [sp, #-16]!
    bl      psh_exec_stage
    ldp     x22, x21, [sp], #16
    mov     w23, w0
    cbnz    w23, 33f
    b       34f
33: mov     w24, w23
34: cbz     w27, 35f
    bl      psh_stdin_pop
    mov     w27, #0
35: sub     w0, w21, #1
    cmp     w22, w0
    b.ge    36f
    add     x0, sp, #128
    ldr     w0, [x0, w22, uxtw #2]
    cbz     w0, 351f
    bl      psh_cap_pop             // entrada alias |&
351:bl      psh_cap_pop             // len captura
    mov     x26, x0
    // copiar captura p/ buffer stdin da piscina
    bl      psh_stdin_pool_buf
    mov     x25, x0
    mov     x1, x28
    mov     x2, x26
    stp     x22, x21, [sp, #-16]!
    bl      psh_memcpy
    ldp     x22, x21, [sp], #16
    strb    wzr, [x25, x26]
    mov     w27, #1
36: add     w22, w22, #1
    b       3b
8:  add     sp, sp, #256
    adrp    x0, psh_pipefail
    add     x0, x0, :lo12:psh_pipefail
    ldr     w0, [x0]
    cbz     w0, 81f
    cbz     w24, 81f
    mov     w23, w24
81: mov     w0, w23
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// Tipos de redirecao
.equ PSH_R_OUT, 0
.equ PSH_R_APPEND, 1
.equ PSH_R_IN, 2
.equ PSH_R_ERR, 3
.equ PSH_R_ERRAPPEND, 4
.equ PSH_R_ERR2OUT, 5
.equ PSH_R_OUT2ERR, 6
.equ PSH_R_BOTH, 7
.equ PSH_R_BOTHAPPEND, 8
.equ PSH_R_HERESTR, 9

// psh_exec_stage: x0=ptr x1=len -> w0=codigo
// Analisa atribuicoes/palavras/redirecoes, aplica e despacha.
psh_exec_stage:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    add     x20, x0, x1
    bl      psh_stage_reset
    // estruturas locais: redirs 8x16 @sp, assigns 8x(32+512)
    sub     sp, sp, #4096
    sub     sp, sp, #448
    mov     w21, #0                 // n redirs
    mov     w22, #0                 // n assigns
    mov     x23, x19                // cursor
1:  // saltar espacos
    cmp     x23, x20
    b.ge    5f
    ldrb    w0, [x23]
    cmp     w0, #' '
    b.eq    11f
    cmp     w0, #9
    b.eq    11f
    cmp     w0, #10
    b.ne    2f
11: add     x23, x23, #1
    b       1b
2:  cmp     w0, #'#'
    b.eq    5f
    // redirecao?
    mov     x0, x23
    mov     x1, x20
    bl      psh_parse_redir_op      // w0=tipo/-1 x1=novo ptr
    cmp     w0, #-2
    b.eq    92f
    cmp     w0, #0
    b.lt    3f
    mov     w24, w0
    mov     x23, x1
    cmp     w24, #PSH_R_ERR2OUT
    b.eq    21f
    cmp     w24, #PSH_R_OUT2ERR
    b.eq    21f
    // alvo: palavra seguinte
    mov     x0, x23
    mov     x1, x20
    bl      psh_skip_spaces
    mov     x23, x0
    cmp     x23, x20
    b.ge    90f
    bl      psh_argc_cur
    mov     w25, w0
    mov     x0, x23
    bl      psh_parse_word
    mov     x23, x0
    bl      psh_argc_cur
    cmp     w0, w25
    b.eq    90f
    sub     w27, w0, #1
    bl      psh_argv_base
    ldr     x26, [x0, w27, uxtw #3]
    // tirar alvo do argv (so se foi 1 palavra)
    sub     w0, w25, #0
    // argc volta a w25 se adicionou 1; se mais, erro ambiguo
    bl      psh_argc_cur
    sub     w0, w0, w25
    cmp     w0, #1
    b.ne    91f
    bl      psh_depth_idx
    adrp    x1, psh_argc_pool
    add     x1, x1, :lo12:psh_argc_pool
    str     w25, [x1, w0, uxtw #2]
    b       22f
21: adrp    x26, psh_empty
    add     x26, x26, :lo12:psh_empty
22: cmp     w21, #8
    b.ge    1b
    add     x0, sp, w21, uxtw #4
    str     w24, [x0]
    str     x26, [x0, #8]
    add     w21, w21, #1
    b       1b
3:  // atribuicao antes do comando?
    bl      psh_argc_cur
    cbnz    w0, 4f
    cmp     w22, #8
    b.ge    4f
    mov     x0, x23
    bl      psh_is_assignment
    cbz     w0, 4f
    add     x0, sp, #128
    mov     x1, #544
    mul     x1, x22, x1
    add     x1, x0, x1              // nome destino
    add     x2, x1, #32             // valor destino
    mov     x0, x23
    stp     x22, x21, [sp, #-16]!
    bl      psh_parse_assignment
    ldp     x22, x21, [sp], #16
    mov     x23, x0
    add     w22, w22, #1
    b       1b
4:  mov     x0, x23
    bl      psh_parse_word
    cmp     x0, x23
    b.ne    41f
    add     x0, x0, #1              // progresso garantido
41: mov     x23, x0
    b       1b
5:  // aplicar redirecoes e executar
    mov     x0, sp                  // redirs
    mov     w1, w21
    mov     x2, sp
    add     x2, x2, #128            // assigns
    mov     w3, w22
    bl      psh_run_stage_parsed
    mov     w24, w0
    add     sp, sp, #4096
    add     sp, sp, #448
    mov     w0, w24
    b       99f
90: adrp    x0, psh_str_syntax_redir
    add     x0, x0, :lo12:psh_str_syntax_redir
    bl      psh_eprint
    add     sp, sp, #4096
    add     sp, sp, #448
    mov     w0, #2
    b       99f
92: adrp    x0, psh_str_heredoc
    add     x0, x0, :lo12:psh_str_heredoc
    bl      psh_eprint
    add     sp, sp, #4096
    add     sp, sp, #448
    mov     w0, #2
    b       99f
91: adrp    x0, psh_str_redir_ambig
    add     x0, x0, :lo12:psh_str_redir_ambig
    bl      psh_eprint
    add     sp, sp, #4096
    add     sp, sp, #448
    mov     w0, #1
99: ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

psh_skip_spaces:                    // x0=ptr x1=fim -> x0
1:  cmp     x0, x1
    b.ge    9f
    ldrb    w2, [x0]
    cmp     w2, #' '
    b.eq    2f
    cmp     w2, #9
    b.ne    9f
2:  add     x0, x0, #1
    b       1b
9:  ret

// psh_parse_redir_op: x0=ptr x1=fim -> w0=tipo/-1 x1=novo
psh_parse_redir_op:
    mov     x5, x0
    ldrb    w2, [x0]
    ldrb    w3, [x0, #1]
    ldrb    w4, [x0, #2]
    cmp     w2, #'2'
    b.ne    1f
    cmp     w3, #'>'
    b.ne    9f
    cmp     w4, #'>'
    b.eq    11f
    cmp     w4, #'&'
    b.ne    12f
    ldrb    w4, [x0, #3]
    cmp     w4, #'1'
    b.ne    12f
    mov     w0, #PSH_R_ERR2OUT
    add     x1, x5, #4
    ret
11: mov     w0, #PSH_R_ERRAPPEND
    add     x1, x5, #3
    ret
12: mov     w0, #PSH_R_ERR
    add     x1, x5, #2
    ret
1:  cmp     w2, #'1'
    b.ne    2f
    cmp     w3, #'>'
    b.ne    9f
    cmp     w4, #'&'
    b.ne    13f
    ldrb    w4, [x0, #3]
    cmp     w4, #'2'
    b.ne    13f
    mov     w0, #PSH_R_OUT2ERR
    add     x1, x5, #4
    ret
13: cmp     w4, #'>'
    b.eq    14f
    mov     w0, #PSH_R_OUT
    add     x1, x5, #2
    ret
14: mov     w0, #PSH_R_APPEND
    add     x1, x5, #3
    ret
2:  cmp     w2, #'&'
    b.ne    3f
    cmp     w3, #'>'
    b.ne    9f
    cmp     w4, #'>'
    b.eq    21f
    mov     w0, #PSH_R_BOTH
    add     x1, x5, #2
    ret
21: mov     w0, #PSH_R_BOTHAPPEND
    add     x1, x5, #3
    ret
3:  cmp     w2, #'>'
    b.ne    4f
    cmp     w3, #'>'
    b.eq    31f
    cmp     w3, #'&'
    b.ne    32f
    cmp     w4, #'2'
    b.ne    32f
    mov     w0, #PSH_R_OUT2ERR
    add     x1, x5, #3
    ret
31: mov     w0, #PSH_R_APPEND
    add     x1, x5, #2
    ret
32: mov     w0, #PSH_R_OUT
    add     x1, x5, #1
    ret
4:  cmp     w2, #'<'
    b.ne    9f
    cmp     w3, #'<'
    b.ne    41f
    cmp     w4, #'<'
    b.eq    42f
    // << heredoc: nao suportado (dito)
    mov     w0, #-2
    ret
42: mov     w0, #PSH_R_HERESTR
    add     x1, x5, #3
    ret
41: mov     w0, #PSH_R_IN
    add     x1, x5, #1
    ret
9:  mov     w0, #-1
    ret

// psh_run_stage_parsed: x0=redirs w1=n_redirs x2=assigns
// w3=n_assigns -> w0=codigo. argv na piscina atual.
psh_run_stage_parsed:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    mov     w22, w3
    sub     sp, sp, #512            // estado redirs aplicados
    // [sp]=n_cap_push [sp+8]=n_stdin_push, depois entradas
    str     xzr, [sp]
    str     xzr, [sp, #8]
    mov     w23, #0                 // i redir
    mov     w24, #0                 // erro?
1:  cmp     w23, w20
    b.ge    5f
    add     x0, x19, w23, uxtw #4
    ldr     w25, [x0]               // tipo
    ldr     x26, [x0, #8]           // alvo
    cmp     w25, #PSH_R_IN
    b.eq    11f
    cmp     w25, #PSH_R_HERESTR
    b.eq    12f
    cmp     w25, #PSH_R_ERR2OUT
    b.eq    13f
    cmp     w25, #PSH_R_OUT2ERR
    b.eq    14f
    // saida/erro/ambos: capturar p/ escrever no fim
    bl      psh_cap_pool_buf
    mov     x27, x0
    mov     x1, #PISH_CAP_SIZE
    mov     w2, #0
    cmp     w25, #PSH_R_ERR
    b.eq    15f
    cmp     w25, #PSH_R_ERRAPPEND
    b.ne    16f
15: mov     w2, #1
16: bl      psh_cap_push
    cbnz    w0, 17f
    // registar {buf,tipo_redir,alvo} em [sp+16+i*24]
    ldr     x0, [sp]
    add     x1, sp, #16
    mov     x2, #24
    madd    x1, x0, x2, x1
    str     x27, [x1]
    str     w25, [x1, #8]
    str     x26, [x1, #16]
    add     x0, x0, #1
    str     x0, [sp]
    cmp     w25, #PSH_R_BOTH
    b.eq    161f
    cmp     w25, #PSH_R_BOTHAPPEND
    b.ne    19f
161:// &> : stderr alias p/ mesma captura
    mov     x0, x27
    mov     x1, #PISH_CAP_SIZE
    mov     w2, #3
    bl      psh_cap_push
    ldr     x0, [sp]
    add     x1, sp, #16
    mov     x2, #24
    madd    x1, x0, x2, x1
    str     x27, [x1]
    mov     w0, #-1                 // alias: nao escrever
    str     w0, [x1, #8]
    str     x26, [x1, #16]
    ldr     x0, [sp]
    add     x0, x0, #1
    str     x0, [sp]
    b       19f
17: mov     w24, #1
    b       19f
11: // < arquivo
    mov     x0, x26
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    bl      psh_resolve
    bl      psh_stdin_pool_buf
    mov     x27, x0
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    mov     x1, x27
    mov     w2, #(PISH_CAP_SIZE - 1)
    bl      fs_read_path
    cmp     w0, #0
    b.ge    111f
    adrp    x0, psh_str_pish_colon
    add     x0, x0, :lo12:psh_str_pish_colon
    bl      psh_eprint
    mov     x0, x26
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    bl      psh_fs_err_text
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    mov     w24, #1
    b       19f
111:mov     x1, x0
    strb    wzr, [x27, x1]
    mov     x0, x27
    bl      psh_stdin_push
    ldr     x0, [sp, #8]
    add     x0, x0, #1
    str     x0, [sp, #8]
    b       19f
12: // <<< palavra
    bl      psh_stdin_pool_buf
    mov     x27, x0
    mov     x1, x26
    mov     w2, #PISH_CAP_SIZE
    bl      psh_strcpy_lim
    mov     x1, x0
    mov     w0, #'\n'
    strb    w0, [x27, x1]
    add     x1, x1, #1
    strb    wzr, [x27, x1]
    mov     x0, x27
    bl      psh_stdin_push
    ldr     x0, [sp, #8]
    add     x0, x0, #1
    str     x0, [sp, #8]
    b       19f
13: mov     x0, #0                  // 2>&1
    mov     x1, #0
    mov     w2, #3
    bl      psh_cap_push
    ldr     x0, [sp]
    add     x1, sp, #16
    mov     x2, #24
    madd    x1, x0, x2, x1
    str     xzr, [x1]
    mov     w0, #-1
    str     w0, [x1, #8]
    str     x26, [x1, #16]
    ldr     x0, [sp]
    add     x0, x0, #1
    str     x0, [sp]
    b       19f
14: mov     x0, #0                  // 1>&2
    mov     x1, #0
    mov     w2, #2
    bl      psh_cap_push
    ldr     x0, [sp]
    add     x1, sp, #16
    mov     x2, #24
    madd    x1, x0, x2, x1
    str     xzr, [x1]
    mov     w0, #-1
    str     w0, [x1, #8]
    str     x26, [x1, #16]
    ldr     x0, [sp]
    add     x0, x0, #1
    str     x0, [sp]
19: add     w23, w23, #1
    b       1b
5:  cbnz    w24, 6f
    // atribuicoes
    bl      psh_argc_cur
    cbnz    w0, 51f
    // so atribuicoes: permanentes
    mov     w23, #0
52: cmp     w23, w22
    b.ge    53f
    mov     x0, #544
    mul     x0, x23, x0
    add     x0, x21, x0
    add     x1, x0, #32
    mov     w2, #-1
    stp     x23, x22, [sp, #-16]!
    bl      psh_var_set
    ldp     x23, x22, [sp], #16
    add     w23, w23, #1
    b       52b
53: mov     w24, #0
    b       6f
51: // prefixo: guardar antigos, definir, repor no fim
    mov     x0, x21
    mov     w1, w22
    bl      psh_assign_prefix_push
    bl      psh_dispatch
    mov     w24, w0
    mov     x0, x21
    mov     w1, w22
    bl      psh_assign_prefix_pop
    b       6f
6:  // desfazer redirecoes (ordem inversa) escrevendo arquivos
    ldr     x23, [sp]
61: cbz     x23, 62f
    sub     x23, x23, #1
    bl      psh_cap_pop
    mov     x25, x0                 // len
    add     x0, sp, #16
    mov     x1, #24
    madd    x0, x23, x1, x0
    ldr     w26, [x0, #8]           // tipo
    cmp     w26, #0
    b.lt    61b
    ldr     x27, [x0]               // buf
    ldr     x28, [x0, #16]          // alvo
    mov     x0, x28
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    stp     x23, x25, [sp, #-16]!
    bl      psh_resolve
    ldp     x23, x25, [sp], #16
    cmp     w26, #PSH_R_APPEND
    b.eq    63f
    cmp     w26, #PSH_R_ERRAPPEND
    b.eq    63f
    cmp     w26, #PSH_R_BOTHAPPEND
    b.eq    63f
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    mov     x1, x27
    mov     w2, w25
    stp     x23, x25, [sp, #-16]!
    bl      fs_write_path
    ldp     x23, x25, [sp], #16
    cbnz    w0, 64f
    b       61b
63: // acrescentar: ler existente (ate 32KiB) + novo
    bl      psh_stdin_pool_buf
    mov     x28, x0
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    mov     x1, x28
    mov     w2, #(PISH_CAP_SIZE - 1)
    stp     x23, x25, [sp, #-16]!
    bl      fs_read_path
    ldp     x23, x25, [sp], #16
    cmp     w0, #0
    b.ge    631f
    mov     w0, #0                  // nao existe: criar
631:mov     x1, x0                  // len antigo
    adrp    x0, psh_append_old_len
    add     x0, x0, :lo12:psh_append_old_len
    str     x1, [x0]
    add     x2, x1, x25
    mov     x9, #PISH_CAP_SIZE
    cmp     x2, x9
    b.le    632f
    adrp    x0, psh_str_append_big
    add     x0, x0, :lo12:psh_str_append_big
    bl      psh_eprint
    mov     w24, #1
    b       61b
632:add     x0, x28, x1
    mov     x1, x27
    mov     x2, x25
    stp     x23, x25, [sp, #-16]!
    bl      psh_memcpy
    ldp     x23, x25, [sp], #16
    // total = antigo + novo: recalcular antigo via strlen?
    // (binario pode ter NUL; guardar antes)
    b       633f
64: adrp    x0, psh_str_pish_colon
    add     x0, x0, :lo12:psh_str_pish_colon
    bl      psh_eprint
    mov     x0, x28
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    bl      psh_fs_err_text
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    mov     w24, #1
    b       61b
633:adrp    x0, psh_append_old_len
    add     x0, x0, :lo12:psh_append_old_len
    ldr     x0, [x0]
    add     x2, x0, x25
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    mov     x1, x28
    mov     w2, w2
    stp     x23, x25, [sp, #-16]!
    bl      fs_write_path
    ldp     x23, x25, [sp], #16
    cbnz    w0, 64b
    b       61b
62: ldr     x23, [sp, #8]
621:cbz     x23, 7f
    bl      psh_stdin_pop
    sub     x23, x23, #1
    b       621b
7:  add     sp, sp, #512
    mov     w0, w24
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// psh_assign_prefix_push/pop: x0=assigns w1=n
// Guarda valores antigos em psh_assign_save (8 x 208)
psh_assign_prefix_push:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     w21, #0
1:  cmp     w21, w20
    b.ge    9f
    mov     x0, #544
    mul     x0, x21, x0
    add     x22, x19, x0            // assign
    mov     x0, #208
    mul     x0, x21, x0
    adrp    x1, psh_assign_save
    add     x1, x1, :lo12:psh_assign_save
    add     x0, x0, x1
    mov     x1, x22
    mov     w2, #32
    stp     x21, x20, [sp, #-16]!
    bl      psh_strcpy_lim
    ldp     x21, x20, [sp], #16
    mov     x0, x22
    bl      psh_var_find
    mov     x1, #208
    mul     x1, x21, x1
    adrp    x2, psh_assign_save
    add     x2, x2, :lo12:psh_assign_save
    add     x1, x1, x2
    cbz     x0, 2f
    mov     w2, #1
    str     w2, [x1, #192]
    add     x0, x0, #32
    add     x1, x1, #32
    mov     w2, #160
    stp     x21, x20, [sp, #-16]!
    // strcpy_lim(dst=x1,src=x0): trocar
    mov     x3, x0
    mov     x0, x1
    mov     x1, x3
    bl      psh_strcpy_lim
    ldp     x21, x20, [sp], #16
    b       3f
2:  str     wzr, [x1, #192]
3:  mov     x0, x22
    add     x1, x22, #32
    mov     w2, #1                   // exportado p/ comando
    stp     x21, x20, [sp, #-16]!
    bl      psh_var_set
    ldp     x21, x20, [sp], #16
    add     w21, w21, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_assign_prefix_pop:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w20, w1
    mov     w21, #0
1:  cmp     w21, w20
    b.ge    9f
    mov     x0, #208
    mul     x0, x21, x0
    adrp    x1, psh_assign_save
    add     x1, x1, :lo12:psh_assign_save
    add     x22, x0, x1
    ldr     w0, [x22, #192]
    cbz     w0, 2f
    mov     x0, x22
    add     x1, x22, #32
    mov     w2, #-1
    stp     x21, x20, [sp, #-16]!
    bl      psh_var_set
    ldp     x21, x20, [sp], #16
    b       3f
2:  mov     x0, x22
    stp     x21, x20, [sp, #-16]!
    bl      psh_var_unset
    ldp     x21, x20, [sp], #16
3:  add     w21, w21, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// psh_dispatch: argv piscina atual -> w0=codigo
psh_dispatch:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    bl      psh_argc_cur
    mov     w19, w0
    cbz     w19, 90f
    bl      psh_argv_base
    mov     x20, x0
    ldr     x21, [x20]              // nome comando
    // funcao?
    mov     x0, x21
    bl      psh_func_find
    cbz     x0, 1f
    mov     x0, x19
    mov     x1, x20
    bl      psh_call_function
    b       99f
1:  // builtin?
    adrp    x22, psh_builtins
    add     x22, x22, :lo12:psh_builtins
2:  ldr     x0, [x22]
    cbz     x0, 3f
    mov     x1, x21
    stp     x22, x20, [sp, #-16]!
    bl      psh_streq
    ldp     x22, x20, [sp], #16
    cbnz    w0, 21f
    add     x22, x22, #24
    b       2b
21: ldr     x0, [x22, #8]           // handler
    mov     w1, w19
    mov     x2, x20
    // handler(w0=argc,x1=argv): preparar
    mov     x23, x0
    mov     w0, w19
    mov     x1, x20
    blr     x23
    b       99f
3:  // script .pish ou caminho?
    mov     x0, x21
    adrp    x1, psh_str_pish_ext
    add     x1, x1, :lo12:psh_str_pish_ext
    bl      psh_endswith
    cbnz    w0, 31f
    mov     x0, x21
    mov     x1, #'/'
    bl      psh_strchr
    cbz     x0, 4f
31: mov     x0, x21
    bl      psh_exists
    cbz     w0, 32f
    mov     x0, x21
    bl      psh_is_dir
    cbnz    w0, 33f
    // .pia por caminho: abrir app
    mov     x0, x21
    adrp    x1, psh_str_pia_ext
    add     x1, x1, :lo12:psh_str_pia_ext
    bl      psh_endswith
    cbnz    w0, 34f
    mov     x0, x21
    mov     w1, w19
    mov     x2, x20
    bl      psh_run_script_argv
    b       99f
32: adrp    x0, psh_str_pish_colon
    add     x0, x0, :lo12:psh_str_pish_colon
    bl      psh_eprint
    mov     x0, x21
    bl      psh_eprint
    adrp    x0, psh_str_no_such
    add     x0, x0, :lo12:psh_str_no_such
    bl      psh_eprint
    mov     w0, #127
    b       99f
33: adrp    x0, psh_str_pish_colon
    add     x0, x0, :lo12:psh_str_pish_colon
    bl      psh_eprint
    mov     x0, x21
    bl      psh_eprint
    adrp    x0, psh_str_is_dir
    add     x0, x0, :lo12:psh_str_is_dir
    bl      psh_eprint
    mov     w0, #126
    b       99f
34: mov     x0, x21
    bl      psh_open_app_path
    b       99f
4:  // app de fabrica pelo nome curto?
    mov     x0, x21
    bl      psh_app_id_by_name
    cmp     w0, #0
    b.lt    5f
    bl      app_raise
    mov     w0, #0
    b       99f
5:  // gancho legado da shell serie antiga?
    adrp    x0, pish_legacy_cb
    add     x0, x0, :lo12:pish_legacy_cb
    ldr     x0, [x0]
    cbz     x0, 6f
    // reconstruir linha argv junto
    adrp    x22, psh_legacy_line
    add     x22, x22, :lo12:psh_legacy_line
    strb    wzr, [x22]
    mov     w23, #0
51: cmp     w23, w19
    b.ge    52f
    cbz     w23, 511f
    mov     x0, x22
    adrp    x1, psh_str_space
    add     x1, x1, :lo12:psh_str_space
    mov     w2, #1024
    stp     x23, x20, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x23, x20, [sp], #16
511:mov     x0, x22
    ldr     x1, [x20, w23, uxtw #3]
    mov     w2, #1024
    stp     x23, x20, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x23, x20, [sp], #16
    add     w23, w23, #1
    b       51b
52: mov     x0, x22
    adrp    x1, pish_legacy_cb
    add     x1, x1, :lo12:pish_legacy_cb
    ldr     x1, [x1]
    blr     x1
    cbz     w0, 6f
    sub     w0, w0, #1              // tratou: codigo+1
    b       99f
6:  adrp    x0, psh_str_pish_colon
    add     x0, x0, :lo12:psh_str_pish_colon
    bl      psh_eprint
    mov     x0, x21
    bl      psh_eprint
    adrp    x0, psh_str_cmd_not_found
    add     x0, x0, :lo12:psh_str_cmd_not_found
    bl      psh_eprint
    mov     x0, x21
    bl      psh_suggest
    mov     w0, #127
    b       99f
90: mov     w0, #0
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_strchr:                         // x0=str w1=char -> x0 ou 0
1:  ldrb    w2, [x0]
    cbz     w2, 9f
    cmp     w2, w1
    b.eq    8f
    add     x0, x0, #1
    b       1b
9:  mov     x0, #0
8:  ret

// psh_suggest: x0=nome desconhecido; sugere builtin parecido
psh_suggest:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    adrp    x20, psh_builtins
    add     x20, x20, :lo12:psh_builtins
1:  ldr     x21, [x20]
    cbz     x21, 9f
    // prefixo comum >=2 ou distancia simples
    mov     x0, x19
    mov     x1, x21
    bl      psh_common_prefix
    cmp     w0, #2
    b.ge    8f
    add     x20, x20, #24
    b       1b
8:  adrp    x0, psh_str_suggest1
    add     x0, x0, :lo12:psh_str_suggest1
    bl      psh_eprint
    mov     x0, x21
    bl      psh_eprint
    adrp    x0, psh_str_suggest2
    add     x0, x0, :lo12:psh_str_suggest2
    bl      psh_eprint
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_common_prefix:                  // x0=a x1=b -> w0=len comum
    mov     w2, #0
1:  ldrb    w3, [x0, x2]
    cbz     w3, 9f
    ldrb    w4, [x1, x2]
    cmp     w3, w4
    b.ne    9f
    add     w2, w2, #1
    b       1b
9:  mov     w0, w2
    ret

// psh_call_function: w0=argc x1=argv (argv[0]=nome)
psh_call_function:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     x20, x1
    ldr     x0, [x20]
    bl      psh_func_find
    mov     x21, x0
    sub     sp, sp, #96             // posicionais guardados
    mov     x0, sp
    bl      psh_pos_save
    mov     w0, w19
    mov     x1, x20
    bl      psh_pos_set
    adrp    x0, psh_local_depth
    add     x0, x0, :lo12:psh_local_depth
    ldr     w22, [x0]               // marca locals
    adrp    x0, psh_func_depth
    add     x0, x0, :lo12:psh_func_depth
    ldr     w0, [x0]
    add     w0, w0, #1
    adrp    x1, psh_func_depth
    add     x1, x1, :lo12:psh_func_depth
    str     w0, [x1]
    add     x0, x21, #32
    bl      psh_exec_text_cstr
    mov     w23, w0
    adrp    x0, psh_flow
    add     x0, x0, :lo12:psh_flow
    ldr     w0, [x0]
    cmp     w0, #3                  // return
    b.ne    1f
    adrp    x0, psh_flow
    add     x0, x0, :lo12:psh_flow
    str     wzr, [x0]
    adrp    x0, psh_return_status
    add     x0, x0, :lo12:psh_return_status
    ldr     w23, [x0]
1:  // repor locals ate marca
    mov     w0, w22
    bl      psh_local_restore_to
    adrp    x0, psh_func_depth
    add     x0, x0, :lo12:psh_func_depth
    ldr     w0, [x0]
    sub     w0, w0, #1
    adrp    x1, psh_func_depth
    add     x1, x1, :lo12:psh_func_depth
    str     w0, [x1]
    mov     x0, sp
    bl      psh_pos_restore
    add     sp, sp, #96
    mov     w0, w23
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// Locais: pilha de entradas 208 B {nome,valor,definida@192}
psh_local_push:                     // x0=nome
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    adrp    x0, psh_local_depth
    add     x0, x0, :lo12:psh_local_depth
    ldr     w20, [x0]
    cmp     w20, #32
    b.ge    9f
    mov     x0, #208
    mul     x0, x20, x0
    adrp    x1, psh_local_stack
    add     x1, x1, :lo12:psh_local_stack
    add     x21, x0, x1
    mov     x0, x21
    mov     x1, x19
    mov     w2, #32
    bl      psh_strcpy_lim
    mov     x0, x19
    bl      psh_var_find
    cbz     x0, 1f
    mov     w1, #1
    str     w1, [x21, #192]
    add     x0, x0, #32
    add     x1, x21, #32
    mov     w2, #160
    mov     x3, x0
    mov     x0, x1
    mov     x1, x3
    bl      psh_strcpy_lim
    b       2f
1:  str     wzr, [x21, #192]
2:  add     w20, w20, #1
    adrp    x0, psh_local_depth
    add     x0, x0, :lo12:psh_local_depth
    str     w20, [x0]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_local_restore_to:               // w0=marca
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
1:  adrp    x0, psh_local_depth
    add     x0, x0, :lo12:psh_local_depth
    ldr     w20, [x0]
    cmp     w20, w19
    b.le    9f
    sub     w20, w20, #1
    adrp    x0, psh_local_depth
    add     x0, x0, :lo12:psh_local_depth
    str     w20, [x0]
    mov     x0, #208
    mul     x0, x20, x0
    adrp    x1, psh_local_stack
    add     x1, x1, :lo12:psh_local_stack
    add     x21, x0, x1
    ldr     w0, [x21, #192]
    cbz     w0, 2f
    mov     x0, x21
    add     x1, x21, #32
    mov     w2, #-1
    bl      psh_var_set
    b       1b
2:  mov     x0, x21
    bl      psh_var_unset
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// psh_run_script_argv: x0=caminho w1=argc x2=argv
psh_run_script_argv:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    mov     x0, x19
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    bl      psh_resolve
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_script_buf
    add     x1, x1, :lo12:psh_script_buf
    mov     w2, #(PISH_CAP_SIZE - 1)
    bl      fs_read_path
    cmp     w0, #0
    b.ge    1f
    adrp    x0, psh_str_pish_colon
    add     x0, x0, :lo12:psh_str_pish_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    bl      psh_fs_err_text
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    mov     w0, #127
    b       99f
1:  adrp    x1, psh_script_buf
    add     x1, x1, :lo12:psh_script_buf
    strb    wzr, [x1, x0]
    sub     sp, sp, #96
    mov     x0, sp
    bl      psh_pos_save
    mov     w0, w20
    mov     x1, x21
    bl      psh_pos_set
    adrp    x0, psh_script_buf
    add     x0, x0, :lo12:psh_script_buf
    bl      psh_exec_text_cstr
    mov     w22, w0
    adrp    x0, psh_flow
    add     x0, x0, :lo12:psh_flow
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    2f
    adrp    x0, psh_flow
    add     x0, x0, :lo12:psh_flow
    str     wzr, [x0]
    adrp    x0, psh_return_status
    add     x0, x0, :lo12:psh_return_status
    ldr     w22, [x0]
2:  mov     x0, sp
    bl      psh_pos_restore
    add     sp, sp, #96
    mov     w0, w22
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// pish_run_script: x0=caminho -> w0 (API; sem argumentos)
pish_run_script:
    stp     x19, x30, [sp, #-32]!
    mov     x19, x0
    bl      pish_init
    mov     x0, x19
    sub     sp, sp, #16
    str     x19, [sp]
    mov     w1, #1
    mov     x2, sp
    bl      psh_run_script_argv
    add     sp, sp, #16
    ldp     x19, x30, [sp], #32
    ret

// ---------- jobs (cooperativos, sem processos Unix) ----------
// Entrada: cmd[512] estado@512 id@516 pid@520 codigo@524
// prazo_ms@528 duracao_ms@536 notificado@544
psh_job_create:                     // x0=ptr x1=len -> w0=0/1
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     w21, #0
1:  cmp     w21, #PISH_JOB_N
    b.ge    90f
    mov     x0, #PISH_JOB_SIZE
    mul     x0, x21, x0
    adrp    x1, psh_jobs
    add     x1, x1, :lo12:psh_jobs
    add     x22, x0, x1
    ldr     w0, [x22, #512]
    cbz     w0, 2f
    cmp     w0, #PISH_JOB_DONE
    b.eq    2f
    add     w21, w21, #1
    b       1b
2:  mov     x9, #511
2:  cmp     x20, x9
    b.le    21f
    mov     x20, #511
21: mov     x0, x22
    mov     x1, x19
    mov     x2, x20
    bl      psh_memcpy
    strb    wzr, [x22, x20]
    // id = menor livre 1..
    mov     w23, #1
22: mov     w24, #0
221:cmp     w24, #PISH_JOB_N
    b.ge    23f
    mov     x0, #PISH_JOB_SIZE
    mul     x0, x24, x0
    adrp    x1, psh_jobs
    add     x1, x1, :lo12:psh_jobs
    add     x0, x0, x1
    cmp     x0, x22
    b.eq    222f
    ldr     w0, [x0, #516]
    cmp     w0, w23
    b.eq    223f
222:add     w24, w24, #1
    b       221b
223:add     w23, w23, #1
    b       22b
23: str     w23, [x22, #516]
    adrp    x0, psh_job_seq
    add     x0, x0, :lo12:psh_job_seq
    ldr     w0, [x0]
    add     w0, w0, #1
    adrp    x1, psh_job_seq
    add     x1, x1, :lo12:psh_job_seq
    str     w0, [x1]
    add     w0, w0, #100
    str     w0, [x22, #520]
    adrp    x1, psh_last_bg_pid
    add     x1, x1, :lo12:psh_last_bg_pid
    str     w0, [x1]
    str     wzr, [x22, #524]
    str     wzr, [x22, #544]
    // sleep N em fundo corre por prazo; resto fica em fila
    mov     x0, x22
    bl      psh_job_sleep_ms        // x0=ms ou -1
    cmp     x0, #0
    b.lt    3f
    str     x0, [x22, #536]
    stp     x22, x23, [sp, #-16]!
    bl      psh_now_ms
    ldp     x22, x23, [sp], #16
    ldr     x1, [x22, #536]
    add     x0, x0, x1
    str     x0, [x22, #528]
    mov     w0, #PISH_JOB_RUNNING
    str     w0, [x22, #512]
    b       4f
3:  mov     w0, #PISH_JOB_QUEUED
    str     w0, [x22, #512]
4:  adrp    x0, psh_interactive
    add     x0, x0, :lo12:psh_interactive
    ldr     w0, [x0]
    cbz     w0, 8f
    mov     w0, #'['
    bl      pish_eputc
    ldr     w0, [x22, #516]
    bl      psh_eprint_dec
    adrp    x0, psh_str_job_created
    add     x0, x0, :lo12:psh_str_job_created
    bl      psh_eprint
    ldr     w0, [x22, #520]
    bl      psh_eprint_dec
    mov     w0, #'\n'
    bl      pish_eputc
8:  mov     w0, #0
    b       99f
90: adrp    x0, psh_str_jobs_full
    add     x0, x0, :lo12:psh_str_jobs_full
    bl      psh_eprint
    mov     w0, #1
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_eprint_dec:                     // x0=valor -> stderr
    stp     x19, x30, [sp, #-48]!
    mov     x1, sp
    add     x1, x1, #16
    bl      psh_fmt_i64
    add     x0, sp, #16
    bl      psh_eprint
    ldp     x19, x30, [sp], #48
    ret

// psh_job_sleep_ms: x0=cmd -> x0=ms se "sleep N" simples, -1
psh_job_sleep_ms:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    adrp    x1, psh_str_sleep_sp
    add     x1, x1, :lo12:psh_str_sleep_sp
    bl      psh_startswith
    cbz     w0, 9f
    add     x0, x19, #6
    bl      psh_parse_duration_ms
    b       8f
9:  mov     x0, #-1
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// psh_parse_duration_ms: x0=str -> x0=ms ou -1
// N[.frac][s|m|h|d]
psh_parse_duration_ms:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
1:  ldrb    w0, [x19]
    cmp     w0, #' '
    b.ne    2f
    add     x19, x19, #1
    b       1b
2:  mov     x0, x19
    bl      psh_parse_i64
    cbz     w2, 9f
    mov     x20, x0                 // segundos inteiros
    mov     x19, x1
    mov     x21, #0                 // ms fracao
    ldrb    w0, [x19]
    cmp     w0, #'.'
    b.ne    3f
    add     x19, x19, #1
    mov     x22, #100
21: ldrb    w0, [x19]
    bl      psh_is_digit
    cbz     w0, 3f
    ldrb    w0, [x19]
    sub     w0, w0, #'0'
    mul     x0, x0, x22
    add     x21, x21, x0
    mov     x0, #10
    udiv    x22, x22, x0
    add     x19, x19, #1
    b       21b
3:  mov     x0, #1000
    madd    x20, x20, x0, x21
    ldrb    w0, [x19]
    cmp     w0, #'s'
    b.eq    8f
    cmp     w0, #'m'
    b.ne    31f
    mov     x0, #60
    mul     x20, x20, x0
    b       8f
31: cmp     w0, #'h'
    b.ne    32f
    mov     x0, #3600
    mul     x20, x20, x0
    b       8f
32: cmp     w0, #'d'
    b.ne    8f
    movz    x0, #20864
    movk    x0, #1, lsl #16
    mul     x20, x20, x0
8:  mov     x0, x20
    b       7f
9:  mov     x0, #-1
7:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// psh_job_find: x0=espec ("%1", "1", pid) -> x0=entrada ou 0
psh_job_find:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    ldrb    w0, [x19]
    cmp     w0, #'%'
    b.ne    1f
    add     x19, x19, #1
    ldrb    w0, [x19]
    cmp     w0, #'+'
    b.eq    2f
    cmp     w0, #'%'
    b.ne    1f
2:  // %% / %+ = job mais recente
    mov     x20, #0
    mov     w21, #0
21: cmp     w21, #PISH_JOB_N
    b.ge    29f
    mov     x0, #PISH_JOB_SIZE
    mul     x0, x21, x0
    adrp    x1, psh_jobs
    add     x1, x1, :lo12:psh_jobs
    add     x0, x0, x1
    ldr     w1, [x0, #512]
    cbz     w1, 22f
    cmp     w1, #PISH_JOB_DONE
    b.eq    22f
    mov     x20, x0
22: add     w21, w21, #1
    b       21b
29: mov     x0, x20
    b       99f
1:  mov     x0, x19
    bl      psh_parse_i64
    cbz     w2, 90f
    mov     x20, x0
    mov     w21, #0
11: cmp     w21, #PISH_JOB_N
    b.ge    90f
    mov     x0, #PISH_JOB_SIZE
    mul     x0, x21, x0
    adrp    x1, psh_jobs
    add     x1, x1, :lo12:psh_jobs
    add     x22, x0, x1
    ldr     w0, [x22, #512]
    cbz     w0, 12f
    ldr     w0, [x22, #516]
    cmp     w0, w20
    b.eq    13f
    ldr     w0, [x22, #520]
    cmp     w0, w20
    b.eq    13f
12: add     w21, w21, #1
    b       11b
13: mov     x0, x22
    b       99f
90: mov     x0, #0
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_job_notify:                     // x0=entrada
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    mov     w0, #'['
    bl      pish_eputc
    ldr     w0, [x19, #516]
    bl      psh_eprint_dec
    adrp    x0, psh_str_job_plus
    add     x0, x0, :lo12:psh_str_job_plus
    bl      psh_eprint
    ldr     w0, [x19, #524]
    cbz     w0, 1f
    adrp    x0, psh_str_job_exit
    add     x0, x0, :lo12:psh_str_job_exit
    bl      psh_eprint
    ldr     w0, [x19, #524]
    bl      psh_eprint_dec
    b       2f
1:  adrp    x0, psh_str_job_done
    add     x0, x0, :lo12:psh_str_job_done
    bl      psh_eprint
2:  adrp    x0, psh_str_tab
    add     x0, x0, :lo12:psh_str_tab
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    mov     w0, #1
    str     w0, [x19, #544]
    ldp     x19, x30, [sp], #16
    ret

// pish_jobs_poll: avanca jobs; devolve n concluidos agora
pish_jobs_poll:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, #0                 // i
    mov     w20, #0                 // concluidos
1:  cmp     w19, #PISH_JOB_N
    b.ge    9f
    mov     x0, #PISH_JOB_SIZE
    mul     x0, x19, x0
    adrp    x1, psh_jobs
    add     x1, x1, :lo12:psh_jobs
    add     x21, x0, x1
    ldr     w0, [x21, #512]
    cmp     w0, #PISH_JOB_RUNNING
    b.eq    2f
    cmp     w0, #PISH_JOB_QUEUED
    b.eq    3f
    b       8f
2:  bl      psh_now_ms
    ldr     x1, [x21, #528]
    cmp     x0, x1
    b.lt    8f
    mov     w0, #PISH_JOB_DONE
    str     w0, [x21, #512]
    str     wzr, [x21, #524]
    add     w20, w20, #1
    mov     x0, x21
    stp     x19, x20, [sp, #-16]!
    bl      psh_job_notify
    ldp     x19, x20, [sp], #16
    b       8f
3:  // fila cooperativa: executar agora
    mov     w0, #PISH_JOB_RUNNING
    str     w0, [x21, #512]
    mov     x0, x21
    stp     x19, x20, [sp, #-16]!
    bl      psh_exec_text_cstr
    ldp     x19, x20, [sp], #16
    mov     x1, #PISH_JOB_SIZE
    mul     x1, x19, x1
    adrp    x2, psh_jobs
    add     x2, x2, :lo12:psh_jobs
    add     x21, x1, x2
    str     w0, [x21, #524]
    mov     w0, #PISH_JOB_DONE
    str     w0, [x21, #512]
    add     w20, w20, #1
    mov     x0, x21
    stp     x19, x20, [sp, #-16]!
    bl      psh_job_notify
    ldp     x19, x20, [sp], #16
8:  add     w19, w19, #1
    b       1b
9:  mov     w0, w20
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_wait_ms: x0=ms -> w0=0 fim, 130 Ctrl+C, 148 Ctrl+Z
// Bombeia rede/teclado (hook GUI ou UART).
psh_wait_ms:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    bl      psh_now_ms
    add     x20, x0, x19            // prazo
1:  bl      psh_poll_key
    cmp     w0, #0
    b.lt    2f
    bl      psh_check_interrupt_key
    cmp     w0, #1
    b.eq    3f
    cmp     w0, #2
    b.eq    4f
    // outra tecla durante espera: guardar p/ editor? descartar
2:  bl      psh_now_ms
    cmp     x0, x20
    b.ge    8f
    // pausa curta sem busy-loop total: girar com net_poll
    mov     x21, #2000
21: subs    x21, x21, #1
    b.ne    21b
    b       1b
3:  // manter psh_interrupt_flag: a lista para (Ctrl+C)
    mov     w0, #130
    b       9f
4:  adrp    x0, psh_suspend_flag
    add     x0, x0, :lo12:psh_suspend_flag
    str     wzr, [x0]
    bl      psh_now_ms
    sub     x0, x20, x0
    cmp     x0, #0
    b.ge    41f
    mov     x0, #0
41: adrp    x1, psh_wait_remaining
    add     x1, x1, :lo12:psh_wait_remaining
    str     x0, [x1]
    mov     w0, #148
    b       9f
8:  mov     w0, #0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// psh_job_wait: x0=entrada -> w0=codigo (fg/wait)
psh_job_wait:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
1:  ldr     w0, [x19, #512]
    cmp     w0, #PISH_JOB_DONE
    b.eq    8f
    cmp     w0, #PISH_JOB_QUEUED
    b.eq    2f
    cmp     w0, #PISH_JOB_STOPPED
    b.eq    3f
    // running sleep: esperar resto
    bl      psh_now_ms
    ldr     x1, [x19, #528]
    sub     x0, x1, x0
    cmp     x0, #0
    b.le    4f
    bl      psh_wait_ms
    cmp     w0, #130
    b.eq    5f
    cmp     w0, #148
    b.eq    6f
4:  mov     w0, #PISH_JOB_DONE
    str     w0, [x19, #512]
    str     wzr, [x19, #524]
    b       8f
2:  mov     w0, #PISH_JOB_RUNNING
    str     w0, [x19, #512]
    mov     x0, x19
    bl      psh_exec_text_cstr
    str     w0, [x19, #524]
    mov     w0, #PISH_JOB_DONE
    str     w0, [x19, #512]
    b       8f
3:  // parado: fg retoma
    mov     x0, x19
    bl      psh_job_sleep_ms
    cmp     x0, #0
    b.lt    2b
    // retomar sleep com duracao restante guardada
    ldr     x0, [x19, #536]
    str     x0, [x19, #536]
    bl      psh_now_ms
    ldr     x1, [x19, #536]
    add     x0, x0, x1
    str     x0, [x19, #528]
    mov     w0, #PISH_JOB_RUNNING
    str     w0, [x19, #512]
    b       1b
5:  // Ctrl+C em fg: mata job
    mov     w0, #PISH_JOB_DONE
    str     w0, [x19, #512]
    mov     w0, #130
    str     w0, [x19, #524]
    b       8f
6:  // Ctrl+Z: suspender com resto
    bl      psh_now_ms
    ldr     x1, [x19, #528]
    sub     x0, x1, x0
    cmp     x0, #0
    b.ge    61f
    mov     x0, #0
61: str     x0, [x19, #536]
    mov     w0, #PISH_JOB_STOPPED
    str     w0, [x19, #512]
    mov     w0, #148
    b       9f
8:  ldr     w0, [x19, #524]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- apps / open ----------
// Tabela nome curto -> id fabrica (apps.S)
psh_app_id_by_name:                 // x0=nome -> w0=id/-1
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    adrp    x20, psh_app_names
    add     x20, x20, :lo12:psh_app_names
1:  ldr     x0, [x20]
    cbz     x0, 9f
    mov     x1, x19
    stp     x20, x19, [sp, #-16]!
    bl      psh_strieq
    ldp     x20, x19, [sp], #16
    cbnz    w0, 8f
    add     x20, x20, #16
    b       1b
8:  ldr     w0, [x20, #8]
    b       7f
9:  mov     w0, #-1
7:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// psh_open_app_path: x0=caminho .pia -> w0=codigo
psh_open_app_path:
    stp     x19, x30, [sp, #-32]!
    mov     x19, x0
    bl      psh_basename
    mov     x1, x0
    adrp    x0, psh_open_name
    add     x0, x0, :lo12:psh_open_name
    mov     w2, #128
    bl      psh_strcpy_lim
    // tirar .pia
    adrp    x0, psh_open_name
    add     x0, x0, :lo12:psh_open_name
    bl      psh_strlen
    cmp     x0, #4
    b.lt    1f
    sub     x0, x0, #4
    adrp    x1, psh_open_name
    add     x1, x1, :lo12:psh_open_name
    strb    wzr, [x1, x0]
1:  adrp    x0, psh_open_name
    add     x0, x0, :lo12:psh_open_name
    bl      pia_wm_open_by_name
    cbnz    w0, 2f
    mov     w0, #0
    b       9f
2:  adrp    x0, psh_str_open_fail
    add     x0, x0, :lo12:psh_str_open_fail
    bl      psh_eprint
    mov     w0, #1
9:  ldp     x19, x30, [sp], #32
    ret

// ---------- ping ----------
// Gancho p/ net.S: echo reply recebido
pish_icmp_notify:                   // w0=id w1=seq x2=src
    adrp    x3, psh_icmp_id
    add     x3, x3, :lo12:psh_icmp_id
    str     w0, [x3]
    adrp    x3, psh_icmp_seq
    add     x3, x3, :lo12:psh_icmp_seq
    str     w1, [x3]
    adrp    x3, psh_icmp_src
    add     x3, x3, :lo12:psh_icmp_src
    ldr     w4, [x2]
    str     w4, [x3]
    adrp    x3, psh_icmp_got
    add     x3, x3, :lo12:psh_icmp_got
    mov     w4, #1
    str     w4, [x3]
    ret

// ---------- builtins: ajudas ----------
// Assinatura: w0=argc x1=argv -> w0=codigo
psh_usage_err:                      // x0=texto uso -> w0=2
    stp     x29, x30, [sp, #-16]!
    bl      psh_eprint
    mov     w0, #2
    ldp     x29, x30, [sp], #16
    ret

// psh_load_stdin_or_file: x0=caminho ou 0 -> x0=buf x1=len
// w2=0 ok/-1 erro. Sem caminho: stdin atual; interativo sem
// stdin: le do teclado ate Ctrl+D.
psh_get_input:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    cbz     x19, 2f
    mov     x0, x19
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    bl      psh_resolve
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_input_buf
    add     x1, x1, :lo12:psh_input_buf
    mov     w2, #(PISH_CAP_SIZE - 1)
    bl      fs_read_path
    cmp     w0, #0
    b.ge    1f
    mov     w2, #-1
    adrp    x0, psh_input_buf
    add     x0, x0, :lo12:psh_input_buf
    mov     x1, #0
    b       9f
1:  mov     x1, x0
    adrp    x0, psh_input_buf
    add     x0, x0, :lo12:psh_input_buf
    strb    wzr, [x0, x1]
    mov     w2, #0
    b       9f
2:  bl      psh_stdin_cur
    cbnz    x2, 3f
    adrp    x0, psh_interactive
    add     x0, x0, :lo12:psh_interactive
    ldr     w0, [x0]
    cbz     w0, 4f
    bl      psh_read_keyboard_stdin
    b       9f
4:  adrp    x0, psh_input_buf
    add     x0, x0, :lo12:psh_input_buf
    strb    wzr, [x0]
    mov     x1, #0
    mov     w2, #0
    b       9f
3:  // copiar stdin p/ input_buf e consumir
    mov     x19, x0
    mov     x20, x1
    mov     x9, #(PISH_CAP_SIZE - 1)
    cmp     x20, x9
    b.le    31f
    mov     x20, #(PISH_CAP_SIZE - 1)
31: adrp    x0, psh_input_buf
    add     x0, x0, :lo12:psh_input_buf
    mov     x1, x19
    mov     x2, x20
    bl      psh_memcpy
    adrp    x0, psh_input_buf
    add     x0, x0, :lo12:psh_input_buf
    strb    wzr, [x0, x20]
    mov     x0, x20
    bl      psh_stdin_consume
    adrp    x0, psh_input_buf
    add     x0, x0, :lo12:psh_input_buf
    mov     x1, x20
    mov     w2, #0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// Le linhas do teclado (eco) ate Ctrl+D -> input_buf
psh_read_keyboard_stdin:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x19, psh_input_buf
    add     x19, x19, :lo12:psh_input_buf
    mov     x20, #0
1:  bl      psh_poll_key
    cmp     w0, #0
    b.lt    1b
    cmp     w0, #4                  // Ctrl+D
    b.eq    8f
    cmp     w0, #3                  // Ctrl+C
    b.eq    7f
    cmp     w0, #13
    b.ne    2f
    mov     w0, #10
2:  mov     x9, #(PISH_CAP_SIZE - 2)
2:  cmp     x20, x9
    b.ge    1b
    strb    w0, [x19, x20]
    add     x20, x20, #1
    bl      pish_putc
    b       1b
7:  adrp    x0, psh_interrupt_flag
    add     x0, x0, :lo12:psh_interrupt_flag
    mov     w1, #1
    str     w1, [x0]
8:  strb    wzr, [x19, x20]
    mov     x0, x19
    mov     x1, x20
    mov     w2, #0
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// psh_print_size_human: x0=bytes (ex.: 1.5M, 300K, 42)
psh_print_size_human:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    cmp     x19, #1024
    b.ge    1f
    mov     x0, x19
    bl      psh_print_dec
    b       9f
1:  mov     x20, #0                 // indice unidade
    mov     x1, x19
11: mov     x9, #10240
11: cmp     x1, x9
    b.lt    2f
    lsr     x1, x1, #10
    add     x20, x20, #1
    cmp     x20, #4
    b.lt    11b
2:  // valor com 1 casa: x19 / 1024^(x20+1)
    mov     x1, #1024
    mov     x2, x20
21: cbz     x2, 22f
    lsl     x1, x1, #10
    sub     x2, x2, #1
    b       21b
22: udiv    x0, x19, x1
    bl      psh_print_dec
    mov     w0, #'.'
    bl      pish_putc
    // resto *10 / divisor
    mov     x1, #1024
    mov     x2, x20
23: cbz     x2, 24f
    lsl     x1, x1, #10
    sub     x2, x2, #1
    b       23b
24: udiv    x0, x19, x1
    msub    x0, x0, x1, x19
    mov     x2, #10
    mul     x0, x0, x2
    udiv    x0, x0, x1
    bl      psh_print_dec
    adrp    x0, psh_size_units
    add     x0, x0, :lo12:psh_size_units
    ldrb    w0, [x0, x20]
    bl      pish_putc
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- help / echo / printf ----------
psh_b_help:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    1f
    ldr     x21, [x20, #8]
    adrp    x22, psh_builtins
    add     x22, x22, :lo12:psh_builtins
2:  ldr     x0, [x22]
    cbz     x0, 3f
    mov     x1, x21
    stp     x22, x20, [sp, #-16]!
    bl      psh_streq
    ldp     x22, x20, [sp], #16
    cbnz    w0, 21f
    add     x22, x22, #24
    b       2b
21: ldr     x0, [x22, #16]
    bl      psh_print
    bl      psh_nl
    mov     w0, #0
    b       99f
3:  adrp    x0, psh_str_help_none1
    add     x0, x0, :lo12:psh_str_help_none1
    bl      psh_eprint
    mov     x0, x21
    bl      psh_eprint
    adrp    x0, psh_str_help_none2
    add     x0, x0, :lo12:psh_str_help_none2
    bl      psh_eprint
    mov     w0, #1
    b       99f
1:  adrp    x0, psh_help_text
    add     x0, x0, :lo12:psh_help_text
    bl      psh_print
    mov     w0, #0
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_echo:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #1                 // i
    mov     w22, #1                 // newline
    mov     w23, #0                 // escapes
1:  cmp     w21, w19
    b.ge    5f
    ldr     x0, [x20, w21, uxtw #3]
    ldrb    w0, [x0]
    cmp     w0, #'-'
    b.ne    5f
    ldr     x0, [x20, w21, uxtw #3]
    ldrb    w0, [x0, #1]
    cbz     w0, 5f
    // so -n -e -E combinados
    mov     x24, x0
    ldr     x0, [x20, w21, uxtw #3]
    add     x24, x0, #1
    mov     w0, #1                  // valido?
2:  ldrb    w1, [x24]
    cbz     w1, 3f
    cmp     w1, #'n'
    b.eq    21f
    cmp     w1, #'e'
    b.eq    22f
    cmp     w1, #'E'
    b.eq    23f
    mov     w0, #0
    b       3f
21: mov     w22, #0
    b       24f
22: mov     w23, #1
    b       24f
23: mov     w23, #0
24: add     x24, x24, #1
    b       2b
3:  cbz     w0, 5f
    add     w21, w21, #1
    b       1b
5:  mov     w24, #0                 // primeiro?
51: cmp     w21, w19
    b.ge    8f
    cbz     w24, 52f
    mov     w0, #' '
    bl      pish_putc
52: mov     w24, #1
    ldr     x0, [x20, w21, uxtw #3]
    cbz     w23, 53f
    bl      psh_print_escapes
    cmp     w0, #1                  // \c parou
    b.eq    9f
    b       54f
53: bl      psh_print
54: add     w21, w21, #1
    b       51b
8:  cbz     w22, 9f
    bl      psh_nl
9:  mov     w0, #0
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_print_escapes: x0=str -> w0=1 se \c
psh_print_escapes:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
1:  ldrb    w0, [x19]
    cbz     w0, 8f
    cmp     w0, #'\\'
    b.ne    2f
    ldrb    w0, [x19, #1]
    cbz     w0, 2f
    cmp     w0, #'n'
    b.ne    11f
    mov     w0, #10
    b       19f
11: cmp     w0, #'t'
    b.ne    12f
    mov     w0, #9
    b       19f
12: cmp     w0, #'r'
    b.ne    13f
    mov     w0, #13
    b       19f
13: cmp     w0, #'a'
    b.ne    14f
    mov     w0, #7
    b       19f
14: cmp     w0, #'b'
    b.ne    15f
    mov     w0, #8
    b       19f
15: cmp     w0, #'f'
    b.ne    16f
    mov     w0, #12
    b       19f
16: cmp     w0, #'v'
    b.ne    17f
    mov     w0, #11
    b       19f
17: cmp     w0, #'e'
    b.ne    18f
    mov     w0, #27
    b       19f
18: cmp     w0, #'c'
    b.ne    181f
    mov     w0, #1
    b       9f
181:cmp     w0, #'x'
    b.ne    182f
    // \xHH
    mov     w20, #0
    mov     x1, #2
183:mov     x9, #4
183:cmp     x1, x9
    b.ge    184f
    ldrb    w0, [x19, x1]
    cmp     w0, #'0'
    b.lt    184f
    cmp     w0, #'9'
    b.le    185f
    cmp     w0, #'a'
    b.lt    186f
    cmp     w0, #'f'
    b.gt    184f
    sub     w0, w0, #('a' - 10)
    b       187f
186:cmp     w0, #'A'
    b.lt    184f
    cmp     w0, #'F'
    b.gt    184f
    sub     w0, w0, #('A' - 10)
    b       187f
185:sub     w0, w0, #'0'
187:lsl     w20, w20, #4
    orr     w20, w20, w0
    add     x1, x1, #1
    b       183b
184:mov     w0, w20
    bl      pish_putc
    add     x19, x19, x1
    b       1b
182:cmp     w0, #'0'
    b.ne    19f
    // \0NNN octal
    mov     w20, #0
    mov     x1, #1
188:mov     x9, #5
188:cmp     x1, x9
    b.ge    189f
    ldrb    w0, [x19, x1]
    cmp     w0, #'0'
    b.lt    189f
    cmp     w0, #'7'
    b.gt    189f
    sub     w0, w0, #'0'
    lsl     w20, w20, #3
    orr     w20, w20, w0
    add     x1, x1, #1
    b       188b
189:mov     w0, w20
    bl      pish_putc
    add     x19, x19, x1
    b       1b
19: bl      pish_putc
    add     x19, x19, #2
    b       1b
2:  bl      pish_putc
    add     x19, x19, #1
    b       1b
8:  mov     w0, #0
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// psh_fmt_dec: x0=str decimal x1=buf w2=prec(-1=6) -> buf
// Sem float: parte inteira u64 + fracao escalada, arredonda.
psh_fmt_dec:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // cursor
    mov     x20, x1                 // buf
    mov     w21, w2                 // prec
    cmp     w21, #0
    b.ge    1f
    mov     w21, #6
1:  cmp     w21, #9
    b.le    2f
    mov     w21, #9
2:  mov     w22, #0                 // sinal
    ldrb    w0, [x19]
    cmp     w0, #'-'
    b.ne    3f
    mov     w22, #1
    add     x19, x19, #1
    b       4f
3:  cmp     w0, #'+'
    b.ne    4f
    add     x19, x19, #1
4:  mov     x23, #0                 // parte inteira
41: ldrb    w0, [x19]
    cmp     w0, #'0'
    b.lt    5f
    cmp     w0, #'9'
    b.gt    5f
    sub     w0, w0, #'0'
    mov     x1, #10
    madd    x23, x23, x1, x0
    add     x19, x19, #1
    b       41b
5:  mov     x24, #0                 // fracao escalada
    mov     w25, #0                 // digitos lidos
    ldrb    w0, [x19]
    cmp     w0, #'.'
    b.ne    7f
    add     x19, x19, #1
51: cmp     w25, w21
    b.ge    6f
    ldrb    w0, [x19]
    cmp     w0, #'0'
    b.lt    52f
    cmp     w0, #'9'
    b.gt    52f
    sub     w0, w0, #'0'
    add     x19, x19, #1
    b       53f
52: mov     w0, #0
53: mov     x1, #10
    madd    x24, x24, x1, x0
    add     w25, w25, #1
    b       51b
6:  // arredondar pelo proximo digito
    ldrb    w0, [x19]
    cmp     w0, #'5'
    b.lt    7f
    cmp     w0, #'9'
    b.gt    7f
    add     x24, x24, #1
    // carry se fracao == 10^prec
    mov     x0, #1
    mov     w1, #0
61: cmp     w1, w21
    b.ge    62f
    mov     x2, #10
    mul     x0, x0, x2
    add     w1, w1, #1
    b       61b
62: cmp     x24, x0
    b.lt    7f
    mov     x24, #0
    add     x23, x23, #1
7:  // preencher fracao se prec > digitos (sem ponto)
71: cmp     w25, w21
    b.ge    8f
    mov     x1, #10
    mul     x24, x24, x1
    add     w25, w25, #1
    b       71b
8:  mov     x26, x20                // cursor saida
    cbz     w22, 81f
    mov     w0, #'-'
    strb    w0, [x26], #1
81: mov     x0, x23
    mov     x1, x26
    bl      psh_fmt_u64
    add     x26, x26, x0
    cbz     w21, 9f
    mov     w0, #'.'
    strb    w0, [x26], #1
    // fracao com zeros a esquerda: divisor 10^(prec-1)
    mov     x0, #1
    mov     w1, #1
82: cmp     w1, w21
    b.ge    83f
    mov     x2, #10
    mul     x0, x0, x2
    add     w1, w1, #1
    b       82b
83: mov     x25, x0                 // divisor
84: cbz     x25, 9f
    udiv    x0, x24, x25
    msub    x24, x0, x25, x24
    add     w0, w0, #'0'
    strb    w0, [x26], #1
    mov     x1, #10
    udiv    x25, x25, x1
    b       84b
9:  strb    wzr, [x26]
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

psh_b_printf:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    90f
    ldr     x21, [x20, #8]          // formato
    mov     w22, #2                 // proximo arg
    mov     w23, #0                 // voltas formato
1:  mov     x24, x21
    mov     w0, #0                  // consumiu arg nesta volta?
    str     w0, [sp, #88]
2:  ldrb    w0, [x24]
    cbz     w0, 5f
    cmp     w0, #'\\'
    b.ne    21f
    // escape simples no formato
    sub     sp, sp, #16
    ldrb    w0, [x24]
    strb    w0, [sp]
    ldrb    w0, [x24, #1]
    strb    w0, [sp, #1]
    strb    wzr, [sp, #2]
    mov     x0, sp
    bl      psh_print_escapes
    add     sp, sp, #16
    add     x24, x24, #2
    b       2b
21: cmp     w0, #'%'
    b.ne    22f
    ldrb    w0, [x24, #1]
    cmp     w0, #'%'
    b.ne    23f
    mov     w0, #'%'
    bl      pish_putc
    add     x24, x24, #2
    b       2b
23: // especificacao: %[-0][largura][.prec]conv
    add     x24, x24, #1
    mov     w0, #0
    str     w0, [sp, #92]           // flags: 1 esq 2 zero
231:ldrb    w0, [x24]
    cmp     w0, #'-'
    b.ne    232f
    ldr     w0, [sp, #92]
    orr     w0, w0, #1
    str     w0, [sp, #92]
    add     x24, x24, #1
    b       231b
232:cmp     w0, #'0'
    b.ne    233f
    ldr     w0, [sp, #92]
    orr     w0, w0, #2
    str     w0, [sp, #92]
    add     x24, x24, #1
    b       231b
233:cmp     w0, #'+'
    b.eq    234f
    cmp     w0, #' '
    b.ne    24f
234:add     x24, x24, #1
    b       231b
24: mov     x0, x24
    bl      psh_parse_i64
    mov     x25, x0                 // largura (x25 livre? salvar)
    mov     x24, x1
    mov     x26, #-1                // precisao
    ldrb    w0, [x24]
    cmp     w0, #'.'
    b.ne    25f
    add     x0, x24, #1
    bl      psh_parse_i64
    mov     x26, x0
    mov     x24, x1
25: ldrb    w27, [x24]
    cbz     w27, 5f
    add     x24, x24, #1
    // argumento
    adrp    x0, psh_empty
    add     x0, x0, :lo12:psh_empty
    cmp     w22, w19
    b.ge    251f
    ldr     x0, [x20, w22, uxtw #3]
    add     w22, w22, #1
    mov     w1, #1
    str     w1, [sp, #88]
251:// formatar em psh_printf_buf
    cmp     w27, #'s'
    b.eq    26f
    cmp     w27, #'b'
    b.eq    26f
    cmp     w27, #'c'
    b.eq    27f
    cmp     w27, #'d'
    b.eq    28f
    cmp     w27, #'i'
    b.eq    28f
    cmp     w27, #'u'
    b.eq    28f
    cmp     w27, #'x'
    b.eq    29f
    cmp     w27, #'X'
    b.eq    29f
    cmp     w27, #'o'
    b.eq    30f
    cmp     w27, #'q'
    b.eq    26f
    cmp     w27, #'f'
    b.eq    31f
    cmp     w27, #'F'
    b.eq    31f
    cmp     w27, #'e'
    b.eq    31f
    cmp     w27, #'g'
    b.eq    31f
    // desconhecido: imprimir literal
    mov     w0, #'%'
    bl      pish_putc
    mov     w0, w27
    bl      pish_putc
    b       2b
26: adrp    x1, psh_printf_buf
    add     x1, x1, :lo12:psh_printf_buf
    mov     w2, #512
    mov     x3, x0
    mov     x0, x1
    mov     x1, x3
    bl      psh_strcpy_lim
    cmp     x26, #0
    b.lt    261f
    adrp    x0, psh_printf_buf
    add     x0, x0, :lo12:psh_printf_buf
    strb    wzr, [x0, x26]
261:b       40f
27: adrp    x1, psh_printf_buf
    add     x1, x1, :lo12:psh_printf_buf
    ldrb    w0, [x0]
    strb    w0, [x1]
    strb    wzr, [x1, #1]
    b       40f
28: bl      psh_parse_i64
    adrp    x1, psh_printf_buf
    add     x1, x1, :lo12:psh_printf_buf
    bl      psh_fmt_i64
    b       40f
29: bl      psh_parse_i64
    mov     x1, x0
    adrp    x0, psh_printf_buf
    add     x0, x0, :lo12:psh_printf_buf
    mov     w2, w27
    bl      psh_fmt_hex
    b       40f
30: bl      psh_parse_i64
    mov     x1, x0
    adrp    x0, psh_printf_buf
    add     x0, x0, :lo12:psh_printf_buf
    bl      psh_fmt_oct
    b       40f
31: adrp    x1, psh_printf_buf
    add     x1, x1, :lo12:psh_printf_buf
    mov     w2, w26
    bl      psh_fmt_dec
40: // largura/preenchimento
    adrp    x0, psh_printf_buf
    add     x0, x0, :lo12:psh_printf_buf
    bl      psh_strlen
    mov     x28, x0
    ldr     w0, [sp, #92]
    tst     w0, #1
    b.ne    41f
    // direita: espacos/zeros antes
    cmp     x28, x25
    b.ge    42f
    sub     x1, x25, x28
    ldr     w0, [sp, #92]
    tst     w0, #2
    mov     w0, #' '
    b.eq    401f
    cmp     w27, #'s'
    b.eq    401f
    mov     w0, #'0'
401:cmp     w0, #'0'
    b.ne    403f
    adrp    x2, psh_printf_buf
    add     x2, x2, :lo12:psh_printf_buf
    ldrb    w3, [x2]
    cmp     w3, #'-'
    b.ne    403f
    // sinal antes dos zeros: -0002.500
    stp     x1, x2, [sp, #-16]!
    mov     w0, #'-'
    bl      pish_putc
    ldp     x1, x2, [sp], #16
    mov     w0, #'0'
    bl      psh_print_repeat
    adrp    x0, psh_printf_buf
    add     x0, x0, :lo12:psh_printf_buf
    add     x0, x0, #1
    bl      psh_print
    b       2b
403:bl      psh_print_repeat
42: adrp    x0, psh_printf_buf
    add     x0, x0, :lo12:psh_printf_buf
    bl      psh_print
    b       2b
41: adrp    x0, psh_printf_buf
    add     x0, x0, :lo12:psh_printf_buf
    bl      psh_print
    cmp     x28, x25
    b.ge    2b
    sub     x1, x25, x28
    mov     w0, #' '
    bl      psh_print_repeat
    b       2b
22: bl      pish_putc
    add     x24, x24, #1
    b       2b
5:  // repetir formato se restam args e consumiu algum
    add     w23, w23, #1
    cmp     w23, #100
    b.ge    8f
    cmp     w22, w19
    b.ge    8f
    ldr     w0, [sp, #88]
    cbz     w0, 8f
    b       1b
8:  mov     w0, #0
    b       99f
90: adrp    x0, psh_str_printf_usage
    add     x0, x0, :lo12:psh_str_printf_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

psh_print_repeat:                   // w0=char x1=n
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
1:  cbz     x20, 9f
    mov     w0, w19
    bl      pish_putc
    sub     x20, x20, #1
    b       1b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_fmt_hex:                        // x0=buf x1=valor w2='x'/'X'
    add     x3, x0, #23
    strb    wzr, [x3]
    cbnz    x1, 1f
    sub     x3, x3, #1
    mov     w4, #'0'
    strb    w4, [x3]
    b       3f
1:  and     w4, w1, #15
    cmp     w4, #10
    b.lt    2f
    cmp     w2, #'X'
    b.eq    21f
    add     w4, w4, #('a' - 10)
    b       22f
21: add     w4, w4, #('A' - 10)
    b       22f
2:  add     w4, w4, #'0'
22: sub     x3, x3, #1
    strb    w4, [x3]
    lsr     x1, x1, #4
    cbnz    x1, 1b
3:  mov     x1, #0
31: ldrb    w4, [x3, x1]
    strb    w4, [x0, x1]
    cbz     w4, 9f
    add     x1, x1, #1
    b       31b
9:  ret

psh_fmt_oct:                        // x0=buf x1=valor
    add     x3, x0, #23
    strb    wzr, [x3]
    cbnz    x1, 1f
    sub     x3, x3, #1
    mov     w4, #'0'
    strb    w4, [x3]
    b       3f
1:  and     w4, w1, #7
    add     w4, w4, #'0'
    sub     x3, x3, #1
    strb    w4, [x3]
    lsr     x1, x1, #3
    cbnz    x1, 1b
3:  mov     x1, #0
31: ldrb    w4, [x3, x1]
    strb    w4, [x0, x1]
    cbz     w4, 9f
    add     x1, x1, #1
    b       31b
9:  ret

// ---------- pwd / cd / pilha de diretorios ----------
psh_b_pwd:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, pish_cwd
    add     x0, x0, :lo12:pish_cwd
    bl      psh_print
    bl      psh_nl
    mov     w0, #0
    ldp     x29, x30, [sp], #16
    ret

// psh_cd_to: x0=destino -> w0=0/1 (imprime erro)
psh_cd_to:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x1, x0
    adrp    x0, psh_str_dash
    add     x0, x0, :lo12:psh_str_dash
    bl      psh_streq
    cbz     w0, 1f
    adrp    x19, pish_oldpwd
    add     x19, x19, :lo12:pish_oldpwd
    ldrb    w0, [x19]
    cbnz    w0, 1f
    adrp    x0, psh_str_cd_oldpwd
    add     x0, x0, :lo12:psh_str_cd_oldpwd
    bl      psh_eprint
    mov     w0, #1
    b       99f
1:  mov     x0, x19
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    bl      psh_resolve
    sub     sp, sp, #288
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    mov     x1, sp
    bl      fs_stat_path
    cbnz    w0, 2f
    ldr     w0, [sp, #268]
    cmp     w0, #1
    b.ne    3f
    add     sp, sp, #288
    adrp    x0, pish_oldpwd
    add     x0, x0, :lo12:pish_oldpwd
    adrp    x1, pish_cwd
    add     x1, x1, :lo12:pish_cwd
    mov     w2, #PISH_PATH_MAX
    bl      psh_strcpy_lim
    adrp    x0, pish_cwd
    add     x0, x0, :lo12:pish_cwd
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    bl      psh_strcpy_lim
    mov     w0, #0
    b       99f
3:  add     sp, sp, #288
    adrp    x0, psh_str_cd_colon
    add     x0, x0, :lo12:psh_str_cd_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_not_dir
    add     x0, x0, :lo12:psh_str_not_dir
    bl      psh_eprint
    mov     w0, #1
    b       99f
2:  add     sp, sp, #288
    adrp    x0, psh_str_cd_colon
    add     x0, x0, :lo12:psh_str_cd_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    bl      psh_fs_err_text
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    mov     w0, #1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_cd:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    1f
    cmp     w19, #2
    b.gt    2f
    ldr     x0, [x20, #8]
    bl      psh_cd_to
    // cd - imprime destino como bash
    cbnz    w0, 9f
    ldr     x0, [x20, #8]
    adrp    x1, psh_str_dash
    add     x1, x1, :lo12:psh_str_dash
    bl      psh_streq
    cbz     w0, 8f
    adrp    x0, pish_cwd
    add     x0, x0, :lo12:pish_cwd
    bl      psh_print
    bl      psh_nl
8:  mov     w0, #0
    b       9f
1:  adrp    x0, psh_home
    add     x0, x0, :lo12:psh_home
    bl      psh_cd_to
    b       9f
2:  adrp    x0, psh_str_cd_usage
    add     x0, x0, :lo12:psh_str_cd_usage
    bl      psh_usage_err
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_b_pushd:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    1f
    adrp    x0, psh_dirstack_depth
    add     x0, x0, :lo12:psh_dirstack_depth
    ldr     w0, [x0]
    cmp     w0, #16
    b.ge    2f
    mov     x1, #512
    mul     x0, x0, x1
    adrp    x1, psh_dirstack
    add     x1, x1, :lo12:psh_dirstack
    add     x0, x0, x1
    adrp    x1, pish_cwd
    add     x1, x1, :lo12:pish_cwd
    mov     w2, #512
    bl      psh_strcpy_lim
    adrp    x0, psh_dirstack_depth
    add     x0, x0, :lo12:psh_dirstack_depth
    ldr     w0, [x0]
    add     w0, w0, #1
    adrp    x1, psh_dirstack_depth
    add     x1, x1, :lo12:psh_dirstack_depth
    str     w0, [x1]
    ldr     x0, [x20, #8]
    bl      psh_cd_to
    cbnz    w0, 3f
    bl      psh_dirs_print
    mov     w0, #0
    b       9f
3:  adrp    x0, psh_dirstack_depth
    add     x0, x0, :lo12:psh_dirstack_depth
    ldr     w0, [x0]
    sub     w0, w0, #1
    adrp    x1, psh_dirstack_depth
    add     x1, x1, :lo12:psh_dirstack_depth
    str     w0, [x1]
    mov     w0, #1
    b       9f
1:  bl      psh_dirs_print
    mov     w0, #0
    b       9f
2:  adrp    x0, psh_str_dirstack_full
    add     x0, x0, :lo12:psh_str_dirstack_full
    bl      psh_eprint
    mov     w0, #1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_b_popd:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, psh_dirstack_depth
    add     x0, x0, :lo12:psh_dirstack_depth
    ldr     w0, [x0]
    cbz     w0, 1f
    sub     w0, w0, #1
    adrp    x1, psh_dirstack_depth
    add     x1, x1, :lo12:psh_dirstack_depth
    str     w0, [x1]
    mov     x1, #512
    mul     x0, x0, x1
    adrp    x1, psh_dirstack
    add     x1, x1, :lo12:psh_dirstack
    add     x0, x0, x1
    bl      psh_cd_to
    cbnz    w0, 9f
    bl      psh_dirs_print
    mov     w0, #0
    b       9f
1:  adrp    x0, psh_str_dirstack_empty
    add     x0, x0, :lo12:psh_str_dirstack_empty
    bl      psh_eprint
    mov     w0, #1
9:  ldp     x19, x30, [sp], #16
    ret

psh_dirs_print:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, pish_cwd
    add     x0, x0, :lo12:pish_cwd
    bl      psh_print
    adrp    x0, psh_dirstack_depth
    add     x0, x0, :lo12:psh_dirstack_depth
    ldr     w19, [x0]
1:  cbz     w19, 8f
    sub     w19, w19, #1
    mov     w0, #' '
    bl      pish_putc
    mov     x0, #512
    mul     x0, x19, x0
    adrp    x1, psh_dirstack
    add     x1, x1, :lo12:psh_dirstack
    add     x0, x0, x1
    bl      psh_print
    b       1b
8:  bl      psh_nl
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_b_dirs:
    stp     x29, x30, [sp, #-16]!
    bl      psh_dirs_print
    mov     w0, #0
    ldp     x29, x30, [sp], #16
    ret

// ---------- ls ----------
psh_b_ls:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #0                 // flags: 1=l 2=a 4=1 8=R 16=h
    mov     w22, #1                 // i
    mov     w23, #0                 // n caminhos
    sub     sp, sp, #256            // indices caminhos
1:  cmp     w22, w19
    b.ge    3f
    ldr     x0, [x20, w22, uxtw #3]
    ldrb    w0, [x0]
    cmp     w0, #'-'
    b.ne    2f
    ldr     x0, [x20, w22, uxtw #3]
    ldrb    w0, [x0, #1]
    cbz     w0, 2f
    ldr     x24, [x20, w22, uxtw #3]
    add     x24, x24, #1
11: ldrb    w0, [x24]
    cbz     w0, 12f
    cmp     w0, #'l'
    b.ne    111f
    orr     w21, w21, #1
    b       119f
111:cmp     w0, #'a'
    b.ne    112f
    orr     w21, w21, #2
    b       119f
112:cmp     w0, #'1'
    b.ne    113f
    orr     w21, w21, #4
    b       119f
113:cmp     w0, #'R'
    b.ne    114f
    orr     w21, w21, #8
    b       119f
114:cmp     w0, #'h'
    b.ne    115f
    orr     w21, w21, #16
    b       119f
115:cmp     w0, #'F'
    b.eq    119f
    cmp     w0, #'t'
    b.ne    116f
    adrp    x0, psh_str_ls_no_mtime
    add     x0, x0, :lo12:psh_str_ls_no_mtime
    bl      psh_eprint
    b       119f
116:adrp    x0, psh_str_ls_bad_opt
    add     x0, x0, :lo12:psh_str_ls_bad_opt
    bl      psh_eprint
    add     sp, sp, #256
    mov     w0, #2
    b       99f
119:add     x24, x24, #1
    b       11b
12: add     w22, w22, #1
    b       1b
2:  cmp     w23, #32
    b.ge    21f
    str     w22, [sp, w23, uxtw #2]
    add     w23, w23, #1
21: add     w22, w22, #1
    b       1b
3:  mov     w24, #0                 // codigo
    cbz     w23, 4f
    mov     w25, #0
31: cmp     w25, w23
    b.ge    8f
    cmp     w23, #1
    b.le    32f
    cbz     w25, 321f
    bl      psh_nl
321:ldr     w0, [sp, w25, uxtw #2]
    ldr     x0, [x20, w0, uxtw #3]
    bl      psh_print
    adrp    x0, psh_str_colon_nl
    add     x0, x0, :lo12:psh_str_colon_nl
    bl      psh_print
32: ldr     w0, [sp, w25, uxtw #2]
    ldr     x0, [x20, w0, uxtw #3]
    mov     w1, w21
    stp     x25, x23, [sp, #-16]!
    bl      psh_ls_path
    ldp     x25, x23, [sp], #16
    cbz     w0, 33f
    mov     w24, #1
33: add     w25, w25, #1
    b       31b
4:  adrp    x0, psh_str_dot
    add     x0, x0, :lo12:psh_str_dot
    mov     w1, w21
    bl      psh_ls_path
    mov     w24, w0
8:  add     sp, sp, #256
    mov     w0, w24
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// psh_ls_path: x0=caminho w1=flags -> w0=0/1
psh_ls_path:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     w20, w1
    mov     x1, x0
    adrp    x0, psh_ls_dir
    add     x0, x0, :lo12:psh_ls_dir
    mov     x1, x19
    mov     w2, #PISH_PATH_MAX
    bl      psh_resolve_into        // psh_ls_dir = resolvido
    sub     sp, sp, #288
    adrp    x0, psh_ls_dir
    add     x0, x0, :lo12:psh_ls_dir
    mov     x1, sp
    bl      fs_stat_path
    cbnz    w0, 90f
    ldr     w0, [sp, #268]
    cmp     w0, #1
    b.eq    1f
    // arquivo unico
    mov     x0, sp
    mov     x1, x19
    mov     w2, w20
    bl      psh_ls_entry
    add     sp, sp, #288
    mov     w0, #0
    b       99f
1:  add     sp, sp, #288
    adrp    x0, psh_ls_dir
    add     x0, x0, :lo12:psh_ls_dir
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    mov     w2, #128
    bl      fs_list_path
    cmp     w0, #0
    b.lt    91f
    mov     w21, w0                 // n
    // indices ordenados por nome
    mov     w22, #0
11: cmp     w22, w21
    b.ge    12f
    adrp    x0, psh_glob_idx
    add     x0, x0, :lo12:psh_glob_idx
    str     w22, [x0, w22, uxtw #2]
    add     w22, w22, #1
    b       11b
12: mov     w0, w21
    bl      psh_sort_dirents
    // largura maxima nome
    mov     w22, #0
    mov     w23, #0
13: cmp     w22, w21
    b.ge    14f
    adrp    x0, psh_glob_idx
    add     x0, x0, :lo12:psh_glob_idx
    ldr     w0, [x0, w22, uxtw #2]
    mov     x1, #288
    mul     x0, x0, x1
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    add     x0, x0, x1
    stp     x22, x21, [sp, #-16]!
    bl      psh_strlen
    ldp     x22, x21, [sp], #16
    cmp     w0, w23
    b.le    131f
    mov     w23, w0
131:add     w22, w22, #1
    b       13b
14: // imprimir
    mov     w22, #0
    mov     w24, #0                 // coluna
    mov     w25, #0                 // codigo
15: cmp     w22, w21
    b.ge    16f
    adrp    x0, psh_glob_idx
    add     x0, x0, :lo12:psh_glob_idx
    ldr     w0, [x0, w22, uxtw #2]
    mov     x1, #288
    mul     x0, x0, x1
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    add     x26, x0, x1             // entrada
    ldrb    w0, [x26]
    cmp     w0, #'.'
    b.ne    151f
    tst     w20, #2
    b.eq    159f
151:tst     w20, #1
    b.ne    152f
    tst     w20, #4
    b.ne    152f
    // colunas se nao captura
    mov     w0, #0
    stp     x22, x21, [sp, #-16]!
    bl      psh_cap_top
    ldp     x22, x21, [sp], #16
    cbnz    x0, 152f
    // nome com cor + espacos
    mov     x0, x26
    mov     x1, x26
    mov     w2, w20
    stp     x22, x21, [sp, #-16]!
    bl      psh_ls_name_color
    ldp     x22, x21, [sp], #16
    mov     x0, x26
    stp     x22, x21, [sp, #-16]!
    bl      psh_strlen
    ldp     x22, x21, [sp], #16
    sub     w1, w23, w0
    add     w1, w1, #2
    add     w24, w24, w23
    add     w24, w24, #2
    cmp     w24, #78
    b.lt    153f
    bl      psh_nl
    mov     w24, #0
    b       159f
153:mov     w0, #' '
    stp     x22, x21, [sp, #-16]!
    bl      psh_print_repeat
    ldp     x22, x21, [sp], #16
    b       159f
152:mov     x0, x26
    mov     x1, x26
    mov     w2, w20
    stp     x22, x21, [sp, #-16]!
    bl      psh_ls_entry
    ldp     x22, x21, [sp], #16
159:add     w22, w22, #1
    b       15b
16: cbz     w24, 17f
    bl      psh_nl
17: // -R recursivo
    tst     w20, #8
    b.eq    8f
    mov     w22, #0
171:cmp     w22, w21
    b.ge    8f
    adrp    x0, psh_glob_idx
    add     x0, x0, :lo12:psh_glob_idx
    ldr     w0, [x0, w22, uxtw #2]
    mov     x1, #288
    mul     x0, x0, x1
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    add     x26, x0, x1
    ldr     w0, [x26, #268]
    cmp     w0, #1
    b.ne    179f
    ldrb    w0, [x26]
    cmp     w0, #'.'
    b.eq    179f
    bl      psh_nl
    // caminho filho em buffer de nivel ls
    adrp    x0, psh_ls_child
    add     x0, x0, :lo12:psh_ls_child
    adrp    x1, psh_ls_dir
    add     x1, x1, :lo12:psh_ls_dir
    mov     w2, #PISH_PATH_MAX
    stp     x22, x21, [sp, #-16]!
    bl      psh_strcpy_lim
    ldp     x22, x21, [sp], #16
    adrp    x0, psh_ls_child
    add     x0, x0, :lo12:psh_ls_child
    adrp    x1, psh_str_slash
    add     x1, x1, :lo12:psh_str_slash
    mov     w2, #PISH_PATH_MAX
    stp     x22, x21, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x22, x21, [sp], #16
    adrp    x0, psh_ls_child
    add     x0, x0, :lo12:psh_ls_child
    mov     x1, x26
    mov     w2, #PISH_PATH_MAX
    stp     x22, x21, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x22, x21, [sp], #16
    adrp    x0, psh_ls_child
    add     x0, x0, :lo12:psh_ls_child
    stp     x22, x21, [sp, #-16]!
    bl      psh_print
    ldp     x22, x21, [sp], #16
    adrp    x0, psh_str_colon_nl
    add     x0, x0, :lo12:psh_str_colon_nl
    bl      psh_print
    // guardar estado recursao: dirent_buf e partilhado!
    // copiar indices/n/dir p/ pilha nao chega; usar nivel
    // de recursao com buffers proprios via psh_ls_depth
    adrp    x0, psh_ls_child
    add     x0, x0, :lo12:psh_ls_child
    mov     w1, w20
    stp     x22, x21, [sp, #-16]!
    bl      psh_ls_path_rec
    ldp     x22, x21, [sp], #16
179:add     w22, w22, #1
    b       171b
8:  mov     w0, w25
    b       99f
90: add     sp, sp, #288
91: adrp    x0, psh_str_ls_colon
    add     x0, x0, :lo12:psh_str_ls_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    bl      psh_fs_err_text
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    mov     w0, #1
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// Recursao ls -R: como psh_ls_path mas sem pisar dirent_buf
// do pai guardando/restaurando 128 entradas (36 KiB) em
// buffer de nivel. Simplificacao honesta: profundidade
// maxima 4 com buffers proprios em psh_ls_rec_pool.
psh_ls_path_rec:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, psh_ls_depth
    add     x0, x0, :lo12:psh_ls_depth
    ldr     w21, [x0]
    cmp     w21, #4
    b.ge    9f
    // guardar dirent_buf+idx+ls_dir do pai
    mov     x0, #40000
    mul     x0, x21, x0
    adrp    x1, psh_ls_rec_pool
    add     x1, x1, :lo12:psh_ls_rec_pool
    add     x22, x0, x1
    mov     x0, x22
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    mov     x2, #(128*288)
    bl      psh_memcpy
    add     x0, x22, #(128*288)
    adrp    x1, psh_glob_idx
    add     x1, x1, :lo12:psh_glob_idx
    mov     x2, #512
    bl      psh_memcpy
    mov     x9, #(128*288+512)
    add     x0, x22, x9
    adrp    x1, psh_ls_dir
    add     x1, x1, :lo12:psh_ls_dir
    mov     x2, #512
    bl      psh_memcpy
    add     w21, w21, #1
    adrp    x0, psh_ls_depth
    add     x0, x0, :lo12:psh_ls_depth
    str     w21, [x0]
    mov     x0, x19
    mov     w1, w20
    bl      psh_ls_path
    mov     w20, w0
    adrp    x0, psh_ls_depth
    add     x0, x0, :lo12:psh_ls_depth
    ldr     w21, [x0]
    sub     w21, w21, #1
    str     w21, [x0]
    mov     x0, #40000
    mul     x0, x21, x0
    adrp    x1, psh_ls_rec_pool
    add     x1, x1, :lo12:psh_ls_rec_pool
    add     x22, x0, x1
    adrp    x0, psh_dirent_buf
    add     x0, x0, :lo12:psh_dirent_buf
    mov     x1, x22
    mov     x2, #(128*288)
    bl      psh_memcpy
    adrp    x0, psh_glob_idx
    add     x0, x0, :lo12:psh_glob_idx
    add     x1, x22, #(128*288)
    mov     x2, #512
    bl      psh_memcpy
    adrp    x0, psh_ls_dir
    add     x0, x0, :lo12:psh_ls_dir
    mov     x9, #(128*288+512)
    add     x1, x22, x9
    mov     x2, #512
    bl      psh_memcpy
    mov     w0, w20
    b       99f
9:  mov     w0, #0
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// psh_resolve_into: x0=out x1=caminho w2=max
psh_resolve_into:
    mov     x3, x0
    mov     x0, x1
    mov     x1, x3
    b       psh_resolve

psh_sort_dirents:                   // ordena psh_glob_idx
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    // n em w21 do chamador nao: reler via global? usar arg
    // Convencao: w0=n
    mov     w19, w0
    mov     w20, #0
1:  cmp     w20, w19
    b.ge    9f
    mov     w21, #0
2:  sub     w0, w19, #1
    cmp     w21, w0
    b.ge    3f
    adrp    x0, psh_glob_idx
    add     x0, x0, :lo12:psh_glob_idx
    ldr     w1, [x0, w21, uxtw #2]
    add     w2, w21, #1
    ldr     w3, [x0, w2, uxtw #2]
    mov     x4, #288
    mul     x1, x1, x4
    mul     x3, x3, x4
    adrp    x4, psh_dirent_buf
    add     x4, x4, :lo12:psh_dirent_buf
    add     x1, x1, x4
    add     x3, x3, x4
    mov     x0, x1
    mov     x1, x3
    stp     x20, x21, [sp, #-16]!
    bl      psh_strcmp_sign
    ldp     x20, x21, [sp], #16
    cmp     w0, #0
    b.le    21f
    adrp    x0, psh_glob_idx
    add     x0, x0, :lo12:psh_glob_idx
    ldr     w1, [x0, w21, uxtw #2]
    add     w2, w21, #1
    ldr     w3, [x0, w2, uxtw #2]
    str     w3, [x0, w21, uxtw #2]
    str     w1, [x0, w2, uxtw #2]
21: add     w21, w21, #1
    b       2b
3:  add     w20, w20, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// psh_ls_entry: x0=dirent x1=nome_mostrar w2=flags
psh_ls_entry:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    tst     w21, #1
    b.eq    5f
    // -l: modo dono tamanho nome (sem data: PiOSFS sem mtime)
    ldr     w0, [x19, #268]
    cmp     w0, #1
    b.ne    1f
    mov     w0, #'d'
    b       2f
1:  mov     w0, #'-'
2:  bl      pish_putc
    add     x9, x19, #256
    ldr     w22, [x9, #22]        // modo
    mov     w0, #0x100
    mov     w1, #'r'
    bl      psh_ls_perm
    mov     w0, #0x80
    mov     w1, #'w'
    bl      psh_ls_perm
    mov     w0, #0x40
    mov     w1, #'x'
    bl      psh_ls_perm
    mov     w0, #0x20
    mov     w1, #'r'
    bl      psh_ls_perm
    mov     w0, #0x10
    mov     w1, #'w'
    bl      psh_ls_perm
    mov     w0, #0x8
    mov     w1, #'x'
    bl      psh_ls_perm
    mov     w0, #0x4
    mov     w1, #'r'
    bl      psh_ls_perm
    mov     w0, #0x2
    mov     w1, #'w'
    bl      psh_ls_perm
    mov     w0, #0x1
    mov     w1, #'x'
    bl      psh_ls_perm
    mov     w0, #' '
    bl      pish_putc
    ldrh    w0, [x19, #276]         // dono uid
    bl      psh_print_dec
    mov     w0, #9
    bl      pish_putc
    tst     w21, #16
    b.eq    3f
    ldr     x0, [x19, #256]
    bl      psh_print_size_human
    b       4f
3:  ldr     x0, [x19, #256]
    bl      psh_print_dec
4:  mov     w0, #9
    bl      pish_putc
5:  mov     x0, x19
    mov     x1, x20
    mov     w2, w21
    bl      psh_ls_name_color
    ldr     w0, [x19, #268]
    cmp     w0, #1
    b.ne    6f
    mov     w0, #'/'
    bl      pish_putc
6:  bl      psh_nl
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_ls_perm:                        // w0=bit w1=letra, modo em w22
    stp     x19, x30, [sp, #-16]!
    tst     w22, w0
    b.ne    1f
    mov     w0, #'-'
    b       2f
1:  mov     w0, w1
2:  bl      pish_putc
    ldp     x19, x30, [sp], #16
    ret

// psh_ls_name_color: x0=dirent x1=nome w2=flags
psh_ls_name_color:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    // cor so sem captura
    mov     w0, #0
    bl      psh_cap_top
    cbnz    x0, 5f
    adrp    x0, psh_str_NO_COLOR
    add     x0, x0, :lo12:psh_str_NO_COLOR
    bl      psh_var_find
    cbnz    x0, 5f
    ldr     w0, [x19, #268]
    cmp     w0, #1
    b.ne    1f
    adrp    x0, psh_ansi_dir
    add     x0, x0, :lo12:psh_ansi_dir
    bl      psh_print
    b       4f
1:  mov     x0, x20
    adrp    x1, psh_str_pia_ext
    add     x1, x1, :lo12:psh_str_pia_ext
    bl      psh_endswith
    cbnz    w0, 2f
    mov     x0, x20
    adrp    x1, psh_str_pish_ext
    add     x1, x1, :lo12:psh_str_pish_ext
    bl      psh_endswith
    cbz     w0, 5f
    adrp    x0, psh_ansi_pish
    add     x0, x0, :lo12:psh_ansi_pish
    bl      psh_print
    b       4f
2:  adrp    x0, psh_ansi_pia
    add     x0, x0, :lo12:psh_ansi_pia
    bl      psh_print
4:  mov     x0, x20
    bl      psh_print
    adrp    x0, psh_ansi_reset
    add     x0, x0, :lo12:psh_ansi_reset
    bl      psh_print
    b       9f
5:  mov     x0, x20
    bl      psh_print
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- cat / arquivos ----------
psh_b_cat:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #0                 // -n
    mov     w22, #1
    mov     w23, #0                 // arquivos
1:  cmp     w22, w19
    b.ge    3f
    ldr     x0, [x20, w22, uxtw #3]
    adrp    x1, psh_str_dash_n
    add     x1, x1, :lo12:psh_str_dash_n
    bl      psh_streq
    cbz     w0, 2f
    mov     w21, #1
    add     w22, w22, #1
    b       1b
2:  add     w23, w23, #1
    add     w22, w22, #1
    b       1b
3:  mov     w24, #0
    mov     x25, #1                 // numero linha
    cbz     w23, 4f
    mov     w22, #1
31: cmp     w22, w19
    b.ge    8f
    ldr     x0, [x20, w22, uxtw #3]
    adrp    x1, psh_str_dash_n
    add     x1, x1, :lo12:psh_str_dash_n
    bl      psh_streq
    cbnz    w0, 32f
    ldr     x0, [x20, w22, uxtw #3]
    adrp    x1, psh_str_dash
    add     x1, x1, :lo12:psh_str_dash
    bl      psh_streq
    cbnz    w0, 33f
    ldr     x26, [x20, w22, uxtw #3]
    mov     x0, x26
    bl      psh_is_dir
    cbnz    w0, 34f
    mov     x0, x26
    mov     w1, w21
    mov     x2, x25
    stp     x22, x25, [sp, #-16]!
    bl      psh_cat_file
    ldp     x22, x25, [sp], #16
    mov     x25, x1
    cbz     w0, 32f
    mov     w24, #1
    b       32f
34: adrp    x0, psh_str_cat_colon
    add     x0, x0, :lo12:psh_str_cat_colon
    bl      psh_eprint
    mov     x0, x26
    bl      psh_eprint
    adrp    x0, psh_str_is_dir
    add     x0, x0, :lo12:psh_str_is_dir
    bl      psh_eprint
    mov     w24, #1
    b       32f
33: mov     x0, #0
    bl      psh_get_input
    mov     x1, x1
    mov     w2, w21
    mov     x3, x25
    stp     x22, x25, [sp, #-16]!
    bl      psh_cat_buf
    ldp     x22, x25, [sp], #16
    mov     x25, x0
32: add     w22, w22, #1
    b       31b
4:  mov     x0, #0
    bl      psh_get_input
    mov     w2, w21
    mov     x3, x25
    bl      psh_cat_buf
8:  mov     w0, w24
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// psh_cat_file: x0=caminho w1=numerar x2=linha -> w0, x1=linha
// Streaming em blocos de 8 KiB (sem teto de captura aqui;
// se stdout for captura, o teto de 32 KiB aplica-se la).
psh_cat_file:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    mov     x1, x0
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    mov     x1, x19
    bl      psh_resolve_into
    mov     x22, #0                 // offset
    mov     w23, #1                 // inicio de linha?
1:  adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_chunk_buf
    add     x1, x1, :lo12:psh_chunk_buf
    mov     w2, #8192
    mov     w3, w22
    bl      fs_read_at
    cmp     w0, #0
    b.lt    2f
    cbz     w0, 8f
    mov     w24, w0
    cbz     w20, 3f
    // com numeros, byte a byte
    mov     x0, #0
11: cmp     x0, x24
    b.ge    12f
    cbz     w23, 111f
    stp     x0, x24, [sp, #-16]!
    mov     x0, x21
    bl      psh_print_dec
    mov     w0, #9
    bl      pish_putc
    ldp     x0, x24, [sp], #16
    add     x21, x21, #1
    mov     w23, #0
111:adrp    x1, psh_chunk_buf
    add     x1, x1, :lo12:psh_chunk_buf
    ldrb    w1, [x1, x0]
    stp     x0, x24, [sp, #-16]!
    mov     w0, w1
    bl      pish_putc
    ldp     x0, x24, [sp], #16
    adrp    x1, psh_chunk_buf
    add     x1, x1, :lo12:psh_chunk_buf
    ldrb    w1, [x1, x0]
    cmp     w1, #10
    b.ne    112f
    mov     w23, #1
112:add     x0, x0, #1
    b       11b
12: add     x22, x22, x24
    b       1b
3:  adrp    x0, psh_chunk_buf
    add     x0, x0, :lo12:psh_chunk_buf
    mov     x1, x24
    bl      psh_printn
    add     x22, x22, x24
    b       1b
2:  cbz     x22, 21f
    b       8f
21: adrp    x0, psh_str_cat_colon
    add     x0, x0, :lo12:psh_str_cat_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    bl      psh_fs_err_text
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    mov     w0, #1
    mov     x1, x21
    b       99f
8:  mov     w0, #0
    mov     x1, x21
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_cat_buf: x0=buf x1=len w2=numerar x3=linha -> x0=linha
psh_cat_buf:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     x22, x3
    cbz     w21, 3f
    mov     x23, #0
    mov     w24, #1
1:  cmp     x23, x20
    b.ge    8f
    cbz     w24, 11f
    mov     x0, x22
    bl      psh_print_dec
    mov     w0, #9
    bl      pish_putc
    add     x22, x22, #1
    mov     w24, #0
11: ldrb    w0, [x19, x23]
    stp     x23, x20, [sp, #-16]!
    bl      pish_putc
    ldp     x23, x20, [sp], #16
    ldrb    w0, [x19, x23]
    cmp     w0, #10
    b.ne    12f
    mov     w24, #1
12: add     x23, x23, #1
    b       1b
3:  mov     x0, x19
    mov     x1, x20
    bl      psh_printn
8:  mov     x0, x22
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_mkdir_p: x0=caminho -> w0=0/1
psh_mkdir_p:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x1, x0
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    bl      psh_resolve_into
    adrp    x19, psh_path_buf
    add     x19, x19, :lo12:psh_path_buf
    mov     x20, x19
    add     x20, x20, #1
1:  ldrb    w0, [x20]
    cbz     w0, 2f
    cmp     w0, #'/'
    b.ne    11f
    strb    wzr, [x20]
    mov     x0, x19
    stp     x20, x19, [sp, #-16]!
    bl      fs_mkdir
    ldp     x20, x19, [sp], #16
    mov     w0, #'/'
    strb    w0, [x20]
11: add     x20, x20, #1
    b       1b
2:  mov     x0, x19
    bl      fs_mkdir
    cmp     w0, #0
    b.ge    8f
    adrp    x0, fs_last_error
    add     x0, x0, :lo12:fs_last_error
    ldr     w0, [x0]
    cmp     w0, #3                  // ja existe
    b.eq    8f
    mov     w0, #1
    b       9f
8:  mov     w0, #0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_b_mkdir:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #0                 // -p
    mov     w22, #1
    mov     w23, #0
    mov     w24, #0
1:  cmp     w22, w19
    b.ge    8f
    ldr     x0, [x20, w22, uxtw #3]
    adrp    x1, psh_str_dash_p
    add     x1, x1, :lo12:psh_str_dash_p
    bl      psh_streq
    cbz     w0, 2f
    mov     w21, #1
    b       7f
2:  mov     w23, #1
    ldr     x24, [x20, w22, uxtw #3]
    cbz     w21, 3f
    mov     x0, x24
    stp     x22, x20, [sp, #-16]!
    bl      psh_mkdir_p
    ldp     x22, x20, [sp], #16
    cbz     w0, 7f
    b       6f
3:  mov     x0, x24
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    mov     x1, x24
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    bl      psh_resolve_into
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    stp     x22, x20, [sp, #-16]!
    bl      fs_mkdir
    ldp     x22, x20, [sp], #16
    cmp     w0, #0
    b.ge    7f
6:  adrp    x0, psh_str_mkdir_colon
    add     x0, x0, :lo12:psh_str_mkdir_colon
    bl      psh_eprint
    mov     x0, x24
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    bl      psh_fs_err_text
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    mov     w23, #2
7:  add     w22, w22, #1
    b       1b
8:  cbz     w23, 90f
    cmp     w23, #2
    cset    w0, eq
    b       99f
90: adrp    x0, psh_str_mkdir_usage
    add     x0, x0, :lo12:psh_str_mkdir_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_b_rmdir:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    90f
    mov     w21, #1
    mov     w22, #0
1:  cmp     w21, w19
    b.ge    8f
    ldr     x0, [x20, w21, uxtw #3]
    bl      psh_is_dir
    cbz     w0, 2f
    ldr     x0, [x20, w21, uxtw #3]
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    mov     x1, x0
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    bl      psh_resolve_into
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    mov     w2, #1
    stp     x21, x20, [sp, #-16]!
    bl      fs_list_path
    ldp     x21, x20, [sp], #16
    cmp     w0, #0
    b.gt    3f
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    stp     x21, x20, [sp, #-16]!
    bl      fs_delete_tree
    ldp     x21, x20, [sp], #16
    cbz     w0, 7f
    b       4f
3:  adrp    x0, psh_str_rmdir_colon
    add     x0, x0, :lo12:psh_str_rmdir_colon
    bl      psh_eprint
    ldr     x0, [x20, w21, uxtw #3]
    bl      psh_eprint
    adrp    x0, psh_str_dir_not_empty
    add     x0, x0, :lo12:psh_str_dir_not_empty
    bl      psh_eprint
    mov     w22, #1
    b       7f
2:  adrp    x0, psh_str_rmdir_colon
    add     x0, x0, :lo12:psh_str_rmdir_colon
    bl      psh_eprint
    ldr     x0, [x20, w21, uxtw #3]
    bl      psh_eprint
    adrp    x0, psh_str_not_dir
    add     x0, x0, :lo12:psh_str_not_dir
    bl      psh_eprint
    mov     w22, #1
    b       7f
4:  adrp    x0, psh_str_rmdir_colon
    add     x0, x0, :lo12:psh_str_rmdir_colon
    bl      psh_eprint
    ldr     x0, [x20, w21, uxtw #3]
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    bl      psh_fs_err_text
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    mov     w22, #1
7:  add     w21, w21, #1
    b       1b
8:  mov     w0, w22
    b       99f
90: adrp    x0, psh_str_rmdir_usage
    add     x0, x0, :lo12:psh_str_rmdir_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_rm:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #0                 // flags 1=r 2=f 4=v
    mov     w22, #1
    mov     w23, #0                 // codigo
    mov     w24, #0                 // viu caminho
1:  cmp     w22, w19
    b.ge    8f
    ldr     x0, [x20, w22, uxtw #3]
    ldrb    w0, [x0]
    cmp     w0, #'-'
    b.ne    3f
    ldr     x0, [x20, w22, uxtw #3]
    ldrb    w0, [x0, #1]
    cbz     w0, 3f
    cmp     w0, #'-'
    b.eq    7f
    ldr     x0, [x20, w22, uxtw #3]
    add     x0, x0, #1
2:  ldrb    w1, [x0]
    cbz     w1, 7f
    cmp     w1, #'r'
    b.eq    21f
    cmp     w1, #'R'
    b.eq    21f
    cmp     w1, #'f'
    b.eq    22f
    cmp     w1, #'v'
    b.eq    23f
    cmp     w1, #'i'
    b.eq    24f
    adrp    x0, psh_str_rm_bad_opt
    add     x0, x0, :lo12:psh_str_rm_bad_opt
    bl      psh_eprint
    mov     w0, #2
    b       99f
21: orr     w21, w21, #1
    b       25f
22: orr     w21, w21, #2
    b       25f
23: orr     w21, w21, #4
    b       25f
24: orr     w21, w21, #8
25: add     x0, x0, #1
    b       2b
3:  mov     w24, #1
    ldr     x0, [x20, w22, uxtw #3]
    mov     w1, w21
    stp     x22, x20, [sp, #-16]!
    bl      psh_rm_one
    ldp     x22, x20, [sp], #16
    cbz     w0, 7f
    mov     w23, #1
7:  add     w22, w22, #1
    b       1b
8:  cbz     w24, 90f
    mov     w0, w23
    b       99f
90: adrp    x0, psh_str_rm_usage
    add     x0, x0, :lo12:psh_str_rm_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_rm_one: x0=caminho w1=flags -> w0=0/1
psh_rm_one:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     x0, x19
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    mov     x1, x19
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    bl      psh_resolve_into
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_str_slash
    add     x1, x1, :lo12:psh_str_slash
    bl      psh_streq
    cbnz    w0, 90f
    mov     x0, x19
    bl      psh_exists
    cbnz    w0, 1f
    tst     w20, #2
    b.ne    8f
    adrp    x0, psh_str_rm_colon
    add     x0, x0, :lo12:psh_str_rm_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_no_such
    add     x0, x0, :lo12:psh_str_no_such
    bl      psh_eprint
    mov     w0, #1
    b       99f
1:  mov     x0, x19
    bl      psh_is_dir
    cbz     w0, 2f
    tst     w20, #1
    b.ne    2f
    adrp    x0, psh_str_rm_colon
    add     x0, x0, :lo12:psh_str_rm_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_rm_is_dir
    add     x0, x0, :lo12:psh_str_rm_is_dir
    bl      psh_eprint
    mov     w0, #1
    b       99f
2:  tst     w20, #8                 // -i confirmar
    b.eq    3f
    adrp    x0, psh_str_rm_ask1
    add     x0, x0, :lo12:psh_str_rm_ask1
    bl      psh_print
    mov     x0, x19
    bl      psh_print
    adrp    x0, psh_str_rm_ask2
    add     x0, x0, :lo12:psh_str_rm_ask2
    bl      psh_print
    bl      psh_read_yesno
    cbz     w0, 8f
3:  adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    bl      fs_delete_tree
    cbz     w0, 4f
    adrp    x0, psh_str_rm_colon
    add     x0, x0, :lo12:psh_str_rm_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    bl      psh_fs_err_text
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    mov     w0, #1
    b       99f
4:  tst     w20, #4
    b.eq    8f
    adrp    x0, psh_str_removed
    add     x0, x0, :lo12:psh_str_removed
    bl      psh_print
    mov     x0, x19
    bl      psh_print
    bl      psh_nl
8:  mov     w0, #0
    b       99f
90: adrp    x0, psh_str_rm_root
    add     x0, x0, :lo12:psh_str_rm_root
    bl      psh_eprint
    mov     w0, #1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_read_yesno:                     // -> w0=1 sim
    stp     x19, x30, [sp, #-16]!
1:  bl      psh_poll_key
    cmp     w0, #0
    b.lt    1b
    mov     w19, w0
    bl      pish_putc
    mov     w0, #10
    bl      pish_putc
    cmp     w19, #'s'
    b.eq    8f
    cmp     w19, #'S'
    b.eq    8f
    cmp     w19, #'y'
    b.eq    8f
    cmp     w19, #'Y'
    b.eq    8f
    mov     w0, #0
    b       9f
8:  mov     w0, #1
9:  ldp     x19, x30, [sp], #16
    ret

// cp / mv partilham analise: ultimos args destino
psh_b_cp:
    mov     w2, #0
    b       psh_cp_mv
psh_b_mv:
    mov     w2, #1
    b       psh_cp_mv

// psh_cp_mv: w0=argc x1=argv w2=mover?
psh_cp_mv:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    mov     w22, #0                 // -r
    mov     w23, #0                 // -v
    sub     sp, sp, #256
    mov     w24, #0                 // n operandos
    mov     w25, #1
1:  cmp     w25, w19
    b.ge    3f
    ldr     x0, [x20, w25, uxtw #3]
    ldrb    w0, [x0]
    cmp     w0, #'-'
    b.ne    2f
    ldr     x0, [x20, w25, uxtw #3]
    ldrb    w0, [x0, #1]
    cbz     w0, 2f
    ldr     x0, [x20, w25, uxtw #3]
    add     x0, x0, #1
11: ldrb    w1, [x0]
    cbz     w1, 12f
    cmp     w1, #'r'
    b.eq    111f
    cmp     w1, #'R'
    b.eq    111f
    cmp     w1, #'v'
    b.eq    112f
    cmp     w1, #'f'
    b.eq    113f
    cmp     w1, #'i'
    b.eq    113f
    add     sp, sp, #256
    adrp    x0, psh_str_cp_bad_opt
    add     x0, x0, :lo12:psh_str_cp_bad_opt
    bl      psh_eprint
    mov     w0, #2
    b       99f
111:mov     w22, #1
    b       113f
112:mov     w23, #1
113:add     x0, x0, #1
    b       11b
12: add     w25, w25, #1
    b       1b
2:  cmp     w24, #32
    b.ge    21f
    str     w25, [sp, w24, uxtw #2]
    add     w24, w24, #1
21: add     w25, w25, #1
    b       1b
3:  cmp     w24, #2
    b.lt    90f
    sub     w0, w24, #1
    ldr     w0, [sp, w0, uxtw #2]
    ldr     x26, [x20, w0, uxtw #3] // destino
    mov     x0, x26
    bl      psh_is_dir
    mov     w25, w0                 // destino e pasta?
    cmp     w24, #2
    b.le    31f
    cbz     w25, 91f
31: mov     w0, #0
    str     w0, [sp, #128]          // codigo
    mov     w0, #0
    str     w0, [sp, #132]          // i fonte
32: ldr     w0, [sp, #132]
    sub     w1, w24, #1
    cmp     w0, w1
    b.ge    8f
    ldr     w0, [sp, w0, uxtw #2]
    ldr     x0, [x20, w0, uxtw #3]
    mov     x1, x26
    mov     w2, w25
    mov     w3, w21
    mov     w4, w22
    stp     x24, x25, [sp, #-16]!
    bl      psh_cp_one
    ldp     x24, x25, [sp], #16
    cbz     w0, 33f
    mov     w0, #1
    str     w0, [sp, #128]
33: cbz     w23, 34f
    ldr     w0, [sp, #132]
    ldr     w0, [sp, w0, uxtw #2]
    ldr     x0, [x20, w0, uxtw #3]
    bl      psh_print
    adrp    x0, psh_str_arrow
    add     x0, x0, :lo12:psh_str_arrow
    bl      psh_print
    mov     x0, x26
    bl      psh_print
    bl      psh_nl
34: ldr     w0, [sp, #132]
    add     w0, w0, #1
    str     w0, [sp, #132]
    b       32b
8:  ldr     w0, [sp, #128]
    add     sp, sp, #256
    b       99f
90: add     sp, sp, #256
    adrp    x0, psh_str_cp_usage
    add     x0, x0, :lo12:psh_str_cp_usage
    bl      psh_usage_err
    b       99f
91: add     sp, sp, #256
    adrp    x0, psh_str_cp_not_dir
    add     x0, x0, :lo12:psh_str_cp_not_dir
    bl      psh_eprint
    mov     w0, #1
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// psh_cp_one: x0=fonte x1=destino w2=dest_pasta w3=mover w4=-r
psh_cp_one:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    mov     x0, x19
    bl      psh_exists
    cbnz    w0, 1f
    adrp    x0, psh_str_cp_colon
    add     x0, x0, :lo12:psh_str_cp_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_no_such
    add     x0, x0, :lo12:psh_str_no_such
    bl      psh_eprint
    mov     w0, #1
    b       99f
1:  // destino final em psh_cp_dst
    adrp    x0, psh_cp_dst
    add     x0, x0, :lo12:psh_cp_dst
    mov     x1, x20
    mov     w2, #PISH_PATH_MAX
    bl      psh_resolve_into
    cbz     w21, 2f
    adrp    x0, psh_cp_dst
    add     x0, x0, :lo12:psh_cp_dst
    adrp    x1, psh_str_slash
    add     x1, x1, :lo12:psh_str_slash
    mov     w2, #PISH_PATH_MAX
    bl      psh_strcat_lim
    mov     x0, x19
    bl      psh_basename
    mov     x1, x0
    adrp    x0, psh_cp_dst
    add     x0, x0, :lo12:psh_cp_dst
    mov     w2, #PISH_PATH_MAX
    bl      psh_strcat_lim
2:  mov     x0, x19
    adrp    x1, psh_cp_src
    add     x1, x1, :lo12:psh_cp_src
    mov     w2, #PISH_PATH_MAX
    mov     x1, x19
    adrp    x0, psh_cp_src
    add     x0, x0, :lo12:psh_cp_src
    bl      psh_resolve_into
    mov     x0, x19
    bl      psh_is_dir
    cbz     w0, 3f
    cbz     w22, 21f                // mv pasta: fs_move direto
    b       3f
21: cbz     w23, 22f
    mov     x0, x19
    adrp    x1, psh_cp_dst
    add     x1, x1, :lo12:psh_cp_dst
    bl      psh_cp_tree
    b       99f
22: adrp    x0, psh_str_cp_colon
    add     x0, x0, :lo12:psh_str_cp_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_cp_omit_dir
    add     x0, x0, :lo12:psh_str_cp_omit_dir
    bl      psh_eprint
    mov     w0, #1
    b       99f
3:  cbnz    w22, 4f
    adrp    x0, psh_cp_src
    add     x0, x0, :lo12:psh_cp_src
    adrp    x1, psh_cp_dst
    add     x1, x1, :lo12:psh_cp_dst
    bl      fs_copy_path
    b       5f
4:  adrp    x0, psh_cp_src
    add     x0, x0, :lo12:psh_cp_src
    adrp    x1, psh_cp_dst
    add     x1, x1, :lo12:psh_cp_dst
    bl      fs_move
5:  cbz     w0, 8f
    adrp    x0, psh_str_cp_colon
    add     x0, x0, :lo12:psh_str_cp_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    bl      psh_fs_err_text
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    mov     w0, #1
    b       99f
8:  mov     w0, #0
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// psh_cp_tree: x0=fonte x1=destino(resolvido) recursivo
psh_cp_tree:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     x0, x20
    bl      psh_mkdir_p
    mov     x0, x19
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    mov     x1, x19
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    bl      psh_resolve_into
    // guardar fonte/destino resolvidos em buffers de nivel
    bl      psh_depth_idx
    mov     x1, #1024
    mul     x0, x0, x1
    adrp    x1, psh_cp_pool
    add     x1, x1, :lo12:psh_cp_pool
    add     x21, x0, x1             // src|dst
    mov     x0, x21
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #512
    bl      psh_strcpy_lim
    add     x0, x21, #512
    mov     x1, x20
    mov     w2, #512
    bl      psh_strcpy_lim
    mov     x0, x21
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    mov     w2, #128
    bl      fs_list_path
    cmp     w0, #0
    b.lt    90f
    mov     w22, w0
    mov     w23, #0
    mov     w24, #0
    // copiar entradas p/ pool de nivel (recursao pisa global)
    bl      psh_depth_idx
    mov     x1, #(128*288)
    mul     x0, x0, x1
    adrp    x1, psh_walk_pool
    add     x1, x1, :lo12:psh_walk_pool
    add     x25, x0, x1
    mov     x0, x25
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    mov     x2, #(128*288)
    bl      psh_memcpy
1:  cmp     w23, w22
    b.ge    8f
    mov     x0, #288
    mul     x0, x23, x0
    add     x26, x25, x0
    // filho fonte/destino em buffers temporarios globais
    adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    mov     x1, x21
    mov     w2, #PISH_PATH_MAX
    stp     x23, x22, [sp, #-16]!
    bl      psh_strcpy_lim
    ldp     x23, x22, [sp], #16
    adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    adrp    x1, psh_str_slash
    add     x1, x1, :lo12:psh_str_slash
    mov     w2, #PISH_PATH_MAX
    stp     x23, x22, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x23, x22, [sp], #16
    adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    mov     x1, x26
    mov     w2, #PISH_PATH_MAX
    stp     x23, x22, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x23, x22, [sp], #16
    adrp    x0, psh_cp_child_dst
    add     x0, x0, :lo12:psh_cp_child_dst
    add     x1, x21, #512
    mov     w2, #PISH_PATH_MAX
    stp     x23, x22, [sp, #-16]!
    bl      psh_strcpy_lim
    ldp     x23, x22, [sp], #16
    adrp    x0, psh_cp_child_dst
    add     x0, x0, :lo12:psh_cp_child_dst
    adrp    x1, psh_str_slash
    add     x1, x1, :lo12:psh_str_slash
    mov     w2, #PISH_PATH_MAX
    stp     x23, x22, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x23, x22, [sp], #16
    adrp    x0, psh_cp_child_dst
    add     x0, x0, :lo12:psh_cp_child_dst
    mov     x1, x26
    mov     w2, #PISH_PATH_MAX
    stp     x23, x22, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x23, x22, [sp], #16
    ldr     w0, [x26, #268]
    cmp     w0, #1
    b.ne    2f
    adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    adrp    x1, psh_cp_child_dst
    add     x1, x1, :lo12:psh_cp_child_dst
    stp     x23, x22, [sp, #-16]!
    bl      psh_cp_tree
    ldp     x23, x22, [sp], #16
    b       3f
2:  adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    adrp    x1, psh_cp_child_dst
    add     x1, x1, :lo12:psh_cp_child_dst
    stp     x23, x22, [sp, #-16]!
    bl      fs_copy_path
    ldp     x23, x22, [sp], #16
3:  cbz     w0, 4f
    mov     w24, #1
4:  add     w23, w23, #1
    b       1b
8:  mov     w0, w24
    b       99f
90: mov     w0, #1
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

psh_b_touch:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    90f
    mov     w21, #1
    mov     w22, #0
1:  cmp     w21, w19
    b.ge    8f
    ldr     x0, [x20, w21, uxtw #3]
    bl      psh_exists
    cbnz    w0, 7f                  // existe: PiOSFS sem mtime
    ldr     x0, [x20, w21, uxtw #3]
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    mov     x1, x0
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    bl      psh_resolve_into
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    stp     x21, x20, [sp, #-16]!
    bl      fs_create_file
    ldp     x21, x20, [sp], #16
    cmp     w0, #0
    b.ge    7f
    adrp    x0, psh_str_touch_colon
    add     x0, x0, :lo12:psh_str_touch_colon
    bl      psh_eprint
    ldr     x0, [x20, w21, uxtw #3]
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    bl      psh_fs_err_text
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    mov     w22, #1
7:  add     w21, w21, #1
    b       1b
8:  mov     w0, w22
    b       99f
90: adrp    x0, psh_str_touch_usage
    add     x0, x0, :lo12:psh_str_touch_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_stat:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    90f
    mov     w21, #1
    mov     w22, #0
1:  cmp     w21, w19
    b.ge    8f
    sub     sp, sp, #288
    ldr     x0, [x20, w21, uxtw #3]
    mov     x1, sp
    stp     x21, x20, [sp, #-16]!
    bl      psh_stat
    ldp     x21, x20, [sp], #16
    cbnz    w0, 2f
    adrp    x0, psh_str_stat_file
    add     x0, x0, :lo12:psh_str_stat_file
    bl      psh_print
    ldr     x0, [x20, w21, uxtw #3]
    bl      psh_print
    bl      psh_nl
    adrp    x0, psh_str_stat_size
    add     x0, x0, :lo12:psh_str_stat_size
    bl      psh_print
    ldr     x0, [sp, #256]
    bl      psh_print_dec
    adrp    x0, psh_str_stat_type
    add     x0, x0, :lo12:psh_str_stat_type
    bl      psh_print
    ldr     w0, [sp, #268]
    cmp     w0, #1
    b.ne    11f
    adrp    x0, psh_str_dir_word
    add     x0, x0, :lo12:psh_str_dir_word
    b       12f
11: adrp    x0, psh_str_file_word
    add     x0, x0, :lo12:psh_str_file_word
12: bl      psh_print
    bl      psh_nl
    adrp    x0, psh_str_stat_id
    add     x0, x0, :lo12:psh_str_stat_id
    bl      psh_print
    ldr     w0, [sp, #264]
    bl      psh_print_dec
    adrp    x0, psh_str_stat_owner
    add     x0, x0, :lo12:psh_str_stat_owner
    bl      psh_print
    ldrh    w0, [sp, #276]
    bl      psh_print_dec
    adrp    x0, psh_str_stat_mode
    add     x0, x0, :lo12:psh_str_stat_mode
    bl      psh_print
    ldrh    w0, [sp, #278]
    // modo em octal
    sub     sp, sp, #32
    mov     x1, sp
    mov     x1, x0
    mov     x0, sp
    bl      psh_fmt_oct
    mov     x0, sp
    bl      psh_print
    add     sp, sp, #32
    bl      psh_nl
    b       7f
2:  adrp    x0, psh_str_stat_colon
    add     x0, x0, :lo12:psh_str_stat_colon
    bl      psh_eprint
    ldr     x0, [x20, w21, uxtw #3]
    bl      psh_eprint
    adrp    x0, psh_str_no_such
    add     x0, x0, :lo12:psh_str_no_such
    bl      psh_eprint
    mov     w22, #1
7:  add     sp, sp, #288
    add     w21, w21, #1
    b       1b
8:  mov     w0, w22
    b       99f
90: adrp    x0, psh_str_stat_usage
    add     x0, x0, :lo12:psh_str_stat_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_df:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    sub     sp, sp, #64
    mov     x0, sp
    bl      fs_space_info
    cbnz    w0, 9f
    adrp    x0, psh_str_df_head
    add     x0, x0, :lo12:psh_str_df_head
    bl      psh_print
    adrp    x0, psh_str_df_fs
    add     x0, x0, :lo12:psh_str_df_fs
    bl      psh_print
    ldr     x0, [sp]
    lsr     x0, x0, #10
    bl      psh_print_dec
    mov     w0, #9
    bl      pish_putc
    ldr     x0, [sp, #8]
    lsr     x0, x0, #10
    bl      psh_print_dec
    mov     w0, #9
    bl      pish_putc
    ldr     x0, [sp, #16]
    lsr     x0, x0, #10
    bl      psh_print_dec
    mov     w0, #9
    bl      pish_putc
    // percentagem usado
    ldr     x0, [sp, #8]
    mov     x1, #100
    mul     x0, x0, x1
    ldr     x1, [sp]
    cbz     x1, 1f
    udiv    x0, x0, x1
1:  bl      psh_print_dec
    mov     w0, #'%'
    bl      pish_putc
    mov     w0, #9
    bl      pish_putc
    adrp    x0, psh_str_df_mount
    add     x0, x0, :lo12:psh_str_df_mount
    bl      psh_print
    bl      psh_nl
    adrp    x0, psh_str_df_entries
    add     x0, x0, :lo12:psh_str_df_entries
    bl      psh_print
    ldr     w0, [sp, #24]
    bl      psh_print_dec
    mov     w0, #'/'
    bl      pish_putc
    ldr     w0, [sp, #28]
    bl      psh_print_dec
    bl      psh_nl
    add     sp, sp, #64
    mov     w0, #0
    b       99f
9:  add     sp, sp, #64
    adrp    x0, psh_str_df_fail
    add     x0, x0, :lo12:psh_str_df_fail
    bl      psh_eprint
    mov     w0, #1
99: ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #48
    ret

// du: soma recursiva (fs_stats global se raiz; senao walk)
psh_b_du:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #0                 // -h
    mov     w22, #1
    mov     x0, #0
    str     x0, [sp, #40]
1:  cmp     w22, w19
    b.ge    3f
    ldr     x0, [x20, w22, uxtw #3]
    adrp    x1, psh_str_dash_h
    add     x1, x1, :lo12:psh_str_dash_h
    bl      psh_streq
    cbz     w0, 2f
    mov     w21, #1
    b       21f
2:  str     x22, [sp, #40]
21: add     w22, w22, #1
    b       1b
3:  ldr     x0, [sp, #40]
    cbz     x0, 4f
    ldr     x0, [x20, x0, lsl #3]
    b       5f
4:  adrp    x0, psh_str_dot
    add     x0, x0, :lo12:psh_str_dot
5:  mov     x19, x0
    bl      psh_du_path
    mov     x22, x0
    cbz     w21, 6f
    mov     x0, x22
    bl      psh_print_size_human
    b       7f
6:  mov     x0, x22
    lsr     x0, x0, #10
    bl      psh_print_dec
7:  mov     w0, #9
    bl      pish_putc
    mov     x0, x19
    bl      psh_print
    bl      psh_nl
    mov     w0, #0
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// psh_du_path: x0=caminho -> x0=bytes total
psh_du_path:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    sub     sp, sp, #288
    mov     x1, sp
    bl      psh_stat
    cbnz    w0, 90f
    ldr     w0, [sp, #268]
    cmp     w0, #1
    b.eq    1f
    ldr     x0, [sp, #256]
    add     sp, sp, #288
    b       99f
1:  add     sp, sp, #288
    mov     x0, x19
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    mov     x1, x19
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    bl      psh_resolve_into
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    mov     w2, #128
    bl      fs_list_path
    cmp     w0, #0
    b.lt    90f
    mov     w20, w0
    // copiar entradas (recursao)
    bl      psh_depth_idx
    mov     x1, #(128*288)
    mul     x0, x0, x1
    adrp    x1, psh_walk_pool
    add     x1, x1, :lo12:psh_walk_pool
    add     x21, x0, x1
    mov     x0, x21
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    mov     x2, #(128*288)
    bl      psh_memcpy
    // guardar caminho resolvido nivel
    bl      psh_depth_idx
    mov     x1, #1024
    mul     x0, x0, x1
    adrp    x1, psh_cp_pool
    add     x1, x1, :lo12:psh_cp_pool
    add     x22, x0, x1
    mov     x0, x22
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #512
    bl      psh_strcpy_lim
    mov     x23, #0                 // total
    mov     w24, #0
2:  cmp     w24, w20
    b.ge    8f
    mov     x0, #288
    mul     x0, x24, x0
    add     x0, x21, x0
    ldr     w1, [x0, #268]
    cmp     w1, #1
    b.eq    3f
    ldr     x1, [x0, #256]
    add     x23, x23, x1
    b       7f
3:  adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    mov     x1, x22
    mov     w2, #PISH_PATH_MAX
    stp     x24, x20, [sp, #-16]!
    bl      psh_strcpy_lim
    ldp     x24, x20, [sp], #16
    adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    adrp    x1, psh_str_slash
    add     x1, x1, :lo12:psh_str_slash
    mov     w2, #PISH_PATH_MAX
    stp     x24, x20, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x24, x20, [sp], #16
    mov     x0, #288
    mul     x0, x24, x0
    add     x1, x21, x0
    adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    mov     w2, #PISH_PATH_MAX
    stp     x24, x20, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x24, x20, [sp], #16
    adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    stp     x24, x20, [sp, #-16]!
    bl      psh_du_path
    ldp     x24, x20, [sp], #16
    add     x23, x23, x0
7:  add     w24, w24, #1
    b       2b
8:  mov     x0, x23
    b       99f
90: mov     x0, #0
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_b_find:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     x20, x1
    adrp    x21, psh_str_dot
    add     x21, x21, :lo12:psh_str_dot       // caminho
    mov     x22, #0                 // -name padrao
    mov     w23, #0                 // -type 0/1=f/2=d
    mov     w24, #1
1:  cmp     w24, w19
    b.ge    3f
    ldr     x0, [x20, w24, uxtw #3]
    adrp    x1, psh_str_dash_name
    add     x1, x1, :lo12:psh_str_dash_name
    bl      psh_streq
    cbz     w0, 11f
    add     w24, w24, #1
    cmp     w24, w19
    b.ge    90f
    ldr     x22, [x20, w24, uxtw #3]
    b       19f
11: ldr     x0, [x20, w24, uxtw #3]
    adrp    x1, psh_str_dash_type
    add     x1, x1, :lo12:psh_str_dash_type
    bl      psh_streq
    cbz     w0, 12f
    add     w24, w24, #1
    cmp     w24, w19
    b.ge    90f
    ldr     x0, [x20, w24, uxtw #3]
    ldrb    w0, [x0]
    cmp     w0, #'f'
    b.ne    111f
    mov     w23, #1
    b       19f
111:cmp     w0, #'d'
    b.ne    90f
    mov     w23, #2
    b       19f
12: ldr     x21, [x20, w24, uxtw #3]
19: add     w24, w24, #1
    b       1b
3:  mov     x0, x21
    mov     x1, x22
    mov     w2, w23
    mov     w3, #0
    bl      psh_find_walk
    b       99f
90: adrp    x0, psh_str_find_usage
    add     x0, x0, :lo12:psh_str_find_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// psh_find_walk: x0=caminho x1=padrao w2=tipo w3=profund.
psh_find_walk:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     w22, w3
    cmp     w22, #12
    b.ge    8f
    // imprimir se casa (raiz sempre se sem filtros)
    mov     x0, x19
    bl      psh_is_dir
    mov     w23, w0
    cmp     w21, #1
    b.ne    1f
    cbnz    w23, 2f
    b       11f
1:  cmp     w21, #2
    b.ne    11f
    cbz     w23, 2f
11: cbz     x20, 12f
    mov     x0, x19
    bl      psh_basename
    mov     x1, x0
    mov     x0, x20
    bl      psh_glob_match
    cbz     w0, 2f
12: mov     x0, x19
    bl      psh_print
    bl      psh_nl
2:  cbz     w23, 8f
    mov     x0, x19
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    mov     x1, x19
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    bl      psh_resolve_into
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    mov     w2, #128
    bl      fs_list_path
    cmp     w0, #0
    b.lt    8f
    mov     w24, w0
    // buffers por profundidade (walk pool indexado prof%5)
    mov     w0, w22
21: mov     x1, #(128*288)
    mul     x0, x0, x1
    adrp    x1, psh_find_pool
    add     x1, x1, :lo12:psh_find_pool
    add     x25, x0, x1
    mov     x0, x25
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    mov     x2, #(128*288)
    bl      psh_memcpy
    mov     w26, #0
3:  cmp     w26, w24
    b.ge    8f
    mov     x0, #288
    mul     x0, x26, x0
    add     x27, x25, x0
    adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    mov     x1, x19
    mov     w2, #PISH_PATH_MAX
    stp     x26, x24, [sp, #-16]!
    bl      psh_strcpy_lim
    ldp     x26, x24, [sp], #16
    // evitar // se caminho termina /
    adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    bl      psh_strlen
    cbz     x0, 31f
    sub     x0, x0, #1
    adrp    x1, psh_cp_child_src
    add     x1, x1, :lo12:psh_cp_child_src
    ldrb    w0, [x1, x0]
    cmp     w0, #'/'
    b.eq    32f
31: adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    adrp    x1, psh_str_slash
    add     x1, x1, :lo12:psh_str_slash
    mov     w2, #PISH_PATH_MAX
    stp     x26, x24, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x26, x24, [sp], #16
32: adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    mov     x1, x27
    mov     w2, #PISH_PATH_MAX
    stp     x26, x24, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x26, x24, [sp], #16
    adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    mov     x1, x20
    mov     w2, w21
    add     w3, w22, #1
    stp     x26, x24, [sp, #-16]!
    bl      psh_find_walk
    ldp     x26, x24, [sp], #16
    add     w26, w26, #1
    b       3b
8:  mov     w0, #0
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ---------- date / uptime / free ----------
psh_b_date:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    adrp    x0, ntp_synced
    add     x0, x0, :lo12:ntp_synced
    ldr     w0, [x0]
    cbz     w0, 90f
    cmp     w19, #2
    b.lt    1f
    ldr     x21, [x20, #8]
    ldrb    w0, [x21]
    cmp     w0, #'+'
    b.ne    91f
    add     x21, x21, #1
    b       2f
1:  adrp    x21, psh_str_date_default
    add     x21, x21, :lo12:psh_str_date_default
2:  ldrb    w0, [x21]
    cbz     w0, 8f
    cmp     w0, #'%'
    b.ne    3f
    ldrb    w0, [x21, #1]
    cbz     w0, 8f
    add     x21, x21, #2
    cmp     w0, #'%'
    b.eq    31f
    cmp     w0, #'Y'
    b.eq    32f
    cmp     w0, #'m'
    b.eq    33f
    cmp     w0, #'d'
    b.eq    34f
    cmp     w0, #'H'
    b.eq    35f
    cmp     w0, #'M'
    b.eq    36f
    cmp     w0, #'S'
    b.eq    37f
    cmp     w0, #'s'
    b.eq    38f
    cmp     w0, #'F'
    b.eq    39f
    cmp     w0, #'T'
    b.eq    40f
    cmp     w0, #'a'
    b.eq    41f
    cmp     w0, #'A'
    b.eq    41f
    cmp     w0, #'b'
    b.eq    42f
    cmp     w0, #'B'
    b.eq    42f
    cmp     w0, #'e'
    b.eq    43f
    cmp     w0, #'j'
    b.eq    44f
    cmp     w0, #'u'
    b.eq    45f
    cmp     w0, #'p'
    b.eq    46f
    cmp     w0, #'I'
    b.eq    47f
    mov     w0, #'%'
    bl      pish_putc
    sub     x21, x21, #1
    ldrb    w0, [x21]
    bl      pish_putc
    add     x21, x21, #1
    b       2b
31: mov     w0, #'%'
    bl      pish_putc
    b       2b
32: adrp    x0, wall_year
    add     x0, x0, :lo12:wall_year
    ldr     w0, [x0]
    bl      psh_print_dec
    b       2b
33: adrp    x0, wall_month
    add     x0, x0, :lo12:wall_month
    ldr     w0, [x0]
    bl      psh_print_pad2
    b       2b
34: adrp    x0, wall_day
    add     x0, x0, :lo12:wall_day
    ldr     w0, [x0]
    bl      psh_print_pad2
    b       2b
35: adrp    x0, wall_hour
    add     x0, x0, :lo12:wall_hour
    ldr     w0, [x0]
    bl      psh_print_pad2
    b       2b
36: adrp    x0, wall_min
    add     x0, x0, :lo12:wall_min
    ldr     w0, [x0]
    bl      psh_print_pad2
    b       2b
37: adrp    x0, wall_sec
    add     x0, x0, :lo12:wall_sec
    ldr     w0, [x0]
    bl      psh_print_pad2
    b       2b
38: bl      wall_now_unix_ms
    mov     x1, #1000
    sdiv    x0, x0, x1
    bl      psh_print_dec
    b       2b
39: adrp    x0, wall_year
    add     x0, x0, :lo12:wall_year
    ldr     w0, [x0]
    bl      psh_print_dec
    mov     w0, #'-'
    bl      pish_putc
    adrp    x0, wall_month
    add     x0, x0, :lo12:wall_month
    ldr     w0, [x0]
    bl      psh_print_pad2
    mov     w0, #'-'
    bl      pish_putc
    adrp    x0, wall_day
    add     x0, x0, :lo12:wall_day
    ldr     w0, [x0]
    bl      psh_print_pad2
    b       2b
40: adrp    x0, wall_hour
    add     x0, x0, :lo12:wall_hour
    ldr     w0, [x0]
    bl      psh_print_pad2
    mov     w0, #':'
    bl      pish_putc
    adrp    x0, wall_min
    add     x0, x0, :lo12:wall_min
    ldr     w0, [x0]
    bl      psh_print_pad2
    mov     w0, #':'
    bl      pish_putc
    adrp    x0, wall_sec
    add     x0, x0, :lo12:wall_sec
    ldr     w0, [x0]
    bl      psh_print_pad2
    b       2b
41: bl      psh_weekday
    adrp    x1, psh_weekdays
    add     x1, x1, :lo12:psh_weekdays
    ldr     x0, [x1, x0, lsl #3]
    bl      psh_print
    b       2b
42: adrp    x0, wall_month
    add     x0, x0, :lo12:wall_month
    ldr     w0, [x0]
    sub     w0, w0, #1
    cmp     w0, #11
    b.hi    2b
    adrp    x1, psh_months
    add     x1, x1, :lo12:psh_months
    ldr     x0, [x1, w0, uxtw #3]
    bl      psh_print
    b       2b
43: adrp    x0, wall_day
    add     x0, x0, :lo12:wall_day
    ldr     w0, [x0]
    cmp     w0, #10
    b.ge    431f
    mov     w0, #' '
    bl      pish_putc
    adrp    x0, wall_day
    add     x0, x0, :lo12:wall_day
    ldr     w0, [x0]
431:bl      psh_print_dec
    b       2b
44: bl      psh_day_of_year
    bl      psh_print_dec
    b       2b
45: bl      psh_weekday
    cbnz    w0, 451f
    mov     w0, #7
451:bl      psh_print_dec
    b       2b
46: adrp    x0, wall_hour
    add     x0, x0, :lo12:wall_hour
    ldr     w0, [x0]
    cmp     w0, #12
    b.lt    461f
    adrp    x0, psh_str_pm
    add     x0, x0, :lo12:psh_str_pm
    b       462f
461:adrp    x0, psh_str_am
    add     x0, x0, :lo12:psh_str_am
462:bl      psh_print
    b       2b
47: adrp    x0, wall_hour
    add     x0, x0, :lo12:wall_hour
    ldr     w0, [x0]
    mov     w1, #12
    udiv    w2, w0, w1
    msub    w0, w2, w1, w0
    cbnz    w0, 471f
    mov     w0, #12
471:bl      psh_print_pad2
    b       2b
3:  mov     w0, w0
    stp     x21, x20, [sp, #-16]!
    bl      pish_putc
    ldp     x21, x20, [sp], #16
    add     x21, x21, #1
    b       2b
8:  bl      psh_nl
    mov     w0, #0
    b       99f
90: adrp    x0, psh_str_date_no_clock
    add     x0, x0, :lo12:psh_str_date_no_clock
    bl      psh_eprint
    mov     w0, #1
    b       99f
91: adrp    x0, psh_str_date_usage
    add     x0, x0, :lo12:psh_str_date_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// dia da semana 0=domingo (Sakamoto)
psh_weekday:
    adrp    x0, wall_year
    add     x0, x0, :lo12:wall_year
    ldr     w0, [x0]
    adrp    x1, wall_month
    add     x1, x1, :lo12:wall_month
    ldr     w1, [x1]
    adrp    x2, wall_day
    add     x2, x2, :lo12:wall_day
    ldr     w2, [x2]
    cmp     w1, #3
    b.ge    1f
    sub     w0, w0, #1
1:  mov     w3, #4
    udiv    w4, w0, w3
    add     w0, w0, w4
    mov     w3, #100
    udiv    w4, w0, w3
    // cuidado: formula usa y original; refazer simples:
    adrp    x0, wall_year
    add     x0, x0, :lo12:wall_year
    ldr     w0, [x0]
    adrp    x1, wall_month
    add     x1, x1, :lo12:wall_month
    ldr     w1, [x1]
    cmp     w1, #3
    b.ge    2f
    sub     w0, w0, #1
2:  mov     w3, #4
    udiv    w4, w0, w3
    mov     w5, #100
    udiv    w6, w0, w5
    mov     w5, #400
    udiv    w7, w0, w5
    add     w0, w0, w4
    sub     w0, w0, w6
    add     w0, w0, w7
    sub     w1, w1, #1
    adrp    x3, psh_sakamoto
    add     x3, x3, :lo12:psh_sakamoto
    ldrb    w1, [x3, x1]
    add     w0, w0, w1
    add     w0, w0, w2
    mov     w3, #7
    udiv    w4, w0, w3
    msub    w0, w4, w3, w0
    ret

psh_day_of_year:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, wall_month
    add     x0, x0, :lo12:wall_month
    ldr     w19, [x0]
    mov     w0, #0
    mov     w1, #1
1:  cmp     w1, w19
    b.ge    2f
    sub     w2, w1, #1
    adrp    x3, psh_month_days
    add     x3, x3, :lo12:psh_month_days
    ldrb    w2, [x3, x2]
    add     w0, w0, w2
    add     w1, w1, #1
    b       1b
2:  adrp    x1, wall_day
    add     x1, x1, :lo12:wall_day
    ldr     w1, [x1]
    add     w0, w0, w1
    cmp     w19, #2
    b.le    8f
    adrp    x1, wall_year
    add     x1, x1, :lo12:wall_year
    ldr     w1, [x1]
    tst     w1, #3
    b.ne    8f
    mov     w2, #100
    udiv    w3, w1, w2
    msub    w3, w3, w2, w1
    cbz     w3, 3f
    add     w0, w0, #1
    b       8f
3:  mov     w2, #400
    udiv    w3, w1, w2
    msub    w3, w3, w2, w1
    cbnz    w3, 8f
    add     w0, w0, #1
8:  ldp     x19, x30, [sp], #16
    ret

psh_b_uptime:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      psh_now_ms
    mov     x19, x0
    adrp    x0, ntp_synced
    add     x0, x0, :lo12:ntp_synced
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, wall_hour
    add     x0, x0, :lo12:wall_hour
    ldr     w0, [x0]
    bl      psh_print_pad2
    mov     w0, #':'
    bl      pish_putc
    adrp    x0, wall_min
    add     x0, x0, :lo12:wall_min
    ldr     w0, [x0]
    bl      psh_print_pad2
    mov     w0, #':'
    bl      pish_putc
    adrp    x0, wall_sec
    add     x0, x0, :lo12:wall_sec
    ldr     w0, [x0]
    bl      psh_print_pad2
    adrp    x0, psh_str_uptime_up
    add     x0, x0, :lo12:psh_str_uptime_up
    bl      psh_print
    b       2f
1:  adrp    x0, psh_str_uptime_no_clock
    add     x0, x0, :lo12:psh_str_uptime_no_clock
    bl      psh_print
2:  movz    x0, #23552
    movk    x0, #1318, lsl #16
    udiv    x1, x19, x0
    cbz     x1, 3f
    mov     x0, x1
    bl      psh_print_dec
    adrp    x0, psh_str_days
    add     x0, x0, :lo12:psh_str_days
    bl      psh_print
3:  movz    x0, #61056
    movk    x0, #54, lsl #16
    udiv    x1, x19, x0
    mov     x2, #24
    udiv    x3, x1, x2
    msub    x1, x3, x2, x1
    mov     x0, x1
    bl      psh_print_dec
    mov     w0, #':'
    bl      pish_putc
    mov     x0, #60000
    udiv    x1, x19, x0
    mov     x2, #60
    udiv    x3, x1, x2
    msub    x1, x3, x2, x1
    mov     x0, x1
    bl      psh_print_pad2
    adrp    x0, psh_str_uptime_users
    add     x0, x0, :lo12:psh_str_uptime_users
    bl      psh_print
    bl      psh_nl
    mov     w0, #0
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_b_free:
    stp     x19, x30, [sp, #-16]!
    sub     sp, sp, #48
    mov     x0, sp
    bl      heap_stats
    adrp    x0, psh_str_free_head
    add     x0, x0, :lo12:psh_str_free_head
    bl      psh_print
    adrp    x0, psh_str_free_heap
    add     x0, x0, :lo12:psh_str_free_heap
    bl      psh_print
    ldr     x0, [sp]
    lsr     x0, x0, #10
    bl      psh_print_dec
    mov     w0, #9
    bl      pish_putc
    ldr     x0, [sp, #8]
    lsr     x0, x0, #10
    bl      psh_print_dec
    mov     w0, #9
    bl      pish_putc
    ldr     x0, [sp, #16]
    lsr     x0, x0, #10
    bl      psh_print_dec
    mov     w0, #9
    bl      pish_putc
    ldr     x0, [sp, #24]
    lsr     x0, x0, #10
    bl      psh_print_dec
    bl      psh_nl
    adrp    x0, psh_str_free_blocks
    add     x0, x0, :lo12:psh_str_free_blocks
    bl      psh_print
    ldr     x0, [sp, #32]
    bl      psh_print_dec
    adrp    x0, psh_str_free_errors
    add     x0, x0, :lo12:psh_str_free_errors
    bl      psh_print
    ldr     x0, [sp, #40]
    bl      psh_print_dec
    bl      psh_nl
    add     sp, sp, #48
    mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret

// ---------- ps / kill / jobs ----------
psh_b_ps:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adrp    x0, psh_str_ps_head
    add     x0, x0, :lo12:psh_str_ps_head
    bl      psh_print
    // PID 1 pish
    mov     x0, #1
    bl      psh_print_dec
    mov     w0, #9
    bl      pish_putc
    adrp    x0, psh_str_ps_run
    add     x0, x0, :lo12:psh_str_ps_run
    bl      psh_print
    mov     w0, #9
    bl      pish_putc
    adrp    x0, psh_str_ps_pish
    add     x0, x0, :lo12:psh_str_ps_pish
    bl      psh_print
    bl      psh_nl
    // jobs
    mov     w19, #0
1:  cmp     w19, #8
    b.ge    2f
    mov     x0, #640
    mul     x0, x19, x0
    adrp    x1, psh_jobs
    add     x1, x1, :lo12:psh_jobs
    add     x20, x0, x1
    ldr     w0, [x20, #512]
    cbz     w0, 19f
    ldr     w0, [x20, #520]
    bl      psh_print_dec
    mov     w0, #9
    bl      pish_putc
    ldr     w0, [x20, #512]
    bl      psh_job_state_text
    bl      psh_print
    mov     w0, #9
    bl      pish_putc
    mov     x0, x20
    bl      psh_print
    adrp    x0, psh_str_ps_job
    add     x0, x0, :lo12:psh_str_ps_job
    bl      psh_print
    ldr     w0, [x20, #516]
    bl      psh_print_dec
    mov     w0, #']'
    bl      pish_putc
    bl      psh_nl
19: add     w19, w19, #1
    b       1b
2:  // apps de fabrica abertas: PID 200+id
    mov     w19, #0
21: cmp     w19, #18
    b.ge    3f
    mov     w0, w19
    stp     x19, x20, [sp, #-16]!
    bl      app_is_open
    ldp     x19, x20, [sp], #16
    cbz     w0, 29f
    add     w0, w19, #200
    bl      psh_print_dec
    mov     w0, #9
    bl      pish_putc
    adrp    x0, psh_str_ps_run
    add     x0, x0, :lo12:psh_str_ps_run
    bl      psh_print
    mov     w0, #9
    bl      pish_putc
    mov     w0, w19
    bl      psh_app_name_by_id
    bl      psh_print
    adrp    x0, psh_str_ps_app
    add     x0, x0, :lo12:psh_str_ps_app
    bl      psh_print
    bl      psh_nl
29: add     w19, w19, #1
    b       21b
3:  // tarefas do nucleo: PID 300+i
    mov     w19, #0
31: cmp     w19, #8
    b.ge    8f
    mov     x0, #64
    mul     x0, x19, x0
    adrp    x1, sched_tasks
    add     x1, x1, :lo12:sched_tasks
    add     x20, x0, x1
    ldr     x0, [x20]
    cbz     x0, 39f
    add     w0, w19, #300
    bl      psh_print_dec
    mov     w0, #9
    bl      pish_putc
    ldr     x0, [x20]
    bl      psh_task_state_text
    bl      psh_print
    mov     w0, #9
    bl      pish_putc
    adrp    x0, psh_str_ps_task
    add     x0, x0, :lo12:psh_str_ps_task
    bl      psh_print
    mov     w0, w19
    bl      psh_print_dec
    adrp    x0, psh_str_ps_switches
    add     x0, x0, :lo12:psh_str_ps_switches
    bl      psh_print
    ldr     x0, [x20, #40]
    bl      psh_print_dec
    bl      psh_nl
39: add     w19, w19, #1
    b       31b
8:  mov     w0, #0
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_job_state_text:                 // w0=estado -> x0 texto
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    cmp     w0, #3
    b.eq    3f
    cmp     w0, #4
    b.eq    4f
    adrp    x0, psh_str_job_free
    add     x0, x0, :lo12:psh_str_job_free
    ret
1:  adrp    x0, psh_str_job_running
    add     x0, x0, :lo12:psh_str_job_running
    ret
2:  adrp    x0, psh_str_job_queued
    add     x0, x0, :lo12:psh_str_job_running
    ret
3:  adrp    x0, psh_str_job_stopped
    add     x0, x0, :lo12:psh_str_job_stopped
    ret
4:  adrp    x0, psh_str_job_done
    add     x0, x0, :lo12:psh_str_job_done
    ret

psh_task_state_text:
    cmp     x0, #1
    b.eq    1f
    cmp     x0, #2
    b.eq    2f
    cmp     x0, #3
    b.eq    3f
    cmp     x0, #4
    b.eq    4f
    adrp    x0, psh_str_task_free
    add     x0, x0, :lo12:psh_str_task_free
    ret
1:  adrp    x0, psh_str_task_ready
    add     x0, x0, :lo12:psh_str_task_ready
    ret
2:  adrp    x0, psh_str_task_running
    add     x0, x0, :lo12:psh_str_task_running
    ret
3:  adrp    x0, psh_str_task_sleep
    add     x0, x0, :lo12:psh_str_task_sleep
    ret
4:  adrp    x0, psh_str_task_done
    add     x0, x0, :lo12:psh_str_task_done
    ret

psh_app_name_by_id:                 // w0=id -> x0 nome
    mov     w1, w0
    adrp    x0, psh_app_names
    add     x0, x0, :lo12:psh_app_names
1:  ldr     x2, [x0]
    cbz     x2, 9f
    ldr     w3, [x0, #8]
    cmp     w3, w1
    b.eq    8f
    add     x0, x0, #16
    b       1b
8:  mov     x0, x2
    ret
9:  adrp    x0, psh_str_app_word
    add     x0, x0, :lo12:psh_str_app_word
    ret

psh_b_kill:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #15                // sinal
    mov     w22, #1
    mov     w23, #0
    mov     w24, #0
1:  cmp     w22, w19
    b.ge    8f
    ldr     x0, [x20, w22, uxtw #3]
    ldrb    w0, [x0]
    cmp     w0, #'-'
    b.ne    3f
    ldr     x0, [x20, w22, uxtw #3]
    ldrb    w0, [x0, #1]
    cbz     w0, 3f
    // -l listar sinais
    cmp     w0, #'l'
    b.ne    11f
    adrp    x0, psh_str_kill_list
    add     x0, x0, :lo12:psh_str_kill_list
    bl      psh_print
    mov     w24, #1
    b       7f
11: ldr     x0, [x20, w22, uxtw #3]
    add     x0, x0, #1
    bl      psh_signal_number
    cmp     w0, #0
    b.lt    90f
    mov     w21, w0
    b       7f
3:  mov     w24, #1
    ldr     x0, [x20, w22, uxtw #3]
    mov     w1, w21
    stp     x22, x20, [sp, #-16]!
    bl      psh_kill_one
    ldp     x22, x20, [sp], #16
    cbz     w0, 7f
    mov     w23, #1
7:  add     w22, w22, #1
    b       1b
8:  cbz     w24, 91f
    mov     w0, w23
    b       99f
90: adrp    x0, psh_str_kill_bad_sig
    add     x0, x0, :lo12:psh_str_kill_bad_sig
    bl      psh_eprint
    mov     w0, #2
    b       99f
91: adrp    x0, psh_str_kill_usage
    add     x0, x0, :lo12:psh_str_kill_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_signal_number:                  // x0=nome/num -> w0 ou -1
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    ldrb    w0, [x19]
    bl      psh_is_digit
    cbz     w0, 1f
    mov     x0, x19
    bl      psh_parse_i64
    cbz     w2, 9f
    mov     w0, w0
    b       99f
1:  mov     x0, x19
    adrp    x1, psh_str_sig_term
    add     x1, x1, :lo12:psh_str_sig_term
    bl      psh_strieq
    cbnz    w0, 15f
    mov     x0, x19
    adrp    x1, psh_str_sig_kill
    add     x1, x1, :lo12:psh_str_sig_kill
    bl      psh_strieq
    cbnz    w0, 19f
    mov     x0, x19
    adrp    x1, psh_str_sig_int
    add     x1, x1, :lo12:psh_str_sig_int
    bl      psh_strieq
    cbnz    w0, 12f
    mov     x0, x19
    adrp    x1, psh_str_sig_stop
    add     x1, x1, :lo12:psh_str_sig_stop
    bl      psh_strieq
    cbnz    w0, 119f
    mov     x0, x19
    adrp    x1, psh_str_sig_cont
    add     x1, x1, :lo12:psh_str_sig_cont
    bl      psh_strieq
    cbnz    w0, 118f
    mov     x0, x19
    adrp    x1, psh_str_sig_hup
    add     x1, x1, :lo12:psh_str_sig_hup
    bl      psh_strieq
    cbnz    w0, 11f
    mov     x0, x19
    adrp    x1, psh_str_sig_usr1
    add     x1, x1, :lo12:psh_str_sig_usr1
    bl      psh_strieq
    cbnz    w0, 110f
    mov     x0, x19
    adrp    x1, psh_str_sig_usr2
    add     x1, x1, :lo12:psh_str_sig_usr2
    bl      psh_strieq
    cbnz    w0, 112f
    mov     x0, x19
    adrp    x1, psh_str_sig_quit
    add     x1, x1, :lo12:psh_str_sig_quit
    bl      psh_strieq
    cbnz    w0, 13f
9:  mov     w0, #-1
    b       99f
11: mov     w0, #1
    b       99f
12: mov     w0, #2
    b       99f
13: mov     w0, #3
    b       99f
15: mov     w0, #15
    b       99f
18: mov     w0, #18
    b       99f
19: mov     w0, #9
    b       99f
110:mov     w0, #10
    b       99f
112:mov     w0, #12
    b       99f
118:mov     w0, #18
    b       99f
119:mov     w0, #19
99: ldp     x19, x30, [sp], #16
    ret

// psh_kill_one: x0=alvo w1=sinal
psh_kill_one:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    ldrb    w0, [x19]
    cmp     w0, #'%'
    b.eq    1f
    mov     x0, x19
    bl      psh_parse_i64
    cbz     w2, 90f
    mov     w21, w0                 // pid
    cmp     w21, #1
    b.eq    91f
    cmp     w21, #200
    b.lt    1f
    cmp     w21, #218
    b.ge    2f
    // app de fabrica
    sub     w21, w21, #200
    cmp     w20, #0
    b.eq    8f
    cmp     w20, #19
    b.eq    92f
    cmp     w20, #18
    b.eq    92f
    mov     w0, w21
    bl      app_close
    b       8f
2:  cmp     w21, #300
    b.lt    1f
    cmp     w21, #308
    b.ge    90f
    adrp    x0, psh_str_kill_kernel
    add     x0, x0, :lo12:psh_str_kill_kernel
    bl      psh_eprint
    mov     w0, #1
    b       99f
1:  mov     x0, x19
    bl      psh_job_find
    cbz     x0, 90f
    mov     x21, x0
    cmp     w20, #0
    b.eq    8f
    cmp     w20, #19
    b.eq    3f
    cmp     w20, #18
    b.eq    4f
    // terminar job
    mov     w0, #4
    str     w0, [x21, #512]
    add     w0, w20, #128
    str     w0, [x21, #524]
    b       8f
3:  ldr     w0, [x21, #512]
    cmp     w0, #1
    b.ne    8f
    bl      psh_now_ms
    ldr     x1, [x21, #528]
    sub     x0, x1, x0
    cmp     x0, #0
    b.ge    31f
    mov     x0, #0
31: str     x0, [x21, #536]
    mov     w0, #3
    str     w0, [x21, #512]
    b       8f
4:  ldr     w0, [x21, #512]
    cmp     w0, #3
    b.ne    8f
    bl      psh_now_ms
    ldr     x1, [x21, #536]
    add     x0, x0, x1
    str     x0, [x21, #528]
    mov     w0, #1
    str     w0, [x21, #512]
8:  mov     w0, #0
    b       99f
90: adrp    x0, psh_str_kill_colon
    add     x0, x0, :lo12:psh_str_kill_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_kill_no_proc
    add     x0, x0, :lo12:psh_str_kill_no_proc
    bl      psh_eprint
    mov     w0, #1
    b       99f
91: adrp    x0, psh_str_kill_self
    add     x0, x0, :lo12:psh_str_kill_self
    bl      psh_eprint
    mov     w0, #1
    b       99f
92: adrp    x0, psh_str_kill_app_stop
    add     x0, x0, :lo12:psh_str_kill_app_stop
    bl      psh_eprint
    mov     w0, #1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_jobs:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, #0                 // -l
    cmp     w0, #2
    b.lt    1f
    ldr     x0, [x1, #8]
    adrp    x1, psh_str_dash_l
    add     x1, x1, :lo12:psh_str_dash_l
    bl      psh_streq
    cbz     w0, 1f
    mov     w19, #1
1:  mov     w20, #0
2:  cmp     w20, #8
    b.ge    8f
    mov     x0, #640
    mul     x0, x20, x0
    adrp    x1, psh_jobs
    add     x1, x1, :lo12:psh_jobs
    add     x21, x0, x1
    ldr     w0, [x21, #512]
    cbz     w0, 29f
    mov     w0, #'['
    bl      pish_putc
    ldr     w0, [x21, #516]
    bl      psh_print_dec
    mov     w0, #']'
    bl      pish_putc
    mov     w0, #9
    bl      pish_putc
    cbz     w19, 21f
    ldr     w0, [x21, #520]
    bl      psh_print_dec
    mov     w0, #9
    bl      pish_putc
21: ldr     w0, [x21, #512]
    cmp     w0, #4
    b.ne    22f
    ldr     w0, [x21, #524]
    cbz     w0, 211f
    adrp    x0, psh_str_job_exit
    add     x0, x0, :lo12:psh_str_job_exit
    bl      psh_print
    ldr     w0, [x21, #524]
    bl      psh_print_dec
    b       23f
211:adrp    x0, psh_str_job_done2
    add     x0, x0, :lo12:psh_str_job_done2
    bl      psh_print
    b       23f
22: bl      psh_job_state_text
    bl      psh_print
23: mov     w0, #9
    bl      pish_putc
    mov     x0, x21
    bl      psh_print
    bl      psh_nl
    // jobs terminados sao libertados apos jobs (como bash
    // apos notificacao), exceto se ainda nao notificados?
    ldr     w0, [x21, #512]
    cmp     w0, #4
    b.ne    29f
    str     wzr, [x21, #512]
29: add     w20, w20, #1
    b       2b
8:  mov     w0, #0
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_fg:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    cmp     w0, #2
    b.lt    1f
    ldr     x0, [x1, #8]
    b       2f
1:  adrp    x0, psh_str_pct_pct
    add     x0, x0, :lo12:psh_str_pct_pct
2:  bl      psh_job_find
    cbz     x0, 90f
    mov     x19, x0
    mov     x0, x19
    bl      psh_print
    bl      psh_nl
    mov     x0, x19
    bl      psh_job_wait
    cmp     w0, #148
    b.ne    8f
    adrp    x0, psh_str_job_stopped_note
    add     x0, x0, :lo12:psh_str_job_stopped_note
    bl      psh_eprint
    mov     w0, #148
    b       99f
8:  // libertar
    str     wzr, [x19, #512]
    b       99f
90: adrp    x0, psh_str_fg_no_job
    add     x0, x0, :lo12:psh_str_fg_no_job
    bl      psh_eprint
    mov     w0, #1
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_b_bg:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    cmp     w0, #2
    b.lt    1f
    ldr     x0, [x1, #8]
    b       2f
1:  adrp    x0, psh_str_pct_pct
    add     x0, x0, :lo12:psh_str_pct_pct
2:  bl      psh_job_find
    cbz     x0, 90f
    mov     x19, x0
    ldr     w0, [x19, #512]
    cmp     w0, #3
    b.ne    3f
    // retomar sleep parado
    bl      psh_now_ms
    ldr     x1, [x19, #536]
    add     x0, x0, x1
    str     x0, [x19, #528]
    mov     w0, #1
    str     w0, [x19, #512]
    b       4f
3:  cmp     w0, #4
    b.eq    90f
4:  mov     w0, #'['
    bl      pish_putc
    ldr     w0, [x19, #516]
    bl      psh_print_dec
    adrp    x0, psh_str_bg_note
    add     x0, x0, :lo12:psh_str_bg_note
    bl      psh_print
    mov     x0, x19
    bl      psh_print
    adrp    x0, psh_str_amp_nl
    add     x0, x0, :lo12:psh_str_amp_nl
    bl      psh_print
    mov     w0, #0
    b       99f
90: adrp    x0, psh_str_bg_no_job
    add     x0, x0, :lo12:psh_str_bg_no_job
    bl      psh_eprint
    mov     w0, #1
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_b_wait:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    1f
    mov     w21, #1
    mov     w22, #0
11: cmp     w21, w19
    b.ge    8f
    ldr     x0, [x20, w21, uxtw #3]
    stp     x21, x20, [sp, #-16]!
    bl      psh_job_find
    ldp     x21, x20, [sp], #16
    cbz     x0, 12f
    stp     x0, x21, [sp, #-16]!
    bl      psh_job_wait
    mov     w22, w0
    ldp     x0, x21, [sp], #16
    str     wzr, [x0, #512]
    b       13f
12: mov     w22, #127
13: add     w21, w21, #1
    b       11b
8:  mov     w0, w22
    b       99f
1:  // esperar todos
    mov     w21, #0
    mov     w22, #0
21: cmp     w21, #8
    b.ge    81f
    mov     x0, #640
    mul     x0, x21, x0
    adrp    x1, psh_jobs
    add     x1, x1, :lo12:psh_jobs
    add     x0, x0, x1
    ldr     w1, [x0, #512]
    cbz     w1, 29f
    cmp     w1, #3
    b.eq    29f
    stp     x0, x21, [sp, #-16]!
    bl      psh_job_wait
    mov     w22, w0
    ldp     x0, x21, [sp], #16
    str     wzr, [x0, #512]
29: add     w21, w21, #1
    b       21b
81: mov     w0, w22
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_disown:
    stp     x19, x30, [sp, #-16]!
    cmp     w0, #2
    b.lt    1f
    ldr     x0, [x1, #8]
    b       2f
1:  adrp    x0, psh_str_pct_pct
    add     x0, x0, :lo12:psh_str_pct_pct
2:  bl      psh_job_find
    cbz     x0, 9f
    str     wzr, [x0, #512]
    mov     w0, #0
    b       99f
9:  adrp    x0, psh_str_disown_no_job
    add     x0, x0, :lo12:psh_str_disown_no_job
    bl      psh_eprint
    mov     w0, #1
99: ldp     x19, x30, [sp], #16
    ret

psh_b_sleep:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    90f
    mov     x21, #0
    mov     w22, #1
1:  cmp     w22, w19
    b.ge    2f
    ldr     x0, [x20, w22, uxtw #3]
    stp     x22, x20, [sp, #-16]!
    bl      psh_parse_duration_ms
    ldp     x22, x20, [sp], #16
    cmp     x0, #0
    b.lt    91f
    add     x21, x21, x0
    add     w22, w22, #1
    b       1b
2:  mov     x0, x21
    bl      psh_wait_ms
    cmp     w0, #148
    b.ne    99f
    // Ctrl+Z: criar job parado com o resto
    adrp    x0, psh_wait_remaining
    add     x0, x0, :lo12:psh_wait_remaining
    ldr     x21, [x0]
    adrp    x0, psh_str_sleep_word
    add     x0, x0, :lo12:psh_str_sleep_word
    bl      psh_job_create
    cbz     x0, 3f
    mov     w1, #3
    str     w1, [x0, #512]
    str     x21, [x0, #536]
    adrp    x0, psh_str_job_stopped_note
    add     x0, x0, :lo12:psh_str_job_stopped_note
    bl      psh_eprint
3:  mov     w0, #148
    b       99f
90: adrp    x0, psh_str_sleep_usage
    add     x0, x0, :lo12:psh_str_sleep_usage
    bl      psh_usage_err
    b       99f
91: adrp    x0, psh_str_sleep_bad
    add     x0, x0, :lo12:psh_str_sleep_bad
    bl      psh_eprint
    mov     w0, #1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- variaveis / ambiente ----------
psh_b_env:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, #0
1:  cmp     w19, #40
    b.ge    8f
    mov     x0, #208
    mul     x0, x19, x0
    adrp    x1, psh_vars
    add     x1, x1, :lo12:psh_vars
    add     x20, x0, x1
    ldrb    w0, [x20]
    cbz     w0, 19f
    mov     x0, x20
    bl      psh_print
    mov     w0, #'='
    bl      pish_putc
    add     x0, x20, #32
    bl      psh_print
    bl      psh_nl
19: add     w19, w19, #1
    b       1b
8:  mov     w0, #0
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_b_export:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    1f
    mov     w21, #1
    mov     w22, #0
2:  cmp     w21, w19
    b.ge    8f
    ldr     x0, [x20, w21, uxtw #3]
    adrp    x1, psh_str_dash_p
    add     x1, x1, :lo12:psh_str_dash_p
    bl      psh_streq
    cbnz    w0, 21f
    ldr     x0, [x20, w21, uxtw #3]
    stp     x21, x20, [sp, #-16]!
    bl      psh_is_assignment
    ldp     x21, x20, [sp], #16
    cbz     w0, 3f
    ldr     x0, [x20, w21, uxtw #3]
    adrp    x1, psh_param_name_buf
    add     x1, x1, :lo12:psh_param_name_buf
    adrp    x2, psh_param_val
    add     x2, x2, :lo12:psh_param_val
    stp     x21, x20, [sp, #-16]!
    bl      psh_parse_assignment
    adrp    x0, psh_param_name_buf
    add     x0, x0, :lo12:psh_param_name_buf
    adrp    x1, psh_param_val
    add     x1, x1, :lo12:psh_param_val
    mov     w2, #1
    bl      psh_var_set
    ldp     x21, x20, [sp], #16
    b       29f
3:  // nome so: garante existencia (valor vazio se nova)
    ldr     x0, [x20, w21, uxtw #3]
    stp     x21, x20, [sp, #-16]!
    bl      psh_var_find
    ldp     x21, x20, [sp], #16
    cbnz    x0, 29f
    ldr     x0, [x20, w21, uxtw #3]
    adrp    x1, psh_str_empty
    add     x1, x1, :lo12:psh_str_empty
    stp     x21, x20, [sp, #-16]!
    bl      psh_var_set
    ldp     x21, x20, [sp], #16
    b       29f
21: bl      psh_b_env
29: add     w21, w21, #1
    b       2b
1:  bl      psh_b_env
8:  mov     w0, #0
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_unset:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    mov     w0, #1
    str     w0, [sp, #24]
1:  ldr     w0, [sp, #24]
    cmp     w0, w19
    b.ge    8f
    ldr     x0, [x20, w0, uxtw #3]
    // funcao?
    stp     x20, x19, [sp, #-16]!
    bl      psh_func_find
    ldp     x20, x19, [sp], #16
    cbz     x0, 2f
    strb    wzr, [x0]
    b       3f
2:  ldr     w0, [sp, #24]
    ldr     x0, [x20, w0, uxtw #3]
    stp     x20, x19, [sp, #-16]!
    bl      psh_var_unset
    ldp     x20, x19, [sp], #16
3:  ldr     w0, [sp, #24]
    add     w0, w0, #1
    str     w0, [sp, #24]
    b       1b
8:  mov     w0, #0
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_b_set:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    1f
    mov     w21, #1
2:  cmp     w21, w19
    b.ge    8f
    ldr     x22, [x20, w21, uxtw #3]
    adrp    x0, psh_str_dash_dash
    add     x0, x0, :lo12:psh_str_dash_dash
    mov     x1, x22
    bl      psh_streq
    cbz     w0, 3f
    // set -- args: posicionais
    add     w21, w21, #1
    sub     w0, w19, w21
    add     x1, x20, w21, uxtw #3
    adrp    x2, psh_str_pish_word
    add     x2, x2, :lo12:psh_str_pish_word
    bl      psh_pos_set
    b       8f
3:  ldrb    w0, [x22]
    cmp     w0, #'-'
    b.eq    4f
    cmp     w0, #'+'
    b.eq    4f
    b       8f
4:  mov     w23, #1
    cmp     w0, #'-'
    cset    w23, eq                 // 1=ligar 0=desligar
    ldrb    w0, [x22, #1]
    cmp     w0, #'o'
    b.ne    5f
    add     w21, w21, #1
    cmp     w21, w19
    b.ge    41f
    ldr     x0, [x20, w21, uxtw #3]
    adrp    x1, psh_str_pipefail
    add     x1, x1, :lo12:psh_str_pipefail
    bl      psh_streq
    cbz     w0, 42f
    adrp    x0, psh_pipefail
    add     x0, x0, :lo12:psh_pipefail
    str     w23, [x0]
    b       7f
42: adrp    x0, psh_str_set_bad_opt
    add     x0, x0, :lo12:psh_str_set_bad_opt
    bl      psh_eprint
    mov     w0, #2
    b       99f
41: adrp    x0, psh_str_pipefail_state
    add     x0, x0, :lo12:psh_str_pipefail_state
    bl      psh_print
    adrp    x0, psh_pipefail
    add     x0, x0, :lo12:psh_pipefail
    ldr     w0, [x0]
    cbz     w0, 411f
    adrp    x0, psh_str_on
    add     x0, x0, :lo12:psh_str_on
    b       412f
411:adrp    x0, psh_str_off
    add     x0, x0, :lo12:psh_str_off
412:bl      psh_print
    bl      psh_nl
    b       8f
5:  add     x22, x22, #1
51: ldrb    w0, [x22]
    cbz     w0, 7f
    cmp     w0, #'e'
    b.ne    52f
    adrp    x1, psh_opt_errexit
    add     x1, x1, :lo12:psh_opt_errexit
    str     w23, [x1]
    b       59f
52: cmp     w0, #'x'
    b.ne    53f
    adrp    x1, psh_opt_xtrace
    add     x1, x1, :lo12:psh_opt_xtrace
    str     w23, [x1]
    b       59f
53: cmp     w0, #'u'
    b.ne    54f
    adrp    x1, psh_opt_nounset
    add     x1, x1, :lo12:psh_opt_nounset
    str     w23, [x1]
    b       59f
54: cmp     w0, #'a'
    b.eq    59f
    adrp    x0, psh_str_set_bad_opt
    add     x0, x0, :lo12:psh_str_set_bad_opt
    bl      psh_eprint
    mov     w0, #2
    b       99f
59: add     x22, x22, #1
    b       51b
7:  add     w21, w21, #1
    b       2b
1:  bl      psh_b_env
8:  mov     w0, #0
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_b_alias:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    1f
    mov     w21, #1
    mov     w22, #0
2:  cmp     w21, w19
    b.ge    8f
    ldr     x23, [x20, w21, uxtw #3]
    mov     x0, x23
    stp     x21, x20, [sp, #-16]!
    bl      psh_is_assignment
    ldp     x21, x20, [sp], #16
    cbz     w0, 3f
    // nome=valor literal (sem expandir valor? bash guarda
    // texto; aqui valor ja expandido pelo parser de palavras)
    mov     x0, x23
    bl      psh_alias_set
    b       29f
3:  mov     x0, x23
    bl      psh_alias_find
    cbz     x0, 31f
    mov     x24, x0
    adrp    x0, psh_str_alias_word
    add     x0, x0, :lo12:psh_str_alias_word
    bl      psh_print
    mov     x0, x23
    bl      psh_print
    adrp    x0, psh_str_eq_quote
    add     x0, x0, :lo12:psh_str_eq_quote
    bl      psh_print
    mov     x0, x24
    bl      psh_print
    mov     w0, #39
    bl      pish_putc
    bl      psh_nl
    b       29f
31: adrp    x0, psh_str_alias_colon
    add     x0, x0, :lo12:psh_str_alias_colon
    bl      psh_eprint
    mov     x0, x23
    bl      psh_eprint
    adrp    x0, psh_str_not_found_nl
    add     x0, x0, :lo12:psh_str_not_found_nl
    bl      psh_eprint
    mov     w22, #1
29: add     w21, w21, #1
    b       2b
1:  mov     w21, #0
    mov     w22, #0
11: cmp     w21, #16
    b.ge    8f
    mov     x0, #288
    mul     x0, x21, x0
    adrp    x1, psh_aliases
    add     x1, x1, :lo12:psh_aliases
    add     x23, x0, x1
    ldrb    w0, [x23]
    cbz     w0, 19f
    adrp    x0, psh_str_alias_word
    add     x0, x0, :lo12:psh_str_alias_word
    bl      psh_print
    mov     x0, x23
    bl      psh_print
    adrp    x0, psh_str_eq_quote
    add     x0, x0, :lo12:psh_str_eq_quote
    bl      psh_print
    add     x0, x23, #32
    bl      psh_print
    mov     w0, #39
    bl      pish_putc
    bl      psh_nl
19: add     w21, w21, #1
    b       11b
8:  mov     w0, w22
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_alias_set: x0="nome=valor"
psh_alias_set:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x19
1:  ldrb    w0, [x20]
    cbz     w0, 9f
    cmp     w0, #'='
    b.eq    2f
    add     x20, x20, #1
    b       1b
2:  sub     x21, x20, x19           // len nome
    cmp     x21, #31
    b.hi    9f
    add     x22, x20, #1            // valor
    // procurar existente
    mov     w0, #0
    str     w0, [sp, #40]
3:  ldr     w0, [sp, #40]
    cmp     w0, #16
    b.ge    9f
    mov     x1, #288
    mul     x0, x0, x1
    adrp    x1, psh_aliases
    add     x1, x1, :lo12:psh_aliases
    add     x0, x0, x1
    ldrb    w1, [x0]
    cbz     w1, 4f
    // comparar nome
    mov     x1, x19
    mov     x2, x21
    stp     x0, x21, [sp, #-16]!
    bl      psh_strneq_len
    ldp     x0, x21, [sp], #16
    cbnz    w0, 4f
    ldr     w0, [sp, #40]
    add     w0, w0, #1
    str     w0, [sp, #40]
    b       3b
4:  ldr     w0, [sp, #40]
    mov     x1, #288
    mul     x0, x0, x1
    adrp    x1, psh_aliases
    add     x1, x1, :lo12:psh_aliases
    add     x0, x0, x1
    mov     x1, x19
    mov     x2, x21
    stp     x0, x21, [sp, #-16]!
    bl      psh_memcpy
    ldp     x0, x21, [sp], #16
    strb    wzr, [x0, x21]
    add     x0, x0, #32
    mov     x1, x22
    mov     w2, #256
    bl      psh_strcpy_lim
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_strneq_len:                     // x0=a x1=b x2=len -> w0
    mov     x3, #0
1:  cmp     x3, x2
    b.ge    8f
    ldrb    w4, [x0, x3]
    ldrb    w5, [x1, x3]
    cmp     w4, w5
    b.ne    9f
    add     x3, x3, #1
    b       1b
8:  ldrb    w4, [x0, x2]
    cbnz    w4, 9f
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

psh_b_unalias:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    mov     w0, #1
    str     w0, [sp, #24]
1:  ldr     w0, [sp, #24]
    cmp     w0, w19
    b.ge    8f
    ldr     x0, [x20, w0, uxtw #3]
    adrp    x1, psh_str_dash_a
    add     x1, x1, :lo12:psh_str_dash_a
    bl      psh_streq
    cbz     w0, 2f
    adrp    x0, psh_aliases
    add     x0, x0, :lo12:psh_aliases
    mov     w1, #0
    mov     x2, #(16*288)
    bl      psh_memset
    b       3f
2:  ldr     w0, [sp, #24]
    ldr     x0, [x20, w0, uxtw #3]
    stp     x20, x19, [sp, #-16]!
    bl      psh_alias_find
    ldp     x20, x19, [sp], #16
    cbz     x0, 3f
    strb    wzr, [x0]
3:  ldr     w0, [sp, #24]
    add     w0, w0, #1
    str     w0, [sp, #24]
    b       1b
8:  mov     w0, #0
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_b_history:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    1f
    ldr     x0, [x20, #8]
    adrp    x1, psh_str_dash_c
    add     x1, x1, :lo12:psh_str_dash_c
    bl      psh_streq
    cbz     w0, 2f
    adrp    x0, psh_hist_count
    add     x0, x0, :lo12:psh_hist_count
    str     wzr, [x0]
    adrp    x0, psh_hist_total
    add     x0, x0, :lo12:psh_hist_total
    str     wzr, [x0]
    mov     w0, #0
    b       99f
2:  ldr     x0, [x20, #8]
    bl      psh_parse_i64
    mov     w21, w0                 // ultimos N
    b       3f
1:  mov     w21, #32
3:  adrp    x0, psh_hist_count
    add     x0, x0, :lo12:psh_hist_count
    ldr     w22, [x0]
    sub     w0, w22, w21
    cmp     w0, #0
    b.ge    31f
    mov     w0, #0
31: mov     w21, w0
32: cmp     w21, w22
    b.ge    8f
    adrp    x0, psh_hist_total
    add     x0, x0, :lo12:psh_hist_total
    ldr     w0, [x0]
    sub     w0, w0, w22
    add     w0, w0, w21
    add     w0, w0, #1
    bl      psh_print_dec
    mov     w0, #9
    bl      pish_putc
    mov     x0, #512
    mul     x0, x21, x0
    adrp    x1, psh_history
    add     x1, x1, :lo12:psh_history
    add     x0, x0, x1
    bl      psh_print
    bl      psh_nl
    add     w21, w21, #1
    b       32b
8:  mov     w0, #0
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_type:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    90f
    mov     w21, #1
    mov     w22, #0
1:  cmp     w21, w19
    b.ge    8f
    ldr     x0, [x20, w21, uxtw #3]
    stp     x21, x20, [sp, #-16]!
    bl      psh_type_one
    ldp     x21, x20, [sp], #16
    cbz     w0, 7f
    mov     w22, #1
7:  add     w21, w21, #1
    b       1b
8:  mov     w0, w22
    b       99f
90: adrp    x0, psh_str_type_usage
    add     x0, x0, :lo12:psh_str_type_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_type_one:                       // x0=nome -> w0=0/1
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    bl      psh_alias_find
    cbz     x0, 1f
    mov     x20, x0
    mov     x0, x19
    bl      psh_print
    adrp    x0, psh_str_type_alias
    add     x0, x0, :lo12:psh_str_type_alias
    bl      psh_print
    add     x0, x20, #32
    bl      psh_print
    mov     w0, #39
    bl      pish_putc
    bl      psh_nl
    b       8f
1:  mov     x0, x19
    bl      psh_func_find
    cbz     x0, 2f
    mov     x0, x19
    bl      psh_print
    adrp    x0, psh_str_type_func
    add     x0, x0, :lo12:psh_str_type_func
    bl      psh_print
    b       8f
2:  mov     x0, x19
    bl      psh_builtin_find
    cbz     x0, 3f
    mov     x0, x19
    bl      psh_print
    adrp    x0, psh_str_type_builtin
    add     x0, x0, :lo12:psh_str_type_builtin
    bl      psh_print
    b       8f
3:  mov     x0, x19
    bl      psh_app_id_by_name
    cmp     w0, #0
    b.lt    4f
    mov     x0, x19
    bl      psh_print
    adrp    x0, psh_str_type_app
    add     x0, x0, :lo12:psh_str_type_app
    bl      psh_print
    b       8f
4:  mov     x0, x19
    bl      psh_exists
    cbz     w0, 9f
    mov     x0, x19
    bl      psh_print
    adrp    x0, psh_str_type_file
    add     x0, x0, :lo12:psh_str_type_file
    bl      psh_print
8:  mov     w0, #0
    b       99f
9:  adrp    x0, psh_str_type_colon
    add     x0, x0, :lo12:psh_str_type_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_not_found_nl
    add     x0, x0, :lo12:psh_str_not_found_nl
    bl      psh_eprint
    mov     w0, #1
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_b_which:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    90f
    mov     w21, #1
    mov     w22, #0
1:  cmp     w21, w19
    b.ge    8f
    ldr     x0, [x20, w21, uxtw #3]
    stp     x21, x20, [sp, #-16]!
    bl      psh_builtin_find
    ldp     x21, x20, [sp], #16
    cbz     x0, 2f
    ldr     x0, [x20, w21, uxtw #3]
    bl      psh_print
    adrp    x0, psh_str_type_builtin
    add     x0, x0, :lo12:psh_str_type_builtin
    bl      psh_print
    b       7f
2:  ldr     x0, [x20, w21, uxtw #3]
    stp     x21, x20, [sp, #-16]!
    bl      psh_exists
    ldp     x21, x20, [sp], #16
    cbz     w0, 3f
    ldr     x0, [x20, w21, uxtw #3]
    bl      psh_print
    bl      psh_nl
    b       7f
3:  mov     w22, #1
7:  add     w21, w21, #1
    b       1b
8:  mov     w0, w22
    b       99f
90: adrp    x0, psh_str_which_usage
    add     x0, x0, :lo12:psh_str_which_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_command:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    90f
    ldr     x0, [x20, #8]
    adrp    x1, psh_str_dash_v
    add     x1, x1, :lo12:psh_str_dash_v
    bl      psh_streq
    cbz     w0, 1f
    cmp     w19, #3
    b.lt    90f
    ldr     x0, [x20, #16]
    bl      psh_type_one
    b       99f
1:  adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    strb    wzr, [x0]
    mov     w21, #1
11: cmp     w21, w19
    b.ge    12f
    cmp     w21, #1
    b.eq    111f
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    adrp    x1, psh_str_space
    add     x1, x1, :lo12:psh_str_space
    mov     w2, #8192
    stp     x21, x20, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x21, x20, [sp], #16
111:adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    adrp    x1, psh_str_quote
    add     x1, x1, :lo12:psh_str_quote
    mov     w2, #8192
    stp     x21, x20, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x21, x20, [sp], #16
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    ldr     x1, [x20, w21, uxtw #3]
    mov     w2, #8192
    stp     x21, x20, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x21, x20, [sp], #16
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    adrp    x1, psh_str_quote
    add     x1, x1, :lo12:psh_str_quote
    mov     w2, #8192
    stp     x21, x20, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x21, x20, [sp], #16
    add     w21, w21, #1
    b       11b
12: adrp    x0, psh_skip_alias
    add     x0, x0, :lo12:psh_skip_alias
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    bl      psh_exec_text
    b       99f
90: adrp    x0, psh_str_command_usage
    add     x0, x0, :lo12:psh_str_command_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- eval / source / read / fluxo ----------
psh_join_argv:                      // w0=argc x1=argv w2=inicio
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    strb    wzr, [x0]
1:  cmp     w21, w19
    b.ge    8f
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    bl      psh_strlen
    cbz     x0, 2f
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    adrp    x1, psh_str_space
    add     x1, x1, :lo12:psh_str_space
    mov     w2, #8192
    stp     x21, x20, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x21, x20, [sp], #16
2:  adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    ldr     x1, [x20, w21, uxtw #3]
    mov     w2, #8192
    stp     x21, x20, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x21, x20, [sp], #16
    add     w21, w21, #1
    b       1b
8:  adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_b_eval:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w2, #1
    bl      psh_join_argv
    bl      psh_exec_text
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_b_source:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    90f
    ldr     x0, [x20, #8]
    sub     w1, w19, #1
    add     x2, x20, #8
    bl      psh_run_script_argv
    b       99f
90: adrp    x0, psh_str_source_usage
    add     x0, x0, :lo12:psh_str_source_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_read:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     x20, x1
    mov     x21, #0                 // prompt -p
    mov     w22, #1
    sub     sp, sp, #128
    mov     w23, #0                 // n vars
1:  cmp     w22, w19
    b.ge    3f
    ldr     x0, [x20, w22, uxtw #3]
    adrp    x1, psh_str_dash_p
    add     x1, x1, :lo12:psh_str_dash_p
    bl      psh_streq
    cbz     w0, 11f
    add     w22, w22, #1
    cmp     w22, w19
    b.ge    90f
    ldr     x21, [x20, w22, uxtw #3]
    b       19f
11: ldr     x0, [x20, w22, uxtw #3]
    adrp    x1, psh_str_dash_r
    add     x1, x1, :lo12:psh_str_dash_r
    bl      psh_streq
    cbnz    w0, 19f
    cmp     w23, #16
    b.ge    19f
    str     w22, [sp, w23, uxtw #2]
    add     w23, w23, #1
19: add     w22, w22, #1
    b       1b
3:  cbz     x21, 31f
    mov     x0, x21
    bl      psh_print
31: // obter uma linha: stdin em pilha ou teclado
    adrp    x0, psh_stdin_depth
    add     x0, x0, :lo12:psh_stdin_depth
    ldr     w0, [x0]
    cbz     w0, 4f
    mov     x0, #0
    bl      psh_get_input
    cbz     x1, 91f
    mov     x24, x0
    mov     x25, x1
    // primeira linha
    mov     x26, #0
32: cmp     x26, x25
    b.ge    33f
    ldrb    w0, [x24, x26]
    cmp     w0, #10
    b.eq    33f
    add     x26, x26, #1
    b       32b
33: // copiar linha p/ psh_read_buf e consumir
    mov     x0, x26
    cmp     x0, #511
    b.le    331f
    mov     x0, #511
331:adrp    x1, psh_read_buf
    add     x1, x1, :lo12:psh_read_buf
    mov     x2, x0
    mov     x0, x1
    mov     x1, x24
    stp     x26, x25, [sp, #-16]!
    bl      psh_memcpy
    ldp     x26, x25, [sp], #16
    adrp    x0, psh_read_buf
    add     x0, x0, :lo12:psh_read_buf
    strb    wzr, [x0, x26]
    add     x0, x26, #1
    cmp     x0, x25
    b.le    332f
    mov     x0, x25
332:bl      psh_stdin_consume
    b       5f
4:  // teclado linha a linha
    adrp    x24, psh_read_buf
    add     x24, x24, :lo12:psh_read_buf
    mov     x25, #0
41: bl      psh_poll_key
    cmp     w0, #0
    b.lt    41b
    cmp     w0, #3
    b.eq    92f
    cmp     w0, #4
    b.eq    91f
    cmp     w0, #10
    b.eq    42f
    cmp     w0, #13
    b.eq    42f
    cmp     w0, #127
    b.eq    43f
    cmp     w0, #8
    b.eq    43f
    cmp     x25, #510
    b.ge    41b
    strb    w0, [x24, x25]
    add     x25, x25, #1
    stp     x24, x25, [sp, #-16]!
    bl      pish_putc
    ldp     x24, x25, [sp], #16
    b       41b
43: cbz     x25, 41b
    sub     x25, x25, #1
    adrp    x0, psh_ansi_bs
    add     x0, x0, :lo12:psh_ansi_bs
    bl      psh_print
    b       41b
42: bl      psh_nl
    strb    wzr, [x24, x25]
5:  cbz     w23, 6f
    // dividir por espacos entre vars; ultima fica resto
    adrp    x24, psh_read_buf
    add     x24, x24, :lo12:psh_read_buf
    mov     w25, #0
51: cmp     w25, w23
    b.ge    8f
    // saltar espacos
52: ldrb    w0, [x24]
    cmp     w0, #' '
    b.eq    521f
    cmp     w0, #9
    b.ne    53f
521:add     x24, x24, #1
    b       52b
53: sub     w0, w23, #1
    cmp     w25, w0
    b.eq    54f
    mov     x26, x24
531:ldrb    w0, [x26]
    cbz     w0, 532f
    cmp     w0, #' '
    b.eq    532f
    cmp     w0, #9
    b.eq    532f
    add     x26, x26, #1
    b       531b
532:ldrb    w0, [x26]
    strb    wzr, [x26]
    ldr     w1, [sp, w25, uxtw #2]
    ldr     x0, [x20, w1, uxtw #3]
    mov     x1, x24
    stp     x24, x26, [sp, #-16]!
    stp     x25, x23, [sp, #-16]!
    bl      psh_var_set
    ldp     x25, x23, [sp], #16
    ldp     x24, x26, [sp], #16
    add     x24, x26, #1
    b       55f
54: ldr     w1, [sp, w25, uxtw #2]
    ldr     x0, [x20, w1, uxtw #3]
    mov     x1, x24
    stp     x25, x23, [sp, #-16]!
    bl      psh_var_set
    ldp     x25, x23, [sp], #16
55: add     w25, w25, #1
    b       51b
6:  adrp    x0, psh_str_REPLY
    add     x0, x0, :lo12:psh_str_REPLY
    adrp    x1, psh_read_buf
    add     x1, x1, :lo12:psh_read_buf
    bl      psh_var_set
8:  add     sp, sp, #128
    mov     w0, #0
    b       99f
90: add     sp, sp, #128
    adrp    x0, psh_str_read_usage
    add     x0, x0, :lo12:psh_str_read_usage
    bl      psh_usage_err
    b       99f
91: add     sp, sp, #128
    mov     w0, #1
    b       99f
92: add     sp, sp, #128
    mov     w0, #130
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

psh_b_shift:
    stp     x19, x30, [sp, #-16]!
    mov     w19, #1
    cmp     w0, #2
    b.lt    1f
    ldr     x0, [x1, #8]
    bl      psh_parse_i64
    mov     w19, w0
1:  adrp    x0, psh_pos_argc
    add     x0, x0, :lo12:psh_pos_argc
    ldr     w0, [x0]
    cmp     w19, w0
    b.gt    9f
    cmp     w19, #0
    b.lt    9f
    mov     w1, #1
2:  sub     w2, w0, w19
    add     w2, w2, #1
    cmp     w1, w2
    b.ge    3f
    add     w3, w1, w19
    adrp    x4, psh_pos
    add     x4, x4, :lo12:psh_pos
    ldr     x5, [x4, w3, uxtw #3]
    str     x5, [x4, w1, uxtw #3]
    add     w1, w1, #1
    b       2b
3:  sub     w0, w0, w19
    adrp    x1, psh_pos_argc
    add     x1, x1, :lo12:psh_pos_argc
    str     w0, [x1]
    mov     w0, #0
    b       99f
9:  mov     w0, #1
99: ldp     x19, x30, [sp], #16
    ret

psh_b_local:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     x20, x1
    adrp    x0, psh_func_depth
    add     x0, x0, :lo12:psh_func_depth
    ldr     w0, [x0]
    cbz     w0, 90f
    mov     w21, #1
1:  cmp     w21, w19
    b.ge    8f
    ldr     x23, [x20, w21, uxtw #3]
    mov     x0, x23
    stp     x21, x20, [sp, #-16]!
    bl      psh_is_assignment
    ldp     x21, x20, [sp], #16
    cbz     w0, 2f
    // nome antes de =
    mov     x24, x23
11: ldrb    w0, [x24]
    cmp     w0, #'='
    b.eq    12f
    add     x24, x24, #1
    b       11b
12: sub     x0, x24, x23
    cmp     x0, #31
    b.hi    7f
    adrp    x1, psh_kw_buf
    add     x1, x1, :lo12:psh_kw_buf
    mov     x2, x0
    mov     x0, x1
    mov     x1, x23
    stp     x21, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x21, x20, [sp], #16
    sub     x0, x24, x23
    adrp    x1, psh_kw_buf
    add     x1, x1, :lo12:psh_kw_buf
    strb    wzr, [x1, x0]
    adrp    x0, psh_kw_buf
    add     x0, x0, :lo12:psh_kw_buf
    bl      psh_local_save
    mov     x0, x23
    adrp    x1, psh_param_name_buf
    add     x1, x1, :lo12:psh_param_name_buf
    adrp    x2, psh_param_val
    add     x2, x2, :lo12:psh_param_val
    stp     x21, x20, [sp, #-16]!
    bl      psh_parse_assignment
    adrp    x0, psh_param_name_buf
    add     x0, x0, :lo12:psh_param_name_buf
    adrp    x1, psh_param_val
    add     x1, x1, :lo12:psh_param_val
    mov     w2, #-1
    bl      psh_var_set
    ldp     x21, x20, [sp], #16
    b       7f
2:  mov     x0, x23
    bl      psh_local_save
    mov     x0, x23
    adrp    x1, psh_str_empty
    add     x1, x1, :lo12:psh_str_empty
    mov     w2, #-1
    stp     x21, x20, [sp, #-16]!
    bl      psh_var_set
    ldp     x21, x20, [sp], #16
7:  add     w21, w21, #1
    b       1b
8:  mov     w0, #0
    b       99f
90: adrp    x0, psh_str_local_outside
    add     x0, x0, :lo12:psh_str_local_outside
    bl      psh_eprint
    mov     w0, #1
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_local_save: x0=nome; guarda valor antigo na pilha
psh_local_save:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    adrp    x0, psh_local_depth
    add     x0, x0, :lo12:psh_local_depth
    ldr     w20, [x0]
    cmp     w20, #32
    b.ge    9f
    mov     x0, #208
    mul     x0, x20, x0
    adrp    x1, psh_local_stack
    add     x1, x1, :lo12:psh_local_stack
    add     x21, x0, x1
    mov     x0, x21
    mov     x1, x19
    mov     w2, #32
    bl      psh_strcpy_lim
    mov     x0, x19
    bl      psh_var_find
    cbz     x0, 1f
    add     x0, x21, #32
    mov     x1, x0
    // valor antigo: entrada+32
    mov     x0, x19
    bl      psh_var_get
    mov     x1, x0
    add     x0, x21, #32
    mov     w2, #160
    bl      psh_strcpy_lim
    mov     w0, #1
    str     w0, [x21, #192]
    b       2f
1:  str     wzr, [x21, #192]
    strb    wzr, [x21, #32]
2:  add     w20, w20, #1
    adrp    x0, psh_local_depth
    add     x0, x0, :lo12:psh_local_depth
    str     w20, [x0]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_declare:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    1f
    // declare -f lista funcoes; senao como local/export
    ldr     x0, [x20, #8]
    adrp    x1, psh_str_dash_f
    add     x1, x1, :lo12:psh_str_dash_f
    bl      psh_streq
    cbz     w0, 2f
1:  mov     w19, #0
11: cmp     w19, #8
    b.ge    8f
    mov     x0, #1056
    mul     x0, x19, x0
    adrp    x1, psh_funcs
    add     x1, x1, :lo12:psh_funcs
    add     x0, x0, x1
    ldrb    w1, [x0]
    cbz     w1, 19f
    bl      psh_print
    adrp    x0, psh_str_func_parens
    add     x0, x0, :lo12:psh_str_func_parens
    bl      psh_print
    bl      psh_nl
19: add     w19, w19, #1
    b       11b
2:  adrp    x0, psh_func_depth
    add     x0, x0, :lo12:psh_func_depth
    ldr     w0, [x0]
    cbz     w0, 3f
    mov     w0, w19
    mov     x1, x20
    bl      psh_b_local
    b       99f
3:  mov     w0, w19
    mov     x1, x20
    bl      psh_b_export
    b       99f
8:  mov     w0, #0
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_b_let:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    90f
    mov     w21, #1
    mov     x22, #0
1:  cmp     w21, w19
    b.ge    8f
    ldr     x0, [x20, w21, uxtw #3]
    stp     x21, x20, [sp, #-16]!
    bl      psh_arith_eval
    ldp     x21, x20, [sp], #16
    mov     x22, x0
    add     w21, w21, #1
    b       1b
8:  mov     x9, #0
8:  cmp     x22, x9
    cset    w0, eq
    b       99f
90: mov     w0, #2
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_return:
    stp     x19, x30, [sp, #-16]!
    mov     w19, #0
    cmp     w0, #2
    b.lt    1f
    ldr     x0, [x1, #8]
    bl      psh_parse_i64
    and     w19, w0, #255
    b       2f
1:  adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    ldr     w19, [x0]
2:  adrp    x0, psh_flow
    add     x0, x0, :lo12:psh_flow
    mov     w1, #3
    str     w1, [x0]
    adrp    x0, psh_flow_code
    add     x0, x0, :lo12:psh_flow_code
    str     w19, [x0]
    mov     w0, w19
    ldp     x19, x30, [sp], #16
    ret

psh_b_break:
    adrp    x0, psh_flow
    add     x0, x0, :lo12:psh_flow
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #0
    ret

psh_b_continue:
    adrp    x0, psh_flow
    add     x0, x0, :lo12:psh_flow
    mov     w1, #2
    str     w1, [x0]
    mov     w0, #0
    ret

psh_b_exit:
    stp     x19, x30, [sp, #-16]!
    cmp     w0, #2
    b.lt    1f
    ldr     x0, [x1, #8]
    bl      psh_parse_i64
    and     w19, w0, #255
    b       2f
1:  adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    ldr     w19, [x0]
2:  adrp    x0, pish_want_exit
    add     x0, x0, :lo12:pish_want_exit
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, pish_exit_code
    add     x0, x0, :lo12:pish_exit_code
    str     w19, [x0]
    mov     w0, w19
    ldp     x19, x30, [sp], #16
    ret

psh_b_clear:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, psh_ansi_clear
    add     x0, x0, :lo12:psh_ansi_clear
    bl      psh_print
    adrp    x0, pish_clear_req
    add     x0, x0, :lo12:pish_clear_req
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #0
    ldp     x29, x30, [sp], #16
    ret

psh_b_true:
    mov     w0, #0
    ret
psh_b_false:
    mov     w0, #1
    ret

psh_b_test:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    // se chamado como [ exige ] final
    ldr     x0, [x20]
    adrp    x1, psh_str_lbracket
    add     x1, x1, :lo12:psh_str_lbracket
    bl      psh_streq
    cbz     w0, 1f
    sub     w0, w19, #1
    ldr     x0, [x20, w0, uxtw #3]
    adrp    x1, psh_str_rbracket
    add     x1, x1, :lo12:psh_str_rbracket
    bl      psh_streq
    cbnz    w0, 11f
    adrp    x0, psh_str_test_missing
    add     x0, x0, :lo12:psh_str_test_missing
    bl      psh_eprint
    mov     w0, #2
    b       99f
11: sub     w19, w19, #1
1:  sub     w0, w19, #1
    add     x1, x20, #8
    mov     w2, #0
    bl      psh_test_eval
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_b_whoami:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, psh_str_USER
    add     x0, x0, :lo12:psh_str_USER
    bl      psh_var_get
    cbz     x0, 1f
    bl      psh_print
    b       2f
1:  adrp    x0, session_name
    add     x0, x0, :lo12:session_name
    bl      psh_print
2:  bl      psh_nl
    mov     w0, #0
    ldp     x29, x30, [sp], #16
    ret

psh_b_hostname:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, psh_str_PiOS
    add     x0, x0, :lo12:psh_str_PiOS
    bl      psh_print
    bl      psh_nl
    mov     w0, #0
    ldp     x29, x30, [sp], #16
    ret

psh_b_uname:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    1f
    ldr     x0, [x20, #8]
    adrp    x1, psh_str_dash_a
    add     x1, x1, :lo12:psh_str_dash_a
    bl      psh_streq
    cbz     w0, 2f
    adrp    x0, psh_str_uname_a
    add     x0, x0, :lo12:psh_str_uname_a
    bl      psh_print
    bl      psh_nl
    b       8f
2:  ldr     x0, [x20, #8]
    adrp    x1, psh_str_dash_m
    add     x1, x1, :lo12:psh_str_dash_m
    bl      psh_streq
    cbz     w0, 3f
    adrp    x0, psh_str_aarch64
    add     x0, x0, :lo12:psh_str_aarch64
    bl      psh_print
    bl      psh_nl
    b       8f
3:  ldr     x0, [x20, #8]
    adrp    x1, psh_str_dash_r
    add     x1, x1, :lo12:psh_str_dash_r
    bl      psh_streq
    cbz     w0, 1f
    adrp    x0, psh_str_uname_r
    add     x0, x0, :lo12:psh_str_uname_r
    bl      psh_print
    bl      psh_nl
    b       8f
1:  adrp    x0, psh_str_PiOS
    add     x0, x0, :lo12:psh_str_PiOS
    bl      psh_print
    bl      psh_nl
8:  mov     w0, #0
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_b_id:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, psh_str_id_uid
    add     x0, x0, :lo12:psh_str_id_uid
    bl      psh_print
    adrp    x0, session_uid
    add     x0, x0, :lo12:session_uid
    ldr     w0, [x0]
    bl      psh_print_dec
    mov     w0, #'('
    bl      pish_putc
    adrp    x0, session_name
    add     x0, x0, :lo12:session_name
    bl      psh_print
    adrp    x0, psh_str_id_role
    add     x0, x0, :lo12:psh_str_id_role
    bl      psh_print
    adrp    x0, session_role
    add     x0, x0, :lo12:session_role
    ldr     w0, [x0]
    cmp     w0, #2
    b.eq    2f
    cmp     w0, #1
    b.eq    1f
    adrp    x0, psh_str_role_user
    add     x0, x0, :lo12:psh_str_role_user
    b       3f
1:  adrp    x0, psh_str_role_admin
    add     x0, x0, :lo12:psh_str_role_admin
    b       3f
2:  adrp    x0, psh_str_role_guard
    add     x0, x0, :lo12:psh_str_role_guard
3:  bl      psh_print
    mov     w0, #')'
    bl      pish_putc
    bl      psh_nl
    mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret

psh_b_umask:
    stp     x29, x30, [sp, #-16]!
    cmp     w0, #2
    b.ge    1f
    adrp    x0, psh_str_umask_val
    add     x0, x0, :lo12:psh_str_umask_val
    bl      psh_print
    bl      psh_nl
    b       8f
1:  adrp    x0, psh_str_umask_note
    add     x0, x0, :lo12:psh_str_umask_note
    bl      psh_eprint
8:  mov     w0, #0
    ldp     x29, x30, [sp], #16
    ret

// erros honestos
psh_b_chmod:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, psh_str_chmod_note
    add     x0, x0, :lo12:psh_str_chmod_note
    bl      psh_eprint
    mov     w0, #1
    ldp     x29, x30, [sp], #16
    ret
psh_b_chown:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, psh_str_chown_note
    add     x0, x0, :lo12:psh_str_chown_note
    bl      psh_eprint
    mov     w0, #1
    ldp     x29, x30, [sp], #16
    ret
psh_b_ln:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, psh_str_ln_note
    add     x0, x0, :lo12:psh_str_ln_note
    bl      psh_eprint
    mov     w0, #1
    ldp     x29, x30, [sp], #16
    ret
psh_b_trap:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, psh_str_trap_note
    add     x0, x0, :lo12:psh_str_trap_note
    bl      psh_eprint
    mov     w0, #1
    ldp     x29, x30, [sp], #16
    ret
psh_b_exec:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, psh_str_exec_note
    add     x0, x0, :lo12:psh_str_exec_note
    bl      psh_eprint
    mov     w0, #1
    ldp     x29, x30, [sp], #16
    ret
psh_b_getopts:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, psh_str_getopts_note
    add     x0, x0, :lo12:psh_str_getopts_note
    bl      psh_eprint
    mov     w0, #2
    ldp     x29, x30, [sp], #16
    ret

// ---------- filtros de texto ----------
// psh_next_line: x0=buf x1=len x2=pos -> x0=linha(NUL em
// psh_line_buf) x1=nova pos, ou x0=0 no fim
psh_next_line:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    cmp     x21, x20
    b.ge    9f
    mov     x22, x21
1:  cmp     x22, x20
    b.ge    2f
    ldrb    w0, [x19, x22]
    cmp     w0, #10
    b.eq    2f
    add     x22, x22, #1
    b       1b
2:  sub     x0, x22, x21
    cmp     x0, #1023
    b.le    3f
    mov     x0, #1023
3:  adrp    x1, psh_line_buf
    add     x1, x1, :lo12:psh_line_buf
    mov     x2, x0
    mov     x0, x1
    add     x1, x19, x21
    stp     x22, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x22, x20, [sp], #16
    sub     x0, x22, x21
    cmp     x0, #1023
    b.le    4f
    mov     x0, #1023
4:  adrp    x1, psh_line_buf
    add     x1, x1, :lo12:psh_line_buf
    strb    wzr, [x1, x0]
    add     x1, x22, #1
    cmp     x1, x20
    b.le    5f
    mov     x1, x20
5:  adrp    x0, psh_line_buf
    add     x0, x0, :lo12:psh_line_buf
    b       99f
9:  mov     x0, #0
    mov     x1, x21
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_grep:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #0                 // flags 1=i 2=n 4=v 8=c 16=q 32=F 64=r
    mov     x22, #0                 // padrao
    sub     sp, sp, #128
    mov     w23, #0                 // n arquivos
    mov     w24, #1
1:  cmp     w24, w19
    b.ge    3f
    ldr     x0, [x20, w24, uxtw #3]
    ldrb    w0, [x0]
    cmp     w0, #'-'
    b.ne    2f
    ldr     x0, [x20, w24, uxtw #3]
    ldrb    w0, [x0, #1]
    cbz     w0, 2f
    cbnz    x22, 2f
    ldr     x0, [x20, w24, uxtw #3]
    add     x0, x0, #1
11: ldrb    w1, [x0]
    cbz     w1, 19f
    cmp     w1, #'i'
    b.ne    111f
    orr     w21, w21, #1
    b       119f
111:cmp     w1, #'n'
    b.ne    112f
    orr     w21, w21, #2
    b       119f
112:cmp     w1, #'v'
    b.ne    113f
    orr     w21, w21, #4
    b       119f
113:cmp     w1, #'c'
    b.ne    114f
    orr     w21, w21, #8
    b       119f
114:cmp     w1, #'q'
    b.ne    115f
    orr     w21, w21, #16
    b       119f
115:cmp     w1, #'F'
    b.ne    116f
    orr     w21, w21, #32
    b       119f
116:cmp     w1, #'r'
    b.ne    117f
    orr     w21, w21, #64
    b       119f
117:cmp     w1, #'E'
    b.eq    119f
    add     sp, sp, #128
    adrp    x0, psh_str_grep_bad_opt
    add     x0, x0, :lo12:psh_str_grep_bad_opt
    bl      psh_eprint
    mov     w0, #2
    b       99f
119:add     x0, x0, #1
    b       11b
19: add     w24, w24, #1
    b       1b
2:  cbz     x22, 21f
    cmp     w23, #16
    b.ge    29f
    str     w24, [sp, w23, uxtw #2]
    add     w23, w23, #1
    b       29f
21: ldr     x22, [x20, w24, uxtw #3]
29: add     w24, w24, #1
    b       1b
3:  cbz     x22, 90f
    mov     w25, #1                 // codigo (1=sem match)
    cbz     w23, 4f
    mov     w24, #0
31: cmp     w24, w23
    b.ge    8f
    ldr     w0, [sp, w24, uxtw #2]
    ldr     x26, [x20, w0, uxtw #3]
    tst     w21, #64
    b.eq    32f
    mov     x0, x26
    bl      psh_is_dir
    cbz     w0, 32f
    mov     x0, x26
    mov     x1, x22
    mov     w2, w21
    stp     x24, x23, [sp, #-16]!
    bl      psh_grep_tree
    ldp     x24, x23, [sp], #16
    cbz     w0, 33f
    mov     w25, #0
    b       33f
32: mov     x0, x26
    mov     x1, x22
    mov     w2, w21
    mov     w3, w23
    stp     x24, x23, [sp, #-16]!
    bl      psh_grep_file
    ldp     x24, x23, [sp], #16
    cmp     w0, #2
    b.eq    321f
    cbz     w0, 33f
    mov     w25, #0
    b       33f
321:mov     w25, #2
33: add     w24, w24, #1
    b       31b
4:  mov     x0, #0
    bl      psh_get_input
    mov     x2, x22
    mov     w3, w21
    mov     x4, #0
    bl      psh_grep_buf
    mov     w25, w0
8:  add     sp, sp, #128
    mov     w0, w25
    b       99f
90: add     sp, sp, #128
    adrp    x0, psh_str_grep_usage
    add     x0, x0, :lo12:psh_str_grep_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// psh_grep_match: x0=linha x1=padrao w2=flags -> w0
psh_grep_match:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    tst     w21, #32
    b.ne    1f
    mov     x0, x20
    mov     x1, x19
    tst     w21, #1
    b.eq    2f
    bl      psh_regex_match_i
    b       8f
2:  bl      psh_regex_match
    b       8f
1:  mov     x0, x19
    mov     x1, x20
    tst     w21, #1
    b.eq    3f
    bl      psh_strstr_i
    b       8f
3:  bl      psh_strstr
8:  tst     w21, #4
    b.eq    9f
    eor     w0, w0, #1
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_strstr:                         // x0=texto x1=agulha -> w0
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    ldrb    w0, [x20]
    cbz     w0, 8f
1:  ldrb    w0, [x19]
    cbz     w0, 9f
    mov     x0, x19
    mov     x1, x20
    bl      psh_startswith
    cbnz    w0, 8f
    add     x19, x19, #1
    b       1b
8:  mov     w0, #1
    b       99f
9:  mov     w0, #0
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_strstr_i:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
1:  ldrb    w0, [x19]
    cbz     w0, 9f
    mov     x21, x19
    mov     x22, x20
2:  ldrb    w0, [x22]
    cbz     w0, 8f
    ldrb    w0, [x21]
    cbz     w0, 9f
    bl      psh_lower
    mov     w3, w0
    ldrb    w0, [x22]
    bl      psh_lower
    cmp     w0, w3
    b.ne    3f
    add     x21, x21, #1
    add     x22, x22, #1
    b       2b
3:  add     x19, x19, #1
    b       1b
8:  mov     w0, #1
    b       99f
9:  mov     w0, #0
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// psh_grep_buf: x0=buf x1=len x2=padrao w3=flags x4=nome/0
// -> w0=0 match 1 sem
psh_grep_buf:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     w22, w3
    mov     x23, x4
    mov     x24, #0                 // pos
    mov     x25, #1                 // n linha
    mov     x26, #0                 // matches
1:  mov     x0, x19
    mov     x1, x20
    mov     x2, x24
    bl      psh_next_line
    cbz     x0, 8f
    mov     x24, x1
    mov     x27, x0
    mov     x1, x21
    mov     w2, w22
    bl      psh_grep_match
    cbz     w0, 7f
    add     x26, x26, #1
    tst     w22, #16
    b.ne    8f
    tst     w22, #8
    b.ne    7f
    cbz     x23, 2f
    mov     x0, x23
    bl      psh_print
    mov     w0, #':'
    bl      pish_putc
2:  tst     w22, #2
    b.eq    3f
    mov     x0, x25
    bl      psh_print_dec
    mov     w0, #':'
    bl      pish_putc
3:  mov     x0, x27
    bl      psh_print
    bl      psh_nl
7:  add     x25, x25, #1
    b       1b
8:  tst     w22, #8
    b.eq    81f
    cbz     x23, 80f
    mov     x0, x23
    bl      psh_print
    mov     w0, #':'
    bl      pish_putc
80: mov     x0, x26
    bl      psh_print_dec
    bl      psh_nl
81: mov     x9, #0
81: cmp     x26, x9
    cset    w0, eq
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// psh_grep_file: x0=arquivo x1=padrao w2=flags w3=nfiles
psh_grep_file:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     w22, w3
    mov     x0, x19
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    mov     x1, x19
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    bl      psh_resolve_into
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_input_buf
    add     x1, x1, :lo12:psh_input_buf
    mov     w2, #32768
    bl      fs_read_path
    cmp     w0, #0
    b.lt    9f
    mov     x1, x0
    adrp    x0, psh_input_buf
    add     x0, x0, :lo12:psh_input_buf
    mov     x2, x20
    mov     w3, w21
    cmp     w22, #1
    b.gt    1f
    tst     w21, #64
    b.ne    1f
    mov     x4, #0
    b       2f
1:  mov     x4, x19
2:  bl      psh_grep_buf
    b       99f
9:  adrp    x0, psh_str_grep_colon
    add     x0, x0, :lo12:psh_str_grep_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_no_such
    add     x0, x0, :lo12:psh_str_no_such
    bl      psh_eprint
    mov     w0, #2
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_grep_tree:                      // x0=pasta x1=padrao w2=flags
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     x0, x19
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    mov     x1, x19
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    bl      psh_resolve_into
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    mov     w2, #128
    bl      fs_list_path
    cmp     w0, #0
    b.lt    9f
    mov     w22, w0
    bl      psh_depth_idx
    mov     x1, #(128*288)
    mul     x0, x0, x1
    adrp    x1, psh_walk_pool
    add     x1, x1, :lo12:psh_walk_pool
    add     x23, x0, x1
    mov     x0, x23
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    mov     x2, #(128*288)
    bl      psh_memcpy
    mov     w24, #0
    mov     w25, #0
1:  cmp     w24, w22
    b.ge    8f
    mov     x0, #288
    mul     x0, x24, x0
    add     x26, x23, x0
    adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    mov     x1, x19
    mov     w2, #PISH_PATH_MAX
    stp     x24, x22, [sp, #-16]!
    bl      psh_strcpy_lim
    ldp     x24, x22, [sp], #16
    adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    adrp    x1, psh_str_slash
    add     x1, x1, :lo12:psh_str_slash
    mov     w2, #PISH_PATH_MAX
    stp     x24, x22, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x24, x22, [sp], #16
    adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    mov     x1, x26
    mov     w2, #PISH_PATH_MAX
    stp     x24, x22, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x24, x22, [sp], #16
    ldr     w0, [x26, #268]
    cmp     w0, #1
    b.ne    2f
    adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    mov     x1, x20
    mov     w2, w21
    stp     x24, x22, [sp, #-16]!
    bl      psh_grep_tree
    ldp     x24, x22, [sp], #16
    b       3f
2:  adrp    x0, psh_cp_child_src
    add     x0, x0, :lo12:psh_cp_child_src
    mov     x1, x20
    mov     w2, w21
    mov     w3, #2
    stp     x24, x22, [sp, #-16]!
    bl      psh_grep_file
    ldp     x24, x22, [sp], #16
3:  cbz     w0, 4f
    mov     w25, #1
4:  add     w24, w24, #1
    b       1b
8:  mov     w0, w25
    b       99f
9:  mov     w0, #0
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

psh_b_wc:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #0                 // 1=l 2=w 4=c
    mov     x22, #0                 // arquivo
    mov     w23, #1
1:  cmp     w23, w19
    b.ge    3f
    ldr     x0, [x20, w23, uxtw #3]
    ldrb    w0, [x0]
    cmp     w0, #'-'
    b.ne    2f
    ldr     x0, [x20, w23, uxtw #3]
    add     x0, x0, #1
11: ldrb    w1, [x0]
    cbz     w1, 19f
    cmp     w1, #'l'
    b.ne    111f
    orr     w21, w21, #1
    b       119f
111:cmp     w1, #'w'
    b.ne    112f
    orr     w21, w21, #2
    b       119f
112:cmp     w1, #'c'
    b.ne    119f
    orr     w21, w21, #4
119:add     x0, x0, #1
    b       11b
19: add     w23, w23, #1
    b       1b
2:  ldr     x22, [x20, w23, uxtw #3]
    add     w23, w23, #1
    b       1b
3:  cbz     x22, 4f
    mov     x0, x22
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    mov     x1, x22
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    bl      psh_resolve_into
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_input_buf
    add     x1, x1, :lo12:psh_input_buf
    mov     w2, #32768
    bl      fs_read_path
    cmp     w0, #0
    b.lt    90f
    mov     x24, x0
    adrp    x23, psh_input_buf
    add     x23, x23, :lo12:psh_input_buf
    b       5f
4:  mov     x0, #0
    bl      psh_get_input
    mov     x23, x0
    mov     x24, x1
5:  mov     x25, #0                 // linhas
    mov     x26, #0                 // palavras
    mov     x0, #0
    mov     w1, #0                  // dentro palavra
51: cmp     x0, x24
    b.ge    6f
    ldrb    w2, [x23, x0]
    cmp     w2, #10
    b.ne    52f
    add     x25, x25, #1
52: cmp     w2, #' '
    b.eq    53f
    cmp     w2, #9
    b.eq    53f
    cmp     w2, #10
    b.eq    53f
    cmp     w2, #13
    b.eq    53f
    cbnz    w1, 54f
    add     x26, x26, #1
    mov     w1, #1
    b       54f
53: mov     w1, #0
54: add     x0, x0, #1
    b       51b
6:  cbz     w21, 61f
    tst     w21, #1
    b.eq    62f
    mov     x0, x25
    bl      psh_print_dec
    mov     w0, #' '
    bl      pish_putc
62: tst     w21, #2
    b.eq    63f
    mov     x0, x26
    bl      psh_print_dec
    mov     w0, #' '
    bl      pish_putc
63: tst     w21, #4
    b.eq    64f
    mov     x0, x24
    bl      psh_print_dec
    mov     w0, #' '
    bl      pish_putc
64: b       7f
61: mov     x0, x25
    bl      psh_print_dec
    mov     w0, #' '
    bl      pish_putc
    mov     x0, x26
    bl      psh_print_dec
    mov     w0, #' '
    bl      pish_putc
    mov     x0, x24
    bl      psh_print_dec
    mov     w0, #' '
    bl      pish_putc
7:  cbz     x22, 71f
    mov     x0, x22
    bl      psh_print
71: bl      psh_nl
    mov     w0, #0
    b       99f
90: adrp    x0, psh_str_wc_colon
    add     x0, x0, :lo12:psh_str_wc_colon
    bl      psh_eprint
    mov     x0, x22
    bl      psh_eprint
    adrp    x0, psh_str_no_such
    add     x0, x0, :lo12:psh_str_no_such
    bl      psh_eprint
    mov     w0, #1
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// head/tail partilham: w2=0 head 1 tail via entrada
psh_b_head:
    mov     w2, #0
    b       psh_head_tail
psh_b_tail:
    mov     w2, #1
    b       psh_head_tail

psh_head_tail:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    mov     x22, #10                // n
    mov     x23, #0                 // arquivo
    mov     w24, #1
1:  cmp     w24, w19
    b.ge    3f
    ldr     x0, [x20, w24, uxtw #3]
    adrp    x1, psh_str_dash_n
    add     x1, x1, :lo12:psh_str_dash_n
    bl      psh_streq
    cbz     w0, 11f
    add     w24, w24, #1
    cmp     w24, w19
    b.ge    90f
    ldr     x0, [x20, w24, uxtw #3]
    bl      psh_parse_i64
    mov     x22, x0
    b       19f
11: ldr     x0, [x20, w24, uxtw #3]
    ldrb    w0, [x0]
    cmp     w0, #'-'
    b.ne    2f
    ldr     x0, [x20, w24, uxtw #3]
    add     x0, x0, #1
    ldrb    w1, [x0]
    bl      psh_is_digit
    cbz     w0, 2f
    ldr     x0, [x20, w24, uxtw #3]
    add     x0, x0, #1
    bl      psh_parse_i64
    mov     x22, x0
    b       19f
2:  ldr     x23, [x20, w24, uxtw #3]
19: add     w24, w24, #1
    b       1b
3:  cbz     x23, 4f
    mov     x0, x23
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    mov     x1, x23
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    bl      psh_resolve_into
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_input_buf
    add     x1, x1, :lo12:psh_input_buf
    mov     w2, #32768
    bl      fs_read_path
    cmp     w0, #0
    b.lt    91f
    mov     x25, x0
    adrp    x24, psh_input_buf
    add     x24, x24, :lo12:psh_input_buf
    b       5f
4:  mov     x0, #0
    bl      psh_get_input
    mov     x24, x0
    mov     x25, x1
5:  // contar linhas
    mov     x26, #0
    mov     x0, #0
51: cmp     x0, x25
    b.ge    52f
    ldrb    w1, [x24, x0]
    cmp     w1, #10
    b.ne    511f
    add     x26, x26, #1
511:add     x0, x0, #1
    b       51b
52: cbz     x25, 53f
    sub     x0, x25, #1
    ldrb    w1, [x24, x0]
    cmp     w1, #10
    b.eq    53f
    add     x26, x26, #1
53: adrp    x0, psh_ht_pos
    add     x0, x0, :lo12:psh_ht_pos
    str     xzr, [x0]
    adrp    x0, psh_ht_line
    add     x0, x0, :lo12:psh_ht_line
    str     xzr, [x0]
    sub     x2, x26, x22
    cmp     x2, #0
    b.ge    54f
    mov     x2, #0
54: str     x2, [sp, #72]
55: adrp    x2, psh_ht_pos
    add     x2, x2, :lo12:psh_ht_pos
    ldr     x2, [x2]
    mov     x0, x24
    mov     x1, x25
    bl      psh_next_line
    cbz     x0, 8f
    adrp    x2, psh_ht_pos
    add     x2, x2, :lo12:psh_ht_pos
    str     x1, [x2]
    adrp    x0, psh_ht_line
    add     x0, x0, :lo12:psh_ht_line
    ldr     x1, [x0]
    cbz     w21, 56f
    ldr     x2, [sp, #72]
    cmp     x1, x2
    b.lt    57f
    b       58f
56: cmp     x1, x22
    b.ge    8f
58: adrp    x0, psh_line_buf
    add     x0, x0, :lo12:psh_line_buf
    bl      psh_print
    bl      psh_nl
57: adrp    x0, psh_ht_line
    add     x0, x0, :lo12:psh_ht_line
    ldr     x1, [x0]
    add     x1, x1, #1
    str     x1, [x0]
    b       55b
8:  mov     w0, #0
    b       99f
90: adrp    x0, psh_str_head_usage
    add     x0, x0, :lo12:psh_str_head_usage
    bl      psh_usage_err
    b       99f
91: adrp    x0, psh_str_head_colon
    add     x0, x0, :lo12:psh_str_head_colon
    bl      psh_eprint
    mov     x0, x23
    bl      psh_eprint
    adrp    x0, psh_str_no_such
    add     x0, x0, :lo12:psh_str_no_such
    bl      psh_eprint
    mov     w0, #1
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// sort: linhas em psh_sort_buf (copia entrada), ponteiros
psh_b_sort:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #0                 // 1=r 2=n 4=u
    mov     x22, #0
    mov     w23, #1
1:  cmp     w23, w19
    b.ge    3f
    ldr     x0, [x20, w23, uxtw #3]
    ldrb    w0, [x0]
    cmp     w0, #'-'
    b.ne    2f
    ldr     x0, [x20, w23, uxtw #3]
    add     x0, x0, #1
11: ldrb    w1, [x0]
    cbz     w1, 19f
    cmp     w1, #'r'
    b.ne    111f
    orr     w21, w21, #1
    b       119f
111:cmp     w1, #'n'
    b.ne    112f
    orr     w21, w21, #2
    b       119f
112:cmp     w1, #'u'
    b.ne    119f
    orr     w21, w21, #4
119:add     x0, x0, #1
    b       11b
19: add     w23, w23, #1
    b       1b
2:  ldr     x22, [x20, w23, uxtw #3]
    add     w23, w23, #1
    b       1b
3:  cbz     x22, 4f
    mov     x0, x22
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    mov     x1, x22
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    bl      psh_resolve_into
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_sort_buf
    add     x1, x1, :lo12:psh_sort_buf
    mov     w2, #32768
    bl      fs_read_path
    cmp     w0, #0
    b.lt    90f
    mov     x24, x0
    b       5f
4:  mov     x0, #0
    bl      psh_get_input
    mov     x24, x1
    mov     x9, #32767
    cmp     x24, x9
    b.le    41f
    mov     x24, #32767
41: adrp    x1, psh_sort_buf
    add     x1, x1, :lo12:psh_sort_buf
    mov     x2, x24
    mov     x1, x0
    adrp    x0, psh_sort_buf
    add     x0, x0, :lo12:psh_sort_buf
    bl      psh_memcpy
5:  adrp    x0, psh_sort_buf
    add     x0, x0, :lo12:psh_sort_buf
    strb    wzr, [x0, x24]
    // partir em linhas NUL
    mov     w25, #0                 // n linhas
    mov     x26, #0                 // pos
    cbz     x24, 6f
    adrp    x0, psh_sort_ptrs
    add     x0, x0, :lo12:psh_sort_ptrs
    adrp    x1, psh_sort_buf
    add     x1, x1, :lo12:psh_sort_buf
    str     x1, [x0]
    mov     w25, #1
51: cmp     x26, x24
    b.ge    6f
    adrp    x0, psh_sort_buf
    add     x0, x0, :lo12:psh_sort_buf
    ldrb    w1, [x0, x26]
    cmp     w1, #10
    b.ne    52f
    strb    wzr, [x0, x26]
    add     x1, x26, #1
    cmp     x1, x24
    b.ge    52f
    cmp     w25, #2048
    b.ge    52f
    adrp    x2, psh_sort_buf
    add     x2, x2, :lo12:psh_sort_buf
    add     x2, x2, x1
    adrp    x3, psh_sort_ptrs
    add     x3, x3, :lo12:psh_sort_ptrs
    str     x2, [x3, w25, uxtw #3]
    add     w25, w25, #1
52: add     x26, x26, #1
    b       51b
6:  // bubble sort (n pequeno tipico)
    mov     w26, #0
61: cmp     w26, w25
    b.ge    7f
    mov     w27, #0
62: sub     w0, w25, #1
    cmp     w27, w0
    b.ge    63f
    adrp    x0, psh_sort_ptrs
    add     x0, x0, :lo12:psh_sort_ptrs
    ldr     x1, [x0, w27, uxtw #3]
    add     w2, w27, #1
    ldr     x2, [x0, w2, uxtw #3]
    mov     x0, x1
    mov     x1, x2
    mov     w2, w21
    stp     x26, x27, [sp, #-16]!
    bl      psh_sort_cmp
    ldp     x26, x27, [sp], #16
    cmp     w0, #0
    b.le    621f
    adrp    x0, psh_sort_ptrs
    add     x0, x0, :lo12:psh_sort_ptrs
    ldr     x1, [x0, w27, uxtw #3]
    add     w2, w27, #1
    ldr     x3, [x0, w2, uxtw #3]
    str     x3, [x0, w27, uxtw #3]
    str     x1, [x0, w2, uxtw #3]
621:add     w27, w27, #1
    b       62b
63: add     w26, w26, #1
    b       61b
7:  mov     w26, #0
    mov     x28, #0                 // anterior
71: cmp     w26, w25
    b.ge    8f
    adrp    x0, psh_sort_ptrs
    add     x0, x0, :lo12:psh_sort_ptrs
    ldr     x27, [x0, w26, uxtw #3]
    tst     w21, #4
    b.eq    72f
    cbz     x28, 72f
    mov     x0, x27
    mov     x1, x28
    stp     x26, x25, [sp, #-16]!
    bl      psh_streq
    ldp     x26, x25, [sp], #16
    cbnz    w0, 79f
72: mov     x0, x27
    stp     x26, x25, [sp, #-16]!
    bl      psh_print
    bl      psh_nl
    ldp     x26, x25, [sp], #16
    mov     x28, x27
79: add     w26, w26, #1
    b       71b
8:  mov     w0, #0
    b       99f
90: adrp    x0, psh_str_sort_colon
    add     x0, x0, :lo12:psh_str_sort_colon
    bl      psh_eprint
    mov     x0, x22
    bl      psh_eprint
    adrp    x0, psh_str_no_such
    add     x0, x0, :lo12:psh_str_no_such
    bl      psh_eprint
    mov     w0, #1
99: ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

psh_sort_cmp:                       // x0=a x1=b w2=flags
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    tst     w21, #2
    b.eq    1f
    mov     x0, x19
    bl      psh_parse_i64
    mov     x22, x0
    mov     x0, x20
    bl      psh_parse_i64
    cmp     x22, x0
    b.eq    1f
    b.lt    2f
    mov     w0, #1
    b       3f
2:  mov     w0, #-1
    b       3f
1:  mov     x0, x19
    mov     x1, x20
    bl      psh_strcmp_sign
3:  tst     w21, #1
    b.eq    9f
    neg     w0, w0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_uniq:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #0                 // -c
    mov     w22, #1
1:  cmp     w22, w19
    b.ge    2f
    ldr     x0, [x20, w22, uxtw #3]
    adrp    x1, psh_str_dash_c
    add     x1, x1, :lo12:psh_str_dash_c
    bl      psh_streq
    cbz     w0, 11f
    mov     w21, #1
11: add     w22, w22, #1
    b       1b
2:  mov     x0, #0
    bl      psh_get_input
    mov     x22, x0
    mov     x23, x1
    mov     x24, #0                 // pos
    adrp    x0, psh_prev_buf
    add     x0, x0, :lo12:psh_prev_buf
    strb    wzr, [x0]
    mov     x25, #0                 // contagem grupo
    mov     w26, #0                 // tem anterior
3:  mov     x0, x22
    mov     x1, x23
    mov     x2, x24
    bl      psh_next_line
    cbz     x0, 8f
    mov     x24, x1
    cbz     w26, 4f
    adrp    x0, psh_line_buf
    add     x0, x0, :lo12:psh_line_buf
    adrp    x1, psh_prev_buf
    add     x1, x1, :lo12:psh_prev_buf
    bl      psh_streq
    cbz     w0, 5f
    add     x25, x25, #1
    b       3b
5:  // imprimir grupo anterior
    cbz     w21, 51f
    mov     x0, x25
    bl      psh_print_dec
    mov     w0, #' '
    bl      pish_putc
51: adrp    x0, psh_prev_buf
    add     x0, x0, :lo12:psh_prev_buf
    bl      psh_print
    bl      psh_nl
4:  adrp    x0, psh_prev_buf
    add     x0, x0, :lo12:psh_prev_buf
    adrp    x1, psh_line_buf
    add     x1, x1, :lo12:psh_line_buf
    mov     w2, #1024
    bl      psh_strcpy_lim
    mov     x25, #1
    mov     w26, #1
    b       3b
8:  cbz     w26, 9f
    cbz     w21, 81f
    mov     x0, x25
    bl      psh_print_dec
    mov     w0, #' '
    bl      pish_putc
81: adrp    x0, psh_prev_buf
    add     x0, x0, :lo12:psh_prev_buf
    bl      psh_print
    bl      psh_nl
9:  mov     w0, #0
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

psh_b_tee:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #0                 // -a
    mov     w22, #1
1:  cmp     w22, w19
    b.ge    2f
    ldr     x0, [x20, w22, uxtw #3]
    adrp    x1, psh_str_dash_a
    add     x1, x1, :lo12:psh_str_dash_a
    bl      psh_streq
    cbz     w0, 11f
    mov     w21, #1
11: add     w22, w22, #1
    b       1b
2:  mov     x0, #0
    bl      psh_get_input
    mov     x22, x0
    mov     x23, x1
    mov     x0, x22
    mov     x1, x23
    bl      psh_printn
    mov     w24, #1
    mov     w0, #0
    str     w0, [sp, #56]
3:  cmp     w24, w19
    b.ge    8f
    ldr     x0, [x20, w24, uxtw #3]
    adrp    x1, psh_str_dash_a
    add     x1, x1, :lo12:psh_str_dash_a
    bl      psh_streq
    cbnz    w0, 7f
    ldr     x0, [x20, w24, uxtw #3]
    adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    mov     x1, x0
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    stp     x24, x20, [sp, #-16]!
    bl      psh_resolve_into
    ldp     x24, x20, [sp], #16
    cbz     w21, 4f
    // append: ler existente p/ input_buf2? usar cap pool 0
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_append_buf
    add     x1, x1, :lo12:psh_append_buf
    mov     w2, #16384
    stp     x24, x20, [sp, #-16]!
    bl      fs_read_path
    ldp     x24, x20, [sp], #16
    cmp     w0, #0
    b.ge    41f
    mov     w0, #0
41: mov     x1, x0
    str     w0, [sp, #52]
    add     x1, x1, x23
    adrp    x2, psh_tee_total
    add     x2, x2, :lo12:psh_tee_total
    str     w1, [x2]
    mov     x9, #32768
    cmp     x1, x9
    b.le    42f
    adrp    x0, psh_str_tee_big
    add     x0, x0, :lo12:psh_str_tee_big
    bl      psh_eprint
    mov     w0, #1
    str     w0, [sp, #56]
    b       7f
42: adrp    x0, psh_append_buf
    add     x0, x0, :lo12:psh_append_buf
    add     x0, x0, x1
    sub     x0, x0, x23
    mov     x1, x22
    mov     x2, x23
    stp     x24, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x24, x20, [sp], #16
    adrp    x0, psh_append_buf
    add     x0, x0, :lo12:psh_append_buf
    // tamanho total recomputado
    stp     x24, x20, [sp, #-16]!
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_append_buf
    add     x1, x1, :lo12:psh_append_buf
    // w2 = antigo+novo: guardar antes? recalcular via strlen
    // nao seguro binario; usar slot
    ldp     x24, x20, [sp], #16
    b       5f
4:  adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    mov     x1, x22
    mov     w2, w23
    stp     x24, x20, [sp, #-16]!
    bl      fs_write_path
    ldp     x24, x20, [sp], #16
    cbz     w0, 7f
    mov     w0, #1
    str     w0, [sp, #56]
    b       7f
5:  // append escrita (tamanho em psh_tee_total)
    adrp    x0, psh_tee_total
    add     x0, x0, :lo12:psh_tee_total
    ldr     w2, [x0]
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_append_buf
    add     x1, x1, :lo12:psh_append_buf
    stp     x24, x20, [sp, #-16]!
    bl      fs_write_path
    ldp     x24, x20, [sp], #16
    cbz     w0, 7f
    mov     w0, #1
    str     w0, [sp, #56]
7:  add     w24, w24, #1
    b       3b
8:  ldr     w0, [sp, #56]
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_b_cut:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #9                 // delimitador
    mov     x22, #0                 // especificacao campos
    mov     w23, #0                 // modo 0=f 1=c
    mov     w24, #1
1:  cmp     w24, w19
    b.ge    3f
    ldr     x25, [x20, w24, uxtw #3]
    ldrb    w0, [x25]
    cmp     w0, #'-'
    b.ne    19f
    ldrb    w0, [x25, #1]
    cmp     w0, #'d'
    b.ne    11f
    ldrb    w0, [x25, #2]
    cbnz    w0, 111f
    add     w24, w24, #1
    cmp     w24, w19
    b.ge    90f
    ldr     x25, [x20, w24, uxtw #3]
    ldrb    w21, [x25]
    b       19f
111:mov     w21, w0
    b       19f
11: cmp     w0, #'f'
    b.ne    12f
    mov     w23, #0
    add     x22, x25, #2
    ldrb    w0, [x22]
    cbnz    w0, 19f
    add     w24, w24, #1
    cmp     w24, w19
    b.ge    90f
    ldr     x22, [x20, w24, uxtw #3]
    b       19f
12: cmp     w0, #'c'
    b.ne    19f
    mov     w23, #1
    add     x22, x25, #2
    ldrb    w0, [x22]
    cbnz    w0, 19f
    add     w24, w24, #1
    cmp     w24, w19
    b.ge    90f
    ldr     x22, [x20, w24, uxtw #3]
19: add     w24, w24, #1
    b       1b
3:  cbz     x22, 90f
    mov     x0, #0
    bl      psh_get_input
    mov     x24, x0
    mov     x25, x1
    mov     x26, #0
4:  mov     x0, x24
    mov     x1, x25
    mov     x2, x26
    bl      psh_next_line
    cbz     x0, 8f
    mov     x26, x1
    cbz     w23, 5f
    // caracteres
    mov     x27, #0
41: adrp    x0, psh_line_buf
    add     x0, x0, :lo12:psh_line_buf
    ldrb    w0, [x0, x27]
    cbz     w0, 49f
    add     w0, w27, #1
    mov     x1, x22
    stp     x26, x27, [sp, #-16]!
    bl      psh_in_ranges
    ldp     x26, x27, [sp], #16
    cbz     w0, 42f
    adrp    x0, psh_line_buf
    add     x0, x0, :lo12:psh_line_buf
    ldrb    w0, [x0, x27]
    stp     x26, x27, [sp, #-16]!
    bl      pish_putc
    ldp     x26, x27, [sp], #16
42: add     x27, x27, #1
    b       41b
49: bl      psh_nl
    b       4b
5:  // campos
    mov     w27, #1                 // campo atual
    mov     w28, #0                 // ja imprimiu
    adrp    x0, psh_line_buf
    add     x0, x0, :lo12:psh_line_buf
    adrp    x1, psh_cut_start
    add     x1, x1, :lo12:psh_cut_start
    str     x0, [x1]
    mov     x1, x0
51: ldrb    w0, [x1]
    cbz     w0, 52f
    cmp     w0, w21
    b.eq    52f
    add     x1, x1, #1
    b       51b
52: adrp    x2, psh_cut_end
    add     x2, x2, :lo12:psh_cut_end
    str     x1, [x2]
    mov     w0, w27
    mov     x2, x1
    mov     x1, x22
    stp     x2, x27, [sp, #-16]!
    bl      psh_in_ranges
    ldp     x2, x27, [sp], #16
    mov     x1, x2
    cbz     w0, 53f
    cbz     w28, 521f
    mov     w0, w21
    stp     x1, x27, [sp, #-16]!
    bl      pish_putc
    ldp     x1, x27, [sp], #16
521:mov     w28, #1
    // imprimir campo [inicio,x1)
    adrp    x0, psh_cut_start
    add     x0, x0, :lo12:psh_cut_start
    ldr     x0, [x0]
    sub     x2, x1, x0
    mov     x1, x2
    stp     x27, x28, [sp, #-16]!
    bl      psh_printn
    ldp     x27, x28, [sp], #16
    // recuperar x1 fim campo
    adrp    x0, psh_cut_end
    add     x0, x0, :lo12:psh_cut_end
    ldr     x1, [x0]
53: ldrb    w0, [x1]
    cbz     w0, 59f
    add     x1, x1, #1
    adrp    x0, psh_cut_start
    add     x0, x0, :lo12:psh_cut_start
    str     x1, [x0]
    add     w27, w27, #1
    b       51b
59: bl      psh_nl
    b       4b
8:  mov     w0, #0
    b       99f
90: adrp    x0, psh_str_cut_usage
    add     x0, x0, :lo12:psh_str_cut_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// psh_in_ranges: w0=n x1="1,3-5" -> w0
psh_in_ranges:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
1:  ldrb    w0, [x20]
    cbz     w0, 9f
    mov     x0, x20
    bl      psh_parse_i64
    mov     x21, x0
    mov     x20, x1
    ldrb    w0, [x20]
    cmp     w0, #'-'
    b.ne    2f
    add     x20, x20, #1
    ldrb    w0, [x20]
    bl      psh_is_digit
    cbz     w0, 3f
    mov     x0, x20
    bl      psh_parse_i64
    mov     x22, x0
    mov     x20, x1
    cmp     w19, w21
    b.lt    4f
    cmp     w19, w22
    b.le    8f
    b       4f
3:  cmp     w19, w21
    b.ge    8f
    b       4f
2:  cmp     w19, w21
    b.eq    8f
4:  ldrb    w0, [x20]
    cmp     w0, #','
    b.ne    9f
    add     x20, x20, #1
    b       1b
8:  mov     w0, #1
    b       99f
9:  mov     w0, #0
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_tr:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #0                 // -d
    mov     w22, #1
    mov     x23, #0
    mov     x24, #0
1:  cmp     w22, w19
    b.ge    3f
    ldr     x0, [x20, w22, uxtw #3]
    adrp    x1, psh_str_dash_d
    add     x1, x1, :lo12:psh_str_dash_d
    bl      psh_streq
    cbz     w0, 2f
    mov     w21, #1
    b       19f
2:  cbz     x23, 21f
    ldr     x24, [x20, w22, uxtw #3]
    b       19f
21: ldr     x23, [x20, w22, uxtw #3]
19: add     w22, w22, #1
    b       1b
3:  cbz     x23, 90f
    cbnz    w21, 31f
    cbz     x24, 90f
31: // expandir conjuntos
    mov     x0, x23
    adrp    x1, psh_tr_from
    add     x1, x1, :lo12:psh_tr_from
    bl      psh_tr_expand
    mov     w25, w0
    cbz     w21, 32f
    mov     w26, #0
    b       4f
32: mov     x0, x24
    adrp    x1, psh_tr_to
    add     x1, x1, :lo12:psh_tr_to
    bl      psh_tr_expand
    mov     w26, w0
4:  mov     x0, #0
    bl      psh_get_input
    mov     x22, x0
    mov     x23, x1
    mov     x24, #0
41: cmp     x24, x23
    b.ge    8f
    ldrb    w0, [x22, x24]
    mov     w1, #0
42: cmp     w1, w25
    b.ge    43f
    adrp    x2, psh_tr_from
    add     x2, x2, :lo12:psh_tr_from
    ldrb    w2, [x2, x1]
    cmp     w2, w0
    b.eq    44f
    add     w1, w1, #1
    b       42b
44: cbnz    w21, 49f
    cmp     w1, w26
    b.lt    441f
    sub     w1, w26, #1
441:adrp    x2, psh_tr_to
    add     x2, x2, :lo12:psh_tr_to
    ldrb    w0, [x2, x1]
43: stp     x22, x24, [sp, #-16]!
    bl      pish_putc
    ldp     x22, x24, [sp], #16
49: add     x24, x24, #1
    b       41b
8:  mov     w0, #0
    b       99f
90: adrp    x0, psh_str_tr_usage
    add     x0, x0, :lo12:psh_str_tr_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// psh_tr_expand: x0=conjunto x1=out256 -> w0=n
psh_tr_expand:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, #0
    // classes [:upper:] etc simples
    adrp    x0, psh_str_tr_upper
    add     x0, x0, :lo12:psh_str_tr_upper
    mov     x1, x19
    bl      psh_streq
    cbz     w0, 1f
    mov     w0, #'A'
    mov     w1, #'Z'
    bl      psh_tr_range
    b       9f
1:  adrp    x0, psh_str_tr_lower
    add     x0, x0, :lo12:psh_str_tr_lower
    mov     x1, x19
    bl      psh_streq
    cbz     w0, 2f
    mov     w0, #'a'
    mov     w1, #'z'
    bl      psh_tr_range
    b       9f
2:  adrp    x0, psh_str_tr_digit
    add     x0, x0, :lo12:psh_str_tr_digit
    mov     x1, x19
    bl      psh_streq
    cbz     w0, 3f
    mov     w0, #'0'
    mov     w1, #'9'
    bl      psh_tr_range
    b       9f
3:  ldrb    w0, [x19]
    cbz     w0, 9f
    cmp     w0, #92
    b.ne    31f
    ldrb    w0, [x19, #1]
    cbz     w0, 9f
    cmp     w0, #'n'
    b.ne    311f
    mov     w0, #10
    b       32f
311:cmp     w0, #'t'
    b.ne    32f
    mov     w0, #9
32: add     x19, x19, #2
    b       33f
31: add     x19, x19, #1
33: // intervalo a-z?
    ldrb    w1, [x19]
    cmp     w1, #'-'
    b.ne    34f
    ldrb    w1, [x19, #1]
    cbz     w1, 34f
    mov     w22, w1
    add     x19, x19, #2
351:cmp     w0, w22
    b.gt    3b
    cmp     w21, #255
    b.ge    3b
    strb    w0, [x20, x21]
    add     w21, w21, #1
    add     w0, w0, #1
    b       351b
34: cmp     w21, #255
    b.ge    3b
    strb    w0, [x20, x21]
    add     w21, w21, #1
    b       3b
9:  mov     w0, w21
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_tr_range:                       // w0=inicio w1=fim, out x20
    mov     w21, #0
1:  cmp     w0, w1
    b.gt    9f
    strb    w0, [x20, x21]
    add     w21, w21, #1
    add     w0, w0, #1
    b       1b
9:  mov     w0, w21
    ret

psh_b_basename:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    cmp     w0, #2
    b.lt    90f
    mov     w19, w0
    mov     x20, x1
    ldr     x0, [x20, #8]
    bl      psh_basename
    mov     x21, x0
    cmp     w19, #3
    b.lt    8f
    mov     x0, x21
    ldr     x1, [x20, #16]
    bl      psh_endswith
    cbz     w0, 8f
    mov     x0, x21
    bl      psh_strlen
    mov     x22, x0
    ldr     x0, [x20, #16]
    bl      psh_strlen
    sub     x1, x22, x0
    mov     x0, x21
    bl      psh_printn
    bl      psh_nl
    b       9f
8:  mov     x0, x21
    bl      psh_print
    bl      psh_nl
9:  mov     w0, #0
    b       99f
90: adrp    x0, psh_str_basename_usage
    add     x0, x0, :lo12:psh_str_basename_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_dirname:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    cmp     w0, #2
    b.lt    90f
    ldr     x19, [x1, #8]
    mov     x0, x19
    bl      psh_strlen
    mov     x20, x0
1:  cbz     x20, 2f
    sub     x20, x20, #1
    ldrb    w0, [x19, x20]
    cmp     w0, #'/'
    b.ne    1b
    cbz     x20, 3f
    mov     x0, x19
    mov     x1, x20
    bl      psh_printn
    bl      psh_nl
    b       8f
3:  mov     w0, #'/'
    bl      pish_putc
    bl      psh_nl
    b       8f
2:  mov     w0, #'.'
    bl      pish_putc
    bl      psh_nl
8:  mov     w0, #0
    b       99f
90: adrp    x0, psh_str_dirname_usage
    add     x0, x0, :lo12:psh_str_dirname_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_b_rev:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x0, #0
    bl      psh_get_input
    mov     x19, x0
    mov     x20, x1
    mov     x21, #0
1:  mov     x0, x19
    mov     x1, x20
    mov     x2, x21
    bl      psh_next_line
    cbz     x0, 8f
    mov     x21, x1
    adrp    x0, psh_line_buf
    add     x0, x0, :lo12:psh_line_buf
    bl      psh_strlen
    mov     x22, x0
2:  cbz     x22, 3f
    sub     x22, x22, #1
    adrp    x0, psh_line_buf
    add     x0, x0, :lo12:psh_line_buf
    ldrb    w0, [x0, x22]
    stp     x21, x22, [sp, #-16]!
    bl      pish_putc
    ldp     x21, x22, [sp], #16
    b       2b
3:  bl      psh_nl
    b       1b
8:  mov     w0, #0
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_b_seq:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    90f
    mov     x21, #1                 // inicio
    mov     x22, #1                 // passo
    ldr     x0, [x20, #8]
    bl      psh_parse_i64
    mov     x23, x0                 // fim ou inicio
    cmp     w19, #3
    b.lt    1f
    mov     x21, x23
    ldr     x0, [x20, #16]
    bl      psh_parse_i64
    mov     x23, x0
    cmp     w19, #4
    b.lt    1f
    mov     x22, x23
    ldr     x0, [x20, #24]
    bl      psh_parse_i64
    mov     x23, x0
1:  cbz     x22, 90f
    mov     x24, x21
2:  mov     x9, #0
2:  cmp     x22, x9
    b.lt    21f
    cmp     x24, x23
    b.gt    8f
    b       22f
21: cmp     x24, x23
    b.lt    8f
22: mov     x0, x24
    stp     x24, x23, [sp, #-16]!
    bl      psh_print_dec
    bl      psh_nl
    ldp     x24, x23, [sp], #16
    add     x24, x24, x22
    b       2b
8:  mov     w0, #0
    b       99f
90: adrp    x0, psh_str_seq_usage
    add     x0, x0, :lo12:psh_str_seq_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_b_xargs:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #0                 // -n
    mov     w22, #1
1:  cmp     w22, w19
    b.ge    3f
    ldr     x0, [x20, w22, uxtw #3]
    adrp    x1, psh_str_dash_n
    add     x1, x1, :lo12:psh_str_dash_n
    bl      psh_streq
    cbz     w0, 3f
    add     w22, w22, #1
    cmp     w22, w19
    b.ge    90f
    ldr     x0, [x20, w22, uxtw #3]
    bl      psh_parse_i64
    mov     w21, w0
    add     w22, w22, #1
    b       1b
3:  // comando base em psh_join_buf (aspas simples)
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    strb    wzr, [x0]
    cmp     w22, w19
    b.lt    31f
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    adrp    x1, psh_str_echo_word
    add     x1, x1, :lo12:psh_str_echo_word
    mov     w2, #8192
    bl      psh_strcpy_lim
    b       4f
31: cmp     w22, w19
    b.ge    4f
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    bl      psh_strlen
    cbz     x0, 32f
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    adrp    x1, psh_str_space
    add     x1, x1, :lo12:psh_str_space
    mov     w2, #8192
    stp     x22, x20, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x22, x20, [sp], #16
32: adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    adrp    x1, psh_str_quote
    add     x1, x1, :lo12:psh_str_quote
    mov     w2, #8192
    stp     x22, x20, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x22, x20, [sp], #16
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    ldr     x1, [x20, w22, uxtw #3]
    mov     w2, #8192
    stp     x22, x20, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x22, x20, [sp], #16
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    adrp    x1, psh_str_quote
    add     x1, x1, :lo12:psh_str_quote
    mov     w2, #8192
    stp     x22, x20, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x22, x20, [sp], #16
    add     w22, w22, #1
    b       31b
4:  mov     x0, #0
    bl      psh_get_input
    mov     x22, x0
    mov     x23, x1
    // guardar base
    adrp    x0, psh_xargs_base
    add     x0, x0, :lo12:psh_xargs_base
    adrp    x1, psh_join_buf
    add     x1, x1, :lo12:psh_join_buf
    mov     w2, #4096
    bl      psh_strcpy_lim
    mov     x24, #0                 // pos entrada
    mov     w25, #0                 // codigo
    mov     w26, #0                 // itens no lote
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    adrp    x1, psh_xargs_base
    add     x1, x1, :lo12:psh_xargs_base
    mov     w2, #8192
    bl      psh_strcpy_lim
5:  // proxima palavra (espacos/newlines)
    cmp     x24, x23
    b.ge    8f
    ldrb    w0, [x22, x24]
    cmp     w0, #' '
    b.eq    51f
    cmp     w0, #9
    b.eq    51f
    cmp     w0, #10
    b.eq    51f
    cmp     w0, #13
    b.ne    52f
51: add     x24, x24, #1
    b       5b
52: mov     x0, x24
53: cmp     x0, x23
    b.ge    54f
    ldrb    w1, [x22, x0]
    cmp     w1, #' '
    b.eq    54f
    cmp     w1, #9
    b.eq    54f
    cmp     w1, #10
    b.eq    54f
    add     x0, x0, #1
    b       53b
54: // palavra [x24,x0)
    str     x0, [sp, #72]
    adrp    x1, psh_join_buf
    add     x1, x1, :lo12:psh_join_buf
    mov     x0, x1
    adrp    x1, psh_str_space_quote
    add     x1, x1, :lo12:psh_str_space_quote
    mov     w2, #8192
    stp     x22, x24, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x22, x24, [sp], #16
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    bl      psh_strlen
    adrp    x1, psh_join_buf
    add     x1, x1, :lo12:psh_join_buf
    add     x1, x1, x0
    add     x2, x22, x24
    ldr     x0, [sp, #72]
    sub     x3, x0, x24
    cmp     x3, #500
    b.le    541f
    mov     x3, #500
541:mov     x0, x1
    mov     x1, x2
    mov     x2, x3
    stp     x22, x24, [sp, #-16]!
    bl      psh_memcpy
    ldp     x22, x24, [sp], #16
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    bl      psh_strlen
    adrp    x1, psh_join_buf
    add     x1, x1, :lo12:psh_join_buf
    strb    wzr, [x1, x0]
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    adrp    x1, psh_str_quote
    add     x1, x1, :lo12:psh_str_quote
    mov     w2, #8192
    stp     x22, x24, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x22, x24, [sp], #16
    ldr     x24, [sp, #72]
    add     w26, w26, #1
    cbz     w21, 5b
    cmp     w26, w21
    b.lt    5b
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    stp     x22, x24, [sp, #-16]!
    bl      psh_exec_text
    ldp     x22, x24, [sp], #16
    mov     w25, w0
    mov     w26, #0
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    adrp    x1, psh_xargs_base
    add     x1, x1, :lo12:psh_xargs_base
    mov     w2, #8192
    bl      psh_strcpy_lim
    b       5b
8:  cbz     w26, 81f
    adrp    x0, psh_join_buf
    add     x0, x0, :lo12:psh_join_buf
    bl      psh_exec_text
    mov     w25, w0
81: mov     w0, w25
    b       99f
90: adrp    x0, psh_str_xargs_usage
    add     x0, x0, :lo12:psh_str_xargs_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ---------- apps / rede ----------
psh_b_apps:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, #0
1:  adrp    x0, psh_app_names
    add     x0, x0, :lo12:psh_app_names
    mov     x1, #16
    mul     x0, x19, x1
    adrp    x1, psh_app_names
    add     x1, x1, :lo12:psh_app_names
    add     x20, x0, x1
    ldr     x0, [x20]
    cbz     x0, 8f
    bl      psh_print
    mov     w0, #9
    bl      pish_putc
    ldr     w0, [x20, #8]
    stp     x19, x20, [sp, #-16]!
    bl      app_is_open
    ldp     x19, x20, [sp], #16
    cbz     w0, 2f
    adrp    x0, psh_str_app_open
    add     x0, x0, :lo12:psh_str_app_open
    b       3f
2:  adrp    x0, psh_str_app_closed
    add     x0, x0, :lo12:psh_str_app_closed
3:  bl      psh_print
    bl      psh_nl
    add     w19, w19, #1
    b       1b
8:  mov     w0, #0
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_b_open:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #2
    b.lt    90f
    mov     w21, #1
    mov     w22, #0
1:  cmp     w21, w19
    b.ge    8f
    ldr     x23, [x20, w21, uxtw #3]
    mov     x0, x23
    stp     x21, x20, [sp, #-16]!
    bl      psh_app_id_by_name
    ldp     x21, x20, [sp], #16
    cmp     w0, #0
    b.lt    2f
    stp     x21, x20, [sp, #-16]!
    bl      app_raise
    ldp     x21, x20, [sp], #16
    b       7f
2:  mov     x0, x23
    adrp    x1, psh_str_pia_ext
    add     x1, x1, :lo12:psh_str_pia_ext
    bl      psh_endswith
    cbnz    w0, 3f
    mov     x0, x23
    bl      psh_exists
    cbz     w0, 4f
    mov     x0, x23
    bl      psh_is_dir
    cbz     w0, 5f
    // pasta: Gerenciador de arquivos (id 15)
    mov     w0, #15
    bl      app_raise
    adrp    x0, psh_str_open_dir_note
    add     x0, x0, :lo12:psh_str_open_dir_note
    bl      psh_print
    b       7f
5:  mov     x0, x23
    adrp    x1, psh_str_pish_ext
    add     x1, x1, :lo12:psh_str_pish_ext
    bl      psh_endswith
    cbz     w0, 6f
    mov     x0, x23
    mov     w1, #0
    mov     x2, #0
    stp     x21, x20, [sp, #-16]!
    bl      psh_run_script_argv
    ldp     x21, x20, [sp], #16
    mov     w22, w0
    b       7f
6:  // arquivo comum: Editor + nota honesta
    mov     w0, #1
    bl      app_raise
    adrp    x0, psh_str_open_file_note1
    add     x0, x0, :lo12:psh_str_open_file_note1
    bl      psh_print
    mov     x0, x23
    bl      psh_print
    adrp    x0, psh_str_open_file_note2
    add     x0, x0, :lo12:psh_str_open_file_note2
    bl      psh_print
    b       7f
3:  mov     x0, x23
    stp     x21, x20, [sp, #-16]!
    bl      psh_open_app_path
    ldp     x21, x20, [sp], #16
    cbz     w0, 7f
    adrp    x0, psh_str_open_colon
    add     x0, x0, :lo12:psh_str_open_colon
    bl      psh_eprint
    mov     x0, x23
    bl      psh_eprint
    adrp    x0, psh_str_open_fail
    add     x0, x0, :lo12:psh_str_open_fail
    bl      psh_eprint
    mov     w22, #1
    b       7f
4:  // tentar .pia pelo nome
    mov     x0, x23
    stp     x21, x20, [sp, #-16]!
    bl      pia_wm_open_by_name
    ldp     x21, x20, [sp], #16
    cbz     w0, 7f
    adrp    x0, psh_str_open_colon
    add     x0, x0, :lo12:psh_str_open_colon
    bl      psh_eprint
    mov     x0, x23
    bl      psh_eprint
    adrp    x0, psh_str_open_not_found
    add     x0, x0, :lo12:psh_str_open_not_found
    bl      psh_eprint
    mov     w22, #1
7:  add     w21, w21, #1
    b       1b
8:  mov     w0, w22
    b       99f
90: adrp    x0, psh_str_open_usage
    add     x0, x0, :lo12:psh_str_open_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_b_ifconfig:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, net_iface_active
    add     x0, x0, :lo12:net_iface_active
    ldr     w0, [x0]
    cmp     w0, #2
    b.eq    1f
    cmp     w0, #1
    b.eq    2f
    adrp    x0, psh_str_if_none
    add     x0, x0, :lo12:psh_str_if_none
    bl      psh_print
    b       3f
1:  adrp    x0, psh_str_if_wlan
    add     x0, x0, :lo12:psh_str_if_wlan
    bl      psh_print
    b       3f
2:  adrp    x0, psh_str_if_eth
    add     x0, x0, :lo12:psh_str_if_eth
    bl      psh_print
3:  adrp    x0, psh_str_if_mac
    add     x0, x0, :lo12:psh_str_if_mac
    bl      psh_print
    adrp    x0, net_mac
    add     x0, x0, :lo12:net_mac
    bl      psh_print_mac
    bl      psh_nl
    adrp    x0, psh_str_if_inet
    add     x0, x0, :lo12:psh_str_if_inet
    bl      psh_print
    adrp    x0, net_ip
    add     x0, x0, :lo12:net_ip
    bl      psh_print_ip
    adrp    x0, psh_str_if_mask
    add     x0, x0, :lo12:psh_str_if_mask
    bl      psh_print
    adrp    x0, net_mask
    add     x0, x0, :lo12:net_mask
    bl      psh_print_ip
    bl      psh_nl
    adrp    x0, psh_str_if_gw
    add     x0, x0, :lo12:psh_str_if_gw
    bl      psh_print
    adrp    x0, net_gw
    add     x0, x0, :lo12:net_gw
    bl      psh_print_ip
    adrp    x0, psh_str_if_dns
    add     x0, x0, :lo12:psh_str_if_dns
    bl      psh_print
    adrp    x0, net_dns
    add     x0, x0, :lo12:net_dns
    bl      psh_print_ip
    bl      psh_nl
    adrp    x0, psh_str_if_link
    add     x0, x0, :lo12:psh_str_if_link
    bl      psh_print
    adrp    x0, net_link
    add     x0, x0, :lo12:net_link
    ldr     w0, [x0]
    cbz     w0, 4f
    adrp    x0, psh_str_yes
    add     x0, x0, :lo12:psh_str_yes
    b       5f
4:  adrp    x0, psh_str_no
    add     x0, x0, :lo12:psh_str_no
5:  bl      psh_print
    adrp    x0, psh_str_if_speed
    add     x0, x0, :lo12:psh_str_if_speed
    bl      psh_print
    adrp    x0, net_speed
    add     x0, x0, :lo12:net_speed
    ldr     w0, [x0]
    bl      psh_print_dec
    adrp    x0, psh_str_if_mbps
    add     x0, x0, :lo12:psh_str_if_mbps
    bl      psh_print
    adrp    x0, psh_str_if_ready
    add     x0, x0, :lo12:psh_str_if_ready
    bl      psh_print
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    ldr     w0, [x0]
    cbz     w0, 6f
    adrp    x0, psh_str_yes
    add     x0, x0, :lo12:psh_str_yes
    b       7f
6:  adrp    x0, psh_str_no
    add     x0, x0, :lo12:psh_str_no
7:  bl      psh_print
    bl      psh_nl
    adrp    x0, psh_str_if_rx
    add     x0, x0, :lo12:psh_str_if_rx
    bl      psh_print
    adrp    x0, net_rx_count
    add     x0, x0, :lo12:net_rx_count
    ldr     x0, [x0]
    bl      psh_print_dec
    adrp    x0, psh_str_if_tx
    add     x0, x0, :lo12:psh_str_if_tx
    bl      psh_print
    adrp    x0, net_tx_count
    add     x0, x0, :lo12:net_tx_count
    ldr     x0, [x0]
    bl      psh_print_dec
    bl      psh_nl
    mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret

psh_b_ip:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    cmp     w0, #2
    b.lt    1f
    ldr     x19, [x1, #8]
    mov     x0, x19
    adrp    x1, psh_str_route
    add     x1, x1, :lo12:psh_str_route
    bl      psh_streq
    cbz     w0, 1f
    adrp    x0, psh_str_route_default
    add     x0, x0, :lo12:psh_str_route_default
    bl      psh_print
    adrp    x0, net_gw
    add     x0, x0, :lo12:net_gw
    bl      psh_print_ip
    adrp    x0, psh_str_route_dev
    add     x0, x0, :lo12:psh_str_route_dev
    bl      psh_print
    adrp    x0, net_iface_active
    add     x0, x0, :lo12:net_iface_active
    ldr     w0, [x0]
    cmp     w0, #2
    b.eq    2f
    adrp    x0, psh_str_eth0
    add     x0, x0, :lo12:psh_str_eth0
    b       3f
2:  adrp    x0, psh_str_wlan0
    add     x0, x0, :lo12:psh_str_wlan0
3:  bl      psh_print
    bl      psh_nl
    mov     w0, #0
    b       99f
1:  bl      psh_b_ifconfig
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_b_ping:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #4                 // -c
    mov     x22, #1000              // -W ms
    mov     x23, #0                 // host
    mov     w24, #1
1:  cmp     w24, w19
    b.ge    3f
    ldr     x0, [x20, w24, uxtw #3]
    adrp    x1, psh_str_dash_c
    add     x1, x1, :lo12:psh_str_dash_c
    bl      psh_streq
    cbz     w0, 11f
    add     w24, w24, #1
    cmp     w24, w19
    b.ge    90f
    ldr     x0, [x20, w24, uxtw #3]
    bl      psh_parse_i64
    mov     w21, w0
    b       19f
11: ldr     x0, [x20, w24, uxtw #3]
    adrp    x1, psh_str_dash_W
    add     x1, x1, :lo12:psh_str_dash_W
    bl      psh_streq
    cbz     w0, 2f
    add     w24, w24, #1
    cmp     w24, w19
    b.ge    90f
    ldr     x0, [x20, w24, uxtw #3]
    bl      psh_parse_duration_ms
    cmp     x0, #0
    b.lt    90f
    mov     x22, x0
    b       19f
2:  ldr     x23, [x20, w24, uxtw #3]
19: add     w24, w24, #1
    b       1b
3:  cbz     x23, 90f
    cmp     w21, #0
    b.le    90f
    sub     sp, sp, #32             // ip destino
    mov     x0, x23
    mov     x1, sp
    bl      net_resolve
    cbz     w0, 4f
    mov     w24, w0
    add     sp, sp, #32
    adrp    x0, psh_str_ping_colon
    add     x0, x0, :lo12:psh_str_ping_colon
    bl      psh_eprint
    mov     x0, x23
    bl      psh_eprint
    adrp    x0, psh_str_ping_resolve_fail
    add     x0, x0, :lo12:psh_str_ping_resolve_fail
    bl      psh_eprint
    mov     w0, #2
    b       99f
4:  adrp    x0, psh_str_ping_head1
    add     x0, x0, :lo12:psh_str_ping_head1
    bl      psh_print
    mov     x0, x23
    bl      psh_print
    adrp    x0, psh_str_ping_head2
    add     x0, x0, :lo12:psh_str_ping_head2
    bl      psh_print
    mov     x0, sp
    bl      psh_print_ip
    adrp    x0, psh_str_ping_head3
    add     x0, x0, :lo12:psh_str_ping_head3
    bl      psh_print
    mov     w25, #0                 // seq
    mov     w26, #0                 // recebidos
    mov     x27, #0                 // soma rtt
    mov     w28, #0                 // interrompido
5:  cmp     w25, w21
    b.ge    8f
    add     w25, w25, #1
    // montar pacote ICMP 64 bytes em psh_icmp_buf
    adrp    x0, psh_icmp_buf
    add     x0, x0, :lo12:psh_icmp_buf
    mov     w1, #0
    mov     x2, #64
    bl      psh_memset
    adrp    x0, psh_icmp_buf
    add     x0, x0, :lo12:psh_icmp_buf
    mov     w1, #8
    strb    w1, [x0]
    mov     w1, #0x5049             // id "PI"
    // guardar id BE
    adrp    x2, psh_icmp_id
    add     x2, x2, :lo12:psh_icmp_id
    str     w1, [x2]
    mov     w2, w1
    lsr     w2, w2, #8
    strb    w2, [x0, #4]
    strb    w1, [x0, #5]
    mov     w2, w25
    lsr     w2, w2, #8
    strb    w2, [x0, #6]
    strb    w25, [x0, #7]
    mov     x1, #8
61: mov     x9, #64
61: cmp     x1, x9
    b.ge    62f
    add     w2, w1, #0x30
    strb    w2, [x0, x1]
    add     x1, x1, #1
    b       61b
62: mov     x0, #0
    str     x0, [sp, #16]
    adrp    x0, psh_icmp_got
    add     x0, x0, :lo12:psh_icmp_got
    str     wzr, [x0]
    bl      psh_now_ms
    str     x0, [sp, #16]           // inicio
    adrp    x0, psh_icmp_buf
    add     x0, x0, :lo12:psh_icmp_buf
    mov     x1, #64
    bl      net_csum16
    adrp    x1, psh_icmp_buf
    add     x1, x1, :lo12:psh_icmp_buf
    // csum BE em bytes 2..3
    mov     w2, w0
    lsr     w2, w2, #8
    strb    w2, [x1, #2]
    strb    w0, [x1, #3]
    mov     x0, sp
    mov     w1, #1
    adrp    x2, psh_icmp_buf
    add     x2, x2, :lo12:psh_icmp_buf
    mov     w3, #64
    bl      net_send_ipv4
    cbnz    w0, 63f
    // esperar resposta
    mov     x0, x22
    str     x0, [sp, #24]
64: adrp    x0, psh_icmp_got
    add     x0, x0, :lo12:psh_icmp_got
    ldr     w0, [x0]
    cbnz    w0, 65f
    bl      psh_now_ms
    ldr     x1, [sp, #16]
    sub     x0, x0, x1
    cmp     x0, x22
    b.ge    66f
    bl      net_poll
    bl      psh_poll_key
    cmp     w0, #0
    b.lt    64b
    bl      psh_check_interrupt_key
    cmp     w0, #1
    b.eq    67f
    cmp     w0, #2
    b.eq    68f
    b       64b
65: bl      psh_now_ms
    ldr     x1, [sp, #16]
    sub     x0, x0, x1
    add     x27, x27, x0
    str     x0, [sp, #24]
    add     w26, w26, #1
    adrp    x0, psh_str_ping_reply1
    add     x0, x0, :lo12:psh_str_ping_reply1
    bl      psh_print
    mov     x0, sp
    bl      psh_print_ip
    adrp    x0, psh_str_ping_reply2
    add     x0, x0, :lo12:psh_str_ping_reply2
    bl      psh_print
    mov     w0, w25
    bl      psh_print_dec
    adrp    x0, psh_str_ping_reply3
    add     x0, x0, :lo12:psh_str_ping_reply3
    bl      psh_print
    ldr     x0, [sp, #24]
    bl      psh_print_dec
    adrp    x0, psh_str_ms_nl
    add     x0, x0, :lo12:psh_str_ms_nl
    bl      psh_print
    b       69f
66: adrp    x0, psh_str_ping_timeout1
    add     x0, x0, :lo12:psh_str_ping_timeout1
    bl      psh_print
    mov     w0, w25
    bl      psh_print_dec
    adrp    x0, psh_str_ping_timeout2
    add     x0, x0, :lo12:psh_str_ping_timeout2
    bl      psh_print
    b       69f
67: mov     w28, #130
    b       8f
68: mov     w28, #148
    b       8f
63: adrp    x0, psh_str_ping_send_fail
    add     x0, x0, :lo12:psh_str_ping_send_fail
    bl      psh_eprint
69: cmp     w25, w21
    b.ge    5b
    mov     x0, #1000
    bl      psh_wait_ms
    cmp     w0, #130
    b.eq    67b
    cmp     w0, #148
    b.eq    68b
    b       5b
8:  adrp    x0, psh_str_ping_stats1
    add     x0, x0, :lo12:psh_str_ping_stats1
    bl      psh_print
    mov     x0, x23
    bl      psh_print
    adrp    x0, psh_str_ping_stats2
    add     x0, x0, :lo12:psh_str_ping_stats2
    bl      psh_print
    mov     w0, w25
    bl      psh_print_dec
    adrp    x0, psh_str_ping_stats3
    add     x0, x0, :lo12:psh_str_ping_stats3
    bl      psh_print
    mov     w0, w26
    bl      psh_print_dec
    adrp    x0, psh_str_ping_stats4
    add     x0, x0, :lo12:psh_str_ping_stats4
    bl      psh_print
    cbz     w25, 81f
    sub     w0, w25, w26
    mov     w1, #100
    mul     w0, w0, w1
    udiv    w0, w0, w25
    bl      psh_print_dec
81: adrp    x0, psh_str_ping_loss
    add     x0, x0, :lo12:psh_str_ping_loss
    bl      psh_print
    cbz     w26, 82f
    adrp    x0, psh_str_ping_rtt
    add     x0, x0, :lo12:psh_str_ping_rtt
    bl      psh_print
    udiv    x0, x27, x26
    bl      psh_print_dec
    adrp    x0, psh_str_ms_nl
    add     x0, x0, :lo12:psh_str_ms_nl
    bl      psh_print
82: add     sp, sp, #32
    cbnz    w28, 83f
    cmp     w26, #0
    cset    w0, eq
    b       99f
83: mov     w0, w28
    b       99f
90: adrp    x0, psh_str_ping_usage
    add     x0, x0, :lo12:psh_str_ping_usage
    bl      psh_usage_err
99: ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ---------- historico / editor de linha ----------
psh_history_add:                    // x0=linha
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    ldrb    w0, [x19]
    cbz     w0, 9f
    cmp     w0, #' '
    b.eq    9f
    adrp    x0, psh_hist_count
    add     x0, x0, :lo12:psh_hist_count
    ldr     w20, [x0]
    cbz     w20, 1f
    sub     w0, w20, #1
    mov     x1, #512
    mul     x0, x0, x1
    adrp    x1, psh_history
    add     x1, x1, :lo12:psh_history
    add     x0, x0, x1
    mov     x1, x19
    bl      psh_streq
    cbnz    w0, 9f
1:  cmp     w20, #32
    b.lt    2f
    // deslocar para cima
    adrp    x0, psh_history
    add     x0, x0, :lo12:psh_history
    add     x1, x0, #512
    mov     x2, #(31*512)
    bl      psh_memmove
    mov     w20, #31
2:  mov     x0, #512
    mul     x0, x20, x0
    adrp    x1, psh_history
    add     x1, x1, :lo12:psh_history
    add     x0, x0, x1
    mov     x1, x19
    mov     w2, #512
    bl      psh_strcpy_lim
    add     w20, w20, #1
    adrp    x0, psh_hist_count
    add     x0, x0, :lo12:psh_hist_count
    str     w20, [x0]
    adrp    x0, psh_hist_total
    add     x0, x0, :lo12:psh_hist_total
    ldr     w0, [x0]
    add     w0, w0, #1
    adrp    x1, psh_hist_total
    add     x1, x1, :lo12:psh_hist_total
    str     w0, [x1]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// psh_hist_expand: expande !! !n !prefixo em pish_line
psh_hist_expand:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adrp    x19, pish_line
    add     x19, x19, :lo12:pish_line
    adrp    x20, psh_expand_buf
    add     x20, x20, :lo12:psh_expand_buf
    strb    wzr, [x20]
    mov     x21, #0                 // pos leitura
    mov     w22, #0                 // dentro aspas simples
1:  ldrb    w0, [x19, x21]
    cbz     w0, 8f
    cmp     w0, #39
    b.ne    11f
    eor     w22, w22, #1
    b       7f
11: cmp     w0, #'!'
    b.ne    7f
    cbnz    w22, 7f
    add     x1, x21, #1
    ldrb    w0, [x19, x1]
    cbz     w0, 7f
    cmp     w0, #' '
    b.eq    7f
    cmp     w0, #'='
    b.eq    7f
    // encontrar entrada
    cmp     w0, #'!'
    b.ne    12f
    adrp    x0, psh_hist_count
    add     x0, x0, :lo12:psh_hist_count
    ldr     w0, [x0]
    cbz     w0, 7f
    sub     w0, w0, #1
    mov     x1, #512
    mul     x0, x0, x1
    adrp    x1, psh_history
    add     x1, x1, :lo12:psh_history
    add     x23, x0, x1
    add     x21, x21, #2
    b       6f
12: bl      psh_is_digit
    cbz     w0, 13f
    add     x0, x19, x21
    add     x0, x0, #1
    bl      psh_parse_i64
    mov     x23, x0
    sub     x21, x1, x19
    adrp    x0, psh_hist_total
    add     x0, x0, :lo12:psh_hist_total
    ldr     w0, [x0]
    adrp    x1, psh_hist_count
    add     x1, x1, :lo12:psh_hist_count
    ldr     w1, [x1]
    sub     w0, w0, w1
    sub     x23, x23, x0
    sub     x23, x23, #1
    cmp     x23, #0
    b.lt    7f
    cmp     x23, x1
    b.ge    7f
    mov     x0, #512
    mul     x23, x23, x0
    adrp    x0, psh_history
    add     x0, x0, :lo12:psh_history
    add     x23, x23, x0
    b       6f
13: // !prefixo
    add     x23, x19, x21
    add     x23, x23, #1
    mov     x24, #0
131:ldrb    w0, [x23, x24]
    cbz     w0, 132f
    cmp     w0, #' '
    b.eq    132f
    cmp     w0, #';'
    b.eq    132f
    add     x24, x24, #1
    b       131b
132:cbz     x24, 7f
    // procurar do mais recente
    adrp    x0, psh_hist_count
    add     x0, x0, :lo12:psh_hist_count
    ldr     w0, [x0]
133:cbz     w0, 7f
    sub     w0, w0, #1
    mov     x1, #512
    mul     x1, x0, x1
    adrp    x2, psh_history
    add     x2, x2, :lo12:psh_history
    add     x1, x1, x2
    mov     x2, x24
    stp     x0, x24, [sp, #-16]!
    mov     x0, x1
    mov     x1, x23
    bl      psh_startswith_n
    mov     w3, w0
    ldp     x0, x24, [sp], #16
    cbz     w3, 133b
    mov     x1, #512
    mul     x1, x0, x1
    adrp    x2, psh_history
    add     x2, x2, :lo12:psh_history
    add     x23, x1, x2
    add     x21, x21, #1
    add     x21, x21, x24
6:  mov     x0, x20
    mov     x1, x23
    mov     w2, #512
    stp     x21, x22, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x21, x22, [sp], #16
    b       1b
7:  adrp    x0, psh_expand_buf
    add     x0, x0, :lo12:psh_expand_buf
    bl      psh_strlen
    cmp     x0, #510
    b.ge    71f
    ldrb    w1, [x19, x21]
    strb    w1, [x20, x0]
    add     x0, x0, #1
    strb    wzr, [x20, x0]
71: add     x21, x21, #1
    b       1b
8:  adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    adrp    x1, psh_expand_buf
    add     x1, x1, :lo12:psh_expand_buf
    mov     w2, #512
    bl      psh_strcpy_lim
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    bl      psh_strlen
    adrp    x1, pish_line_len
    add     x1, x1, :lo12:pish_line_len
    str     w0, [x1]
    adrp    x1, pish_cursor
    add     x1, x1, :lo12:pish_cursor
    str     w0, [x1]
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_startswith_n:                   // x0=texto x1=prefixo x2=n
    mov     x3, #0
1:  cmp     x3, x2
    b.ge    8f
    ldrb    w4, [x0, x3]
    ldrb    w5, [x1, x3]
    cmp     w4, w5
    b.ne    9f
    add     x3, x3, #1
    b       1b
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

psh_line_insert:                    // w0=carater
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x0, pish_line_len
    add     x0, x0, :lo12:pish_line_len
    ldr     w20, [x0]
    cmp     w20, #510
    b.ge    9f
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    ldr     w1, [x0]
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    add     x0, x0, x1
    add     x0, x0, #1
    adrp    x1, pish_line
    add     x1, x1, :lo12:pish_line
    adrp    x2, pish_cursor
    add     x2, x2, :lo12:pish_cursor
    ldr     w2, [x2]
    add     x1, x1, x2
    sub     x2, x20, x2
    add     x2, x2, #1
    bl      psh_memmove
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    adrp    x1, pish_cursor
    add     x1, x1, :lo12:pish_cursor
    ldr     w1, [x1]
    strb    w19, [x0, x1]
    add     w1, w1, #1
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    str     w1, [x0]
    add     w20, w20, #1
    adrp    x0, pish_line_len
    add     x0, x0, :lo12:pish_line_len
    str     w20, [x0]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_line_insert_str:                // x0=str
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, #0
1:  ldrb    w0, [x19, x20]
    cbz     w0, 9f
    stp     x19, x20, [sp, #-16]!
    bl      psh_line_insert
    ldp     x19, x20, [sp], #16
    add     x20, x20, #1
    b       1b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_line_delete_range:              // w0=inicio w1=fim (exclusivo)
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    cmp     w20, w19
    b.le    9f
    adrp    x0, pish_line_len
    add     x0, x0, :lo12:pish_line_len
    ldr     w21, [x0]
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    add     x0, x0, x19
    adrp    x1, pish_line
    add     x1, x1, :lo12:pish_line
    add     x1, x1, x20
    sub     x2, x21, x20
    add     x2, x2, #1
    bl      psh_memmove
    sub     w21, w21, w20
    add     w21, w21, w19
    adrp    x0, pish_line_len
    add     x0, x0, :lo12:pish_line_len
    str     w21, [x0]
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    str     w19, [x0]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_kill_save:                      // w0=inicio w1=fim
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    sub     x2, x20, x19
    cmp     x2, #511
    b.le    1f
    mov     x2, #511
1:  adrp    x0, psh_kill_buf
    add     x0, x0, :lo12:psh_kill_buf
    adrp    x1, pish_line
    add     x1, x1, :lo12:pish_line
    add     x1, x1, x19
    stp     x2, x19, [sp, #-16]!
    bl      psh_memcpy
    ldp     x2, x19, [sp], #16
    adrp    x0, psh_kill_buf
    add     x0, x0, :lo12:psh_kill_buf
    strb    wzr, [x0, x2]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_word_back_pos:                  // -> w0 posicao
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    ldr     w0, [x0]
    adrp    x1, pish_line
    add     x1, x1, :lo12:pish_line
1:  cbz     w0, 2f
    sub     w2, w0, #1
    ldrb    w2, [x1, x2]
    cmp     w2, #' '
    b.eq    11f
    cmp     w2, #9
    b.ne    2f
11: sub     w0, w0, #1
    b       1b
2:  cbz     w0, 9f
    sub     w2, w0, #1
    ldrb    w2, [x1, x2]
    cmp     w2, #' '
    b.eq    9f
    cmp     w2, #9
    b.eq    9f
    sub     w0, w0, #1
    b       2b
9:  ret

psh_word_fwd_pos:
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    ldr     w0, [x0]
    adrp    x1, pish_line_len
    add     x1, x1, :lo12:pish_line_len
    ldr     w1, [x1]
    adrp    x2, pish_line
    add     x2, x2, :lo12:pish_line
1:  cmp     w0, w1
    b.ge    2f
    ldrb    w3, [x2, x0]
    cmp     w3, #' '
    b.eq    11f
    cmp     w3, #9
    b.ne    2f
11: add     w0, w0, #1
    b       1b
2:  cmp     w0, w1
    b.ge    9f
    ldrb    w3, [x2, x0]
    cmp     w3, #' '
    b.eq    9f
    cmp     w3, #9
    b.eq    9f
    add     w0, w0, #1
    b       2b
9:  ret

psh_hist_nav_to:                    // w0=indice ou -1
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cmp     w19, #0
    b.lt    1f
    mov     x0, #512
    mul     x0, x19, x0
    adrp    x1, psh_history
    add     x1, x1, :lo12:psh_history
    add     x1, x0, x1
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    mov     w2, #512
    bl      psh_strcpy_lim
    b       2f
1:  adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    adrp    x1, psh_saved_line
    add     x1, x1, :lo12:psh_saved_line
    mov     w2, #512
    bl      psh_strcpy_lim
2:  adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    bl      psh_strlen
    adrp    x1, pish_line_len
    add     x1, x1, :lo12:pish_line_len
    str     w0, [x1]
    adrp    x1, pish_cursor
    add     x1, x1, :lo12:pish_cursor
    str     w0, [x1]
    adrp    x0, psh_hist_nav
    add     x0, x0, :lo12:psh_hist_nav
    str     w19, [x0]
    ldp     x19, x30, [sp], #16
    ret

// pish_feed_key: w0=tecla -> w0=flags
// 1 redesenhar 2 executar 4 limpar 8 sair 16 lista
// 32 interrompido (Ctrl+C na edicao)
pish_feed_key:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    cmp     w19, #9
    b.eq    1f
    adrp    x0, psh_tab_count
    add     x0, x0, :lo12:psh_tab_count
    str     wzr, [x0]
1:  adrp    x0, pish_searching
    add     x0, x0, :lo12:pish_searching
    ldr     w0, [x0]
    cbnz    w0, psh_feed_search
    cmp     w19, #10
    b.eq    psh_feed_enter
    cmp     w19, #13
    b.eq    psh_feed_enter
    cmp     w19, #9
    b.eq    psh_feed_tab
    cmp     w19, #3                 // Ctrl+C
    b.ne    2f
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    strb    wzr, [x0]
    adrp    x0, pish_line_len
    add     x0, x0, :lo12:pish_line_len
    str     wzr, [x0]
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    str     wzr, [x0]
    adrp    x0, psh_hist_nav
    add     x0, x0, :lo12:psh_hist_nav
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, pish_last_status
    add     x0, x0, :lo12:pish_last_status
    mov     w1, #130
    str     w1, [x0]
    mov     w0, #33
    b       99f
2:  cmp     w19, #4                 // Ctrl+D
    b.ne    3f
    adrp    x0, pish_line_len
    add     x0, x0, :lo12:pish_line_len
    ldr     w0, [x0]
    cbnz    w0, 21f
    adrp    x0, pish_want_exit
    add     x0, x0, :lo12:pish_want_exit
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #8
    b       99f
21: b       psh_feed_delete
3:  cmp     w19, #12                // Ctrl+L
    b.ne    4f
    adrp    x0, pish_clear_req
    add     x0, x0, :lo12:pish_clear_req
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #5
    b       99f
4:  cmp     w19, #1                 // Ctrl+A
    b.ne    5f
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    str     wzr, [x0]
    mov     w0, #1
    b       99f
5:  cmp     w19, #5                 // Ctrl+E
    b.ne    6f
    adrp    x0, pish_line_len
    add     x0, x0, :lo12:pish_line_len
    ldr     w0, [x0]
    adrp    x1, pish_cursor
    add     x1, x1, :lo12:pish_cursor
    str     w0, [x1]
    mov     w0, #1
    b       99f
6:  cmp     w19, #11                // Ctrl+K
    b.ne    7f
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    ldr     w0, [x0]
    adrp    x1, pish_line_len
    add     x1, x1, :lo12:pish_line_len
    ldr     w1, [x1]
    stp     x0, x1, [sp, #-16]!
    bl      psh_kill_save
    ldp     x0, x1, [sp], #16
    bl      psh_line_delete_range
    mov     w0, #1
    b       99f
7:  cmp     w19, #21                // Ctrl+U
    b.ne    8f
    mov     w0, #0
    adrp    x1, pish_cursor
    add     x1, x1, :lo12:pish_cursor
    ldr     w1, [x1]
    stp     x0, x1, [sp, #-16]!
    bl      psh_kill_save
    ldp     x0, x1, [sp], #16
    bl      psh_line_delete_range
    mov     w0, #1
    b       99f
8:  cmp     w19, #23                // Ctrl+W
    b.ne    9f
    bl      psh_word_back_pos
    mov     w20, w0
    mov     w0, w20
    adrp    x1, pish_cursor
    add     x1, x1, :lo12:pish_cursor
    ldr     w1, [x1]
    stp     x0, x1, [sp, #-16]!
    bl      psh_kill_save
    ldp     x0, x1, [sp], #16
    bl      psh_line_delete_range
    mov     w0, #1
    b       99f
9:  cmp     w19, #25                // Ctrl+Y
    b.ne    10f
    adrp    x0, psh_kill_buf
    add     x0, x0, :lo12:psh_kill_buf
    bl      psh_line_insert_str
    mov     w0, #1
    b       99f
10: cmp     w19, #2                 // Ctrl+B
    b.eq    psh_feed_left
    cmp     w19, #6                 // Ctrl+F
    b.eq    psh_feed_right
    cmp     w19, #16                // Ctrl+P
    b.eq    psh_feed_up
    cmp     w19, #14                // Ctrl+N
    b.eq    psh_feed_down
    cmp     w19, #18                // Ctrl+R
    b.ne    11f
    adrp    x0, psh_saved_line
    add     x0, x0, :lo12:psh_saved_line
    adrp    x1, pish_line
    add     x1, x1, :lo12:pish_line
    mov     w2, #512
    bl      psh_strcpy_lim
    adrp    x0, psh_search_query
    add     x0, x0, :lo12:psh_search_query
    strb    wzr, [x0]
    adrp    x0, psh_hist_count
    add     x0, x0, :lo12:psh_hist_count
    ldr     w0, [x0]
    sub     w0, w0, #1
    adrp    x1, psh_search_idx
    add     x1, x1, :lo12:psh_search_idx
    str     w0, [x1]
    adrp    x0, pish_searching
    add     x0, x0, :lo12:pish_searching
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #1
    b       99f
11: cmp     w19, #20                // Ctrl+T transpor
    b.ne    12f
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    ldr     w20, [x0]
    adrp    x0, pish_line_len
    add     x0, x0, :lo12:pish_line_len
    ldr     w21, [x0]
    cmp     w21, #2
    b.lt    111f
    cbz     w20, 111f
    cmp     w20, w21
    b.lt    112f
    sub     w20, w20, #1
112:sub     w0, w20, #1
    adrp    x1, pish_line
    add     x1, x1, :lo12:pish_line
    ldrb    w2, [x1, x0]
    ldrb    w3, [x1, x20]
    strb    w3, [x1, x0]
    strb    w2, [x1, x20]
    add     w20, w20, #1
    cmp     w20, w21
    b.le    113f
    mov     w20, w21
113:adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    str     w20, [x0]
111:mov     w0, #1
    b       99f
12: cmp     w19, #8
    b.eq    psh_feed_backspace
    cmp     w19, #127
    b.eq    psh_feed_backspace
    cmp     w19, #256
    b.eq    psh_feed_up
    cmp     w19, #257
    b.eq    psh_feed_down
    cmp     w19, #258
    b.eq    psh_feed_left
    cmp     w19, #259
    b.eq    psh_feed_right
    cmp     w19, #260
    b.ne    13f
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    str     wzr, [x0]
    mov     w0, #1
    b       99f
13: cmp     w19, #261
    b.ne    14f
    adrp    x0, pish_line_len
    add     x0, x0, :lo12:pish_line_len
    ldr     w0, [x0]
    adrp    x1, pish_cursor
    add     x1, x1, :lo12:pish_cursor
    str     w0, [x1]
    mov     w0, #1
    b       99f
14: cmp     w19, #262
    b.eq    psh_feed_delete
    cmp     w19, #263
    b.eq    psh_feed_up
    cmp     w19, #264
    b.eq    psh_feed_down
    cmp     w19, #270
    b.ne    15f
    bl      psh_word_back_pos
    adrp    x1, pish_cursor
    add     x1, x1, :lo12:pish_cursor
    str     w0, [x1]
    mov     w0, #1
    b       99f
15: cmp     w19, #271
    b.ne    16f
    bl      psh_word_fwd_pos
    adrp    x1, pish_cursor
    add     x1, x1, :lo12:pish_cursor
    str     w0, [x1]
    mov     w0, #1
    b       99f
16: cmp     w19, #300
    b.lt    17f
    sub     w0, w19, #300
    cmp     w0, #'b'
    b.ne    161f
    bl      psh_word_back_pos
    adrp    x1, pish_cursor
    add     x1, x1, :lo12:pish_cursor
    str     w0, [x1]
    mov     w0, #1
    b       99f
161:cmp     w0, #'f'
    b.ne    162f
    bl      psh_word_fwd_pos
    adrp    x1, pish_cursor
    add     x1, x1, :lo12:pish_cursor
    str     w0, [x1]
    mov     w0, #1
    b       99f
162:cmp     w0, #'d'
    b.ne    163f
    bl      psh_word_fwd_pos
    mov     w20, w0
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    ldr     w0, [x0]
    mov     w1, w20
    stp     x0, x1, [sp, #-16]!
    bl      psh_kill_save
    ldp     x0, x1, [sp], #16
    bl      psh_line_delete_range
    mov     w0, #1
    b       99f
163:cmp     w0, #'y'
    b.ne    164f
    adrp    x0, psh_kill_buf
    add     x0, x0, :lo12:psh_kill_buf
    bl      psh_line_insert_str
    mov     w0, #1
    b       99f
164:cmp     w0, #'.'
    b.ne    165f
    bl      psh_insert_last_arg
    mov     w0, #1
    b       99f
165:cmp     w0, #127
    b.ne    166f
    bl      psh_word_back_pos
    mov     w20, w0
    mov     w0, w20
    adrp    x1, pish_cursor
    add     x1, x1, :lo12:pish_cursor
    ldr     w1, [x1]
    stp     x0, x1, [sp, #-16]!
    bl      psh_kill_save
    ldp     x0, x1, [sp], #16
    bl      psh_line_delete_range
    mov     w0, #1
    b       99f
166:mov     w0, #0
    b       99f
17: cmp     w19, #32
    b.lt    18f
    mov     w0, w19
    bl      psh_line_insert
    mov     w0, #1
    b       99f
18: mov     w0, #0
psh_feed_done:
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_feed_enter:
    bl      psh_hist_expand
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    bl      psh_history_add
    adrp    x0, psh_hist_nav
    add     x0, x0, :lo12:psh_hist_nav
    mov     w1, #-1
    str     w1, [x0]
    mov     w0, #2
    b       psh_feed_done
psh_feed_backspace:
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    ldr     w20, [x0]
    cbz     w20, 1f
    sub     w0, w20, #1
    mov     w1, w20
    bl      psh_line_delete_range
1:  mov     w0, #1
    b       psh_feed_done
psh_feed_delete:
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    ldr     w20, [x0]
    adrp    x0, pish_line_len
    add     x0, x0, :lo12:pish_line_len
    ldr     w21, [x0]
    cmp     w20, w21
    b.ge    1f
    mov     w0, w20
    add     w1, w20, #1
    bl      psh_line_delete_range
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    str     w20, [x0]
1:  mov     w0, #1
    b       psh_feed_done
psh_feed_left:
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    ldr     w20, [x0]
    cbz     w20, 1f
    sub     w20, w20, #1
    str     w20, [x0]
1:  mov     w0, #1
    b       psh_feed_done
psh_feed_right:
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    ldr     w20, [x0]
    adrp    x0, pish_line_len
    add     x0, x0, :lo12:pish_line_len
    ldr     w21, [x0]
    cmp     w20, w21
    b.ge    1f
    add     w20, w20, #1
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    str     w20, [x0]
1:  mov     w0, #1
    b       psh_feed_done
psh_feed_up:
    adrp    x0, psh_hist_nav
    add     x0, x0, :lo12:psh_hist_nav
    ldr     w20, [x0]
    cmp     w20, #0
    b.ge    1f
    adrp    x0, psh_saved_line
    add     x0, x0, :lo12:psh_saved_line
    adrp    x1, pish_line
    add     x1, x1, :lo12:pish_line
    mov     w2, #512
    bl      psh_strcpy_lim
    adrp    x0, psh_hist_count
    add     x0, x0, :lo12:psh_hist_count
    ldr     w20, [x0]
1:  cbz     w20, 2f
    sub     w0, w20, #1
    bl      psh_hist_nav_to
2:  mov     w0, #1
    b       psh_feed_done
psh_feed_down:
    adrp    x0, psh_hist_nav
    add     x0, x0, :lo12:psh_hist_nav
    ldr     w20, [x0]
    cmp     w20, #0
    b.lt    2f
    add     w20, w20, #1
    adrp    x0, psh_hist_count
    add     x0, x0, :lo12:psh_hist_count
    ldr     w21, [x0]
    cmp     w20, w21
    b.lt    1f
    mov     w0, #-1
    bl      psh_hist_nav_to
    b       2f
1:  mov     w0, w20
    bl      psh_hist_nav_to
2:  mov     w0, #1
    b       psh_feed_done

psh_insert_last_arg:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, psh_hist_count
    add     x0, x0, :lo12:psh_hist_count
    ldr     w0, [x0]
    cbz     w0, 9f
    sub     w0, w0, #1
    mov     x1, #512
    mul     x0, x0, x1
    adrp    x1, psh_history
    add     x1, x1, :lo12:psh_history
    add     x19, x0, x1
    mov     x0, x19
    bl      psh_strlen
    mov     x20, x0
1:  cbz     x20, 2f
    sub     x20, x20, #1
    ldrb    w0, [x19, x20]
    cmp     w0, #' '
    b.ne    1b
    add     x20, x20, #1
2:  add     x0, x19, x20
    bl      psh_line_insert_str
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_feed_search:                    // w19=tecla
    cmp     w19, #3
    b.eq    90f
    cmp     w19, #7
    b.eq    90f
    cmp     w19, #10
    b.eq    91f
    cmp     w19, #13
    b.eq    91f
    cmp     w19, #18
    b.eq    92f
    cmp     w19, #127
    b.eq    93f
    cmp     w19, #8
    b.eq    93f
    cmp     w19, #32
    b.lt    94f
    adrp    x0, psh_search_query
    add     x0, x0, :lo12:psh_search_query
    bl      psh_strlen
    cmp     x0, #120
    b.ge    94f
    adrp    x1, psh_search_query
    add     x1, x1, :lo12:psh_search_query
    strb    w19, [x1, x0]
    add     x0, x0, #1
    strb    wzr, [x1, x0]
    adrp    x0, psh_hist_count
    add     x0, x0, :lo12:psh_hist_count
    ldr     w0, [x0]
    sub     w0, w0, #1
    adrp    x1, psh_search_idx
    add     x1, x1, :lo12:psh_search_idx
    str     w0, [x1]
    bl      psh_search_apply
    mov     w0, #1
    b       psh_feed_done
93: adrp    x0, psh_search_query
    add     x0, x0, :lo12:psh_search_query
    bl      psh_strlen
    cbz     x0, 94f
    sub     x0, x0, #1
    adrp    x1, psh_search_query
    add     x1, x1, :lo12:psh_search_query
    strb    wzr, [x1, x0]
    adrp    x0, psh_hist_count
    add     x0, x0, :lo12:psh_hist_count
    ldr     w0, [x0]
    sub     w0, w0, #1
    adrp    x1, psh_search_idx
    add     x1, x1, :lo12:psh_search_idx
    str     w0, [x1]
    bl      psh_search_apply
94: mov     w0, #1
    b       psh_feed_done
92: adrp    x0, psh_search_idx
    add     x0, x0, :lo12:psh_search_idx
    ldr     w0, [x0]
    sub     w0, w0, #1
    adrp    x1, psh_search_idx
    add     x1, x1, :lo12:psh_search_idx
    str     w0, [x1]
    bl      psh_search_apply
    mov     w0, #1
    b       psh_feed_done
91: adrp    x0, pish_searching
    add     x0, x0, :lo12:pish_searching
    str     wzr, [x0]
    mov     w0, #1
    b       psh_feed_done
90: adrp    x0, pish_searching
    add     x0, x0, :lo12:pish_searching
    str     wzr, [x0]
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    adrp    x1, psh_saved_line
    add     x1, x1, :lo12:psh_saved_line
    mov     w2, #512
    bl      psh_strcpy_lim
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    bl      psh_strlen
    adrp    x1, pish_line_len
    add     x1, x1, :lo12:pish_line_len
    str     w0, [x1]
    adrp    x1, pish_cursor
    add     x1, x1, :lo12:pish_cursor
    str     w0, [x1]
    mov     w0, #1
    b       psh_feed_done

psh_search_apply:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, psh_search_idx
    add     x0, x0, :lo12:psh_search_idx
    ldr     w19, [x0]
1:  cmp     w19, #0
    b.lt    9f
    mov     x0, #512
    mul     x0, x19, x0
    adrp    x1, psh_history
    add     x1, x1, :lo12:psh_history
    add     x20, x0, x1
    mov     x0, x20
    adrp    x1, psh_search_query
    add     x1, x1, :lo12:psh_search_query
    bl      psh_strstr
    cbnz    w0, 2f
    sub     w19, w19, #1
    b       1b
2:  adrp    x0, psh_search_idx
    add     x0, x0, :lo12:psh_search_idx
    str     w19, [x0]
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    mov     x1, x20
    mov     w2, #512
    bl      psh_strcpy_lim
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    bl      psh_strlen
    adrp    x1, pish_line_len
    add     x1, x1, :lo12:pish_line_len
    str     w0, [x1]
    adrp    x1, pish_cursor
    add     x1, x1, :lo12:pish_cursor
    str     w0, [x1]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- completação com Tab ----------
psh_cand_add:                       // x0=candidato
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    adrp    x0, psh_cand_count
    add     x0, x0, :lo12:psh_cand_count
    ldr     w20, [x0]
    cmp     w20, #64
    b.ge    9f
    // duplicado?
    mov     w21, #0
1:  cmp     w21, w20
    b.ge    2f
    adrp    x0, psh_cand_ptrs
    add     x0, x0, :lo12:psh_cand_ptrs
    ldr     x0, [x0, w21, uxtw #3]
    mov     x1, x19
    stp     x21, x20, [sp, #-16]!
    bl      psh_streq
    ldp     x21, x20, [sp], #16
    cbnz    w0, 9f
    add     w21, w21, #1
    b       1b
2:  adrp    x0, psh_cand_pool_pos
    add     x0, x0, :lo12:psh_cand_pool_pos
    ldr     w21, [x0]
    mov     x0, x19
    bl      psh_strlen
    add     x22, x21, x0
    add     x22, x22, #1
    mov     x9, #8192
    cmp     x22, x9
    b.ge    9f
    adrp    x0, psh_cand_pool
    add     x0, x0, :lo12:psh_cand_pool
    add     x0, x0, x21
    mov     x1, x19
    mov     w2, #512
    stp     x21, x22, [sp, #-16]!
    bl      psh_strcpy_lim
    ldp     x21, x22, [sp], #16
    adrp    x0, psh_cand_ptrs
    add     x0, x0, :lo12:psh_cand_ptrs
    adrp    x1, psh_cand_pool
    add     x1, x1, :lo12:psh_cand_pool
    add     x1, x1, x21
    str     x1, [x0, w20, uxtw #3]
    add     w20, w20, #1
    adrp    x0, psh_cand_count
    add     x0, x0, :lo12:psh_cand_count
    str     w20, [x0]
    adrp    x0, psh_cand_pool_pos
    add     x0, x0, :lo12:psh_cand_pool_pos
    str     w22, [x0]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_feed_tab:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    // palavra atual [inicio,cursor)
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    ldr     w19, [x0]
    mov     w20, w19
    adrp    x21, pish_line
    add     x21, x21, :lo12:pish_line
1:  cbz     w20, 2f
    sub     w0, w20, #1
    ldrb    w0, [x21, x0]
    cmp     w0, #' '
    b.eq    2f
    cmp     w0, #9
    b.eq    2f
    cmp     w0, #';'
    b.eq    2f
    cmp     w0, #'|'
    b.eq    2f
    cmp     w0, #'&'
    b.eq    2f
    cmp     w0, #'('
    b.eq    2f
    sub     w20, w20, #1
    b       1b
2:  // prefixo em psh_comp_prefix
    sub     x2, x19, x20
    cmp     x2, #500
    b.le    21f
    mov     x2, #500
21: adrp    x0, psh_comp_prefix
    add     x0, x0, :lo12:psh_comp_prefix
    add     x1, x21, x20
    stp     x2, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x2, x20, [sp], #16
    adrp    x0, psh_comp_prefix
    add     x0, x0, :lo12:psh_comp_prefix
    strb    wzr, [x0, x2]
    // contexto: primeira palavra?
    mov     w22, #0                 // 0=comando 1=caminho
    mov     x0, #0
22: cmp     x0, x20
    b.ge    23f
    ldrb    w1, [x21, x0]
    cmp     w1, #' '
    b.eq    221f
    cmp     w1, #9
    b.eq    221f
    cmp     w1, #';'
    b.eq    222f
    cmp     w1, #'|'
    b.eq    222f
    cmp     w1, #'&'
    b.eq    222f
    mov     w22, #1
    b       23f
221:add     x0, x0, #1
    b       22b
222:mov     w22, #0
    add     x0, x0, #1
    b       22b
23: // primeira palavra do comando atual p/ contexto especial
    adrp    x0, psh_comp_cmd
    add     x0, x0, :lo12:psh_comp_cmd
    strb    wzr, [x0]
    cbz     w22, 24f
    mov     x0, x21
    mov     x1, x20
    adrp    x2, psh_comp_cmd
    add     x2, x2, :lo12:psh_comp_cmd
    bl      psh_first_word
24: adrp    x0, psh_cand_count
    add     x0, x0, :lo12:psh_cand_count
    str     wzr, [x0]
    adrp    x0, psh_cand_pool_pos
    add     x0, x0, :lo12:psh_cand_pool_pos
    str     wzr, [x0]
    adrp    x0, psh_comp_prefix
    add     x0, x0, :lo12:psh_comp_prefix
    ldrb    w0, [x0]
    cmp     w0, #'$'
    b.eq    30f
    cmp     w0, #'%'
    b.eq    31f
    cbz     w22, 32f
    adrp    x0, psh_comp_cmd
    add     x0, x0, :lo12:psh_comp_cmd
    adrp    x1, psh_str_help_word
    add     x1, x1, :lo12:psh_str_help_word
    bl      psh_streq
    cbnz    w0, 33f
    adrp    x0, psh_comp_cmd
    add     x0, x0, :lo12:psh_comp_cmd
    adrp    x1, psh_str_open_word
    add     x1, x1, :lo12:psh_str_open_word
    bl      psh_streq
    cbnz    w0, 34f
    // caminhos (so pastas se cd/pushd)
    mov     w23, #0
    adrp    x0, psh_comp_cmd
    add     x0, x0, :lo12:psh_comp_cmd
    adrp    x1, psh_str_cd_word
    add     x1, x1, :lo12:psh_str_cd_word
    bl      psh_streq
    cbz     w0, 241f
    mov     w23, #1
241:adrp    x0, psh_comp_cmd
    add     x0, x0, :lo12:psh_comp_cmd
    adrp    x1, psh_str_pushd_word
    add     x1, x1, :lo12:psh_str_pushd_word
    bl      psh_streq
    cbz     w0, 242f
    mov     w23, #1
242:mov     w0, w23
    bl      psh_comp_paths
    b       40f
30: bl      psh_comp_vars
    b       40f
31: bl      psh_comp_jobs
    b       40f
32: bl      psh_comp_commands
    b       40f
33: bl      psh_comp_builtins
    b       40f
34: bl      psh_comp_apps
    mov     w0, #0
    bl      psh_comp_paths
40: adrp    x0, psh_cand_count
    add     x0, x0, :lo12:psh_cand_count
    ldr     w24, [x0]
    cbz     w24, 90f
    // prefixo comum
    adrp    x0, psh_cand_ptrs
    add     x0, x0, :lo12:psh_cand_ptrs
    ldr     x25, [x0]
    adrp    x0, psh_comp_common
    add     x0, x0, :lo12:psh_comp_common
    mov     x1, x25
    mov     w2, #512
    bl      psh_strcpy_lim
    mov     w26, #1
41: cmp     w26, w24
    b.ge    42f
    adrp    x0, psh_cand_ptrs
    add     x0, x0, :lo12:psh_cand_ptrs
    ldr     x25, [x0, w26, uxtw #3]
    mov     x0, #0
411:adrp    x1, psh_comp_common
    add     x1, x1, :lo12:psh_comp_common
    ldrb    w2, [x1, x0]
    cbz     w2, 412f
    ldrb    w3, [x25, x0]
    cmp     w2, w3
    b.ne    412f
    add     x0, x0, #1
    b       411b
412:adrp    x1, psh_comp_common
    add     x1, x1, :lo12:psh_comp_common
    strb    wzr, [x1, x0]
    add     w26, w26, #1
    b       41b
42: adrp    x0, psh_comp_common
    add     x0, x0, :lo12:psh_comp_common
    bl      psh_strlen
    mov     x25, x0
    adrp    x0, psh_comp_prefix
    add     x0, x0, :lo12:psh_comp_prefix
    bl      psh_strlen
    cmp     x25, x0
    b.le    43f
    // substituir palavra pelo prefixo comum
    mov     w0, w20
    mov     w1, w19
    bl      psh_line_delete_range
    adrp    x0, psh_comp_common
    add     x0, x0, :lo12:psh_comp_common
    bl      psh_line_insert_str
    cmp     w24, #1
    b.ne    44f
    bl      psh_comp_finish
44: mov     w0, #1
    b       99f
43: cmp     w24, #1
    b.ne    45f
    mov     w0, w20
    mov     w1, w19
    bl      psh_line_delete_range
    adrp    x0, psh_comp_common
    add     x0, x0, :lo12:psh_comp_common
    bl      psh_line_insert_str
    bl      psh_comp_finish
    mov     w0, #1
    b       99f
45: // sem progresso: segundo Tab lista
    adrp    x0, psh_tab_count
    add     x0, x0, :lo12:psh_tab_count
    ldr     w0, [x0]
    add     w0, w0, #1
    adrp    x1, psh_tab_count
    add     x1, x1, :lo12:psh_tab_count
    str     w0, [x1]
    cmp     w0, #2
    b.lt    46f
    bl      psh_comp_list_build
    mov     w0, #17
    b       99f
46: mov     w0, #1
    b       99f
90: mov     w0, #1
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

psh_comp_finish:                    // espaco se nao terminar /
    stp     x19, x30, [sp, #-16]!
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    ldr     w0, [x0]
    cbz     w0, 9f
    sub     w0, w0, #1
    adrp    x1, pish_line
    add     x1, x1, :lo12:pish_line
    ldrb    w0, [x1, x0]
    cmp     w0, #'/'
    b.eq    9f
    mov     w0, #' '
    bl      psh_line_insert
9:  ldp     x19, x30, [sp], #16
    ret

psh_comp_list_build:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, pish_complete_list
    add     x0, x0, :lo12:pish_complete_list
    strb    wzr, [x0]
    adrp    x0, psh_cand_count
    add     x0, x0, :lo12:psh_cand_count
    ldr     w19, [x0]
    mov     w20, #0
1:  cmp     w20, w19
    b.ge    9f
    cbz     w20, 2f
    adrp    x0, pish_complete_list
    add     x0, x0, :lo12:pish_complete_list
    adrp    x1, psh_str_two_spaces
    add     x1, x1, :lo12:psh_str_two_spaces
    mov     w2, #4096
    stp     x20, x19, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x20, x19, [sp], #16
2:  adrp    x0, pish_complete_list
    add     x0, x0, :lo12:pish_complete_list
    adrp    x1, psh_cand_ptrs
    add     x1, x1, :lo12:psh_cand_ptrs
    ldr     x1, [x1, w20, uxtw #3]
    mov     w2, #4096
    stp     x20, x19, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x20, x19, [sp], #16
    add     w20, w20, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_comp_builtins:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x19, psh_builtins
    add     x19, x19, :lo12:psh_builtins
1:  ldr     x20, [x19]
    cbz     x20, 9f
    mov     x0, x20
    adrp    x1, psh_comp_prefix
    add     x1, x1, :lo12:psh_comp_prefix
    bl      psh_startswith
    cbz     w0, 2f
    mov     x0, x20
    bl      psh_cand_add
2:  add     x19, x19, #24
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_comp_commands:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      psh_comp_builtins
    // palavras-chave
    adrp    x19, psh_keywords
    add     x19, x19, :lo12:psh_keywords
1:  ldr     x20, [x19]
    cbz     x20, 2f
    mov     x0, x20
    adrp    x1, psh_comp_prefix
    add     x1, x1, :lo12:psh_comp_prefix
    bl      psh_startswith
    cbz     w0, 11f
    mov     x0, x20
    bl      psh_cand_add
11: add     x19, x19, #8
    b       1b
2:  // aliases
    mov     w19, #0
21: cmp     w19, #16
    b.ge    3f
    mov     x0, #288
    mul     x0, x19, x0
    adrp    x1, psh_aliases
    add     x1, x1, :lo12:psh_aliases
    add     x20, x0, x1
    ldrb    w0, [x20]
    cbz     w0, 29f
    mov     x0, x20
    adrp    x1, psh_comp_prefix
    add     x1, x1, :lo12:psh_comp_prefix
    stp     x19, x20, [sp, #-16]!
    bl      psh_startswith
    ldp     x19, x20, [sp], #16
    cbz     w0, 29f
    mov     x0, x20
    stp     x19, x20, [sp, #-16]!
    bl      psh_cand_add
    ldp     x19, x20, [sp], #16
29: add     w19, w19, #1
    b       21b
3:  // funcoes
    mov     w19, #0
31: cmp     w19, #8
    b.ge    4f
    mov     x0, #1056
    mul     x0, x19, x0
    adrp    x1, psh_funcs
    add     x1, x1, :lo12:psh_funcs
    add     x20, x0, x1
    ldrb    w0, [x20]
    cbz     w0, 39f
    mov     x0, x20
    adrp    x1, psh_comp_prefix
    add     x1, x1, :lo12:psh_comp_prefix
    stp     x19, x20, [sp, #-16]!
    bl      psh_startswith
    ldp     x19, x20, [sp], #16
    cbz     w0, 39f
    mov     x0, x20
    stp     x19, x20, [sp, #-16]!
    bl      psh_cand_add
    ldp     x19, x20, [sp], #16
39: add     w19, w19, #1
    b       31b
4:  bl      psh_comp_apps
    // scripts .pish no cwd
    mov     w0, #0
    bl      psh_comp_paths
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_comp_apps:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x19, psh_app_names
    add     x19, x19, :lo12:psh_app_names
1:  ldr     x20, [x19]
    cbz     x20, 9f
    mov     x0, x20
    adrp    x1, psh_comp_prefix
    add     x1, x1, :lo12:psh_comp_prefix
    bl      psh_startswith
    cbz     w0, 2f
    mov     x0, x20
    bl      psh_cand_add
2:  add     x19, x19, #16
    b       1b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

psh_comp_vars:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, #0
1:  cmp     w19, #40
    b.ge    9f
    mov     x0, #208
    mul     x0, x19, x0
    adrp    x1, psh_vars
    add     x1, x1, :lo12:psh_vars
    add     x20, x0, x1
    ldrb    w0, [x20]
    cbz     w0, 19f
    adrp    x0, psh_comp_tmp
    add     x0, x0, :lo12:psh_comp_tmp
    mov     w1, #'$'
    strb    w1, [x0]
    strb    wzr, [x0, #1]
    adrp    x0, psh_comp_tmp
    add     x0, x0, :lo12:psh_comp_tmp
    mov     x1, x20
    mov     w2, #64
    stp     x19, x20, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x19, x20, [sp], #16
    adrp    x0, psh_comp_tmp
    add     x0, x0, :lo12:psh_comp_tmp
    adrp    x1, psh_comp_prefix
    add     x1, x1, :lo12:psh_comp_prefix
    stp     x19, x20, [sp, #-16]!
    bl      psh_startswith
    ldp     x19, x20, [sp], #16
    cbz     w0, 19f
    adrp    x0, psh_comp_tmp
    add     x0, x0, :lo12:psh_comp_tmp
    stp     x19, x20, [sp, #-16]!
    bl      psh_cand_add
    ldp     x19, x20, [sp], #16
19: add     w19, w19, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_comp_jobs:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, #0
1:  cmp     w19, #8
    b.ge    9f
    mov     x0, #640
    mul     x0, x19, x0
    adrp    x1, psh_jobs
    add     x1, x1, :lo12:psh_jobs
    add     x20, x0, x1
    ldr     w0, [x20, #512]
    cbz     w0, 19f
    adrp    x0, psh_comp_tmp
    add     x0, x0, :lo12:psh_comp_tmp
    mov     w1, #'%'
    strb    w1, [x0]
    ldr     w1, [x20, #516]
    add     w1, w1, #'0'
    strb    w1, [x0, #1]
    strb    wzr, [x0, #2]
    adrp    x0, psh_comp_tmp
    add     x0, x0, :lo12:psh_comp_tmp
    adrp    x1, psh_comp_prefix
    add     x1, x1, :lo12:psh_comp_prefix
    stp     x19, x20, [sp, #-16]!
    bl      psh_startswith
    ldp     x19, x20, [sp], #16
    cbz     w0, 19f
    adrp    x0, psh_comp_tmp
    add     x0, x0, :lo12:psh_comp_tmp
    stp     x19, x20, [sp, #-16]!
    bl      psh_cand_add
    ldp     x19, x20, [sp], #16
19: add     w19, w19, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// psh_comp_paths: w0=so_pastas
psh_comp_paths:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    // separar dir/base do prefixo
    adrp    x20, psh_comp_prefix
    add     x20, x20, :lo12:psh_comp_prefix
    mov     x0, x20
    bl      psh_strlen
    mov     x21, x0
    mov     x22, #-1
1:  cbz     x21, 2f
    sub     x21, x21, #1
    ldrb    w0, [x20, x21]
    cmp     w0, #'/'
    b.ne    1b
    mov     x22, x21
2:  mov     x9, #0
2:  cmp     x22, x9
    b.lt    3f
    // dir = prefixo[..x22] (com / final no candidato)
    adrp    x0, psh_comp_dir
    add     x0, x0, :lo12:psh_comp_dir
    mov     x1, x20
    add     x2, x22, #1
    cmp     x2, #500
    b.le    21f
    mov     x2, #500
21: stp     x22, x20, [sp, #-16]!
    bl      psh_memcpy
    ldp     x22, x20, [sp], #16
    add     x0, x22, #1
    adrp    x1, psh_comp_dir
    add     x1, x1, :lo12:psh_comp_dir
    strb    wzr, [x1, x0]
    adrp    x0, psh_comp_base
    add     x0, x0, :lo12:psh_comp_base
    add     x1, x20, x22
    add     x1, x1, #1
    mov     w2, #256
    bl      psh_strcpy_lim
    b       4f
3:  adrp    x0, psh_comp_dir
    add     x0, x0, :lo12:psh_comp_dir
    strb    wzr, [x0]
    adrp    x0, psh_comp_base
    add     x0, x0, :lo12:psh_comp_base
    mov     x1, x20
    mov     w2, #256
    bl      psh_strcpy_lim
4:  // listar pasta (dir ou cwd)
    adrp    x0, psh_comp_dir
    add     x0, x0, :lo12:psh_comp_dir
    ldrb    w0, [x0]
    cbz     w0, 41f
    adrp    x0, psh_comp_dir
    add     x0, x0, :lo12:psh_comp_dir
    b       42f
41: adrp    x0, psh_str_dot
    add     x0, x0, :lo12:psh_str_dot
42: adrp    x1, psh_path_buf
    add     x1, x1, :lo12:psh_path_buf
    mov     w2, #PISH_PATH_MAX
    mov     x1, x0
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    bl      psh_resolve_into
    adrp    x0, psh_path_buf
    add     x0, x0, :lo12:psh_path_buf
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    mov     w2, #128
    bl      fs_list_path
    cmp     w0, #0
    b.lt    9f
    mov     w23, w0
    mov     w24, #0
5:  cmp     w24, w23
    b.ge    9f
    mov     x0, #288
    mul     x0, x24, x0
    adrp    x1, psh_dirent_buf
    add     x1, x1, :lo12:psh_dirent_buf
    add     x25, x0, x1
    mov     x0, x25
    adrp    x1, psh_comp_base
    add     x1, x1, :lo12:psh_comp_base
    stp     x24, x23, [sp, #-16]!
    bl      psh_startswith
    ldp     x24, x23, [sp], #16
    cbz     w0, 59f
    cbz     w19, 51f
    ldr     w0, [x25, #268]
    cmp     w0, #1
    b.ne    59f
51: adrp    x0, psh_comp_tmp
    add     x0, x0, :lo12:psh_comp_tmp
    adrp    x1, psh_comp_dir
    add     x1, x1, :lo12:psh_comp_dir
    mov     w2, #512
    stp     x24, x23, [sp, #-16]!
    bl      psh_strcpy_lim
    ldp     x24, x23, [sp], #16
    adrp    x0, psh_comp_tmp
    add     x0, x0, :lo12:psh_comp_tmp
    mov     x1, x25
    mov     w2, #512
    stp     x24, x23, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x24, x23, [sp], #16
    ldr     w0, [x25, #268]
    cmp     w0, #1
    b.ne    52f
    adrp    x0, psh_comp_tmp
    add     x0, x0, :lo12:psh_comp_tmp
    adrp    x1, psh_str_slash
    add     x1, x1, :lo12:psh_str_slash
    mov     w2, #512
    stp     x24, x23, [sp, #-16]!
    bl      psh_strcat_lim
    ldp     x24, x23, [sp], #16
52: adrp    x0, psh_comp_tmp
    add     x0, x0, :lo12:psh_comp_tmp
    stp     x24, x23, [sp, #-16]!
    bl      psh_cand_add
    ldp     x24, x23, [sp], #16
59: add     w24, w24, #1
    b       5b
9:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ---------- REPL serie ----------
pish_repl:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    bl      pish_init
    adrp    x0, psh_interactive
    add     x0, x0, :lo12:psh_interactive
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, psh_str_banner
    add     x0, x0, :lo12:psh_str_banner
    bl      psh_print
1:  bl      pish_jobs_poll
    adrp    x0, pish_want_exit
    add     x0, x0, :lo12:pish_want_exit
    ldr     w0, [x0]
    cbnz    w0, 8f
    bl      psh_repl_draw
2:  bl      psh_poll_key
    cmp     w0, #0
    b.ge    3f
    bl      net_poll
    bl      usb_hotplug_poll
    bl      sched_yield
    b       2b
3:  cmp     w0, #27
    b.ne    4f
    bl      psh_repl_escape
    // w0 = codigo especial ou -1 ignorar
    cmp     w0, #0
    b.lt    2b
4:  bl      pish_feed_key
    mov     w19, w0
    tst     w19, #4
    b.eq    41f
    adrp    x0, psh_ansi_clear
    add     x0, x0, :lo12:psh_ansi_clear
    bl      psh_print
    adrp    x0, pish_clear_req
    add     x0, x0, :lo12:pish_clear_req
    str     wzr, [x0]
41: tst     w19, #16
    b.eq    42f
    bl      psh_nl
    adrp    x0, pish_complete_list
    add     x0, x0, :lo12:pish_complete_list
    bl      psh_print
    bl      psh_nl
42: tst     w19, #32
    b.eq    43f
    adrp    x0, psh_str_ctrl_c
    add     x0, x0, :lo12:psh_str_ctrl_c
    bl      psh_print
    b       1b
43: tst     w19, #8
    b.eq    44f
    bl      psh_nl
    b       8f
44: tst     w19, #2
    b.eq    45f
    bl      psh_nl
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    bl      pish_exec_line
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    strb    wzr, [x0]
    adrp    x0, pish_line_len
    add     x0, x0, :lo12:pish_line_len
    str     wzr, [x0]
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    str     wzr, [x0]
    b       1b
45: tst     w19, #1
    b.eq    2b
    bl      psh_repl_draw
    b       2b
8:  adrp    x0, pish_exit_code
    add     x0, x0, :lo12:pish_exit_code
    ldr     w0, [x0]
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

psh_repl_draw:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, psh_ansi_cr_clear
    add     x0, x0, :lo12:psh_ansi_cr_clear
    bl      psh_print
    sub     sp, sp, #512
    mov     x0, sp
    mov     w1, #512
    bl      pish_prompt
    adrp    x0, psh_ansi_prompt
    add     x0, x0, :lo12:psh_ansi_prompt
    bl      psh_print
    mov     x0, sp
    bl      psh_print
    adrp    x0, psh_ansi_reset
    add     x0, x0, :lo12:psh_ansi_reset
    bl      psh_print
    add     sp, sp, #512
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    bl      psh_print
    // reposicionar cursor
    adrp    x0, pish_line_len
    add     x0, x0, :lo12:pish_line_len
    ldr     w19, [x0]
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    ldr     w20, [x0]
    sub     w19, w19, w20
    cbz     w19, 9f
    adrp    x0, psh_ansi_esc_bracket
    add     x0, x0, :lo12:psh_ansi_esc_bracket
    bl      psh_print
    mov     w0, w19
    bl      psh_print_dec
    mov     w0, #'D'
    bl      pish_putc
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// le sequencia apos ESC -> w0 codigo feed ou -1
psh_repl_escape:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      psh_repl_key_wait
    cmp     w0, #'['
    b.eq    1f
    cmp     w0, #'O'
    b.eq    2f
    cmp     w0, #0
    b.lt    9f
    add     w0, w0, #300
    b       99f
2:  bl      psh_repl_key_wait
    cmp     w0, #'H'
    b.ne    21f
    mov     w0, #260
    b       99f
21: cmp     w0, #'F'
    b.ne    9f
    mov     w0, #261
    b       99f
1:  bl      psh_repl_key_wait
    mov     w19, w0
    cmp     w19, #'A'
    b.ne    11f
    mov     w0, #256
    b       99f
11: cmp     w19, #'B'
    b.ne    12f
    mov     w0, #257
    b       99f
12: cmp     w19, #'C'
    b.ne    13f
    mov     w0, #259
    b       99f
13: cmp     w19, #'D'
    b.ne    14f
    mov     w0, #258
    b       99f
14: cmp     w19, #'H'
    b.ne    15f
    mov     w0, #260
    b       99f
15: cmp     w19, #'F'
    b.ne    16f
    mov     w0, #261
    b       99f
16: // numerico: ler ate ~
    mov     w20, #0
    mov     w21, #0                 // modificador
161:mov     w0, w19
    bl      psh_is_digit
    cbz     w0, 17f
    sub     w19, w19, #'0'
    mov     w0, #10
    mul     w20, w20, w0
    add     w20, w20, w19
    bl      psh_repl_key_wait
    mov     w19, w0
    cmp     w19, #';'
    b.ne    161b
    bl      psh_repl_key_wait
    sub     w21, w0, #'0'
    bl      psh_repl_key_wait
    mov     w19, w0
    b       161b
17: cmp     w19, #'~'
    b.eq    18f
    cmp     w19, #'A'
    b.eq    171f
    cmp     w19, #'B'
    b.eq    172f
    cmp     w19, #'C'
    b.eq    173f
    cmp     w19, #'D'
    b.eq    174f
    b       9f
171:mov     w0, #256
    b       99f
172:mov     w0, #257
    b       99f
173:cmp     w21, #5
    b.eq    175f
    mov     w0, #259
    b       99f
175:mov     w0, #271
    b       99f
174:cmp     w21, #5
    b.eq    176f
    mov     w0, #258
    b       99f
176:mov     w0, #270
    b       99f
18: cmp     w20, #3
    b.ne    181f
    mov     w0, #262
    b       99f
181:cmp     w20, #1
    b.eq    182f
    cmp     w20, #7
    b.ne    183f
182:mov     w0, #260
    b       99f
183:cmp     w20, #4
    b.eq    184f
    cmp     w20, #8
    b.ne    185f
184:mov     w0, #261
    b       99f
185:cmp     w20, #5
    b.ne    186f
    mov     w0, #263
    b       99f
186:cmp     w20, #6
    b.ne    9f
    mov     w0, #264
    b       99f
9:  mov     w0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_repl_key_wait:
    stp     x19, x30, [sp, #-16]!
    mov     w19, #0
1:  bl      psh_poll_key
    cmp     w0, #0
    b.ge    9f
    add     w19, w19, #1
    movz    x9, #34464
    movk    x9, #1, lsl #16
    cmp     x19, x9
    b.lt    1b
    mov     w0, #-1
9:  ldp     x19, x30, [sp], #16
    ret

// ---------- dados: textos, tabelas e buffers ----------

// ---------- zip / unzip ----------
// Sobre zip.S (codec+contentor provados contra zlib/zipfile
// em tools/test_zip.py): zip_create/zip_count/zip_entry_info/
// zip_extract/zip_name_safe. Limites honestos: arquivo ZIP e
// dados totais ate 1 MiB (buffers zip_in/out/tmp_buf), ate 128
// entradas, pasta ate 64 filhos por nivel e 8 niveis com -r,
// metodos store/deflate, sem ZIP64/encriptado/multi-disco.
// zip recria o arquivo (nao atualiza no sitio). unzip sem -o
// salta existentes (sem prompt, p/ pipes) e devolve 1; nomes
// inseguros (../, absolutos, \\, X:) sao recusados sempre e o
// destino final tem de ficar sob a pasta de destino. Entrada
// symlink extrai como arquivo comum (PiOSFS nao tem ligacoes),
// nunca como ligacao.

// psh_zip_err_text: w0=codigo zip.S -> imprime em stderr
psh_zip_err_text:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    adrp    x0, psh_zstr_err_pre
    add     x0, x0, :lo12:psh_zstr_err_pre
    bl      psh_eprint
    cmp     w19, #-2
    b.eq    2f
    cmp     w19, #-5
    b.eq    5f
    cmp     w19, #-6
    b.eq    6f
    cmp     w19, #-7
    b.eq    7f
    cmp     w19, #-8
    b.eq    8f
    adrp    x0, psh_zstr_err_fmt
    add     x0, x0, :lo12:psh_zstr_err_fmt
    b       9f
2:  adrp    x0, psh_zstr_err_big
    add     x0, x0, :lo12:psh_zstr_err_big
    b       9f
5:  adrp    x0, psh_zstr_err_name
    add     x0, x0, :lo12:psh_zstr_err_name
    b       9f
6:  adrp    x0, psh_zstr_err_sup
    add     x0, x0, :lo12:psh_zstr_err_sup
    b       9f
7:  adrp    x0, psh_zstr_err_crc
    add     x0, x0, :lo12:psh_zstr_err_crc
    b       9f
8:  adrp    x0, psh_zstr_err_lim
    add     x0, x0, :lo12:psh_zstr_err_lim
9:  bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    ldp     x19, x30, [sp], #16
    ret

// psh_zip_rel_of: x0=resolvido x1=out(512) -> nome no ZIP
// Sob o cwd: relativo ao cwd. Fora: caminho sem '/' inicial.
psh_zip_rel_of:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    adrp    x0, pish_cwd
    add     x0, x0, :lo12:pish_cwd
    bl      psh_strlen
    mov     x21, x0                 // len cwd
    cmp     x21, #1
    b.le    5f                      // cwd="/": sem prefixo
    mov     x0, x19
    adrp    x1, pish_cwd
    add     x1, x1, :lo12:pish_cwd
    mov     x2, x21
    bl      psh_startswith_n
    cbz     w0, 5f
    ldrb    w0, [x19, x21]
    cmp     w0, #'/'
    b.ne    5f
    add     x1, x19, x21
    add     x1, x1, #1
    b       6f
5:  add     x1, x19, #1             // saltar '/' inicial
    ldrb    w0, [x19]
    cmp     w0, #'/'
    b.eq    6f
    mov     x1, x19
6:  mov     x0, x20
    mov     w2, #512
    bl      psh_strcpy_lim
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// psh_zip_add_entry: x0=nome x1=len x2=dados x3=dlen w4=metodo
// -> w0=0/1. Copia o nome p/ a piscina de nomes.
psh_zip_add_entry:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     w23, w4
    adrp    x0, psh_zip_count
    add     x0, x0, :lo12:psh_zip_count
    ldr     x24, [x0]
    cmp     x24, #128
    b.ge    90f
    adrp    x0, psh_zip_name_used
    add     x0, x0, :lo12:psh_zip_name_used
    ldr     x1, [x0]
    add     x2, x1, x20
    add     x2, x2, #1
    cmp     x2, #32768
    b.hi    90f
    str     x2, [x0]
    adrp    x0, psh_zip_names
    add     x0, x0, :lo12:psh_zip_names
    add     x0, x0, x1              // destino nome
    mov     x1, x19
    mov     x2, x20
    stp     x0, x24, [sp, #-16]!
    bl      psh_memcpy
    ldp     x0, x24, [sp], #16
    strb    wzr, [x0, x20]
    adrp    x1, psh_zip_entries
    add     x1, x1, :lo12:psh_zip_entries
    mov     x2, #40
    madd    x1, x24, x2, x1
    str     x0, [x1]
    str     x20, [x1, #8]
    str     x21, [x1, #16]
    str     x22, [x1, #24]
    str     w23, [x1, #32]
    str     wzr, [x1, #36]
    adrp    x0, psh_zip_count
    add     x0, x0, :lo12:psh_zip_count
    add     x24, x24, #1
    str     x24, [x0]
    mov     w0, #0
    b       99f
90: adrp    x0, psh_zstr_too_many
    add     x0, x0, :lo12:psh_zstr_too_many
    bl      psh_eprint
    mov     w0, #1
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_zip_walk_add: x0=caminho resolvido w1=nivel -> w0=0/1
// Frame: [sp,#0..512) caminho, [sp,#512..800) stat,
// [sp,#800..1312) filho/rel.
psh_zip_walk_add:
    sub     sp, sp, #1440
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w1                 // nivel
    add     x20, sp, #96            // caminho local
    mov     x1, x0
    mov     x0, x20
    mov     w2, #512
    bl      psh_strcpy_lim
    mov     x0, x20
    add     x1, sp, #608
    bl      fs_stat_path
    cbnz    w0, 90f
    ldr     w0, [sp, #608 + 268]
    cmp     w0, #1
    b.eq    20f
    // ---- arquivo ----
    mov     x0, x20
    adrp    x1, psh_zip_archive
    add     x1, x1, :lo12:psh_zip_archive
    bl      psh_streq
    cbnz    w0, 8f                  // o proprio arquivo: saltar
    ldr     x21, [sp, #608 + 256]   // tamanho
    mov     x0, #1048576
    cmp     x21, x0
    b.hi    91f
    adrp    x0, psh_zip_data_used
    add     x0, x0, :lo12:psh_zip_data_used
    ldr     x22, [x0]
    add     x1, x22, x21
    mov     x2, #1048576
    cmp     x1, x2
    b.hi    91f
    adrp    x23, zip_tmp_buf
    add     x23, x23, :lo12:zip_tmp_buf
    add     x23, x23, x22           // destino dados
    mov     x0, x20
    mov     x1, x23
    mov     w2, w21
    bl      fs_read_path
    cmp     x0, x21
    b.ne    90f
    adrp    x0, psh_zip_data_used
    add     x0, x0, :lo12:psh_zip_data_used
    add     x22, x22, x21
    str     x22, [x0]
    mov     x0, x20
    add     x1, sp, #896
    bl      psh_zip_rel_of
    add     x0, sp, #896
    bl      psh_strlen
    mov     x1, x0
    add     x0, sp, #896
    mov     x2, x23
    mov     x3, x21
    adrp    x4, psh_zip_flags
    add     x4, x4, :lo12:psh_zip_flags
    ldr     w4, [x4]
    tst     w4, #4
    mov     w4, #8
    b.eq    11f
    mov     w4, #0
11: bl      psh_zip_add_entry
    cbnz    w0, 92f
    adrp    x0, psh_zip_flags
    add     x0, x0, :lo12:psh_zip_flags
    ldr     w0, [x0]
    tst     w0, #2
    b.ne    8f
    adrp    x0, psh_zstr_adding
    add     x0, x0, :lo12:psh_zstr_adding
    bl      psh_print
    add     x0, sp, #896
    bl      psh_print
    bl      psh_nl
8:  mov     w0, #0
    b       99f
    // ---- pasta ----
20: mov     x0, x20
    add     x1, sp, #896
    bl      psh_zip_rel_of
    add     x0, sp, #896
    bl      psh_strlen
    cbz     x0, 21f                 // a propria raiz/cwd
    add     x1, sp, #896
    add     x1, x1, x0
    mov     w2, #'/'
    strb    w2, [x1]
    strb    wzr, [x1, #1]
    add     x1, x0, #1
    add     x0, sp, #896
    adrp    x2, zip_tmp_buf
    add     x2, x2, :lo12:zip_tmp_buf
    mov     x3, #0
    mov     w4, #0
    bl      psh_zip_add_entry
    cbnz    w0, 92f
    adrp    x0, psh_zip_flags
    add     x0, x0, :lo12:psh_zip_flags
    ldr     w0, [x0]
    tst     w0, #2
    b.ne    21f
    adrp    x0, psh_zstr_adding
    add     x0, x0, :lo12:psh_zstr_adding
    bl      psh_print
    add     x0, sp, #896
    bl      psh_print
    bl      psh_nl
21: adrp    x0, psh_zip_flags
    add     x0, x0, :lo12:psh_zip_flags
    ldr     w0, [x0]
    tst     w0, #1
    b.ne    22f
    // sem -r: so a entrada da pasta, com aviso
    adrp    x0, psh_zstr_dir_warn1
    add     x0, x0, :lo12:psh_zstr_dir_warn1
    bl      psh_eprint
    mov     x0, x20
    bl      psh_eprint
    adrp    x0, psh_zstr_dir_warn2
    add     x0, x0, :lo12:psh_zstr_dir_warn2
    bl      psh_eprint
    mov     w0, #0
    b       99f
22: cmp     w19, #8
    b.ge    93f
    mov     x0, x20
    mov     x1, #18432              // 64*288
    mul     x1, x19, x1
    adrp    x23, psh_zip_walk
    add     x23, x23, :lo12:psh_zip_walk
    add     x23, x23, x1            // dirents deste nivel
    mov     x1, x23
    mov     w2, #64
    bl      fs_list_path
    cmp     w0, #0
    b.lt    90f
    mov     w21, w0                 // n filhos
    mov     w22, #0                 // i
    mov     w24, #0                 // erro acumulado
23: cmp     w22, w21
    b.ge    24f
    mov     x0, #288
    mul     x0, x22, x0
    add     x25, x23, x0            // dirent
    ldrb    w0, [x25]
    cmp     w0, #'.'
    b.ne    231f
    ldrb    w0, [x25, #1]
    cbz     w0, 239f
    cmp     w0, #'.'
    b.ne    231f
    ldrb    w0, [x25, #2]
    cbz     w0, 239f
231:add     x0, sp, #896
    mov     x1, x20
    mov     w2, #512
    bl      psh_strcpy_lim
    add     x0, sp, #896
    bl      psh_strlen
    cmp     x0, #1
    b.le    232f
    add     x0, sp, #896
    adrp    x1, psh_str_slash
    add     x1, x1, :lo12:psh_str_slash
    mov     w2, #512
    bl      psh_strcat_lim
232:add     x0, sp, #896
    mov     x1, x25
    mov     w2, #512
    bl      psh_strcat_lim
    add     x0, sp, #896
    add     w1, w19, #1
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    bl      psh_zip_walk_add
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    cbz     w0, 239f
    mov     w24, #1
239:add     w22, w22, #1
    b       23b
24: mov     w0, w24
    b       99f
90: adrp    x0, psh_zstr_zip_colon
    add     x0, x0, :lo12:psh_zstr_zip_colon
    bl      psh_eprint
    mov     x0, x20
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    bl      psh_fs_err_text
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    mov     w0, #1
    b       99f
91: adrp    x0, psh_zstr_too_big1
    add     x0, x0, :lo12:psh_zstr_too_big1
    bl      psh_eprint
    mov     x0, x20
    bl      psh_eprint
    adrp    x0, psh_zstr_too_big2
    add     x0, x0, :lo12:psh_zstr_too_big2
    bl      psh_eprint
    mov     w0, #1
    b       99f
92: mov     w0, #1
    b       99f
93: adrp    x0, psh_zstr_too_deep
    add     x0, x0, :lo12:psh_zstr_too_deep
    bl      psh_eprint
    mov     w0, #1
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1440
    ret

// psh_zip_load: x0=caminho arg -> x0=len ou -1 (zip_in_buf)
// Resolve p/ psh_zip_path.
psh_zip_load:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    adrp    x0, psh_zip_path
    add     x0, x0, :lo12:psh_zip_path
    mov     x1, x19
    mov     w2, #512
    bl      psh_resolve_into
    sub     sp, sp, #288
    adrp    x0, psh_zip_path
    add     x0, x0, :lo12:psh_zip_path
    mov     x1, sp
    bl      fs_stat_path
    cbnz    w0, 90f
    ldr     w0, [sp, #268]
    cmp     w0, #1
    b.eq    91f
    ldr     x21, [sp, #256]
    mov     x0, #1048576
    cmp     x21, x0
    b.hi    92f
    adrp    x0, psh_zip_path
    add     x0, x0, :lo12:psh_zip_path
    adrp    x1, zip_in_buf
    add     x1, x1, :lo12:zip_in_buf
    mov     w2, w21
    bl      fs_read_path
    cmp     x0, x21
    b.ne    90f
    add     sp, sp, #288
    mov     x0, x21
    b       99f
90: add     sp, sp, #288
    adrp    x0, psh_zstr_zip_colon
    add     x0, x0, :lo12:psh_zstr_zip_colon
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    bl      psh_fs_err_text
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    mov     x0, #-1
    b       99f
91: add     sp, sp, #288
    adrp    x0, psh_zstr_is_dir1
    add     x0, x0, :lo12:psh_zstr_is_dir1
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_zstr_is_dir2
    add     x0, x0, :lo12:psh_zstr_is_dir2
    bl      psh_eprint
    mov     x0, #-1
    b       99f
92: add     sp, sp, #288
    adrp    x0, psh_zstr_too_big1
    add     x0, x0, :lo12:psh_zstr_too_big1
    bl      psh_eprint
    mov     x0, x19
    bl      psh_eprint
    adrp    x0, psh_zstr_too_big2
    add     x0, x0, :lo12:psh_zstr_too_big2
    bl      psh_eprint
    mov     x0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// psh_zip_list: x0=len do arquivo em zip_in_buf -> w0=0/1
psh_zip_list:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    adrp    x0, zip_in_buf
    add     x0, x0, :lo12:zip_in_buf
    mov     x1, x19
    bl      zip_count
    cmp     x0, #0
    b.lt    90f
    mov     x20, x0                 // count
    adrp    x0, psh_zstr_list_head
    add     x0, x0, :lo12:psh_zstr_list_head
    bl      psh_print
    mov     x21, #0                 // i
    mov     x22, #0                 // total uncomp
    mov     x23, #0                 // total comp
1:  cmp     x21, x20
    b.ge    8f
    adrp    x0, zip_in_buf
    add     x0, x0, :lo12:zip_in_buf
    mov     x1, x19
    mov     x2, x21
    adrp    x3, psh_zip_info
    add     x3, x3, :lo12:psh_zip_info
    bl      zip_entry_info
    cbnz    w0, 90f
    adrp    x24, psh_zip_info
    add     x24, x24, :lo12:psh_zip_info
    ldr     x0, [x24, #40]
    add     x22, x22, x0
    bl      psh_print_u64
    mov     w0, #9
    bl      pish_putc
    ldr     x0, [x24, #32]
    add     x23, x23, x0
    bl      psh_print_u64
    mov     w0, #9
    bl      pish_putc
    ldr     w0, [x24, #16]
    cmp     w0, #8
    b.eq    2f
    cmp     w0, #0
    b.eq    3f
    adrp    x0, psh_zstr_m_other
    add     x0, x0, :lo12:psh_zstr_m_other
    b       4f
2:  adrp    x0, psh_zstr_m_deflate
    add     x0, x0, :lo12:psh_zstr_m_deflate
    b       4f
3:  adrp    x0, psh_zstr_m_store
    add     x0, x0, :lo12:psh_zstr_m_store
4:  bl      psh_print
    mov     w0, #9
    bl      pish_putc
    ldr     x0, [x24]
    ldr     x1, [x24, #8]
    bl      psh_printn
    bl      psh_nl
    add     x21, x21, #1
    b       1b
8:  adrp    x0, psh_zstr_list_tot1
    add     x0, x0, :lo12:psh_zstr_list_tot1
    bl      psh_print
    mov     x0, x20
    bl      psh_print_u64
    adrp    x0, psh_zstr_list_tot2
    add     x0, x0, :lo12:psh_zstr_list_tot2
    bl      psh_print
    mov     x0, x22
    bl      psh_print_u64
    adrp    x0, psh_zstr_list_tot3
    add     x0, x0, :lo12:psh_zstr_list_tot3
    bl      psh_print
    mov     x0, x23
    bl      psh_print_u64
    adrp    x0, psh_zstr_list_tot4
    add     x0, x0, :lo12:psh_zstr_list_tot4
    bl      psh_print
    mov     w0, #0
    b       99f
90: mov     w0, w0
    bl      psh_zip_err_text
    mov     w0, #1
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

psh_b_zip:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0                 // argc
    mov     x20, x1                 // argv
    mov     w21, #1                 // i
    mov     w22, #0                 // flags r=1 q=2 store=4 list=8
    mov     x23, #0                 // arquivo
    mov     w24, #0                 // indice 1o caminho
1:  cmp     w21, w19
    b.ge    5f
    ldr     x25, [x20, w21, uxtw #3]
    ldrb    w0, [x25]
    cmp     w0, #'-'
    b.ne    3f
    ldrb    w0, [x25, #1]
    cbz     w0, 3f
    add     x25, x25, #1
2:  ldrb    w0, [x25]
    cbz     w0, 21f
    cmp     w0, #'r'
    b.eq    211f
    cmp     w0, #'q'
    b.eq    212f
    cmp     w0, #'l'
    b.eq    213f
    cmp     w0, #'0'
    b.eq    214f
    cmp     w0, #'9'
    b.eq    215f
    b       90f
211: orr     w22, w22, #1
    b       218f
212: orr     w22, w22, #2
    b       218f
213: orr     w22, w22, #8
    b       218f
214: orr     w22, w22, #4
    b       218f
215: bic     w22, w22, #4
218: add     x25, x25, #1
    b       2b
21: add     w21, w21, #1
    b       1b
3:  cbnz    x23, 4f
    mov     x23, x25
    add     w21, w21, #1
    b       1b
4:  mov     w24, w21               // caminhos comecam aqui
    b       5f
5:  cbz     x23, 90f
    tst     w22, #8
    b.eq    6f
    mov     x0, x23
    bl      psh_zip_load
    cmp     x0, #0
    b.lt    91f
    bl      psh_zip_list
    b       99f
6:  cbz     w24, 90f                // sem caminhos
    adrp    x0, psh_zip_flags
    add     x0, x0, :lo12:psh_zip_flags
    str     w22, [x0]
    adrp    x0, psh_zip_count
    add     x0, x0, :lo12:psh_zip_count
    str     xzr, [x0]
    adrp    x0, psh_zip_data_used
    add     x0, x0, :lo12:psh_zip_data_used
    str     xzr, [x0]
    adrp    x0, psh_zip_name_used
    add     x0, x0, :lo12:psh_zip_name_used
    str     xzr, [x0]
    adrp    x0, psh_zip_archive
    add     x0, x0, :lo12:psh_zip_archive
    mov     x1, x23
    mov     w2, #512
    bl      psh_resolve_into
    mov     w21, w24
    mov     w25, #0                 // erro
7:  cmp     w21, w19
    b.ge    8f
    ldr     x0, [x20, w21, uxtw #3]
    adrp    x1, psh_zip_child
    add     x1, x1, :lo12:psh_zip_child
    mov     x1, x0
    adrp    x0, psh_zip_child
    add     x0, x0, :lo12:psh_zip_child
    mov     w2, #512
    bl      psh_resolve_into
    adrp    x0, psh_zip_child
    add     x0, x0, :lo12:psh_zip_child
    mov     w1, #0
    stp     x21, x25, [sp, #-16]!
    bl      psh_zip_walk_add
    ldp     x21, x25, [sp], #16
    cbz     w0, 71f
    mov     w25, #1
71: add     w21, w21, #1
    b       7b
8:  cbnz    w25, 91f
    adrp    x0, psh_zip_count
    add     x0, x0, :lo12:psh_zip_count
    ldr     x26, [x0]
    cbz     x26, 92f
    adrp    x0, psh_zip_entries
    add     x0, x0, :lo12:psh_zip_entries
    mov     x1, x26
    adrp    x2, zip_out_buf
    add     x2, x2, :lo12:zip_out_buf
    mov     x3, #1048576
    bl      zip_create
    cmp     x0, #0
    b.lt    93f
    mov     x25, x0                 // tamanho arquivo
    adrp    x0, psh_zip_archive
    add     x0, x0, :lo12:psh_zip_archive
    adrp    x1, zip_out_buf
    add     x1, x1, :lo12:zip_out_buf
    mov     w2, w25
    bl      fs_write_path
    cbnz    w0, 94f
    tst     w22, #2
    b.ne    95f
    adrp    x0, psh_zstr_created1
    add     x0, x0, :lo12:psh_zstr_created1
    bl      psh_print
    mov     x0, x23
    bl      psh_print
    adrp    x0, psh_zstr_created2
    add     x0, x0, :lo12:psh_zstr_created2
    bl      psh_print
    mov     x0, x26
    bl      psh_print_u64
    adrp    x0, psh_zstr_created3
    add     x0, x0, :lo12:psh_zstr_created3
    bl      psh_print
    mov     x0, x25
    bl      psh_print_u64
    adrp    x0, psh_zstr_created4
    add     x0, x0, :lo12:psh_zstr_created4
    bl      psh_print
95: mov     w0, #0
    b       99f
90: adrp    x0, psh_zstr_zip_usage
    add     x0, x0, :lo12:psh_zstr_zip_usage
    bl      psh_usage_err
    b       99f
91: mov     w0, #1
    b       99f
92: adrp    x0, psh_zstr_nothing
    add     x0, x0, :lo12:psh_zstr_nothing
    bl      psh_eprint
    mov     w0, #1
    b       99f
93: bl      psh_zip_err_text
    mov     w0, #1
    b       99f
94: adrp    x0, psh_zstr_write_err1
    add     x0, x0, :lo12:psh_zstr_write_err1
    bl      psh_eprint
    mov     x0, x23
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    bl      psh_fs_err_text
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    mov     w0, #1
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

psh_b_unzip:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     x20, x1
    mov     w21, #1
    mov     w22, #0                 // l=1 o=2 q=4 t=8
    mov     x23, #0                 // arquivo
    mov     x24, #0                 // pasta destino arg
    mov     w25, #0                 // indice 1o padrao
1:  cmp     w21, w19
    b.ge    5f
    ldr     x26, [x20, w21, uxtw #3]
    ldrb    w0, [x26]
    cmp     w0, #'-'
    b.ne    3f
    ldrb    w0, [x26, #1]
    cbz     w0, 3f
    cmp     w0, #'d'
    b.ne    2f
    ldrb    w0, [x26, #2]
    cbnz    w0, 90f
    add     w21, w21, #1
    cmp     w21, w19
    b.ge    90f
    ldr     x24, [x20, w21, uxtw #3]
    add     w21, w21, #1
    b       1b
2:  add     x26, x26, #1
21: ldrb    w0, [x26]
    cbz     w0, 22f
    cmp     w0, #'l'
    b.eq    213f
    cmp     w0, #'o'
    b.eq    262f
    cmp     w0, #'q'
    b.eq    212f
    cmp     w0, #'t'
    b.eq    264f
    b       90f
213: orr     w22, w22, #1
    b       218f
262: orr     w22, w22, #2
    b       218f
212: orr     w22, w22, #4
    b       218f
264: orr     w22, w22, #8
218: add     x26, x26, #1
    b       21b
22: add     w21, w21, #1
    b       1b
3:  cbnz    x23, 4f
    mov     x23, x26
    add     w21, w21, #1
    b       1b
4:  mov     w25, w21
    b       5f
5:  cbz     x23, 90f
    mov     x0, x23
    bl      psh_zip_load
    cmp     x0, #0
    b.lt    91f
    mov     x26, x0                 // len arquivo
    tst     w22, #1
    b.eq    6f
    mov     x0, x26
    bl      psh_zip_list
    b       99f
6:  // destino resolvido
    adrp    x0, psh_zip_dest
    add     x0, x0, :lo12:psh_zip_dest
    cbz     x24, 61f
    mov     x1, x24
    b       62f
61: adrp    x1, psh_str_dot
    add     x1, x1, :lo12:psh_str_dot
62: mov     w2, #512
    bl      psh_resolve_into
    adrp    x0, psh_zip_dest
    add     x0, x0, :lo12:psh_zip_dest
    bl      psh_mkdir_p
    cbnz    w0, 91f
    adrp    x0, zip_in_buf
    add     x0, x0, :lo12:zip_in_buf
    mov     x1, x26
    bl      zip_count
    cmp     x0, #0
    b.lt    93f
    mov     x27, x0                 // count
    mov     x21, #0                 // i
    mov     w28, #0                 // erro acumulado
7:  cmp     x21, x27
    b.ge    8f
    adrp    x0, zip_in_buf
    add     x0, x0, :lo12:zip_in_buf
    mov     x1, x26
    mov     x2, x21
    adrp    x3, psh_zip_info
    add     x3, x3, :lo12:psh_zip_info
    bl      zip_entry_info
    cbnz    w0, 93f
    adrp    x0, psh_zip_info
    add     x0, x0, :lo12:psh_zip_info
    ldr     x1, [x0, #8]
    cmp     x1, #511
    b.hi    74f
    ldr     x1, [x0]
    adrp    x0, psh_zip_name
    add     x0, x0, :lo12:psh_zip_name
    adrp    x2, psh_zip_info
    add     x2, x2, :lo12:psh_zip_info
    ldr     x2, [x2, #8]
    stp     x21, x26, [sp, #-16]!
    bl      psh_memcpy
    ldp     x21, x26, [sp], #16
    adrp    x0, psh_zip_info
    add     x0, x0, :lo12:psh_zip_info
    ldr     x1, [x0, #8]
    adrp    x0, psh_zip_name
    add     x0, x0, :lo12:psh_zip_name
    strb    wzr, [x0, x1]
    // filtro de padroes
    cbz     w25, 71f
    mov     w9, w25
    mov     w10, #0
70: cmp     w9, w19
    b.ge    701f
    ldr     x0, [x20, w9, uxtw #3]
    adrp    x1, psh_zip_name
    add     x1, x1, :lo12:psh_zip_name
    stp     x9, x10, [sp, #-16]!
    stp     x21, x26, [sp, #-16]!
    bl      psh_glob_match
    ldp     x21, x26, [sp], #16
    ldp     x9, x10, [sp], #16
    cbz     w0, 702f
    mov     w10, #1
702:add     w9, w9, #1
    b       70b
701:cbz     w10, 79f
71: // nome seguro?
    adrp    x0, psh_zip_info
    add     x0, x0, :lo12:psh_zip_info
    ldr     x1, [x0, #8]
    adrp    x0, psh_zip_name
    add     x0, x0, :lo12:psh_zip_name
    bl      zip_name_safe
    cbz     w0, 74f
    tst     w22, #8
    b.ne    75f                     // -t testar
    // destino = dest + "/" + nome, resolvido
    adrp    x0, psh_zip_child
    add     x0, x0, :lo12:psh_zip_child
    adrp    x1, psh_zip_dest
    add     x1, x1, :lo12:psh_zip_dest
    mov     w2, #512
    bl      psh_strcpy_lim
    adrp    x0, psh_zip_child
    add     x0, x0, :lo12:psh_zip_child
    bl      psh_strlen
    cmp     x0, #1
    b.le    711f
    adrp    x0, psh_zip_child
    add     x0, x0, :lo12:psh_zip_child
    adrp    x1, psh_str_slash
    add     x1, x1, :lo12:psh_str_slash
    mov     w2, #512
    bl      psh_strcat_lim
711:adrp    x0, psh_zip_child
    add     x0, x0, :lo12:psh_zip_child
    adrp    x1, psh_zip_name
    add     x1, x1, :lo12:psh_zip_name
    mov     w2, #512
    bl      psh_strcat_lim
    // resolver (normaliza) p/ psh_zip_path e confirmar prefixo
    adrp    x0, psh_zip_path
    add     x0, x0, :lo12:psh_zip_path
    adrp    x1, psh_zip_child
    add     x1, x1, :lo12:psh_zip_child
    mov     w2, #512
    bl      psh_resolve_into
    adrp    x0, psh_zip_dest
    add     x0, x0, :lo12:psh_zip_dest
    bl      psh_strlen
    mov     x9, x0
    cmp     x9, #1
    b.le    712f
    adrp    x0, psh_zip_path
    add     x0, x0, :lo12:psh_zip_path
    adrp    x1, psh_zip_dest
    add     x1, x1, :lo12:psh_zip_dest
    mov     x2, x9
    bl      psh_startswith_n
    cbz     w0, 74f
    adrp    x0, psh_zip_path
    add     x0, x0, :lo12:psh_zip_path
    ldrb    w0, [x0, x9]
    cmp     w0, #'/'
    b.ne    74f
712:// pasta?
    adrp    x0, psh_zip_name
    add     x0, x0, :lo12:psh_zip_name
    bl      psh_strlen
    cbz     x0, 74f
    adrp    x1, psh_zip_name
    add     x1, x1, :lo12:psh_zip_name
    sub     x0, x0, #1
    ldrb    w0, [x1, x0]
    cmp     w0, #'/'
    b.eq    73f
    // arquivo: existe sem -o?
    tst     w22, #2
    b.ne    72f
    adrp    x0, psh_zip_path
    add     x0, x0, :lo12:psh_zip_path
    bl      psh_exists
    cbnz    w0, 76f
72: // pastas pai
    adrp    x0, psh_zip_child
    add     x0, x0, :lo12:psh_zip_child
    adrp    x1, psh_zip_path
    add     x1, x1, :lo12:psh_zip_path
    mov     w2, #512
    bl      psh_strcpy_lim
    adrp    x0, psh_zip_child
    add     x0, x0, :lo12:psh_zip_child
    bl      psh_strlen
    mov     x9, x0
721:sub     x9, x9, #1
    cmp     x9, #0
    b.le    722f
    adrp    x0, psh_zip_child
    add     x0, x0, :lo12:psh_zip_child
    ldrb    w0, [x0, x9]
    cmp     w0, #'/'
    b.ne    721b
    adrp    x0, psh_zip_child
    add     x0, x0, :lo12:psh_zip_child
    strb    wzr, [x0, x9]
    bl      psh_mkdir_p
722:// extrair p/ buffer e gravar
    adrp    x0, psh_zip_info
    add     x0, x0, :lo12:psh_zip_info
    ldr     x0, [x0, #40]
    mov     x1, #1048576
    cmp     x0, x1
    b.hi    77f
    adrp    x0, zip_in_buf
    add     x0, x0, :lo12:zip_in_buf
    mov     x1, x26
    mov     x2, x21
    adrp    x3, zip_out_buf
    add     x3, x3, :lo12:zip_out_buf
    mov     x4, #1048576
    bl      zip_extract
    cmp     x0, #0
    b.ge    782f
    str     w0, [sp, #88]
    b       781f
782:
    mov     x9, x0
    adrp    x0, psh_zip_path
    add     x0, x0, :lo12:psh_zip_path
    adrp    x1, zip_out_buf
    add     x1, x1, :lo12:zip_out_buf
    mov     w2, w9
    bl      fs_write_path
    cbnz    w0, 78f
    tst     w22, #4
    b.ne    79f
    adrp    x0, psh_zstr_extracting
    add     x0, x0, :lo12:psh_zstr_extracting
    bl      psh_print
    adrp    x0, psh_zip_name
    add     x0, x0, :lo12:psh_zip_name
    bl      psh_print
    bl      psh_nl
    b       79f
73: adrp    x0, psh_zip_path
    add     x0, x0, :lo12:psh_zip_path
    bl      psh_mkdir_p
    cbnz    w0, 78f
    tst     w22, #4
    b.ne    79f
    adrp    x0, psh_zstr_creating
    add     x0, x0, :lo12:psh_zstr_creating
    bl      psh_print
    adrp    x0, psh_zip_name
    add     x0, x0, :lo12:psh_zip_name
    bl      psh_print
    bl      psh_nl
    b       79f
74: adrp    x0, psh_zstr_unsafe1
    add     x0, x0, :lo12:psh_zstr_unsafe1
    bl      psh_eprint
    adrp    x0, psh_zip_name
    add     x0, x0, :lo12:psh_zip_name
    bl      psh_eprint
    adrp    x0, psh_zstr_unsafe2
    add     x0, x0, :lo12:psh_zstr_unsafe2
    bl      psh_eprint
    mov     w28, #1
    b       79f
75: // -t: extrair p/ buffer (valida CRC/tamanhos)
    adrp    x0, psh_zip_info
    add     x0, x0, :lo12:psh_zip_info
    ldr     x0, [x0, #40]
    mov     x1, #1048576
    cmp     x0, x1
    b.hi    77f
    adrp    x0, zip_in_buf
    add     x0, x0, :lo12:zip_in_buf
    mov     x1, x26
    mov     x2, x21
    adrp    x3, zip_out_buf
    add     x3, x3, :lo12:zip_out_buf
    mov     x4, #1048576
    bl      zip_extract
    cmp     x0, #0
    b.ge    782f
    str     w0, [sp, #88]
    b       781f
782:
    tst     w22, #4
    b.ne    79f
    adrp    x0, psh_zstr_testing
    add     x0, x0, :lo12:psh_zstr_testing
    bl      psh_print
    adrp    x0, psh_zip_name
    add     x0, x0, :lo12:psh_zip_name
    bl      psh_print
    adrp    x0, psh_zstr_ok
    add     x0, x0, :lo12:psh_zstr_ok
    bl      psh_print
    b       79f
76: adrp    x0, psh_zstr_exists1
    add     x0, x0, :lo12:psh_zstr_exists1
    bl      psh_eprint
    adrp    x0, psh_zip_name
    add     x0, x0, :lo12:psh_zip_name
    bl      psh_eprint
    adrp    x0, psh_zstr_exists2
    add     x0, x0, :lo12:psh_zstr_exists2
    bl      psh_eprint
    mov     w28, #1
    b       79f
77: adrp    x0, psh_zstr_too_big1
    add     x0, x0, :lo12:psh_zstr_too_big1
    bl      psh_eprint
    adrp    x0, psh_zip_name
    add     x0, x0, :lo12:psh_zip_name
    bl      psh_eprint
    adrp    x0, psh_zstr_too_big2
    add     x0, x0, :lo12:psh_zstr_too_big2
    bl      psh_eprint
    mov     w28, #1
    b       79f
78: adrp    x0, psh_zstr_zip_colon
    add     x0, x0, :lo12:psh_zstr_zip_colon
    bl      psh_eprint
    adrp    x0, psh_zip_name
    add     x0, x0, :lo12:psh_zip_name
    bl      psh_eprint
    mov     w0, #'\n'
    bl      pish_eputc
    mov     w28, #1
    b       79f
781:adrp    x0, psh_zstr_zip_colon
    add     x0, x0, :lo12:psh_zstr_zip_colon
    bl      psh_eprint
    adrp    x0, psh_zip_name
    add     x0, x0, :lo12:psh_zip_name
    bl      psh_eprint
    adrp    x0, psh_str_colon_sp
    add     x0, x0, :lo12:psh_str_colon_sp
    bl      psh_eprint
    ldr     w0, [sp, #88]
    bl      psh_zip_err_text
    mov     w28, #1
79: add     x21, x21, #1
    b       7b
8:  mov     w0, w28
    b       99f
90: adrp    x0, psh_zstr_unzip_usage
    add     x0, x0, :lo12:psh_zstr_unzip_usage
    bl      psh_usage_err
    b       99f
91: mov     w0, #1
    b       99f
93: bl      psh_zip_err_text
    mov     w0, #1
99: ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret


    .section .rodata
psh_ansi_bs: .asciz "\x08 \x08"
psh_ansi_clear: .asciz "\x1b[2J\x1b[H"
psh_ansi_cr_clear: .asciz "\x0d\x1b[K"
psh_ansi_dir: .asciz "\x1b[1;34m"
psh_ansi_esc_bracket: .asciz "\x1b["
psh_ansi_pia: .asciz "\x1b[1;35m"
psh_ansi_pish: .asciz "\x1b[1;32m"
psh_ansi_prompt: .asciz "\x1b[1;32m"
psh_ansi_reset: .asciz "\x1b[0m"
psh_kw_case: .asciz "case"
psh_kw_close: .asciz "fi done esac"
psh_kw_cmdpos: .asciz "then do else elif"
psh_kw_do: .asciz "do"
psh_kw_done: .asciz "done"
psh_kw_elif_else_fi: .asciz "elif|else|fi"
psh_kw_esac: .asciz "esac"
psh_kw_fi: .asciz "fi"
psh_kw_for: .asciz "for"
psh_kw_function: .asciz "function"
psh_kw_if: .asciz "if"
psh_kw_if_sp: .asciz "if "
psh_kw_in: .asciz "in"
psh_kw_open: .asciz "if for while until case"
psh_kw_then: .asciz "then"
psh_kw_time: .asciz "time"
psh_kw_until: .asciz "until"
psh_kw_while: .asciz "while"
psh_str_HOME: .asciz "HOME"
psh_str_HOSTNAME: .asciz "HOSTNAME"
psh_str_LANG: .asciz "LANG"
psh_str_LOGNAME: .asciz "LOGNAME"
psh_str_NO_COLOR: .asciz "NO_COLOR"
psh_str_OLDPWD: .asciz "OLDPWD"
psh_str_PATH: .asciz "PATH"
psh_str_PISH_VERSION: .asciz "PISH_VERSION"
psh_str_PS1: .asciz "PS1"
psh_str_PWD: .asciz "PWD"
psh_str_PiOS: .asciz "PiOS"
psh_str_REPLY: .asciz "REPLY"
psh_str_SHELL: .asciz "SHELL"
psh_str_USER: .asciz "USER"
psh_str_aarch64: .asciz "aarch64"
psh_str_alias_colon: .asciz "pish: alias: "
psh_str_alias_word: .asciz "alias "
psh_str_am: .asciz "AM"
psh_str_amp_nl: .asciz " &\n"
psh_str_andand: .asciz "&&"
psh_str_app_closed: .asciz "fechado"
psh_str_app_open: .asciz "aberto"
psh_str_app_word: .asciz "aplicativo"
psh_str_append_big: .asciz "pish: arquivo grande demais para acrescentar (limite 32 KiB)\n"
psh_str_arith_err: .asciz "pish: erro de aritmética\n"
psh_str_arrow: .asciz " -> "
psh_str_at: .asciz "@"
psh_str_at_pios: .asciz "@PiOS:"
psh_str_bang: .asciz "!"
psh_str_banner: .asciz "pish — shell do PiOS (digite \"help\" para ajuda)\n"
psh_str_basename_usage: .asciz "uso: basename caminho [sufixo]"
psh_str_bg_no_job: .asciz "pish: bg: nenhum trabalho parado\n"
psh_str_bg_note: .asciz "]+ "
psh_str_cat_colon: .asciz "pish: cat: "
psh_str_cd_colon: .asciz "pish: cd: "
psh_str_cd_oldpwd: .asciz "pish: cd: OLDPWD não definido\n"
psh_str_cd_usage: .asciz "uso: cd [pasta|-]"
psh_str_cd_word: .asciz "cd"
psh_str_chmod_note: .asciz "pish: chmod: modo é gravado no PiOSFS, mas não imposto\n"
psh_str_chown_note: .asciz "pish: chown: dono é gravado no PiOSFS mas ainda não é imposto\n"
psh_str_cmd_not_found: .asciz ": comando não encontrado\n"
psh_str_colon_nl: .asciz ":\n"
psh_str_colon_sp: .asciz ": "
psh_str_command_usage: .asciz "uso: command [-v] comando..."
psh_str_cp_bad_opt: .asciz "pish: cp/mv: opção inválida (use -r -v)\n"
psh_str_cp_colon: .asciz "pish: cp/mv: "
psh_str_cp_not_dir: .asciz "pish: cp/mv: destino não é uma pasta\n"
psh_str_cp_omit_dir: .asciz ": é uma pasta (use cp -r)\n"
psh_str_cp_usage: .asciz "uso: cp [-r] fonte... destino"
psh_str_ctrl_c: .asciz "^C\n"
psh_str_cut_usage: .asciz "uso: cut -d DELIM -f CAMPOS | cut -c POSIÇÕES"
psh_str_dash: .asciz "-"
psh_str_dash_W: .asciz "-W"
psh_str_dash_a: .asciz "-a"
psh_str_dash_c: .asciz "-c"
psh_str_dash_d: .asciz "-d"
psh_str_dash_dash: .asciz "--"
psh_str_dash_eq: .asciz "-eq"
psh_str_dash_f: .asciz "-f"
psh_str_dash_flags: .asciz "-"
psh_str_dash_ge: .asciz "-ge"
psh_str_dash_gt: .asciz "-gt"
psh_str_dash_h: .asciz "-h"
psh_str_dash_l: .asciz "-l"
psh_str_dash_le: .asciz "-le"
psh_str_dash_lt: .asciz "-lt"
psh_str_dash_m: .asciz "-m"
psh_str_dash_n: .asciz "-n"
psh_str_dash_name: .asciz "-name"
psh_str_dash_ne: .asciz "-ne"
psh_str_dash_o: .asciz "-o"
psh_str_dash_p: .asciz "-p"
psh_str_dash_r: .asciz "-r"
psh_str_dash_type: .asciz "-type"
psh_str_dash_v: .asciz "-v"
psh_str_date_default: .asciz "%a %b %e %H:%M:%S %Y"
psh_str_date_no_clock: .asciz "pish: date: relógio ainda não acertado (sem NTP)\n"
psh_str_date_usage: .asciz "uso: date [+formato]"
psh_str_days: .asciz " dias, "
psh_str_df_entries: .asciz "Entradas: "
psh_str_df_fail: .asciz "pish: df: sistema de arquivos indisponível\n"
psh_str_df_fs: .asciz "PiOSFS\t"
psh_str_df_head: .asciz "Sistema\t1K-blocos\tUsado\tLivre\tUso%\tMontado em\n"
psh_str_df_mount: .asciz "/"
psh_str_dir_not_empty: .asciz ": pasta não está vazia\n"
psh_str_dir_word: .asciz "pasta"
psh_str_dirname_usage: .asciz "uso: dirname caminho"
psh_str_dirstack_empty: .asciz "pish: popd: pilha de pastas vazia\n"
psh_str_dirstack_full: .asciz "pish: pushd: pilha de pastas cheia\n"
psh_str_disown_no_job: .asciz "pish: disown: nenhum trabalho\n"
psh_str_dollar_sp: .asciz "$ "
psh_str_dot: .asciz "."
psh_str_echo_word: .asciz "echo"
psh_str_empty: .asciz ""
psh_str_eq: .asciz "="
psh_str_eq_quote: .asciz "='"
psh_str_eqeq: .asciz "=="
psh_str_eth0: .asciz "eth0"
psh_str_exec_note: .asciz "pish: exec: sem processos separados para substituir\n"
psh_str_fg_no_job: .asciz "pish: fg: nenhum trabalho\n"
psh_str_file_word: .asciz "arquivo"
psh_str_find_usage: .asciz "uso: find [pasta] [-name padrão] [-type f|d]"
psh_str_free_blocks: .asciz "Blocos do heap: "
psh_str_free_errors: .asciz "  erros: "
psh_str_free_head: .asciz "\tTotal\tUsado\tLivre\tMaior livre (KiB)\n"
psh_str_free_heap: .asciz "Heap:\t"
psh_str_func_full: .asciz "pish: tabela de funções cheia (máx. 8)\n"
psh_str_func_parens: .asciz "()"
psh_str_getopts_note: .asciz "pish: getopts: não suportado; analise $1... manualmente\n"
psh_str_grep_bad_opt: .asciz "pish: grep: opção inválida (use -i -n -v -c -q -F -r)\n"
psh_str_grep_colon: .asciz "pish: grep: "
psh_str_grep_usage: .asciz "uso: grep [-inv cqFr] padrão [arquivo...]"
psh_str_gt: .asciz ">"
psh_str_guard: .asciz "guard"
psh_str_head_colon: .asciz "pish: head/tail: "
psh_str_head_usage: .asciz "uso: head/tail [-n N] [arquivo]"
psh_str_help_none1: .asciz "pish: help: nenhum tópico para \""
psh_str_help_none2: .asciz "\"\n"
psh_str_help_word: .asciz "help"
psh_str_heredoc: .asciz "pish: heredoc << não é suportado; use <<< \"texto\" ou um arquivo\n"
psh_str_id_role: .asciz ") papel="
psh_str_id_uid: .asciz "uid="
psh_str_if_dns: .asciz "  DNS "
psh_str_if_eth: .asciz "eth0: "
psh_str_if_gw: .asciz "  gateway "
psh_str_if_inet: .asciz "  inet "
psh_str_if_link: .asciz "  ligação: "
psh_str_if_mac: .asciz "MAC "
psh_str_if_mask: .asciz "  máscara "
psh_str_if_mbps: .asciz " Mb/s"
psh_str_if_none: .asciz "nenhuma interface ativa\n"
psh_str_if_ready: .asciz "  rede pronta: "
psh_str_if_rx: .asciz "  RX pacotes: "
psh_str_if_speed: .asciz "  velocidade: "
psh_str_if_tx: .asciz "  TX pacotes: "
psh_str_if_wlan: .asciz "wlan0: "
psh_str_is_dir: .asciz ": é uma pasta\n"
psh_str_job_created: .asciz ""
psh_str_job_done: .asciz "concluído"
psh_str_job_done2: .asciz "Concluído"
psh_str_job_exit: .asciz "Saiu "
psh_str_job_free: .asciz "livre"
psh_str_job_plus: .asciz "+"
psh_str_job_queued: .asciz "na fila"
psh_str_job_running: .asciz "executando"
psh_str_job_stopped: .asciz "parado"
psh_str_job_stopped_note: .asciz "[parado] use fg para retomar ou bg para fundo\n"
psh_str_jobs_full: .asciz "pish: tabela de trabalhos cheia (máx. 8)\n"
psh_str_kill_app_stop: .asciz "pish: kill: aplicativo não pode ser parado, só fechado\n"
psh_str_kill_bad_sig: .asciz "pish: kill: sinal inválido\n"
psh_str_kill_colon: .asciz "pish: kill: "
psh_str_kill_kernel: .asciz "pish: kill: tarefas do núcleo não podem ser mortas\n"
psh_str_kill_list: .asciz "1 HUP  2 INT  3 QUIT  9 KILL  10 USR1  12 USR2  15 TERM  18 CONT  19 STOP\n"
psh_str_kill_no_proc: .asciz ": processo não encontrado\n"
psh_str_kill_self: .asciz "pish: kill: recusando matar a própria pish (use exit)\n"
psh_str_kill_usage: .asciz "uso: kill [-sinal] %trabalho|pid..."
psh_str_lang_val: .asciz "pt_BR.UTF-8"
psh_str_lbracket: .asciz "["
psh_str_ln_note: .asciz "pish: ln: PiOSFS não tem ligações simbólicas nem rígidas\n"
psh_str_local_outside: .asciz "pish: local: só dentro de função\n"
psh_str_loop_limit: .asciz "pish: limite de iterações do ciclo atingido\n"
psh_str_ls_bad_opt: .asciz "pish: ls: opção inválida (use -l -a -1 -h -R)\n"
psh_str_ls_colon: .asciz "pish: ls: "
psh_str_ls_no_mtime: .asciz "pish: ls: PiOSFS não guarda datas; ordem alfabética\n"
psh_str_lt: .asciz "<"
psh_str_mkdir_colon: .asciz "pish: mkdir: "
psh_str_mkdir_usage: .asciz "uso: mkdir [-p] pasta..."
psh_str_ms_nl: .asciz " ms\n"
psh_str_ne: .asciz "!="
psh_str_no: .asciz "não"
psh_str_no_such: .asciz ": não existe\n"
psh_str_not_dir: .asciz ": não é uma pasta\n"
psh_str_not_found_nl: .asciz ": não encontrado\n"
psh_str_off: .asciz "desligado"
psh_str_on: .asciz "ligado"
psh_str_open_colon: .asciz "pish: open: "
psh_str_open_dir_note: .asciz "Gerenciador de arquivos aberto.\n"
psh_str_open_fail: .asciz ": não foi possível abrir\n"
psh_str_open_file_note1: .asciz "Editor aberto; abertura direta de \""
psh_str_open_file_note2: .asciz "\" ainda não está ligada — abra pelo Gerenciador.\n"
psh_str_open_not_found: .asciz ": aplicativo ou arquivo não encontrado\n"
psh_str_open_usage: .asciz "uso: open aplicativo|arquivo..."
psh_str_open_word: .asciz "open"
psh_str_oror: .asciz "||"
psh_str_param_err: .asciz "pish: parâmetro obrigatório não definido\n"
psh_str_parens_sp: .asciz "() "
psh_str_path_val: .asciz "/Sistema:/Usuário"
psh_str_pct_pct: .asciz "%%"
psh_str_pia_ext: .asciz ".pia"
psh_str_ping_colon: .asciz "pish: ping: "
psh_str_ping_head1: .asciz "PING "
psh_str_ping_head2: .asciz " ("
psh_str_ping_head3: .asciz ") 64 bytes de dados\n"
psh_str_ping_loss: .asciz "% de perda\n"
psh_str_ping_reply1: .asciz "64 bytes de "
psh_str_ping_reply2: .asciz ": icmp_seq="
psh_str_ping_reply3: .asciz " tempo="
psh_str_ping_resolve_fail: .asciz ": não foi possível resolver o nome\n"
psh_str_ping_rtt: .asciz "tempo médio = "
psh_str_ping_send_fail: .asciz "pish: ping: falha ao enviar (sem rede ou sem MAC do gateway)\n"
psh_str_ping_stats1: .asciz "--- "
psh_str_ping_stats2: .asciz " estatísticas ---\n"
psh_str_ping_stats3: .asciz " transmitidos, "
psh_str_ping_stats4: .asciz " recebidos, "
psh_str_ping_timeout1: .asciz "sem resposta para icmp_seq="
psh_str_ping_timeout2: .asciz " (tempo esgotado)\n"
psh_str_ping_usage: .asciz "uso: ping [-c N] [-W segundos] host"
psh_str_pipefail: .asciz "pipefail"
psh_str_xtrace: .asciz "+ "
psh_str_unbound: .asciz ": variável não definida (set -u)\n"
psh_str_pipefail_state: .asciz "pipefail\t"
psh_str_pish: .asciz "pish"
psh_str_pish_colon: .asciz "pish: "
psh_str_pish_ext: .asciz ".pish"
psh_str_pish_word: .asciz "pish"
psh_str_pm: .asciz "PM"
psh_str_printf_usage: .asciz "uso: printf formato [args...]"
psh_str_ps1_val: .asciz "\\u@PiOS:\\w\\$ "
psh_str_ps_app: .asciz " (aplicativo)"
psh_str_ps_head: .asciz "PID\tESTADO\tCOMANDO\n"
psh_str_ps_job: .asciz " [trabalho "
psh_str_ps_pish: .asciz "pish"
psh_str_ps_run: .asciz "executando"
psh_str_ps_switches: .asciz " trocas="
psh_str_ps_task: .asciz "tarefa do núcleo "
psh_str_pushd_word: .asciz "pushd"
psh_str_quote: .asciz "'"
psh_str_rbracket: .asciz "]"
psh_str_read_usage: .asciz "uso: read [-p prompt] [variável...]"
psh_str_redir_ambig: .asciz "pish: redirecionamento ambíguo\n"
psh_str_regex_op: .asciz "=~"
psh_str_removed: .asciz "apagado "
psh_str_rm_ask1: .asciz "apagar "
psh_str_rm_ask2: .asciz "? [s/N] "
psh_str_rm_bad_opt: .asciz "pish: rm: opção inválida (use -r -f -v -i)\n"
psh_str_rm_colon: .asciz "pish: rm: "
psh_str_rm_is_dir: .asciz ": é uma pasta (use rm -r)\n"
psh_str_rm_root: .asciz "pish: rm: recusando apagar a raiz\n"
psh_str_rm_usage: .asciz "uso: rm [-rfvi] arquivo..."
psh_str_rmdir_colon: .asciz "pish: rmdir: "
psh_str_rmdir_usage: .asciz "uso: rmdir pasta..."
psh_str_role_admin: .asciz "administrador"
psh_str_role_guard: .asciz "guard"
psh_str_role_user: .asciz "usuário"
psh_str_route: .asciz "route"
psh_str_route_default: .asciz "default via "
psh_str_route_dev: .asciz " dev "
psh_str_rsearch1: .asciz "(reverse-i-search)`"
psh_str_rsearch2: .asciz "': "
psh_str_seq_usage: .asciz "uso: seq [início [passo]] fim"
psh_str_set_bad_opt: .asciz "pish: set: opção inválida\n"
psh_str_shell_path: .asciz "/Sistema/pish"
psh_str_sig_cont: .asciz "CONT"
psh_str_sig_hup: .asciz "HUP"
psh_str_sig_int: .asciz "INT"
psh_str_sig_kill: .asciz "KILL"
psh_str_sig_quit: .asciz "QUIT"
psh_str_sig_stop: .asciz "STOP"
psh_str_sig_term: .asciz "TERM"
psh_str_sig_usr1: .asciz "USR1"
psh_str_sig_usr2: .asciz "USR2"
psh_str_slash: .asciz "/"
psh_str_sleep_bad: .asciz "pish: sleep: duração inválida\n"
psh_str_sleep_sp: .asciz "sleep "
psh_str_sleep_usage: .asciz "uso: sleep segundos[s|m|h|d]..."
psh_str_sleep_word: .asciz "sleep"
psh_str_sort_colon: .asciz "pish: sort: "
psh_str_source_usage: .asciz "uso: source arquivo.pish [args...]"
psh_str_space: .asciz " "
psh_str_space_quote: .asciz " '"
psh_str_stat_colon: .asciz "pish: stat: "
psh_str_stat_file: .asciz "  Arquivo: "
psh_str_stat_id: .asciz "  Id: "
psh_str_stat_mode: .asciz "  Modo(octal): "
psh_str_stat_owner: .asciz "  Dono(uid): "
psh_str_stat_size: .asciz "  Tamanho: "
psh_str_stat_type: .asciz "  Tipo: "
psh_str_stat_usage: .asciz "uso: stat arquivo..."
psh_str_suggest1: .asciz "pish: quis dizer \""
psh_str_suggest2: .asciz "\"?\n"
psh_str_syntax_case: .asciz "pish: sintaxe: case PALAVRA in padrão) comandos;; esac\n"
psh_str_syntax_for: .asciz "pish: sintaxe: for VAR in palavras; do comandos; done\n"
psh_str_syntax_func: .asciz "pish: sintaxe: nome() { comandos; }\n"
psh_str_syntax_group: .asciz "pish: sintaxe: { comandos; }\n"
psh_str_syntax_if: .asciz "pish: sintaxe: if comandos; then comandos; fi\n"
psh_str_syntax_redir: .asciz "pish: sintaxe de redirecionamento inválida\n"
psh_str_syntax_sub: .asciz "pish: sintaxe: ( comandos )\n"
psh_str_syntax_test2: .asciz "pish: sintaxe: [[ expressão ]]\n"
psh_str_syntax_while: .asciz "pish: sintaxe: while comandos; do comandos; done\n"
psh_str_tab: .asciz "\t"
psh_str_task_done: .asciz "terminada"
psh_str_task_free: .asciz "livre"
psh_str_task_ready: .asciz "pronta"
psh_str_task_running: .asciz "executando"
psh_str_task_sleep: .asciz "dormindo"
psh_str_tee_big: .asciz "pish: tee: arquivo grande demais para acrescentar\n"
psh_str_test_missing: .asciz "pish: [: falta ]\n"
psh_str_test_usage: .asciz "uso: test expressão"
psh_str_tilde: .asciz "~"
psh_str_time1: .asciz "real\t"
psh_str_time2: .asciz "s\n"
psh_str_too_deep: .asciz "pish: profundidade máxima de execução atingida\n"
psh_str_touch_colon: .asciz "pish: touch: "
psh_str_touch_usage: .asciz "uso: touch arquivo..."
psh_str_tr_digit: .asciz "[:digit:]"
psh_str_tr_lower: .asciz "[:lower:]"
psh_str_tr_upper: .asciz "[:upper:]"
psh_str_tr_usage: .asciz "uso: tr [-d] conjunto1 [conjunto2]"
psh_str_trap_note: .asciz "pish: trap: sem sinais POSIX; Ctrl+C/Ctrl+Z são tratados pela pish\n"
psh_str_two_spaces: .asciz "  "
psh_str_type_alias: .asciz " é um alias para "
psh_str_type_app: .asciz " é um aplicativo do PiOS"
psh_str_type_builtin: .asciz " é um comando interno da pish\n"
psh_str_type_colon: .asciz "pish: type: "
psh_str_type_file: .asciz " é um arquivo\n"
psh_str_type_func: .asciz " é uma função\n"
psh_str_type_usage: .asciz "uso: type nome..."
psh_str_umask_note: .asciz "pish: umask: PiOSFS não impõe modo; valor fixo 022\n"
psh_str_umask_val: .asciz "022"
psh_str_uname_a: .asciz "PiOS PiOS 0.13 aarch64"
psh_str_uname_r: .asciz "0.13"
psh_str_uptime_no_clock: .asciz "ativo há "
psh_str_uptime_up: .asciz " ativo há "
psh_str_uptime_users: .asciz ", 1 usuário"
psh_str_version: .asciz "0.13"
psh_str_wc_colon: .asciz "pish: wc: "
psh_str_which_usage: .asciz "uso: which nome..."
psh_str_wlan0: .asciz "wlan0"
psh_str_xargs_usage: .asciz "uso: xargs [-n N] [comando...]"
psh_str_yes: .asciz "sim"
    .balign 8
psh_zstr_err_pre: .asciz "pish: zip: "
psh_zstr_err_big: .asciz "grande demais para o limite de 1 MiB"
psh_zstr_err_name: .asciz "nome inseguro recusado"
psh_zstr_err_sup: .asciz "não suportado (método/ZIP64/encriptado/multi-disco)"
psh_zstr_err_crc: .asciz "CRC não confere (arquivo corrompido)"
psh_zstr_err_lim: .asciz "limite excedido"
psh_zstr_err_fmt: .asciz "formato ZIP inválido ou corrompido"
psh_zstr_too_many: .asciz "pish: zip: entradas/nomes demais (limite 128 entradas)\n"
psh_zstr_adding: .asciz "adicionando: "
psh_zstr_extracting: .asciz "extraindo: "
psh_zstr_creating: .asciz "criando: "
psh_zstr_testing: .asciz "testando: "
psh_zstr_ok: .asciz " OK\n"
psh_zstr_dir_warn1: .asciz "pish: zip: "
psh_zstr_dir_warn2: .asciz ": pasta sem -r, só a entrada da pasta\n"
psh_zstr_zip_colon: .asciz "pish: zip: "
psh_zstr_too_big1: .asciz "pish: zip: "
psh_zstr_too_big2: .asciz ": grande demais (limite 1 MiB)\n"
psh_zstr_too_deep: .asciz "pish: zip: pastas fundas demais (limite 8 níveis)\n"
psh_zstr_is_dir1: .asciz "pish: zip: "
psh_zstr_is_dir2: .asciz ": é uma pasta\n"
psh_zstr_list_head: .asciz "tamanho\tcompactado\tmétodo\tnome\n"
psh_zstr_m_deflate: .asciz "deflate"
psh_zstr_m_store: .asciz "store"
psh_zstr_m_other: .asciz "outro"
psh_zstr_list_tot1: .asciz ""
psh_zstr_list_tot2: .asciz " entradas, "
psh_zstr_list_tot3: .asciz " bytes, compactado "
psh_zstr_list_tot4: .asciz " bytes\n"
psh_zstr_created1: .asciz "arquivo criado: "
psh_zstr_created2: .asciz " ("
psh_zstr_created3: .asciz " entradas, "
psh_zstr_created4: .asciz " bytes)\n"
psh_zstr_nothing: .asciz "pish: zip: nada para compactar\n"
psh_zstr_write_err1: .asciz "pish: zip: não consegui gravar "
psh_zstr_unsafe1: .asciz "pish: unzip: nome inseguro recusado: "
psh_zstr_unsafe2: .asciz "\n"
psh_zstr_exists1: .asciz "pish: unzip: já existe, saltando (use -o): "
psh_zstr_exists2: .asciz "\n"
psh_zstr_zip_usage: .asciz "uso: zip [-r] [-q] [-0|-9] arquivo.zip caminho... | zip -l arquivo.zip\n"
psh_zstr_unzip_usage: .asciz "uso: unzip [-l] [-t] [-o] [-q] [-d pasta] arquivo.zip [padrão...]\n"
psh_bn_0: .asciz "help"
psh_bh_0: .asciz "help [comando] — ajuda geral ou de um comando"
psh_bn_1: .asciz "echo"
psh_bh_1: .asciz "echo [-n] [-e] [texto...] — imprime texto"
psh_bn_2: .asciz "printf"
psh_bh_2: .asciz "printf formato [args...] — %s %d %x %o %c %q %% com largura"
psh_bn_3: .asciz "pwd"
psh_bh_3: .asciz "pwd — pasta atual"
psh_bn_4: .asciz "cd"
psh_bh_4: .asciz "cd [pasta|-|~] — mudar de pasta"
psh_bn_5: .asciz "pushd"
psh_bh_5: .asciz "pushd pasta — empilha pasta atual e muda"
psh_bn_6: .asciz "popd"
psh_bh_6: .asciz "popd — volta à pasta empilhada"
psh_bn_7: .asciz "dirs"
psh_bh_7: .asciz "dirs — mostra pilha de pastas"
psh_bn_8: .asciz "ls"
psh_bh_8: .asciz "ls [-l] [-a] [-1] [-h] [-R] [caminho...] — listar (sem datas: PiOSFS não as guarda)"
psh_bn_9: .asciz "cat"
psh_bh_9: .asciz "cat [-n] [arquivo...] — mostrar conteúdo"
psh_bn_10: .asciz "mkdir"
psh_bh_10: .asciz "mkdir [-p] pasta... — criar pastas"
psh_bn_11: .asciz "rmdir"
psh_bh_11: .asciz "rmdir pasta... — apagar pastas vazias"
psh_bn_12: .asciz "rm"
psh_bh_12: .asciz "rm [-r] [-f] [-v] [-i] caminho... — apagar"
psh_bn_13: .asciz "cp"
psh_bh_13: .asciz "cp [-r] [-v] fonte... destino — copiar"
psh_bn_14: .asciz "mv"
psh_bh_14: .asciz "mv fonte... destino — mover/renomear"
psh_bn_15: .asciz "touch"
psh_bh_15: .asciz "touch arquivo... — criar se não existir (sem mtime no PiOSFS)"
psh_bn_16: .asciz "stat"
psh_bh_16: .asciz "stat arquivo... — tamanho, tipo, dono, modo"
psh_bn_17: .asciz "du"
psh_bh_17: .asciz "du [-h] [pasta] — espaço usado"
psh_bn_18: .asciz "df"
psh_bh_18: .asciz "df — espaço do PiOSFS"
psh_bn_19: .asciz "find"
psh_bh_19: .asciz "find [pasta] [-name padrão] [-type f|d]"
psh_bn_20: .asciz "date"
psh_bh_20: .asciz "date [+formato] — data/hora (precisa de NTP)"
psh_bn_21: .asciz "uptime"
psh_bh_21: .asciz "uptime — tempo desde o arranque"
psh_bn_22: .asciz "free"
psh_bh_22: .asciz "free — heap do núcleo (não é RAM total)"
psh_bn_23: .asciz "ps"
psh_bh_23: .asciz "ps — pish, trabalhos, aplicativos abertos, tarefas do núcleo"
psh_bn_24: .asciz "kill"
psh_bh_24: .asciz "kill [-sinal] %n|pid... — trabalhos e aplicativos; núcleo não"
psh_bn_25: .asciz "jobs"
psh_bh_25: .asciz "jobs [-l] — trabalhos em fundo (cooperativos, sem processos)"
psh_bn_26: .asciz "fg"
psh_bh_26: .asciz "fg [%n] — trazer trabalho para primeiro plano"
psh_bn_27: .asciz "bg"
psh_bh_27: .asciz "bg [%n] — retomar trabalho parado em fundo"
psh_bn_28: .asciz "wait"
psh_bh_28: .asciz "wait [%n...] — esperar trabalhos"
psh_bn_29: .asciz "disown"
psh_bh_29: .asciz "disown [%n] — esquecer trabalho"
psh_bn_30: .asciz "sleep"
psh_bh_30: .asciz "sleep N[s|m|h|d]... — esperar (Ctrl+C para, Ctrl+Z suspende)"
psh_bn_31: .asciz "open"
psh_bh_31: .asciz "open aplicativo|arquivo.pia|arquivo... — abrir"
psh_bn_32: .asciz "apps"
psh_bh_32: .asciz "apps — aplicativos de fábrica e estado"
psh_bn_33: .asciz "ping"
psh_bh_33: .asciz "ping [-c N] [-W seg] host — ICMP real (resposta precisa do gancho em net.S)"
psh_bn_34: .asciz "ifconfig"
psh_bh_34: .asciz "ifconfig — interface, IP, máscara, gateway, DNS, contadores"
psh_bn_35: .asciz "ip"
psh_bh_35: .asciz "ip [addr|link|route] — rede"
psh_bn_36: .asciz "clear"
psh_bh_36: .asciz "clear — limpar a tela"
psh_bn_37: .asciz "history"
psh_bh_37: .asciz "history [N|-c] — histórico (setas, Ctrl+R, !! !n !prefixo)"
psh_bn_38: .asciz "exit"
psh_bh_38: .asciz "exit [código] — sair da pish"
psh_bn_39: .asciz "logout"
psh_bh_39: .asciz "logout — sair da pish"
psh_bn_40: .asciz "export"
psh_bh_40: .asciz "export [NOME=valor...] — variáveis de ambiente"
psh_bn_41: .asciz "env"
psh_bh_41: .asciz "env — listar variáveis"
psh_bn_42: .asciz "printenv"
psh_bh_42: .asciz "printenv — listar variáveis"
psh_bn_43: .asciz "unset"
psh_bh_43: .asciz "unset nome... — apagar variável ou função"
psh_bn_44: .asciz "set"
psh_bh_44: .asciz "set [-e] [-x] [-u] [-o pipefail] [-- args] — opções e posicionais"
psh_bn_45: .asciz "alias"
psh_bh_45: .asciz "alias [nome=texto] — atalhos de comando"
psh_bn_46: .asciz "unalias"
psh_bh_46: .asciz "unalias [-a] nome..."
psh_bn_47: .asciz "type"
psh_bh_47: .asciz "type nome... — o que é cada nome"
psh_bn_48: .asciz "which"
psh_bh_48: .asciz "which nome..."
psh_bn_49: .asciz "command"
psh_bh_49: .asciz "command [-v] comando... — sem alias"
psh_bn_50: .asciz "eval"
psh_bh_50: .asciz "eval texto... — executar texto como comandos"
psh_bn_51: .asciz "source"
psh_bh_51: .asciz "source arquivo.pish [args] — executar script nesta shell"
psh_bn_52: .asciz "."
psh_bh_52: .asciz ". arquivo.pish [args] — executar script nesta shell"
psh_bn_53: .asciz "read"
psh_bh_53: .asciz "read [-p prompt] [variável...] — ler uma linha"
psh_bn_54: .asciz "shift"
psh_bh_54: .asciz "shift [N] — deslocar parâmetros posicionais"
psh_bn_55: .asciz "local"
psh_bh_55: .asciz "local nome[=valor]... — variável local à função"
psh_bn_56: .asciz "declare"
psh_bh_56: .asciz "declare [-f] [nome=valor] — funções/variáveis"
psh_bn_57: .asciz "typeset"
psh_bh_57: .asciz "typeset — igual a declare"
psh_bn_58: .asciz "let"
psh_bh_58: .asciz "let expressão... — aritmética"
psh_bn_59: .asciz "return"
psh_bh_59: .asciz "return [código] — voltar de função/script"
psh_bn_60: .asciz "break"
psh_bh_60: .asciz "break — sair do ciclo"
psh_bn_61: .asciz "continue"
psh_bh_61: .asciz "continue — próxima iteração"
psh_bn_62: .asciz "test"
psh_bh_62: .asciz "test expressão — -e -f -d -z -n = != -eq -lt ..."
psh_bn_63: .asciz "["
psh_bh_63: .asciz "[ expressão ] — igual a test"
psh_bn_64: .asciz "true"
psh_bh_64: .asciz "true — código 0"
psh_bn_65: .asciz "false"
psh_bh_65: .asciz "false — código 1"
psh_bn_66: .asciz ":"
psh_bh_66: .asciz ": — não faz nada, código 0"
psh_bn_67: .asciz "whoami"
psh_bh_67: .asciz "whoami — usuário da sessão"
psh_bn_68: .asciz "hostname"
psh_bh_68: .asciz "hostname — PiOS"
psh_bn_69: .asciz "uname"
psh_bh_69: .asciz "uname [-a|-m|-r]"
psh_bn_70: .asciz "id"
psh_bh_70: .asciz "id — uid e papel da sessão"
psh_bn_71: .asciz "umask"
psh_bh_71: .asciz "umask — fixo 022 (modo não imposto)"
psh_bn_72: .asciz "grep"
psh_bh_72: .asciz "grep [-i] [-n] [-v] [-c] [-q] [-F] [-r] padrão [arquivo...]"
psh_bn_73: .asciz "wc"
psh_bh_73: .asciz "wc [-l] [-w] [-c] [arquivo] — contar linhas/palavras/bytes"
psh_bn_74: .asciz "head"
psh_bh_74: .asciz "head [-n N] [arquivo] — primeiras linhas"
psh_bn_75: .asciz "tail"
psh_bh_75: .asciz "tail [-n N] [arquivo] — últimas linhas"
psh_bn_76: .asciz "sort"
psh_bh_76: .asciz "sort [-r] [-n] [-u] [arquivo] — ordenar linhas"
psh_bn_77: .asciz "uniq"
psh_bh_77: .asciz "uniq [-c] — juntar linhas repetidas seguidas"
psh_bn_78: .asciz "tee"
psh_bh_78: .asciz "tee [-a] arquivo... — copiar stdin para arquivos e stdout"
psh_bn_79: .asciz "cut"
psh_bh_79: .asciz "cut -d DELIM -f CAMPOS | cut -c POSIÇÕES"
psh_bn_80: .asciz "tr"
psh_bh_80: .asciz "tr [-d] conjunto1 [conjunto2] — traduzir/apagar caracteres"
psh_bn_81: .asciz "basename"
psh_bh_81: .asciz "basename caminho [sufixo]"
psh_bn_82: .asciz "dirname"
psh_bh_82: .asciz "dirname caminho"
psh_bn_83: .asciz "rev"
psh_bh_83: .asciz "rev — inverter cada linha"
psh_bn_84: .asciz "seq"
psh_bh_84: .asciz "seq [início [passo]] fim — sequência de números"
psh_bn_85: .asciz "xargs"
psh_bh_85: .asciz "xargs [-n N] [comando...] — montar comandos da entrada"
psh_bn_86: .asciz "chmod"
psh_bh_86: .asciz "chmod — modo gravado mas não imposto no PiOSFS"
psh_bn_87: .asciz "chown"
psh_bh_87: .asciz "chown — dono gravado mas não imposto no PiOSFS"
psh_bn_88: .asciz "ln"
psh_bh_88: .asciz "ln — PiOSFS não tem ligações"
psh_bn_89: .asciz "trap"
psh_bh_89: .asciz "trap — sem sinais POSIX"
psh_bn_90: .asciz "exec"
psh_bh_90: .asciz "exec — sem processos separados"
psh_bn_91: .asciz "getopts"
psh_bh_91: .asciz "getopts — não suportado"
psh_bn_92: .asciz "man"
psh_bh_92: .asciz "man comando — igual a help comando"
psh_bn_93: .asciz "zip"
psh_bh_93: .asciz "zip [-r] [-q] [-0|-9] arquivo.zip caminho... | zip -l arquivo.zip — compacta (DEFLATE; -0 guarda sem comprimir; recria o arquivo; limite 1 MiB/128 entradas)"
psh_bn_94: .asciz "unzip"
psh_bh_94: .asciz "unzip [-l] [-t] [-o] [-q] [-d pasta] arquivo.zip [padrão...] — extrai/lista/testa; sem -o salta existentes; nomes inseguros recusados; limite 1 MiB"
    .balign 8
psh_builtins:
    .quad psh_bn_0, psh_b_help, psh_bh_0
    .quad psh_bn_1, psh_b_echo, psh_bh_1
    .quad psh_bn_2, psh_b_printf, psh_bh_2
    .quad psh_bn_3, psh_b_pwd, psh_bh_3
    .quad psh_bn_4, psh_b_cd, psh_bh_4
    .quad psh_bn_5, psh_b_pushd, psh_bh_5
    .quad psh_bn_6, psh_b_popd, psh_bh_6
    .quad psh_bn_7, psh_b_dirs, psh_bh_7
    .quad psh_bn_8, psh_b_ls, psh_bh_8
    .quad psh_bn_9, psh_b_cat, psh_bh_9
    .quad psh_bn_10, psh_b_mkdir, psh_bh_10
    .quad psh_bn_11, psh_b_rmdir, psh_bh_11
    .quad psh_bn_12, psh_b_rm, psh_bh_12
    .quad psh_bn_13, psh_b_cp, psh_bh_13
    .quad psh_bn_14, psh_b_mv, psh_bh_14
    .quad psh_bn_15, psh_b_touch, psh_bh_15
    .quad psh_bn_16, psh_b_stat, psh_bh_16
    .quad psh_bn_17, psh_b_du, psh_bh_17
    .quad psh_bn_18, psh_b_df, psh_bh_18
    .quad psh_bn_19, psh_b_find, psh_bh_19
    .quad psh_bn_20, psh_b_date, psh_bh_20
    .quad psh_bn_21, psh_b_uptime, psh_bh_21
    .quad psh_bn_22, psh_b_free, psh_bh_22
    .quad psh_bn_23, psh_b_ps, psh_bh_23
    .quad psh_bn_24, psh_b_kill, psh_bh_24
    .quad psh_bn_25, psh_b_jobs, psh_bh_25
    .quad psh_bn_26, psh_b_fg, psh_bh_26
    .quad psh_bn_27, psh_b_bg, psh_bh_27
    .quad psh_bn_28, psh_b_wait, psh_bh_28
    .quad psh_bn_29, psh_b_disown, psh_bh_29
    .quad psh_bn_30, psh_b_sleep, psh_bh_30
    .quad psh_bn_31, psh_b_open, psh_bh_31
    .quad psh_bn_32, psh_b_apps, psh_bh_32
    .quad psh_bn_33, psh_b_ping, psh_bh_33
    .quad psh_bn_34, psh_b_ifconfig, psh_bh_34
    .quad psh_bn_35, psh_b_ip, psh_bh_35
    .quad psh_bn_36, psh_b_clear, psh_bh_36
    .quad psh_bn_37, psh_b_history, psh_bh_37
    .quad psh_bn_38, psh_b_exit, psh_bh_38
    .quad psh_bn_39, psh_b_exit, psh_bh_39
    .quad psh_bn_40, psh_b_export, psh_bh_40
    .quad psh_bn_41, psh_b_env, psh_bh_41
    .quad psh_bn_42, psh_b_env, psh_bh_42
    .quad psh_bn_43, psh_b_unset, psh_bh_43
    .quad psh_bn_44, psh_b_set, psh_bh_44
    .quad psh_bn_45, psh_b_alias, psh_bh_45
    .quad psh_bn_46, psh_b_unalias, psh_bh_46
    .quad psh_bn_47, psh_b_type, psh_bh_47
    .quad psh_bn_48, psh_b_which, psh_bh_48
    .quad psh_bn_49, psh_b_command, psh_bh_49
    .quad psh_bn_50, psh_b_eval, psh_bh_50
    .quad psh_bn_51, psh_b_source, psh_bh_51
    .quad psh_bn_52, psh_b_source, psh_bh_52
    .quad psh_bn_53, psh_b_read, psh_bh_53
    .quad psh_bn_54, psh_b_shift, psh_bh_54
    .quad psh_bn_55, psh_b_local, psh_bh_55
    .quad psh_bn_56, psh_b_declare, psh_bh_56
    .quad psh_bn_57, psh_b_declare, psh_bh_57
    .quad psh_bn_58, psh_b_let, psh_bh_58
    .quad psh_bn_59, psh_b_return, psh_bh_59
    .quad psh_bn_60, psh_b_break, psh_bh_60
    .quad psh_bn_61, psh_b_continue, psh_bh_61
    .quad psh_bn_62, psh_b_test, psh_bh_62
    .quad psh_bn_63, psh_b_test, psh_bh_63
    .quad psh_bn_64, psh_b_true, psh_bh_64
    .quad psh_bn_65, psh_b_false, psh_bh_65
    .quad psh_bn_66, psh_b_true, psh_bh_66
    .quad psh_bn_67, psh_b_whoami, psh_bh_67
    .quad psh_bn_68, psh_b_hostname, psh_bh_68
    .quad psh_bn_69, psh_b_uname, psh_bh_69
    .quad psh_bn_70, psh_b_id, psh_bh_70
    .quad psh_bn_71, psh_b_umask, psh_bh_71
    .quad psh_bn_72, psh_b_grep, psh_bh_72
    .quad psh_bn_73, psh_b_wc, psh_bh_73
    .quad psh_bn_74, psh_b_head, psh_bh_74
    .quad psh_bn_75, psh_b_tail, psh_bh_75
    .quad psh_bn_76, psh_b_sort, psh_bh_76
    .quad psh_bn_77, psh_b_uniq, psh_bh_77
    .quad psh_bn_78, psh_b_tee, psh_bh_78
    .quad psh_bn_79, psh_b_cut, psh_bh_79
    .quad psh_bn_80, psh_b_tr, psh_bh_80
    .quad psh_bn_81, psh_b_basename, psh_bh_81
    .quad psh_bn_82, psh_b_dirname, psh_bh_82
    .quad psh_bn_83, psh_b_rev, psh_bh_83
    .quad psh_bn_84, psh_b_seq, psh_bh_84
    .quad psh_bn_85, psh_b_xargs, psh_bh_85
    .quad psh_bn_86, psh_b_chmod, psh_bh_86
    .quad psh_bn_87, psh_b_chown, psh_bh_87
    .quad psh_bn_88, psh_b_ln, psh_bh_88
    .quad psh_bn_89, psh_b_trap, psh_bh_89
    .quad psh_bn_90, psh_b_exec, psh_bh_90
    .quad psh_bn_91, psh_b_getopts, psh_bh_91
    .quad psh_bn_92, psh_b_help, psh_bh_92
    .quad psh_bn_93, psh_b_zip, psh_bh_93
    .quad psh_bn_94, psh_b_unzip, psh_bh_94
    .quad 0, 0, 0
psh_an_0: .asciz "terminal"
psh_an_1: .asciz "editor"
psh_an_2: .asciz "calendario"
psh_an_3: .asciz "calculadora"
psh_an_4: .asciz "relogio"
psh_an_5: .asciz "minas"
psh_an_6: .asciz "campo-minado"
psh_an_7: .asciz "monitor"
psh_an_8: .asciz "midi"
psh_an_9: .asciz "imagens"
psh_an_10: .asciz "musica"
psh_an_11: .asciz "email"
psh_an_12: .asciz "video"
psh_an_13: .asciz "planilha"
psh_an_14: .asciz "apresentacoes"
psh_an_15: .asciz "3d"
psh_an_16: .asciz "modelo3d"
psh_an_17: .asciz "arquivos"
psh_an_18: .asciz "gerenciador"
psh_an_19: .asciz "lixeira"
psh_an_20: .asciz "configuracoes"
psh_an_21: .asciz "config"
    .balign 8
psh_app_names:
    .quad psh_an_0
    .word 0, 0
    .quad psh_an_1
    .word 1, 0
    .quad psh_an_2
    .word 2, 0
    .quad psh_an_3
    .word 3, 0
    .quad psh_an_4
    .word 4, 0
    .quad psh_an_5
    .word 5, 0
    .quad psh_an_6
    .word 5, 0
    .quad psh_an_7
    .word 6, 0
    .quad psh_an_8
    .word 7, 0
    .quad psh_an_9
    .word 8, 0
    .quad psh_an_10
    .word 9, 0
    .quad psh_an_11
    .word 10, 0
    .quad psh_an_12
    .word 11, 0
    .quad psh_an_13
    .word 12, 0
    .quad psh_an_14
    .word 13, 0
    .quad psh_an_15
    .word 14, 0
    .quad psh_an_16
    .word 14, 0
    .quad psh_an_17
    .word 15, 0
    .quad psh_an_18
    .word 15, 0
    .quad psh_an_19
    .word 16, 0
    .quad psh_an_20
    .word 17, 0
    .quad psh_an_21
    .word 17, 0
    .quad 0
    .word 0, 0
psh_kwn_0: .asciz "if"
psh_kwn_1: .asciz "then"
psh_kwn_2: .asciz "elif"
psh_kwn_3: .asciz "else"
psh_kwn_4: .asciz "fi"
psh_kwn_5: .asciz "for"
psh_kwn_6: .asciz "while"
psh_kwn_7: .asciz "until"
psh_kwn_8: .asciz "do"
psh_kwn_9: .asciz "done"
psh_kwn_10: .asciz "case"
psh_kwn_11: .asciz "esac"
psh_kwn_12: .asciz "function"
psh_kwn_13: .asciz "in"
psh_kwn_14: .asciz "time"
    .balign 8
psh_keywords:
    .quad psh_kwn_0
    .quad psh_kwn_1
    .quad psh_kwn_2
    .quad psh_kwn_3
    .quad psh_kwn_4
    .quad psh_kwn_5
    .quad psh_kwn_6
    .quad psh_kwn_7
    .quad psh_kwn_8
    .quad psh_kwn_9
    .quad psh_kwn_10
    .quad psh_kwn_11
    .quad psh_kwn_12
    .quad psh_kwn_13
    .quad psh_kwn_14
    .quad 0
psh_wd_0: .asciz "dom"
psh_wd_1: .asciz "seg"
psh_wd_2: .asciz "ter"
psh_wd_3: .asciz "qua"
psh_wd_4: .asciz "qui"
psh_wd_5: .asciz "sex"
psh_wd_6: .asciz "sáb"
psh_mo_0: .asciz "jan"
psh_mo_1: .asciz "fev"
psh_mo_2: .asciz "mar"
psh_mo_3: .asciz "abr"
psh_mo_4: .asciz "mai"
psh_mo_5: .asciz "jun"
psh_mo_6: .asciz "jul"
psh_mo_7: .asciz "ago"
psh_mo_8: .asciz "set"
psh_mo_9: .asciz "out"
psh_mo_10: .asciz "nov"
psh_mo_11: .asciz "dez"
    .balign 8
psh_weekdays:
    .quad psh_wd_0
    .quad psh_wd_1
    .quad psh_wd_2
    .quad psh_wd_3
    .quad psh_wd_4
    .quad psh_wd_5
    .quad psh_wd_6
psh_months:
    .quad psh_mo_0
    .quad psh_mo_1
    .quad psh_mo_2
    .quad psh_mo_3
    .quad psh_mo_4
    .quad psh_mo_5
    .quad psh_mo_6
    .quad psh_mo_7
    .quad psh_mo_8
    .quad psh_mo_9
    .quad psh_mo_10
    .quad psh_mo_11
psh_sakamoto: .byte 0,3,2,5,0,3,5,1,4,6,2,4
psh_month_days: .byte 31,28,31,30,31,30,31,31,30,31,30,31
psh_size_units: .asciz "BKMGT"
psh_fe_0: .asciz "ok"
psh_fe_1: .asciz "sistema de arquivos indisponível"
psh_fe_2: .asciz "não encontrado"
psh_fe_3: .asciz "já existe"
psh_fe_4: .asciz "nome ou caminho inválido"
psh_fe_5: .asciz "erro de entrada/saída"
psh_fe_6: .asciz "sem espaço ou tabela cheia"
psh_fe_7: .asciz "tipo errado (arquivo/pasta)"
psh_fe_8: .asciz "profundidade ou ciclo"
psh_fe_9: .asciz "destino dentro da origem"
psh_fe_10: .asciz "sem permissão ou protegido"
psh_fs_err_x: .asciz "erro do sistema de arquivos"
    .balign 8
psh_fs_errs:
    .quad psh_fe_0
    .quad psh_fe_1
    .quad psh_fe_2
    .quad psh_fe_3
    .quad psh_fe_4
    .quad psh_fe_5
    .quad psh_fe_6
    .quad psh_fe_7
    .quad psh_fe_8
    .quad psh_fe_9
    .quad psh_fe_10
psh_help_text: .asciz "pish — shell do PiOS (não é bash; comportamento tipo bash no essencial)\nComandos: help echo printf pwd cd pushd popd dirs ls cat mkdir rmdir rm\n  cp mv touch stat du df find date uptime free ps kill jobs fg bg wait\n  disown sleep open apps ping ifconfig ip clear history exit export env\n  unset set alias unalias type which command eval source read shift local\n  declare let return break continue test [ true false whoami hostname\n  uname id grep wc head tail sort uniq tee cut tr basename dirname rev\n  seq xargs zip unzip\nLegados do sistema: gui info placa nucleo heap tarefas sdinfo mbr usb\n  usbgadget [ligar|desligar|otg] log [salvar|auto] net wifi bt ntp\n  eco tcp beep som write sdtest reboot halt\n  help COMANDO mostra detalhes. Aplicativos abrem pelo nome (ex.: editor).\nSintaxe: ; && || & | |& > >> < 2> 2>> 2>&1 &> <<< $VAR ${VAR:-x} $?\n  $((1+2)) $(comando) `comando` * ? [a-z] {a,b} {1..9} ~ aspas # comentário\n  if/for/while/until/case, funções nome() { ...; }, scripts .pish,\n  [[ ... ]] com == e =~, ! negação, { grupo; }, ( subshell )\nEdição: Tab completa comandos/caminhos/variáveis/trabalhos; setas e\n  histórico; Ctrl+A/E/K/U/W/Y/L/R/T, Ctrl+C para, Ctrl+D sai, Ctrl+Z\n  suspende sleep/ping; !! !n !prefixo repetem do histórico.\nLimites honestos: trabalhos em fundo são cooperativos (sem processos:\n  sleep corre por prazo, o resto corre no próximo idle/jobs); captura\n  de pipe/redireção/substituição até 32 KiB por nível; sem heredoc <<,\n  sem <(...), sem arrays, sem trap/getopts; PiOSFS sem datas nem\n  ligações e modo ainda não imposto; ping só recebe resposta com o\n  gancho pish_icmp_notify ligado em net.S.\n"

    .section .text
// ---------- ajudantes que faltavam ----------
psh_lower:                          // w0 -> w0 minúscula ASCII
    cmp     w0, #'A'
    b.lt    9f
    cmp     w0, #'Z'
    b.gt    9f
    add     w0, w0, #32
9:  ret

psh_builtin_find:                   // x0=nome -> x0=entrada ou 0
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    adrp    x20, psh_builtins
    add     x20, x20, :lo12:psh_builtins
1:  ldr     x0, [x20]
    cbz     x0, 9f
    mov     x1, x19
    stp     x20, x19, [sp, #-16]!
    bl      psh_streq
    ldp     x20, x19, [sp], #16
    cbnz    w0, 8f
    add     x20, x20, #24
    b       1b
8:  mov     x0, x20
    b       99f
9:  mov     x0, #0
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// grep -i: baixa padrão e texto (classes \W etc. ficam
// aproximadas; [A-Z] e letras funcionam)
psh_regex_match_i:                  // x0=padrão x1=texto
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    adrp    x0, psh_regex_buf1
    add     x0, x0, :lo12:psh_regex_buf1
    mov     x1, x19
    mov     w2, #1024
    bl      psh_strcpy_lim
    adrp    x0, psh_regex_buf2
    add     x0, x0, :lo12:psh_regex_buf2
    mov     x1, x20
    mov     w2, #1024
    bl      psh_strcpy_lim
    adrp    x21, psh_regex_buf1
    add     x21, x21, :lo12:psh_regex_buf1
    bl      psh_lower_str
    adrp    x21, psh_regex_buf2
    add     x21, x21, :lo12:psh_regex_buf2
    bl      psh_lower_str
    adrp    x0, psh_regex_buf1
    add     x0, x0, :lo12:psh_regex_buf1
    adrp    x1, psh_regex_buf2
    add     x1, x1, :lo12:psh_regex_buf2
    bl      psh_regex_match
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

psh_lower_str:                      // x21=str (interno)
    mov     x0, #0
1:  ldrb    w1, [x21, x0]
    cbz     w1, 9f
    cmp     w1, #'A'
    b.lt    2f
    cmp     w1, #'Z'
    b.gt    2f
    add     w1, w1, #32
    strb    w1, [x21, x0]
2:  add     x0, x0, #1
    b       1b
9:  ret

// ---------- buffers e estado (.bss, limpo no arranque) ----------
    .section .bss,"aw",@nobits
    .balign 16
    .global pish_line, pish_cursor, pish_line_len, pish_cwd
    .global pish_last_status, pish_want_exit, pish_exit_code
    .global pish_clear_req, pish_searching, pish_complete_list
pish_line:          .skip 512
pish_cursor:        .skip 4
pish_line_len:      .skip 4
pish_cwd:           .skip 512
pish_oldpwd:        .skip 512
pish_last_status:   .skip 4
pish_want_exit:     .skip 4
pish_exit_code:     .skip 4
pish_clear_req:     .skip 4
pish_searching:     .skip 4
pish_complete_list: .skip 4096
pish_out_cb:        .skip 8
pish_poll_cb:       .skip 8
pish_legacy_cb:     .skip 8

psh_home:           .skip 512
psh_inited:         .skip 4
psh_interactive:    .skip 4
psh_interrupt_flag: .skip 4
psh_suspend_flag:   .skip 4
psh_skip_alias:     .skip 4
psh_alias_depth:    .skip 4
psh_exec_depth:     .skip 4
psh_cap_depth:      .skip 4
psh_stdin_depth:    .skip 4
psh_func_depth:     .skip 4
psh_local_depth:    .skip 4
psh_flow:           .skip 4
psh_flow_code:      .skip 4
psh_pipefail:       .skip 4
psh_opt_errexit:    .skip 4
psh_opt_xtrace:     .skip 4
psh_opt_nounset:    .skip 4
psh_abort_code:     .skip 4
psh_no_glob:        .skip 4
psh_hist_count:     .skip 4
psh_hist_total:     .skip 4
psh_hist_nav:       .skip 4
psh_search_idx:     .skip 4
psh_tab_count:      .skip 4
psh_job_seq:        .skip 4
psh_last_bg_pid:    .skip 4
psh_dirstack_depth: .skip 4
psh_ls_depth:       .skip 4
psh_arith_err:      .skip 4
psh_arith_depth:    .skip 4
psh_pos_count:      .skip 4
psh_pos_argc:       .skip 4
psh_return_status:  .skip 4
psh_append_old_len: .skip 8
psh_tee_total:      .skip 4
psh_icmp_got:       .skip 4
psh_icmp_id:        .skip 4
psh_icmp_seq:       .skip 4
psh_cand_count:     .skip 4
psh_cand_pool_pos:  .skip 4
psh_wb_glob:        .skip 4
psh_wb_started:     .skip 4
psh_wb_no_commit:   .skip 4
psh_wb_len:         .skip 8
psh_wb_ptr:         .skip 8
psh_arith_ptr:      .skip 8
psh_cut_start:      .skip 8
psh_cut_end:        .skip 8
psh_ht_pos:         .skip 8
psh_ht_line:        .skip 8
psh_wait_remaining: .skip 8
psh_icmp_src:       .skip 8

    .balign 16
psh_vars:           .skip (40*208)
psh_aliases:        .skip (16*288)
psh_funcs:          .skip (8*1056)
psh_jobs:           .skip (8*640)
psh_history:        .skip (32*512)
psh_dirstack:       .skip (16*512)
psh_local_stack:    .skip (32*208)
psh_assign_save:    .skip (8*208)
psh_pos:            .skip (16*8)
psh_cap_stack:      .skip (8*32)
psh_stdin_stack:    .skip (4*32)
psh_argc_pool:      .skip (5*4)
psh_arg_cursor:     .skip (5*8)
psh_cand_ptrs:      .skip (64*8)
psh_sort_ptrs:      .skip (2048*8)
psh_glob_idx:       .skip (128*4)

    .balign 16
psh_cap_pool:       .skip (8*32768)
psh_stdin_pool:     .skip (4*32768)
psh_list_pool:      .skip (5*32768)
psh_arg_pool:       .skip (5*8192)
psh_argv_pool:      .skip (5*128*8)
psh_stmt_pool:      .skip (5*8192)
psh_subshell_pool:  .skip (5*9216)
psh_dirent_buf:     .skip (128*288)
psh_walk_pool:      .skip (5*128*288)
psh_find_pool:      .skip (12*128*288)
psh_ls_rec_pool:    .skip (4*40000)
psh_cp_pool:        .skip (5*1024)
psh_input_buf:      .skip 32768
psh_sort_buf:       .skip 32768
psh_append_buf:     .skip 32768
psh_script_buf:     .skip 32768
psh_subst_buf:      .skip 32768
psh_chunk_buf:      .skip 8192
psh_join_buf:       .skip 8192
psh_test2_buf:      .skip 8192
psh_cand_pool:      .skip 8192
psh_xargs_base:     .skip 4096
psh_line_buf:       .skip 1024
psh_prev_buf:       .skip 1024
psh_printf_buf:     .skip 1024
psh_regex_buf1:     .skip 1024
psh_regex_buf2:     .skip 1024
psh_for_parts:      .skip (3*512)
psh_case_raw:       .skip 8192
psh_case_word:      .skip 512
psh_case_pat:       .skip 512
psh_for_head:       .skip 512
psh_for_var:        .skip 64
psh_param_buf:      .skip 512
psh_param_val:      .skip 512
psh_param_word:     .skip 512
psh_param_tmp:      .skip 512
psh_param_pat:      .skip 256
psh_param_rep:      .skip 256
psh_param_name2:    .skip 64
psh_param_name_buf: .skip 64
psh_arith_name:     .skip 64
psh_assign_raw:     .skip 512
psh_expand_buf:     .skip 512
psh_saved_line:     .skip 512
psh_kill_buf:       .skip 512
psh_read_buf:       .skip 512
psh_search_query:   .skip 128
psh_kw_buf:         .skip 128
psh_comp_prefix:    .skip 512
psh_comp_common:    .skip 512
psh_comp_cmd:       .skip 128
psh_comp_dir:       .skip 512
psh_comp_base:      .skip 256
psh_comp_tmp:       .skip 512
psh_path_buf:       .skip 512
psh_path_buf2:      .skip 512
psh_path_tmp:       .skip 512
psh_cp_src:         .skip 512
psh_cp_dst:         .skip 512
psh_cp_child_src:   .skip 512
psh_cp_child_dst:   .skip 512
psh_ls_dir:         .skip 512
psh_ls_child:       .skip 512
psh_glob_dir:       .skip 512
psh_tilde_buf:      .skip 512
psh_open_name:      .skip 512
psh_legacy_line:    .skip 512
psh_icmp_buf:       .skip 64
psh_tr_from:        .skip 256
psh_tr_to:          .skip 256
psh_empty:          .skip 8
psh_zip_entries:    .skip (128*40)
psh_zip_names:      .skip 32768
psh_zip_walk:       .skip (8*64*288)
psh_zip_info:       .skip 64
psh_zip_name:       .skip 512
psh_zip_path:       .skip 512
psh_zip_child:      .skip 512
psh_zip_dest:       .skip 512
psh_zip_archive:    .skip 512
psh_zip_count:      .skip 8
psh_zip_data_used:  .skip 8
psh_zip_name_used:  .skip 8
psh_zip_flags:      .skip 4
    .section .text
