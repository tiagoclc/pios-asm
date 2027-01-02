#!/usr/bin/env python3
"""Teste Unicorn do parser CSS/cascata (web_css.S, v0.13).

Corre o assembly AArch64 real, sem html.S/boot.S (o modulo e
autonomo): seletores tag/.classe/#id/compostos/listas/
descendente/filho, especificidade+ordem, inline e !important,
propriedades (cor/fundo/font-size/weight/style/text-align/
display/margin/padding/width/height/border e extras),
heranca, inherit/initial, comentarios, regras @ saltadas,
recuperacao de erros, limites e estatisticas. display:flex/
grid tem de sair como codigo 90/91 (reconhecido, NAO
implementado), nunca fingido como layout.

Requer: clang, ld.lld, nm, unicorn.
Uso: python3 tools/test_web_css.py
Desenvolvido por tiagoclc.
"""
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
RAM = 0x1000000
SENTINEL = 0xDEAD0000
SCRATCH = BASE + 0x800000

for _p in (os.path.expanduser("~/.local/unicorn-pkg"),
           os.path.join(os.path.dirname(ROOT), ".pios-pylibs")):
    if os.path.isdir(_p) and _p not in sys.path:
        sys.path.insert(0, _p)

FIELDS = ["color", "background", "font_size", "font_weight",
          "font_style", "text_align", "display", "visibility",
          "margin_top", "margin_right", "margin_bottom",
          "margin_left", "padding_top", "padding_right",
          "padding_bottom", "padding_left", "width", "height",
          "min_width", "max_width", "border_width",
          "border_color", "border_style", "text_decoration",
          "line_height"]
BIT = {name: 1 << i for i, name in enumerate(FIELDS)}


def build(tmp):
    harness = f"""
.section .text,"ax",@progbits
.globl _start
_start:
    ret
.include "{ROOT}/web_css.S"
"""
    src = os.path.join(tmp, "h.S")
    obj = os.path.join(tmp, "h.o")
    elf = os.path.join(tmp, "h.elf")
    binf = os.path.join(tmp, "h.bin")
    open(src, "w").write(harness)
    subprocess.run(["clang", "--target=aarch64-none-elf",
                    "-c", src, "-o", obj], check=True)
    ld = os.path.join(tmp, "h.ld")
    open(ld, "w").write(
        "SECTIONS { . = 0x%x; .text : { *(.text) } "
        ".rodata : { *(.rodata) } .data : { *(.data) } "
        ".bss : { *(.bss) } }" % BASE)
    subprocess.run(["ld.lld", "-T", ld, obj, "-o", elf], check=True)
    subprocess.run(["ld.lld", "-T", ld, "--oformat=binary", obj,
                    "-o", binf], check=True)
    import shutil
    nm = shutil.which("llvm-nm") or shutil.which("nm")
    out = subprocess.run([nm, elf], capture_output=True, text=True)
    syms = {}
    for line in out.stdout.splitlines():
        p = line.split()
        if len(p) == 3:
            try:
                syms[p[2]] = int(p[0], 16)
            except ValueError:
                pass
    with open(binf, "rb") as f:
        return f.read(), syms


class Kernel:
    def __init__(self, code, syms):
        from unicorn import (Uc, UC_ARCH_ARM64,
                             UC_MODE_LITTLE_ENDIAN)
        from unicorn.arm64_const import (UC_ARM64_REG_SP,
                                         UC_ARM64_REG_LR)
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, RAM)
        self.uc.mem_write(BASE, code)
        self.syms = syms
        self.uc.reg_write(UC_ARM64_REG_SP, BASE + RAM - 0x10000)
        self._lr = UC_ARM64_REG_LR
        self.off = 0

    def alloc(self, data):
        addr = SCRATCH + self.off
        self.uc.mem_write(addr, data)
        self.off += (len(data) + 15) & ~15
        return addr

    def cstr(self, s):
        if s is None:
            return 0
        return self.alloc(s.encode() + b"\0")

    def call(self, name, *args):
        from unicorn import arm64_const
        for i, a in enumerate(args):
            reg = getattr(arm64_const, f"UC_ARM64_REG_X{i}")
            self.uc.reg_write(reg, a & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(self._lr, SENTINEL)
        self.uc.emu_start(self.syms[name], SENTINEL)
        from unicorn.arm64_const import UC_ARM64_REG_X0, UC_ARM64_REG_X1
        return (self.uc.reg_read(UC_ARM64_REG_X0),
                self.uc.reg_read(UC_ARM64_REG_X1))

    def reset(self):
        self.off = 0
        self.call("wcss_reset")

    def parse(self, css):
        return self.call("wcss_parse_stylesheet",
                         self.cstr(css), 0)[0]

    def stats(self):
        out = self.alloc(b"\0" * 24)
        self.call("wcss_stats", out)
        return struct.unpack("<6i", self.uc.mem_read(out, 24))

    def elem(self, tag=None, id_=None, cls=None, style=None):
        return struct.pack("<4Q", self.cstr(tag), self.cstr(id_),
                           self.cstr(cls), self.cstr(style))

    def compute(self, tag=None, id_=None, cls=None, style=None,
                ancestors=(), contw=800, conth=600, parentfont=16):
        e = self.alloc(self.elem(tag, id_, cls, style))
        anc = b"".join(self.elem(*a) if isinstance(a, tuple)
                       else self.elem(a) for a in ancestors)
        anc_addr = self.alloc(anc) if anc else 0
        out = self.alloc(b"\0" * 104)
        mask, _ = self.call("wcss_compute", e, anc_addr,
                            len(ancestors), out, contw, conth,
                            parentfont)
        return self.read_style(out), mask, out

    def read_style(self, out):
        words = struct.unpack("<26i", self.uc.mem_read(out, 104))
        d = {"mask": words[0] & 0xFFFFFFFF}
        for i, name in enumerate(FIELDS):
            d[name] = words[1 + i] & 0xFFFFFFFF \
                if name in ("color", "background", "border_color") \
                else words[1 + i]
        return d


CHECKS = 0


def check(cond, msg):
    global CHECKS
    CHECKS += 1
    if not cond:
        raise AssertionError(msg)


def eq(got, want, msg):
    check(got == want, f"{msg}: obtido {got!r}, esperado {want!r}")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
    for s in ("wcss_reset", "wcss_parse_stylesheet", "wcss_compute",
              "wcss_inherit", "wcss_style_init", "wcss_apply_inline",
              "wcss_parse_color", "wcss_parse_length", "wcss_stats",
              "wcss_rule_count"):
        check(s in syms, f"simbolo em falta: {s}")
    k = Kernel(code, syms)
    RED, BLUE, GREEN = 0xFFFF0000, 0xFF0000FF, 0xFF008000

    # --- especificidade e ordem ---
    k.reset()
    eq(k.parse("p{color:red} .x{color:blue} #i{color:green}"), 3,
       "3 regras")
    s, m, _ = k.compute("p", "i", "x")
    eq(s["color"], GREEN, "id vence classe e tag")
    s, _, _ = k.compute("p", None, "x")
    eq(s["color"], BLUE, "classe vence tag")
    s, _, _ = k.compute("p")
    eq(s["color"], RED, "tag")
    s, m, _ = k.compute("div")
    check(not m & BIT["color"], "div sem cor definida")

    k.reset()
    k.parse(".x{color:red} .x{color:blue}")
    eq(k.compute("p", None, "x")[0]["color"], BLUE,
       "empate: ultima vence")
    k.reset()
    k.parse("#i{color:green} .x{color:blue}")
    eq(k.compute("p", "i", "x")[0]["color"], GREEN,
       "especificidade vence ordem")

    # --- descendente e filho direto ---
    k.reset()
    k.parse("div p{color:red} p{color:blue} div > span{color:green}")
    eq(k.compute("p", ancestors=("body", "div"))[0]["color"], RED,
       "descendente casa")
    eq(k.compute("p", ancestors=("body",))[0]["color"], BLUE,
       "descendente sem ancestral nao casa")
    eq(k.compute("span", ancestors=("div",))[0]["color"], GREEN,
       "filho direto casa")
    s, m, _ = k.compute("span", ancestors=("div", "section"))
    check(not m & BIT["color"], "filho direto nao casa neto")
    k.reset()
    k.parse(".wrap p{color:red} body div p{font-weight:bold}")
    s, _, _ = k.compute("p", ancestors=[("body",), ("div", None, "wrap")])
    eq(s["color"], RED, "descendente com classe no ancestral")
    eq(s["font_weight"], 700, "cadeia de 3 compostos")

    # --- compostos, listas, universal, classes multiplas ---
    k.reset()
    k.parse("p.x, span.y{font-weight:bold} *{text-align:center}"
            " .a.b{color:red}")
    s, _, _ = k.compute("p", None, "x")
    eq((s["font_weight"], s["text_align"]), (700, 1), "lista+universal")
    s, m, _ = k.compute("div", None, "a")
    check(not m & BIT["color"], ".a.b exige as duas classes")
    eq(k.compute("div", None, "b a extra")[0]["color"], RED,
       ".a.b com as duas")
    s, m, _ = k.compute("div")
    check(m & BIT["text_align"] and not m & BIT["font_weight"],
          "universal casa, lista nao")

    # --- inline e !important ---
    k.reset()
    k.parse("#i{color:green}")
    eq(k.compute("p", "i", None, "color:red")[0]["color"], RED,
       "inline vence id")
    k.reset()
    k.parse("#i{color:green !important}")
    eq(k.compute("p", "i", None, "color:red")[0]["color"], GREEN,
       "!important da folha vence inline normal")
    eq(k.compute("p", "i", None,
                 "color:red !important")[0]["color"], RED,
       "inline !important vence tudo")

    # --- propriedades ---
    k.reset()
    k.parse(
        ".box{background-color:#abc; color:rgb(10,20,30);"
        " font-size:1.5em; font-style:italic; text-align:justify;"
        " display:inline-block; visibility:hidden;"
        " margin:10px 20px; padding:1px 2px 3px;"
        " width:50%; height:25%; max-width:600px;"
        " border:2px dashed #123456; line-height:1.5;"
        " text-decoration:underline line-through}")
    s, m, _ = k.compute("div", None, "box", contw=800, conth=200,
                        parentfont=20)
    eq(s["background"], 0xFFAABBCC, "#rgb expandido")
    eq(s["color"], 0xFF0A141E, "rgb()")
    eq(s["font_size"], 30, "1.5em de 20")
    eq(s["font_style"], 1, "italic")
    eq(s["text_align"], 3, "justify")
    eq(s["display"], 2, "inline-block")
    eq(s["visibility"], 1, "hidden")
    eq((s["margin_top"], s["margin_right"], s["margin_bottom"],
        s["margin_left"]), (10, 20, 10, 20), "margin 2 valores")
    eq((s["padding_top"], s["padding_right"], s["padding_bottom"],
        s["padding_left"]), (1, 2, 3, 2), "padding 3 valores")
    eq(s["width"], 400, "width 50% de 800")
    eq(s["height"], 50, "height 25% de 200")
    eq(s["max_width"], 600, "max-width")
    eq((s["border_width"], s["border_style"], s["border_color"]),
       (2, 2, 0xFF123456), "border atalho")
    eq(s["line_height"], 45, "line-height 1.5 x font 30")
    eq(s["text_decoration"], 3, "underline+line-through")

    k.reset()
    k.parse("div{margin:0 auto} div{margin-left:-5px}"
            " span{border:none} a{border-width:thick;"
            " border-style:solid; border-color:red}")
    s, _, _ = k.compute("div")
    eq((s["margin_top"], s["margin_right"], s["margin_left"]),
       (0, -3, -5), "margin auto e negativo a sobrepor")
    eq(k.compute("span")[0]["border_style"], 0, "border none")
    s, _, _ = k.compute("a")
    eq((s["border_width"], s["border_style"], s["border_color"]),
       (5, 1, RED), "border por partes")

    # peso/estilo a repor (normal apaga bold anterior)
    k.reset()
    k.parse("p{font-weight:bold; font-style:italic}"
            " p{font-weight:normal; font-style:normal}"
            " b{font-weight:600}")
    s, _, _ = k.compute("p")
    eq((s["font_weight"], s["font_style"]), (400, 0), "normal repoe")
    eq(k.compute("b")[0]["font_weight"], 600, "peso numerico")

    # display: flex/grid reconhecidos, nao implementados
    k.reset()
    k.parse(".f{display:flex} .g{display:grid} .n{display:none}")
    eq(k.compute("div", None, "f")[0]["display"], 90,
       "flex = 90 nao implementado")
    eq(k.compute("div", None, "g")[0]["display"], 91,
       "grid = 91 nao implementado")
    eq(k.compute("div", None, "n")[0]["display"], 3, "none")

    # comprimentos e font-size
    k.reset()
    k.parse(".a{width:12pt} .b{font-size:150%} .c{font-size:smaller}"
            " .d{font-size:larger} .e{font-size:large}"
            " .f{font-size:10px; padding-left:.5em} .g{width:1in}"
            " .h{height:50%}")
    eq(k.compute("div", None, "a")[0]["width"], 16, "12pt=16px")
    eq(k.compute("div", None, "b", parentfont=20)[0]["font_size"],
       30, "150% do pai")
    eq(k.compute("div", None, "c", parentfont=24)[0]["font_size"],
       20, "smaller")
    eq(k.compute("div", None, "d", parentfont=20)[0]["font_size"],
       24, "larger")
    eq(k.compute("div", None, "e")[0]["font_size"], 18, "large")
    eq(k.compute("div", None, "f")[0]["padding_left"], 5,
       "em contra font-size proprio")
    eq(k.compute("div", None, "g")[0]["width"], 96, "1in=96px")
    eq(k.compute("div", None, "h", conth=0)[0]["height"], -2,
       "height % sem altura do contentor = -2")

    # background atalho
    k.reset()
    k.parse(".a{background:#123456} .b{background:url(bg.png) red}"
            " .c{background:url(bg.png)}")
    eq(k.compute("div", None, "a")[0]["background"], 0xFF123456,
       "background cor")
    eq(k.compute("div", None, "b")[0]["background"], RED,
       "background url+cor extrai cor")
    s, m, _ = k.compute("div", None, "c")
    check(m & BIT["background"] and s["background"] == 0,
          "background so url = transparente definido")
    check(k.stats()[2] >= 2, "url conta como nao suportado")

    # font atalho
    k.reset()
    k.parse("p{font:italic bold 20px/1.5 Arial, sans-serif}")
    s, _, _ = k.compute("p")
    eq((s["font_style"], s["font_weight"], s["font_size"],
        s["line_height"]), (1, 700, 20, 30), "font atalho")

    # comentarios, @media/@import, pseudo, desconhecidas
    k.reset()
    k.parse("/* cabecalho */ p{color:red; float:left; x-foo:1}"
            " @media screen { p{color:blue} }"
            " p:hover{color:green}"
            " @import url(outra.css);"
            " span{color:navy}")
    eq(k.compute("p")[0]["color"], RED,
       "@media e :hover nao se aplicam")
    eq(k.compute("span")[0]["color"], 0xFF000080,
       "regra apos @import aplica")
    st = k.stats()
    eq(st[3], 2, "2 regras @ ignoradas")
    check(st[2] >= 3, f"nao suportados contados: {st}")

    # recuperacao de erros
    k.reset()
    k.parse("p{color:; font-weight:bold} div{color:blue")
    s, m, _ = k.compute("p")
    check(not m & BIT["color"] and s["font_weight"] == 700,
          "declaracao ma nao mata o bloco")
    eq(k.compute("div")[0]["color"], BLUE, "bloco sem fechar no EOF")

    # heranca
    k.reset()
    k.parse("body{color:red; font-size:20px; margin:9px;"
            " background:blue} p{color:blue} .x{color:inherit}"
            " .y{color:initial; font-weight:initial}")
    parent, _, parent_out = k.compute("body")
    child, m, child_out = k.compute("span", ancestors=("body",))
    check(not m & BIT["color"], "sem heranca antes de wcss_inherit")
    k.call("wcss_inherit", child_out, parent_out)
    child = k.read_style(child_out)
    eq((child["color"], child["font_size"]), (RED, 20), "herda")
    check(not child["mask"] & BIT["margin_top"]
          and not child["mask"] & BIT["background"],
          "margem/fundo nao herdam")
    s, m, out = k.compute("p", None, "x")
    check(not m & BIT["color"], "inherit limpa p/ herdar")
    k.call("wcss_inherit", out, parent_out)
    eq(k.read_style(out)["color"], RED, "inherit + wcss_inherit")
    s, m, _ = k.compute("p", None, "y")
    eq((s["color"], s["font_weight"]), (0xFF000000, 400), "initial")
    check(m & BIT["color"], "initial fica definido")

    # caixa: tag/propriedade/valor sem caixa, classe com caixa
    k.reset()
    k.parse("P{COLOR:RED} .X{color:blue}")
    eq(k.compute("p")[0]["color"], RED, "tag/prop/valor sem caixa")
    s, m, _ = k.compute("div", None, "x")
    check(not m & BIT["color"], "classe x nao casa .X")
    eq(k.compute("div", None, "X")[0]["color"], BLUE, "classe X casa")

    # varias folhas acumulam; reset limpa
    k.reset()
    k.parse("p{color:red}")
    k.parse("p{color:blue}")
    eq(k.compute("p")[0]["color"], BLUE, "segunda folha vence empate")
    eq(k.call("wcss_rule_count")[0], 2, "rule_count")
    k.reset()
    eq(k.call("wcss_rule_count")[0], 0, "reset limpa regras")
    check(k.compute("p")[1] == 0, "reset: nada definido")

    # limite de regras
    k.reset()
    eq(k.parse("p{color:red}" * 130), 128, "teto de 128 regras")
    eq(k.stats()[4], 2, "excesso contado como descartado")

    # apply_inline + utilitarios publicos
    k.reset()
    out = k.alloc(b"\0" * 104)
    k.call("wcss_style_init", out)
    k.call("wcss_apply_inline",
           k.cstr("color:red !important; color:blue; margin-top:7px"),
           out, 800, 16)
    s = k.read_style(out)
    eq((s["color"], s["margin_top"]), (RED, 7),
       "apply_inline respeita !important interno")
    eq(k.call("wcss_parse_color", k.cstr("#f00"))[0], RED, "#f00")
    eq(k.call("wcss_parse_color", k.cstr("transparent"))[0], 0,
       "transparent alfa 0")
    eq(k.call("wcss_parse_color", k.cstr("nao-e-cor"))[1], 0,
       "cor invalida")
    eq(k.call("wcss_parse_length", k.cstr("2em"), 800, 10)[0], 20,
       "2em de 10")
    eq(k.call("wcss_parse_length", k.cstr("50%"), 800, 16)[0], 400,
       "50% de 800")


    # extras: alfa, espacos, overrides, len explicito, vazios
    k.reset()
    k.parse(".a{color:#ff000080} .b{color:rgba(0,128,255,.5)}"
            " div  >  p {color:red} p .x{font-weight:bold}"
            " .c{width:100px} .c{width:auto}"
            " .d{display:none} .d{display:block}"
            " .e{padding:auto; margin:1px 2px 3px 4px}")
    eq(k.compute("div", None, "a")[0]["color"], 0x80FF0000,
       "#rrggbbaa guarda alfa")
    eq(k.compute("div", None, "b")[0]["color"], 0xFF0080FF,
       "rgba alfa ignorado (opaco)")
    eq(k.compute("p", ancestors=("div",))[0]["color"], RED,
       "div > p com espacos")
    eq(k.compute("span", None, "x", ancestors=("p",))[0]
       ["font_weight"], 700, "p .x descendente")
    eq(k.compute("div", None, "c")[0]["width"], -1,
       "width auto sobrepoe px")
    eq(k.compute("div", None, "d")[0]["display"], 0,
       "display block sobrepoe none")
    s, m, _ = k.compute("div", None, "e")
    check(not m & BIT["padding_top"], "padding auto invalido")
    eq((s["margin_top"], s["margin_right"], s["margin_bottom"],
        s["margin_left"]), (1, 2, 3, 4), "margin 4 valores")
    k.reset()
    css = "p{color:red} span{color:blue}"
    eq(k.call("wcss_parse_stylesheet", k.cstr(css), 12)[0], 1,
       "len explicito limita a folha")
    eq(k.parse(""), 0, "folha vazia")
    eq(k.call("wcss_parse_stylesheet", 0, 0)[0], 0, "folha NULL")
    s, m, _ = k.compute("p", style="color:blue ! important; x:1")
    eq(s["color"], BLUE, "! important com espaco")
    k.reset()
    s, m, _ = k.compute("p", style="")
    check(m == 0, "inline vazio")

    # fuzz deterministico: lixo nao pode crashar nem pendurar
    import random
    rng = random.Random(20270102)
    alphabet = "abcpx.#{}:;@mediahover,>+-/*!()0123456789% \n\t\"'"
    for _ in range(200):
        junk = "".join(rng.choice(alphabet)
                       for _ in range(rng.randrange(0, 300)))
        k.reset()
        k.parse(junk)
        k.compute("p", "i", "x y", junk[:80],
                  ancestors=("body", "div"))
    check(True, "fuzz 200 folhas de lixo sem crash")

    print(f"OK test_web_css: {CHECKS} verificacoes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
