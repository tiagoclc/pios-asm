// ============================================================
// js.S - Interpretador JavaScript (nucleo) em assembly AArch64
// PiOS-ASM v0.13. Desenvolvido por tiagoclc
//
// Interpretador proprio, de passagem unica (parse+eval fundidos;
// ciclos e funcoes guardam posicoes na fonte e re-analisam o
// corpo a cada iteracao/chamada). Sem bibliotecas, sem C.
// Pensado para o navegador: <script> de paginas simples e
// manipulacao basica do documento via ganchos do hospedeiro.
//
// SUPORTADO (honesto):
//   var/let/const (ambito de funcao; const impoe nao-reatribuir;
//     sem TDZ nem ambito de bloco), numeros (double IEEE-754,
//     decimal/hex/bin/oct, expoente), strings '...' "..." e
//     template `...${expr}...`, true/false/null/undefined,
//     arrays e objetos literais (incl. shorthand {x}), funcoes
//     declaradas/expressao/arrow (=>), closures, this em metodos
//     e construtores (new em funcoes do utilizador, Array,
//     Object, String, Number, Boolean, Error e variantes, Date),
//     operadores + - * / % ** == != === !== < <= > >= && || ??
//     ! ~ & | ^ << >> >>>, unarios - + typeof void, ?:,
//     atribuicoes = += -= *= /= %= **= &= |= ^= <<= >>=,
//     ++/-- prefixo e posfixo, delete, operador virgula,
//     if/else, while, do-while, for,
//     for-of (array/string), for-in (objeto/array), switch com
//     fallthrough, break/continue, return, throw e
//     try/catch/finally (erros de runtime sao apanhaveis;
//     sintaxe/orcamento/memoria nao), comentarios // e /* */,
//     ponto-e-virgula opcional (leniente).
//   Globais: console.log/error/warn, document.title (ler e
//     escrever), document.getElementById(id) -> elemento com
//     textContent/innerHTML/id (ler e escrever), setTimeout/
//     clearTimeout (fila propria, ver js_tick/js_run_timers),
//     String/Number/Boolean/parseInt/parseFloat/isNaN/isFinite,
//     encodeURIComponent/decodeURIComponent, alert (vai para a
//     mesma saida do console), Math.floor/ceil/round/abs/max/
//     min/sqrt/pow/log/exp/sign/trunc/random/PI/E, Date.now()/new Date(),
//     JSON.stringify/JSON.parse, NaN, Infinity, undefined.
//   Metodos: array push/pop/join/indexOf/includes/slice/concat/
//     map/filter/forEach/find/some/every/reduce, length; string
//     length, charAt, indexOf, includes, slice, substring,
//     toUpperCase, toLowerCase, trim, split(sep[,limite]),
//     replace (1a ocorrencia, $& e $$), repeat, startsWith,
//     endsWith, [i] (maiusculas/minusculas so ASCII); numero
//     toFixed/toString(radix); objeto hasOwnProperty;
//     Object.keys/values/entries, Array.isArray,
//     String.fromCharCode; elemento textContent/innerHTML/id.
//   Limites de forma: max 8 parametros, 12 argumentos, 96
//     variaveis por ambito, 128 propriedades por objeto.
//
// FORA (nao fingido): classes, async/await, Promises, fetch,
//   regex literais, destructuring, spread/rest, getters/setters,
//   Symbol/BigInt, Proxy, modulos import/export, eval, with,
//   labels, optional chaining (?.), operador in/instanceof,
//   DOM alem de title/getElementById/textContent/innerHTML
//   (sem querySelector, addEventListener, createElement...),
//   Date formatado (so getTime/Date.now), prototipos alem dos
//   metodos acima. Numeros formatados com 15 digitos
//   significativos (inteiros ate 2^63 exatos); nao e o
//   shortest-round-trip do ECMAScript.
//
// SEGURANCA / ENTRADA HOSTIL:
//   Orcamento de passos (js_run w2; 0 = 1000000): cada
//   instrucao/expressao/iteracao consome; esgotado -> erro 3 e
//   a execucao para (while(true){} nao trava). Arena fixa de
//   1 MiB por sessao (js_reset limpa): strings/arrays/objetos
//   alem disso -> erro 4. Fonte copiada para a arena (max
//   128 KiB por js_run), por isso o buffer do chamador pode ser
//   libertado e funcoes/timers sobrevivem entre js_run.
//   Profundidade de expressao max 96, chamadas max
//   js_call_depth_max (omissao 24, ~970 bytes de pilha por
//   nivel medidos em Unicorn; baixar para 12 se correr numa
//   pilha de tarefa de 16 KiB - ver tools/test_js.py). Sem acesso a memoria fora da arena:
//   indices/chaves validados, comprimentos sempre limitados.
//
// INTERFACE PUBLICA (um contexto de cada vez, como o resto):
//   js_reset            limpa arena/globais/timers/saida/erro
//                       (ganchos js_log_hook/js_dom_hook ficam)
//   js_run x0=fonte x1=len(0=strlen) w2=orcamento(0=omissao)
//                       -> w0: 0 ok, 1 sintaxe, 2 runtime,
//                       3 orcamento, 4 memoria. Globais persistem
//                       entre chamadas ate js_reset.
//   js_error_msg -> x0 texto (pt) ; js_error_pos -> w0 offset
//   js_output -> x0 ptr, js_output_len -> w0 (console.log
//                       acumulado, linhas com \n, teto 32 KiB)
//   js_clear_output
//   js_last_value_string x0=out w1=cap -> w0 len (ultima
//                       expressao avaliada, como texto)
//   js_log_hook: .quad ou 0. x0=ptr x1=len (linha sem \n),
//                       chamado em cada console.log/alert.
//   js_dom_hook: .quad ou 0. Contrato (w0=op):
//       0 ler title:      x1=out w2=cap -> w0=len ou -1
//       1 escrever title: x1=ptr w2=len -> w0=0 ok
//       2 getElementById: x1=id w2=len  -> w0=handle>=0 ou -1
//                         (-1 => getElementById devolve null)
//       3 ler textContent:   w1=handle x2=out w3=cap -> w0=len/-1
//       4 escrever textContent: w1=handle x2=ptr w3=len -> w0=0
//       5 ler innerHTML:     idem 3
//       6 escrever innerHTML: idem 4
//     Sem gancho: title guardado em js_title_buf/js_title_len e
//     elementos numa tabela interna (criados a pedido, vazios) -
//     util para testes; com gancho, o hospedeiro manda.
//   setTimeout(fn, ms) -> id; clearTimeout(id). O relogio e do
//     hospedeiro: js_tick x0=agora_ms (monotonico) corre os
//     vencidos por ordem de prazo (cada um com o orcamento do
//     ultimo js_run) -> w0 quantos correram ou -codigo_erro.
//     js_run_timers corre todos os pendentes ja (testes/simples)
//     -> idem. js_timers_pending -> w0. js_next_timer_ms ->
//     x0 ms ate ao proximo prazo ou -1. Callbacks podem agendar
//     mais (teto de 256 execucoes por js_tick/js_run_timers,
//     32 timers pendentes).
//   js_seed_random x0 (Math.random e LCG deterministico sem isto)
//   js_call_depth_max: .word (omissao 24)
//
// INTEGRACAO (quem liga decide; este ficheiro nao edita
// boot.S/apps.S): .include "js.S" depois de html.S e js.S na
// lista SRC do Makefile. O navegador extrai <script>, chama
// js_reset por pagina, instala js_dom_hook sobre o DOM/html.S
// (title <-> html_title_buf) e js_tick no ciclo de eventos.
// ============================================================

.section .text,"ax",@progbits

// ---- etiquetas de valor (x0=tag, x1=payload) ----
.equ JS_UNDEF,   0
.equ JS_NULL,    1
.equ JS_BOOL,    2
.equ JS_NUM,     3               // payload = bits do double
.equ JS_STR,     4               // payload = ptr {len, bytes, NUL}
.equ JS_ARR,     5               // payload = ptr {len,cap,elems}
.equ JS_OBJ,     6               // payload = ptr {kind,count,cap,props}
.equ JS_FUNC,    7               // payload = ptr funcao
.equ JS_BUILTIN, 8               // payload = ptr {id, recv_tag, recv_pay}
.equ JS_ELEM,    9               // payload = handle do hospedeiro

.equ JS_OBJ_NORMAL,  0
.equ JS_OBJ_DOC,     1
.equ JS_OBJ_CONSOLE, 2
.equ JS_OBJ_MATH,    3
.equ JS_OBJ_JSON,    4
.equ JS_OBJ_DATE,    5

// ---- ids de builtin ----
.equ JB_LOG,        1
.equ JB_GETELEM,    2
.equ JB_SETTIMEOUT, 3
.equ JB_CLEARTIMEOUT,4
.equ JB_STRING,     5
.equ JB_NUMBER,     6
.equ JB_BOOLEAN,    7
.equ JB_PARSEINT,   8
.equ JB_PARSEFLOAT, 9
.equ JB_ISNAN,      10
.equ JB_ISFINITE,   11
.equ JB_ALERT,      12
.equ JB_MFLOOR,     13
.equ JB_MCEIL,      14
.equ JB_MROUND,     15
.equ JB_MABS,       16
.equ JB_MMAX,       17
.equ JB_MMIN,       18
.equ JB_MSQRT,      19
.equ JB_MPOW,       20
.equ JB_MRANDOM,    21
.equ JB_ARR_PUSH,   22
.equ JB_ARR_POP,    23
.equ JB_ARR_JOIN,   24
.equ JB_ARR_INDEXOF,25
.equ JB_ARR_INCLUDES,26
.equ JB_ARR_SLICE,  27
.equ JB_STR_CHARAT, 28
.equ JB_STR_INDEXOF,29
.equ JB_STR_INCLUDES,30
.equ JB_STR_SLICE,  31
.equ JB_STR_UPPER,  32
.equ JB_STR_LOWER,  33
.equ JB_STR_TRIM,   34
.equ JB_STR_SPLIT,  35
.equ JB_HASOWN,     36
.equ JB_ARR_CONCAT, 37
.equ JB_ARRAY,      38
.equ JB_OBJECT,     39
.equ JB_ERROR,      40          // recv_pay = ptr nome ("Error"...)
.equ JB_DATE,       41
.equ JB_DATE_NOW,   42
.equ JB_DATE_GETTIME,43
.equ JB_JSON_STRINGIFY,44
.equ JB_JSON_PARSE, 45
.equ JB_ENCODE_URI, 46
.equ JB_DECODE_URI, 47
.equ JB_MLOG,       48
.equ JB_MEXP,       49
.equ JB_KEYS,       50          // Object.keys
.equ JB_TOSTRING,   51          // x.toString()
.equ JB_ISARRAY,    52          // Array.isArray
.equ JB_FROMCHARCODE,53         // String.fromCharCode
.equ JB_ARR_MAP,    54
.equ JB_ARR_FILTER, 55
.equ JB_ARR_FOREACH,56
.equ JB_ARR_FIND,   57
.equ JB_ARR_SOME,   58
.equ JB_ARR_EVERY,  59
.equ JB_ARR_REDUCE, 60
.equ JB_STR_REPLACE,61
.equ JB_STR_REPEAT, 62
.equ JB_STR_STARTS, 63
.equ JB_STR_ENDS,   64
.equ JB_TOFIXED,    65
.equ JB_MSIGN,      66
.equ JB_MTRUNC,     67
.equ JB_VALUES,     68          // Object.values
.equ JB_ENTRIES,    69          // Object.entries

.equ JS_ARENA_SIZE, 1048576
.equ JS_SRC_MAX,    131072
.equ JS_OUT_SIZE,   32768
.equ JS_MAX_PARAMS, 8
.equ JS_MAX_ARGS,   12
.equ JS_MAX_VARS,   96          // por ambito
.equ JS_MAX_PROPS,  128         // por objeto
.equ JS_MAX_ELEMS,  64          // tabela interna de elementos
.equ JS_MAX_TIMERS, 32
.equ JS_PARSE_DEPTH_MAX, 96
.equ JS_BUDGET_DEFAULT, 1000000

// fluxo: 0 normal, 1 break, 2 continue, 3 return, 4 throw
.equ JS_FLOW_BREAK, 1
.equ JS_FLOW_CONT,  2
.equ JS_FLOW_RET,   3
.equ JS_FLOW_THROW, 4

// ---- macros (x16/x17 sao scratch, nunca guardam valores) ----
.macro BERR lbl
    adrp    x16, js_err
    ldr     w16, [x16, :lo12:js_err]
    cbnz    w16, \lbl
.endm
.macro BFLOW lbl
    adrp    x16, js_flow
    ldr     w16, [x16, :lo12:js_flow]
    cbnz    w16, \lbl
.endm
.macro LDG reg, sym
    adrp    \reg, \sym
    ldr     \reg, [\reg, :lo12:\sym]
.endm
.macro STG reg, sym
    adrp    x16, \sym
    str     \reg, [x16, :lo12:\sym]
.endm
.macro LDGW reg, sym
    adrp    x16, \sym
    ldr     \reg, [x16, :lo12:\sym]
.endm
.macro STGW reg, sym
    adrp    x16, \sym
    str     \reg, [x16, :lo12:\sym]
.endm
.macro RETUNDEF
    mov     x0, #JS_UNDEF
    mov     x1, #0
.endm

// ============================================================
// Erros e orcamento
// ============================================================
// js_set_err: w0=codigo x1=msg (so o primeiro erro fica)
js_set_err:
    adrp    x16, js_err
    ldr     w17, [x16, :lo12:js_err]
    cbnz    w17, 1f
    str     w0, [x16, :lo12:js_err]
    adrp    x16, js_err_msg
    str     x1, [x16, :lo12:js_err_msg]
    LDG     x9, js_pos
    LDG     x17, js_src
    sub     x9, x9, x17
    STGW    w9, js_err_pos
1:  ret

// js_syntax: x0=msg ; js_runtime: x0=msg (preservam x0/x1? nao)
js_syntax:
    mov     x1, x0
    mov     w0, #1
    b       js_set_err
js_runtime:
    mov     x1, x0
    mov     w0, #2
    b       js_set_err

// js_step: consome 1 do orcamento; esgotado -> erro 3.
// Nao toca em x0-x15 (so x16/x17): seguro entre valores vivos.
js_step:
    adrp    x16, js_budget
    ldr     x17, [x16, :lo12:js_budget]
    sub     x17, x17, #1
    str     x17, [x16, :lo12:js_budget]
    cmp     x17, #0
    b.ge    1f
    stp     x29, x30, [sp, #-16]!
    mov     w0, #3
    adrp    x1, js_msg_budget
    add     x1, x1, :lo12:js_msg_budget
    bl      js_set_err
    ldp     x29, x30, [sp], #16
1:  ret

// ============================================================
// Arena (bump, zerada) e strings
// ============================================================
// js_alloc: x0=tamanho -> x0=ptr ou 0 (erro 4)
js_alloc:
    add     x0, x0, #15
    and     x0, x0, #~15
    LDG     x9, js_arena_pos
    add     x10, x9, x0
    cmp     x10, #JS_ARENA_SIZE
    b.hi    2f
    STG     x10, js_arena_pos
    adrp    x11, js_arena
    add     x11, x11, :lo12:js_arena
    add     x0, x11, x9
    // zerar (a arena e reutilizada apos js_reset)
    add     x11, x11, x10       // fim do bloco
    mov     x9, x0
1:  cmp     x9, x11
    b.ge    3f
    str     xzr, [x9], #8
    b       1b
3:  ret
2:  stp     x29, x30, [sp, #-16]!
    mov     w0, #4
    adrp    x1, js_msg_memory
    add     x1, x1, :lo12:js_msg_memory
    bl      js_set_err
    ldp     x29, x30, [sp], #16
    mov     x0, #0
    ret

// js_strlen: x0 -> x0
js_strlen:
    mov     x1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     x1, x1, #1
    b       1b
2:  mov     x0, x1
    ret

// js_str_from: x0=ptr x1=len -> x0=strptr {len,bytes,NUL} ou 0
js_str_from:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    add     x0, x1, #9
    bl      js_alloc
    cbz     x0, 9f
    str     x20, [x0]
    add     x2, x0, #8
    mov     x3, #0
1:  cmp     x3, x20
    b.ge    2f
    ldrb    w4, [x19, x3]
    strb    w4, [x2, x3]
    add     x3, x3, #1
    b       1b
2:  strb    wzr, [x2, x20]
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_str_val: x0=ptr x1=len -> valor string (x0=tag x1=ptr)
js_str_val:
    stp     x29, x30, [sp, #-16]!
    bl      js_str_from
    mov     x1, x0
    mov     x0, #JS_STR
    ldp     x29, x30, [sp], #16
    ret

// js_cstr_val: x0=cstr -> valor string
js_cstr_val:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    bl      js_strlen
    mov     x1, x0
    mov     x0, x19
    bl      js_str_val
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_name_eq: x0=ptrA x1=lenA x2=ptrB x3=lenB -> w0 1/0
js_name_eq:
    cmp     x1, x3
    b.ne    2f
    mov     x4, #0
1:  cmp     x4, x1
    b.ge    3f
    ldrb    w5, [x0, x4]
    ldrb    w6, [x2, x4]
    cmp     w5, w6
    b.ne    2f
    add     x4, x4, #1
    b       1b
3:  mov     w0, #1
    ret
2:  mov     w0, #0
    ret

// js_str_eq_cstr: x0=strptr x1=cstr -> w0 (nome == literal)
js_str_eq_cstr:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x0, x1
    bl      js_strlen
    mov     x3, x0
    mov     x2, x20
    ldr     x1, [x19]
    add     x0, x19, #8
    bl      js_name_eq
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_num_val: d0 -> valor numero
js_num_val:
    mov     x0, #JS_NUM
    fmov    x1, d0
    ret

// js_bool_val: w0 -> valor bool
js_bool_val:
    cmp     w0, #0
    cset    x1, ne
    mov     x0, #JS_BOOL
    ret

// ============================================================
// Numeros: formatacao e leitura
// ============================================================
// js_buf_putc: x0=out x1=pos w2=char -> x0=pos+1
js_buf_putc:
    strb    w2, [x0, x1]
    add     x0, x1, #1
    ret
// js_buf_putn: x0=out x1=pos x2=ptr x3=len -> x0=nova pos
js_buf_putn:
    mov     x4, #0
1:  cmp     x4, x3
    b.ge    2f
    ldrb    w5, [x2, x4]
    add     x6, x1, x4
    strb    w5, [x0, x6]
    add     x4, x4, #1
    b       1b
2:  add     x0, x1, x3
    ret
// js_buf_puts: x0=out x1=pos x2=cstr -> x0=nova pos
js_buf_puts:
    mov     x3, #0
1:  ldrb    w4, [x2, x3]
    cbz     w4, 2f
    add     x3, x3, #1
    b       1b
2:  b       js_buf_putn
// js_buf_put_uint: x0=out x1=pos x2=valor -> x0=nova pos
js_buf_put_uint:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    sub     sp, sp, #32
    mov     x19, x0                 // out
    mov     x20, x1                 // pos
    mov     x3, #0                  // digitos invertidos
    cbnz    x2, 1f
    mov     w4, #'0'
    strb    w4, [sp]
    mov     x3, #1
    b       3f
1:  cbz     x2, 3f
    mov     x4, #10
    udiv    x5, x2, x4
    msub    x6, x5, x4, x2
    add     w6, w6, #'0'
    strb    w6, [sp, x3]
    add     x3, x3, #1
    mov     x2, x5
    b       1b
3:  cbz     x3, 4f
    sub     x3, x3, #1
    ldrb    w2, [sp, x3]
    mov     x0, x19
    mov     x1, x20
    str     x3, [sp, #24]           // guardar contador
    bl      js_buf_putc
    mov     x20, x0
    ldr     x3, [sp, #24]
    b       3b
4:  mov     x0, x20
    add     sp, sp, #32
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_num_format: d0=valor x0=out(>=64 bytes) -> w0=comprimento
// 15 digitos significativos; inteiros < 2^63 exatos.
js_num_format:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    sub     sp, sp, #48             // digitos em [sp..sp+31]
    mov     x19, x0                 // out
    mov     x20, #0                 // pos
    fcmp    d0, d0
    b.vs    .Lnf_nan
    fcmp    d0, #0.0
    b.eq    .Lnf_zero
    b.lt    .Lnf_neg
    b       .Lnf_abs
.Lnf_nan:
    adrp    x2, js_str_nan
    add     x2, x2, :lo12:js_str_nan
    b       .Lnf_puts_ret
.Lnf_zero:
    mov     w2, #'0'
    mov     x0, x19
    mov     x1, x20
    bl      js_buf_putc
    mov     x20, x0
    b       .Lnf_ret
.Lnf_neg:
    mov     w2, #'-'
    mov     x0, x19
    mov     x1, x20
    bl      js_buf_putc
    mov     x20, x0
    fneg    d0, d0
.Lnf_abs:
    movz    x16, #0
    movk    x16, #32752, lsl #48
    fmov    d1, x16                 // +inf
    fcmp    d0, d1
    b.eq    .Lnf_inf
    // inteiro exato?
    movz    x16, #0
    movk    x16, #17376, lsl #48
    fmov    d1, x16                 // 2^63
    fcmp    d0, d1
    b.ge    .Lnf_digits
    frintz  d1, d0
    fcmp    d0, d1
    b.ne    .Lnf_digits
    fcvtzs  x2, d0
    mov     x0, x19
    mov     x1, x20
    bl      js_buf_put_uint
    mov     x20, x0
    b       .Lnf_ret
.Lnf_inf:
    adrp    x2, js_str_inf
    add     x2, x2, :lo12:js_str_inf
.Lnf_puts_ret:
    mov     x0, x19
    mov     x1, x20
    bl      js_buf_puts
    mov     x20, x0
    b       .Lnf_ret
.Lnf_digits:
    // normalizar d2 em [1,10), expoente x21
    fmov    d2, d0
    mov     x21, #0
    movz    x16, #0
    movk    x16, #16420, lsl #48
    fmov    d3, x16                 // 10.0
    movz    x16, #0
    movk    x16, #16368, lsl #48
    fmov    d4, x16                 // 1.0
1:  fcmp    d2, d3
    b.lt    2f
    fdiv    d2, d2, d3
    add     x21, x21, #1
    b       1b
2:  fcmp    d2, d4
    b.ge    3f
    fmul    d2, d2, d3
    sub     x21, x21, #1
    b       2b
3:  // extrair 15 digitos
    mov     x22, #0
4:  cmp     x22, #15
    b.ge    5f
    frintm  d5, d2
    fcvtzs  w6, d5
    cmp     w6, #9
    b.le    41f
    mov     w6, #9
41: cmp     w6, #0
    b.ge    42f
    mov     w6, #0
42: add     w6, w6, #'0'
    strb    w6, [sp, x22]
    fsub    d2, d2, d5
    fmul    d2, d2, d3
    add     x22, x22, #1
    b       4b
5:  // arredondar pelo digito seguinte
    frintm  d5, d2
    movz    x16, #0
    movk    x16, #16404, lsl #48
    fmov    d6, x16                 // 5.0
    fcmp    d5, d6
    b.lt    7f
    mov     x22, #14
6:  ldrb    w6, [sp, x22]
    cmp     w6, #'9'
    b.ne    61f
    mov     w6, #'0'
    strb    w6, [sp, x22]
    cbz     x22, 62f
    sub     x22, x22, #1
    b       6b
61: add     w6, w6, #1
    strb    w6, [sp, x22]
    b       7f
62: // 9.99.. -> 1.00.. com expoente+1
    mov     w6, #'1'
    strb    w6, [sp]
    add     x21, x21, #1
7:  // aparar zeros finais (n=x22, minimo 1)
    mov     x22, #15
71: cmp     x22, #1
    b.le    72f
    sub     x16, x22, #1
    ldrb    w6, [sp, x16]
    cmp     w6, #'0'
    b.ne    72f
    sub     x22, x22, #1
    b       71b
72: add     x23, x21, #1            // point = digitos antes do '.'
    cmp     x23, #21
    b.gt    .Lnf_exp
    cmp     x23, #-6
    b.le    .Lnf_exp
    cmp     x23, x22
    b.ge    .Lnf_int_zeros
    cmp     x23, #0
    b.gt    .Lnf_mid
    // 0.000ddd
    mov     x0, x19
    mov     x1, x20
    adrp    x2, js_str_zero_dot
    add     x2, x2, :lo12:js_str_zero_dot
    bl      js_buf_puts
    mov     x20, x0
    neg     x24, x23
73: cbz     x24, 74f
    mov     x0, x19
    mov     x1, x20
    mov     w2, #'0'
    bl      js_buf_putc
    mov     x20, x0
    sub     x24, x24, #1
    b       73b
74: mov     x0, x19
    mov     x1, x20
    mov     x2, sp
    mov     x3, x22
    bl      js_buf_putn
    mov     x20, x0
    b       .Lnf_ret
.Lnf_int_zeros:
    mov     x0, x19
    mov     x1, x20
    mov     x2, sp
    mov     x3, x22
    bl      js_buf_putn
    mov     x20, x0
    sub     x24, x23, x22
75: cbz     x24, .Lnf_ret
    mov     x0, x19
    mov     x1, x20
    mov     w2, #'0'
    bl      js_buf_putc
    mov     x20, x0
    sub     x24, x24, #1
    b       75b
.Lnf_mid:
    mov     x0, x19
    mov     x1, x20
    mov     x2, sp
    mov     x3, x23
    bl      js_buf_putn
    mov     x20, x0
    mov     x0, x19
    mov     x1, x20
    mov     w2, #'.'
    bl      js_buf_putc
    mov     x20, x0
    mov     x0, x19
    mov     x1, x20
    add     x2, sp, x23
    sub     x3, x22, x23
    bl      js_buf_putn
    mov     x20, x0
    b       .Lnf_ret
.Lnf_exp:
    mov     x0, x19
    mov     x1, x20
    mov     x2, sp
    mov     x3, #1
    bl      js_buf_putn
    mov     x20, x0
    cmp     x22, #1
    b.le    76f
    mov     x0, x19
    mov     x1, x20
    mov     w2, #'.'
    bl      js_buf_putc
    mov     x20, x0
    mov     x0, x19
    mov     x1, x20
    add     x2, sp, #1
    sub     x3, x22, #1
    bl      js_buf_putn
    mov     x20, x0
76: mov     x0, x19
    mov     x1, x20
    mov     w2, #'e'
    bl      js_buf_putc
    mov     x20, x0
    cmp     x21, #0
    b.lt    77f
    mov     x0, x19
    mov     x1, x20
    mov     w2, #'+'
    bl      js_buf_putc
    mov     x20, x0
    mov     x2, x21
    b       78f
77: mov     x0, x19
    mov     x1, x20
    mov     w2, #'-'
    bl      js_buf_putc
    mov     x20, x0
    neg     x2, x21
78: mov     x0, x19
    mov     x1, x20
    bl      js_buf_put_uint
    mov     x20, x0
.Lnf_ret:
    mov     w0, w20
    add     sp, sp, #48
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_pow10: w0=expoente (com sinal) -> d0 = 10^expoente
js_pow10:
    cmp     w0, #400
    b.le    4f
    mov     w0, #400
4:  cmp     w0, #-400
    b.ge    5f
    mov     w0, #-400
5:  movz    x16, #0
    movk    x16, #16368, lsl #48
    fmov    d0, x16
    movz    x16, #0
    movk    x16, #16420, lsl #48
    fmov    d1, x16
    cmp     w0, #0
    b.ge    1f
    neg     w0, w0
2:  cbz     w0, 3f
    fdiv    d0, d0, d1
    sub     w0, w0, #1
    cmp     w0, #400
    b.gt    3f
    b       2b
1:  cbz     w0, 3f
    fmul    d0, d0, d1
    sub     w0, w0, #1
    cmp     w0, #400
    b.gt    3f
    b       1b
3:  ret

// js_scan_num: x0=ptr x1=len -> d0=valor x0=consumidos w1=1 se
// houve digitos (ou Infinity). Aceita sinal, .5, 5., 1e-3,
// Infinity. Nao aceita hex (quem chama trata).
js_scan_num:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0                 // ptr
    mov     x20, x1                 // len
    mov     x21, #0                 // i
    mov     x22, #0                 // negativo
    fmov    d0, xzr
    cbz     x20, .Lsn_none
    ldrb    w2, [x19]
    cmp     w2, #'-'
    b.ne    1f
    mov     x22, #1
    mov     x21, #1
    b       2f
1:  cmp     w2, #'+'
    b.ne    2f
    mov     x21, #1
2:  // Infinity?
    sub     x2, x20, x21
    cmp     x2, #8
    b.lt    3f
    add     x0, x19, x21
    mov     x1, #8
    adrp    x2, js_str_inf
    add     x2, x2, :lo12:js_str_inf
    mov     x3, #8
    bl      js_name_eq
    cbz     w0, 3f
    movz    x16, #0
    movk    x16, #32752, lsl #48
    fmov    d0, x16
    add     x21, x21, #8
    b       .Lsn_sign
3:  movz    x16, #0
    movk    x16, #16420, lsl #48
    fmov    d2, x16                 // 10.0
    mov     w3, #0                  // houve digitos
    // parte inteira
4:  cmp     x21, x20
    b.ge    5f
    ldrb    w4, [x19, x21]
    sub     w5, w4, #'0'
    cmp     w5, #9
    b.hi    5f
    fmul    d0, d0, d2
    scvtf   d1, w5
    fadd    d0, d0, d1
    mov     w3, #1
    add     x21, x21, #1
    b       4b
5:  // fracao
    cmp     x21, x20
    b.ge    8f
    ldrb    w4, [x19, x21]
    cmp     w4, #'.'
    b.ne    8f
    // so consome '.' se houver digito depois ou ja houve digitos
    add     x4, x21, #1
    cmp     x4, x20
    b.ge    51f
    ldrb    w4, [x19, x4]
    sub     w5, w4, #'0'
    cmp     w5, #9
    b.ls    52f
51: cbz     w3, 8f
52: add     x21, x21, #1
    movz    x16, #0
    movk    x16, #16368, lsl #48
    fmov    d3, x16                 // divisor
6:  cmp     x21, x20
    b.ge    8f
    ldrb    w4, [x19, x21]
    sub     w5, w4, #'0'
    cmp     w5, #9
    b.hi    8f
    fmul    d3, d3, d2
    scvtf   d1, w5
    fdiv    d1, d1, d3
    fadd    d0, d0, d1
    mov     w3, #1
    add     x21, x21, #1
    b       6b
8:  cbz     w3, .Lsn_none
    // expoente
    cmp     x21, x20
    b.ge    .Lsn_sign
    ldrb    w4, [x19, x21]
    cmp     w4, #'e'
    b.eq    81f
    cmp     w4, #'E'
    b.ne    .Lsn_sign
81: add     x4, x21, #1             // j
    mov     w5, #0                  // exp negativo
    cmp     x4, x20
    b.ge    .Lsn_sign
    ldrb    w6, [x19, x4]
    cmp     w6, #'-'
    b.ne    82f
    mov     w5, #1
    add     x4, x4, #1
    b       83f
82: cmp     w6, #'+'
    b.ne    83f
    add     x4, x4, #1
83: cmp     x4, x20
    b.ge    .Lsn_sign               // 'e' sem digitos: nao consome
    ldrb    w6, [x19, x4]
    sub     w7, w6, #'0'
    cmp     w7, #9
    b.hi    .Lsn_sign
    mov     w8, #0                  // expoente
84: cmp     x4, x20
    b.ge    85f
    ldrb    w6, [x19, x4]
    sub     w7, w6, #'0'
    cmp     w7, #9
    b.hi    85f
    mov     w9, #10
    mul     w8, w8, w9
    add     w8, w8, w7
    mov     w9, #10000
    cmp     w8, w9
    b.le    86f
    mov     w8, w9
86: add     x4, x4, #1
    b       84b
85: mov     x21, x4
    cbz     w5, 87f
    neg     w8, w8
87: str     d0, [sp, #-16]!
    mov     w0, w8
    bl      js_pow10
    ldr     d1, [sp], #16
    fmul    d0, d1, d0
.Lsn_sign:
    cbz     x22, 9f
    fneg    d0, d0
9:  mov     x0, x21
    mov     w1, #1
    b       .Lsn_ret
.Lsn_none:
    fmov    d0, xzr
    mov     x0, #0
    mov     w1, #0
.Lsn_ret:
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_digit_val: w0=char -> w0=valor 0..35 ou -1
js_digit_val:
    cmp     w0, #'0'
    b.lt    3f
    cmp     w0, #'9'
    b.gt    1f
    sub     w0, w0, #'0'
    ret
1:  cmp     w0, #'a'
    b.lt    2f
    cmp     w0, #'z'
    b.gt    3f
    sub     w0, w0, #('a'-10)
    ret
2:  cmp     w0, #'A'
    b.lt    3f
    cmp     w0, #'Z'
    b.gt    3f
    sub     w0, w0, #('A'-10)
    ret
3:  mov     w0, #-1
    ret

// js_str_to_number_full: x0=ptr x1=len -> d0, w0=1 ok / 0 NaN
// Semantica Number(string): apara espacos, "" -> 0, 0x/0b/0o
// sem sinal, resto tem de ser numero completo.
js_str_to_number_full:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    // aparar inicio
1:  cbz     x20, 2f
    ldrb    w2, [x19]
    cmp     w2, #' '
    b.eq    11f
    cmp     w2, #9
    b.eq    11f
    cmp     w2, #10
    b.eq    11f
    cmp     w2, #13
    b.ne    2f
11: add     x19, x19, #1
    sub     x20, x20, #1
    b       1b
2:  cbz     x20, 3f
    sub     x2, x20, #1
    ldrb    w3, [x19, x2]
    cmp     w3, #' '
    b.eq    21f
    cmp     w3, #9
    b.eq    21f
    cmp     w3, #10
    b.eq    21f
    cmp     w3, #13
    b.ne    3f
21: sub     x20, x20, #1
    b       2b
3:  cbnz    x20, 4f
    fmov    d0, xzr
    mov     w0, #1
    b       9f
4:  // 0x / 0b / 0o
    cmp     x20, #3
    b.lt    6f
    ldrb    w2, [x19]
    cmp     w2, #'0'
    b.ne    6f
    ldrb    w2, [x19, #1]
    mov     w3, #0                  // base
    cmp     w2, #'x'
    b.eq    41f
    cmp     w2, #'X'
    b.eq    41f
    cmp     w2, #'b'
    b.eq    42f
    cmp     w2, #'B'
    b.eq    42f
    cmp     w2, #'o'
    b.eq    43f
    cmp     w2, #'O'
    b.ne    6f
43: mov     w3, #8
    b       44f
42: mov     w3, #2
    b       44f
41: mov     w3, #16
44: fmov    d0, xzr
    scvtf   d2, w3
    mov     x4, #2
45: cmp     x4, x20
    b.ge    46f
    ldrb    w0, [x19, x4]
    str     x3, [sp, #-16]!
    str     x4, [sp, #-16]!
    str     d0, [sp, #-16]!
    str     d2, [sp, #-16]!
    bl      js_digit_val
    ldr     d2, [sp], #16
    ldr     d0, [sp], #16
    ldr     x4, [sp], #16
    ldr     x3, [sp], #16
    cmp     w0, #0
    b.lt    47f
    cmp     w0, w3
    b.ge    47f
    fmul    d0, d0, d2
    scvtf   d1, w0
    fadd    d0, d0, d1
    add     x4, x4, #1
    b       45b
46: mov     w0, #1
    b       9f
47: mov     w0, #0
    b       9f
6:  mov     x0, x19
    mov     x1, x20
    bl      js_scan_num
    cbz     w1, 47b
    cmp     x0, x20
    b.ne    47b
    mov     w0, #1
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_ln: d0 -> d0 (x<=0: NaN/-inf como Math.log)
js_ln:
    fcmp    d0, #0.0
    b.gt    1f
    b.eq    2f
    movz    x16, #0
    movk    x16, #32760, lsl #48
    fmov    d0, x16
    ret
2:  movz    x16, #0
    movk    x16, #65520, lsl #48
    fmov    d0, x16
    ret
1:  fmov    x16, d0
    lsr     x17, x16, #52
    and     x17, x17, #0x7ff
    sub     x17, x17, #1023         // e
    // mantissa em [1,2)
    movz    x9, #65535
    movk    x9, #65535, lsl #16
    movk    x9, #65535, lsl #32
    movk    x9, #15, lsl #48
    and     x16, x16, x9
    movz    x9, #0
    movk    x9, #16368, lsl #48
    orr     x16, x16, x9
    fmov    d1, x16                 // m
    movz    x16, #15309
    movk    x16, #26239, lsl #16
    movk    x16, #41118, lsl #32
    movk    x16, #16374, lsl #48
    fmov    d2, x16                 // sqrt(2)
    fcmp    d1, d2
    b.le    3f
    movz    x16, #0
    movk    x16, #16352, lsl #48
    fmov    d2, x16                 // 0.5
    fmul    d1, d1, d2
    add     x17, x17, #1
3:  // t=(m-1)/(m+1); ln(m)=2*(t+t^3/3+...+t^19/19)
    movz    x16, #0
    movk    x16, #16368, lsl #48
    fmov    d2, x16
    fsub    d3, d1, d2
    fadd    d4, d1, d2
    fdiv    d3, d3, d4              // t
    fmul    d4, d3, d3              // t^2
    fmov    d5, d3                  // termo
    fmov    d6, d3                  // soma
    mov     w7, #3
4:  cmp     w7, #19
    b.gt    5f
    fmul    d5, d5, d4
    scvtf   d7, w7
    fdiv    d7, d5, d7
    fadd    d6, d6, d7
    add     w7, w7, #2
    b       4b
5:  fadd    d6, d6, d6
    scvtf   d0, x17
    movz    x16, #14831
    movk    x16, #65274, lsl #16
    movk    x16, #11842, lsl #32
    movk    x16, #16358, lsl #48
    fmov    d1, x16                 // ln2
    fmul    d0, d0, d1
    fadd    d0, d0, d6
    ret

// js_exp: d0 -> d0
js_exp:
    movz    x16, #14831
    movk    x16, #65274, lsl #16
    movk    x16, #11842, lsl #32
    movk    x16, #16518, lsl #48
    fmov    d1, x16                 // 709.78 (limite overflow)
    fcmp    d0, d1
    b.le    1f
    movz    x16, #0
    movk    x16, #32752, lsl #48
    fmov    d0, x16
    ret
1:  movz    x16, #12369
    movk    x16, #54573, lsl #16
    movk    x16, #18704, lsl #32
    movk    x16, #49287, lsl #48
    fmov    d1, x16                 // -745.13
    fcmp    d0, d1
    b.ge    2f
    fmov    d0, xzr
    ret
2:  movz    x16, #33534
    movk    x16, #25899, lsl #16
    movk    x16, #5447, lsl #32
    movk    x16, #16375, lsl #48
    fmov    d1, x16                 // 1/ln2
    fmul    d2, d0, d1
    frintn  d2, d2
    fcvtzs  x17, d2                 // k
    movz    x16, #14831
    movk    x16, #65274, lsl #16
    movk    x16, #11842, lsl #32
    movk    x16, #16358, lsl #48
    fmov    d1, x16                 // ln2
    fmul    d2, d2, d1
    fsub    d0, d0, d2              // r
    movz    x16, #0
    movk    x16, #16368, lsl #48
    fmov    d3, x16                 // soma=1
    fmov    d4, d3                  // termo=1
    mov     w7, #1
3:  cmp     w7, #14
    b.gt    4f
    fmul    d4, d4, d0
    scvtf   d5, w7
    fdiv    d4, d4, d5
    fadd    d3, d3, d4
    add     w7, w7, #1
    b       3b
4:  add     x17, x17, #1023
    cmp     x17, #0
    b.le    5f
    cmp     x17, #2046
    b.gt    6f
    lsl     x17, x17, #52
    fmov    d1, x17
    fmul    d0, d3, d1
    ret
5:  fmov    d0, xzr
    ret
6:  movz    x16, #0
    movk    x16, #32752, lsl #48
    fmov    d0, x16
    ret

// js_pow: d0=x d1=y -> d0
js_pow:
    stp     x29, x30, [sp, #-16]!
    fcmp    d1, #0.0
    b.ne    1f
    movz    x16, #0
    movk    x16, #16368, lsl #48
    fmov    d0, x16
    b       9f
1:  fcmp    d0, #0.0
    b.ne    2f
    fcmp    d1, #0.0
    b.lt    11f
    fmov    d0, xzr
    b       9f
11: movz    x16, #0
    movk    x16, #32752, lsl #48
    fmov    d0, x16
    b       9f
2:  // expoente inteiro pequeno: multiplicacao repetida
    frintz  d2, d1
    fcmp    d1, d2
    b.ne    5f
    fabs    d2, d1
    movz    x16, #0
    movk    x16, #16384, lsl #32
    movk    x16, #16527, lsl #48
    fmov    d3, x16                 // 1000.0
    fcmp    d2, d3
    b.gt    5f
    fcvtzs  x17, d1
    movz    x16, #0
    movk    x16, #16368, lsl #48
    fmov    d2, x16                 // resultado
    cmp     x17, #0
    b.ge    3f
    neg     x17, x17
    fmov    d3, d2
    fdiv    d0, d3, d0              // 1/x, expoente positivo
3:  cbz     x17, 4f
    tst     x17, #1
    b.eq    31f
    fmul    d2, d2, d0
31: lsr     x17, x17, #1
    cbz     x17, 4f
    fmul    d0, d0, d0
    b       3b
4:  fmov    d0, d2
    b       9f
5:  fcmp    d0, #0.0
    b.lt    6f
    str     d1, [sp, #-16]!
    bl      js_ln
    ldr     d1, [sp], #16
    fmul    d0, d0, d1
    bl      js_exp
    b       9f
6:  movz    x16, #0
    movk    x16, #32760, lsl #48
    fmov    d0, x16
9:  ldp     x29, x30, [sp], #16
    ret

// ============================================================
// Conversoes de valores
// ============================================================
// js_truthy: x0=tag x1=payload -> w0
js_truthy:
    cmp     x0, #JS_UNDEF
    b.eq    2f
    cmp     x0, #JS_NULL
    b.eq    2f
    cmp     x0, #JS_BOOL
    b.eq    1f
    cmp     x0, #JS_NUM
    b.ne    3f
    fmov    d0, x1
    fcmp    d0, #0.0
    b.eq    2f
    fcmp    d0, d0
    b.vs    2f
    mov     w0, #1
    ret
3:  cmp     x0, #JS_STR
    b.ne    4f
    ldr     x2, [x1]
    cmp     x2, #0
    cset    w0, ne
    ret
4:  mov     w0, #1                  // array/objeto/funcao/elem
    ret
1:  mov     w0, w1
    and     w0, w0, #1
    ret
2:  mov     w0, #0
    ret

// js_typeof: x0=tag -> x0=cstr
js_typeof:
    cmp     x0, #JS_UNDEF
    b.eq    1f
    cmp     x0, #JS_BOOL
    b.eq    2f
    cmp     x0, #JS_NUM
    b.eq    3f
    cmp     x0, #JS_STR
    b.eq    4f
    cmp     x0, #JS_FUNC
    b.eq    5f
    cmp     x0, #JS_BUILTIN
    b.eq    5f
    adrp    x0, js_str_object
    add     x0, x0, :lo12:js_str_object
    ret
1:  adrp    x0, js_str_undefined
    add     x0, x0, :lo12:js_str_undefined
    ret
2:  adrp    x0, js_str_boolean
    add     x0, x0, :lo12:js_str_boolean
    ret
3:  adrp    x0, js_str_number
    add     x0, x0, :lo12:js_str_number
    ret
4:  adrp    x0, js_str_string
    add     x0, x0, :lo12:js_str_string
    ret
5:  adrp    x0, js_str_function
    add     x0, x0, :lo12:js_str_function
    ret

// js_str_from_cstr: x0=cstr -> x0=strptr
js_str_from_cstr:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    bl      js_strlen
    mov     x1, x0
    mov     x0, x19
    bl      js_str_from
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_str_concat: x0=strptrA x1=strptrB -> x0=strptr (ou 0)
js_str_concat:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    ldr     x21, [x19]
    ldr     x22, [x20]
    add     x0, x21, x22
    add     x0, x0, #9
    bl      js_alloc
    cbz     x0, 9f
    add     x3, x21, x22
    str     x3, [x0]
    add     x2, x0, #8
    mov     x3, #0
1:  cmp     x3, x21
    b.ge    2f
    add     x4, x19, #8
    ldrb    w5, [x4, x3]
    strb    w5, [x2, x3]
    add     x3, x3, #1
    b       1b
2:  mov     x3, #0
3:  cmp     x3, x22
    b.ge    4f
    add     x4, x20, #8
    ldrb    w5, [x4, x3]
    add     x6, x21, x3
    strb    w5, [x2, x6]
    add     x3, x3, #1
    b       3b
4:  add     x3, x21, x22
    strb    wzr, [x2, x3]
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_array_join: x0=arr x1=sep_ptr x2=sep_len -> x0=strptr
// null/undefined viram ""; profundidade limitada (ciclos).
js_array_join:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    mov     x19, x0                 // arr
    mov     x20, x1                 // sep ptr
    mov     x21, x2                 // sep len
    LDGW    w22, js_str_depth
    cmp     w22, #32
    b.lt    1f
    adrp    x0, js_msg_cycle
    add     x0, x0, :lo12:js_msg_cycle
    bl      js_runtime
    mov     x0, #0
    b       9f
1:  add     w22, w22, #1
    STGW    w22, js_str_depth
    adrp    x0, js_str_empty
    add     x0, x0, :lo12:js_str_empty
    bl      js_str_from_cstr
    mov     x23, x0                 // resultado
    cbz     x23, 8f
    mov     x24, #0                 // i
2:  ldr     x2, [x19]               // len (pode mudar? nao aqui)
    cmp     x24, x2
    b.ge    7f
    bl      js_step
    BERR    8f
    cbz     x24, 3f
    mov     x0, x20
    mov     x1, x21
    bl      js_str_from
    cbz     x0, 8f
    mov     x1, x0
    mov     x0, x23
    bl      js_str_concat
    mov     x23, x0
    cbz     x23, 8f
3:  ldr     x2, [x19, #16]          // elems
    add     x2, x2, x24, lsl #4
    ldp     x0, x1, [x2]            // elemento
    cmp     x0, #JS_UNDEF
    b.eq    6f
    cmp     x0, #JS_NULL
    b.eq    6f
    bl      js_to_string
    cbz     x0, 8f
    mov     x1, x0
    mov     x0, x23
    bl      js_str_concat
    mov     x23, x0
    cbz     x23, 8f
6:  add     x24, x24, #1
    b       2b
7:  mov     x0, x23
8:  LDGW    w22, js_str_depth
    sub     w22, w22, #1
    STGW    w22, js_str_depth
    cmp     x23, #0
    b.eq    9f
    BERR    9f
    mov     x0, x23
9:  ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_to_string: x0=tag x1=payload -> x0=strptr (0 se erro)
js_to_string:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    cmp     x19, #JS_STR
    b.ne    1f
    mov     x0, x20
    b       9f
1:  cmp     x19, #JS_UNDEF
    b.ne    2f
    adrp    x0, js_str_undefined
    add     x0, x0, :lo12:js_str_undefined
    bl      js_str_from_cstr
    b       9f
2:  cmp     x19, #JS_NULL
    b.ne    3f
    adrp    x0, js_str_null
    add     x0, x0, :lo12:js_str_null
    bl      js_str_from_cstr
    b       9f
3:  cmp     x19, #JS_BOOL
    b.ne    4f
    cbz     x20, 31f
    adrp    x0, js_str_true
    add     x0, x0, :lo12:js_str_true
    b       32f
31: adrp    x0, js_str_false
    add     x0, x0, :lo12:js_str_false
32: bl      js_str_from_cstr
    b       9f
4:  cmp     x19, #JS_NUM
    b.ne    5f
    sub     sp, sp, #80
    fmov    d0, x20
    mov     x0, sp
    bl      js_num_format
    mov     x1, x0
    mov     x0, sp
    bl      js_str_from
    add     sp, sp, #80
    b       9f
5:  cmp     x19, #JS_ARR
    b.ne    6f
    mov     x0, x20
    adrp    x1, js_str_comma
    add     x1, x1, :lo12:js_str_comma
    mov     x2, #1
    bl      js_array_join
    b       9f
6:  cmp     x19, #JS_OBJ
    b.ne    7f
    ldr     x23, [x20]              // kind
    cmp     x23, #JS_OBJ_DOC
    b.ne    61f
    adrp    x0, js_str_doc_obj
    add     x0, x0, :lo12:js_str_doc_obj
    b       65f
61: cmp     x23, #JS_OBJ_CONSOLE
    b.ne    62f
    adrp    x0, js_str_console_obj
    add     x0, x0, :lo12:js_str_console_obj
    b       65f
62: cmp     x23, #JS_OBJ_DATE
    b.ne    63f
    // Date: ms como numero (sem formatacao de calendario)
    ldr     x0, [x20, #32]          // ms (bits double) ver JB_DATE
    mov     x1, x0
    mov     x0, #JS_NUM
    bl      js_to_string
    b       9f
63: adrp    x0, js_str_obj_obj
    add     x0, x0, :lo12:js_str_obj_obj
65: bl      js_str_from_cstr
    b       9f
7:  cmp     x19, #JS_ELEM
    b.ne    8f
    adrp    x0, js_str_elem_obj
    add     x0, x0, :lo12:js_str_elem_obj
    bl      js_str_from_cstr
    b       9f
8:  adrp    x0, js_str_func_obj
    add     x0, x0, :lo12:js_str_func_obj     // func/builtin
    bl      js_str_from_cstr
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_to_number: x0=tag x1=payload -> d0
js_to_number:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    cmp     x19, #JS_NUM
    b.ne    1f
    fmov    d0, x20
    b       9f
1:  cmp     x19, #JS_BOOL
    b.ne    2f
    scvtf   d0, x20
    b       9f
2:  cmp     x19, #JS_NULL
    b.ne    3f
    fmov    d0, xzr
    b       9f
3:  cmp     x19, #JS_STR
    b.ne    4f
    add     x0, x20, #8
    ldr     x1, [x20]
    bl      js_str_to_number_full
    cbnz    w0, 9f
    b       8f
4:  cmp     x19, #JS_ARR
    b.ne    8f
    mov     x0, x19
    mov     x1, x20
    bl      js_to_string
    cbz     x0, 8f
    mov     x20, x0
    add     x0, x20, #8
    ldr     x1, [x20]
    bl      js_str_to_number_full
    cbnz    w0, 9f
8:  movz    x16, #0
    movk    x16, #32760, lsl #48
    fmov    d0, x16
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_to_int32: x0=tag x1=pay -> w0 (com sinal)
// js_to_uint32: idem sem sinal (mesmos bits)
js_to_int32:
js_to_uint32:
    stp     x29, x30, [sp, #-16]!
    bl      js_to_number
    fcmp    d0, d0
    b.vs    2f
    movz    x16, #0
    movk    x16, #32752, lsl #48
    fmov    d1, x16
    fabs    d2, d0
    fcmp    d2, d1
    b.eq    2f
    // d0 mod 2^32 (truncado para zero)
    movz    x16, #0
    movk    x16, #16880, lsl #48
    fmov    d1, x16                 // 2^32
    fdiv    d2, d0, d1
    frintz  d2, d2
    fmul    d2, d2, d1
    fsub    d0, d0, d2
    frintz  d0, d0
    fcvtzs  x0, d0
    mov     w0, w0                  // bits baixos
    ldp     x29, x30, [sp], #16
    ret
2:  mov     w0, #0
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// Igualdade e operadores binarios
// ============================================================
.equ OP_ADD, 1
.equ OP_SUB, 2
.equ OP_MUL, 3
.equ OP_DIV, 4
.equ OP_MOD, 5
.equ OP_POW, 6
.equ OP_EQ,  7
.equ OP_NE,  8
.equ OP_SEQ, 9
.equ OP_SNE, 10
.equ OP_LT,  11
.equ OP_LE,  12
.equ OP_GT,  13
.equ OP_GE,  14
.equ OP_BAND,15
.equ OP_BOR, 16
.equ OP_BXOR,17
.equ OP_SHL, 18
.equ OP_SHR, 19
.equ OP_USHR,20

// js_strict_eq: x0=ltag x1=lpay x2=rtag x3=rpay -> w0
js_strict_eq:
    cmp     x0, x2
    b.ne    2f
    cmp     x0, #JS_NUM
    b.ne    1f
    fmov    d0, x1
    fmov    d1, x3
    fcmp    d0, d1
    cset    w0, eq
    ret
1:  cmp     x0, #JS_STR
    b.ne    3f
    stp     x29, x30, [sp, #-16]!
    ldr     x4, [x1]
    ldr     x5, [x3]
    add     x0, x1, #8
    mov     x1, x4
    add     x2, x3, #8
    mov     x3, x5
    bl      js_name_eq
    ldp     x29, x30, [sp], #16
    ret
3:  cmp     x1, x3
    cset    w0, eq
    ret
2:  mov     w0, #0
    ret

// js_loose_eq: x0=ltag x1=lpay x2=rtag x3=rpay -> w0
js_loose_eq:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    cmp     x19, x21
    b.ne    1f
    mov     x0, x19
    mov     x1, x20
    mov     x2, x21
    mov     x3, x22
    bl      js_strict_eq
    b       9f
1:  // null == undefined
    cmp     x19, #JS_NULL
    b.eq    11f
    cmp     x19, #JS_UNDEF
    b.ne    12f
11: cmp     x21, #JS_NULL
    b.eq    19f
    cmp     x21, #JS_UNDEF
    b.eq    19f
    mov     w0, #0
    b       9f
19: mov     w0, #1
    b       9f
12: cmp     x21, #JS_NULL
    b.eq    18f
    cmp     x21, #JS_UNDEF
    b.ne    13f
18: mov     w0, #0
    b       9f
13: // bool -> numero
    cmp     x19, #JS_BOOL
    b.ne    14f
    mov     x19, #JS_NUM
    scvtf   d0, x20
    fmov    x20, d0
14: cmp     x21, #JS_BOOL
    b.ne    15f
    mov     x21, #JS_NUM
    scvtf   d0, x22
    fmov    x22, d0
15: // objeto/array/elem/funcao vs primitivo: via string
    cmp     x19, #JS_ARR
    b.lt    16f
    cmp     x21, #JS_ARR
    b.ge    17f                 // ambos objetos: identidade
    mov     x0, x19
    mov     x1, x20
    bl      js_to_string
    cbz     x0, 18b
    mov     x20, x0
    mov     x19, #JS_STR
    b       15b
16: cmp     x21, #JS_ARR
    b.lt    17f
    mov     x0, x21
    mov     x1, x22
    bl      js_to_string
    cbz     x0, 18b
    mov     x22, x0
    mov     x21, #JS_STR
    b       15b
17: // numero vs string: numerico; resto estrito
    cmp     x19, x21
    b.eq    171f
    mov     x0, x19
    mov     x1, x20
    bl      js_to_number
    str     d0, [sp, #-16]!
    mov     x0, x21
    mov     x1, x22
    bl      js_to_number
    ldr     d1, [sp], #16
    fcmp    d1, d0
    cset    w0, eq
    b       9f
171: mov     x0, x19
    mov     x1, x20
    mov     x2, x21
    mov     x3, x22
    bl      js_strict_eq
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_binop: w0=op x1=ltag x2=lpay x3=rtag x4=rpay -> valor
js_binop:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    mov     w19, w0                 // op
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    cmp     w19, #OP_ADD
    b.ne    .Lbo_not_add
    // + : string se algum for string/objeto-ish
    cmp     x20, #JS_STR
    b.eq    .Lbo_concat
    cmp     x22, #JS_STR
    b.eq    .Lbo_concat
    cmp     x20, #JS_ARR
    b.ge    .Lbo_concat
    cmp     x22, #JS_ARR
    b.ge    .Lbo_concat
    b       .Lbo_numeric
.Lbo_concat:
    mov     x0, x20
    mov     x1, x21
    bl      js_to_string
    cbz     x0, .Lbo_err
    mov     x24, x0
    mov     x0, x22
    mov     x1, x23
    bl      js_to_string
    cbz     x0, .Lbo_err
    mov     x1, x0
    mov     x0, x24
    bl      js_str_concat
    cbz     x0, .Lbo_err
    mov     x1, x0
    mov     x0, #JS_STR
    b       .Lbo_ret
.Lbo_not_add:
    cmp     w19, #OP_EQ
    b.lt    .Lbo_numeric
    cmp     w19, #OP_SNE
    b.gt    .Lbo_rel
    // igualdade
    mov     x0, x20
    mov     x1, x21
    mov     x2, x22
    mov     x3, x23
    cmp     w19, #OP_SEQ
    b.ge    1f
    bl      js_loose_eq
    b       2f
1:  bl      js_strict_eq
2:  cmp     w19, #OP_NE
    b.eq    3f
    cmp     w19, #OP_SNE
    b.ne    4f
3:  eor     w0, w0, #1
4:  bl      js_bool_val
    b       .Lbo_ret
.Lbo_rel:
    cmp     w19, #OP_GE
    b.gt    .Lbo_bitwise
    cmp     x20, #JS_STR
    b.ne    .Lbo_rel_num
    cmp     x22, #JS_STR
    b.ne    .Lbo_rel_num
    // lexicografico por bytes
    ldr     x2, [x21]
    ldr     x3, [x23]
    mov     x4, #0
1:  cmp     x4, x2
    b.ge    2f
    cmp     x4, x3
    b.ge    2f
    add     x5, x21, #8
    ldrb    w6, [x5, x4]
    add     x5, x23, #8
    ldrb    w7, [x5, x4]
    cmp     w6, w7
    b.lt    .Lbo_str_lt
    b.gt    .Lbo_str_gt
    add     x4, x4, #1
    b       1b
2:  cmp     x2, x3
    b.lt    .Lbo_str_lt
    b.gt    .Lbo_str_gt
    mov     w24, #0                 // igual
    b       .Lbo_str_done
.Lbo_str_lt:
    mov     w24, #-1
    b       .Lbo_str_done
.Lbo_str_gt:
    mov     w24, #1
.Lbo_str_done:
    cmp     w19, #OP_LT
    b.ne    3f
    cmp     w24, #0
    cset    w0, lt
    b       7f
3:  cmp     w19, #OP_LE
    b.ne    4f
    cmp     w24, #0
    cset    w0, le
    b       7f
4:  cmp     w19, #OP_GT
    b.ne    5f
    cmp     w24, #0
    cset    w0, gt
    b       7f
5:  cmp     w24, #0
    cset    w0, ge
7:  bl      js_bool_val
    b       .Lbo_ret
.Lbo_rel_num:
    mov     x0, x20
    mov     x1, x21
    bl      js_to_number
    str     d0, [sp, #-16]!
    mov     x0, x22
    mov     x1, x23
    bl      js_to_number
    fmov    d1, d0
    ldr     d0, [sp], #16
    fcmp    d0, d1
    b.vs    .Lbo_false              // NaN: tudo falso
    cset    w9, lt
    cset    w10, le
    cset    w11, gt
    cset    w12, ge
    cmp     w19, #OP_LT
    b.ne    3f
    mov     w0, w9
    b       7f
3:  cmp     w19, #OP_LE
    b.ne    4f
    mov     w0, w10
    b       7f
4:  cmp     w19, #OP_GT
    b.ne    5f
    mov     w0, w11
    b       7f
5:  mov     w0, w12
7:  bl      js_bool_val
    b       .Lbo_ret
.Lbo_false:
    mov     w0, #0
    bl      js_bool_val
    b       .Lbo_ret
.Lbo_bitwise:
    mov     x0, x20
    mov     x1, x21
    bl      js_to_int32
    mov     w24, w0
    mov     x0, x22
    mov     x1, x23
    bl      js_to_int32
    // w24 = esquerdo, w0 = direito
    cmp     w19, #OP_BAND
    b.ne    1f
    and     w0, w24, w0
    b       8f
1:  cmp     w19, #OP_BOR
    b.ne    2f
    orr     w0, w24, w0
    b       8f
2:  cmp     w19, #OP_BXOR
    b.ne    3f
    eor     w0, w24, w0
    b       8f
3:  and     w0, w0, #31
    cmp     w19, #OP_SHL
    b.ne    4f
    lsl     w0, w24, w0
    b       8f
4:  cmp     w19, #OP_SHR
    b.ne    5f
    asr     w0, w24, w0
    b       8f
5:  lsr     w0, w24, w0             // >>> : resultado sem sinal
    ucvtf   d0, w0
    bl      js_num_val
    b       .Lbo_ret
8:  sxtw    x0, w0
    scvtf   d0, x0
    bl      js_num_val
    b       .Lbo_ret
.Lbo_numeric:
    mov     x0, x20
    mov     x1, x21
    bl      js_to_number
    str     d0, [sp, #-16]!
    mov     x0, x22
    mov     x1, x23
    bl      js_to_number
    fmov    d1, d0
    ldr     d0, [sp], #16
    cmp     w19, #OP_ADD
    b.ne    1f
    fadd    d0, d0, d1
    b       7f
1:  cmp     w19, #OP_SUB
    b.ne    2f
    fsub    d0, d0, d1
    b       7f
2:  cmp     w19, #OP_MUL
    b.ne    3f
    fmul    d0, d0, d1
    b       7f
3:  cmp     w19, #OP_DIV
    b.ne    4f
    fdiv    d0, d0, d1
    b       7f
4:  cmp     w19, #OP_MOD
    b.ne    5f
    // a % b = a - trunc(a/b)*b (NaN/inf propagam)
    fdiv    d2, d0, d1
    frintz  d2, d2
    fmul    d2, d2, d1
    fsub    d0, d0, d2
    b       7f
5:  bl      js_pow                  // OP_POW
7:  bl      js_num_val
    b       .Lbo_ret
.Lbo_err:
    RETUNDEF
.Lbo_ret:
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// Ambitos (variaveis) e objetos/arrays
// ============================================================
// js_runtime_name: x0=prefixo cstr x1=nome x2=len -> erro 2
// com "prefixo: nome" em js_err_buf.
js_runtime_name:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    adrp    x22, js_err_buf
    add     x22, x22, :lo12:js_err_buf
    mov     x0, x22
    mov     x1, #0
    mov     x2, x19
    bl      js_buf_puts
    mov     x1, x0
    mov     x0, x22
    adrp    x2, js_str_colon_space
    add     x2, x2, :lo12:js_str_colon_space
    bl      js_buf_puts
    // nome limitado a 64 bytes
    cmp     x21, #64
    b.le    1f
    mov     x21, #64
1:  mov     x1, x0
    mov     x0, x22
    mov     x2, x20
    mov     x3, x21
    bl      js_buf_putn
    strb    wzr, [x22, x0]
    mov     x0, x22
    bl      js_runtime
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_env_new: x0=pai -> x0=frame {pai,count,cap,entries} ou 0
js_env_new:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     x0, #32
    bl      js_alloc
    cbz     x0, 9f
    mov     x20, x0
    str     x19, [x20]
    mov     x0, #(8*40)
    bl      js_alloc
    cbz     x0, 9f
    str     x0, [x20, #24]
    mov     x0, #8
    str     x0, [x20, #16]
    mov     x0, x20
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_env_find_local: x0=frame x1=ptr x2=len -> x0=entry ou 0
js_env_find_local:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    ldr     x22, [x19, #8]          // count
    mov     x3, #0                  // i
1:  cmp     x3, x22
    b.ge    8f
    ldr     x4, [x19, #24]
    mov     x5, #40
    madd    x4, x3, x5, x4          // entry
    stp     x3, x4, [sp, #-16]!
    ldr     x0, [x4]
    ldr     x1, [x4, #8]
    mov     x2, x20
    mov     x3, x21
    bl      js_name_eq
    ldp     x3, x4, [sp], #16
    cbnz    w0, 7f
    add     x3, x3, #1
    b       1b
7:  mov     x0, x4
    b       9f
8:  mov     x0, #0
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_env_find: x0=frame x1=ptr x2=len -> x0=entry ou 0 (cadeia)
js_env_find:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
1:  cbz     x19, 8f
    mov     x0, x19
    mov     x1, x20
    mov     x2, x21
    bl      js_env_find_local
    cbnz    x0, 9f
    ldr     x19, [x19]              // pai
    b       1b
8:  mov     x0, #0
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_env_declare: x0=frame x1=ptr x2=len x3=tag x4=pay w5=flags
// (1=const) -> w0=1 ok. Redeclarar no mesmo ambito atualiza.
js_env_declare:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    mov     w24, w5
    mov     x0, x19
    mov     x1, x20
    mov     x2, x21
    bl      js_env_find_local
    cbnz    x0, 5f
    ldr     x2, [x19, #8]
    ldr     x3, [x19, #16]
    cmp     x2, x3
    b.lt    1f
    cmp     x3, #JS_MAX_VARS
    b.lt    11f
    adrp    x0, js_msg_too_many_vars
    add     x0, x0, :lo12:js_msg_too_many_vars
    bl      js_runtime
    mov     w0, #0
    b       9f
11: lsl     x3, x3, #1
    cmp     x3, #JS_MAX_VARS
    b.le    12f
    mov     x3, #JS_MAX_VARS
12: str     x3, [sp, #-16]!
    mov     x0, #40
    mul     x0, x0, x3
    bl      js_alloc
    ldr     x3, [sp], #16
    cbz     x0, 13f
    ldr     x4, [x19, #24]
    ldr     x2, [x19, #8]
    mov     x5, #5
    mul     x5, x5, x2
    mov     x6, #0
14: cmp     x6, x5
    b.ge    15f
    ldr     x7, [x4, x6, lsl #3]
    str     x7, [x0, x6, lsl #3]
    add     x6, x6, #1
    b       14b
15: str     x0, [x19, #24]
    str     x3, [x19, #16]
    ldr     x2, [x19, #8]
    b       1f
13: mov     w0, #0
    b       9f
1:  ldr     x4, [x19, #24]
    mov     x5, #40
    madd    x0, x2, x5, x4
    add     x2, x2, #1
    str     x2, [x19, #8]
    str     x20, [x0]
    str     x21, [x0, #8]
5:  str     x22, [x0, #16]
    str     x23, [x0, #24]
    str     w24, [x0, #32]
    mov     w0, #1
9:  ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_var_get: x0=ptr x1=len -> valor (erro se nao definida;
// em modo skip devolve undefined sem erro)
js_var_get:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    LDGW    w2, js_skip
    cbnz    w2, 8f
    LDG     x0, js_env
    mov     x1, x19
    mov     x2, x20
    bl      js_env_find
    cbz     x0, 7f
    ldp     x0, x1, [x0, #16]
    b       9f
7:  adrp    x0, js_msg_not_defined
    add     x0, x0, :lo12:js_msg_not_defined
    mov     x1, x19
    mov     x2, x20
    bl      js_runtime_name
8:  RETUNDEF
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_var_exists: x0=ptr x1=len -> w0 (para typeof)
js_var_exists:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    LDG     x0, js_env
    mov     x1, x19
    mov     x2, x20
    bl      js_env_find
    cmp     x0, #0
    cset    w0, ne
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_var_set: x0=ptr x1=len x2=tag x3=pay -> w0=1 ok
// Nao declarada: cria no ambito global (sloppy, documentado).
js_var_set:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    LDGW    w2, js_skip
    cbz     w2, 1f
    mov     w0, #1
    b       9f
1:  LDG     x0, js_env
    mov     x1, x19
    mov     x2, x20
    bl      js_env_find
    cbz     x0, 5f
    ldr     w2, [x0, #32]
    tst     w2, #1
    b.eq    2f
    adrp    x0, js_msg_const
    add     x0, x0, :lo12:js_msg_const
    mov     x1, x19
    mov     x2, x20
    bl      js_runtime_name
    mov     w0, #0
    b       9f
2:  stp     x21, x22, [x0, #16]
    mov     w0, #1
    b       9f
5:  LDG     x0, js_global_env
    mov     x1, x19
    mov     x2, x20
    mov     x3, x21
    mov     x4, x22
    mov     w5, #0
    bl      js_env_declare
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_obj_new: w0=kind -> x0=obj {kind,count,cap,props,extra}
js_obj_new:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     w19, w0
    mov     x0, #40
    bl      js_alloc
    cbz     x0, 9f
    mov     x20, x0
    str     x19, [x20]
    mov     x0, #(16*32)
    bl      js_alloc
    cbz     x0, 9f
    str     x0, [x20, #24]
    mov     x0, #16
    str     x0, [x20, #16]
    mov     x0, x20
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_obj_find_prop: x0=obj x1=ptr x2=len -> x0=prop ou 0
js_obj_find_prop:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    ldr     x22, [x19, #8]
    mov     x3, #0
1:  cmp     x3, x22
    b.ge    8f
    ldr     x4, [x19, #24]
    add     x4, x4, x3, lsl #5      // prop 32 bytes
    stp     x3, x4, [sp, #-16]!
    ldr     x0, [x4]
    ldr     x1, [x4, #8]
    mov     x2, x20
    mov     x3, x21
    bl      js_name_eq
    ldp     x3, x4, [sp], #16
    cbnz    w0, 7f
    add     x3, x3, #1
    b       1b
7:  mov     x0, x4
    b       9f
8:  mov     x0, #0
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_obj_set_prop: x0=obj x1=ptr x2=len x3=tag x4=pay -> w0 ok
js_obj_set_prop:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    mov     x0, x19
    mov     x1, x20
    mov     x2, x21
    bl      js_obj_find_prop
    cbnz    x0, 5f
    ldr     x2, [x19, #8]           // count
    ldr     x3, [x19, #16]          // cap
    cmp     x2, x3
    b.lt    3f
    cmp     x3, #JS_MAX_PROPS
    b.lt    1f
    adrp    x0, js_msg_too_many_props
    add     x0, x0, :lo12:js_msg_too_many_props
    bl      js_runtime
    mov     w0, #0
    b       9f
1:  lsl     x24, x3, #1             // nova cap
    cmp     x24, #JS_MAX_PROPS
    b.le    11f
    mov     x24, #JS_MAX_PROPS
11: lsl     x0, x24, #5
    bl      js_alloc
    cbz     x0, 8f
    ldr     x4, [x19, #24]          // props velhas
    ldr     x2, [x19, #8]
    lsl     x2, x2, #2              // quads a copiar (count*4)
    mov     x5, #0
12: cmp     x5, x2
    b.ge    13f
    ldr     x6, [x4, x5, lsl #3]
    str     x6, [x0, x5, lsl #3]
    add     x5, x5, #1
    b       12b
13: str     x0, [x19, #24]
    str     x24, [x19, #16]
3:  ldr     x2, [x19, #8]
    ldr     x4, [x19, #24]
    add     x0, x4, x2, lsl #5
    add     x2, x2, #1
    str     x2, [x19, #8]
    str     x20, [x0]
    str     x21, [x0, #8]
5:  stp     x22, x23, [x0, #16]
    mov     w0, #1
    b       9f
8:  mov     w0, #0
9:  ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_arr_new: -> x0=arr {len,cap,elems}
js_arr_new:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x0, #24
    bl      js_alloc
    cbz     x0, 9f
    mov     x19, x0
    mov     x0, #(8*16)
    bl      js_alloc
    cbz     x0, 9f
    str     x0, [x19, #16]
    mov     x0, #8
    str     x0, [x19, #8]
    mov     x0, x19
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_arr_ensure: x0=arr x1=capacidade minima -> w0 ok
js_arr_ensure:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    ldr     x2, [x19, #8]
    cmp     x2, x20
    b.ge    7f
    mov     x21, x2
1:  cmp     x21, x20
    b.ge    2f
    lsl     x21, x21, #1
    mov     x3, #1048576
    cmp     x21, x3
    b.le    1b
    adrp    x0, js_msg_too_big
    add     x0, x0, :lo12:js_msg_too_big
    bl      js_runtime
    mov     w0, #0
    b       9f
2:  lsl     x0, x21, #4
    bl      js_alloc
    cbz     x0, 8f
    ldr     x4, [x19, #16]
    ldr     x2, [x19]               // len
    lsl     x2, x2, #1              // quads
    mov     x5, #0
3:  cmp     x5, x2
    b.ge    4f
    ldr     x6, [x4, x5, lsl #3]
    str     x6, [x0, x5, lsl #3]
    add     x5, x5, #1
    b       3b
4:  str     x0, [x19, #16]
    str     x21, [x19, #8]
7:  mov     w0, #1
    b       9f
8:  mov     w0, #0
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_arr_push: x0=arr x1=tag x2=pay -> w0 ok
js_arr_push:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    ldr     x1, [x19]
    add     x1, x1, #1
    mov     x0, x19
    bl      js_arr_ensure
    cbz     w0, 9f
    ldr     x2, [x19]
    ldr     x3, [x19, #16]
    add     x3, x3, x2, lsl #4
    stp     x20, x21, [x3]
    add     x2, x2, #1
    str     x2, [x19]
    mov     w0, #1
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_arr_set_idx: x0=arr x1=indice x2=tag x3=pay -> w0 ok
js_arr_set_idx:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    add     x1, x20, #1
    mov     x0, x19
    bl      js_arr_ensure
    cbz     w0, 9f
    ldr     x2, [x19]
    cmp     x20, x2
    b.lt    1f
    add     x2, x20, #1
    str     x2, [x19]               // buracos ficam undefined (arena zerada)
1:  ldr     x3, [x19, #16]
    add     x3, x3, x20, lsl #4
    stp     x21, x22, [x3]
    mov     w0, #1
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_builtin_val: w0=id x1=recv_tag x2=recv_pay -> valor
js_builtin_val:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     w19, w0
    mov     x20, x1
    mov     x21, x2
    mov     x0, #24
    bl      js_alloc
    cbz     x0, 8f
    str     x19, [x0]
    stp     x20, x21, [x0, #8]
    mov     x1, x0
    mov     x0, #JS_BUILTIN
    b       9f
8:  RETUNDEF
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_name_is: x0=ptr x1=len x2=cstr -> w0 (nome == literal)
js_name_is:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x0, x2
    bl      js_strlen
    mov     x3, x0
    mov     x2, x21
    mov     x0, x19
    mov     x1, x20
    bl      js_name_eq
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// DOM (gancho do hospedeiro ou tabela interna)
// ============================================================
// js_elem_entry: x0=handle -> x0=entry ou 0 (cria se houver vaga)
// entry: {handle, id_ptr, id_len, text_strptr, html_strptr}
js_elem_entry:
    adrp    x2, js_elem_table
    add     x2, x2, :lo12:js_elem_table
    LDGW    w3, js_elem_count
    mov     x4, #0
1:  cmp     x4, x3
    b.ge    2f
    mov     x5, #40
    madd    x6, x4, x5, x2
    ldr     x7, [x6]
    cmp     x7, x0
    b.eq    3f
    add     x4, x4, #1
    b       1b
2:  cmp     x3, #JS_MAX_ELEMS
    b.ge    4f
    mov     x5, #40
    madd    x6, x3, x5, x2
    str     x0, [x6]
    str     xzr, [x6, #8]
    str     xzr, [x6, #16]
    str     xzr, [x6, #24]
    str     xzr, [x6, #32]
    add     w3, w3, #1
    STGW    w3, js_elem_count
    mov     x0, x6
    ret
3:  mov     x0, x6
    ret
4:  mov     x0, #0
    ret

// js_dom_get_title: -> x0=strptr
js_dom_get_title:
    stp     x29, x30, [sp, #-16]!
    LDG     x9, js_dom_hook
    cbz     x9, 2f
    mov     w0, #0
    adrp    x1, js_dom_scratch
    add     x1, x1, :lo12:js_dom_scratch
    mov     w2, #8192
    blr     x9
    cmp     w0, #0
    b.lt    3f
    cmp     w0, #8192
    b.le    1f
    mov     w0, #8192
1:  mov     x1, x0
    adrp    x0, js_dom_scratch
    add     x0, x0, :lo12:js_dom_scratch
    bl      js_str_from
    b       9f
2:  adrp    x0, js_title_buf
    add     x0, x0, :lo12:js_title_buf
    LDGW    w1, js_title_len
    bl      js_str_from
    b       9f
3:  adrp    x0, js_str_empty
    add     x0, x0, :lo12:js_str_empty
    bl      js_str_from_cstr
9:  ldp     x29, x30, [sp], #16
    ret

// js_dom_set_title: x0=ptr x1=len
js_dom_set_title:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    // guardar sempre na copia interna (js_title_buf)
    cmp     x20, #255
    b.le    1f
    mov     x20, #255
1:  adrp    x2, js_title_buf
    add     x2, x2, :lo12:js_title_buf
    mov     x3, #0
2:  cmp     x3, x20
    b.ge    3f
    ldrb    w4, [x19, x3]
    strb    w4, [x2, x3]
    add     x3, x3, #1
    b       2b
3:  strb    wzr, [x2, x20]
    STGW    w20, js_title_len
    LDG     x9, js_dom_hook
    cbz     x9, 9f
    mov     w0, #1
    mov     x1, x19
    mov     x2, x20
    blr     x9
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_dom_get_elem_text: x0=handle w1=op(3 texto,5 html) -> strptr
js_dom_get_elem_text:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     w20, w1
    LDG     x9, js_dom_hook
    cbz     x9, 2f
    mov     w0, w20
    mov     x1, x19
    adrp    x2, js_dom_scratch
    add     x2, x2, :lo12:js_dom_scratch
    mov     w3, #8192
    blr     x9
    cmp     w0, #0
    b.lt    3f
    cmp     w0, #8192
    b.le    1f
    mov     w0, #8192
1:  mov     x1, x0
    adrp    x0, js_dom_scratch
    add     x0, x0, :lo12:js_dom_scratch
    bl      js_str_from
    b       9f
2:  mov     x0, x19
    bl      js_elem_entry
    cbz     x0, 3f
    cmp     w20, #3
    b.ne    21f
    ldr     x0, [x0, #24]
    b       22f
21: ldr     x0, [x0, #32]
22: cbnz    x0, 9f
3:  adrp    x0, js_str_empty
    add     x0, x0, :lo12:js_str_empty
    bl      js_str_from_cstr
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_dom_set_elem_text: x0=handle w1=op(4 texto,6 html)
//                       x2=ptr x3=len
js_dom_set_elem_text:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    mov     x22, x3
    LDG     x9, js_dom_hook
    cbz     x9, 2f
    mov     w0, w20
    mov     x1, x19
    mov     x2, x21
    mov     x3, x22
    blr     x9
    b       9f
2:  mov     x0, x21
    mov     x1, x22
    bl      js_str_from
    cbz     x0, 9f
    mov     x21, x0
    mov     x0, x19
    bl      js_elem_entry
    cbz     x0, 9f
    cmp     w20, #4
    b.ne    21f
    str     x21, [x0, #24]
    b       9f
21: str     x21, [x0, #32]
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_dom_get_element: x0=id_ptr x1=id_len -> valor elem ou null
js_dom_get_element:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    LDG     x9, js_dom_hook
    cbz     x9, 3f
    mov     w0, #2
    mov     x1, x19
    mov     x2, x20
    blr     x9
    cmp     w0, #0
    b.lt    8f
    mov     x21, x0                 // handle
    bl      js_elem_entry           // x0=handle -> entry
    cbz     x0, 7f
    str     x19, [x0, #8]           // id para elem.id
    str     x20, [x0, #16]
7:  mov     x1, x21
    mov     x0, #JS_ELEM
    b       9f
3:  // tabela interna: procurar por id, criar se nao existir
    adrp    x2, js_elem_table
    add     x2, x2, :lo12:js_elem_table
    LDGW    w3, js_elem_count
    mov     x4, #0
31: cmp     x4, x3
    b.ge    35f
    mov     x5, #40
    madd    x6, x4, x5, x2
    stp     x3, x4, [sp, #-16]!
    stp     x6, x2, [sp, #-16]!
    ldr     x0, [x6, #8]
    ldr     x1, [x6, #16]
    mov     x2, x19
    mov     x3, x20
    bl      js_name_eq
    ldp     x6, x2, [sp], #16
    ldp     x3, x4, [sp], #16
    cbnz    w0, 34f
    add     x4, x4, #1
    b       31b
34: ldr     x1, [x6]                // handle existente
    mov     x0, #JS_ELEM
    b       9f
35: cmp     x3, #JS_MAX_ELEMS
    b.ge    8f
    mov     x0, x3                  // handle = indice
    str     x3, [sp, #-16]!
    bl      js_elem_entry
    ldr     x3, [sp], #16
    cbz     x0, 8f
    str     x19, [x0, #8]
    str     x20, [x0, #16]
    mov     x1, x3
    mov     x0, #JS_ELEM
    b       9f
8:  mov     x0, #JS_NULL
    mov     x1, #0
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// Macros locais: x19=tag x20=pay x21=nome_ptr x22=nome_len
.macro NAMEIS lit, lbl
    mov     x0, x21
    mov     x1, x22
    adrp    x2, \lit
    add     x2, x2, :lo12:\lit
    bl      js_name_is
    cbnz    w0, \lbl
.endm
.macro BUILTIN_RET id, retlbl
    mov     w0, #\id
    mov     x1, x19
    mov     x2, x20
    bl      js_builtin_val
    b       \retlbl
.endm

// js_get_prop: x0=tag x1=pay x2=nome_ptr x3=nome_len -> valor
js_get_prop:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    LDGW    w2, js_skip
    cbnz    w2, .Lgp_undef
    cmp     x19, #JS_NULL
    b.eq    .Lgp_null_err
    cmp     x19, #JS_UNDEF
    b.eq    .Lgp_null_err
    cmp     x19, #JS_OBJ
    b.eq    .Lgp_obj
    cmp     x19, #JS_ARR
    b.eq    .Lgp_arr
    cmp     x19, #JS_STR
    b.eq    .Lgp_str
    cmp     x19, #JS_ELEM
    b.eq    .Lgp_elem
    cmp     x19, #JS_BUILTIN
    b.eq    .Lgp_builtin
    cmp     x19, #JS_FUNC
    b.ne    .Lgp_tostring
    NAMEIS  js_name_length, .Lgp_func_len
    NAMEIS  js_name_name, .Lgp_func_name
    b       .Lgp_tostring
.Lgp_func_len:
    ldr     x0, [x20, #24]          // nparams
    scvtf   d0, x0
    bl      js_num_val
    b       .Lgp_ret
.Lgp_func_name:
    ldr     x0, [x20]
    ldr     x1, [x20, #8]
    bl      js_str_val
    b       .Lgp_ret
.Lgp_builtin:
    ldr     x23, [x20]              // id do builtin recetor
    cmp     x23, #JB_ARRAY
    b.ne    1f
    NAMEIS  js_name_isArray, .Lgp_isarray
1:  cmp     x23, #JB_OBJECT
    b.ne    2f
    NAMEIS  js_name_keys, .Lgp_keys
    NAMEIS  js_name_values, .Lgp_values
    NAMEIS  js_name_entries, .Lgp_entries
2:  cmp     x23, #JB_DATE
    b.ne    3f
    NAMEIS  js_name_now, .Lgp_datenow
3:  cmp     x23, #JB_STRING
    b.ne    .Lgp_tostring
    NAMEIS  js_name_fromCharCode, .Lgp_fromchar
    b       .Lgp_tostring
.Lgp_isarray: BUILTIN_RET JB_ISARRAY, .Lgp_ret
.Lgp_keys: BUILTIN_RET JB_KEYS, .Lgp_ret
.Lgp_values: BUILTIN_RET JB_VALUES, .Lgp_ret
.Lgp_entries: BUILTIN_RET JB_ENTRIES, .Lgp_ret
.Lgp_datenow: BUILTIN_RET JB_DATE_NOW, .Lgp_ret
.Lgp_fromchar: BUILTIN_RET JB_FROMCHARCODE, .Lgp_ret
.Lgp_tostring:
    cmp     x19, #JS_NUM
    b.ne    1f
    NAMEIS  js_name_toFixed, .Lgp_tofixed
1:  NAMEIS  js_name_toString, .Lgp_ts
    b       .Lgp_undef
.Lgp_ts:
    BUILTIN_RET JB_TOSTRING, .Lgp_ret
.Lgp_tofixed:
    BUILTIN_RET JB_TOFIXED, .Lgp_ret
.Lgp_obj:
    ldr     x23, [x20]              // kind
    cmp     x23, #JS_OBJ_DOC
    b.ne    1f
    NAMEIS  js_name_title, .Lgp_title
    NAMEIS  js_name_getElementById, .Lgp_getelem
1:  cmp     x23, #JS_OBJ_CONSOLE
    b.ne    2f
    NAMEIS  js_name_log, .Lgp_log
    NAMEIS  js_name_error, .Lgp_log
    NAMEIS  js_name_warn, .Lgp_log
    NAMEIS  js_name_info, .Lgp_log
2:  cmp     x23, #JS_OBJ_MATH
    b.ne    3f
    NAMEIS  js_name_PI, .Lgp_pi
    NAMEIS  js_name_E, .Lgp_e
    NAMEIS  js_name_floor, .Lgp_mfloor
    NAMEIS  js_name_ceil, .Lgp_mceil
    NAMEIS  js_name_round, .Lgp_mround
    NAMEIS  js_name_abs, .Lgp_mabs
    NAMEIS  js_name_max, .Lgp_mmax
    NAMEIS  js_name_min, .Lgp_mmin
    NAMEIS  js_name_sqrt, .Lgp_msqrt
    NAMEIS  js_name_pow, .Lgp_mpow
    NAMEIS  js_name_random, .Lgp_mrandom
    NAMEIS  js_name_log, .Lgp_mlog
    NAMEIS  js_name_exp, .Lgp_mexp
    NAMEIS  js_name_sign, .Lgp_msign
    NAMEIS  js_name_trunc, .Lgp_mtrunc
3:  cmp     x23, #JS_OBJ_JSON
    b.ne    4f
    NAMEIS  js_name_stringify, .Lgp_json_s
    NAMEIS  js_name_parse, .Lgp_json_p
4:  cmp     x23, #JS_OBJ_DATE
    b.ne    5f
    NAMEIS  js_name_getTime, .Lgp_gettime
5:  mov     x0, x20
    mov     x1, x21
    mov     x2, x22
    bl      js_obj_find_prop
    cbz     x0, .Lgp_hasown
    ldp     x0, x1, [x0, #16]
    b       .Lgp_ret
.Lgp_title:
    bl      js_dom_get_title
    cbz     x0, .Lgp_undef
    mov     x1, x0
    mov     x0, #JS_STR
    b       .Lgp_ret
.Lgp_getelem:
    BUILTIN_RET JB_GETELEM, .Lgp_ret
.Lgp_log:
    BUILTIN_RET JB_LOG, .Lgp_ret
.Lgp_pi:
    movz    x16, #11544
    movk    x16, #21572, lsl #16
    movk    x16, #8699, lsl #32
    movk    x16, #16393, lsl #48
    fmov    d0, x16
    bl      js_num_val
    b       .Lgp_ret
.Lgp_e:
    movz    x16, #22377
    movk    x16, #35604, lsl #16
    movk    x16, #48906, lsl #32
    movk    x16, #16389, lsl #48
    fmov    d0, x16
    bl      js_num_val
    b       .Lgp_ret
.Lgp_mfloor: BUILTIN_RET JB_MFLOOR, .Lgp_ret
.Lgp_mceil:  BUILTIN_RET JB_MCEIL, .Lgp_ret
.Lgp_mround: BUILTIN_RET JB_MROUND, .Lgp_ret
.Lgp_mabs:   BUILTIN_RET JB_MABS, .Lgp_ret
.Lgp_mmax:   BUILTIN_RET JB_MMAX, .Lgp_ret
.Lgp_mmin:   BUILTIN_RET JB_MMIN, .Lgp_ret
.Lgp_msqrt:  BUILTIN_RET JB_MSQRT, .Lgp_ret
.Lgp_mpow:   BUILTIN_RET JB_MPOW, .Lgp_ret
.Lgp_mrandom: BUILTIN_RET JB_MRANDOM, .Lgp_ret
.Lgp_mlog:   BUILTIN_RET JB_MLOG, .Lgp_ret
.Lgp_mexp:   BUILTIN_RET JB_MEXP, .Lgp_ret
.Lgp_msign:  BUILTIN_RET JB_MSIGN, .Lgp_ret
.Lgp_mtrunc: BUILTIN_RET JB_MTRUNC, .Lgp_ret
.Lgp_json_s: BUILTIN_RET JB_JSON_STRINGIFY, .Lgp_ret
.Lgp_json_p: BUILTIN_RET JB_JSON_PARSE, .Lgp_ret
.Lgp_gettime: BUILTIN_RET JB_DATE_GETTIME, .Lgp_ret
.Lgp_arr:
    NAMEIS  js_name_length, .Lgp_arr_len
    NAMEIS  js_name_push, .Lgp_arr_push
    NAMEIS  js_name_pop, .Lgp_arr_pop
    NAMEIS  js_name_join, .Lgp_arr_join
    NAMEIS  js_name_indexOf, .Lgp_arr_indexof
    NAMEIS  js_name_includes, .Lgp_arr_includes
    NAMEIS  js_name_slice, .Lgp_arr_slice
    NAMEIS  js_name_concat, .Lgp_arr_concat
    NAMEIS  js_name_map, .Lgp_arr_map
    NAMEIS  js_name_filter, .Lgp_arr_filter
    NAMEIS  js_name_forEach, .Lgp_arr_foreach
    NAMEIS  js_name_find, .Lgp_arr_find
    NAMEIS  js_name_some, .Lgp_arr_some
    NAMEIS  js_name_every, .Lgp_arr_every
    NAMEIS  js_name_reduce, .Lgp_arr_reduce
    b       .Lgp_hasown
.Lgp_arr_len:
    ldr     x0, [x20]
    scvtf   d0, x0
    bl      js_num_val
    b       .Lgp_ret
.Lgp_arr_push: BUILTIN_RET JB_ARR_PUSH, .Lgp_ret
.Lgp_arr_pop: BUILTIN_RET JB_ARR_POP, .Lgp_ret
.Lgp_arr_join: BUILTIN_RET JB_ARR_JOIN, .Lgp_ret
.Lgp_arr_indexof: BUILTIN_RET JB_ARR_INDEXOF, .Lgp_ret
.Lgp_arr_includes: BUILTIN_RET JB_ARR_INCLUDES, .Lgp_ret
.Lgp_arr_slice: BUILTIN_RET JB_ARR_SLICE, .Lgp_ret
.Lgp_arr_concat: BUILTIN_RET JB_ARR_CONCAT, .Lgp_ret
.Lgp_arr_map: BUILTIN_RET JB_ARR_MAP, .Lgp_ret
.Lgp_arr_filter: BUILTIN_RET JB_ARR_FILTER, .Lgp_ret
.Lgp_arr_foreach: BUILTIN_RET JB_ARR_FOREACH, .Lgp_ret
.Lgp_arr_find: BUILTIN_RET JB_ARR_FIND, .Lgp_ret
.Lgp_arr_some: BUILTIN_RET JB_ARR_SOME, .Lgp_ret
.Lgp_arr_every: BUILTIN_RET JB_ARR_EVERY, .Lgp_ret
.Lgp_arr_reduce: BUILTIN_RET JB_ARR_REDUCE, .Lgp_ret
.Lgp_str:
    NAMEIS  js_name_length, .Lgp_str_len
    NAMEIS  js_name_charAt, .Lgp_str_charat
    NAMEIS  js_name_indexOf, .Lgp_str_indexof
    NAMEIS  js_name_includes, .Lgp_str_includes
    NAMEIS  js_name_slice, .Lgp_str_slice
    NAMEIS  js_name_substring, .Lgp_str_slice
    NAMEIS  js_name_toUpperCase, .Lgp_str_upper
    NAMEIS  js_name_toLowerCase, .Lgp_str_lower
    NAMEIS  js_name_trim, .Lgp_str_trim
    NAMEIS  js_name_split, .Lgp_str_split
    NAMEIS  js_name_replace, .Lgp_str_replace
    NAMEIS  js_name_repeat, .Lgp_str_repeat
    NAMEIS  js_name_startsWith, .Lgp_str_starts
    NAMEIS  js_name_endsWith, .Lgp_str_ends
    // indice numerico como nome: "0", "12"
    mov     x0, x21
    mov     x1, x22
    bl      js_name_to_index
    cmp     x0, #0
    b.lt    .Lgp_hasown
    b       .Lgp_str_at              // x0=indice
.Lgp_str_len:
    ldr     x0, [x20]
    scvtf   d0, x0
    bl      js_num_val
    b       .Lgp_ret
.Lgp_str_charat: BUILTIN_RET JB_STR_CHARAT, .Lgp_ret
.Lgp_str_indexof: BUILTIN_RET JB_STR_INDEXOF, .Lgp_ret
.Lgp_str_includes: BUILTIN_RET JB_STR_INCLUDES, .Lgp_ret
.Lgp_str_slice: BUILTIN_RET JB_STR_SLICE, .Lgp_ret
.Lgp_str_upper: BUILTIN_RET JB_STR_UPPER, .Lgp_ret
.Lgp_str_lower: BUILTIN_RET JB_STR_LOWER, .Lgp_ret
.Lgp_str_trim: BUILTIN_RET JB_STR_TRIM, .Lgp_ret
.Lgp_str_split: BUILTIN_RET JB_STR_SPLIT, .Lgp_ret
.Lgp_str_replace: BUILTIN_RET JB_STR_REPLACE, .Lgp_ret
.Lgp_str_repeat: BUILTIN_RET JB_STR_REPEAT, .Lgp_ret
.Lgp_str_starts: BUILTIN_RET JB_STR_STARTS, .Lgp_ret
.Lgp_str_ends: BUILTIN_RET JB_STR_ENDS, .Lgp_ret
.Lgp_str_at:
    ldr     x2, [x20]
    cmp     x0, x2
    b.ge    .Lgp_undef
    add     x2, x20, #8
    add     x0, x2, x0
    mov     x1, #1
    bl      js_str_val
    b       .Lgp_ret
.Lgp_elem:
    NAMEIS  js_name_textContent, .Lgp_elem_text
    NAMEIS  js_name_innerHTML, .Lgp_elem_html
    NAMEIS  js_name_id, .Lgp_elem_id
    b       .Lgp_tostring
.Lgp_elem_text:
    mov     x0, x20
    mov     w1, #3
    bl      js_dom_get_elem_text
    cbz     x0, .Lgp_undef
    mov     x1, x0
    mov     x0, #JS_STR
    b       .Lgp_ret
.Lgp_elem_html:
    mov     x0, x20
    mov     w1, #5
    bl      js_dom_get_elem_text
    cbz     x0, .Lgp_undef
    mov     x1, x0
    mov     x0, #JS_STR
    b       .Lgp_ret
.Lgp_elem_id:
    mov     x0, x20
    bl      js_elem_entry
    cbz     x0, .Lgp_empty_str
    ldr     x2, [x0, #16]
    cbz     x2, .Lgp_empty_str
    ldr     x0, [x0, #8]
    mov     x1, x2
    bl      js_str_val
    b       .Lgp_ret
.Lgp_empty_str:
    adrp    x0, js_str_empty
    add     x0, x0, :lo12:js_str_empty
    bl      js_cstr_val
    b       .Lgp_ret
.Lgp_hasown:
    NAMEIS  js_name_hasOwnProperty, .Lgp_ho
    b       .Lgp_tostring
.Lgp_ho:
    BUILTIN_RET JB_HASOWN, .Lgp_ret
.Lgp_null_err:
    adrp    x0, js_msg_null_prop
    add     x0, x0, :lo12:js_msg_null_prop
    mov     x1, x21
    mov     x2, x22
    bl      js_runtime_name
.Lgp_undef:
    RETUNDEF
.Lgp_ret:
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_name_to_index: x0=ptr x1=len -> x0=indice ou -1
// (so digitos, sem zeros a esquerda exceto "0")
js_name_to_index:
    cbz     x1, 8f
    cmp     x1, #10
    b.gt    8f
    cmp     x1, #1
    b.eq    1f
    ldrb    w2, [x0]
    cmp     w2, #'0'
    b.eq    8f
1:  mov     x2, #0                  // valor
    mov     x3, #0                  // i
2:  cmp     x3, x1
    b.ge    7f
    ldrb    w4, [x0, x3]
    sub     w5, w4, #'0'
    cmp     w5, #9
    b.hi    8f
    mov     x6, #10
    madd    x2, x2, x6, x5
    add     x3, x3, #1
    b       2b
7:  mov     x0, x2
    ret
8:  mov     x0, #-1
    ret

// js_set_prop: x0=tag x1=pay x2=nome_ptr x3=nome_len
//              x4=vtag x5=vpay -> w0=1 ok
js_set_prop:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    mov     x24, x5
    LDGW    w2, js_skip
    cbnz    w2, .Lsp_ok
    cmp     x19, #JS_NULL
    b.eq    .Lsp_null_err
    cmp     x19, #JS_UNDEF
    b.eq    .Lsp_null_err
    cmp     x19, #JS_OBJ
    b.eq    .Lsp_obj
    cmp     x19, #JS_ARR
    b.eq    .Lsp_arr
    cmp     x19, #JS_ELEM
    b.eq    .Lsp_elem
    b       .Lsp_ok                  // primitivos: ignorar (sloppy)
.Lsp_obj:
    ldr     x2, [x20]
    cmp     x2, #JS_OBJ_DOC
    b.ne    1f
    NAMEIS  js_name_title, .Lsp_title
1:  mov     x0, x20
    mov     x1, x21
    mov     x2, x22
    mov     x3, x23
    mov     x4, x24
    bl      js_obj_set_prop
    b       .Lsp_ret
.Lsp_title:
    mov     x0, x23
    mov     x1, x24
    bl      js_to_string
    cbz     x0, .Lsp_fail
    mov     x2, x0
    add     x0, x2, #8
    ldr     x1, [x2]
    bl      js_dom_set_title
    b       .Lsp_ok
.Lsp_arr:
    NAMEIS  js_name_length, .Lsp_arr_len
    mov     x0, x21
    mov     x1, x22
    bl      js_name_to_index
    cmp     x0, #0
    b.lt    .Lsp_ok                 // arr.foo= : ignorado (limite)
    mov     x1, x0
    mov     x0, x20
    mov     x2, x23
    mov     x3, x24
    bl      js_arr_set_idx
    b       .Lsp_ret
.Lsp_arr_len:
    mov     x0, x23
    mov     x1, x24
    bl      js_to_number
    fcmp    d0, #0.0
    b.lt    .Lsp_ok
    mov     x16, #1048576
    scvtf   d1, x16
    fcmp    d0, d1
    b.gt    .Lsp_ok
    fcvtzs  x2, d0
    ldr     x3, [x20]
    cmp     x2, x3
    b.le    1f
    mov     x0, x20
    mov     x1, x2
    str     x2, [sp, #-16]!
    bl      js_arr_ensure
    ldr     x2, [sp], #16
    cbz     w0, .Lsp_fail
1:  str     x2, [x20]
    b       .Lsp_ok
.Lsp_elem:
    NAMEIS  js_name_textContent, .Lsp_elem_text
    NAMEIS  js_name_innerHTML, .Lsp_elem_html
    b       .Lsp_ok                  // id e outros: ignorar
.Lsp_elem_text:
    mov     w19, #4
    b       .Lsp_elem_set
.Lsp_elem_html:
    mov     w19, #6
.Lsp_elem_set:
    mov     x0, x23
    mov     x1, x24
    bl      js_to_string
    cbz     x0, .Lsp_fail
    mov     x2, x0
    mov     x0, x20                 // handle
    mov     w1, w19
    ldr     x3, [x2]
    add     x2, x2, #8
    bl      js_dom_set_elem_text
    b       .Lsp_ok
.Lsp_null_err:
    adrp    x0, js_msg_null_prop_set
    add     x0, x0, :lo12:js_msg_null_prop_set
    mov     x1, x21
    mov     x2, x22
    bl      js_runtime_name
.Lsp_fail:
    mov     w0, #0
    b       .Lsp_ret
.Lsp_ok:
    mov     w0, #1
.Lsp_ret:
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_key_to_name: x0=ktag x1=kpay -> x0=ptr x1=len (0 se erro)
// Chave de propriedade: string direta, resto via to_string.
js_key_to_name:
    stp     x29, x30, [sp, #-16]!
    cmp     x0, #JS_STR
    b.ne    1f
    mov     x0, x1
    ldr     x1, [x0]
    add     x0, x0, #8
    ldp     x29, x30, [sp], #16
    ret
1:  bl      js_to_string
    cbz     x0, 2f
    ldr     x1, [x0]
    add     x0, x0, #8
2:  ldp     x29, x30, [sp], #16
    ret

// js_get_index: x0=tag x1=pay x2=ktag x3=kpay -> valor
js_get_index:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    LDGW    w2, js_skip
    cbnz    w2, .Lgi_undef
    cmp     x21, #JS_NUM
    b.ne    .Lgi_name
    fmov    d0, x22
    frintz  d1, d0
    fcmp    d0, d1
    b.ne    .Lgi_name
    fcmp    d0, #0.0
    b.lt    .Lgi_name
    movz    x16, #65535
    movk    x16, #32767, lsl #16
    scvtf   d1, x16
    fcmp    d0, d1
    b.gt    .Lgi_name
    fcvtzs  x23, d0                 // indice
    cmp     x19, #JS_ARR
    b.ne    1f
    ldr     x2, [x20]
    cmp     x23, x2
    b.ge    .Lgi_undef
    ldr     x2, [x20, #16]
    add     x2, x2, x23, lsl #4
    ldp     x0, x1, [x2]
    b       .Lgi_ret
1:  cmp     x19, #JS_STR
    b.ne    .Lgi_name
    ldr     x2, [x20]
    cmp     x23, x2
    b.ge    .Lgi_undef
    add     x2, x20, #8
    add     x0, x2, x23
    mov     x1, #1
    bl      js_str_val
    b       .Lgi_ret
.Lgi_name:
    mov     x0, x21
    mov     x1, x22
    bl      js_key_to_name
    cbz     x0, .Lgi_undef
    mov     x2, x0
    mov     x3, x1
    mov     x0, x19
    mov     x1, x20
    bl      js_get_prop
    b       .Lgi_ret
.Lgi_undef:
    RETUNDEF
.Lgi_ret:
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_set_index: x0=tag x1=pay x2=ktag x3=kpay x4=vtag x5=vpay
//               -> w0 ok
js_set_index:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    mov     x24, x5
    LDGW    w2, js_skip
    cbnz    w2, .Lsi_ok
    cmp     x19, #JS_ARR
    b.ne    .Lsi_name
    cmp     x21, #JS_NUM
    b.ne    .Lsi_name
    fmov    d0, x22
    frintz  d1, d0
    fcmp    d0, d1
    b.ne    .Lsi_name
    fcmp    d0, #0.0
    b.lt    .Lsi_name
    movz    x16, #65535
    movk    x16, #15, lsl #16
    scvtf   d1, x16
    fcmp    d0, d1
    b.gt    .Lsi_name
    fcvtzs  x1, d0
    mov     x0, x20
    mov     x2, x23
    mov     x3, x24
    bl      js_arr_set_idx
    b       .Lsi_ret
.Lsi_name:
    mov     x0, x21
    mov     x1, x22
    bl      js_key_to_name
    cbz     x0, .Lsi_fail
    mov     x2, x0
    mov     x3, x1
    mov     x0, x19
    mov     x1, x20
    mov     x4, x23
    mov     x5, x24
    bl      js_set_prop
    b       .Lsi_ret
.Lsi_fail:
    mov     w0, #0
    b       .Lsi_ret
.Lsi_ok:
    mov     w0, #1
.Lsi_ret:
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// Lexer (sobre js_pos/js_end)
// ============================================================
js_is_space:
    cmp     w0, #' '
    b.eq    1f
    cmp     w0, #9
    b.eq    1f
    cmp     w0, #10
    b.eq    1f
    cmp     w0, #13
    b.eq    1f
    cmp     w0, #11
    b.eq    1f
    cmp     w0, #12
    b.eq    1f
    mov     w0, #0
    ret
1:  mov     w0, #1
    ret

js_is_ident_start:
    cmp     w0, #'A'
    b.lt    1f
    cmp     w0, #'Z'
    b.le    9f
1:  cmp     w0, #'a'
    b.lt    2f
    cmp     w0, #'z'
    b.le    9f
2:  cmp     w0, #'_'
    b.eq    9f
    cmp     w0, #'$'
    b.eq    9f
    cmp     w0, #128
    b.ge    9f                  // bytes UTF-8: leniente
    mov     w0, #0
    ret
9:  mov     w0, #1
    ret

js_is_ident_cont:
    cmp     w0, #'0'
    b.lt    js_is_ident_start
    cmp     w0, #'9'
    b.gt    js_is_ident_start
    mov     w0, #1
    ret

// js_skip_ws: espacos e comentarios // /* */
js_skip_ws:
    stp     x29, x30, [sp, #-16]!
    LDG     x9, js_pos
    LDG     x10, js_end
1:  cmp     x9, x10
    b.ge    9f
    ldrb    w0, [x9]
    str     x9, [sp, #-16]!
    str     x10, [sp, #-16]!
    bl      js_is_space
    ldr     x10, [sp], #16
    ldr     x9, [sp], #16
    cbz     w0, 2f
    add     x9, x9, #1
    b       1b
2:  ldrb    w0, [x9]
    cmp     w0, #'/'
    b.ne    9f
    add     x11, x9, #1
    cmp     x11, x10
    b.ge    9f
    ldrb    w0, [x11]
    cmp     w0, #'/'
    b.ne    3f
    add     x9, x9, #2
21: cmp     x9, x10
    b.ge    9f
    ldrb    w0, [x9]
    cmp     w0, #10
    b.eq    1b
    add     x9, x9, #1
    b       21b
3:  cmp     w0, #'*'
    b.ne    9f
    add     x9, x9, #2
31: add     x11, x9, #1
    cmp     x11, x10
    b.ge    32f
    ldrb    w0, [x9]
    cmp     w0, #'*'
    b.ne    33f
    ldrb    w0, [x11]
    cmp     w0, #'/'
    b.ne    33f
    add     x9, x9, #2
    b       1b
33: add     x9, x9, #1
    b       31b
32: STG     x9, js_pos
    adrp    x0, js_msg_comment
    add     x0, x0, :lo12:js_msg_comment
    bl      js_syntax
    LDG     x9, js_pos
9:  STG     x9, js_pos
    ldp     x29, x30, [sp], #16
    ret

// js_peek: -> w0 char apos espacos, 0 se EOF
js_peek:
    stp     x29, x30, [sp, #-16]!
    bl      js_skip_ws
    LDG     x9, js_pos
    LDG     x10, js_end
    cmp     x9, x10
    b.ge    1f
    ldrb    w0, [x9]
    ldp     x29, x30, [sp], #16
    ret
1:  mov     w0, #0
    ldp     x29, x30, [sp], #16
    ret

// js_char_at: w0=offset a partir de js_pos (sem saltar espacos)
//             -> w0 char ou 0
js_char_at:
    LDG     x9, js_pos
    add     x9, x9, x0
    LDG     x10, js_end
    cmp     x9, x10
    b.ge    1f
    ldrb    w0, [x9]
    ret
1:  mov     w0, #0
    ret

// js_advance: x0=n (consome n bytes)
js_advance:
    LDG     x9, js_pos
    add     x9, x9, x0
    STG     x9, js_pos
    ret

// js_eat: w0=char -> w0=1 se consumiu
js_eat:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     w19, w0
    bl      js_peek
    cmp     w0, w19
    b.ne    1f
    mov     x0, #1
    bl      js_advance
    mov     w0, #1
    b       9f
1:  mov     w0, #0
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_expect: w0=char x1=msg -> w0=1 ok (erro sintaxe se nao)
js_expect:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     w19, w0
    mov     x20, x1
    bl      js_eat
    cbnz    w0, 9f
    mov     x0, x20
    bl      js_syntax
    mov     w0, #0
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_starts_with: x0=cstr -> w0 (apos espacos, sem consumir)
js_starts_with:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    bl      js_skip_ws
    mov     x0, x19
    bl      js_strlen
    mov     x20, x0
    LDG     x9, js_pos
    LDG     x10, js_end
    sub     x10, x10, x9
    cmp     x10, x20
    b.lt    8f
    mov     x0, x9
    mov     x1, x20
    mov     x2, x19
    mov     x3, x20
    bl      js_name_eq
    b       9f
8:  mov     w0, #0
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_match_op: x0=cstr -> w0=1 se consumiu
js_match_op:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    bl      js_starts_with
    cbz     w0, 9f
    mov     x0, x19
    bl      js_strlen
    bl      js_advance
    mov     w0, #1
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_peek_kw: x0=cstr -> w0 (palavra-chave com fronteira)
js_peek_kw:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    bl      js_starts_with
    cbz     w0, 9f
    mov     x0, x19
    bl      js_strlen
    mov     x20, x0
    mov     w0, w20
    bl      js_char_at
    bl      js_is_ident_cont
    eor     w0, w0, #1
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_match_kw: x0=cstr -> w0=1 se consumiu
js_match_kw:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    bl      js_peek_kw
    cbz     w0, 9f
    mov     x0, x19
    bl      js_strlen
    bl      js_advance
    mov     w0, #1
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_parse_ident: -> x0=ptr x1=len (0 se nao houver)
js_parse_ident:
    stp     x29, x30, [sp, #-16]!
    bl      js_skip_ws
    LDG     x9, js_pos
    LDG     x10, js_end
    cmp     x9, x10
    b.ge    8f
    ldrb    w0, [x9]
    str     x9, [sp, #-16]!
    str     x10, [sp, #-16]!
    bl      js_is_ident_start
    ldr     x10, [sp], #16
    ldr     x9, [sp], #16
    cbz     w0, 8f
    mov     x11, x9
1:  cmp     x11, x10
    b.ge    2f
    ldrb    w0, [x11]
    str     x9, [sp, #-16]!
    str     x10, [sp, #-16]!
    str     x11, [sp, #-16]!
    bl      js_is_ident_cont
    ldr     x11, [sp], #16
    ldr     x10, [sp], #16
    ldr     x9, [sp], #16
    cbz     w0, 2f
    add     x11, x11, #1
    b       1b
2:  STG     x11, js_pos
    mov     x0, x9
    sub     x1, x11, x9
    ldp     x29, x30, [sp], #16
    ret
8:  mov     x0, x9
    mov     x1, #0
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// Lvalue (alvo de atribuicao): descritor global
// kind: 0 nenhum, 1 variavel, 2 propriedade, 3 indice
// ============================================================
js_lv_clear:
    STGW    wzr, js_lv_kind
    ret

// js_lv_get: -> valor do alvo atual
js_lv_get:
    stp     x29, x30, [sp, #-16]!
    LDGW    w2, js_lv_kind
    cmp     w2, #1
    b.ne    1f
    LDG     x0, js_lv_name_ptr
    LDG     x1, js_lv_name_len
    bl      js_var_get
    b       9f
1:  cmp     w2, #2
    b.ne    2f
    LDG     x0, js_lv_obj_tag
    LDG     x1, js_lv_obj_pay
    LDG     x2, js_lv_name_ptr
    LDG     x3, js_lv_name_len
    bl      js_get_prop
    b       9f
2:  cmp     w2, #3
    b.ne    8f
    LDG     x0, js_lv_obj_tag
    LDG     x1, js_lv_obj_pay
    LDG     x2, js_lv_key_tag
    LDG     x3, js_lv_key_pay
    bl      js_get_index
    b       9f
8:  RETUNDEF
9:  ldp     x29, x30, [sp], #16
    ret

// js_lv_set: x0=tag x1=pay -> w0 ok
js_lv_set:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    LDGW    w2, js_lv_kind
    cmp     w2, #1
    b.ne    1f
    LDG     x0, js_lv_name_ptr
    LDG     x1, js_lv_name_len
    mov     x2, x19
    mov     x3, x20
    bl      js_var_set
    b       9f
1:  cmp     w2, #2
    b.ne    2f
    LDG     x0, js_lv_obj_tag
    LDG     x1, js_lv_obj_pay
    LDG     x2, js_lv_name_ptr
    LDG     x3, js_lv_name_len
    mov     x4, x19
    mov     x5, x20
    bl      js_set_prop
    b       9f
2:  cmp     w2, #3
    b.ne    8f
    LDG     x0, js_lv_obj_tag
    LDG     x1, js_lv_obj_pay
    LDG     x2, js_lv_key_tag
    LDG     x3, js_lv_key_pay
    mov     x4, x19
    mov     x5, x20
    bl      js_set_index
    b       9f
8:  mov     w0, #0
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// Chamadas
// funcao: {nome_ptr, nome_len, params, nparams, corpo_pos,
//          src_end, src_base, env, this_tag, this_pay,
//          arrow, expr_body}  (96 bytes)
// ============================================================
// js_call_value: x0=tag x1=pay x2=this_tag x3=this_pay
//   x4=args(w5 pares) w5=nargs w6=is_new -> valor
js_call_value:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    stp     x25, x26, [sp, #-16]!
    sub     sp, sp, #128            // estado guardado
    mov     x19, x0                 // tag
    mov     x20, x1                 // pay (func/builtin)
    mov     x21, x2                 // this_tag
    mov     x22, x3                 // this_pay
    mov     x23, x4                 // args
    mov     w24, w5                 // nargs
    mov     w25, w6                 // is_new
    LDGW    w2, js_skip
    cbnz    w2, .Lcv_undef
    bl      js_step
    BERR    .Lcv_undef
    cmp     x19, #JS_BUILTIN
    b.ne    1f
    ldr     w0, [x20]               // id
    ldp     x1, x2, [x20, #8]       // recv
    mov     x3, x21
    mov     x4, x22
    mov     x5, x23
    mov     w6, w24
    mov     w7, w25
    bl      js_call_builtin
    b       .Lcv_ret
1:  cmp     x19, #JS_FUNC
    b.eq    2f
    adrp    x0, js_msg_not_function
    add     x0, x0, :lo12:js_msg_not_function
    bl      js_runtime
    b       .Lcv_undef
2:  cbz     w25, 21f
    ldr     x9, [x20, #80]          // arrow nao e construtor
    cbz     x9, 21f
    adrp    x0, js_msg_not_constructor
    add     x0, x0, :lo12:js_msg_not_constructor
    bl      js_runtime
    b       .Lcv_undef
21: LDGW    w2, js_call_depth
    LDGW    w3, js_call_depth_max
    cmp     w2, w3
    b.lt    3f
    adrp    x0, js_msg_stack
    add     x0, x0, :lo12:js_msg_stack
    bl      js_runtime
    b       .Lcv_undef
3:  add     w2, w2, #1
    STGW    w2, js_call_depth
    // novo ambito filho do ambiente capturado (closure)
    ldr     x0, [x20, #56]
    bl      js_env_new
    cbz     x0, .Lcv_depth_dec_undef
    mov     x26, x0                 // frame
    // nome da funcao visivel dentro dela (recursao)
    ldr     x2, [x20, #8]
    cbz     x2, 4f
    mov     x0, x26
    ldr     x1, [x20]
    mov     x3, #JS_FUNC
    mov     x4, x20
    mov     w5, #0
    bl      js_env_declare
4:  // ligar parametros
    ldr     x9, [x20, #24]          // nparams
    mov     x10, #0
41: cmp     x10, x9
    b.ge    5f
    ldr     x11, [x20, #16]         // params
    add     x11, x11, x10, lsl #4
    stp     x9, x10, [sp, #112]
    mov     x0, x26
    ldp     x1, x2, [x11]
    cmp     x10, x24
    b.ge    42f
    add     x12, x23, x10, lsl #4
    ldp     x3, x4, [x12]
    b       43f
42: mov     x3, #JS_UNDEF
    mov     x4, #0
43: mov     w5, #0
    bl      js_env_declare
    ldp     x9, x10, [sp, #112]
    add     x10, x10, #1
    b       41b
5:  // guardar estado do parser
    LDG     x9, js_src
    str     x9, [sp]
    LDG     x9, js_pos
    str     x9, [sp, #8]
    LDG     x9, js_end
    str     x9, [sp, #16]
    LDG     x9, js_env
    str     x9, [sp, #24]
    LDGW    w9, js_flow
    str     w9, [sp, #32]
    LDG     x9, js_ret_tag
    str     x9, [sp, #40]
    LDG     x9, js_ret_pay
    str     x9, [sp, #48]
    LDGW    w9, js_depth
    str     w9, [sp, #56]
    LDG     x9, js_this_tag
    str     x9, [sp, #64]
    LDG     x9, js_this_pay
    str     x9, [sp, #72]
    LDGW    w9, js_lv_kind
    str     w9, [sp, #80]
    // this: arrow captura; new cria objeto; senao o recebido
    ldr     x9, [x20, #80]          // arrow
    cbnz    x9, 51f
    cbz     w25, 52f
    mov     w0, #JS_OBJ_NORMAL
    bl      js_obj_new
    cbz     x0, .Lcv_restore_undef
    mov     x21, #JS_OBJ
    mov     x22, x0
    b       52f
51: ldp     x21, x22, [x20, #64]
52: STG     x21, js_this_tag
    STG     x22, js_this_pay
    str     x21, [sp, #88]          // this efetivo (para new)
    str     x22, [sp, #96]
    // instalar contexto da funcao
    ldr     x9, [x20, #48]
    STG     x9, js_src
    ldr     x9, [x20, #32]
    STG     x9, js_pos
    ldr     x9, [x20, #40]
    STG     x9, js_end
    STG     x26, js_env
    STGW    wzr, js_flow
    STGW    wzr, js_depth
    bl      js_lv_clear
    ldr     x9, [x20, #88]          // expr_body
    cbnz    x9, 53f
    mov     w0, #'}'
    mov     w1, #0
    bl      js_parse_statements
    BERR    54f
    BFLOW   54f
    mov     w0, #'}'
    bl      js_eat
    RETUNDEF
    b       54f
53: mov     w0, #2
    bl      js_parse_expr
54: // x0/x1 = valor (expr) ou undefined; fluxo decide
    stp     x0, x1, [sp, #104]
    LDGW    w9, js_flow
    cmp     w9, #JS_FLOW_RET
    b.ne    55f
    LDG     x0, js_ret_tag
    LDG     x1, js_ret_pay
    stp     x0, x1, [sp, #104]
    b       58f
55: cmp     w9, #JS_FLOW_THROW
    b.eq    57f                     // propaga throw (flow/ret ficam)
    cmp     w9, #JS_FLOW_BREAK
    b.eq    56f
    cmp     w9, #JS_FLOW_CONT
    b.ne    58f
56: BERR    58f
    adrp    x0, js_msg_break_outside
    add     x0, x0, :lo12:js_msg_break_outside
    bl      js_runtime
    b       58f
57: // guardar throw para repor apos restaurar
    LDG     x0, js_ret_tag
    LDG     x1, js_ret_pay
    stp     x0, x1, [sp, #104]
58: // restaurar estado (exceto throw, tratado abaixo)
    ldr     x9, [sp]
    STG     x9, js_src
    ldr     x9, [sp, #8]
    STG     x9, js_pos
    ldr     x9, [sp, #16]
    STG     x9, js_end
    ldr     x9, [sp, #24]
    STG     x9, js_env
    ldr     w9, [sp, #56]
    STGW    w9, js_depth
    ldr     x9, [sp, #64]
    STG     x9, js_this_tag
    ldr     x9, [sp, #72]
    STG     x9, js_this_pay
    ldr     w9, [sp, #80]
    STGW    w9, js_lv_kind
    LDGW    w9, js_flow
    cmp     w9, #JS_FLOW_THROW
    b.eq    59f
    ldr     w9, [sp, #32]
    STGW    w9, js_flow
    ldr     x9, [sp, #40]
    STG     x9, js_ret_tag
    ldr     x9, [sp, #48]
    STG     x9, js_ret_pay
    b       60f
59: ldp     x0, x1, [sp, #104]       // valor lancado
    STG     x0, js_ret_tag
    STG     x1, js_ret_pay
    // js_flow continua THROW
60: LDGW    w9, js_call_depth
    sub     w9, w9, #1
    STGW    w9, js_call_depth
    ldp     x0, x1, [sp, #104]
    // new: objeto devolvido manda; senao o this criado
    cbz     w25, .Lcv_ret
    BERR    .Lcv_ret
    LDGW    w9, js_flow
    cbnz    w9, .Lcv_ret
    cmp     x0, #JS_ARR
    b.ge    .Lcv_ret
    ldp     x0, x1, [sp, #88]
    b       .Lcv_ret
.Lcv_restore_undef:
    // falhou a criar objeto do new antes de instalar contexto;
    // estado ainda nao foi trocado (so guardado)
.Lcv_depth_dec_undef:
    LDGW    w9, js_call_depth
    sub     w9, w9, #1
    STGW    w9, js_call_depth
.Lcv_undef:
    RETUNDEF
.Lcv_ret:
    add     sp, sp, #128
    ldp     x25, x26, [sp], #16
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// Literais: string, template, numero
// ============================================================
// js_hex_val: w0 -> w0 valor ou -1 (so hex)
js_hex_val:
    b       js_digit_val            // chamador valida < base

// js_utf8_encode: x0=out w1=codepoint -> w0=bytes escritos
js_utf8_encode:
    cmp     w1, #0x80
    b.ge    1f
    strb    w1, [x0]
    mov     w0, #1
    ret
1:  cmp     w1, #0x800
    b.ge    2f
    lsr     w2, w1, #6
    orr     w2, w2, #0xc0
    strb    w2, [x0]
    and     w2, w1, #0x3f
    orr     w2, w2, #0x80
    strb    w2, [x0, #1]
    mov     w0, #2
    ret
2:  cmp     w1, #0x10000
    b.ge    3f
    lsr     w2, w1, #12
    orr     w2, w2, #0xe0
    strb    w2, [x0]
    lsr     w2, w1, #6
    and     w2, w2, #0x3f
    orr     w2, w2, #0x80
    strb    w2, [x0, #1]
    and     w2, w1, #0x3f
    orr     w2, w2, #0x80
    strb    w2, [x0, #2]
    mov     w0, #3
    ret
3:  lsr     w2, w1, #18
    orr     w2, w2, #0xf0
    strb    w2, [x0]
    lsr     w2, w1, #12
    and     w2, w2, #0x3f
    orr     w2, w2, #0x80
    strb    w2, [x0, #1]
    lsr     w2, w1, #6
    and     w2, w2, #0x3f
    orr     w2, w2, #0x80
    strb    w2, [x0, #2]
    and     w2, w1, #0x3f
    orr     w2, w2, #0x80
    strb    w2, [x0, #3]
    mov     w0, #4
    ret

// js_decode_escape: js_pos apos a barra -> w0=codepoint,
// -1 erro de sintaxe, -2 continuacao de linha (nada a emitir)
js_decode_escape:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    LDG     x19, js_pos
    LDG     x20, js_end
    cmp     x19, x20
    b.ge    .Lde_err
    ldrb    w0, [x19]
    add     x19, x19, #1
    STG     x19, js_pos
    cmp     w0, #'n'
    b.ne    1f
    mov     w0, #10
    b       9f
1:  cmp     w0, #'t'
    b.ne    2f
    mov     w0, #9
    b       9f
2:  cmp     w0, #'r'
    b.ne    3f
    mov     w0, #13
    b       9f
3:  cmp     w0, #'b'
    b.ne    4f
    mov     w0, #8
    b       9f
4:  cmp     w0, #'f'
    b.ne    5f
    mov     w0, #12
    b       9f
5:  cmp     w0, #'v'
    b.ne    6f
    mov     w0, #11
    b       9f
6:  cmp     w0, #'0'
    b.ne    7f
    mov     w0, #0
    b       9f
7:  cmp     w0, #10
    b.ne    71f
    mov     w0, #-2
    b       9f
71: cmp     w0, #13
    b.ne    72f
    // \r\n continuacao
    LDG     x19, js_pos
    LDG     x20, js_end
    cmp     x19, x20
    b.ge    73f
    ldrb    w0, [x19]
    cmp     w0, #10
    b.ne    73f
    add     x19, x19, #1
    STG     x19, js_pos
73: mov     w0, #-2
    b       9f
72: cmp     w0, #'x'
    b.ne    8f
    mov     w19, #0                 // valor
    mov     w20, #2
74: cbz     w20, 75f
    LDG     x9, js_pos
    LDG     x10, js_end
    cmp     x9, x10
    b.ge    .Lde_err
    ldrb    w0, [x9]
    add     x9, x9, #1
    STG     x9, js_pos
    bl      js_digit_val
    cmp     w0, #0
    b.lt    .Lde_err
    cmp     w0, #16
    b.ge    .Lde_err
    lsl     w19, w19, #4
    orr     w19, w19, w0
    sub     w20, w20, #1
    b       74b
75: mov     w0, w19
    b       9f
8:  cmp     w0, #'u'
    b.ne    9f                      // outro: o proprio char
    LDG     x9, js_pos
    LDG     x10, js_end
    cmp     x9, x10
    b.ge    .Lde_err
    ldrb    w0, [x9]
    cmp     w0, #'{'
    b.ne    81f
    add     x9, x9, #1
    STG     x9, js_pos
    mov     w19, #0
    mov     w20, #0                 // houve digitos
82: LDG     x9, js_pos
    LDG     x10, js_end
    cmp     x9, x10
    b.ge    .Lde_err
    ldrb    w0, [x9]
    cmp     w0, #'}'
    b.eq    83f
    add     x9, x9, #1
    STG     x9, js_pos
    bl      js_digit_val
    cmp     w0, #0
    b.lt    .Lde_err
    cmp     w0, #16
    b.ge    .Lde_err
    lsl     w19, w19, #4
    orr     w19, w19, w0
    mov     w20, #1
    movz    w9, #65535
    movk    w9, #16, lsl #16
    cmp     w19, w9
    b.gt    .Lde_err
    b       82b
83: add     x9, x9, #1
    STG     x9, js_pos
    cbz     w20, .Lde_err
    mov     w0, w19
    b       9f
81: mov     w19, #0
    mov     w20, #4
84: cbz     w20, 85f
    LDG     x9, js_pos
    LDG     x10, js_end
    cmp     x9, x10
    b.ge    .Lde_err
    ldrb    w0, [x9]
    add     x9, x9, #1
    STG     x9, js_pos
    bl      js_digit_val
    cmp     w0, #0
    b.lt    .Lde_err
    cmp     w0, #16
    b.ge    .Lde_err
    lsl     w19, w19, #4
    orr     w19, w19, w0
    sub     w20, w20, #1
    b       84b
85: // par surrogate?
    mov     w9, #0xd800
    cmp     w19, w9
    b.lt    88f
    mov     w9, #0xdbff
    cmp     w19, w9
    b.gt    88f
    LDG     x9, js_pos
    LDG     x10, js_end
    add     x11, x9, #6
    cmp     x11, x10
    b.gt    88f
    ldrb    w0, [x9]
    cmp     w0, #'\\'
    b.ne    88f
    ldrb    w0, [x9, #1]
    cmp     w0, #'u'
    b.ne    88f
    // ler 4 hex seguintes sem comprometer se nao for low
    mov     w20, #0
    mov     x12, #2
86: cmp     x12, #6
    b.ge    87f
    ldrb    w0, [x9, x12]
    str     x9, [sp, #-16]!
    str     x12, [sp, #-16]!
    bl      js_digit_val
    ldr     x12, [sp], #16
    ldr     x9, [sp], #16
    cmp     w0, #0
    b.lt    88f
    cmp     w0, #16
    b.ge    88f
    lsl     w20, w20, #4
    orr     w20, w20, w0
    add     x12, x12, #1
    b       86b
87: mov     w9, #0xdc00
    cmp     w20, w9
    b.lt    88f
    mov     w9, #0xdfff
    cmp     w20, w9
    b.gt    88f
    LDG     x9, js_pos
    add     x9, x9, #6
    STG     x9, js_pos
    mov     w9, #0xd800
    sub     w19, w19, w9
    lsl     w19, w19, #10
    mov     w9, #0xdc00
    sub     w20, w20, w9
    add     w19, w19, w20
    mov     w9, #0x10000
    add     w0, w19, w9
    b       9f
88: mov     w0, w19
    b       9f
.Lde_err:
    adrp    x0, js_msg_escape
    add     x0, x0, :lo12:js_msg_escape
    bl      js_syntax
    mov     w0, #-1
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_parse_string_literal: char atual e ' ou " -> x0=strptr/0
js_parse_string_literal:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    LDG     x19, js_pos
    ldrb    w19, [x19]              // aspa
    mov     x0, #1
    bl      js_advance
    LDGW    w2, js_skip
    cbz     w2, .Lps_alloc
    // modo skip: so varrer ate a aspa final, sem alocar
1:  LDG     x9, js_pos
    LDG     x10, js_end
    cmp     x9, x10
    b.ge    .Lps_unterm
    ldrb    w0, [x9]
    cmp     w0, w19
    b.eq    2f
    cmp     w0, #10
    b.eq    .Lps_unterm
    cmp     w0, #'\\'
    b.ne    3f
    add     x9, x9, #2
    cmp     x9, x10
    b.le    4f
    mov     x9, x10
4:  STG     x9, js_pos
    b       1b
3:  add     x9, x9, #1
    STG     x9, js_pos
    b       1b
2:  mov     x0, #1
    bl      js_advance
    adrp    x0, js_empty_str
    add     x0, x0, :lo12:js_empty_str
    b       9f
.Lps_alloc:
    // pre-varredura p/ dimensionar a alocacao pelo tamanho real
    LDG     x22, js_pos
    LDG     x10, js_end
61: cmp     x22, x10
    b.ge    62f
    ldrb    w0, [x22]
    cmp     w0, w19
    b.eq    62f
    cmp     w0, #10
    b.eq    62f
    cmp     w0, #'\\'
    b.ne    63f
    add     x22, x22, #2
    b       61b
63: add     x22, x22, #1
    b       61b
62: LDG     x10, js_pos
    sub     x0, x22, x10
    add     x0, x0, #9
    bl      js_alloc
    cbz     x0, 9f
    mov     x20, x0                 // strptr
    mov     x21, #0                 // len escrito
1:  LDG     x9, js_pos
    LDG     x10, js_end
    cmp     x9, x10
    b.ge    .Lps_unterm
    ldrb    w0, [x9]
    cmp     w0, w19
    b.eq    5f
    cmp     w0, #10
    b.eq    .Lps_unterm
    cmp     w0, #13
    b.eq    .Lps_unterm
    cmp     w0, #'\\'
    b.ne    2f
    mov     x0, #1
    bl      js_advance
    bl      js_decode_escape
    cmp     w0, #-1
    b.eq    8f
    cmp     w0, #-2
    b.eq    1b
    mov     w22, w0                 // codepoint
    add     x0, x20, #8
    add     x0, x0, x21
    mov     w1, w22
    bl      js_utf8_encode
    add     x21, x21, x0
    b       1b
2:  add     x9, x9, #1
    STG     x9, js_pos
    add     x2, x20, #8
    strb    w0, [x2, x21]
    add     x21, x21, #1
    b       1b
5:  mov     x0, #1
    bl      js_advance
    str     x21, [x20]
    add     x2, x20, #8
    strb    wzr, [x2, x21]
    mov     x0, x20
    b       9f
.Lps_unterm:
    adrp    x0, js_msg_string_unterm
    add     x0, x0, :lo12:js_msg_string_unterm
    bl      js_syntax
8:  mov     x0, #0
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_parse_number_literal: -> valor numero
js_parse_number_literal:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    LDG     x19, js_pos
    LDG     x20, js_end
    sub     x2, x20, x19            // restantes
    cmp     x2, #2
    b.lt    .Lpn_dec
    ldrb    w0, [x19]
    cmp     w0, #'0'
    b.ne    .Lpn_dec
    ldrb    w0, [x19, #1]
    mov     w3, #0                  // base
    cmp     w0, #'x'
    b.eq    1f
    cmp     w0, #'X'
    b.eq    1f
    cmp     w0, #'b'
    b.eq    2f
    cmp     w0, #'B'
    b.eq    2f
    cmp     w0, #'o'
    b.eq    3f
    cmp     w0, #'O'
    b.ne    .Lpn_dec
3:  mov     w3, #8
    b       4f
2:  mov     w3, #2
    b       4f
1:  mov     w3, #16
4:  add     x19, x19, #2
    fmov    d0, xzr
    scvtf   d2, w3
    mov     w4, #0                  // houve digitos
41: cmp     x19, x20
    b.ge    42f
    ldrb    w0, [x19]
    str     x19, [sp, #-16]!
    str     x3, [sp, #-16]!
    str     x4, [sp, #-16]!
    str     d0, [sp, #-16]!
    str     d2, [sp, #-16]!
    bl      js_digit_val
    ldr     d2, [sp], #16
    ldr     d0, [sp], #16
    ldr     x4, [sp], #16
    ldr     x3, [sp], #16
    ldr     x19, [sp], #16
    cmp     w0, #0
    b.lt    42f
    cmp     w0, w3
    b.ge    42f
    fmul    d0, d0, d2
    scvtf   d1, w0
    fadd    d0, d0, d1
    mov     w4, #1
    add     x19, x19, #1
    b       41b
42: STG     x19, js_pos
    cbnz    w4, .Lpn_check_tail
    adrp    x0, js_msg_number
    add     x0, x0, :lo12:js_msg_number
    bl      js_syntax
    RETUNDEF
    b       9f
.Lpn_dec:
    mov     x0, x19
    sub     x1, x20, x19
    bl      js_scan_num
    cbz     w1, 5f
    add     x19, x19, x0
    STG     x19, js_pos
    b       .Lpn_check_tail
5:  adrp    x0, js_msg_number
    add     x0, x0, :lo12:js_msg_number
    bl      js_syntax
    RETUNDEF
    b       9f
.Lpn_check_tail:
    str     d0, [sp, #-16]!
    mov     w0, #0
    bl      js_char_at
    bl      js_is_ident_cont
    ldr     d0, [sp], #16
    cbz     w0, 6f
    adrp    x0, js_msg_number
    add     x0, x0, :lo12:js_msg_number
    bl      js_syntax
    RETUNDEF
    b       9f
6:  bl      js_num_val
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// Funcoes: parametros e criacao
// ============================================================
// js_parse_params: x0=buf(16 pares ptr/len) -> w0=n ou -1
// Consome '(' ... ')'.
js_parse_params:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     w20, #0
    mov     w0, #'('
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    cbz     w0, 8f
    mov     w0, #')'
    bl      js_eat
    cbnz    w0, 7f
1:  cmp     w20, #JS_MAX_PARAMS
    b.lt    2f
    adrp    x0, js_msg_too_many_params
    add     x0, x0, :lo12:js_msg_too_many_params
    bl      js_syntax
    b       8f
2:  bl      js_parse_ident
    cbnz    x1, 3f
    adrp    x0, js_msg_param
    add     x0, x0, :lo12:js_msg_param
    bl      js_syntax
    b       8f
3:  add     x2, x19, x20, lsl #4
    stp     x0, x1, [x2]
    add     w20, w20, #1
    mov     w0, #','
    bl      js_eat
    cbnz    w0, 1b
    mov     w0, #')'
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    cbz     w0, 8f
7:  mov     w0, w20
    b       9f
8:  mov     w0, #-1
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_make_function: x0=nome_ptr x1=nome_len x2=params_buf
//   w3=nparams w4=arrow w5=expr_body -> valor funcao
// js_pos esta no inicio do corpo (apos '{' ou na expressao);
// o corpo e analisado em modo skip para achar o fim.
js_make_function:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    stp     x25, x26, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     w22, w3
    mov     w23, w4
    mov     w24, w5
    LDG     x25, js_pos             // inicio do corpo
    LDGW    w26, js_skip            // skip exterior
    add     w2, w26, #1
    STGW    w2, js_skip
    cbz     w24, 1f
    mov     w0, #2
    bl      js_parse_expr
    b       2f
1:  mov     w0, #'}'
    bl      js_parse_statements
2:  STGW    w26, js_skip
    BERR    .Lmf_undef
    cbnz    w24, 3f
    mov     w0, #'}'
    adrp    x1, js_msg_expected_brace
    add     x1, x1, :lo12:js_msg_expected_brace
    bl      js_expect
    cbz     w0, .Lmf_undef
3:  cbnz    w26, .Lmf_undef        // dentro de ramo saltado
    mov     x0, #96
    bl      js_alloc
    cbz     x0, .Lmf_undef
    mov     x26, x0                 // func
    stp     x19, x20, [x26]
    str     x22, [x26, #24]
    str     x25, [x26, #32]
    LDG     x9, js_end
    str     x9, [x26, #40]
    LDG     x9, js_src
    str     x9, [x26, #48]
    LDG     x9, js_env
    str     x9, [x26, #56]
    LDG     x9, js_this_tag
    str     x9, [x26, #64]
    LDG     x9, js_this_pay
    str     x9, [x26, #72]
    str     x23, [x26, #80]
    str     x24, [x26, #88]
    // copiar parametros
    lsl     x0, x22, #4
    cmp     x0, #16
    b.ge    4f
    mov     x0, #16
4:  bl      js_alloc
    cbz     x0, .Lmf_undef
    str     x0, [x26, #16]
    mov     x2, #0
41: cmp     x2, x22
    b.ge    5f
    add     x3, x21, x2, lsl #4
    ldp     x4, x5, [x3]
    add     x3, x0, x2, lsl #4
    stp     x4, x5, [x3]
    add     x2, x2, #1
    b       41b
5:  bl      js_lv_clear
    mov     x0, #JS_FUNC
    mov     x1, x26
    b       .Lmf_ret
.Lmf_undef:
    bl      js_lv_clear
    RETUNDEF
.Lmf_ret:
    ldp     x25, x26, [sp], #16
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_parse_function_tail: x0=nome_ptr x1=nome_len -> valor
// Consome '(' params ')' '{' corpo '}'.
js_parse_function_tail:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    sub     sp, sp, #144            // params buf + nparams
    mov     x19, x0
    mov     x20, x1
    mov     x0, sp
    bl      js_parse_params
    cmp     w0, #0
    b.lt    8f
    mov     w3, w0
    str     w3, [sp, #128]
    mov     w0, #'{'
    adrp    x1, js_msg_expected_brace
    add     x1, x1, :lo12:js_msg_expected_brace
    bl      js_expect
    cbz     w0, 8f
    mov     x0, x19
    mov     x1, x20
    mov     x2, sp
    ldr     w3, [sp, #128]
    mov     w4, #0
    mov     w5, #0
    bl      js_make_function
    b       9f
8:  RETUNDEF
9:  add     sp, sp, #144
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_parse_arrow_body: x0=params_buf w1=nparams -> valor
// js_pos apos '=>'.
js_parse_arrow_body:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     w20, w1
    mov     w0, #'{'
    bl      js_eat
    mov     w5, #1                  // expr_body
    cbz     w0, 1f
    mov     w5, #0
1:  adrp    x0, js_str_empty
    add     x0, x0, :lo12:js_str_empty
    mov     x1, #0
    mov     x2, x19
    mov     w3, w20
    mov     w4, #1
    bl      js_make_function
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// Expressao primaria
// ============================================================
js_parse_primary:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    sub     sp, sp, #144            // params buf + locais
    bl      js_step
    BERR    .Lpp_undef
    bl      js_peek
    mov     w19, w0                 // char
    cbz     w19, .Lpp_syntax
    // numero
    sub     w0, w19, #'0'
    cmp     w0, #9
    b.ls    .Lpp_number
    cmp     w19, #'.'
    b.ne    1f
    mov     w0, #1
    bl      js_char_at
    sub     w0, w0, #'0'
    cmp     w0, #9
    b.ls    .Lpp_number
1:  cmp     w19, #'"'
    b.eq    .Lpp_string
    cmp     w19, #0x27              // '
    b.eq    .Lpp_string
    cmp     w19, #'`'
    b.eq    .Lpp_template
    cmp     w19, #'['
    b.eq    .Lpp_array
    cmp     w19, #'{'
    b.eq    .Lpp_object
    cmp     w19, #'('
    b.eq    .Lpp_paren
    // function expressao
    adrp    x0, js_kw_function
    add     x0, x0, :lo12:js_kw_function
    bl      js_peek_kw
    cbz     w0, .Lpp_ident
    adrp    x0, js_kw_function
    add     x0, x0, :lo12:js_kw_function
    bl      js_match_kw
    bl      js_parse_ident          // nome opcional
    bl      js_parse_function_tail  // x0/x1 = nome
    b       .Lpp_ret
.Lpp_number:
    bl      js_lv_clear
    bl      js_parse_number_literal
    b       .Lpp_ret
.Lpp_string:
    bl      js_lv_clear
    bl      js_parse_string_literal
    cbz     x0, .Lpp_undef
    mov     x1, x0
    mov     x0, #JS_STR
    b       .Lpp_ret
.Lpp_template:
    bl      js_lv_clear
    bl      js_parse_template
    b       .Lpp_ret
.Lpp_array:
    bl      js_lv_clear
    mov     x0, #1
    bl      js_advance
    LDGW    w2, js_skip
    cbnz    w2, .Lpp_array_skip
    bl      js_arr_new
    cbz     x0, .Lpp_undef
    mov     x20, x0                 // arr
    b       .Lpp_array_loop
.Lpp_array_skip:
    mov     x20, #0
.Lpp_array_loop:
    mov     w0, #']'
    bl      js_eat
    cbnz    w0, .Lpp_array_done
    mov     w0, #','
    bl      js_eat
    cbz     w0, 2f
    cbz     x20, .Lpp_array_loop    // buraco em skip
    mov     x0, x20
    mov     x1, #JS_UNDEF
    mov     x2, #0
    bl      js_arr_push
    b       .Lpp_array_loop
2:  mov     w0, #2
    bl      js_parse_expr
    BERR    .Lpp_undef
    cbz     x20, 3f
    mov     x2, x1
    mov     x1, x0
    mov     x0, x20
    bl      js_arr_push
    BERR    .Lpp_undef
3:  mov     w0, #','
    bl      js_eat
    cbnz    w0, .Lpp_array_loop
    mov     w0, #']'
    adrp    x1, js_msg_expected_bracket
    add     x1, x1, :lo12:js_msg_expected_bracket
    bl      js_expect
    cbz     w0, .Lpp_undef
.Lpp_array_done:
    cbz     x20, .Lpp_undef
    mov     x0, #JS_ARR
    mov     x1, x20
    b       .Lpp_ret
.Lpp_object:
    bl      js_lv_clear
    mov     x0, #1
    bl      js_advance
    LDGW    w2, js_skip
    cbnz    w2, .Lpp_obj_skip
    mov     w0, #JS_OBJ_NORMAL
    bl      js_obj_new
    cbz     x0, .Lpp_undef
    mov     x20, x0                 // obj
    b       .Lpp_obj_loop
.Lpp_obj_skip:
    mov     x20, #0
.Lpp_obj_loop:
    mov     w0, #'}'
    bl      js_eat
    cbnz    w0, .Lpp_obj_done
    // chave: [expr] | string | numero | ident
    bl      js_peek
    cmp     w0, #'['
    b.ne    21f
    mov     x0, #1
    bl      js_advance
    mov     w0, #0
    bl      js_parse_expr
    BERR    .Lpp_undef
    stp     x0, x1, [sp, #128]
    mov     w0, #']'
    adrp    x1, js_msg_expected_bracket
    add     x1, x1, :lo12:js_msg_expected_bracket
    bl      js_expect
    cbz     w0, .Lpp_undef
    ldp     x0, x1, [sp, #128]
    bl      js_key_to_name
    cbz     x0, .Lpp_undef
    mov     x21, x0                 // chave ptr
    mov     x22, x1                 // chave len
    b       .Lpp_obj_value
21: cmp     w0, #'"'
    b.eq    22f
    cmp     w0, #0x27
    b.ne    23f
22: bl      js_parse_string_literal
    cbz     x0, .Lpp_undef
    ldr     x22, [x0]
    add     x21, x0, #8
    b       .Lpp_obj_value
23: sub     w2, w0, #'0'
    cmp     w2, #9
    b.hi    24f
    bl      js_parse_number_literal
    BERR    .Lpp_undef
    bl      js_to_string            // x0/x1 valor numero
    cbz     x0, .Lpp_undef
    ldr     x22, [x0]
    add     x21, x0, #8
    b       .Lpp_obj_value
24: bl      js_parse_ident
    cbz     x1, .Lpp_syntax
    mov     x21, x0
    mov     x22, x1
    // metodo shorthand: nome '(' ...
    bl      js_peek
    cmp     w0, #'('
    b.ne    25f
    mov     x0, x21
    mov     x1, x22
    bl      js_parse_function_tail
    BERR    .Lpp_undef
    b       .Lpp_obj_store
25: // shorthand {x} ou {x: v}
    mov     w0, #':'
    bl      js_eat
    cbnz    w0, .Lpp_obj_expr
    mov     x0, x21
    mov     x1, x22
    bl      js_var_get
    BERR    .Lpp_undef
    b       .Lpp_obj_store
.Lpp_obj_value:
    mov     w0, #':'
    adrp    x1, js_msg_expected_colon
    add     x1, x1, :lo12:js_msg_expected_colon
    bl      js_expect
    cbz     w0, .Lpp_undef
.Lpp_obj_expr:
    mov     w0, #2
    bl      js_parse_expr
    BERR    .Lpp_undef
.Lpp_obj_store:
    cbz     x20, 26f
    mov     x2, x1
    mov     x3, x0
    mov     x0, x20
    mov     x1, x21
    // js_obj_set_prop: x0=obj x1=ptr x2=len x3=tag x4=pay
    mov     x4, x2
    mov     x2, x22
    bl      js_obj_set_prop
    BERR    .Lpp_undef
26: mov     w0, #','
    bl      js_eat
    cbnz    w0, .Lpp_obj_loop
    mov     w0, #'}'
    adrp    x1, js_msg_expected_brace
    add     x1, x1, :lo12:js_msg_expected_brace
    bl      js_expect
    cbz     w0, .Lpp_undef
.Lpp_obj_done:
    cbz     x20, .Lpp_undef
    mov     x0, #JS_OBJ
    mov     x1, x20
    b       .Lpp_ret
.Lpp_paren:
    // arrow? '(' params ')' '=>'  (lookahead sem erros)
    LDG     x23, js_pos             // pos guardada
    mov     x0, #1
    bl      js_advance
    mov     w24, #0                 // nparams
    mov     w0, #')'
    bl      js_eat
    cbnz    w0, .Lpp_paren_arrow_check
.Lpp_paren_scan:
    cmp     w24, #JS_MAX_PARAMS
    b.ge    .Lpp_paren_restore
    bl      js_parse_ident
    cbz     x1, .Lpp_paren_restore
    add     x2, sp, x24, lsl #4
    stp     x0, x1, [x2]
    add     w24, w24, #1
    mov     w0, #','
    bl      js_eat
    cbnz    w0, .Lpp_paren_scan
    mov     w0, #')'
    bl      js_eat
    cbz     w0, .Lpp_paren_restore
.Lpp_paren_arrow_check:
    adrp    x0, js_op_arrow
    add     x0, x0, :lo12:js_op_arrow
    bl      js_starts_with
    cbz     w0, .Lpp_paren_restore
    adrp    x0, js_op_arrow
    add     x0, x0, :lo12:js_op_arrow
    bl      js_match_op
    mov     x0, sp
    mov     w1, w24
    bl      js_parse_arrow_body
    b       .Lpp_ret
.Lpp_paren_restore:
    STG     x23, js_pos
    mov     x0, #1
    bl      js_advance
    mov     w0, #0
    bl      js_parse_expr
    BERR    .Lpp_undef
    stp     x0, x1, [sp, #128]
    mov     w0, #')'
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    cbz     w0, .Lpp_undef
    ldp     x0, x1, [sp, #128]
    b       .Lpp_ret                 // lv preservado: (a)=1 funciona
.Lpp_ident:
    bl      js_parse_ident
    cbz     x1, .Lpp_syntax
    mov     x21, x0
    mov     x22, x1
    // palavras literais
    mov     x0, x21
    mov     x1, x22
    adrp    x2, js_kw_true
    add     x2, x2, :lo12:js_kw_true
    bl      js_name_is
    cbnz    w0, .Lpp_true
    mov     x0, x21
    mov     x1, x22
    adrp    x2, js_kw_false
    add     x2, x2, :lo12:js_kw_false
    bl      js_name_is
    cbnz    w0, .Lpp_false
    mov     x0, x21
    mov     x1, x22
    adrp    x2, js_kw_null
    add     x2, x2, :lo12:js_kw_null
    bl      js_name_is
    cbnz    w0, .Lpp_null
    mov     x0, x21
    mov     x1, x22
    adrp    x2, js_kw_undefined
    add     x2, x2, :lo12:js_kw_undefined
    bl      js_name_is
    cbnz    w0, .Lpp_undef_lv
    mov     x0, x21
    mov     x1, x22
    adrp    x2, js_kw_this
    add     x2, x2, :lo12:js_kw_this
    bl      js_name_is
    cbnz    w0, .Lpp_this
    // arrow de um parametro: ident '=>'
    adrp    x0, js_op_arrow
    add     x0, x0, :lo12:js_op_arrow
    bl      js_starts_with
    cbz     w0, .Lpp_var
    adrp    x0, js_op_arrow
    add     x0, x0, :lo12:js_op_arrow
    bl      js_match_op
    stp     x21, x22, [sp]
    mov     x0, sp
    mov     w1, #1
    bl      js_parse_arrow_body
    b       .Lpp_ret
.Lpp_var:
    mov     w2, #1
    STGW    w2, js_lv_kind
    STG     x21, js_lv_name_ptr
    STG     x22, js_lv_name_len
    mov     x0, x21
    mov     x1, x22
    bl      js_var_get
    b       .Lpp_ret
.Lpp_true:
    bl      js_lv_clear
    mov     w0, #1
    bl      js_bool_val
    b       .Lpp_ret
.Lpp_false:
    bl      js_lv_clear
    mov     w0, #0
    bl      js_bool_val
    b       .Lpp_ret
.Lpp_null:
    bl      js_lv_clear
    mov     x0, #JS_NULL
    mov     x1, #0
    b       .Lpp_ret
.Lpp_undef_lv:
    bl      js_lv_clear
    b       .Lpp_undef
.Lpp_this:
    bl      js_lv_clear
    LDG     x0, js_this_tag
    LDG     x1, js_this_pay
    b       .Lpp_ret
.Lpp_syntax:
    adrp    x0, js_msg_expr
    add     x0, x0, :lo12:js_msg_expr
    bl      js_syntax
.Lpp_undef:
    RETUNDEF
.Lpp_ret:
    add     sp, sp, #144
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_parse_template: char atual e ` -> valor string
js_parse_template:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x0, #1
    bl      js_advance
    adrp    x0, js_str_empty
    add     x0, x0, :lo12:js_str_empty
    bl      js_str_from_cstr
    mov     x19, x0                 // resultado strptr
    cbz     x19, .Lpt_undef
.Lpt_loop:
    LDG     x9, js_pos
    LDG     x10, js_end
    cmp     x9, x10
    b.ge    .Lpt_unterm
    ldrb    w0, [x9]
    cmp     w0, #'`'
    b.eq    .Lpt_done
    cmp     w0, #'\\'
    b.ne    1f
    mov     x0, #1
    bl      js_advance
    bl      js_decode_escape
    cmp     w0, #-1
    b.eq    .Lpt_undef
    cmp     w0, #-2
    b.eq    .Lpt_loop
    sub     sp, sp, #16
    mov     w1, w0
    mov     x0, sp
    bl      js_utf8_encode
    mov     x1, x0
    mov     x0, sp
    bl      js_str_from
    add     sp, sp, #16
    LDGW    w2, js_skip
    cbnz    w2, .Lpt_loop
    cbz     x0, .Lpt_undef
    mov     x1, x0
    mov     x0, x19
    bl      js_str_concat
    mov     x19, x0
    cbz     x19, .Lpt_undef
    b       .Lpt_loop
1:  cmp     w0, #'$'
    b.ne    2f
    add     x11, x9, #1
    cmp     x11, x10
    b.ge    2f
    ldrb    w0, [x11]
    cmp     w0, #'{'
    b.ne    2f
    mov     x0, #2
    bl      js_advance
    mov     w0, #0
    bl      js_parse_expr
    BERR    .Lpt_undef
    stp     x0, x1, [sp, #-16]!
    mov     w0, #'}'
    adrp    x1, js_msg_expected_brace
    add     x1, x1, :lo12:js_msg_expected_brace
    bl      js_expect
    ldp     x0, x1, [sp], #16
    BERR    .Lpt_undef
    LDGW    w2, js_skip
    cbnz    w2, .Lpt_loop
    bl      js_to_string
    cbz     x0, .Lpt_undef
    mov     x1, x0
    mov     x0, x19
    bl      js_str_concat
    mov     x19, x0
    cbz     x19, .Lpt_undef
    b       .Lpt_loop
2:  // trecho literal ate `, ${ ou barra
    mov     x20, x9                 // inicio
    mov     x21, x9                 // cursor
21: cmp     x21, x10
    b.ge    22f
    ldrb    w0, [x21]
    cmp     w0, #'`'
    b.eq    22f
    cmp     w0, #'\\'
    b.eq    22f
    cmp     w0, #'$'
    b.ne    23f
    add     x11, x21, #1
    cmp     x11, x10
    b.ge    23f
    ldrb    w0, [x11]
    cmp     w0, #'{'
    b.eq    22f
23: add     x21, x21, #1
    b       21b
22: STG     x21, js_pos
    LDGW    w2, js_skip
    cbnz    w2, .Lpt_loop
    sub     x1, x21, x20
    mov     x0, x20
    bl      js_str_from
    cbz     x0, .Lpt_undef
    mov     x1, x0
    mov     x0, x19
    bl      js_str_concat
    mov     x19, x0
    cbz     x19, .Lpt_undef
    b       .Lpt_loop
.Lpt_done:
    mov     x0, #1
    bl      js_advance
    LDGW    w2, js_skip
    cbnz    w2, .Lpt_undef
    mov     x0, #JS_STR
    mov     x1, x19
    b       .Lpt_ret
.Lpt_unterm:
    adrp    x0, js_msg_template_unterm
    add     x0, x0, :lo12:js_msg_template_unterm
    bl      js_syntax
.Lpt_undef:
    RETUNDEF
.Lpt_ret:
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// Posfixo: .prop [indice] (args) ++ --
// ============================================================
// js_parse_args: x0=buf(16 valores) -> w0=nargs ou -1
// Consome '(' ... ')'.
js_parse_args:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     w20, #0
    mov     w0, #'('
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    cbz     w0, 8f
    mov     w0, #')'
    bl      js_eat
    cbnz    w0, 7f
1:  cmp     w20, #JS_MAX_ARGS
    b.lt    2f
    adrp    x0, js_msg_too_many_args
    add     x0, x0, :lo12:js_msg_too_many_args
    bl      js_syntax
    b       8f
2:  mov     w0, #2
    bl      js_parse_expr
    BERR    8f
    add     x2, x19, x20, lsl #4
    stp     x0, x1, [x2]
    add     w20, w20, #1
    mov     w0, #','
    bl      js_eat
    cbz     w0, 3f
    mov     w0, #')'                // virgula final
    bl      js_eat
    cbnz    w0, 7f
    b       1b
3:  mov     w0, #')'
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    cbz     w0, 8f
7:  mov     w0, w20
    b       9f
8:  mov     w0, #-1
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_postfix_loop: x0=tag x1=pay w2=permitir_chamada -> valor
js_postfix_loop:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    sub     sp, sp, #16             // slot this/valor antigo
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
.Lpf_loop:
    bl      js_peek
    cmp     w0, #'.'
    b.ne    .Lpf_not_dot
    // '.' seguido de digito e numero (1.5 ja tratado); aqui prop
    mov     w0, #1
    bl      js_char_at
    sub     w0, w0, #'0'
    cmp     w0, #9
    b.ls    .Lpf_done               // nao e acesso a propriedade
    mov     x0, #1
    bl      js_advance
    bl      js_parse_ident
    cbz     x1, .Lpf_syntax_prop
    mov     x22, x0                 // nome ptr
    mov     x23, x1                 // nome len
    mov     w2, #2
    STGW    w2, js_lv_kind
    STG     x19, js_lv_obj_tag
    STG     x20, js_lv_obj_pay
    STG     x22, js_lv_name_ptr
    STG     x23, js_lv_name_len
    mov     x0, x19
    mov     x1, x20
    mov     x2, x22
    mov     x3, x23
    bl      js_get_prop
    mov     x19, x0
    mov     x20, x1
    BERR    .Lpf_done
    b       .Lpf_loop
.Lpf_not_dot:
    cmp     w0, #'['
    b.ne    .Lpf_not_bracket
    mov     x0, #1
    bl      js_advance
    mov     w0, #0
    bl      js_parse_expr
    BERR    .Lpf_done
    mov     x22, x0                 // chave tag
    mov     x23, x1                 // chave pay
    mov     w0, #']'
    adrp    x1, js_msg_expected_bracket
    add     x1, x1, :lo12:js_msg_expected_bracket
    bl      js_expect
    cbz     w0, .Lpf_done
    mov     w2, #3
    STGW    w2, js_lv_kind
    STG     x19, js_lv_obj_tag
    STG     x20, js_lv_obj_pay
    STG     x22, js_lv_key_tag
    STG     x23, js_lv_key_pay
    mov     x0, x19
    mov     x1, x20
    mov     x2, x22
    mov     x3, x23
    bl      js_get_index
    mov     x19, x0
    mov     x20, x1
    BERR    .Lpf_done
    b       .Lpf_loop
.Lpf_not_bracket:
    cmp     w0, #'('
    b.ne    .Lpf_not_call
    cbz     w21, .Lpf_done
    // this: recetor se veio de .prop/[indice], senao undefined
    LDGW    w2, js_lv_kind
    cmp     w2, #2
    b.eq    1f
    cmp     w2, #3
    b.eq    1f
    mov     x22, #JS_UNDEF
    mov     x23, #0
    b       2f
1:  LDG     x22, js_lv_obj_tag
    LDG     x23, js_lv_obj_pay
2:  stp     x22, x23, [sp]
    sub     sp, sp, #192            // args buf (12 valores)
    mov     x0, sp
    bl      js_parse_args
    cmp     w0, #0
    b.lt    .Lpf_call_fail
    mov     w24, w0
    bl      js_lv_clear
    mov     x0, x19
    mov     x1, x20
    ldp     x2, x3, [sp, #192]
    mov     x4, sp
    mov     w5, w24
    mov     w6, #0
    bl      js_call_value
    mov     x19, x0
    mov     x20, x1
    add     sp, sp, #192
    BERR    .Lpf_done
    BFLOW   .Lpf_done
    b       .Lpf_loop
.Lpf_call_fail:
    add     sp, sp, #192
    b       .Lpf_done
.Lpf_not_call:
    // ++ / -- posfixo (sem quebra de linha entre, nao verificado)
    adrp    x0, js_op_inc
    add     x0, x0, :lo12:js_op_inc
    bl      js_starts_with
    cbnz    w0, .Lpf_inc
    adrp    x0, js_op_dec
    add     x0, x0, :lo12:js_op_dec
    bl      js_starts_with
    cbnz    w0, .Lpf_dec
    b       .Lpf_done
.Lpf_inc:
    mov     w24, #1
    adrp    x0, js_op_inc
    add     x0, x0, :lo12:js_op_inc
    bl      js_match_op
    b       .Lpf_incdec
.Lpf_dec:
    mov     w24, #-1
    adrp    x0, js_op_dec
    add     x0, x0, :lo12:js_op_dec
    bl      js_match_op
.Lpf_incdec:
    LDGW    w2, js_lv_kind
    cbnz    w2, 1f
    adrp    x0, js_msg_bad_target
    add     x0, x0, :lo12:js_msg_bad_target
    bl      js_syntax
    b       .Lpf_done
1:  LDGW    w2, js_skip
    cbnz    w2, .Lpf_done
    mov     x0, x19
    mov     x1, x20
    bl      js_to_number
    str     d0, [sp]
    scvtf   d1, w24
    fadd    d0, d0, d1
    bl      js_num_val
    bl      js_lv_set
    ldr     d0, [sp]
    bl      js_num_val              // posfixo devolve o antigo
    mov     x19, x0
    mov     x20, x1
    bl      js_lv_clear
.Lpf_done:
    mov     x0, x19
    mov     x1, x20
    add     sp, sp, #16
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret
.Lpf_syntax_prop:
    adrp    x0, js_msg_prop_name
    add     x0, x0, :lo12:js_msg_prop_name
    bl      js_syntax
    b       .Lpf_done

// js_parse_postfix: -> valor
js_parse_postfix:
    stp     x29, x30, [sp, #-16]!
    bl      js_parse_primary
    BERR    1f
    mov     w2, #1
    bl      js_postfix_loop
1:  ldp     x29, x30, [sp], #16
    ret

// ============================================================
// Unario
// ============================================================
js_parse_unary:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    sub     sp, sp, #16             // slot local
    bl      js_peek
    mov     w19, w0
    // ++x / --x
    adrp    x0, js_op_inc
    add     x0, x0, :lo12:js_op_inc
    bl      js_starts_with
    cbnz    w0, .Lpu_pre_inc
    adrp    x0, js_op_dec
    add     x0, x0, :lo12:js_op_dec
    bl      js_starts_with
    cbnz    w0, .Lpu_pre_dec
    cmp     w19, #'!'
    b.ne    1f
    mov     w0, #1
    bl      js_char_at
    cmp     w0, #'='
    b.eq    .Lpu_postfix            // != e binario
    mov     x0, #1
    bl      js_advance
    bl      js_parse_unary
    BERR    .Lpu_undef
    bl      js_truthy
    eor     w0, w0, #1
    bl      js_bool_val
    b       .Lpu_clear_ret
1:  cmp     w19, #'~'
    b.ne    2f
    mov     x0, #1
    bl      js_advance
    bl      js_parse_unary
    BERR    .Lpu_undef
    bl      js_to_int32
    mvn     w0, w0
    sxtw    x0, w0
    scvtf   d0, x0
    bl      js_num_val
    b       .Lpu_clear_ret
2:  cmp     w19, #'-'
    b.ne    3f
    mov     x0, #1
    bl      js_advance
    bl      js_parse_unary
    BERR    .Lpu_undef
    bl      js_to_number
    fneg    d0, d0
    bl      js_num_val
    b       .Lpu_clear_ret
3:  cmp     w19, #'+'
    b.ne    4f
    mov     x0, #1
    bl      js_advance
    bl      js_parse_unary
    BERR    .Lpu_undef
    bl      js_to_number
    bl      js_num_val
    b       .Lpu_clear_ret
4:  adrp    x0, js_kw_typeof
    add     x0, x0, :lo12:js_kw_typeof
    bl      js_peek_kw
    cbnz    w0, .Lpu_typeof
    adrp    x0, js_kw_void
    add     x0, x0, :lo12:js_kw_void
    bl      js_match_kw
    cbz     w0, 5f
    bl      js_parse_unary
    b       .Lpu_undef_clear
5:  adrp    x0, js_kw_delete
    add     x0, x0, :lo12:js_kw_delete
    bl      js_match_kw
    cbz     w0, 6f
    bl      js_parse_unary
    BERR    .Lpu_undef
    bl      js_delete_lv             // -> w0 bool
    bl      js_bool_val
    b       .Lpu_clear_ret
6:  adrp    x0, js_kw_new
    add     x0, x0, :lo12:js_kw_new
    bl      js_peek_kw
    cbnz    w0, .Lpu_new
.Lpu_postfix:
    bl      js_parse_postfix
    b       .Lpu_ret
.Lpu_pre_inc:
    mov     w20, #1
    adrp    x0, js_op_inc
    add     x0, x0, :lo12:js_op_inc
    bl      js_match_op
    b       .Lpu_pre
.Lpu_pre_dec:
    mov     w20, #-1
    adrp    x0, js_op_dec
    add     x0, x0, :lo12:js_op_dec
    bl      js_match_op
.Lpu_pre:
    bl      js_parse_unary
    BERR    .Lpu_undef
    LDGW    w2, js_lv_kind
    cbnz    w2, 1f
    adrp    x0, js_msg_bad_target
    add     x0, x0, :lo12:js_msg_bad_target
    bl      js_syntax
    b       .Lpu_undef
1:  LDGW    w2, js_skip
    cbnz    w2, .Lpu_undef_clear
    bl      js_to_number            // x0/x1 = valor atual
    scvtf   d1, w20
    fadd    d0, d0, d1
    bl      js_num_val
    stp     x0, x1, [sp]
    bl      js_lv_set
    ldp     x0, x1, [sp]
    b       .Lpu_clear_ret
.Lpu_typeof:
    adrp    x0, js_kw_typeof
    add     x0, x0, :lo12:js_kw_typeof
    bl      js_match_kw
    LDG     x20, js_pos             // pos apos typeof
    bl      js_parse_ident
    cbz     x1, .Lpu_typeof_expr
    mov     x19, x0
    str     x1, [sp]
    bl      js_peek
    cmp     w0, #'.'
    b.eq    .Lpu_typeof_restore
    cmp     w0, #'['
    b.eq    .Lpu_typeof_restore
    cmp     w0, #'('
    b.eq    .Lpu_typeof_restore
    // literais nao sao variaveis
    mov     x0, x19
    ldr     x1, [sp]
    adrp    x2, js_kw_true
    add     x2, x2, :lo12:js_kw_true
    bl      js_name_is
    cbnz    w0, .Lpu_typeof_restore
    mov     x0, x19
    ldr     x1, [sp]
    adrp    x2, js_kw_false
    add     x2, x2, :lo12:js_kw_false
    bl      js_name_is
    cbnz    w0, .Lpu_typeof_restore
    mov     x0, x19
    ldr     x1, [sp]
    adrp    x2, js_kw_null
    add     x2, x2, :lo12:js_kw_null
    bl      js_name_is
    cbnz    w0, .Lpu_typeof_restore
    mov     x0, x19
    ldr     x1, [sp]
    adrp    x2, js_kw_undefined
    add     x2, x2, :lo12:js_kw_undefined
    bl      js_name_is
    cbnz    w0, .Lpu_typeof_restore
    mov     x0, x19
    ldr     x1, [sp]
    adrp    x2, js_kw_this
    add     x2, x2, :lo12:js_kw_this
    bl      js_name_is
    cbnz    w0, .Lpu_typeof_restore
    mov     x0, x19
    ldr     x1, [sp]
    bl      js_var_exists
    cbnz    w0, .Lpu_typeof_var
    adrp    x0, js_str_undefined
    add     x0, x0, :lo12:js_str_undefined
    bl      js_cstr_val
    b       .Lpu_clear_ret
.Lpu_typeof_var:
    mov     x0, x19
    ldr     x1, [sp]
    bl      js_var_get
    BERR    .Lpu_undef
    bl      js_typeof               // x0=tag
    bl      js_cstr_val
    b       .Lpu_clear_ret
.Lpu_typeof_restore:
    STG     x20, js_pos
.Lpu_typeof_expr:
    bl      js_parse_unary
    BERR    .Lpu_undef
    bl      js_typeof
    bl      js_cstr_val
    b       .Lpu_clear_ret
.Lpu_new:
    adrp    x0, js_kw_new
    add     x0, x0, :lo12:js_kw_new
    bl      js_match_kw
    // construtor: membro sem chamada (ou outro new)
    adrp    x0, js_kw_new
    add     x0, x0, :lo12:js_kw_new
    bl      js_peek_kw
    cbz     w0, 1f
    bl      js_parse_unary
    b       2f
1:  bl      js_parse_primary
    BERR    .Lpu_undef
    mov     w2, #0
    bl      js_postfix_loop
2:  BERR    .Lpu_undef
    mov     x19, x0
    str     x1, [sp]
    mov     w20, #0                 // nargs
    bl      js_peek
    cmp     w0, #'('
    b.ne    3f
    sub     sp, sp, #192            // args buf (12 valores)
    mov     x0, sp
    bl      js_parse_args
    cmp     w0, #0
    b.lt    .Lpu_new_fail
    mov     w20, w0
    bl      js_lv_clear
    mov     x0, x19
    ldr     x1, [sp, #192]
    mov     x2, #JS_UNDEF
    mov     x3, #0
    mov     x4, sp
    mov     w5, w20
    mov     w6, #1
    bl      js_call_value
    add     sp, sp, #192
    BERR    .Lpu_ret
    BFLOW   .Lpu_ret
    mov     w2, #1
    bl      js_postfix_loop          // new Foo().bar
    b       .Lpu_ret
.Lpu_new_fail:
    add     sp, sp, #192
    b       .Lpu_undef
3:  bl      js_lv_clear
    mov     x0, x19
    ldr     x1, [sp]
    mov     x2, #JS_UNDEF
    mov     x3, #0
    mov     x4, sp
    mov     w5, #0
    mov     w6, #1
    bl      js_call_value
    BERR    .Lpu_ret
    BFLOW   .Lpu_ret
    mov     w2, #1
    bl      js_postfix_loop
    b       .Lpu_ret
.Lpu_undef_clear:
    bl      js_lv_clear
.Lpu_undef:
    RETUNDEF
    b       .Lpu_ret
.Lpu_clear_ret:
    stp     x0, x1, [sp]
    bl      js_lv_clear
    ldp     x0, x1, [sp]
.Lpu_ret:
    add     sp, sp, #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_delete_lv: apaga propriedade do alvo atual -> w0 bool
js_delete_lv:
    stp     x29, x30, [sp, #-16]!
    LDGW    w2, js_lv_kind
    cmp     w2, #2
    b.eq    1f
    cmp     w2, #3
    b.ne    8f
    // indice: so objeto com chave string
    LDG     x0, js_lv_obj_tag
    cmp     x0, #JS_OBJ
    b.ne    8f
    LDG     x0, js_lv_key_tag
    cmp     x0, #JS_STR
    b.ne    8f
    LDG     x0, js_lv_obj_pay
    LDG     x1, js_lv_key_pay
    ldr     x2, [x1]
    add     x1, x1, #8
    bl      js_obj_delete_prop
    b       9f
1:  LDG     x0, js_lv_obj_tag
    cmp     x0, #JS_OBJ
    b.ne    8f
    LDG     x0, js_lv_obj_pay
    LDG     x1, js_lv_name_ptr
    LDG     x2, js_lv_name_len
    bl      js_obj_delete_prop
    b       9f
8:  mov     w0, #1
9:  ldp     x29, x30, [sp], #16
    ret

// js_obj_delete_prop: x0=obj x1=ptr x2=len -> w0=1 sempre
js_obj_delete_prop:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    bl      js_obj_find_prop
    cbz     x0, 8f
    mov     x20, x0                 // prop a apagar
    ldr     x2, [x19, #8]           // count
    ldr     x3, [x19, #24]          // props
    add     x3, x3, x2, lsl #5      // fim
    add     x4, x20, #32            // seguinte
1:  cmp     x4, x3
    b.ge    2f
    ldp     x5, x6, [x4]
    stp     x5, x6, [x20]
    ldp     x5, x6, [x4, #16]
    stp     x5, x6, [x20, #16]
    add     x20, x20, #32
    add     x4, x4, #32
    b       1b
2:  ldr     x2, [x19, #8]
    sub     x2, x2, #1
    str     x2, [x19, #8]
8:  mov     w0, #1
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// Expressao (Pratt): atribuicao, ternario, binarios
// ============================================================
.equ OP_AND, 21
.equ OP_OR,  22
.equ OP_NULLISH, 23
.equ OP_ASSIGN, 24              // w3 guarda OP_* composto ou 0
.equ OP_COMMA, 25

// js_peek_binop: -> w0=op (0 nenhum) w1=bp w2=len w3=composto
// Nao consome. '?' ternario e '=>' nao sao binarios aqui.
js_peek_binop:
    stp     x29, x30, [sp, #-16]!
    bl      js_skip_ws
    LDG     x9, js_pos
    LDG     x10, js_end
    sub     x11, x10, x9            // restantes
    cbz     x11, .Lpb_none
    ldrb    w12, [x9]               // c0
    cmp     w12, #','
    b.ne    3f
    mov     w0, #OP_COMMA
    mov     w1, #1
    mov     w2, #1
    mov     w3, #0
    b       9f
3:
    mov     w13, #0                 // c1
    cmp     x11, #2
    b.lt    1f
    ldrb    w13, [x9, #1]
1:  mov     w14, #0                 // c2
    cmp     x11, #3
    b.lt    2f
    ldrb    w14, [x9, #2]
2:  // tres caracteres
    cmp     w12, #'='
    b.ne    21f
    cmp     w13, #'='
    b.ne    .Lpb_assign_plain
    cmp     w14, #'='
    b.eq    .Lpb_seq
    mov     w0, #OP_EQ
    mov     w1, #9
    mov     w2, #2
    mov     w3, #0
    b       9f
21: cmp     w12, #'!'
    b.ne    22f
    cmp     w13, #'='
    b.ne    .Lpb_none
    cmp     w14, #'='
    b.eq    .Lpb_sne
    mov     w0, #OP_NE
    mov     w1, #9
    mov     w2, #2
    mov     w3, #0
    b       9f
22: cmp     w12, #'>'
    b.ne    23f
    cmp     w13, #'>'
    b.ne    221f
    cmp     w14, #'>'
    b.eq    .Lpb_ushr
    cmp     w14, #'='
    b.eq    .Lpb_shr_assign
    mov     w0, #OP_SHR
    mov     w1, #11
    mov     w2, #2
    mov     w3, #0
    b       9f
221: cmp     w13, #'='
    b.ne    222f
    mov     w0, #OP_GE
    mov     w1, #10
    mov     w2, #2
    mov     w3, #0
    b       9f
222: mov     w0, #OP_GT
    mov     w1, #10
    mov     w2, #1
    mov     w3, #0
    b       9f
23: cmp     w12, #'<'
    b.ne    24f
    cmp     w13, #'<'
    b.ne    231f
    cmp     w14, #'='
    b.eq    .Lpb_shl_assign
    mov     w0, #OP_SHL
    mov     w1, #11
    mov     w2, #2
    mov     w3, #0
    b       9f
231: cmp     w13, #'='
    b.ne    232f
    mov     w0, #OP_LE
    mov     w1, #10
    mov     w2, #2
    mov     w3, #0
    b       9f
232: mov     w0, #OP_LT
    mov     w1, #10
    mov     w2, #1
    mov     w3, #0
    b       9f
24: cmp     w12, #'*'
    b.ne    25f
    cmp     w13, #'*'
    b.ne    241f
    cmp     w14, #'='
    b.eq    .Lpb_pow_assign
    mov     w0, #OP_POW
    mov     w1, #14
    mov     w2, #2
    mov     w3, #0
    b       9f
241: cmp     w13, #'='
    b.eq    .Lpb_mul_assign
    mov     w0, #OP_MUL
    mov     w1, #13
    mov     w2, #1
    mov     w3, #0
    b       9f
25: cmp     w12, #'&'
    b.ne    26f
    cmp     w13, #'&'
    b.ne    251f
    mov     w0, #OP_AND
    mov     w1, #5
    mov     w2, #2
    mov     w3, #0
    b       9f
251: cmp     w13, #'='
    b.eq    .Lpb_band_assign
    mov     w0, #OP_BAND
    mov     w1, #8
    mov     w2, #1
    mov     w3, #0
    b       9f
26: cmp     w12, #'|'
    b.ne    27f
    cmp     w13, #'|'
    b.ne    261f
    mov     w0, #OP_OR
    mov     w1, #4
    mov     w2, #2
    mov     w3, #0
    b       9f
261: cmp     w13, #'='
    b.eq    .Lpb_bor_assign
    mov     w0, #OP_BOR
    mov     w1, #6
    mov     w2, #1
    mov     w3, #0
    b       9f
27: cmp     w12, #'?'
    b.ne    28f
    cmp     w13, #'?'
    b.ne    .Lpb_none               // '?' ternario
    mov     w0, #OP_NULLISH
    mov     w1, #4
    mov     w2, #2
    mov     w3, #0
    b       9f
28: // atribuicoes compostas de 2 chars e binarios simples
    cmp     w13, #'='
    b.ne    29f
    cmp     w12, #'+'
    b.eq    .Lpb_add_assign
    cmp     w12, #'-'
    b.eq    .Lpb_sub_assign
    cmp     w12, #'/'
    b.eq    .Lpb_div_assign
    cmp     w12, #'%'
    b.eq    .Lpb_mod_assign
    cmp     w12, #'^'
    b.eq    .Lpb_bxor_assign
29: cmp     w12, #'+'
    b.ne    30f
    mov     w0, #OP_ADD
    mov     w1, #12
    mov     w2, #1
    mov     w3, #0
    b       9f
30: cmp     w12, #'-'
    b.ne    31f
    mov     w0, #OP_SUB
    mov     w1, #12
    mov     w2, #1
    mov     w3, #0
    b       9f
31: cmp     w12, #'/'
    b.ne    32f
    mov     w0, #OP_DIV
    mov     w1, #13
    mov     w2, #1
    mov     w3, #0
    b       9f
32: cmp     w12, #'%'
    b.ne    33f
    mov     w0, #OP_MOD
    mov     w1, #13
    mov     w2, #1
    mov     w3, #0
    b       9f
33: cmp     w12, #'^'
    b.ne    .Lpb_none
    mov     w0, #OP_BXOR
    mov     w1, #7
    mov     w2, #1
    mov     w3, #0
    b       9f
.Lpb_seq:
    mov     w0, #OP_SEQ
    mov     w1, #9
    mov     w2, #3
    mov     w3, #0
    b       9f
.Lpb_sne:
    mov     w0, #OP_SNE
    mov     w1, #9
    mov     w2, #3
    mov     w3, #0
    b       9f
.Lpb_ushr:
    // >>> ou >>>=
    cmp     x11, #4
    b.lt    1f
    ldrb    w14, [x9, #3]
    cmp     w14, #'='
    b.eq    .Lpb_ushr_assign
1:  mov     w0, #OP_USHR
    mov     w1, #11
    mov     w2, #3
    mov     w3, #0
    b       9f
.Lpb_assign_plain:
    cmp     w13, #'>'
    b.eq    .Lpb_none               // =>
    mov     w0, #OP_ASSIGN
    mov     w1, #2
    mov     w2, #1
    mov     w3, #0
    b       9f
.Lpb_add_assign:
    mov     w3, #OP_ADD
    b       .Lpb_compound2
.Lpb_sub_assign:
    mov     w3, #OP_SUB
    b       .Lpb_compound2
.Lpb_mul_assign:
    mov     w3, #OP_MUL
    b       .Lpb_compound2
.Lpb_div_assign:
    mov     w3, #OP_DIV
    b       .Lpb_compound2
.Lpb_mod_assign:
    mov     w3, #OP_MOD
    b       .Lpb_compound2
.Lpb_band_assign:
    mov     w3, #OP_BAND
    b       .Lpb_compound2
.Lpb_bor_assign:
    mov     w3, #OP_BOR
    b       .Lpb_compound2
.Lpb_bxor_assign:
    mov     w3, #OP_BXOR
.Lpb_compound2:
    mov     w0, #OP_ASSIGN
    mov     w1, #2
    mov     w2, #2
    b       9f
.Lpb_pow_assign:
    mov     w3, #OP_POW
    b       .Lpb_compound3
.Lpb_shl_assign:
    mov     w3, #OP_SHL
    b       .Lpb_compound3
.Lpb_shr_assign:
    mov     w3, #OP_SHR
    b       .Lpb_compound3
.Lpb_compound3:
    mov     w0, #OP_ASSIGN
    mov     w1, #2
    mov     w2, #3
    b       9f
.Lpb_ushr_assign:
    mov     w0, #OP_ASSIGN
    mov     w1, #2
    mov     w2, #4
    mov     w3, #OP_USHR
    b       9f
.Lpb_none:
    mov     w0, #0
    mov     w1, #0
    mov     w2, #0
    mov     w3, #0
9:  ldp     x29, x30, [sp], #16
    ret

// js_parse_expr: w0=min_bp -> valor
// locais: [sp] lhs, [sp+16] lv capturado (48), [sp+64] min_bp
//         [sp+72] op/bp/len/composto, [sp+88] rhs
js_parse_expr:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    sub     sp, sp, #112
    str     w0, [sp, #64]
    LDGW    w2, js_depth
    add     w2, w2, #1
    cmp     w2, #JS_PARSE_DEPTH_MAX
    b.le    1f
    adrp    x0, js_msg_too_deep
    add     x0, x0, :lo12:js_msg_too_deep
    bl      js_syntax
    RETUNDEF
    b       .Lpe_ret
1:  STGW    w2, js_depth
    bl      js_parse_unary
    stp     x0, x1, [sp]
    BERR    .Lpe_done
    BFLOW   .Lpe_done
.Lpe_loop:
    BFLOW   .Lpe_done
    bl      js_step
    BERR    .Lpe_done
    // ternario?
    bl      js_peek
    cmp     w0, #'?'
    b.ne    .Lpe_binop
    mov     w0, #1
    bl      js_char_at
    cmp     w0, #'?'
    b.eq    .Lpe_binop              // ?? e binario
    ldr     w2, [sp, #64]
    cmp     w2, #3
    b.gt    .Lpe_done
    mov     x0, #1
    bl      js_advance
    LDGW    w2, js_skip
    cbnz    w2, .Lpe_tern_skip_both
    ldp     x0, x1, [sp]
    bl      js_truthy
    cbz     w0, .Lpe_tern_false
    mov     w0, #2
    bl      js_parse_expr
    stp     x0, x1, [sp]
    BERR    .Lpe_done
    mov     w0, #':'
    adrp    x1, js_msg_expected_colon
    add     x1, x1, :lo12:js_msg_expected_colon
    bl      js_expect
    cbz     w0, .Lpe_done
    LDGW    w2, js_skip
    add     w2, w2, #1
    STGW    w2, js_skip
    mov     w0, #3
    bl      js_parse_expr
    LDGW    w2, js_skip
    sub     w2, w2, #1
    STGW    w2, js_skip
    bl      js_lv_clear
    b       .Lpe_loop
.Lpe_tern_false:
    LDGW    w2, js_skip
    add     w2, w2, #1
    STGW    w2, js_skip
    mov     w0, #2
    bl      js_parse_expr
    LDGW    w2, js_skip
    sub     w2, w2, #1
    STGW    w2, js_skip
    BERR    .Lpe_done
    mov     w0, #':'
    adrp    x1, js_msg_expected_colon
    add     x1, x1, :lo12:js_msg_expected_colon
    bl      js_expect
    cbz     w0, .Lpe_done
    mov     w0, #3
    bl      js_parse_expr
    stp     x0, x1, [sp]
    bl      js_lv_clear
    b       .Lpe_loop
.Lpe_tern_skip_both:
    mov     w0, #2
    bl      js_parse_expr
    BERR    .Lpe_done
    mov     w0, #':'
    adrp    x1, js_msg_expected_colon
    add     x1, x1, :lo12:js_msg_expected_colon
    bl      js_expect
    cbz     w0, .Lpe_done
    mov     w0, #3
    bl      js_parse_expr
    bl      js_lv_clear
    b       .Lpe_loop
.Lpe_binop:
    bl      js_peek_binop
    cbz     w0, .Lpe_done
    ldr     w4, [sp, #64]
    cmp     w1, w4
    b.lt    .Lpe_done
    stp     w0, w1, [sp, #72]
    stp     w2, w3, [sp, #80]
    mov     x0, x2
    bl      js_advance
    ldr     w0, [sp, #72]
    cmp     w0, #OP_ASSIGN
    b.eq    .Lpe_assign
    cmp     w0, #OP_AND
    b.eq    .Lpe_short
    cmp     w0, #OP_OR
    b.eq    .Lpe_short
    cmp     w0, #OP_NULLISH
    b.eq    .Lpe_short
    cmp     w0, #OP_COMMA
    b.ne    .Lpe_binary
    mov     w0, #2
    bl      js_parse_expr
    stp     x0, x1, [sp]
    BERR    .Lpe_done
    bl      js_lv_clear
    b       .Lpe_loop
.Lpe_binary:
    // binario normal
    ldr     w1, [sp, #76]           // bp
    ldr     w0, [sp, #72]
    cmp     w0, #OP_POW
    b.eq    1f
    add     w1, w1, #1
1:  mov     w0, w1
    bl      js_parse_expr
    stp     x0, x1, [sp, #88]
    BERR    .Lpe_done
    BFLOW   .Lpe_done
    LDGW    w2, js_skip
    cbnz    w2, .Lpe_skip_result
    ldr     w0, [sp, #72]
    ldp     x1, x2, [sp]
    ldp     x3, x4, [sp, #88]
    bl      js_binop
    stp     x0, x1, [sp]
    bl      js_lv_clear
    BERR    .Lpe_done
    b       .Lpe_loop
.Lpe_skip_result:
    mov     x0, #JS_UNDEF
    mov     x1, #0
    stp     x0, x1, [sp]
    bl      js_lv_clear
    b       .Lpe_loop
.Lpe_short:
    LDGW    w2, js_skip
    cbnz    w2, .Lpe_short_skip_rhs
    ldp     x0, x1, [sp]
    ldr     w3, [sp, #72]
    cmp     w3, #OP_NULLISH
    b.ne    1f
    cmp     x0, #JS_NULL
    b.eq    .Lpe_short_eval
    cmp     x0, #JS_UNDEF
    b.eq    .Lpe_short_eval
    b       .Lpe_short_skip_rhs
1:  bl      js_truthy
    ldr     w3, [sp, #72]
    cmp     w3, #OP_AND
    b.ne    2f
    cbz     w0, .Lpe_short_skip_rhs
    b       .Lpe_short_eval
2:  cbnz    w0, .Lpe_short_skip_rhs
.Lpe_short_eval:
    ldr     w0, [sp, #76]
    add     w0, w0, #1
    bl      js_parse_expr
    stp     x0, x1, [sp]
    bl      js_lv_clear
    BERR    .Lpe_done
    b       .Lpe_loop
.Lpe_short_skip_rhs:
    LDGW    w2, js_skip
    add     w2, w2, #1
    STGW    w2, js_skip
    ldr     w0, [sp, #76]
    add     w0, w0, #1
    bl      js_parse_expr
    LDGW    w2, js_skip
    sub     w2, w2, #1
    STGW    w2, js_skip
    bl      js_lv_clear
    BERR    .Lpe_done
    b       .Lpe_loop
.Lpe_assign:
    LDGW    w2, js_lv_kind
    cbnz    w2, 1f
    adrp    x0, js_msg_bad_target
    add     x0, x0, :lo12:js_msg_bad_target
    bl      js_syntax
    b       .Lpe_done
1:  // capturar descritor lv
    LDGW    w2, js_lv_kind
    str     w2, [sp, #16]
    LDG     x2, js_lv_name_ptr
    str     x2, [sp, #24]
    LDG     x2, js_lv_name_len
    str     x2, [sp, #32]
    LDG     x2, js_lv_obj_tag
    str     x2, [sp, #40]
    LDG     x2, js_lv_obj_pay
    str     x2, [sp, #48]
    LDG     x2, js_lv_key_tag
    str     x2, [sp, #56]
    LDG     x2, js_lv_key_pay
    str     x2, [sp, #104]
    mov     w0, #2
    bl      js_parse_expr
    stp     x0, x1, [sp, #88]
    BERR    .Lpe_done
    BFLOW   .Lpe_done
    LDGW    w2, js_skip
    cbnz    w2, .Lpe_skip_result
    // repor descritor
    ldr     w2, [sp, #16]
    STGW    w2, js_lv_kind
    ldr     x2, [sp, #24]
    STG     x2, js_lv_name_ptr
    ldr     x2, [sp, #32]
    STG     x2, js_lv_name_len
    ldr     x2, [sp, #40]
    STG     x2, js_lv_obj_tag
    ldr     x2, [sp, #48]
    STG     x2, js_lv_obj_pay
    ldr     x2, [sp, #56]
    STG     x2, js_lv_key_tag
    ldr     x2, [sp, #104]
    STG     x2, js_lv_key_pay
    ldr     w3, [sp, #84]           // composto
    cbz     w3, 2f
    bl      js_lv_get
    BERR    .Lpe_done
    mov     x2, x1
    mov     x1, x0
    ldr     w0, [sp, #84]
    // js_binop: w0=op x1=ltag x2=lpay x3=rtag x4=rpay
    ldp     x3, x4, [sp, #88]
    bl      js_binop
    stp     x0, x1, [sp, #88]
    BERR    .Lpe_done
    // lv pode ter sido limpo pelo binop? nao; mas repor kind
    ldr     w2, [sp, #16]
    STGW    w2, js_lv_kind
2:  ldp     x0, x1, [sp, #88]
    stp     x0, x1, [sp]
    bl      js_lv_set
    bl      js_lv_clear
    BERR    .Lpe_done
    b       .Lpe_loop
.Lpe_done:
    ldp     x0, x1, [sp]
    LDGW    w2, js_depth
    sub     w2, w2, #1
    STGW    w2, js_depth
.Lpe_ret:
    add     sp, sp, #112
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// Instrucoes
// ============================================================
// js_parse_statements: w0=char fim ('}' ou 0=EOF)
//                      w1=1 parar em case/default (switch)
js_parse_statements:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     w19, w0
    mov     w20, w1
1:  BERR    9f
    BFLOW   9f
    bl      js_peek
    cbz     w0, 9f
    cmp     w0, w19
    b.eq    9f
    cbz     w20, 2f
    adrp    x0, js_kw_case
    add     x0, x0, :lo12:js_kw_case
    bl      js_peek_kw
    cbnz    w0, 9f
    adrp    x0, js_kw_default
    add     x0, x0, :lo12:js_kw_default
    bl      js_peek_kw
    cbnz    w0, 9f
2:  bl      js_parse_statement
    b       1b
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_prescan_block: js_pos apos '{' -> x0=pos apos '}' (ou 0)
// Analisa em skip sem efeitos; erros de sintaxe propagam.
js_prescan_block:
    stp     x29, x30, [sp, #-16]!
    LDGW    w2, js_skip
    add     w2, w2, #1
    STGW    w2, js_skip
    mov     w0, #'}'
    mov     w1, #0
    bl      js_parse_statements
    LDGW    w2, js_skip
    sub     w2, w2, #1
    STGW    w2, js_skip
    BERR    8f
    mov     w0, #'}'
    adrp    x1, js_msg_expected_brace
    add     x1, x1, :lo12:js_msg_expected_brace
    bl      js_expect
    cbz     w0, 8f
    LDG     x0, js_pos
    ldp     x29, x30, [sp], #16
    ret
8:  mov     x0, #0
    ldp     x29, x30, [sp], #16
    ret

// js_skip_statement: analisa uma instrucao em modo skip
js_skip_statement:
    stp     x29, x30, [sp, #-16]!
    LDGW    w2, js_skip
    add     w2, w2, #1
    STGW    w2, js_skip
    bl      js_parse_statement
    LDGW    w2, js_skip
    sub     w2, w2, #1
    STGW    w2, js_skip
    ldp     x29, x30, [sp], #16
    ret

// js_declare_var: x0=ptr x1=len x2=tag x3=pay w4=is_const
// Declara no ambito atual (nada em skip).
js_declare_var:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    str     w4, [sp, #-16]!
    LDGW    w2, js_skip
    cbnz    w2, 9f
    LDG     x0, js_env
    mov     x1, x19
    mov     x2, x20
    mov     x3, x21
    mov     x4, x22
    ldr     w5, [sp]
    bl      js_env_declare
9:  add     sp, sp, #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_parse_decl_list: w0=is_const; palavra-chave ja consumida.
// Declaradores separados por virgulas; ';' opcional consumido.
js_parse_decl_list:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     w19, w0
1:  bl      js_parse_ident
    cbnz    x1, 2f
    adrp    x0, js_msg_var_name
    add     x0, x0, :lo12:js_msg_var_name
    bl      js_syntax
    b       9f
2:  mov     x21, x0
    mov     x22, x1
    // declarar ja (var x = x le undefined; closure ve a var)
    mov     x2, #JS_UNDEF
    mov     x3, #0
    mov     w4, #0
    bl      js_declare_var
    mov     w0, #'='
    bl      js_eat
    cbnz    w0, 3f
    cbz     w19, 4f
    adrp    x0, js_msg_const_init
    add     x0, x0, :lo12:js_msg_const_init
    bl      js_syntax
    b       9f
3:  mov     w0, #2
    bl      js_parse_expr
    BERR    9f
    BFLOW   9f
    mov     x2, x0
    mov     x3, x1
    mov     x0, x21
    mov     x1, x22
    mov     w4, w19
    bl      js_declare_var
4:  mov     w0, #','
    bl      js_eat
    cbnz    w0, 1b
    mov     w0, #';'
    bl      js_eat
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_parse_statement: uma instrucao
js_parse_statement:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    bl      js_step
    BERR    .Lst_ret
    bl      js_peek
    mov     w19, w0
    cbz     w19, .Lst_ret
    cmp     w19, #';'
    b.ne    1f
    mov     x0, #1
    bl      js_advance
    b       .Lst_ret
1:  cmp     w19, #'{'
    b.ne    2f
    mov     x0, #1
    bl      js_advance
    mov     w0, #'}'
    mov     w1, #0
    bl      js_parse_statements
    BERR    .Lst_ret
    BFLOW   .Lst_ret
    mov     w0, #'}'
    adrp    x1, js_msg_expected_brace
    add     x1, x1, :lo12:js_msg_expected_brace
    bl      js_expect
    b       .Lst_ret
2:  adrp    x0, js_kw_var
    add     x0, x0, :lo12:js_kw_var
    bl      js_match_kw
    cbz     w0, 3f
    mov     w0, #0
    bl      js_parse_decl_list
    b       .Lst_ret
3:  adrp    x0, js_kw_const
    add     x0, x0, :lo12:js_kw_const
    bl      js_match_kw
    cbz     w0, 4f
    mov     w0, #1
    bl      js_parse_decl_list
    b       .Lst_ret
4:  adrp    x0, js_kw_let
    add     x0, x0, :lo12:js_kw_let
    bl      js_peek_kw
    cbz     w0, 5f
    // let so e declaracao se seguir identificador
    LDG     x20, js_pos
    adrp    x0, js_kw_let
    add     x0, x0, :lo12:js_kw_let
    bl      js_match_kw
    bl      js_parse_ident
    cbz     x1, 41f
    // voltar atras e declarar normalmente
    STG     x20, js_pos
    adrp    x0, js_kw_let
    add     x0, x0, :lo12:js_kw_let
    bl      js_match_kw
    mov     w0, #0
    bl      js_parse_decl_list
    b       .Lst_ret
41: STG     x20, js_pos
5:  adrp    x0, js_kw_function
    add     x0, x0, :lo12:js_kw_function
    bl      js_peek_kw
    cbz     w0, 6f
    adrp    x0, js_kw_function
    add     x0, x0, :lo12:js_kw_function
    bl      js_match_kw
    bl      js_parse_ident
    cbnz    x1, 51f
    adrp    x0, js_msg_func_name
    add     x0, x0, :lo12:js_msg_func_name
    bl      js_syntax
    b       .Lst_ret
51: mov     x19, x0
    mov     x20, x1
    bl      js_parse_function_tail
    BERR    .Lst_ret
    mov     x2, x0
    mov     x3, x1
    mov     x0, x19
    mov     x1, x20
    mov     w4, #0
    bl      js_declare_var
    b       .Lst_ret
6:  adrp    x0, js_kw_if
    add     x0, x0, :lo12:js_kw_if
    bl      js_peek_kw
    cbz     w0, 7f
    bl      js_parse_if
    b       .Lst_ret
7:  adrp    x0, js_kw_while
    add     x0, x0, :lo12:js_kw_while
    bl      js_peek_kw
    cbz     w0, 8f
    bl      js_parse_while
    b       .Lst_ret
8:  adrp    x0, js_kw_do
    add     x0, x0, :lo12:js_kw_do
    bl      js_peek_kw
    cbz     w0, 9f
    bl      js_parse_do
    b       .Lst_ret
9:  adrp    x0, js_kw_for
    add     x0, x0, :lo12:js_kw_for
    bl      js_peek_kw
    cbz     w0, 10f
    bl      js_parse_for
    b       .Lst_ret
10: adrp    x0, js_kw_switch
    add     x0, x0, :lo12:js_kw_switch
    bl      js_peek_kw
    cbz     w0, 11f
    bl      js_parse_switch
    b       .Lst_ret
11: adrp    x0, js_kw_try
    add     x0, x0, :lo12:js_kw_try
    bl      js_peek_kw
    cbz     w0, 12f
    bl      js_parse_try
    b       .Lst_ret
12: adrp    x0, js_kw_return
    add     x0, x0, :lo12:js_kw_return
    bl      js_match_kw
    cbz     w0, 13f
    bl      js_peek
    cbz     w0, .Lst_return_undef
    cmp     w0, #';'
    b.eq    .Lst_return_undef
    cmp     w0, #'}'
    b.eq    .Lst_return_undef
    mov     w0, #0
    bl      js_parse_expr
    BERR    .Lst_ret
    BFLOW   .Lst_ret
    LDGW    w2, js_skip
    cbnz    w2, .Lst_semi
    STG     x0, js_ret_tag
    STG     x1, js_ret_pay
    mov     w2, #JS_FLOW_RET
    STGW    w2, js_flow
    b       .Lst_semi
.Lst_return_undef:
    LDGW    w2, js_skip
    cbnz    w2, .Lst_semi
    STG     xzr, js_ret_tag
    STG     xzr, js_ret_pay
    mov     w2, #JS_FLOW_RET
    STGW    w2, js_flow
    b       .Lst_semi
13: adrp    x0, js_kw_throw
    add     x0, x0, :lo12:js_kw_throw
    bl      js_match_kw
    cbz     w0, 14f
    mov     w0, #0
    bl      js_parse_expr
    BERR    .Lst_ret
    BFLOW   .Lst_ret
    LDGW    w2, js_skip
    cbnz    w2, .Lst_semi
    STG     x0, js_ret_tag
    STG     x1, js_ret_pay
    mov     w2, #JS_FLOW_THROW
    STGW    w2, js_flow
    b       .Lst_semi
14: adrp    x0, js_kw_break
    add     x0, x0, :lo12:js_kw_break
    bl      js_match_kw
    cbz     w0, 15f
    LDGW    w2, js_skip
    cbnz    w2, .Lst_semi
    mov     w2, #JS_FLOW_BREAK
    STGW    w2, js_flow
    b       .Lst_semi
15: adrp    x0, js_kw_continue
    add     x0, x0, :lo12:js_kw_continue
    bl      js_match_kw
    cbz     w0, 16f
    LDGW    w2, js_skip
    cbnz    w2, .Lst_semi
    mov     w2, #JS_FLOW_CONT
    STGW    w2, js_flow
    b       .Lst_semi
16: adrp    x0, js_kw_debugger
    add     x0, x0, :lo12:js_kw_debugger
    bl      js_match_kw
    cbnz    w0, .Lst_semi
    adrp    x0, js_kw_else
    add     x0, x0, :lo12:js_kw_else
    bl      js_peek_kw
    cbz     w0, 17f
    adrp    x0, js_msg_else
    add     x0, x0, :lo12:js_msg_else
    bl      js_syntax
    b       .Lst_ret
17: // instrucao-expressao
    mov     w0, #0
    bl      js_parse_expr
    BERR    .Lst_ret
    BFLOW   .Lst_ret
    LDGW    w2, js_skip
    cbnz    w2, .Lst_semi
    STG     x0, js_last_tag
    STG     x1, js_last_pay
.Lst_semi:
    mov     w0, #';'
    bl      js_eat
.Lst_ret:
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_parse_if
js_parse_if:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    adrp    x0, js_kw_if
    add     x0, x0, :lo12:js_kw_if
    bl      js_match_kw
    mov     w0, #'('
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    cbz     w0, 9f
    mov     w0, #0
    bl      js_parse_expr
    BERR    9f
    BFLOW   9f
    stp     x0, x1, [sp, #-16]!
    mov     w0, #')'
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    ldp     x0, x1, [sp], #16
    BERR    9f
    LDGW    w2, js_skip
    cbnz    w2, .Lif_skip_both
    bl      js_truthy
    cbz     w0, .Lif_false
    bl      js_parse_statement
    BERR    9f
    BFLOW   9f
    adrp    x0, js_kw_else
    add     x0, x0, :lo12:js_kw_else
    bl      js_match_kw
    cbz     w0, 9f
    bl      js_skip_statement
    b       9f
.Lif_false:
    bl      js_skip_statement
    BERR    9f
    adrp    x0, js_kw_else
    add     x0, x0, :lo12:js_kw_else
    bl      js_match_kw
    cbz     w0, 9f
    bl      js_parse_statement
    b       9f
.Lif_skip_both:
    bl      js_parse_statement
    BERR    9f
    adrp    x0, js_kw_else
    add     x0, x0, :lo12:js_kw_else
    bl      js_match_kw
    cbz     w0, 9f
    bl      js_parse_statement
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_parse_while: corpo re-analisado a cada iteracao
js_parse_while:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    adrp    x0, js_kw_while
    add     x0, x0, :lo12:js_kw_while
    bl      js_match_kw
    mov     w0, #'('
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    cbz     w0, 9f
    LDG     x19, js_pos             // cond_pos
    // pre-varredura em skip p/ achar o corpo (sem efeitos)
    LDGW    w2, js_skip
    add     w2, w2, #1
    STGW    w2, js_skip
    mov     w0, #0
    bl      js_parse_expr
    LDGW    w2, js_skip
    sub     w2, w2, #1
    STGW    w2, js_skip
    BERR    9f
    mov     w0, #')'
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    cbz     w0, 9f
    LDG     x20, js_pos             // body_pos
    LDGW    w2, js_skip
    cbnz    w2, .Lwh_skip
    bl      js_skip_statement       // pre-varredura: body_end
    BERR    9f
    LDG     x21, js_pos             // body_end
.Lwh_loop:
    bl      js_step
    BERR    9f
    STG     x19, js_pos
    mov     w0, #0
    bl      js_parse_expr
    BERR    9f
    BFLOW   9f
    stp     x0, x1, [sp, #-16]!
    mov     w0, #')'
    bl      js_eat
    ldp     x0, x1, [sp], #16
    bl      js_truthy
    cbnz    w0, 1f
    STG     x20, js_pos
    bl      js_skip_statement
    b       9f
1:  STG     x20, js_pos
    bl      js_parse_statement
    BERR    9f
    LDGW    w2, js_flow
    cbz     w2, .Lwh_loop
    cmp     w2, #JS_FLOW_CONT
    b.ne    2f
    STGW    wzr, js_flow
    b       .Lwh_loop
2:  cmp     w2, #JS_FLOW_BREAK
    b.ne    9f                      // return/throw propagam
    STGW    wzr, js_flow
    STG     x21, js_pos
    b       9f
.Lwh_skip:
    STG     x20, js_pos
    bl      js_parse_statement       // ja em skip
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_parse_do
js_parse_do:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    adrp    x0, js_kw_do
    add     x0, x0, :lo12:js_kw_do
    bl      js_match_kw
    LDG     x19, js_pos             // body_pos
    LDGW    w2, js_skip
    cbnz    w2, .Ldo_skip
    bl      js_skip_statement
    BERR    9f
    LDG     x20, js_pos             // body_end
.Ldo_loop:
    bl      js_step
    BERR    9f
    STG     x19, js_pos
    bl      js_parse_statement
    BERR    9f
    LDGW    w2, js_flow
    cmp     w2, #JS_FLOW_BREAK
    b.eq    .Ldo_break
    cmp     w2, #JS_FLOW_CONT
    b.eq    1f
    cbnz    w2, 9f                  // return/throw
1:  STGW    wzr, js_flow
    STG     x20, js_pos
    adrp    x0, js_kw_while
    add     x0, x0, :lo12:js_kw_while
    adrp    x1, js_msg_expected_while
    add     x1, x1, :lo12:js_msg_expected_while
    // js_expect_kw inline: match ou erro
    bl      js_match_kw
    cbnz    w0, 2f
    adrp    x0, js_msg_expected_while
    add     x0, x0, :lo12:js_msg_expected_while
    bl      js_syntax
    b       9f
2:  mov     w0, #'('
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    cbz     w0, 9f
    mov     w0, #0
    bl      js_parse_expr
    BERR    9f
    BFLOW   9f
    stp     x0, x1, [sp, #-16]!
    mov     w0, #')'
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    ldp     x0, x1, [sp], #16
    BERR    9f
    mov     w21, w0
    str     x1, [sp, #-16]!
    mov     w0, #';'
    bl      js_eat
    ldr     x1, [sp], #16
    mov     x0, x21
    bl      js_truthy
    cbnz    w0, .Ldo_loop
    b       9f
.Ldo_break:
    STGW    wzr, js_flow
    STG     x20, js_pos
    // consumir while (...) em skip
    adrp    x0, js_kw_while
    add     x0, x0, :lo12:js_kw_while
    bl      js_match_kw
    cbz     w0, 9f
    mov     w0, #'('
    bl      js_eat
    LDGW    w2, js_skip
    add     w2, w2, #1
    STGW    w2, js_skip
    mov     w0, #0
    bl      js_parse_expr
    LDGW    w2, js_skip
    sub     w2, w2, #1
    STGW    w2, js_skip
    mov     w0, #')'
    bl      js_eat
    mov     w0, #';'
    bl      js_eat
    b       9f
.Ldo_skip:
    bl      js_parse_statement
    adrp    x0, js_kw_while
    add     x0, x0, :lo12:js_kw_while
    bl      js_match_kw
    mov     w0, #'('
    bl      js_eat
    mov     w0, #0
    bl      js_parse_expr
    mov     w0, #')'
    bl      js_eat
    mov     w0, #';'
    bl      js_eat
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_parse_for: for / for-of / for-in
// locais: 0 cond_pos 8 update_pos 16 body_pos 24 body_end
//  32 mode(w) 36 cond_empty 40 update_empty 44 is_const
//  48 nome_ptr 56 nome_len 64 iter_tag 72 iter_pay 80 indice
//  88 lv_kind(w) 96 lv_nome_ptr 104 lv_nome_len 112 lv_obj_tag
//  120 lv_obj_pay 128 lv_key_tag 136 lv_key_pay 144 chaves
//  152 decl_flag(w)
js_parse_for:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    sub     sp, sp, #160
    str     wzr, [sp, #32]
    str     wzr, [sp, #44]
    str     wzr, [sp, #152]
    adrp    x0, js_kw_for
    add     x0, x0, :lo12:js_kw_for
    bl      js_match_kw
    mov     w0, #'('
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    cbz     w0, .Lfor_ret
    mov     w0, #';'
    bl      js_eat
    cbnz    w0, .Lfor_normal_setup
    // declaracao?
    adrp    x0, js_kw_var
    add     x0, x0, :lo12:js_kw_var
    bl      js_match_kw
    cbnz    w0, .Lfor_decl
    adrp    x0, js_kw_let
    add     x0, x0, :lo12:js_kw_let
    bl      js_match_kw
    cbnz    w0, .Lfor_decl
    adrp    x0, js_kw_const
    add     x0, x0, :lo12:js_kw_const
    bl      js_match_kw
    cbz     w0, .Lfor_expr_init
    mov     w2, #1
    str     w2, [sp, #44]
.Lfor_decl:
    bl      js_parse_ident
    cbnz    x1, 1f
    adrp    x0, js_msg_var_name
    add     x0, x0, :lo12:js_msg_var_name
    bl      js_syntax
    b       .Lfor_ret
1:  str     x0, [sp, #48]
    str     x1, [sp, #56]
    adrp    x0, js_kw_of
    add     x0, x0, :lo12:js_kw_of
    bl      js_peek_kw
    cbnz    w0, .Lfor_of_decl
    adrp    x0, js_kw_in
    add     x0, x0, :lo12:js_kw_in
    bl      js_peek_kw
    cbnz    w0, .Lfor_in_decl
    // declaradores normais (primeiro ja lido)
    mov     w2, #1
    str     w2, [sp, #152]          // (reutilizado: ha declaracao)
.Lfor_decl_loop:
    ldr     x0, [sp, #48]
    ldr     x1, [sp, #56]
    mov     x2, #JS_UNDEF
    mov     x3, #0
    mov     w4, #0
    bl      js_declare_var
    mov     w0, #'='
    bl      js_eat
    cbz     w0, 2f
    mov     w0, #2
    bl      js_parse_expr
    BERR    .Lfor_ret
    BFLOW   .Lfor_ret
    mov     x2, x0
    mov     x3, x1
    ldr     x0, [sp, #48]
    ldr     x1, [sp, #56]
    ldr     w4, [sp, #44]
    bl      js_declare_var
2:  mov     w0, #','
    bl      js_eat
    cbz     w0, 3f
    bl      js_parse_ident
    cbnz    x1, 21f
    adrp    x0, js_msg_var_name
    add     x0, x0, :lo12:js_msg_var_name
    bl      js_syntax
    b       .Lfor_ret
21: str     x0, [sp, #48]
    str     x1, [sp, #56]
    b       .Lfor_decl_loop
3:  mov     w0, #';'
    adrp    x1, js_msg_expected_semi
    add     x1, x1, :lo12:js_msg_expected_semi
    bl      js_expect
    cbz     w0, .Lfor_ret
    b       .Lfor_normal_setup
.Lfor_of_decl:
    mov     w2, #1
    str     w2, [sp, #32]
    str     w2, [sp, #152]
    adrp    x0, js_kw_of
    add     x0, x0, :lo12:js_kw_of
    bl      js_match_kw
    b       .Lfor_iterable
.Lfor_in_decl:
    mov     w2, #2
    str     w2, [sp, #32]
    mov     w2, #1
    str     w2, [sp, #152]
    adrp    x0, js_kw_in
    add     x0, x0, :lo12:js_kw_in
    bl      js_match_kw
    b       .Lfor_iterable
.Lfor_expr_init:
    mov     w0, #0
    bl      js_parse_expr
    BERR    .Lfor_ret
    BFLOW   .Lfor_ret
    adrp    x0, js_kw_of
    add     x0, x0, :lo12:js_kw_of
    bl      js_peek_kw
    cbnz    w0, .Lfor_of_expr
    adrp    x0, js_kw_in
    add     x0, x0, :lo12:js_kw_in
    bl      js_peek_kw
    cbnz    w0, .Lfor_in_expr
    mov     w0, #';'
    adrp    x1, js_msg_expected_semi
    add     x1, x1, :lo12:js_msg_expected_semi
    bl      js_expect
    cbz     w0, .Lfor_ret
    b       .Lfor_normal_setup
.Lfor_of_expr:
    mov     w2, #1
    str     w2, [sp, #32]
    adrp    x0, js_kw_of
    add     x0, x0, :lo12:js_kw_of
    bl      js_match_kw
    b       .Lfor_capture_lv
.Lfor_in_expr:
    mov     w2, #2
    str     w2, [sp, #32]
    adrp    x0, js_kw_in
    add     x0, x0, :lo12:js_kw_in
    bl      js_match_kw
.Lfor_capture_lv:
    LDGW    w2, js_lv_kind
    cbnz    w2, 1f
    adrp    x0, js_msg_bad_target
    add     x0, x0, :lo12:js_msg_bad_target
    bl      js_syntax
    b       .Lfor_ret
1:  str     w2, [sp, #88]
    LDG     x2, js_lv_name_ptr
    str     x2, [sp, #96]
    LDG     x2, js_lv_name_len
    str     x2, [sp, #104]
    LDG     x2, js_lv_obj_tag
    str     x2, [sp, #112]
    LDG     x2, js_lv_obj_pay
    str     x2, [sp, #120]
    LDG     x2, js_lv_key_tag
    str     x2, [sp, #128]
    LDG     x2, js_lv_key_pay
    str     x2, [sp, #136]
.Lfor_iterable:
    mov     w0, #2
    bl      js_parse_expr
    BERR    .Lfor_ret
    BFLOW   .Lfor_ret
    stp     x0, x1, [sp, #64]
    mov     w0, #')'
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    cbz     w0, .Lfor_ret
    LDG     x2, js_pos
    str     x2, [sp, #16]           // body_pos
    LDGW    w2, js_skip
    cbnz    w2, .Lfor_skip_body
    bl      js_skip_statement
    BERR    .Lfor_ret
    LDG     x2, js_pos
    str     x2, [sp, #24]           // body_end
    str     xzr, [sp, #80]          // indice
    ldr     w2, [sp, #32]
    cmp     w2, #2
    b.ne    .Lfor_of_loop
    // for-in: construir lista de chaves
    ldp     x0, x1, [sp, #64]
    bl      js_for_in_keys
    str     x0, [sp, #144]
    BERR    .Lfor_ret
.Lfor_of_loop:
    bl      js_step
    BERR    .Lfor_ret
    ldr     w2, [sp, #32]
    cmp     w2, #2
    b.eq    .Lfor_in_next
    ldp     x0, x1, [sp, #64]       // iteravel
    cmp     x0, #JS_ARR
    b.eq    .Lfor_of_array
    cmp     x0, #JS_STR
    b.eq    .Lfor_of_string
    adrp    x0, js_msg_not_iterable
    add     x0, x0, :lo12:js_msg_not_iterable
    bl      js_runtime
    b       .Lfor_ret
.Lfor_of_array:
    ldr     x2, [sp, #80]
    ldr     x3, [x1]
    cmp     x2, x3
    b.ge    .Lfor_done_skip
    ldr     x3, [x1, #16]
    add     x3, x3, x2, lsl #4
    ldp     x0, x1, [x3]
    b       .Lfor_of_got
.Lfor_of_string:
    ldr     x2, [sp, #80]
    ldr     x3, [x1]
    cmp     x2, x3
    b.ge    .Lfor_done_skip
    add     x3, x1, #8
    add     x0, x3, x2
    mov     x1, #1
    bl      js_str_val
    BERR    .Lfor_ret
    b       .Lfor_of_got
.Lfor_in_next:
    ldr     x1, [sp, #144]
    cbz     x1, .Lfor_done_skip
    ldr     x2, [sp, #80]
    ldr     x3, [x1]
    cmp     x2, x3
    b.ge    .Lfor_done_skip
    ldr     x3, [x1, #16]
    add     x3, x3, x2, lsl #4
    ldp     x0, x1, [x3]
.Lfor_of_got:
    ldr     x2, [sp, #80]
    add     x2, x2, #1
    str     x2, [sp, #80]
    // atribuir ao alvo
    ldr     w2, [sp, #152]
    cbz     w2, .Lfor_set_lv
    mov     x2, x0
    mov     x3, x1
    ldr     x0, [sp, #48]
    ldr     x1, [sp, #56]
    ldr     w4, [sp, #44]
    bl      js_declare_var
    b       .Lfor_body
.Lfor_set_lv:
    mov     x19, x0
    mov     x20, x1
    ldr     w2, [sp, #88]
    STGW    w2, js_lv_kind
    ldr     x2, [sp, #96]
    STG     x2, js_lv_name_ptr
    ldr     x2, [sp, #104]
    STG     x2, js_lv_name_len
    ldr     x2, [sp, #112]
    STG     x2, js_lv_obj_tag
    ldr     x2, [sp, #120]
    STG     x2, js_lv_obj_pay
    ldr     x2, [sp, #128]
    STG     x2, js_lv_key_tag
    ldr     x2, [sp, #136]
    STG     x2, js_lv_key_pay
    mov     x0, x19
    mov     x1, x20
    bl      js_lv_set
    b       .Lfor_body
.Lfor_body:
    ldr     x2, [sp, #16]
    STG     x2, js_pos
    bl      js_parse_statement
    BERR    .Lfor_ret
    LDGW    w2, js_flow
    cbz     w2, .Lfor_of_loop
    cmp     w2, #JS_FLOW_CONT
    b.ne    1f
    STGW    wzr, js_flow
    b       .Lfor_of_loop
1:  cmp     w2, #JS_FLOW_BREAK
    b.ne    .Lfor_ret
    STGW    wzr, js_flow
    ldr     x2, [sp, #24]
    STG     x2, js_pos
    b       .Lfor_ret
.Lfor_done_skip:
    ldr     x2, [sp, #16]
    STG     x2, js_pos
    bl      js_skip_statement
    b       .Lfor_ret
.Lfor_skip_body:
    bl      js_parse_statement       // ja em skip
    b       .Lfor_ret
.Lfor_normal_setup:
    LDG     x2, js_pos
    str     x2, [sp]                // cond_pos
    str     wzr, [sp, #36]
    mov     w0, #';'
    bl      js_eat
    cbnz    w0, 1f
    LDGW    w2, js_skip
    add     w2, w2, #1
    STGW    w2, js_skip
    mov     w0, #0
    bl      js_parse_expr
    LDGW    w2, js_skip
    sub     w2, w2, #1
    STGW    w2, js_skip
    BERR    .Lfor_ret
    mov     w0, #';'
    adrp    x1, js_msg_expected_semi
    add     x1, x1, :lo12:js_msg_expected_semi
    bl      js_expect
    cbz     w0, .Lfor_ret
    b       2f
1:  mov     w2, #1
    str     w2, [sp, #36]           // cond_empty
2:  LDG     x2, js_pos
    str     x2, [sp, #8]            // update_pos
    str     wzr, [sp, #40]
    mov     w0, #')'
    bl      js_eat
    cbnz    w0, 3f
    LDGW    w2, js_skip
    add     w2, w2, #1
    STGW    w2, js_skip
    mov     w0, #0
    bl      js_parse_expr
    LDGW    w2, js_skip
    sub     w2, w2, #1
    STGW    w2, js_skip
    BERR    .Lfor_ret
    mov     w0, #')'
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    cbz     w0, .Lfor_ret
    b       4f
3:  mov     w2, #1
    str     w2, [sp, #40]           // update_empty
4:  LDG     x2, js_pos
    str     x2, [sp, #16]           // body_pos
    LDGW    w2, js_skip
    cbnz    w2, .Lfor_skip_body
    bl      js_skip_statement
    BERR    .Lfor_ret
    LDG     x2, js_pos
    str     x2, [sp, #24]           // body_end
.Lfor_loop:
    bl      js_step
    BERR    .Lfor_ret
    ldr     w2, [sp, #36]
    cbnz    w2, .Lfor_body_normal
    ldr     x2, [sp]
    STG     x2, js_pos
    mov     w0, #0
    bl      js_parse_expr
    BERR    .Lfor_ret
    BFLOW   .Lfor_ret
    bl      js_truthy
    cbnz    w0, .Lfor_body_normal
    ldr     x2, [sp, #16]
    STG     x2, js_pos
    bl      js_skip_statement
    b       .Lfor_ret
.Lfor_body_normal:
    ldr     x2, [sp, #16]
    STG     x2, js_pos
    bl      js_parse_statement
    BERR    .Lfor_ret
    LDGW    w2, js_flow
    cmp     w2, #JS_FLOW_BREAK
    b.eq    .Lfor_break
    cmp     w2, #JS_FLOW_CONT
    b.eq    1f
    cbnz    w2, .Lfor_ret           // return/throw
1:  STGW    wzr, js_flow
    ldr     w2, [sp, #40]
    cbnz    w2, .Lfor_loop
    ldr     x2, [sp, #8]
    STG     x2, js_pos
    mov     w0, #0
    bl      js_parse_expr
    BERR    .Lfor_ret
    BFLOW   .Lfor_ret
    b       .Lfor_loop
.Lfor_break:
    STGW    wzr, js_flow
    ldr     x2, [sp, #24]
    STG     x2, js_pos
.Lfor_ret:
    add     sp, sp, #160
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_for_in_keys: x0=tag x1=pay -> x0=arr de strings ou 0
js_for_in_keys:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    bl      js_arr_new
    cbz     x0, 9f
    mov     x21, x0                 // chaves
    cmp     x19, #JS_OBJ
    b.eq    1f
    cmp     x19, #JS_ARR
    b.eq    2f
    cmp     x19, #JS_STR
    b.eq    3f
    mov     x0, x21                 // null/undef/primitivo: vazio
    b       9f
1:  ldr     x22, [x20, #8]          // count
    mov     x2, #0
11: cmp     x2, x22
    b.ge    8f
    ldr     x3, [x20, #24]
    add     x3, x3, x2, lsl #5
    stp     x2, x22, [sp, #-16]!
    ldp     x0, x1, [x3]
    bl      js_str_val
    mov     x2, x1
    mov     x1, x0
    mov     x0, x21
    bl      js_arr_push
    ldp     x2, x22, [sp], #16
    BERR    9f
    add     x2, x2, #1
    b       11b
2:  ldr     x22, [x20]              // len array
    b       4f
3:  ldr     x22, [x20]              // len string
4:  mov     x2, #0
41: cmp     x2, x22
    b.ge    8f
    stp     x2, x22, [sp, #-16]!
    scvtf   d0, x2
    bl      js_num_val
    bl      js_to_string
    cbz     x0, 42f
    mov     x2, x0
    mov     x1, #JS_STR
    mov     x0, x21
    bl      js_arr_push
42: ldp     x2, x22, [sp], #16
    BERR    9f
    add     x2, x2, #1
    b       41b
8:  mov     x0, x21
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_parse_switch
// locais: 0 discriminante tag 8 pay 16 matched_pos
//         24 default_pos 32 switch_end
js_parse_switch:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    sub     sp, sp, #48
    str     xzr, [sp, #16]
    str     xzr, [sp, #24]
    adrp    x0, js_kw_switch
    add     x0, x0, :lo12:js_kw_switch
    bl      js_match_kw
    mov     w0, #'('
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    cbz     w0, .Lsw_ret
    mov     w0, #0
    bl      js_parse_expr
    BERR    .Lsw_ret
    BFLOW   .Lsw_ret
    stp     x0, x1, [sp]
    mov     w0, #')'
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    cbz     w0, .Lsw_ret
    mov     w0, #'{'
    adrp    x1, js_msg_expected_brace
    add     x1, x1, :lo12:js_msg_expected_brace
    bl      js_expect
    cbz     w0, .Lsw_ret
    // passagem 1: localizar clausulas
.Lsw_scan:
    bl      js_peek
    cmp     w0, #'}'
    b.ne    1f
    mov     x0, #1
    bl      js_advance
    LDG     x2, js_pos
    str     x2, [sp, #32]
    b       .Lsw_exec
1:  adrp    x0, js_kw_case
    add     x0, x0, :lo12:js_kw_case
    bl      js_match_kw
    cbz     w0, 2f
    ldr     x2, [sp, #16]
    cbnz    x2, .Lsw_case_skip_expr
    LDGW    w2, js_skip
    cbnz    w2, .Lsw_case_skip_expr
    mov     w0, #2
    bl      js_parse_expr
    BERR    .Lsw_ret
    BFLOW   .Lsw_ret
    mov     x2, x1
    mov     x3, x0
    ldp     x0, x1, [sp]
    // strict_eq: x0=ltag x1=lpay x2=rtag x3=rpay -- trocar
    mov     x4, x2
    mov     x2, x3
    mov     x3, x4
    bl      js_strict_eq
    str     w0, [sp, #40]
    b       .Lsw_case_colon
.Lsw_case_skip_expr:
    str     wzr, [sp, #40]
    LDGW    w2, js_skip
    add     w2, w2, #1
    STGW    w2, js_skip
    mov     w0, #2
    bl      js_parse_expr
    LDGW    w2, js_skip
    sub     w2, w2, #1
    STGW    w2, js_skip
    BERR    .Lsw_ret
.Lsw_case_colon:
    mov     w0, #':'
    adrp    x1, js_msg_expected_colon
    add     x1, x1, :lo12:js_msg_expected_colon
    bl      js_expect
    cbz     w0, .Lsw_ret
    ldr     w2, [sp, #40]
    cbz     w2, .Lsw_skip_clause
    LDG     x2, js_pos
    str     x2, [sp, #16]
    b       .Lsw_skip_clause
2:  adrp    x0, js_kw_default
    add     x0, x0, :lo12:js_kw_default
    bl      js_match_kw
    cbz     w0, .Lsw_syntax
    mov     w0, #':'
    adrp    x1, js_msg_expected_colon
    add     x1, x1, :lo12:js_msg_expected_colon
    bl      js_expect
    cbz     w0, .Lsw_ret
    ldr     x2, [sp, #24]
    cbnz    x2, .Lsw_skip_clause
    LDG     x2, js_pos
    str     x2, [sp, #24]
.Lsw_skip_clause:
    LDGW    w2, js_skip
    add     w2, w2, #1
    STGW    w2, js_skip
    mov     w0, #'}'
    mov     w1, #1
    bl      js_parse_statements
    LDGW    w2, js_skip
    sub     w2, w2, #1
    STGW    w2, js_skip
    BERR    .Lsw_ret
    b       .Lsw_scan
.Lsw_syntax:
    adrp    x0, js_msg_switch
    add     x0, x0, :lo12:js_msg_switch
    bl      js_syntax
    b       .Lsw_ret
.Lsw_exec:
    LDGW    w2, js_skip
    cbnz    w2, .Lsw_ret            // pos ja esta no fim
    ldr     x2, [sp, #16]
    cbnz    x2, 1f
    ldr     x2, [sp, #24]
    cbz     x2, .Lsw_ret
1:  STG     x2, js_pos
.Lsw_exec_loop:
    bl      js_step
    BERR    .Lsw_ret
    bl      js_peek
    cmp     w0, #'}'
    b.ne    2f
    mov     x0, #1
    bl      js_advance
    b       .Lsw_ret
2:  adrp    x0, js_kw_case
    add     x0, x0, :lo12:js_kw_case
    bl      js_match_kw
    cbz     w0, 3f
    LDGW    w2, js_skip
    add     w2, w2, #1
    STGW    w2, js_skip
    mov     w0, #0
    bl      js_parse_expr
    LDGW    w2, js_skip
    sub     w2, w2, #1
    STGW    w2, js_skip
    BERR    .Lsw_ret
    mov     w0, #':'
    bl      js_eat
    b       .Lsw_exec_loop
3:  adrp    x0, js_kw_default
    add     x0, x0, :lo12:js_kw_default
    bl      js_match_kw
    cbz     w0, 4f
    mov     w0, #':'
    bl      js_eat
    b       .Lsw_exec_loop
4:  bl      js_parse_statement
    BERR    .Lsw_ret
    LDGW    w2, js_flow
    cbz     w2, .Lsw_exec_loop
    cmp     w2, #JS_FLOW_BREAK
    b.ne    .Lsw_ret
    STGW    wzr, js_flow
    ldr     x2, [sp, #32]
    STG     x2, js_pos
.Lsw_ret:
    add     sp, sp, #48
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_parse_try: try/catch/finally com pre-varredura dos blocos
// locais: 0 try_start 8 try_end 16 catch_end 24 resultado flow
//  32 err guardado(w) 40 err_msg 48 ret_tag 56 ret_pay
//  64 nome catch ptr 72 len
js_parse_try:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    sub     sp, sp, #96
    adrp    x0, js_kw_try
    add     x0, x0, :lo12:js_kw_try
    bl      js_match_kw
    mov     w0, #'{'
    adrp    x1, js_msg_expected_brace
    add     x1, x1, :lo12:js_msg_expected_brace
    bl      js_expect
    cbz     w0, .Ltry_ret
    LDG     x2, js_pos
    str     x2, [sp]                // try_start
    bl      js_prescan_block
    cbz     x0, .Ltry_ret
    str     x0, [sp, #8]            // try_end
    LDGW    w2, js_skip
    cbnz    w2, .Ltry_skip_rest
    ldr     x2, [sp]
    STG     x2, js_pos
    mov     w0, #'}'
    mov     w1, #0
    bl      js_parse_statements
    ldr     x2, [sp, #8]
    STG     x2, js_pos              // pos apos bloco try
    // apanhavel?
    LDGW    w2, js_err
    cmp     w2, #2
    b.eq    .Ltry_catchable
    LDGW    w2, js_flow
    cmp     w2, #JS_FLOW_THROW
    b.eq    .Ltry_catchable
    b       .Ltry_finally_check
.Ltry_catchable:
    adrp    x0, js_kw_catch
    add     x0, x0, :lo12:js_kw_catch
    bl      js_peek_kw
    cbz     w0, .Ltry_finally_check  // sem catch: propaga
    adrp    x0, js_kw_catch
    add     x0, x0, :lo12:js_kw_catch
    bl      js_match_kw
    // valor apanhado
    LDGW    w2, js_err
    cbz     w2, 1f
    // erro runtime -> objeto Error {name,message}
    bl      js_make_error_value
    stp     x0, x1, [sp, #48]
    STGW    wzr, js_err
    b       2f
1:  LDG     x0, js_ret_tag
    LDG     x1, js_ret_pay
    stp     x0, x1, [sp, #48]
    STGW    wzr, js_flow
2:  str     xzr, [sp, #64]
    str     xzr, [sp, #72]
    mov     w0, #'('
    bl      js_eat
    cbz     w0, 3f
    bl      js_parse_ident
    str     x0, [sp, #64]
    str     x1, [sp, #72]
    mov     w0, #')'
    adrp    x1, js_msg_expected_paren
    add     x1, x1, :lo12:js_msg_expected_paren
    bl      js_expect
    cbz     w0, .Ltry_ret
3:  mov     w0, #'{'
    adrp    x1, js_msg_expected_brace
    add     x1, x1, :lo12:js_msg_expected_brace
    bl      js_expect
    cbz     w0, .Ltry_ret
    LDG     x19, js_pos             // catch_start
    bl      js_prescan_block
    cbz     x0, .Ltry_ret
    str     x0, [sp, #16]           // catch_end
    ldr     x2, [sp, #72]
    cbz     x2, 4f
    ldr     x0, [sp, #64]
    mov     x1, x2
    ldp     x2, x3, [sp, #48]
    mov     w4, #0
    bl      js_declare_var
4:  STG     x19, js_pos
    mov     w0, #'}'
    mov     w1, #0
    bl      js_parse_statements
    ldr     x2, [sp, #16]
    STG     x2, js_pos
    b       .Ltry_finally_check
.Ltry_skip_rest:
    // em skip: consumir catch/finally sem executar
    adrp    x0, js_kw_catch
    add     x0, x0, :lo12:js_kw_catch
    bl      js_match_kw
    cbz     w0, 5f
    mov     w0, #'('
    bl      js_eat
    cbz     w0, 51f
    bl      js_parse_ident
    mov     w0, #')'
    bl      js_eat
51: mov     w0, #'{'
    bl      js_eat
    bl      js_prescan_block
    cbz     x0, .Ltry_ret
5:  adrp    x0, js_kw_finally
    add     x0, x0, :lo12:js_kw_finally
    bl      js_match_kw
    cbz     w0, .Ltry_ret
    mov     w0, #'{'
    bl      js_eat
    bl      js_prescan_block
    b       .Ltry_ret
.Ltry_finally_check:
    adrp    x0, js_kw_finally
    add     x0, x0, :lo12:js_kw_finally
    bl      js_peek_kw
    cbz     w0, .Ltry_ret
    // erros nao apanhaveis (sintaxe/orcamento/memoria): nao correr
    LDGW    w2, js_err
    cbz     w2, 1f
    cmp     w2, #2
    b.ne    .Ltry_ret
1:  adrp    x0, js_kw_finally
    add     x0, x0, :lo12:js_kw_finally
    bl      js_match_kw
    // guardar resultado pendente
    LDGW    w2, js_flow
    str     w2, [sp, #24]
    LDGW    w2, js_err
    str     w2, [sp, #32]
    LDG     x2, js_err_msg
    str     x2, [sp, #40]
    LDG     x2, js_ret_tag
    str     x2, [sp, #48]
    LDG     x2, js_ret_pay
    str     x2, [sp, #56]
    STGW    wzr, js_flow
    STGW    wzr, js_err
    mov     w0, #'{'
    adrp    x1, js_msg_expected_brace
    add     x1, x1, :lo12:js_msg_expected_brace
    bl      js_expect
    cbz     w0, .Ltry_restore
    LDG     x19, js_pos
    bl      js_prescan_block
    cbz     x0, .Ltry_restore
    mov     x20, x0                 // finally_end
    STG     x19, js_pos
    mov     w0, #'}'
    mov     w1, #0
    bl      js_parse_statements
    // se finally completou normalmente, pos no fim do bloco
    BERR    .Ltry_restore
    BFLOW   .Ltry_restore
    STG     x20, js_pos
.Ltry_restore:
    // resultado do finally manda se houver; senao repor pendente
    LDGW    w2, js_err
    cbnz    w2, .Ltry_ret
    LDGW    w2, js_flow
    cbnz    w2, .Ltry_ret
    ldr     w2, [sp, #24]
    STGW    w2, js_flow
    ldr     w2, [sp, #32]
    STGW    w2, js_err
    ldr     x2, [sp, #40]
    STG     x2, js_err_msg
    ldr     x2, [sp, #48]
    STG     x2, js_ret_tag
    ldr     x2, [sp, #56]
    STG     x2, js_ret_pay
.Ltry_ret:
    add     sp, sp, #96
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_make_error_value: objeto {name:"Error", message: js_err_msg}
js_make_error_value:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     w0, #JS_OBJ_NORMAL
    bl      js_obj_new
    cbz     x0, 8f
    mov     x19, x0
    adrp    x0, js_name_name
    add     x0, x0, :lo12:js_name_name
    bl      js_strlen
    mov     x2, x0
    adrp    x1, js_name_name
    add     x1, x1, :lo12:js_name_name
    adrp    x0, js_str_error
    add     x0, x0, :lo12:js_str_error
    bl      js_cstr_val
    mov     x3, x0
    mov     x4, x1
    mov     x0, x19
    adrp    x1, js_name_name
    add     x1, x1, :lo12:js_name_name
    mov     x2, #4
    bl      js_obj_set_prop
    LDG     x0, js_err_msg
    cbz     x0, 1f
    bl      js_cstr_val
    b       2f
1:  adrp    x0, js_str_empty
    add     x0, x0, :lo12:js_str_empty
    bl      js_cstr_val
2:  mov     x3, x0
    mov     x4, x1
    mov     x0, x19
    adrp    x1, js_name_message
    add     x1, x1, :lo12:js_name_message
    mov     x2, #7
    bl      js_obj_set_prop
    mov     x0, #JS_OBJ
    mov     x1, x19
    b       9f
8:  RETUNDEF
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// Builtins
// ============================================================
// js_arg: x0=args w1=nargs w2=indice -> valor
js_arg:
    cmp     w2, w1
    b.ge    1f
    add     x0, x0, x2, lsl #4
    ldp     x0, x1, [x0]
    ret
1:  RETUNDEF
    ret

// js_out_append: x0=ptr x1=len (trunca no teto)
js_out_append:
    adrp    x2, js_out_buf
    add     x2, x2, :lo12:js_out_buf
    LDGW    w3, js_out_len
    mov     x4, #0
1:  cmp     x4, x1
    b.ge    2f
    mov     w6, #(JS_OUT_SIZE-1)
    cmp     w3, w6
    b.ge    2f
    ldrb    w5, [x0, x4]
    strb    w5, [x2, x3]
    add     w3, w3, #1
    add     x4, x4, #1
    b       1b
2:  strb    wzr, [x2, x3]
    STGW    w3, js_out_len
    ret

// js_console_log: x0=args w1=nargs
js_console_log:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     w20, w1
    adrp    x0, js_str_empty
    add     x0, x0, :lo12:js_str_empty
    bl      js_str_from_cstr
    mov     x21, x0                 // linha
    cbz     x21, 9f
    mov     w22, #0
1:  cmp     w22, w20
    b.ge    4f
    cbz     w22, 2f
    adrp    x0, js_str_space
    add     x0, x0, :lo12:js_str_space
    bl      js_str_from_cstr
    cbz     x0, 9f
    mov     x1, x0
    mov     x0, x21
    bl      js_str_concat
    mov     x21, x0
    cbz     x21, 9f
2:  mov     x0, x19
    mov     w1, w20
    mov     w2, w22
    bl      js_arg
    bl      js_to_string
    cbz     x0, 9f
    mov     x1, x0
    mov     x0, x21
    bl      js_str_concat
    mov     x21, x0
    cbz     x21, 9f
    add     w22, w22, #1
    b       1b
4:  add     x0, x21, #8
    ldr     x1, [x21]
    bl      js_out_append
    adrp    x0, js_str_newline
    add     x0, x0, :lo12:js_str_newline
    mov     x1, #1
    bl      js_out_append
    LDG     x9, js_log_hook
    cbz     x9, 9f
    add     x0, x21, #8
    ldr     x1, [x21]
    blr     x9
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_timer_schedule: x0=fn_tag x1=fn_pay x2=delay_ms -> x0=id/0
js_timer_schedule:
    adrp    x3, js_timers
    add     x3, x3, :lo12:js_timers
    mov     x4, #0
1:  cmp     x4, #JS_MAX_TIMERS
    b.ge    8f
    mov     x5, #40
    madd    x6, x4, x5, x3
    ldr     x7, [x6]
    cbz     x7, 2f
    add     x4, x4, #1
    b       1b
2:  LDGW    w7, js_timer_seq
    add     w7, w7, #1
    STGW    w7, js_timer_seq
    mov     x8, #1
    str     x8, [x6]
    str     x7, [x6, #8]
    LDG     x8, js_now
    add     x8, x8, x2
    str     x8, [x6, #16]
    stp     x0, x1, [x6, #24]
    mov     x0, x7
    ret
8:  mov     x0, #0
    ret

// js_run_due: w0=1 so vencidos, 0 todos -> w0=corridos/-erro
js_run_due:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     w19, w0
    mov     w20, #0                 // corridos
1:  cmp     w20, #256
    b.ge    8f
    // achar slot ativo de menor prazo
    adrp    x3, js_timers
    add     x3, x3, :lo12:js_timers
    mov     x21, #0                 // melhor slot
    mov     x22, #-1                // melhor prazo
    mov     x4, #0
2:  cmp     x4, #JS_MAX_TIMERS
    b.ge    3f
    mov     x5, #40
    madd    x6, x4, x5, x3
    ldr     x7, [x6]
    cbz     x7, 21f
    ldr     x7, [x6, #16]
    cbz     w19, 22f
    LDG     x8, js_now
    cmp     x7, x8
    b.gt    21f
22: cmp     x22, #-1
    b.eq    23f
    cmp     x7, x22
    b.ge    21f
23: mov     x21, x6
    mov     x22, x7
21: add     x4, x4, #1
    b       2b
3:  cbz     x21, 8f
    str     xzr, [x21]              // desativar antes de chamar
    ldp     x0, x1, [x21, #24]
    // orcamento fresco por callback
    LDG     x2, js_budget_total
    STG     x2, js_budget
    STGW    wzr, js_err
    STGW    wzr, js_flow
    mov     x2, #JS_UNDEF
    mov     x3, #0
    mov     x4, #0
    mov     w5, #0
    mov     w6, #0
    bl      js_call_value
    add     w20, w20, #1
    LDGW    w2, js_err
    cbnz    w2, 7f
    LDGW    w2, js_flow
    cbz     w2, 1b
    // throw/return/break nao apanhado no callback
    STGW    wzr, js_flow
    cmp     w2, #JS_FLOW_RET
    b.eq    1b
    adrp    x0, js_msg_uncaught
    add     x0, x0, :lo12:js_msg_uncaught
    bl      js_runtime
    mov     w2, #2
7:  neg     w0, w2
    b       9f
8:  mov     w0, w20
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_call_builtin: w0=id x1=recv_tag x2=recv_pay x3=this_tag
//   x4=this_pay x5=args w6=nargs w7=is_new -> valor
.macro ARG i
    mov     x0, x22
    mov     w1, w23
    mov     w2, #\i
    bl      js_arg
.endm
.macro NUMARG i
    ARG     \i
    bl      js_to_number
.endm
js_call_builtin:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    mov     w19, w0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x5
    mov     w23, w6
    mov     w24, w7
    cmp     w19, #JB_LOG
    b.eq    .Lcb_log
    cmp     w19, #JB_ALERT
    b.eq    .Lcb_log
    cmp     w19, #JB_GETELEM
    b.eq    .Lcb_getelem
    cmp     w19, #JB_SETTIMEOUT
    b.eq    .Lcb_settimeout
    cmp     w19, #JB_CLEARTIMEOUT
    b.eq    .Lcb_cleartimeout
    cmp     w19, #JB_STRING
    b.eq    .Lcb_string
    cmp     w19, #JB_NUMBER
    b.eq    .Lcb_number
    cmp     w19, #JB_BOOLEAN
    b.eq    .Lcb_boolean
    cmp     w19, #JB_PARSEINT
    b.eq    .Lcb_parseint
    cmp     w19, #JB_PARSEFLOAT
    b.eq    .Lcb_parsefloat
    cmp     w19, #JB_ISNAN
    b.eq    .Lcb_isnan
    cmp     w19, #JB_ISFINITE
    b.eq    .Lcb_isfinite
    cmp     w19, #JB_ENCODE_URI
    b.eq    .Lcb_encode
    cmp     w19, #JB_DECODE_URI
    b.eq    .Lcb_decode
    cmp     w19, #JB_ARRAY
    b.eq    .Lcb_array
    cmp     w19, #JB_ISARRAY
    b.eq    .Lcb_isarray
    cmp     w19, #JB_OBJECT
    b.eq    .Lcb_object
    cmp     w19, #JB_KEYS
    b.eq    .Lcb_keys
    cmp     w19, #JB_ERROR
    b.eq    .Lcb_error
    cmp     w19, #JB_DATE
    b.eq    .Lcb_date
    cmp     w19, #JB_DATE_NOW
    b.eq    .Lcb_datenow
    cmp     w19, #JB_DATE_GETTIME
    b.eq    .Lcb_gettime
    cmp     w19, #JB_FROMCHARCODE
    b.eq    .Lcb_fromchar
    cmp     w19, #JB_JSON_STRINGIFY
    b.eq    .Lcb_json_stringify
    cmp     w19, #JB_JSON_PARSE
    b.eq    .Lcb_json_parse
    cmp     w19, #JB_MFLOOR
    b.lt    .Lcb_methods
    cmp     w19, #JB_MRANDOM
    b.le    .Lcb_math
    cmp     w19, #JB_MLOG
    b.eq    .Lcb_math
    cmp     w19, #JB_MEXP
    b.eq    .Lcb_math
    cmp     w19, #JB_MSIGN
    b.eq    .Lcb_math
    cmp     w19, #JB_MTRUNC
    b.eq    .Lcb_math
    cmp     w19, #JB_VALUES
    b.eq    .Lcb_values
    cmp     w19, #JB_ENTRIES
    b.eq    .Lcb_entries
.Lcb_methods:
    b       js_call_method           // continua no mesmo frame
.Lcb_log:
    mov     x0, x22
    mov     w1, w23
    bl      js_console_log
    b       .Lcb_undef
.Lcb_getelem:
    ARG     0
    bl      js_to_string
    cbz     x0, .Lcb_undef
    ldr     x1, [x0]
    add     x0, x0, #8
    bl      js_dom_get_element
    b       .Lcb_ret
.Lcb_settimeout:
    ARG     0
    cmp     x0, #JS_FUNC
    b.eq    1f
    cmp     x0, #JS_BUILTIN
    b.eq    1f
    adrp    x0, js_msg_timeout_fn
    add     x0, x0, :lo12:js_msg_timeout_fn
    bl      js_runtime
    b       .Lcb_undef
1:  stp     x0, x1, [sp, #-16]!
    NUMARG  1
    fcmp    d0, #0.0
    b.ge    2f
    fmov    d0, xzr
2:  fcmp    d0, d0
    b.vs    3f
    movz    x16, #65535
    movk    x16, #32767, lsl #16
    scvtf   d1, x16
    fcmp    d0, d1
    b.le    4f
    fmov    d0, d1
    b       4f
3:  fmov    d0, xzr
4:  fcvtzs  x2, d0
    ldp     x0, x1, [sp], #16
    bl      js_timer_schedule
    cbnz    x0, 5f
    adrp    x0, js_msg_too_many_timers
    add     x0, x0, :lo12:js_msg_too_many_timers
    bl      js_runtime
    b       .Lcb_undef
5:  scvtf   d0, x0
    b       .Lcb_num
.Lcb_cleartimeout:
    NUMARG  0
    fcvtzs  x2, d0
    adrp    x3, js_timers
    add     x3, x3, :lo12:js_timers
    mov     x4, #0
1:  cmp     x4, #JS_MAX_TIMERS
    b.ge    .Lcb_undef
    mov     x5, #40
    madd    x6, x4, x5, x3
    ldr     x7, [x6, #8]
    cmp     x7, x2
    b.ne    2f
    str     xzr, [x6]
2:  add     x4, x4, #1
    b       1b
.Lcb_string:
    cbz     w23, .Lcb_empty_str
    ARG     0
    bl      js_to_string
    b       .Lcb_strptr
.Lcb_empty_str:
    adrp    x0, js_str_empty
    add     x0, x0, :lo12:js_str_empty
    bl      js_cstr_val
    b       .Lcb_ret
.Lcb_number:
    cbz     w23, .Lcb_zero
    NUMARG  0
    b       .Lcb_num
.Lcb_zero:
    fmov    d0, xzr
    b       .Lcb_num
.Lcb_boolean:
    cbz     w23, .Lcb_false
    ARG     0
    bl      js_truthy
    b       .Lcb_bool
.Lcb_false:
    mov     w0, #0
    b       .Lcb_bool
.Lcb_parsefloat:
    ARG     0
    bl      js_to_string
    cbz     x0, .Lcb_nan
    mov     x19, x0
    add     x0, x19, #8
    ldr     x1, [x19]
    // aparar espacos iniciais
1:  cbz     x1, 2f
    ldrb    w2, [x0]
    cmp     w2, #' '
    b.eq    11f
    cmp     w2, #9
    b.eq    11f
    cmp     w2, #10
    b.eq    11f
    cmp     w2, #13
    b.ne    2f
11: add     x0, x0, #1
    sub     x1, x1, #1
    b       1b
2:  bl      js_scan_num
    cbz     w1, .Lcb_nan
    b       .Lcb_num
.Lcb_parseint:
    ARG     0
    bl      js_to_string
    cbz     x0, .Lcb_nan
    mov     x19, x0                 // strptr
    NUMARG  1
    fcvtzs  w20, d0                 // radix (0 se NaN/ausente)
    add     x0, x19, #8
    ldr     x1, [x19]
    mov     w2, w20
    bl      js_parse_int_str
    b       .Lcb_num
.Lcb_isnan:
    NUMARG  0
    fcmp    d0, d0
    cset    w0, vs
    b       .Lcb_bool
.Lcb_isfinite:
    NUMARG  0
    fcmp    d0, d0
    b.vs    .Lcb_false
    fabs    d0, d0
    movz    x16, #0
    movk    x16, #32752, lsl #48
    fmov    d1, x16
    fcmp    d0, d1
    cset    w0, lt
    b       .Lcb_bool
.Lcb_nan:
    movz    x16, #0
    movk    x16, #32760, lsl #48
    fmov    d0, x16
    b       .Lcb_num
.Lcb_math:
    cmp     w19, #JB_MRANDOM
    b.eq    .Lcb_random
    cmp     w19, #JB_MMAX
    b.eq    .Lcb_maxmin
    cmp     w19, #JB_MMIN
    b.eq    .Lcb_maxmin
    cmp     w19, #JB_MPOW
    b.eq    .Lcb_pow
    NUMARG  0
    cmp     w19, #JB_MFLOOR
    b.ne    1f
    frintm  d0, d0
    b       .Lcb_num
1:  cmp     w19, #JB_MCEIL
    b.ne    2f
    frintp  d0, d0
    b       .Lcb_num
2:  cmp     w19, #JB_MROUND
    b.ne    3f
    movz    x16, #0
    movk    x16, #16352, lsl #48
    fmov    d1, x16
    fadd    d0, d0, d1
    frintm  d0, d0
    b       .Lcb_num
3:  cmp     w19, #JB_MABS
    b.ne    4f
    fabs    d0, d0
    b       .Lcb_num
4:  cmp     w19, #JB_MSQRT
    b.ne    5f
    fsqrt   d0, d0
    b       .Lcb_num
5:  cmp     w19, #JB_MLOG
    b.ne    6f
    bl      js_ln
    b       .Lcb_num
6:  cmp     w19, #JB_MEXP
    b.ne    7f
    bl      js_exp
    b       .Lcb_num
7:  cmp     w19, #JB_MTRUNC
    b.ne    8f
    frintz  d0, d0
    b       .Lcb_num
8:  fcmp    d0, #0.0                // Math.sign
    b.gt    81f
    b.lt    82f
    fmov    d0, xzr
    b       .Lcb_num
81: mov     x16, #0x3ff0000000000000
    fmov    d0, x16
    b       .Lcb_num
82: movz    x16, #0
    movk    x16, #49136, lsl #48
    fmov    d0, x16
    b       .Lcb_num
.Lcb_pow:
    NUMARG  0
    str     d0, [sp, #-16]!
    NUMARG  1
    fmov    d1, d0
    ldr     d0, [sp], #16
    bl      js_pow
    b       .Lcb_num
.Lcb_maxmin:
    cbz     w23, 1f
    NUMARG  0
    str     d0, [sp, #-16]!
    mov     w20, #1
2:  cmp     w20, w23
    b.ge    3f
    mov     x0, x22
    mov     w1, w23
    mov     w2, w20
    bl      js_arg
    bl      js_to_number
    ldr     d1, [sp]
    fcmp    d0, d0
    b.vs    4f                      // NaN propaga
    cmp     w19, #JB_MMAX
    b.ne    21f
    fcmp    d0, d1
    b.le    22f
    str     d0, [sp]
    b       22f
21: fcmp    d0, d1
    b.ge    22f
    str     d0, [sp]
22: add     w20, w20, #1
    b       2b
4:  str     d0, [sp]
3:  ldr     d0, [sp], #16
    b       .Lcb_num
1:  cmp     w19, #JB_MMAX
    b.ne    11f
    movz    x16, #0
    movk    x16, #65520, lsl #48
    fmov    d0, x16
    b       .Lcb_num
11: movz    x16, #0
    movk    x16, #32752, lsl #48
    fmov    d0, x16
    b       .Lcb_num
.Lcb_random:
    LDG     x2, js_rand_state
    movz    x3, #32557
    movk    x3, #19605, lsl #16
    movk    x3, #62509, lsl #32
    movk    x3, #22609, lsl #48
    mul     x2, x2, x3
    movz    x3, #33103
    movk    x3, #63335, lsl #16
    movk    x3, #31614, lsl #32
    movk    x3, #5125, lsl #48
    add     x2, x2, x3
    STG     x2, js_rand_state
    lsr     x2, x2, #11
    ucvtf   d0, x2
    movz    x16, #0
    movk    x16, #17200, lsl #48
    fmov    d1, x16                 // 2^53
    fdiv    d0, d0, d1
    b       .Lcb_num
.Lcb_array:
    cmp     w23, #1
    b.ne    2f
    ARG     0
    cmp     x0, #JS_NUM
    b.ne    2f
    fmov    d0, x1
    fcmp    d0, #0.0
    b.lt    2f
    mov     x16, #1048576
    scvtf   d1, x16
    fcmp    d0, d1
    b.gt    2f
    frintz  d1, d0
    fcmp    d0, d1
    b.ne    2f
    fcvtzs  x20, d0                 // comprimento
    bl      js_arr_new
    cbz     x0, .Lcb_undef
    mov     x21, x0
    mov     x0, x21
    mov     x1, x20
    bl      js_arr_ensure
    cbz     w0, .Lcb_undef
    str     x20, [x21]
    mov     x0, #JS_ARR
    mov     x1, x21
    b       .Lcb_ret
2:  bl      js_arr_new
    cbz     x0, .Lcb_undef
    mov     x21, x0
    mov     w20, #0
21: cmp     w20, w23
    b.ge    22f
    mov     x0, x22
    mov     w1, w23
    mov     w2, w20
    bl      js_arg
    mov     x2, x1
    mov     x1, x0
    mov     x0, x21
    bl      js_arr_push
    BERR    .Lcb_undef
    add     w20, w20, #1
    b       21b
22: mov     x0, #JS_ARR
    mov     x1, x21
    b       .Lcb_ret
.Lcb_isarray:
    ARG     0
    cmp     x0, #JS_ARR
    cset    w0, eq
    b       .Lcb_bool
.Lcb_object:
    cbz     w23, 1f
    ARG     0
    cmp     x0, #JS_ARR
    b.ge    .Lcb_ret
1:  mov     w0, #JS_OBJ_NORMAL
    bl      js_obj_new
    cbz     x0, .Lcb_undef
    mov     x1, x0
    mov     x0, #JS_OBJ
    b       .Lcb_ret
.Lcb_keys:
    ARG     0
    cmp     x0, #JS_NULL
    b.eq    .Lcb_keys_err
    cmp     x0, #JS_UNDEF
    b.eq    .Lcb_keys_err
    bl      js_for_in_keys
    cbz     x0, .Lcb_undef
    mov     x1, x0
    mov     x0, #JS_ARR
    b       .Lcb_ret
.Lcb_keys_err:
    adrp    x0, js_msg_keys_null
    add     x0, x0, :lo12:js_msg_keys_null
    bl      js_runtime
    b       .Lcb_undef
.Lcb_error:
    // recv_pay = nome cstr
    mov     w0, #JS_OBJ_NORMAL
    bl      js_obj_new
    cbz     x0, .Lcb_undef
    mov     x20, x0                 // obj (recv_tag perdido, ok)
    mov     x0, x21
    bl      js_cstr_val
    mov     x3, x0
    mov     x4, x1
    mov     x0, x20
    adrp    x1, js_name_name
    add     x1, x1, :lo12:js_name_name
    mov     x2, #4
    bl      js_obj_set_prop
    cbz     w23, 1f
    ARG     0
    bl      js_to_string
    b       2f
1:  adrp    x0, js_str_empty
    add     x0, x0, :lo12:js_str_empty
    bl      js_str_from_cstr
2:  cbz     x0, .Lcb_undef
    mov     x4, x0
    mov     x3, #JS_STR
    mov     x0, x20
    adrp    x1, js_name_message
    add     x1, x1, :lo12:js_name_message
    mov     x2, #7
    bl      js_obj_set_prop
    mov     x0, #JS_OBJ
    mov     x1, x20
    b       .Lcb_ret
.Lcb_date:
    cbz     w24, .Lcb_date_str
    mov     w0, #JS_OBJ_DATE
    bl      js_obj_new
    cbz     x0, .Lcb_undef
    mov     x20, x0
    cbz     w23, 1f
    NUMARG  0
    b       2f
1:  LDG     x2, js_now
    scvtf   d0, x2
2:  fmov    x2, d0
    str     x2, [x20, #32]
    mov     x0, #JS_OBJ
    mov     x1, x20
    b       .Lcb_ret
.Lcb_date_str:
    LDG     x2, js_now
    scvtf   d0, x2
    bl      js_num_val
    bl      js_to_string
    b       .Lcb_strptr
.Lcb_datenow:
    LDG     x2, js_now
    scvtf   d0, x2
    b       .Lcb_num
.Lcb_gettime:
    ldr     x2, [x21, #32]
    fmov    d0, x2
    b       .Lcb_num
.Lcb_fromchar:
    // concatenar codepoints (UTF-8)
    adrp    x0, js_str_empty
    add     x0, x0, :lo12:js_str_empty
    bl      js_str_from_cstr
    mov     x20, x0
    cbz     x20, .Lcb_undef
    mov     w21, #0
1:  cmp     w21, w23
    b.ge    2f
    mov     x0, x22
    mov     w1, w23
    mov     w2, w21
    bl      js_arg
    bl      js_to_number
    fcvtzs  w2, d0
    and     w2, w2, #0xffff
    sub     sp, sp, #16
    mov     x0, sp
    mov     w1, w2
    bl      js_utf8_encode
    mov     x1, x0
    mov     x0, sp
    bl      js_str_from
    add     sp, sp, #16
    cbz     x0, .Lcb_undef
    mov     x1, x0
    mov     x0, x20
    bl      js_str_concat
    mov     x20, x0
    cbz     x20, .Lcb_undef
    add     w21, w21, #1
    b       1b
2:  mov     x0, x20
    b       .Lcb_strptr
.Lcb_encode:
    ARG     0
    bl      js_to_string
    cbz     x0, .Lcb_undef
    bl      js_encode_uri
    b       .Lcb_strptr
.Lcb_decode:
    ARG     0
    bl      js_to_string
    cbz     x0, .Lcb_undef
    bl      js_decode_uri
    b       .Lcb_strptr
.Lcb_json_stringify:
    ARG     0
    bl      js_json_stringify
    b       .Lcb_ret
.Lcb_json_parse:
    ARG     0
    bl      js_to_string
    cbz     x0, .Lcb_undef
    bl      js_json_parse_str
    b       .Lcb_ret
.Lcb_strptr:
    cbz     x0, .Lcb_undef
    mov     x1, x0
    mov     x0, #JS_STR
    b       .Lcb_ret
.Lcb_num:
    bl      js_num_val
    b       .Lcb_ret
.Lcb_bool:
    bl      js_bool_val
    b       .Lcb_ret
.Lcb_undef:
    RETUNDEF
.Lcb_ret:
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_parse_int_str: x0=ptr x1=len w2=radix -> d0
js_parse_int_str:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     x22, #0                 // i
    mov     w3, #0                  // negativo
1:  cmp     x22, x20
    b.ge    .Lpi_nan
    ldrb    w0, [x19, x22]
    cmp     w0, #' '
    b.eq    11f
    cmp     w0, #9
    b.eq    11f
    cmp     w0, #10
    b.eq    11f
    cmp     w0, #13
    b.ne    2f
11: add     x22, x22, #1
    b       1b
2:  ldrb    w0, [x19, x22]
    cmp     w0, #'-'
    b.ne    21f
    mov     w3, #1
    add     x22, x22, #1
    b       3f
21: cmp     w0, #'+'
    b.ne    3f
    add     x22, x22, #1
3:  // 0x
    add     x4, x22, #1
    cmp     x4, x20
    b.ge    4f
    ldrb    w0, [x19, x22]
    cmp     w0, #'0'
    b.ne    4f
    ldrb    w0, [x19, x4]
    cmp     w0, #'x'
    b.eq    31f
    cmp     w0, #'X'
    b.ne    4f
31: cbz     w21, 32f
    cmp     w21, #16
    b.ne    4f
32: mov     w21, #16
    add     x22, x22, #2
4:  cbz     w21, 41f
    cmp     w21, #2
    b.lt    .Lpi_nan
    cmp     w21, #36
    b.gt    .Lpi_nan
    b       42f
41: mov     w21, #10
42: fmov    d0, xzr
    scvtf   d2, w21
    mov     w4, #0                  // houve digitos
    str     w3, [sp, #-16]!
43: cmp     x22, x20
    b.ge    44f
    ldrb    w0, [x19, x22]
    str     x22, [sp, #-16]!
    str     x4, [sp, #-16]!
    str     d0, [sp, #-16]!
    str     d2, [sp, #-16]!
    bl      js_digit_val
    ldr     d2, [sp], #16
    ldr     d0, [sp], #16
    ldr     x4, [sp], #16
    ldr     x22, [sp], #16
    cmp     w0, #0
    b.lt    44f
    cmp     w0, w21
    b.ge    44f
    fmul    d0, d0, d2
    scvtf   d1, w0
    fadd    d0, d0, d1
    mov     w4, #1
    add     x22, x22, #1
    b       43b
44: ldr     w3, [sp], #16
    cbz     w4, .Lpi_nan
    cbz     w3, 9f
    fneg    d0, d0
    b       9f
.Lpi_nan:
    movz    x16, #0
    movk    x16, #32760, lsl #48
    fmov    d0, x16
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_encode_uri: x0=strptr -> x0=strptr
js_encode_uri:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    ldr     x20, [x19]
    mov     x0, x20
    add     x0, x0, x0, lsl #1      // len*3
    add     x0, x0, #9
    bl      js_alloc
    cbz     x0, 9f
    mov     x21, x0                 // out strptr
    mov     x22, #0                 // escrito
    mov     x2, #0                  // i
1:  cmp     x2, x20
    b.ge    8f
    add     x3, x19, #8
    ldrb    w4, [x3, x2]
    // nao reservados: A-Za-z0-9 - _ . ! ~ * ' ( )
    cmp     w4, #'A'
    b.lt    2f
    cmp     w4, #'Z'
    b.le    7f
2:  cmp     w4, #'a'
    b.lt    3f
    cmp     w4, #'z'
    b.le    7f
3:  cmp     w4, #'0'
    b.lt    4f
    cmp     w4, #'9'
    b.le    7f
4:  cmp     w4, #'-'
    b.eq    7f
    cmp     w4, #'_'
    b.eq    7f
    cmp     w4, #'.'
    b.eq    7f
    cmp     w4, #'!'
    b.eq    7f
    cmp     w4, #'~'
    b.eq    7f
    cmp     w4, #'*'
    b.eq    7f
    cmp     w4, #0x27
    b.eq    7f
    cmp     w4, #'('
    b.eq    7f
    cmp     w4, #')'
    b.eq    7f
    // %XX
    add     x3, x21, #8
    mov     w5, #'%'
    strb    w5, [x3, x22]
    add     x22, x22, #1
    lsr     w5, w4, #4
    adrp    x6, js_hex_digits
    add     x6, x6, :lo12:js_hex_digits
    ldrb    w5, [x6, x5]
    strb    w5, [x3, x22]
    add     x22, x22, #1
    and     w5, w4, #15
    ldrb    w5, [x6, x5]
    strb    w5, [x3, x22]
    add     x22, x22, #1
    b       71f
7:  add     x3, x21, #8
    strb    w4, [x3, x22]
    add     x22, x22, #1
71: add     x2, x2, #1
    b       1b
8:  str     x22, [x21]
    add     x3, x21, #8
    strb    wzr, [x3, x22]
    mov     x0, x21
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_decode_uri: x0=strptr -> x0=strptr (0 + erro se % invalido)
js_decode_uri:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    ldr     x20, [x19]
    add     x0, x20, #9
    bl      js_alloc
    cbz     x0, 9f
    mov     x21, x0
    mov     x22, #0
    mov     x2, #0
1:  cmp     x2, x20
    b.ge    8f
    add     x3, x19, #8
    ldrb    w4, [x3, x2]
    cmp     w4, #'%'
    b.ne    7f
    add     x5, x2, #2
    cmp     x5, x20
    b.ge    .Ldu_err
    add     x5, x2, #1
    ldrb    w0, [x3, x5]
    stp     x2, x3, [sp, #-16]!
    bl      js_digit_val
    ldp     x2, x3, [sp], #16
    cmp     w0, #0
    b.lt    .Ldu_err
    cmp     w0, #16
    b.ge    .Ldu_err
    lsl     w4, w0, #4
    add     x5, x2, #2
    ldrb    w0, [x3, x5]
    stp     x2, x3, [sp, #-16]!
    str     x4, [sp, #-16]!
    bl      js_digit_val
    ldr     x4, [sp], #16
    ldp     x2, x3, [sp], #16
    cmp     w0, #0
    b.lt    .Ldu_err
    cmp     w0, #16
    b.ge    .Ldu_err
    orr     w4, w4, w0
    add     x2, x2, #2
7:  add     x3, x21, #8
    strb    w4, [x3, x22]
    add     x22, x22, #1
    add     x2, x2, #1
    b       1b
8:  str     x22, [x21]
    add     x3, x21, #8
    strb    wzr, [x3, x22]
    mov     x0, x21
    b       9f
.Ldu_err:
    adrp    x0, js_msg_uri
    add     x0, x0, :lo12:js_msg_uri
    bl      js_runtime
    mov     x0, #0
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_rel_index: x0=tag x1=pay x2=comprimento w3=1 omissao=len
// -> x0 indice em [0,len] (negativo conta do fim)
js_rel_index:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x2
    mov     w20, w3
    cmp     x0, #JS_UNDEF
    b.ne    1f
    cbz     w20, 2f
    mov     x0, x19
    b       9f
2:  mov     x0, #0
    b       9f
1:  bl      js_to_number
    fcmp    d0, d0
    b.vs    2b
    frintz  d0, d0
    fcvtzs  x0, d0
    cmp     x0, #0
    b.ge    3f
    add     x0, x0, x19
    cmp     x0, #0
    b.ge    9f
    mov     x0, #0
    b       9f
3:  cmp     x0, x19
    b.le    9f
    mov     x0, x19
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_call_method: continua js_call_builtin (mesmo frame/registos)
js_call_method:
    cmp     w19, #JB_ARR_PUSH
    b.eq    .Lm_arr_push
    cmp     w19, #JB_ARR_POP
    b.eq    .Lm_arr_pop
    cmp     w19, #JB_ARR_JOIN
    b.eq    .Lm_arr_join
    cmp     w19, #JB_ARR_INDEXOF
    b.eq    .Lm_arr_indexof
    cmp     w19, #JB_ARR_INCLUDES
    b.eq    .Lm_arr_includes
    cmp     w19, #JB_ARR_SLICE
    b.eq    .Lm_arr_slice
    cmp     w19, #JB_ARR_CONCAT
    b.eq    .Lm_arr_concat
    cmp     w19, #JB_STR_CHARAT
    b.eq    .Lm_str_charat
    cmp     w19, #JB_STR_INDEXOF
    b.eq    .Lm_str_indexof
    cmp     w19, #JB_STR_INCLUDES
    b.eq    .Lm_str_includes
    cmp     w19, #JB_STR_SLICE
    b.eq    .Lm_str_slice
    cmp     w19, #JB_STR_UPPER
    b.eq    .Lm_str_case
    cmp     w19, #JB_STR_LOWER
    b.eq    .Lm_str_case
    cmp     w19, #JB_STR_TRIM
    b.eq    .Lm_str_trim
    cmp     w19, #JB_STR_SPLIT
    b.eq    .Lm_str_split
    cmp     w19, #JB_HASOWN
    b.eq    .Lm_hasown
    cmp     w19, #JB_TOSTRING
    b.eq    .Lm_tostring
    cmp     w19, #JB_ARR_MAP
    b.lt    71f
    cmp     w19, #JB_ARR_REDUCE
    b.le    js_arr_callback
71: cmp     w19, #JB_STR_REPLACE
    b.lt    72f
    cmp     w19, #JB_TOFIXED
    b.le    js_str_extra
72: b       .Lcb_undef
.Lm_arr_push:
    mov     w20, #0
1:  cmp     w20, w23
    b.ge    2f
    mov     x0, x22
    mov     w1, w23
    mov     w2, w20
    bl      js_arg
    mov     x2, x1
    mov     x1, x0
    mov     x0, x21
    bl      js_arr_push
    BERR    .Lcb_undef
    add     w20, w20, #1
    b       1b
2:  ldr     x2, [x21]
    scvtf   d0, x2
    b       .Lcb_num
.Lm_arr_pop:
    ldr     x2, [x21]
    cbz     x2, .Lcb_undef
    sub     x2, x2, #1
    str     x2, [x21]
    ldr     x3, [x21, #16]
    add     x3, x3, x2, lsl #4
    ldp     x0, x1, [x3]
    b       .Lcb_ret
.Lm_arr_join:
    cbz     w23, 1f
    ARG     0
    cmp     x0, #JS_UNDEF
    b.eq    1f
    bl      js_to_string
    cbz     x0, .Lcb_undef
    ldr     x2, [x0]
    add     x1, x0, #8
    mov     x0, x21
    bl      js_array_join
    b       .Lcb_strptr
1:  mov     x0, x21
    adrp    x1, js_str_comma
    add     x1, x1, :lo12:js_str_comma
    mov     x2, #1
    bl      js_array_join
    b       .Lcb_strptr
.Lm_arr_indexof:
    mov     w24, #0                 // includes=0
    b       .Lm_arr_search
.Lm_arr_includes:
    mov     w24, #1
.Lm_arr_search:
    ARG     0
    stp     x0, x1, [sp, #-16]!
    ARG     1
    ldr     x2, [x21]
    mov     w3, #0
    bl      js_rel_index
    mov     x20, x0                 // i
    ldp     x0, x1, [sp], #16
    stp     x0, x1, [sp, #-16]!     // alvo
1:  ldr     x2, [x21]
    cmp     x20, x2
    b.ge    3f
    bl      js_step
    BERR    4f
    ldr     x3, [x21, #16]
    add     x3, x3, x20, lsl #4
    ldp     x0, x1, [x3]
    ldp     x2, x3, [sp]
    // includes: NaN encontra NaN
    cbz     w24, 2f
    cmp     x0, #JS_NUM
    b.ne    2f
    cmp     x2, #JS_NUM
    b.ne    2f
    fmov    d0, x1
    fcmp    d0, d0
    b.vc    2f
    fmov    d0, x3
    fcmp    d0, d0
    b.vs    5f
2:  bl      js_strict_eq
    cbnz    w0, 5f
    add     x20, x20, #1
    b       1b
5:  add     sp, sp, #16
    cbz     w24, 6f
    mov     w0, #1
    b       .Lcb_bool
6:  scvtf   d0, x20
    b       .Lcb_num
3:  add     sp, sp, #16
    cbz     w24, 31f
    mov     w0, #0
    b       .Lcb_bool
31: movz    x16, #65535
    movk    x16, #65535, lsl #16
    movk    x16, #65535, lsl #32
    movk    x16, #65535, lsl #48
    scvtf   d0, x16
    b       .Lcb_num
4:  add     sp, sp, #16
    b       .Lcb_undef
.Lm_arr_slice:
    ARG     0
    ldr     x2, [x21]
    mov     w3, #0
    bl      js_rel_index
    mov     x20, x0                 // inicio
    ARG     1
    ldr     x2, [x21]
    mov     w3, #1
    bl      js_rel_index
    str     x0, [sp, #-16]!         // fim
    bl      js_arr_new
    ldr     x2, [sp], #16
    cbz     x0, .Lcb_undef
    str     x2, [sp, #-16]!
    mov     x24, x0                 // novo array (w24 livre)
1:  ldr     x2, [sp]
    cmp     x20, x2
    b.ge    2f
    ldr     x3, [x21, #16]
    add     x3, x3, x20, lsl #4
    ldp     x1, x2, [x3]
    mov     x0, x24
    bl      js_arr_push
    BERR    3f
    add     x20, x20, #1
    b       1b
2:  add     sp, sp, #16
    mov     x0, #JS_ARR
    mov     x1, x24
    b       .Lcb_ret
3:  add     sp, sp, #16
    b       .Lcb_undef
.Lm_arr_concat:
    bl      js_arr_new
    cbz     x0, .Lcb_undef
    mov     x24, x0
    // copiar recetor
    mov     x20, #0
1:  ldr     x2, [x21]
    cmp     x20, x2
    b.ge    2f
    ldr     x3, [x21, #16]
    add     x3, x3, x20, lsl #4
    ldp     x1, x2, [x3]
    mov     x0, x24
    bl      js_arr_push
    BERR    .Lcb_undef
    add     x20, x20, #1
    b       1b
2:  mov     w20, #0                 // arg i
21: cmp     w20, w23
    b.ge    29f
    mov     x0, x22
    mov     w1, w23
    mov     w2, w20
    bl      js_arg
    cmp     x0, #JS_ARR
    b.ne    25f
    mov     x3, x1                  // array arg
    str     x3, [sp, #-16]!
    mov     x2, #0
22: ldr     x3, [sp]
    ldr     x4, [x3]
    cmp     x2, x4
    b.ge    23f
    str     x2, [sp, #-16]!
    ldr     x4, [x3, #16]
    add     x4, x4, x2, lsl #4
    ldp     x1, x2, [x4]
    mov     x0, x24
    bl      js_arr_push
    ldr     x2, [sp], #16
    BERR    24f
    add     x2, x2, #1
    b       22b
23: add     sp, sp, #16
    b       26f
24: add     sp, sp, #16
    b       .Lcb_undef
25: mov     x2, x1
    mov     x1, x0
    mov     x0, x24
    bl      js_arr_push
    BERR    .Lcb_undef
26: add     w20, w20, #1
    b       21b
29: mov     x0, #JS_ARR
    mov     x1, x24
    b       .Lcb_ret
.Lm_str_charat:
    NUMARG  0
    fcvtzs  x2, d0
    ldr     x3, [x21]
    cmp     x2, #0
    b.lt    .Lcb_empty_str
    cmp     x2, x3
    b.ge    .Lcb_empty_str
    add     x3, x21, #8
    add     x0, x3, x2
    mov     x1, #1
    bl      js_str_val
    b       .Lcb_ret
.Lm_str_indexof:
    mov     w24, #0
    b       .Lm_str_search
.Lm_str_includes:
    mov     w24, #1
.Lm_str_search:
    ARG     0
    bl      js_to_string
    cbz     x0, .Lcb_undef
    str     x0, [sp, #-16]!         // agulha
    ARG     1
    ldr     x2, [x21]
    mov     w3, #0
    bl      js_rel_index
    mov     x20, x0                 // inicio
    ldr     x3, [sp]                // agulha strptr
    ldr     x4, [x3]                // agulha len
    ldr     x5, [x21]               // palheiro len
    cbz     x4, 5f                  // agulha vazia: inicio
1:  add     x6, x20, x4
    cmp     x6, x5
    b.gt    3f
    bl      js_step
    BERR    4f
    add     x0, x21, #8
    add     x0, x0, x20
    mov     x1, x4
    add     x2, x3, #8
    mov     x3, x4
    str     x4, [sp, #-16]!
    str     x5, [sp, #-16]!
    bl      js_name_eq
    ldr     x5, [sp], #16
    ldr     x4, [sp], #16
    ldr     x3, [sp]
    cbnz    w0, 5f
    add     x20, x20, #1
    b       1b
5:  add     sp, sp, #16
    cbz     w24, 6f
    mov     w0, #1
    b       .Lcb_bool
6:  scvtf   d0, x20
    b       .Lcb_num
3:  add     sp, sp, #16
    cbz     w24, 31f
    mov     w0, #0
    b       .Lcb_bool
31: movz    x16, #65535
    movk    x16, #65535, lsl #16
    movk    x16, #65535, lsl #32
    movk    x16, #65535, lsl #48
    scvtf   d0, x16
    b       .Lcb_num
4:  add     sp, sp, #16
    b       .Lcb_undef
.Lm_str_slice:
    ARG     0
    ldr     x2, [x21]
    mov     w3, #0
    bl      js_rel_index
    mov     x20, x0
    ARG     1
    ldr     x2, [x21]
    mov     w3, #1
    bl      js_rel_index
    cmp     x0, x20
    b.ge    1f
    mov     x0, x20
1:  sub     x1, x0, x20
    add     x0, x21, #8
    add     x0, x0, x20
    bl      js_str_val
    b       .Lcb_ret
.Lm_str_case:
    ldr     x20, [x21]
    add     x0, x20, #9
    bl      js_alloc
    cbz     x0, .Lcb_undef
    str     x20, [x0]
    mov     x2, #0
1:  cmp     x2, x20
    b.ge    4f
    add     x3, x21, #8
    ldrb    w4, [x3, x2]
    cmp     w19, #JB_STR_UPPER
    b.ne    2f
    cmp     w4, #'a'
    b.lt    3f
    cmp     w4, #'z'
    b.gt    3f
    sub     w4, w4, #32
    b       3f
2:  cmp     w4, #'A'
    b.lt    3f
    cmp     w4, #'Z'
    b.gt    3f
    add     w4, w4, #32
3:  add     x3, x0, #8
    strb    w4, [x3, x2]
    add     x2, x2, #1
    b       1b
4:  add     x3, x0, #8
    strb    wzr, [x3, x20]
    b       .Lcb_strptr
.Lm_str_trim:
    ldr     x20, [x21]              // fim
    mov     x2, #0                  // inicio
1:  cmp     x2, x20
    b.ge    3f
    add     x3, x21, #8
    ldrb    w4, [x3, x2]
    cmp     w4, #' '
    b.eq    11f
    cmp     w4, #9
    b.eq    11f
    cmp     w4, #10
    b.eq    11f
    cmp     w4, #13
    b.ne    2f
11: add     x2, x2, #1
    b       1b
2:  cbz     x20, 3f
    sub     x4, x20, #1
    add     x3, x21, #8
    ldrb    w4, [x3, x4]
    cmp     w4, #' '
    b.eq    21f
    cmp     w4, #9
    b.eq    21f
    cmp     w4, #10
    b.eq    21f
    cmp     w4, #13
    b.ne    3f
21: sub     x20, x20, #1
    b       2b
3:  cmp     x20, x2
    b.ge    4f
    mov     x20, x2
4:  sub     x1, x20, x2
    add     x0, x21, #8
    add     x0, x0, x2
    bl      js_str_val
    b       .Lcb_ret
.Lm_str_split:
    bl      js_arr_new
    cbz     x0, .Lcb_undef
    mov     x24, x0                 // resultado
    cmp     w23, #2
    b.lt    1f
    NUMARG  1
    fcvtzs  x20, d0
    cbnz    x20, 1f
    mov     x0, #JS_ARR             // limite 0: []
    mov     x1, x24
    b       .Lcb_ret
1:  cbz     w23, .Lm_split_whole
    ARG     0
    cmp     x0, #JS_UNDEF
    b.eq    .Lm_split_whole
    bl      js_to_string
    cbz     x0, .Lcb_undef
    sub     sp, sp, #48
    str     x0, [sp]                // separador strptr
    str     xzr, [sp, #8]           // cursor
    str     xzr, [sp, #16]          // inicio do trecho
    mov     x2, #-1
    str     x2, [sp, #24]           // limite (-1 sem limite)
    cmp     w23, #2
    b.lt    1f
    NUMARG  1
    fcvtzs  x2, d0
    str     x2, [sp, #24]
1:  ldr     x0, [sp]
    ldr     x4, [x0]
    cbz     x4, .Lm_split_chars
.Lm_split_loop:
    ldr     x3, [sp]
    ldr     x4, [x3]                // sep len
    ldr     x5, [x21]               // str len
    ldr     x2, [sp, #8]            // cursor
    add     x6, x2, x4
    cmp     x6, x5
    b.gt    .Lm_split_tail
    bl      js_step
    BERR    .Lm_split_err
    add     x0, x21, #8
    add     x0, x0, x2
    mov     x1, x4
    add     x2, x3, #8
    mov     x3, x4
    bl      js_name_eq
    cbz     w0, .Lm_split_adv
    // trecho [inicio, cursor)
    ldr     x20, [sp, #16]
    ldr     x2, [sp, #8]
    add     x0, x21, #8
    add     x0, x0, x20
    sub     x1, x2, x20
    bl      js_str_val
    BERR    .Lm_split_err
    mov     x2, x1
    mov     x1, x0
    mov     x0, x24
    bl      js_arr_push
    BERR    .Lm_split_err
    ldr     x2, [sp, #24]
    cmp     x2, #0
    b.lt    1f
    ldr     x3, [x24]
    cmp     x3, x2
    b.ge    .Lm_split_done
1:  ldr     x3, [sp]
    ldr     x4, [x3]
    ldr     x2, [sp, #8]
    add     x2, x2, x4
    str     x2, [sp, #8]
    str     x2, [sp, #16]
    b       .Lm_split_loop
.Lm_split_adv:
    ldr     x2, [sp, #8]
    add     x2, x2, #1
    str     x2, [sp, #8]
    b       .Lm_split_loop
.Lm_split_chars:
    mov     x20, #0
1:  ldr     x5, [x21]
    cmp     x20, x5
    b.ge    2f
    add     x0, x21, #8
    add     x0, x0, x20
    mov     x1, #1
    bl      js_str_val
    mov     x2, x1
    mov     x1, x0
    mov     x0, x24
    bl      js_arr_push
    BERR    .Lm_split_err
    ldr     x2, [sp, #24]
    cmp     x2, #0
    b.lt    3f
    ldr     x3, [x24]
    cmp     x3, x2
    b.ge    2f
3:  add     x20, x20, #1
    b       1b
2:  add     sp, sp, #48
    mov     x0, #JS_ARR
    mov     x1, x24
    b       .Lcb_ret
.Lm_split_tail:
    ldr     x20, [sp, #16]
    add     sp, sp, #48
    add     x0, x21, #8
    add     x0, x0, x20
    ldr     x1, [x21]
    sub     x1, x1, x20
    bl      js_str_val
    mov     x2, x1
    mov     x1, x0
    mov     x0, x24
    bl      js_arr_push
    mov     x0, #JS_ARR
    mov     x1, x24
    b       .Lcb_ret
.Lm_split_done:
    add     sp, sp, #48
    mov     x0, #JS_ARR
    mov     x1, x24
    b       .Lcb_ret
.Lm_split_err:
    add     sp, sp, #48
    b       .Lcb_undef
.Lm_split_whole:
    mov     x0, x24
    mov     x1, #JS_STR
    mov     x2, x21
    bl      js_arr_push
    mov     x0, #JS_ARR
    mov     x1, x24
    b       .Lcb_ret
.Lm_hasown:
    ARG     0
    bl      js_key_to_name
    cbz     x0, .Lcb_false2
    mov     x2, x0
    mov     x3, x1
    cmp     x20, #JS_OBJ
    b.ne    1f
    mov     x0, x21
    mov     x1, x2
    mov     x2, x3
    bl      js_obj_find_prop
    cmp     x0, #0
    cset    w0, ne
    b       .Lcb_bool
1:  cmp     x20, #JS_ARR
    b.ne    .Lcb_false2
    stp     x2, x3, [sp, #-16]!
    mov     x0, x2
    mov     x1, x3
    adrp    x2, js_name_length
    add     x2, x2, :lo12:js_name_length
    bl      js_name_is
    ldp     x2, x3, [sp], #16
    cbnz    w0, .Lcb_true2
    mov     x0, x2
    mov     x1, x3
    bl      js_name_to_index
    cmp     x0, #0
    b.lt    .Lcb_false2
    ldr     x2, [x21]
    cmp     x0, x2
    cset    w0, lt
    b       .Lcb_bool
.Lcb_true2:
    mov     w0, #1
    b       .Lcb_bool
.Lcb_false2:
    mov     w0, #0
    b       .Lcb_bool
.Lm_tostring:
    cmp     x20, #JS_NUM
    b.ne    1f
    cbz     w23, 1f
    NUMARG  0
    fcvtzs  w2, d0                 // radix
    cmp     w2, #10
    b.eq    1f
    cmp     w2, #2
    b.lt    .Lm_radix_err
    cmp     w2, #36
    b.gt    .Lm_radix_err
    fmov    d0, x21
    mov     w1, w2
    bl      js_num_radix_str
    b       .Lcb_strptr
1:  mov     x0, x20
    mov     x1, x21
    bl      js_to_string
    b       .Lcb_strptr
.Lm_radix_err:
    adrp    x0, js_msg_radix
    add     x0, x0, :lo12:js_msg_radix
    bl      js_runtime
    b       .Lcb_undef

// js_num_radix_str: d0=valor w1=radix -> x0=strptr (parte inteira)
js_num_radix_str:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    sub     sp, sp, #80
    mov     w19, w1
    mov     x20, #0                 // pos no buffer invertido
    fcmp    d0, #0.0
    b.ge    1f
    mov     w2, #1
    str     w2, [sp, #72]           // negativo
    fneg    d0, d0
    b       2f
1:  str     wzr, [sp, #72]
2:  frintz  d0, d0
    fcmp    d0, #0.0
    b.ne    3f
    mov     w2, #'0'
    strb    w2, [sp]
    mov     x20, #1
    b       5f
3:  fcmp    d0, #0.0
    b.le    5f
    scvtf   d1, w19
    fdiv    d2, d0, d1
    frintm  d2, d2
    fmul    d3, d2, d1
    fsub    d3, d0, d3              // resto
    fcvtzs  w4, d3
    cmp     w4, #10
    b.lt    4f
    add     w4, w4, #('a'-10)
    b       41f
4:  add     w4, w4, #'0'
41: strb    w4, [sp, x20]
    add     x20, x20, #1
    fmov    d0, d2
    cmp     x20, #64
    b.lt    3b
5:  ldr     w2, [sp, #72]
    cbz     w2, 6f
    mov     w2, #'-'
    strb    w2, [sp, x20]
    add     x20, x20, #1
6:  // inverter para strptr
    add     x0, x20, #9
    bl      js_alloc
    cbz     x0, 9f
    str     x20, [x0]
    mov     x2, #0
7:  cmp     x2, x20
    b.ge    8f
    sub     x3, x20, x2
    sub     x3, x3, #1
    ldrb    w4, [sp, x3]
    add     x3, x0, #8
    strb    w4, [x3, x2]
    add     x2, x2, #1
    b       7b
8:  add     x3, x0, #8
    strb    wzr, [x3, x20]
9:  add     sp, sp, #80
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// JSON
// ============================================================
// js_json_escape_str: x0=strptr -> x0=strptr com aspas e escapes
js_json_escape_str:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    ldr     x20, [x19]
    mov     x0, x20
    lsl     x0, x0, #2              // pior caso \u00XX (6) aprox
    add     x0, x0, x20
    add     x0, x0, x20
    add     x0, x0, #16
    bl      js_alloc
    cbz     x0, 9f
    mov     x21, x0
    mov     x22, #0                 // escrito
    add     x3, x21, #8
    mov     w4, #'"'
    strb    w4, [x3, x22]
    add     x22, x22, #1
    mov     x2, #0
1:  cmp     x2, x20
    b.ge    8f
    add     x3, x19, #8
    ldrb    w4, [x3, x2]
    cmp     w4, #'"'
    b.eq    2f
    cmp     w4, #'\\'
    b.eq    2f
    cmp     w4, #10
    b.eq    3f
    cmp     w4, #13
    b.eq    31f
    cmp     w4, #9
    b.eq    32f
    cmp     w4, #32
    b.lt    4f
    add     x3, x21, #8
    strb    w4, [x3, x22]
    add     x22, x22, #1
    b       7f
2:  add     x3, x21, #8
    mov     w5, #'\\'
    strb    w5, [x3, x22]
    add     x22, x22, #1
    strb    w4, [x3, x22]
    add     x22, x22, #1
    b       7f
3:  mov     w4, #'n'
    b       35f
31: mov     w4, #'r'
    b       35f
32: mov     w4, #'t'
35: add     x3, x21, #8
    mov     w5, #'\\'
    strb    w5, [x3, x22]
    add     x22, x22, #1
    strb    w4, [x3, x22]
    add     x22, x22, #1
    b       7f
4:  // \u00XX
    add     x3, x21, #8
    mov     w5, #'\\'
    strb    w5, [x3, x22]
    add     x22, x22, #1
    mov     w5, #'u'
    strb    w5, [x3, x22]
    add     x22, x22, #1
    mov     w5, #'0'
    strb    w5, [x3, x22]
    add     x22, x22, #1
    strb    w5, [x3, x22]
    add     x22, x22, #1
    lsr     w5, w4, #4
    adrp    x6, js_hex_digits
    add     x6, x6, :lo12:js_hex_digits
    ldrb    w5, [x6, x5]
    strb    w5, [x3, x22]
    add     x22, x22, #1
    and     w5, w4, #15
    ldrb    w5, [x6, x5]
    strb    w5, [x3, x22]
    add     x22, x22, #1
7:  add     x2, x2, #1
    b       1b
8:  add     x3, x21, #8
    mov     w4, #'"'
    strb    w4, [x3, x22]
    add     x22, x22, #1
    strb    wzr, [x3, x22]
    str     x22, [x21]
    mov     x0, x21
9:  ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_json_stringify: x0=tag x1=pay -> valor (string ou undefined)
js_json_stringify:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    LDGW    w2, js_json_depth
    cmp     w2, #32
    b.lt    1f
    adrp    x0, js_msg_cycle
    add     x0, x0, :lo12:js_msg_cycle
    bl      js_runtime
    b       .Ljs_undef
1:  cmp     x19, #JS_UNDEF
    b.eq    .Ljs_undef
    cmp     x19, #JS_FUNC
    b.eq    .Ljs_undef
    cmp     x19, #JS_BUILTIN
    b.eq    .Ljs_undef
    cmp     x19, #JS_NULL
    b.ne    2f
    adrp    x0, js_str_null
    add     x0, x0, :lo12:js_str_null
    bl      js_cstr_val
    b       .Ljs_ret
2:  cmp     x19, #JS_BOOL
    b.ne    3f
    cbz     x20, 21f
    adrp    x0, js_str_true
    add     x0, x0, :lo12:js_str_true
    b       22f
21: adrp    x0, js_str_false
    add     x0, x0, :lo12:js_str_false
22: bl      js_cstr_val
    b       .Ljs_ret
3:  cmp     x19, #JS_NUM
    b.ne    4f
    fmov    d0, x20
    fcmp    d0, d0
    b.vs    .Ljs_null
    fabs    d1, d0
    movz    x16, #0
    movk    x16, #32752, lsl #48
    fmov    d2, x16
    fcmp    d1, d2
    b.eq    .Ljs_null
    mov     x0, x19
    mov     x1, x20
    bl      js_to_string
    b       .Ljs_strptr
.Ljs_null:
    adrp    x0, js_str_null
    add     x0, x0, :lo12:js_str_null
    bl      js_cstr_val
    b       .Ljs_ret
4:  cmp     x19, #JS_STR
    b.ne    5f
    mov     x0, x20
    bl      js_json_escape_str
    b       .Ljs_strptr
5:  cmp     x19, #JS_ARR
    b.eq    .Ljs_array
    cmp     x19, #JS_OBJ
    b.eq    .Ljs_object
    // elem: como objeto vazio
    adrp    x0, js_str_empty_obj
    add     x0, x0, :lo12:js_str_empty_obj
    bl      js_cstr_val
    b       .Ljs_ret
.Ljs_array:
    LDGW    w2, js_json_depth
    add     w2, w2, #1
    STGW    w2, js_json_depth
    adrp    x0, js_str_lbracket
    add     x0, x0, :lo12:js_str_lbracket
    bl      js_str_from_cstr
    mov     x21, x0
    cbz     x21, .Ljs_depth_undef
    mov     x22, #0
51: ldr     x2, [x20]
    cmp     x22, x2
    b.ge    54f
    bl      js_step
    BERR    .Ljs_depth_undef
    cbz     x22, 52f
    adrp    x0, js_str_comma
    add     x0, x0, :lo12:js_str_comma
    bl      js_str_from_cstr
    cbz     x0, .Ljs_depth_undef
    mov     x1, x0
    mov     x0, x21
    bl      js_str_concat
    mov     x21, x0
    cbz     x21, .Ljs_depth_undef
52: ldr     x3, [x20, #16]
    add     x3, x3, x22, lsl #4
    ldp     x0, x1, [x3]
    bl      js_json_stringify
    BERR    .Ljs_depth_undef
    cmp     x0, #JS_UNDEF
    b.ne    53f
    adrp    x0, js_str_null
    add     x0, x0, :lo12:js_str_null
    bl      js_str_from_cstr
    b       531f
53: mov     x0, x1                 // strptr do resultado
531: cbz     x0, .Ljs_depth_undef
    mov     x1, x0
    mov     x0, x21
    bl      js_str_concat
    mov     x21, x0
    cbz     x21, .Ljs_depth_undef
    add     x22, x22, #1
    b       51b
54: adrp    x0, js_str_rbracket
    add     x0, x0, :lo12:js_str_rbracket
    bl      js_str_from_cstr
    cbz     x0, .Ljs_depth_undef
    mov     x1, x0
    mov     x0, x21
    bl      js_str_concat
    mov     x21, x0
    LDGW    w2, js_json_depth
    sub     w2, w2, #1
    STGW    w2, js_json_depth
    mov     x0, x21
    b       .Ljs_strptr
.Ljs_object:
    LDGW    w2, js_json_depth
    add     w2, w2, #1
    STGW    w2, js_json_depth
    adrp    x0, js_str_lbrace
    add     x0, x0, :lo12:js_str_lbrace
    bl      js_str_from_cstr
    mov     x21, x0
    cbz     x21, .Ljs_depth_undef
    mov     x22, #0                 // i
    str     xzr, [sp, #-16]!        // primeiro? (1=ja houve)
61: ldr     x2, [x20, #8]
    cmp     x22, x2
    b.ge    64f
    bl      js_step
    BERR    65f
    ldr     x3, [x20, #24]
    add     x3, x3, x22, lsl #5
    ldp     x0, x1, [x3, #16]
    bl      js_json_stringify
    BERR    65f
    cmp     x0, #JS_UNDEF
    b.eq    63f
    str     x1, [sp, #-16]!         // valor strptr
    ldr     x2, [sp, #16]
    cbz     x2, 62f
    adrp    x0, js_str_comma
    add     x0, x0, :lo12:js_str_comma
    bl      js_str_from_cstr
    cbz     x0, 66f
    mov     x1, x0
    mov     x0, x21
    bl      js_str_concat
    mov     x21, x0
    cbz     x21, 66f
62: mov     x2, #1
    str     x2, [sp, #16]
    ldr     x3, [x20, #24]
    add     x3, x3, x22, lsl #5
    ldp     x0, x1, [x3]
    bl      js_str_from
    cbz     x0, 66f
    bl      js_json_escape_str
    cbz     x0, 66f
    mov     x1, x0
    mov     x0, x21
    bl      js_str_concat
    mov     x21, x0
    cbz     x21, 66f
    adrp    x0, js_str_colon
    add     x0, x0, :lo12:js_str_colon
    bl      js_str_from_cstr
    cbz     x0, 66f
    mov     x1, x0
    mov     x0, x21
    bl      js_str_concat
    mov     x21, x0
    cbz     x21, 66f
    ldr     x1, [sp]
    mov     x0, x21
    bl      js_str_concat
    mov     x21, x0
    add     sp, sp, #16
    cbz     x21, 65f
    b       63f
66: add     sp, sp, #16
    b       65f
63: add     x22, x22, #1
    b       61b
64: add     sp, sp, #16
    adrp    x0, js_str_rbrace
    add     x0, x0, :lo12:js_str_rbrace
    bl      js_str_from_cstr
    cbz     x0, .Ljs_depth_undef
    mov     x1, x0
    mov     x0, x21
    bl      js_str_concat
    mov     x21, x0
    LDGW    w2, js_json_depth
    sub     w2, w2, #1
    STGW    w2, js_json_depth
    mov     x0, x21
    b       .Ljs_strptr
65: add     sp, sp, #16
.Ljs_depth_undef:
    LDGW    w2, js_json_depth
    sub     w2, w2, #1
    STGW    w2, js_json_depth
    b       .Ljs_undef
.Ljs_strptr:
    cbz     x0, .Ljs_undef
    mov     x1, x0
    mov     x0, #JS_STR
    b       .Ljs_ret
.Ljs_undef:
    RETUNDEF
.Ljs_ret:
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_json_parse_value: recursivo sobre js_pos (depth em js_json_depth)
js_json_parse_value:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    bl      js_step
    BERR    .Ljp_undef
    LDGW    w2, js_json_depth
    cmp     w2, #64
    b.lt    1f
    adrp    x0, js_msg_json
    add     x0, x0, :lo12:js_msg_json
    bl      js_runtime
    b       .Ljp_undef
1:  bl      js_peek
    cmp     w0, #'{'
    b.eq    .Ljp_object
    cmp     w0, #'['
    b.eq    .Ljp_array
    cmp     w0, #'"'
    b.eq    .Ljp_string
    cmp     w0, #'-'
    b.eq    .Ljp_number
    sub     w2, w0, #'0'
    cmp     w2, #9
    b.ls    .Ljp_number
    adrp    x0, js_kw_true
    add     x0, x0, :lo12:js_kw_true
    bl      js_match_kw
    cbz     w0, 2f
    mov     w0, #1
    bl      js_bool_val
    b       .Ljp_ret
2:  adrp    x0, js_kw_false
    add     x0, x0, :lo12:js_kw_false
    bl      js_match_kw
    cbz     w0, 3f
    mov     w0, #0
    bl      js_bool_val
    b       .Ljp_ret
3:  adrp    x0, js_kw_null
    add     x0, x0, :lo12:js_kw_null
    bl      js_match_kw
    cbz     w0, .Ljp_err
    mov     x0, #JS_NULL
    mov     x1, #0
    b       .Ljp_ret
.Ljp_string:
    bl      js_parse_string_literal
    cbz     x0, .Ljp_undef
    mov     x1, x0
    mov     x0, #JS_STR
    b       .Ljp_ret
.Ljp_number:
    LDG     x19, js_pos
    LDG     x20, js_end
    mov     x0, x19
    sub     x1, x20, x19
    bl      js_scan_num
    cbz     w1, .Ljp_err
    add     x19, x19, x0
    STG     x19, js_pos
    bl      js_num_val
    b       .Ljp_ret
.Ljp_array:
    mov     x0, #1
    bl      js_advance
    bl      js_arr_new
    cbz     x0, .Ljp_undef
    mov     x19, x0
    LDGW    w2, js_json_depth
    add     w2, w2, #1
    STGW    w2, js_json_depth
    mov     w0, #']'
    bl      js_eat
    cbnz    w0, .Ljp_array_done
11: bl      js_json_parse_value
    BERR    .Ljp_depth_undef
    mov     x2, x1
    mov     x1, x0
    mov     x0, x19
    bl      js_arr_push
    BERR    .Ljp_depth_undef
    mov     w0, #','
    bl      js_eat
    cbnz    w0, 11b
    mov     w0, #']'
    adrp    x1, js_msg_json
    add     x1, x1, :lo12:js_msg_json
    bl      js_expect
    cbz     w0, .Ljp_depth_undef
.Ljp_array_done:
    LDGW    w2, js_json_depth
    sub     w2, w2, #1
    STGW    w2, js_json_depth
    mov     x0, #JS_ARR
    mov     x1, x19
    b       .Ljp_ret
.Ljp_object:
    mov     x0, #1
    bl      js_advance
    mov     w0, #JS_OBJ_NORMAL
    bl      js_obj_new
    cbz     x0, .Ljp_undef
    mov     x19, x0
    LDGW    w2, js_json_depth
    add     w2, w2, #1
    STGW    w2, js_json_depth
    mov     w0, #'}'
    bl      js_eat
    cbnz    w0, .Ljp_object_done
21: bl      js_peek
    cmp     w0, #'"'
    b.ne    .Ljp_depth_err
    bl      js_parse_string_literal
    cbz     x0, .Ljp_depth_undef
    ldr     x22, [x0]
    add     x21, x0, #8
    mov     w0, #':'
    adrp    x1, js_msg_json
    add     x1, x1, :lo12:js_msg_json
    bl      js_expect
    cbz     w0, .Ljp_depth_undef
    bl      js_json_parse_value
    BERR    .Ljp_depth_undef
    mov     x3, x0
    mov     x4, x1
    mov     x0, x19
    mov     x1, x21
    mov     x2, x22
    bl      js_obj_set_prop
    BERR    .Ljp_depth_undef
    mov     w0, #','
    bl      js_eat
    cbnz    w0, 21b
    mov     w0, #'}'
    adrp    x1, js_msg_json
    add     x1, x1, :lo12:js_msg_json
    bl      js_expect
    cbz     w0, .Ljp_depth_undef
.Ljp_object_done:
    LDGW    w2, js_json_depth
    sub     w2, w2, #1
    STGW    w2, js_json_depth
    mov     x0, #JS_OBJ
    mov     x1, x19
    b       .Ljp_ret
.Ljp_depth_err:
    adrp    x0, js_msg_json
    add     x0, x0, :lo12:js_msg_json
    bl      js_runtime
.Ljp_depth_undef:
    LDGW    w2, js_json_depth
    sub     w2, w2, #1
    STGW    w2, js_json_depth
    b       .Ljp_undef
.Ljp_err:
    adrp    x0, js_msg_json
    add     x0, x0, :lo12:js_msg_json
    bl      js_runtime
.Ljp_undef:
    RETUNDEF
.Ljp_ret:
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_json_parse_str: x0=strptr -> valor (guarda/restaura parser)
js_json_parse_str:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    sub     sp, sp, #48
    LDG     x2, js_src
    str     x2, [sp]
    LDG     x2, js_pos
    str     x2, [sp, #8]
    LDG     x2, js_end
    str     x2, [sp, #16]
    LDGW    w2, js_skip
    str     w2, [sp, #24]
    LDGW    w2, js_json_depth
    str     w2, [sp, #28]
    add     x2, x0, #8
    STG     x2, js_src
    STG     x2, js_pos
    ldr     x3, [x0]
    add     x2, x2, x3
    STG     x2, js_end
    STGW    wzr, js_skip
    STGW    wzr, js_json_depth
    bl      js_json_parse_value
    stp     x0, x1, [sp, #32]
    BERR    1f
    bl      js_peek
    cbz     w0, 1f
    adrp    x0, js_msg_json
    add     x0, x0, :lo12:js_msg_json
    bl      js_runtime
1:  // erros de sintaxe do JSON sao apanhaveis (codigo 2)
    LDGW    w2, js_err
    cmp     w2, #1
    b.ne    2f
    mov     w2, #2
    STGW    w2, js_err
2:  ldr     x2, [sp]
    STG     x2, js_src
    ldr     x2, [sp, #8]
    STG     x2, js_pos
    ldr     x2, [sp, #16]
    STG     x2, js_end
    ldr     w2, [sp, #24]
    STGW    w2, js_skip
    ldr     w2, [sp, #28]
    STGW    w2, js_json_depth
    ldp     x0, x1, [sp, #32]
    add     sp, sp, #48
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// API publica
// ============================================================
// js_declare_global: x0=nome cstr x1=tag x2=pay
js_declare_global:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    bl      js_strlen
    mov     x2, x0
    LDG     x0, js_global_env
    mov     x1, x19
    mov     x3, x20
    mov     x4, x21
    mov     w5, #0
    bl      js_env_declare
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_declare_builtin: x0=nome cstr w1=id x2=recv_pay
js_declare_builtin:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     w0, w1
    mov     x1, #JS_UNDEF
    // x2 = recv_pay ja
    bl      js_builtin_val
    mov     x2, x1
    mov     x1, x0
    mov     x0, x19
    bl      js_declare_global
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_declare_obj_global: x0=nome cstr w1=kind
js_declare_obj_global:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     w0, w1
    bl      js_obj_new
    mov     x2, x0
    mov     x1, #JS_OBJ
    mov     x0, x19
    bl      js_declare_global
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

js_install_globals:
    stp     x29, x30, [sp, #-16]!
    mov     x0, #0
    bl      js_env_new
    STG     x0, js_global_env
    STG     x0, js_env
    adrp    x0, js_name_console
    add     x0, x0, :lo12:js_name_console
    mov     w1, #JS_OBJ_CONSOLE
    bl      js_declare_obj_global
    adrp    x0, js_name_document
    add     x0, x0, :lo12:js_name_document
    mov     w1, #JS_OBJ_DOC
    bl      js_declare_obj_global
    adrp    x0, js_name_Math
    add     x0, x0, :lo12:js_name_Math
    mov     w1, #JS_OBJ_MATH
    bl      js_declare_obj_global
    adrp    x0, js_name_JSON
    add     x0, x0, :lo12:js_name_JSON
    mov     w1, #JS_OBJ_JSON
    bl      js_declare_obj_global
    adrp    x0, js_kw_undefined
    add     x0, x0, :lo12:js_kw_undefined
    mov     x1, #JS_UNDEF
    mov     x2, #0
    bl      js_declare_global
    adrp    x0, js_str_nan
    add     x0, x0, :lo12:js_str_nan
    mov     x1, #JS_NUM
    movz    x2, #0
    movk    x2, #32760, lsl #48
    bl      js_declare_global
    adrp    x0, js_str_inf
    add     x0, x0, :lo12:js_str_inf
    mov     x1, #JS_NUM
    movz    x2, #0
    movk    x2, #32752, lsl #48
    bl      js_declare_global
    adrp    x0, js_name_setTimeout
    add     x0, x0, :lo12:js_name_setTimeout
    mov     w1, #JB_SETTIMEOUT
    mov     x2, #0
    bl      js_declare_builtin
    adrp    x0, js_name_clearTimeout
    add     x0, x0, :lo12:js_name_clearTimeout
    mov     w1, #JB_CLEARTIMEOUT
    mov     x2, #0
    bl      js_declare_builtin
    adrp    x0, js_name_String
    add     x0, x0, :lo12:js_name_String
    mov     w1, #JB_STRING
    mov     x2, #0
    bl      js_declare_builtin
    adrp    x0, js_name_Number
    add     x0, x0, :lo12:js_name_Number
    mov     w1, #JB_NUMBER
    mov     x2, #0
    bl      js_declare_builtin
    adrp    x0, js_name_Boolean
    add     x0, x0, :lo12:js_name_Boolean
    mov     w1, #JB_BOOLEAN
    mov     x2, #0
    bl      js_declare_builtin
    adrp    x0, js_name_parseInt
    add     x0, x0, :lo12:js_name_parseInt
    mov     w1, #JB_PARSEINT
    mov     x2, #0
    bl      js_declare_builtin
    adrp    x0, js_name_parseFloat
    add     x0, x0, :lo12:js_name_parseFloat
    mov     w1, #JB_PARSEFLOAT
    mov     x2, #0
    bl      js_declare_builtin
    adrp    x0, js_name_isNaN
    add     x0, x0, :lo12:js_name_isNaN
    mov     w1, #JB_ISNAN
    mov     x2, #0
    bl      js_declare_builtin
    adrp    x0, js_name_isFinite
    add     x0, x0, :lo12:js_name_isFinite
    mov     w1, #JB_ISFINITE
    mov     x2, #0
    bl      js_declare_builtin
    adrp    x0, js_name_alert
    add     x0, x0, :lo12:js_name_alert
    mov     w1, #JB_ALERT
    mov     x2, #0
    bl      js_declare_builtin
    adrp    x0, js_name_Array
    add     x0, x0, :lo12:js_name_Array
    mov     w1, #JB_ARRAY
    mov     x2, #0
    bl      js_declare_builtin
    adrp    x0, js_name_Object
    add     x0, x0, :lo12:js_name_Object
    mov     w1, #JB_OBJECT
    mov     x2, #0
    bl      js_declare_builtin
    adrp    x0, js_name_Date
    add     x0, x0, :lo12:js_name_Date
    mov     w1, #JB_DATE
    mov     x2, #0
    bl      js_declare_builtin
    adrp    x0, js_name_encodeURIComponent
    add     x0, x0, :lo12:js_name_encodeURIComponent
    mov     w1, #JB_ENCODE_URI
    mov     x2, #0
    bl      js_declare_builtin
    adrp    x0, js_name_decodeURIComponent
    add     x0, x0, :lo12:js_name_decodeURIComponent
    mov     w1, #JB_DECODE_URI
    mov     x2, #0
    bl      js_declare_builtin
    adrp    x0, js_str_error
    add     x0, x0, :lo12:js_str_error
    mov     w1, #JB_ERROR
    adrp    x2, js_str_error
    add     x2, x2, :lo12:js_str_error
    bl      js_declare_builtin
    adrp    x0, js_str_type_error
    add     x0, x0, :lo12:js_str_type_error
    mov     w1, #JB_ERROR
    adrp    x2, js_str_type_error
    add     x2, x2, :lo12:js_str_type_error
    bl      js_declare_builtin
    adrp    x0, js_str_ref_error
    add     x0, x0, :lo12:js_str_ref_error
    mov     w1, #JB_ERROR
    adrp    x2, js_str_ref_error
    add     x2, x2, :lo12:js_str_ref_error
    bl      js_declare_builtin
    adrp    x0, js_str_syntax_error
    add     x0, x0, :lo12:js_str_syntax_error
    mov     w1, #JB_ERROR
    adrp    x2, js_str_syntax_error
    add     x2, x2, :lo12:js_str_syntax_error
    bl      js_declare_builtin
    adrp    x0, js_str_range_error
    add     x0, x0, :lo12:js_str_range_error
    mov     w1, #JB_ERROR
    adrp    x2, js_str_range_error
    add     x2, x2, :lo12:js_str_range_error
    bl      js_declare_builtin
    ldp     x29, x30, [sp], #16
    ret

// js_reset: limpa sessao (ganchos e js_call_depth_max ficam)
js_reset:
    stp     x29, x30, [sp, #-16]!
    STG     xzr, js_arena_pos
    STGW    wzr, js_err
    STG     xzr, js_err_msg
    STGW    wzr, js_err_pos
    STGW    wzr, js_flow
    STGW    wzr, js_skip
    STGW    wzr, js_depth
    STGW    wzr, js_call_depth
    STGW    wzr, js_str_depth
    STGW    wzr, js_json_depth
    STGW    wzr, js_out_len
    STGW    wzr, js_title_len
    STGW    wzr, js_elem_count
    STGW    wzr, js_timer_seq
    STG     xzr, js_now
    STG     xzr, js_last_tag
    STG     xzr, js_last_pay
    STG     xzr, js_this_tag
    STG     xzr, js_this_pay
    STGW    wzr, js_lv_kind
    movz    x2, #16960
    movk    x2, #15, lsl #16
    STG     x2, js_budget_total
    STG     x2, js_budget
    adrp    x2, js_out_buf
    add     x2, x2, :lo12:js_out_buf
    strb    wzr, [x2]
    adrp    x2, js_title_buf
    add     x2, x2, :lo12:js_title_buf
    strb    wzr, [x2]
    // timers a zero
    adrp    x2, js_timers
    add     x2, x2, :lo12:js_timers
    mov     x3, #0
1:  cmp     x3, #(JS_MAX_TIMERS*40)
    b.ge    2f
    str     xzr, [x2, x3]
    add     x3, x3, #8
    b       1b
2:  LDG     x2, js_rand_state
    cbnz    x2, 3f
    movz    x2, #31300
    movk    x2, #52159, lsl #16
    movk    x2, #16525, lsl #32
    movk    x2, #313, lsl #48
    STG     x2, js_rand_state
3:  bl      js_install_globals
    ldp     x29, x30, [sp], #16
    ret

// js_run: x0=fonte x1=len(0=strlen) w2=orcamento -> w0 codigo
js_run:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    LDGW    w2, js_running
    cbz     w2, 1f
    mov     w0, #2
    b       .Lrun_ret
1:  LDG     x2, js_global_env
    cbnz    x2, 2f
    bl      js_reset
2:  cbnz    x20, 3f
    mov     x0, x19
    bl      js_strlen
    mov     x20, x0
3:  cmp     x20, #JS_SRC_MAX
    b.le    4f
    mov     w0, #1
    adrp    x1, js_msg_src_big
    add     x1, x1, :lo12:js_msg_src_big
    bl      js_set_err
    mov     w0, #1
    b       .Lrun_ret
4:  // copiar fonte para a arena
    add     x0, x20, #1
    bl      js_alloc
    cbnz    x0, 5f
    mov     w0, #4
    b       .Lrun_ret
5:  mov     x22, x0
    mov     x2, #0
51: cmp     x2, x20
    b.ge    52f
    ldrb    w3, [x19, x2]
    strb    w3, [x22, x2]
    add     x2, x2, #1
    b       51b
52: strb    wzr, [x22, x20]
    // saltar BOM UTF-8
    cmp     x20, #3
    b.lt    6f
    ldrb    w2, [x22]
    cmp     w2, #0xef
    b.ne    6f
    ldrb    w2, [x22, #1]
    cmp     w2, #0xbb
    b.ne    6f
    ldrb    w2, [x22, #2]
    cmp     w2, #0xbf
    b.ne    6f
    add     x22, x22, #3
    sub     x20, x20, #3
6:  STG     x22, js_src
    STG     x22, js_pos
    add     x2, x22, x20
    STG     x2, js_end
    cbz     w21, 61f
    mov     x2, x21
    b       62f
61: movz    x2, #16960
    movk    x2, #15, lsl #16
62: STG     x2, js_budget_total
    STG     x2, js_budget
    STGW    wzr, js_err
    STG     xzr, js_err_msg
    STGW    wzr, js_err_pos
    STGW    wzr, js_flow
    STGW    wzr, js_skip
    STGW    wzr, js_depth
    STGW    wzr, js_lv_kind
    STG     xzr, js_last_tag
    STG     xzr, js_last_pay
    STG     xzr, js_this_tag
    STG     xzr, js_this_pay
    LDG     x2, js_global_env
    STG     x2, js_env
    LDGW    w2, js_call_depth_max
    cbnz    w2, 63f
    mov     w2, #32
    STGW    w2, js_call_depth_max
63: mov     w2, #1
    STGW    w2, js_running
    mov     w0, #0
    mov     w1, #0
    bl      js_parse_statements
    STGW    wzr, js_running
    LDGW    w0, js_err
    cbnz    w0, .Lrun_ret
    LDGW    w2, js_flow
    cbz     w2, .Lrun_ok
    cmp     w2, #JS_FLOW_RET
    b.eq    .Lrun_ok
    STGW    wzr, js_flow
    cmp     w2, #JS_FLOW_THROW
    b.eq    7f
    adrp    x0, js_msg_break_outside
    add     x0, x0, :lo12:js_msg_break_outside
    bl      js_runtime
    mov     w0, #2
    b       .Lrun_ret
7:  LDG     x0, js_ret_tag
    LDG     x1, js_ret_pay
    STG     x0, js_last_tag
    STG     x1, js_last_pay
    adrp    x0, js_msg_uncaught
    add     x0, x0, :lo12:js_msg_uncaught
    bl      js_runtime
    mov     w0, #2
    b       .Lrun_ret
.Lrun_ok:
    mov     w0, #0
.Lrun_ret:
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

js_error_msg:
    LDG     x0, js_err_msg
    cbnz    x0, 1f
    adrp    x0, js_str_empty
    add     x0, x0, :lo12:js_str_empty
1:  ret

js_error_pos:
    LDGW    w0, js_err_pos
    ret

js_output:
    adrp    x0, js_out_buf
    add     x0, x0, :lo12:js_out_buf
    ret

js_output_len:
    LDGW    w0, js_out_len
    ret

js_clear_output:
    STGW    wzr, js_out_len
    adrp    x0, js_out_buf
    add     x0, x0, :lo12:js_out_buf
    strb    wzr, [x0]
    ret

// js_last_value_string: x0=out w1=cap -> w0=len
js_last_value_string:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     w20, w1
    LDG     x0, js_last_tag
    LDG     x1, js_last_pay
    bl      js_to_string
    cbz     x0, 8f
    ldr     x2, [x0]
    add     x3, x0, #8
    mov     x4, #0
    sub     w20, w20, #1
1:  cmp     x4, x2
    b.ge    2f
    cmp     x4, x20
    b.ge    2f
    ldrb    w5, [x3, x4]
    strb    w5, [x19, x4]
    add     x4, x4, #1
    b       1b
2:  strb    wzr, [x19, x4]
    mov     w0, w4
    b       9f
8:  strb    wzr, [x19]
    mov     w0, #0
9:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// js_tick: x0=agora_ms -> w0 corridos ou -erro
js_tick:
    stp     x29, x30, [sp, #-16]!
    str     x0, [sp, #-16]!
    LDG     x2, js_global_env
    cbnz    x2, 1f
    bl      js_reset
1:  ldr     x0, [sp], #16
    STG     x0, js_now
    LDGW    w2, js_running
    cbz     w2, 2f
    mov     w0, #-2
    b       9f
2:  mov     w2, #1
    STGW    w2, js_running
    mov     w0, #1
    bl      js_run_due
    str     w0, [sp, #-16]!
    STGW    wzr, js_running
    ldr     w0, [sp], #16
9:  ldp     x29, x30, [sp], #16
    ret

js_run_timers:
    stp     x29, x30, [sp, #-16]!
    LDGW    w2, js_running
    cbz     w2, 1f
    mov     w0, #-2
    b       9f
1:  mov     w2, #1
    STGW    w2, js_running
    mov     w0, #0
    bl      js_run_due
    str     w0, [sp, #-16]!
    STGW    wzr, js_running
    ldr     w0, [sp], #16
9:  ldp     x29, x30, [sp], #16
    ret

js_timers_pending:
    adrp    x2, js_timers
    add     x2, x2, :lo12:js_timers
    mov     x3, #0
    mov     w0, #0
1:  cmp     x3, #JS_MAX_TIMERS
    b.ge    2f
    mov     x4, #40
    madd    x5, x3, x4, x2
    ldr     x6, [x5]
    cbz     x6, 11f
    add     w0, w0, #1
11: add     x3, x3, #1
    b       1b
2:  ret

// js_next_timer_ms: -> x0 ms ate ao proximo prazo ou -1
js_next_timer_ms:
    adrp    x2, js_timers
    add     x2, x2, :lo12:js_timers
    mov     x3, #0
    mov     x0, #-1
1:  cmp     x3, #JS_MAX_TIMERS
    b.ge    2f
    mov     x4, #40
    madd    x5, x3, x4, x2
    ldr     x6, [x5]
    cbz     x6, 11f
    ldr     x6, [x5, #16]
    cmp     x0, #-1
    b.eq    12f
    cmp     x6, x0
    b.ge    11f
12: mov     x0, x6
11: add     x3, x3, #1
    b       1b
2:  cmp     x0, #-1
    b.eq    3f
    LDG     x2, js_now
    sub     x0, x0, x2
    cmp     x0, #0
    b.ge    3f
    mov     x0, #0
3:  ret

js_seed_random:
    orr     x0, x0, #1
    STG     x0, js_rand_state
    ret

// ============================================================
// Dados
// ============================================================
.section .rodata,"a",@progbits
js_hex_digits: .asciz "0123456789abcdef"
js_op_arrow: .asciz "=>"
js_op_inc: .asciz "++"
js_op_dec: .asciz "--"
.align 3
js_empty_str: .quad 0
    .byte 0

js_kw_break: .asciz "break"
js_kw_case: .asciz "case"
js_kw_catch: .asciz "catch"
js_kw_const: .asciz "const"
js_kw_continue: .asciz "continue"
js_kw_debugger: .asciz "debugger"
js_kw_default: .asciz "default"
js_kw_delete: .asciz "delete"
js_kw_do: .asciz "do"
js_kw_else: .asciz "else"
js_kw_false: .asciz "false"
js_kw_finally: .asciz "finally"
js_kw_for: .asciz "for"
js_kw_function: .asciz "function"
js_kw_if: .asciz "if"
js_kw_in: .asciz "in"
js_kw_let: .asciz "let"
js_kw_new: .asciz "new"
js_kw_null: .asciz "null"
js_kw_of: .asciz "of"
js_kw_return: .asciz "return"
js_kw_switch: .asciz "switch"
js_kw_this: .asciz "this"
js_kw_throw: .asciz "throw"
js_kw_true: .asciz "true"
js_kw_try: .asciz "try"
js_kw_typeof: .asciz "typeof"
js_kw_undefined: .asciz "undefined"
js_kw_var: .asciz "var"
js_kw_void: .asciz "void"
js_kw_while: .asciz "while"
js_msg_bad_target: .asciz "alvo de atribuicao invalido"
js_msg_break_outside: .asciz "break/continue fora de ciclo"
js_msg_budget: .asciz "orcamento de instrucoes esgotado"
js_msg_comment: .asciz "comentario nao terminado"
js_msg_const: .asciz "atribuicao a constante"
js_msg_const_init: .asciz "const exige inicializador"
js_msg_cycle: .asciz "estrutura circular ou demasiado profunda"
js_msg_else: .asciz "else sem if"
js_msg_escape: .asciz "escape invalido em string"
js_msg_expected_brace: .asciz "esperado }"
js_msg_expected_bracket: .asciz "esperado ]"
js_msg_expected_colon: .asciz "esperado :"
js_msg_expected_paren: .asciz "esperado )"
js_msg_expected_semi: .asciz "esperado ;"
js_msg_expected_while: .asciz "esperado while apos do"
js_msg_expr: .asciz "expressao inesperada"
js_msg_func_name: .asciz "esperado nome da funcao"
js_msg_json: .asciz "JSON invalido"
js_msg_keys_null: .asciz "Object.keys de null/undefined"
js_msg_memory: .asciz "memoria do JavaScript esgotada (arena)"
js_msg_not_constructor: .asciz "arrow function nao e construtor"
js_msg_not_defined: .asciz "variavel nao definida"
js_msg_not_function: .asciz "valor nao e funcao"
js_msg_reduce_empty: .asciz "Reduce of empty array with no initial value"
js_msg_repeat: .asciz "Invalid count value"
js_msg_not_iterable: .asciz "valor nao iteravel em for-of"
js_msg_null_prop: .asciz "ler propriedade de null/undefined"
js_msg_null_prop_set: .asciz "escrever propriedade de null/undefined"
js_msg_number: .asciz "numero invalido"
js_msg_param: .asciz "esperado nome do parametro"
js_msg_prop_name: .asciz "esperado nome da propriedade"
js_msg_radix: .asciz "radix invalido em toString"
js_msg_src_big: .asciz "fonte JavaScript demasiado grande"
js_msg_stack: .asciz "pilha de chamadas esgotada"
js_msg_string_unterm: .asciz "string nao terminada"
js_msg_switch: .asciz "esperado case/default em switch"
js_msg_template_unterm: .asciz "template nao terminado"
js_msg_timeout_fn: .asciz "setTimeout exige uma funcao"
js_msg_too_big: .asciz "array demasiado grande"
js_msg_too_deep: .asciz "expressao demasiado profunda"
js_msg_too_many_args: .asciz "demasiados argumentos"
js_msg_too_many_params: .asciz "demasiados parametros"
js_msg_too_many_props: .asciz "demasiadas propriedades no objeto"
js_msg_too_many_timers: .asciz "demasiados timers pendentes"
js_msg_too_many_vars: .asciz "demasiadas variaveis no ambito"
js_msg_uncaught: .asciz "excecao nao apanhada"
js_msg_uri: .asciz "URI malformado"
js_msg_var_name: .asciz "esperado nome da variavel"
js_name_Array: .asciz "Array"
js_name_Boolean: .asciz "Boolean"
js_name_Date: .asciz "Date"
js_name_E: .asciz "E"
js_name_JSON: .asciz "JSON"
js_name_Math: .asciz "Math"
js_name_Number: .asciz "Number"
js_name_Object: .asciz "Object"
js_name_PI: .asciz "PI"
js_name_String: .asciz "String"
js_name_abs: .asciz "abs"
js_name_alert: .asciz "alert"
js_name_ceil: .asciz "ceil"
js_name_charAt: .asciz "charAt"
js_name_clearTimeout: .asciz "clearTimeout"
js_name_concat: .asciz "concat"
js_name_console: .asciz "console"
js_name_decodeURIComponent: .asciz "decodeURIComponent"
js_name_document: .asciz "document"
js_name_encodeURIComponent: .asciz "encodeURIComponent"
js_name_error: .asciz "error"
js_name_exp: .asciz "exp"
js_name_floor: .asciz "floor"
js_name_fromCharCode: .asciz "fromCharCode"
js_name_getElementById: .asciz "getElementById"
js_name_getTime: .asciz "getTime"
js_name_hasOwnProperty: .asciz "hasOwnProperty"
js_name_id: .asciz "id"
js_name_includes: .asciz "includes"
js_name_indexOf: .asciz "indexOf"
js_name_info: .asciz "info"
js_name_innerHTML: .asciz "innerHTML"
js_name_isArray: .asciz "isArray"
js_name_isFinite: .asciz "isFinite"
js_name_isNaN: .asciz "isNaN"
js_name_join: .asciz "join"
js_name_keys: .asciz "keys"
js_name_length: .asciz "length"
js_name_log: .asciz "log"
js_name_max: .asciz "max"
js_name_message: .asciz "message"
js_name_min: .asciz "min"
js_name_name: .asciz "name"
js_name_now: .asciz "now"
js_name_parse: .asciz "parse"
js_name_parseFloat: .asciz "parseFloat"
js_name_parseInt: .asciz "parseInt"
js_name_pop: .asciz "pop"
js_name_pow: .asciz "pow"
js_name_push: .asciz "push"
js_name_random: .asciz "random"
js_name_round: .asciz "round"
js_name_setTimeout: .asciz "setTimeout"
js_name_slice: .asciz "slice"
js_name_split: .asciz "split"
js_name_map: .asciz "map"
js_name_filter: .asciz "filter"
js_name_forEach: .asciz "forEach"
js_name_find: .asciz "find"
js_name_some: .asciz "some"
js_name_every: .asciz "every"
js_name_reduce: .asciz "reduce"
js_name_replace: .asciz "replace"
js_name_repeat: .asciz "repeat"
js_name_startsWith: .asciz "startsWith"
js_name_endsWith: .asciz "endsWith"
js_name_toFixed: .asciz "toFixed"
js_name_sign: .asciz "sign"
js_name_trunc: .asciz "trunc"
js_name_values: .asciz "values"
js_name_entries: .asciz "entries"
js_name_sqrt: .asciz "sqrt"
js_name_stringify: .asciz "stringify"
js_name_substring: .asciz "substring"
js_name_textContent: .asciz "textContent"
js_name_title: .asciz "title"
js_name_toLowerCase: .asciz "toLowerCase"
js_name_toString: .asciz "toString"
js_name_toUpperCase: .asciz "toUpperCase"
js_name_trim: .asciz "trim"
js_name_warn: .asciz "warn"
js_str_boolean: .asciz "boolean"
js_str_colon: .asciz ":"
js_str_colon_space: .asciz ": "
js_str_comma: .asciz ","
js_str_console_obj: .asciz "[object console]"
js_str_doc_obj: .asciz "[object HTMLDocument]"
js_str_elem_obj: .asciz "[object HTMLElement]"
js_str_empty: .asciz ""
js_str_empty_obj: .asciz "{}"
js_str_error: .asciz "Error"
js_str_false: .asciz "false"
js_str_func_obj: .asciz "function() { [PiOS] }"
js_str_function: .asciz "function"
js_str_inf: .asciz "Infinity"
js_str_lbrace: .asciz "{"
js_str_lbracket: .asciz "["
js_str_nan: .asciz "NaN"
js_str_newline: .asciz "\n"
js_str_null: .asciz "null"
js_str_number: .asciz "number"
js_str_obj_obj: .asciz "[object Object]"
js_str_object: .asciz "object"
js_str_range_error: .asciz "RangeError"
js_str_rbrace: .asciz "}"
js_str_rbracket: .asciz "]"
js_str_ref_error: .asciz "ReferenceError"
js_str_space: .asciz " "
js_str_string: .asciz "string"
js_str_syntax_error: .asciz "SyntaxError"
js_str_true: .asciz "true"
js_str_type_error: .asciz "TypeError"
js_str_undefined: .asciz "undefined"
js_str_zero_dot: .asciz "0."

.section .data,"aw",@progbits
.align 2
js_call_depth_max: .word 24

.section .bss,"aw",@nobits
.align 3
js_log_hook: .quad 0
js_dom_hook: .quad 0
js_src: .quad 0
js_pos: .quad 0
js_end: .quad 0
js_env: .quad 0
js_global_env: .quad 0
js_err_msg: .quad 0
js_budget: .quad 0
js_budget_total: .quad 0
js_ret_tag: .quad 0
js_ret_pay: .quad 0
js_last_tag: .quad 0
js_last_pay: .quad 0
js_this_tag: .quad 0
js_this_pay: .quad 0
js_now: .quad 0
js_rand_state: .quad 0
js_arena_pos: .quad 0
js_lv_name_ptr: .quad 0
js_lv_name_len: .quad 0
js_lv_obj_tag: .quad 0
js_lv_obj_pay: .quad 0
js_lv_key_tag: .quad 0
js_lv_key_pay: .quad 0
js_err: .word 0
js_err_pos: .word 0
js_flow: .word 0
js_skip: .word 0
js_depth: .word 0
js_call_depth: .word 0
js_str_depth: .word 0
js_json_depth: .word 0
js_running: .word 0
js_lv_kind: .word 0
js_out_len: .word 0
js_title_len: .word 0
js_elem_count: .word 0
js_timer_seq: .word 0
.align 3
js_err_buf: .space 160
js_title_buf: .space 256
js_dom_scratch: .space 8192
js_elem_table: .space JS_MAX_ELEMS*40
js_timers: .space JS_MAX_TIMERS*40
js_out_buf: .space JS_OUT_SIZE
.align 4
js_arena: .space JS_ARENA_SIZE

.section .text,"ax",@progbits

// Metodos com callback, string extra, toFixed, values/entries
// (continuam o frame de js_call_builtin/js_call_method)
// ============================================================
js_arr_callback:
    ARG     0
    cmp     x0, #JS_FUNC
    b.eq    1f
    cmp     x0, #JS_BUILTIN
    b.eq    1f
    adrp    x0, js_msg_not_function
    add     x0, x0, :lo12:js_msg_not_function
    bl      js_runtime
    b       .Lcb_undef
1:  sub     sp, sp, #128
    stp     x0, x1, [sp]            // fn
    str     xzr, [sp, #16]          // resultado (array) ou 0
    str     xzr, [sp, #24]          // indice
    cmp     w19, #JB_ARR_MAP
    b.eq    .Lac_new_result
    cmp     w19, #JB_ARR_FILTER
    b.ne    2f
.Lac_new_result:
    bl      js_arr_new
    cbz     x0, .Lac_undef
    str     x0, [sp, #16]
2:  cmp     w19, #JB_ARR_REDUCE
    b.ne    .Lac_loop
    cmp     w23, #2
    b.lt    21f
    ARG     1
    stp     x0, x1, [sp, #32]       // acumulador
    b       .Lac_loop
21: ldr     x2, [x21]
    cbz     x2, .Lac_reduce_empty
    ldr     x3, [x21, #16]
    ldp     x0, x1, [x3]
    stp     x0, x1, [sp, #32]
    mov     x2, #1
    str     x2, [sp, #24]
.Lac_loop:
    ldr     x2, [sp, #24]
    ldr     x3, [x21]
    cmp     x2, x3
    b.ge    .Lac_done
    bl      js_step
    BERR    .Lac_undef
    // args callback: (elem, indice, array) ou reduce (acc,elem,i,arr)
    ldr     x2, [sp, #24]
    ldr     x3, [x21, #16]
    add     x3, x3, x2, lsl #4
    ldp     x0, x1, [x3]            // elem
    cmp     w19, #JB_ARR_REDUCE
    b.eq    .Lac_args_reduce
    stp     x0, x1, [sp, #48]
    scvtf   d0, x2
    bl      js_num_val
    stp     x0, x1, [sp, #64]
    mov     x0, #JS_ARR
    mov     x1, x21
    stp     x0, x1, [sp, #80]
    mov     w5, #3
    b       .Lac_call
.Lac_args_reduce:
    stp     x0, x1, [sp, #64]
    ldp     x0, x1, [sp, #32]
    stp     x0, x1, [sp, #48]
    ldr     x2, [sp, #24]
    scvtf   d0, x2
    bl      js_num_val
    stp     x0, x1, [sp, #80]
    mov     w5, #4
.Lac_call:
    str     w5, [sp, #112]          // nargs callback
    ldp     x0, x1, [sp]
    mov     x2, #JS_UNDEF
    mov     x3, #0
    add     x4, sp, #48
    ldr     w5, [sp, #112]
    mov     w6, #0
    bl      js_call_value
    BERR    .Lac_undef
    BFLOW   .Lac_undef
    stp     x0, x1, [sp, #32]       // resultado/acumulador
    ldr     x2, [sp, #24]
    add     x2, x2, #1
    str     x2, [sp, #24]
    cmp     w19, #JB_ARR_MAP
    b.eq    .Lac_push_result
    cmp     w19, #JB_ARR_FILTER
    b.eq    .Lac_filter
    cmp     w19, #JB_ARR_FIND
    b.eq    .Lac_find
    cmp     w19, #JB_ARR_SOME
    b.eq    .Lac_some
    cmp     w19, #JB_ARR_EVERY
    b.eq    .Lac_every
    b       .Lac_loop                // forEach/reduce
.Lac_push_result:
    ldp     x1, x2, [sp, #32]
    ldr     x0, [sp, #16]
    bl      js_arr_push
    BERR    .Lac_undef
    b       .Lac_loop
.Lac_filter:
    ldp     x0, x1, [sp, #32]
    bl      js_truthy
    cbz     w0, .Lac_loop
    ldr     x2, [sp, #24]
    sub     x2, x2, #1
    ldr     x3, [x21, #16]
    add     x3, x3, x2, lsl #4
    ldp     x1, x2, [x3]
    ldr     x0, [sp, #16]
    bl      js_arr_push
    BERR    .Lac_undef
    b       .Lac_loop
.Lac_find:
    ldp     x0, x1, [sp, #32]
    bl      js_truthy
    cbz     w0, .Lac_loop
    ldr     x2, [sp, #24]
    sub     x2, x2, #1
    ldr     x3, [x21, #16]
    add     x3, x3, x2, lsl #4
    ldp     x0, x1, [x3]
    add     sp, sp, #128
    b       .Lcb_ret
.Lac_some:
    ldp     x0, x1, [sp, #32]
    bl      js_truthy
    cbz     w0, .Lac_loop
    add     sp, sp, #128
    mov     w0, #1
    b       .Lcb_bool
.Lac_every:
    ldp     x0, x1, [sp, #32]
    bl      js_truthy
    cbnz    w0, .Lac_loop
    add     sp, sp, #128
    mov     w0, #0
    b       .Lcb_bool
.Lac_done:
    cmp     w19, #JB_ARR_MAP
    b.eq    .Lac_ret_array
    cmp     w19, #JB_ARR_FILTER
    b.eq    .Lac_ret_array
    cmp     w19, #JB_ARR_REDUCE
    b.eq    .Lac_ret_acc
    cmp     w19, #JB_ARR_SOME
    b.eq    .Lac_ret_false
    cmp     w19, #JB_ARR_EVERY
    b.eq    .Lac_ret_true
    add     sp, sp, #128             // forEach/find sem achar
    b       .Lcb_undef
.Lac_ret_array:
    ldr     x1, [sp, #16]
    add     sp, sp, #128
    mov     x0, #JS_ARR
    b       .Lcb_ret
.Lac_ret_acc:
    ldp     x0, x1, [sp, #32]
    add     sp, sp, #128
    b       .Lcb_ret
.Lac_ret_false:
    add     sp, sp, #128
    mov     w0, #0
    b       .Lcb_bool
.Lac_ret_true:
    add     sp, sp, #128
    mov     w0, #1
    b       .Lcb_bool
.Lac_reduce_empty:
    adrp    x0, js_msg_reduce_empty
    add     x0, x0, :lo12:js_msg_reduce_empty
    bl      js_runtime
.Lac_undef:
    add     sp, sp, #128
    b       .Lcb_undef

// Object.values / Object.entries (frame de js_call_builtin)
.Lcb_values:
    mov     w24, #0
    b       .Lcb_values_entries
.Lcb_entries:
    mov     w24, #1
.Lcb_values_entries:
    ARG     0
    cmp     x0, #JS_NULL
    b.eq    .Lcb_keys_err
    cmp     x0, #JS_UNDEF
    b.eq    .Lcb_keys_err
    stp     x0, x1, [sp, #-16]!
    bl      js_for_in_keys
    ldp     x2, x3, [sp], #16
    cbz     x0, .Lcb_undef
    sub     sp, sp, #80
    stp     x2, x3, [sp]            // objeto
    str     x0, [sp, #16]           // chaves
    str     xzr, [sp, #24]          // i
    bl      js_arr_new
    cbz     x0, .Lve_undef
    str     x0, [sp, #32]           // resultado
.Lve_loop:
    ldr     x2, [sp, #24]
    ldr     x3, [sp, #16]
    ldr     x4, [x3]
    cmp     x2, x4
    b.ge    .Lve_done
    ldr     x4, [x3, #16]
    add     x4, x4, x2, lsl #4
    ldp     x0, x1, [x4]            // chave string
    stp     x0, x1, [sp, #40]
    ldp     x0, x1, [sp]
    ldp     x2, x3, [sp, #40]
    bl      js_get_index
    BERR    .Lve_undef
    cbz     w24, .Lve_push_value
    stp     x0, x1, [sp, #40]       // valor (reutiliza slot chave? nao)
    b       .Lve_entry
.Lve_push_value:
    mov     x2, x1
    mov     x1, x0
    ldr     x0, [sp, #32]
    bl      js_arr_push
    BERR    .Lve_undef
    b       .Lve_next
.Lve_entry:
    // chave perdida no slot; recomputar a partir das chaves
    ldr     x2, [sp, #24]
    ldr     x3, [sp, #16]
    ldr     x4, [x3, #16]
    add     x4, x4, x2, lsl #4
    ldp     x0, x1, [x4]
    stp     x0, x1, [sp, #56]
    bl      js_arr_new
    cbz     x0, .Lve_undef
    str     x0, [sp, #72]
    ldp     x1, x2, [sp, #56]
    ldr     x0, [sp, #72]
    bl      js_arr_push
    BERR    .Lve_undef
    ldp     x1, x2, [sp, #40]
    ldr     x0, [sp, #72]
    bl      js_arr_push
    BERR    .Lve_undef
    ldr     x0, [sp, #32]
    mov     x1, #JS_ARR
    ldr     x2, [sp, #72]
    bl      js_arr_push
    BERR    .Lve_undef
.Lve_next:
    ldr     x2, [sp, #24]
    add     x2, x2, #1
    str     x2, [sp, #24]
    b       .Lve_loop
.Lve_done:
    ldr     x1, [sp, #32]
    add     sp, sp, #80
    mov     x0, #JS_ARR
    b       .Lcb_ret
.Lve_undef:
    add     sp, sp, #80
    b       .Lcb_undef

// string replace/repeat/startsWith/endsWith + toFixed
js_str_extra:
    cmp     w19, #JB_STR_REPLACE
    b.eq    .Lse_replace
    cmp     w19, #JB_STR_REPEAT
    b.eq    .Lse_repeat
    cmp     w19, #JB_STR_STARTS
    b.eq    .Lse_starts
    cmp     w19, #JB_STR_ENDS
    b.eq    .Lse_ends
    cmp     w19, #JB_TOFIXED
    b.eq    .Lse_tofixed
    b       .Lcb_undef
.Lse_starts:
    ARG     0
    bl      js_to_string
    cbz     x0, .Lcb_undef
    str     x0, [sp, #-16]!
    ARG     1
    ldr     x2, [x21]
    mov     w3, #0
    bl      js_rel_index
    mov     x20, x0                 // posicao
    ldr     x3, [sp], #16
    ldr     x4, [x3]
    add     x5, x20, x4
    ldr     x6, [x21]
    cmp     x5, x6
    b.gt    .Lcb_false2
    add     x0, x21, #8
    add     x0, x0, x20
    mov     x1, x4
    add     x2, x3, #8
    mov     x3, x4
    bl      js_name_eq
    b       .Lcb_bool
.Lse_ends:
    ARG     0
    bl      js_to_string
    cbz     x0, .Lcb_undef
    mov     x3, x0
    ldr     x4, [x3]
    ldr     x6, [x21]
    cmp     x4, x6
    b.gt    .Lcb_false2
    sub     x20, x6, x4
    add     x0, x21, #8
    add     x0, x0, x20
    mov     x1, x4
    add     x2, x3, #8
    mov     x3, x4
    bl      js_name_eq
    b       .Lcb_bool
.Lse_repeat:
    NUMARG  0
    fcmp    d0, #0.0
    b.lt    .Lse_repeat_err
    fcvtzs  x20, d0
    mov     x2, #10000
    cmp     x20, x2
    b.le    1f
    mov     x20, #10000
1:  adrp    x0, js_str_empty
    add     x0, x0, :lo12:js_str_empty
    bl      js_str_from_cstr
    mov     x24, x0
    cbz     x24, .Lcb_undef
2:  cbz     x20, 3f
    bl      js_step
    BERR    .Lcb_undef
    mov     x0, x24
    mov     x1, x21
    bl      js_str_concat
    mov     x24, x0
    cbz     x24, .Lcb_undef
    sub     x20, x20, #1
    b       2b
3:  mov     x0, x24
    b       .Lcb_strptr
.Lse_repeat_err:
    adrp    x0, js_msg_repeat
    add     x0, x0, :lo12:js_msg_repeat
    bl      js_runtime
    b       .Lcb_undef
.Lse_replace:
    ARG     0
    bl      js_to_string
    cbz     x0, .Lcb_undef
    str     x0, [sp, #-16]!         // procura
    ARG     1
    bl      js_to_string
    ldr     x3, [sp], #16
    cbz     x0, .Lcb_undef
    sub     sp, sp, #48
    str     x3, [sp]                // procura strptr
    str     x0, [sp, #8]            // substituicao strptr
    str     xzr, [sp, #16]          // indice achado
    // procurar primeira ocorrencia
    ldr     x4, [x3]
    ldr     x5, [x21]
    mov     x20, #0
1:  add     x6, x20, x4
    cmp     x6, x5
    b.gt    .Lse_replace_none
    bl      js_step
    BERR    .Lse_replace_undef
    add     x0, x21, #8
    add     x0, x0, x20
    mov     x1, x4
    ldr     x3, [sp]
    add     x2, x3, #8
    mov     x3, x4
    str     x4, [sp, #24]
    str     x5, [sp, #32]
    bl      js_name_eq
    ldr     x4, [sp, #24]
    ldr     x5, [sp, #32]
    cbnz    w0, 2f
    add     x20, x20, #1
    b       1b
2:  str     x20, [sp, #16]
    // resultado = prefixo + substituicao expandida + sufixo
    add     x0, x21, #8
    mov     x1, x20
    bl      js_str_from
    cbz     x0, .Lse_replace_undef
    mov     x24, x0
    // expandir $& e $$ na substituicao
    ldr     x3, [sp, #8]
    ldr     x4, [x3]
    mov     x20, #0
21: cmp     x20, x4
    b.ge    25f
    add     x5, x3, #8
    ldrb    w6, [x5, x20]
    cmp     w6, #'$'
    b.ne    24f
    add     x7, x20, #1
    cmp     x7, x4
    b.ge    24f
    ldrb    w6, [x5, x7]
    cmp     w6, #'&'
    b.ne    22f
    mov     x0, x24
    ldr     x1, [sp]
    bl      js_str_concat
    mov     x24, x0
    cbz     x24, .Lse_replace_undef
    add     x20, x20, #2
    ldr     x3, [sp, #8]
    ldr     x4, [x3]
    b       21b
22: cmp     w6, #'$'
    b.ne    24f
    add     x20, x20, #1            // emite um $ abaixo
24: ldr     x3, [sp, #8]
    add     x0, x3, #8
    add     x0, x0, x20
    mov     x1, #1
    bl      js_str_from
    cbz     x0, .Lse_replace_undef
    mov     x1, x0
    mov     x0, x24
    bl      js_str_concat
    mov     x24, x0
    cbz     x24, .Lse_replace_undef
    add     x20, x20, #1
    ldr     x3, [sp, #8]
    ldr     x4, [x3]
    b       21b
25: ldr     x3, [sp]
    ldr     x4, [x3]
    ldr     x20, [sp, #16]
    add     x20, x20, x4
    add     x0, x21, #8
    add     x0, x0, x20
    ldr     x1, [x21]
    sub     x1, x1, x20
    bl      js_str_from
    cbz     x0, .Lse_replace_undef
    mov     x1, x0
    mov     x0, x24
    bl      js_str_concat
    add     sp, sp, #48
    b       .Lcb_strptr
.Lse_replace_none:
    add     sp, sp, #48
    mov     x0, x21
    b       .Lcb_strptr
.Lse_replace_undef:
    add     sp, sp, #48
    b       .Lcb_undef
.Lse_tofixed:
    NUMARG  0
    fcvtzs  w20, d0                 // digitos
    cmp     w20, #0
    b.ge    1f
    mov     w20, #0
1:  cmp     w20, #20
    b.le    2f
    mov     w20, #20
2:  fmov    d0, x21
    fcmp    d0, d0
    b.vs    .Lse_tofixed_str
    fabs    d1, d0
    movz    x16, #0
    movk    x16, #32752, lsl #48
    fmov    d2, x16
    fcmp    d1, d2
    b.eq    .Lse_tofixed_str
    sub     sp, sp, #160
    str     w20, [sp, #128]
    mov     w2, #0
    str     w2, [sp, #132]          // negativo
    fcmp    d0, #0.0
    b.ge    3f
    mov     w2, #1
    str     w2, [sp, #132]
    fabs    d0, d0
3:  mov     w0, w20
    str     d0, [sp, #136]
    bl      js_pow10
    ldr     d1, [sp, #136]
    fmul    d0, d1, d0
    movz    x16, #0
    movk    x16, #16352, lsl #48
    fmov    d1, x16
    fadd    d0, d0, d1
    frintm  d0, d0                  // inteiro escalado
    mov     x0, sp
    bl      js_num_format
    str     w0, [sp, #140]          // comprimento digitos
    // construir resultado em [sp+64..]
    add     x19, sp, #64
    mov     x20, #0                 // pos
    ldr     w2, [sp, #132]
    cbz     w2, 4f
    mov     w2, #'-'
    strb    w2, [x19, x20]
    add     x20, x20, #1
4:  ldr     w2, [sp, #128]          // digitos fracionarios
    ldr     w3, [sp, #140]          // total digitos
    sub     w4, w3, w2              // digitos inteiros
    cmp     w4, #0
    b.gt    5f
    mov     w5, #'0'
    strb    w5, [x19, x20]
    add     x20, x20, #1
    b       6f
5:  mov     x5, #0
51: cmp     x5, x4
    b.ge    6f
    ldrb    w6, [sp, x5]
    strb    w6, [x19, x20]
    add     x20, x20, #1
    add     x5, x5, #1
    b       51b
6:  ldr     w2, [sp, #128]
    cbz     w2, 9f
    mov     w5, #'.'
    strb    w5, [x19, x20]
    add     x20, x20, #1
    // zeros de preenchimento se total < digitos
    ldr     w3, [sp, #140]
    sub     w4, w2, w3
    cmp     w4, #0
    b.le    7f
61: cbz     w4, 7f
    mov     w5, #'0'
    strb    w5, [x19, x20]
    add     x20, x20, #1
    sub     w4, w4, #1
    b       61b
7:  // digitos fracionarios: ultimos w2 digitos do escalado
    ldr     w3, [sp, #140]
    sub     w4, w3, w2
    cmp     w4, #0
    b.ge    71f
    mov     w4, #0
71: mov     x5, x4
72: cmp     x5, x3
    b.ge    9f
    ldrb    w6, [sp, x5]
    strb    w6, [x19, x20]
    add     x20, x20, #1
    add     x5, x5, #1
    b       72b
9:  mov     x0, x19
    mov     x1, x20
    bl      js_str_from
    add     sp, sp, #160
    b       .Lcb_strptr
.Lse_tofixed_str:
    mov     x0, #JS_NUM
    mov     x1, x21
    bl      js_to_string
    b       .Lcb_strptr
