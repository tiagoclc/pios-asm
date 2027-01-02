#!/usr/bin/env python3
"""Verifica o interpretador JavaScript (js.S) no Unicorn.

Compila js.S com um invólucro de teste (DOM falso via
js_dom_hook, captura de js_log_hook) e corre programas JS
reais e casos negativos/hostis: aritmética e precedências,
strings/templates, arrays/objetos, funções/closures/arrow,
ciclos, switch, try/catch, JSON, document.title/
getElementById/textContent/innerHTML, setTimeout com
js_tick, orçamento anti while(true), recursão profunda e
medição do high-water da pilha.

Uso: python3 tools/test_js.py
Requer: clang, ld.lld, unicorn.
Desenvolvido por tiagoclc
"""
import os
import shutil
import subprocess
import sys
import tempfile

from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
from unicorn.arm64_const import (UC_ARM64_REG_LR, UC_ARM64_REG_SP,
                                 UC_ARM64_REG_X0, UC_ARM64_REG_X1,
                                 UC_ARM64_REG_X2)

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
MEM = 8 * 1024 * 1024
SENTINEL = BASE + MEM - 0x1000
SRC_BUF = BASE + MEM - 0x40000
OUT_BUF = BASE + MEM - 0x30000
STACK_TOP = BASE + MEM - 0x50000
STACK_SIZE = 0x20000

WRAPPER = r"""
.section .text,"ax",@progbits
.globl js_test_set_hooks, js_test_dom_hook, js_test_log_hook
.globl js_test_log_count, js_test_log_buf
.globl js_test_title_buf, js_test_title_len
.globl js_test_text7_buf, js_test_html7_buf
.globl js_test_text9_buf, js_test_html9_buf
js_test_set_hooks:
    ldr x0, =js_log_hook
    ldr x1, =js_test_log_hook
    str x1, [x0]
    ldr x0, =js_dom_hook
    ldr x1, =js_test_dom_hook
    str x1, [x0]
    ret
js_test_clear_hooks:
    ldr x0, =js_log_hook
    str xzr, [x0]
    ldr x0, =js_dom_hook
    str xzr, [x0]
    ret
.globl js_test_clear_hooks
// log hook: x0=ptr x1=len
js_test_log_hook:
    ldr x2, =js_test_log_count
    ldr w3, [x2]
    add w3, w3, #1
    str w3, [x2]
    ldr x2, =js_test_log_buf
    mov x3, #0
1:  cmp x3, x1
    b.ge 2f
    cmp x3, #255
    b.ge 2f
    ldrb w4, [x0, x3]
    strb w4, [x2, x3]
    add x3, x3, #1
    b 1b
2:  strb wzr, [x2, x3]
    ret
// copia x0=src x1=len para x2=dst(max 255), guarda len em x3
js_test_copy:
    cmp x1, #255
    b.le 1f
    mov x1, #255
1:  mov x4, #0
2:  cmp x4, x1
    b.ge 3f
    ldrb w5, [x0, x4]
    strb w5, [x2, x4]
    add x4, x4, #1
    b 2b
3:  strb wzr, [x2, x4]
    str w1, [x3]
    mov w0, #0
    ret
// devolve buffer/len: w0=op(3/5) x1=handle -> x2=buf x3=lenptr
js_test_elem_buf:
    cmp x1, #7
    b.ne 1f
    cmp w0, #3
    b.ne 2f
    ldr x2, =js_test_text7_buf
    ldr x3, =js_test_text7_len
    ret
2:  ldr x2, =js_test_html7_buf
    ldr x3, =js_test_html7_len
    ret
1:  cmp x1, #9
    b.ne 3f
    cmp w0, #3
    b.ne 4f
    ldr x2, =js_test_text9_buf
    ldr x3, =js_test_text9_len
    ret
4:  ldr x2, =js_test_html9_buf
    ldr x3, =js_test_html9_len
    ret
3:  mov x2, #0
    mov x3, #0
    ret
// dom hook: w0=op (contrato em js.S)
js_test_dom_hook:
    stp x29, x30, [sp, #-16]!
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov w19, w0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    cmp w19, #0
    b.ne 1f
    // ler title: x1=out w2=cap
    ldr x0, =js_test_title_buf
    ldr x3, =js_test_title_len
    ldr w1, [x3]
    mov x2, x20
    mov x3, x21
    bl js_test_read
    b 9f
1:  cmp w19, #1
    b.ne 2f
    mov x0, x20
    mov x1, x21
    ldr x2, =js_test_title_buf
    ldr x3, =js_test_title_len
    bl js_test_copy
    b 9f
2:  cmp w19, #2
    b.ne 3f
    // getElementById: x1=id x2=len -> handle ou -1
    cmp x21, #6
    b.ne 21f
    ldr x2, =js_test_id_titulo
    mov x3, #0
22: cmp x3, #6
    b.ge 23f
    ldrb w4, [x20, x3]
    ldrb w5, [x2, x3]
    cmp w4, w5
    b.ne 29f
    add x3, x3, #1
    b 22b
23: mov w0, #7
    b 9f
21: cmp x21, #5
    b.ne 29f
    ldr x2, =js_test_id_caixa
    mov x3, #0
24: cmp x3, #5
    b.ge 25f
    ldrb w4, [x20, x3]
    ldrb w5, [x2, x3]
    cmp w4, w5
    b.ne 29f
    add x3, x3, #1
    b 24b
25: mov w0, #9
    b 9f
29: mov w0, #-1
    b 9f
3:  cmp w19, #3
    b.eq 4f
    cmp w19, #5
    b.ne 5f
4:  // ler texto/html: w1=handle x2=out w3=cap
    mov w0, w19
    mov x1, x20
    bl js_test_elem_buf
    cbz x2, 41f
    mov x0, x2
    ldr w1, [x3]
    mov x2, x21
    mov x3, x22
    bl js_test_read
    b 9f
41: mov w0, #-1
    b 9f
5:  // escrever: op 4/6 -> ler op 3/5
    sub w0, w19, #1
    mov x1, x20
    bl js_test_elem_buf
    cbz x2, 51f
    mov x0, x21
    mov x1, x22
    bl js_test_copy
    b 9f
51: mov w0, #-1
9:  ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
// js_test_read: x0=src w1=len x2=out x3=cap -> w0=len copiado
js_test_read:
    cmp x1, x3
    b.le 1f
    mov x1, x3
1:  mov x4, #0
2:  cmp x4, x1
    b.ge 3f
    ldrb w5, [x0, x4]
    strb w5, [x2, x4]
    add x4, x4, #1
    b 2b
3:  mov w0, w1
    ret
.section .rodata,"a",@progbits
js_test_id_titulo: .asciz "titulo"
js_test_id_caixa: .asciz "caixa"
.section .bss,"aw",@nobits
.align 3
js_test_log_count: .word 0
js_test_title_len: .word 0
js_test_text7_len: .word 0
js_test_html7_len: .word 0
js_test_text9_len: .word 0
js_test_html9_len: .word 0
js_test_log_buf: .space 256
js_test_title_buf: .space 256
js_test_text7_buf: .space 256
js_test_html7_buf: .space 256
js_test_text9_buf: .space 256
js_test_html9_buf: .space 256
"""

LINKER = """
SECTIONS {
  . = 0x100000;
  .text : { *(.text) }
  .rodata : { *(.rodata) }
  .data : { *(.data) }
  .bss : { *(.bss) *(COMMON) }
}
"""


def build(tmp):
    src = os.path.join(tmp, "js_test.S")
    with open(src, "w") as f:
        with open(os.path.join(ROOT, "js.S")) as g:
            f.write(g.read())
        f.write(WRAPPER)
    ld = os.path.join(tmp, "link.ld")
    with open(ld, "w") as f:
        f.write(LINKER)
    obj = os.path.join(tmp, "js_test.o")
    elf = os.path.join(tmp, "js_test.elf")
    subprocess.run(["clang", "--target=aarch64-none-elf",
                    "-c", src, "-o", obj], check=True)
    subprocess.run(["ld.lld", "-T", ld, obj, "-o", elf], check=True)
    nm = shutil.which("llvm-nm") or shutil.which("nm")
    out = subprocess.run([nm, elf], capture_output=True, text=True)
    syms = {}
    for line in out.stdout.splitlines():
        parts = line.split()
        if len(parts) == 3:
            syms[parts[2]] = int(parts[0], 16)
    binp = os.path.join(tmp, "js_test.bin")
    subprocess.run(["ld.lld", "--oformat=binary", "-T", ld, obj,
                    "-o", binp], check=True)
    with open(binp, "rb") as f:
        return f.read(), syms


class JS:
    def __init__(self, code, syms):
        self.syms = syms
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, code)
        self.uc.reg_write(UC_ARM64_REG_SP, STACK_TOP)

    def call(self, name, a0=0, a1=0, a2=0, count=200_000_000):
        self.uc.reg_write(UC_ARM64_REG_X0, a0 & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(UC_ARM64_REG_X1, a1 & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(UC_ARM64_REG_X2, a2 & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(UC_ARM64_REG_SP, STACK_TOP)
        self.uc.reg_write(UC_ARM64_REG_LR, SENTINEL)
        self.uc.emu_start(self.syms[name], SENTINEL, count=count)
        return self.uc.reg_read(UC_ARM64_REG_X0)

    def read_str(self, addr, length=None):
        if length is None:
            data = self.uc.mem_read(addr, 512)
            end = data.find(b"\0")
            return bytes(data[:end]).decode("utf-8", "replace")
        return bytes(self.uc.mem_read(addr, length)).decode(
            "utf-8", "replace")

    def run(self, source, budget=0):
        data = source.encode()
        self.uc.mem_write(SRC_BUF, data + b"\0")
        return self.call("js_run", SRC_BUF, len(data), budget)

    def output(self):
        n = self.call("js_output_len")
        buf = self.call("js_output")
        return self.read_str(buf, n)

    def error(self):
        msg = self.call("js_error_msg")
        pos = self.call("js_error_pos")
        return self.read_str(msg), pos

    def last(self):
        n = self.call("js_last_value_string", OUT_BUF, 512)
        return self.read_str(OUT_BUF, n)

    def reset(self):
        self.call("js_reset")


FAIL = []
PASS = [0]


def check(name, cond, detail=""):
    if cond:
        PASS[0] += 1
    else:
        FAIL.append(f"{name}: {detail}")
        print(f"FALHA {name}: {detail}")


def expect(js, name, source, output=None, code=0, budget=0):
    js.reset()
    rc = js.run(source, budget)
    out = js.output()
    ok = rc == code and (output is None or out == output)
    detail = f"rc={rc} (esperado {code}) saida={out!r}"
    if output is not None:
        detail += f" esperado={output!r}"
    if rc != 0:
        detail += f" erro={js.error()}"
    check(name, ok, detail)


def main():
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
    js = JS(code, syms)

    # --- aritmetica, operadores, precedencias ---
    expect(js, "aritmetica",
           "console.log(1+2*3, (1+2)*3, 10%3, 2**10, 7/2, -5+3);",
           "7 9 1 1024 3.5 -2\n")
    expect(js, "comparacoes",
           "console.log(1<2, 2<=2, 3>4, 'a'<'b', 1=='1', 1==='1',"
           " null==undefined, null===undefined, NaN==NaN);",
           "true true false true true false true false false\n")
    expect(js, "logicos",
           "console.log(true&&'x', false||'y', null??'z', 0??'z',"
           " !true, 1>2?'a':'b');",
           "x y z 0 false b\n")
    expect(js, "bitwise",
           "console.log(5&3, 5|3, 5^3, 1<<4, -8>>2, -1>>>28, ~0);",
           "1 7 6 16 -2 15 -1\n")
    expect(js, "atribuicoes",
           "let a=10; a+=5; a*=2; a-=3; a/=3; a%=6; let b=1;"
           " console.log(a, b++, b, ++b);",
           "3 1 2 3\n")
    expect(js, "typeof",
           "console.log(typeof 1, typeof 's', typeof true,"
           " typeof null, typeof undefined, typeof naoExiste,"
           " typeof console.log, typeof []);",
           "number string boolean object undefined undefined"
           " function object\n")
    expect(js, "numeros-formatos",
           "console.log(0.1+0.2, 1/3, 1000000, 1e21, 0.000001,"
           " 0.0000001, 0xff, 0b101, 1.5e3);",
           "0.3 0.333333333333333 1000000 1e+21 0.000001"
           " 1e-7 255 5 1500\n")

    # --- strings ---
    expect(js, "strings",
           "let s='Ola'; console.log(s+' '+'mundo', s.length,"
           " s[1], s.charAt(2), s.toUpperCase(), 'ABC'.toLowerCase(),"
           " '  x  '.trim(), 'abcabc'.indexOf('bc'),"
           " 'abc'.includes('b'), 'abcdef'.slice(1,4),"
           " 'a,b,c'.split(',').join('-'));",
           "Ola mundo 3 l a OLA abc x 1 true bcd a-b-c\n")
    expect(js, "template",
           "let nome='Pag&Lev'; let preco=0.7;"
           " console.log(`Loja ${nome}: cafe ${preco} euros,"
           " dobro ${preco*2}`);",
           "Loja Pag&Lev: cafe 0.7 euros, dobro 1.4\n")
    expect(js, "escapes",
           r"console.log('a\nb\t\"c\"', 'A', 'é');",
           'a\nb\t"c" A é\n')
    expect(js, "conversoes",
           "console.log(String(42), Number('3.5'), Number(''),"
           " Boolean(0), Boolean('x'), parseInt('42px'),"
           " parseInt('ff',16), parseFloat('2.5kg'),"
           " isNaN('abc'), isFinite(1/0), '5'+1, '5'-1);",
           "42 3.5 0 false true 42 255 2.5 true false 51 4\n")

    # --- variaveis, funcoes, closures ---
    expect(js, "fibonacci",
           "function fib(n){ return n<2 ? n : fib(n-1)+fib(n-2); }"
           " console.log(fib(15));",
           "610\n")
    expect(js, "closure",
           "function contador(){ let n=0;"
           " return function(){ n++; return n; }; }"
           " let c=contador(); c(); c(); console.log(c());",
           "3\n")
    expect(js, "arrow",
           "const dobro = x => x*2;"
           " const soma = (a,b) => { return a+b; };"
           " console.log(dobro(21), soma(1,2));",
           "42 3\n")
    expect(js, "recursao-20",
           "function f(n){ return n===0?0:f(n-1)+1; }"
           " console.log(f(20));",
           "20\n")
    expect(js, "construtor-this",
           "function Ponto(x,y){ this.x=x; this.y=y; }"
           " let p=new Ponto(3,4);"
           " console.log(p.x+p.y, p instanceof Object);",
           None, code=1)  # instanceof nao suportado: erro honesto
    expect(js, "construtor-this2",
           "function Ponto(x,y){ this.x=x; this.y=y;"
           " this.soma=function(){ return this.x+this.y; }; }"
           " let p=new Ponto(3,4); console.log(p.soma());",
           "7\n")
    expect(js, "metodo-this",
           "let conta={saldo:100, depositar:function(v){"
           " this.saldo+=v; return this.saldo; }};"
           " console.log(conta.depositar(50));",
           "150\n")

    # --- arrays e objetos ---
    expect(js, "arrays",
           "let a=[3,1,2]; a.push(4); console.log(a.length,"
           " a.join(','), a.pop(), a.indexOf(1), a.includes(2),"
           " a.slice(1).join('-'), a.concat([9]).length);",
           "4 3,1,2,4 4 1 true 1-2 4\n")
    expect(js, "ordenar-bolha",
           "let a=[5,2,8,1,9,3];"
           " for(let i=0;i<a.length;i++)"
           "  for(let j=0;j<a.length-1;j++)"
           "   if(a[j]>a[j+1]){ let t=a[j]; a[j]=a[j+1]; a[j+1]=t; }"
           " console.log(a.join(' '));",
           "1 2 3 5 8 9\n")
    expect(js, "objetos",
           "let o={nome:'loja', preco:0.7, aberto:true};"
           " o.preco=0.8; o['extra']=1;"
           " console.log(o.nome, o.preco, o.extra,"
           " o.hasOwnProperty('nome'), o.falta);",
           "loja 0.8 1 true undefined\n")
    expect(js, "for-of-in",
           "let s=0; for(let v of [1,2,3]) s+=v;"
           " let chaves=''; let o={a:1,b:2};"
           " for(let k in o) chaves+=k;"
           " console.log(s, chaves);",
           "6 ab\n")
    expect(js, "json",
           "let o={a:1,b:[2,3],c:'x'};"
           " let t=JSON.stringify(o);"
           " let p=JSON.parse(t);"
           " console.log(t, p.b[1], p.c);",
           '{"a":1,"b":[2,3],"c":"x"} 3 x\n')
    expect(js, "math",
           "console.log(Math.floor(3.7), Math.ceil(3.2),"
           " Math.round(3.5), Math.abs(-4), Math.max(1,9,3),"
           " Math.min(1,9,3), Math.sqrt(144), Math.pow(2,8),"
           " Math.PI>3.14);",
           "3 4 4 4 9 1 12 256 true\n")

    # --- controlo de fluxo ---
    expect(js, "ciclos",
           "let s=''; let i=0;"
           " while(i<3){ s+=i; i++; }"
           " do { s+='d'; } while(false);"
           " for(let j=0;j<5;j++){ if(j===2) continue;"
           "  if(j===4) break; s+=j; }"
           " console.log(s);",
           "012d013\n")
    expect(js, "switch",
           "function dia(n){ switch(n){ case 1: return 'seg';"
           " case 2: case 3: return 'ter/qua';"
           " default: return 'outro'; } }"
           " let s=''; switch(2){ case 2: s+='a';"
           " case 3: s+='b'; break; default: s+='c'; }"
           " console.log(dia(1), dia(3), dia(9), s);",
           "seg ter/qua outro ab\n")
    expect(js, "try-catch",
           "let s='';"
           " try { throw new Error('falha'); }"
           " catch(e) { s+=e.name+':'+e.message; }"
           " finally { s+='!'; }"
           " try { naoExiste(); } catch(e) { s+='|'+e.name; }"
           " console.log(s);",
           "Error:falha!|Error\n")
    expect(js, "try-return-finally",
           "let s=''; function f(){ try { return 1; }"
           " finally { s+='f'; } }"
           " console.log(f(), s);",
           "1 f\n")
    expect(js, "if-else",
           "function sinal(n){ if(n>0) return '+';"
           " else if(n<0) return '-'; else return '0'; }"
           " console.log(sinal(5), sinal(-5), sinal(0));",
           "+ - 0\n")

    # --- DOM sem gancho (tabela interna) ---
    js.call("js_test_clear_hooks")
    expect(js, "dom-fallback",
           "document.title='Pag&Lev';"
           " let el=document.getElementById('titulo');"
           " el.textContent='Cafe 0.70';"
           " el.innerHTML='<b>cafe</b>';"
           " console.log(document.title, el.id,"
           " el.textContent, el.innerHTML);",
           "Pag&Lev titulo Cafe 0.70 <b>cafe</b>\n")

    # --- DOM com gancho do hospedeiro ---
    js.reset()
    js.call("js_test_set_hooks")
    # estado inicial do DOM falso
    js.uc.mem_write(syms["js_test_title_buf"], b"Original\0")
    js.uc.mem_write(syms["js_test_title_len"], (8).to_bytes(4, "little"))
    js.uc.mem_write(syms["js_test_text7_buf"], b"velho\0")
    js.uc.mem_write(syms["js_test_text7_len"], (5).to_bytes(4, "little"))
    js.uc.mem_write(syms["js_test_log_count"], (0).to_bytes(4, "little"))
    rc = js.run(
        "console.log('antes:', document.title);"
        "document.title='Novo titulo';"
        "let el=document.getElementById('titulo');"
        "console.log('texto:', el.textContent);"
        "el.textContent='Cafe a 0,70';"
        "let cx=document.getElementById('caixa');"
        "cx.innerHTML='<p>ola</p>';"
        "let falta=document.getElementById('nao-existe');"
        "console.log('falta:', falta);")
    out = js.output()
    check("dom-gancho", rc == 0 and out ==
          "antes: Original\ntexto: velho\nfalta: null\n",
          f"rc={rc} saida={out!r} erro={js.error()}")
    title = js.read_str(syms["js_test_title_buf"])
    text7 = js.read_str(syms["js_test_text7_buf"])
    html9 = js.read_str(syms["js_test_html9_buf"])
    check("dom-gancho-escrita",
          title == "Novo titulo" and text7 == "Cafe a 0,70"
          and html9 == "<p>ola</p>",
          f"title={title!r} text7={text7!r} html9={html9!r}")
    nlog = int.from_bytes(
        js.uc.mem_read(syms["js_test_log_count"], 4), "little")
    lastlog = js.read_str(syms["js_test_log_buf"])
    check("log-hook", nlog == 3 and lastlog == "falta: null",
          f"nlog={nlog} ultimo={lastlog!r}")
    js.call("js_test_clear_hooks")

    # --- setTimeout / js_tick ---
    js.reset()
    rc = js.run(
        "let ordem='';"
        "setTimeout(function(){ ordem+='c';"
        " console.log('timers:', ordem); }, 300);"
        "setTimeout(function(){ ordem+='a'; }, 100);"
        "let id=setTimeout(function(){ ordem+='X'; }, 200);"
        "setTimeout(function(){ ordem+='b'; }, 200);"
        "clearTimeout(id);"
        "console.log('agendados');")
    check("timers-agendar", rc == 0 and js.output() == "agendados\n",
          f"rc={rc} saida={js.output()!r}")
    check("timers-pendentes", js.call("js_timers_pending") == 3,
          f"{js.call('js_timers_pending')}")
    check("timers-proximo", js.call("js_next_timer_ms") == 100,
          f"{js.call('js_next_timer_ms')}")
    n = js.call("js_tick", 150)
    check("timers-tick150", n == 1 and js.output() == "agendados\n",
          f"n={n} saida={js.output()!r}")
    n = js.call("js_tick", 300)
    check("timers-tick300",
          n == 2 and js.output() == "agendados\ntimers: abc\n",
          f"n={n} saida={js.output()!r}")
    # timers que agendam timers + run_timers
    js.reset()
    rc = js.run(
        "let n=0; function passo(){ n++;"
        " if(n<3) setTimeout(passo, 10);"
        " else console.log('passos', n); }"
        " setTimeout(passo, 10);")
    n = js.call("js_run_timers")
    check("timers-cadeia",
          rc == 0 and n == 3 and js.output() == "passos 3\n",
          f"rc={rc} n={n} saida={js.output()!r}")

    # --- persistencia entre js_run ---
    js.reset()
    rc1 = js.run("var total=40; function soma2(x){return x+2;}")
    rc2 = js.run("console.log(soma2(total));")
    check("persistencia", rc1 == 0 and rc2 == 0
          and js.output() == "42\n",
          f"rc={rc1},{rc2} saida={js.output()!r}")

    # --- ultimo valor ---
    js.reset()
    js.run("let a=6; a*7;")
    check("ultimo-valor", js.last() == "42", js.last())

    # --- negativos ---
    expect(js, "erro-sintaxe", "let x = ;", code=1)
    expect(js, "erro-nao-definida", "console.log(zzz);", code=2)
    expect(js, "erro-const", "const x=1; x=2;", code=2)
    expect(js, "erro-chamar-numero", "let x=5; x();", code=2)
    expect(js, "erro-null-prop", "let x=null; console.log(x.y);",
           code=2)
    expect(js, "erro-break-fora", "break;", code=2)
    expect(js, "erro-throw", "throw 'boom';", code=2)
    expect(js, "erro-string-aberta", "let s='abc;", code=1)
    expect(js, "json-invalido-apanhado",
           "try { JSON.parse('{oops}'); console.log('nao'); }"
           " catch(e) { console.log('apanhado'); }",
           "apanhado\n")
    expect(js, "regex-nao-suportado", "let r=/abc/;", code=1)

    # --- hostil: nao pode travar ---
    expect(js, "hostil-while-true", "while(true){}",
           code=3, budget=100000)
    expect(js, "hostil-for-infinito",
           "for(let i=0;;i++){ let x=i*i; }",
           code=3, budget=100000)
    expect(js, "hostil-recursao",
           "function f(){ return f(); } f();", code=2)
    expect(js, "hostil-string-bomba",
           "let s='x'; while(true){ s+=s; }",
           code=4, budget=1000000)
    js.reset()
    rc = js.run("let a=[]; while(true){ a.push(1); }", 200000)
    check("hostil-array-bomba", rc in (3, 4), f"rc={rc}")
    expect(js, "hostil-aninhamento",
           "let x=" + "(" * 500 + "1" + ")" * 500 + ";", code=1)
    expect(js, "hostil-timer-loop",
           "function f(){ setTimeout(f, 0); } setTimeout(f, 0);",
           code=0)
    n = js.call("js_run_timers")
    check("hostil-timer-teto", n == 256, f"n={n}")

    # --- regressoes: break dentro de if, callbacks, virgula ---
    expect(js, "break-em-if",
           "let s=''; for(let j=0;j<5;j++){ if(j===3) break; s+=j; }"
           " let t=0; while(true){ t++; if(t>2) break; }"
           " console.log(s, t);",
           "012 3\n")
    expect(js, "array-callbacks",
           "console.log([1,2,3,4].map(x=>x*2).filter(x=>x>4).join('-'),"
           " [1,2,3].reduce((a,b)=>a+b),"
           " [5,12].find(x=>x>10), [1,2].some(x=>x>1),"
           " [1,2].every(x=>x>0));",
           "6-8 6 12 true true\n")
    expect(js, "virgula-e-for-multiplo",
           "let a=0,b=0; for(let i=0,j=10;i<3;i++,j--){a+=i;b+=j;}"
           " console.log(a, b, (1,2,3));",
           "3 27 3\n")
    expect(js, "string-extra",
           "console.log('cafe cafe'.replace('cafe','cha'), 'ab'.repeat(3),"
           " 'paglev'.startsWith('pag'), 'paglev'.endsWith('lev'),"
           " 'a,b,c'.split(',',2).join('|'));",
           "cha cafe ababab true true a|b\n")
    expect(js, "tofixed-e-object",
           "console.log((0.7).toFixed(2), (123.456).toFixed(1),"
           " Object.values({a:1,b:2}).join(','),"
           " Object.entries({a:1}).join('|'));",
           "0.70 123.5 1,2 a,1\n")
    expect(js, "muitas-variaveis",
           "function f(a,b,c,d,e,g,h,i){ let x1=a+b,x2=c+d,x3=e+g,"
           " x4=h+i,x5=x1+x2,x6=x3+x4,x7=x5+x6,x8=x7+1,x9=x8+1,"
           " x10=x9+1; return x10; } console.log(f(1,2,3,4,5,6,7,8));",
           "39\n")

    # --- high-water da pilha com recursao no limite ---
    js.reset()
    pattern = b"\xA5" * STACK_SIZE
    js.uc.mem_write(STACK_TOP - STACK_SIZE, pattern)
    rc = js.run("function f(n){ return n===0?0:f(n-1)+1; }"
                "console.log(f(23));")
    data = bytes(js.uc.mem_read(STACK_TOP - STACK_SIZE, STACK_SIZE))
    used = STACK_SIZE - next(
        (i for i, b in enumerate(data) if b != 0xA5), STACK_SIZE)
    check("pilha-recursao-23", rc == 0 and js.output() == "23\n",
          f"rc={rc} saida={js.output()!r}")
    print(f"pilha: high-water com profundidade 24 = {used} bytes"
          f" (tarefa=16384)")

    print(f"\n{PASS[0]} verificacoes OK, {len(FAIL)} falhas")
    if FAIL:
        for f in FAIL:
            print(" -", f)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
