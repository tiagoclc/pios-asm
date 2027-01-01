#!/usr/bin/env python3
"""Verifica a Calculadora de fabrica (.pia em assembly).

Compila factory-apps/calculadora.S com um invólucro de
teste no Unicorn e alimenta sequencias de teclas,
incluindo a percentagem normal de calculadora:
200+10%=220, 200-10%=180, 50%=0,5, 200x10%=20.
O valor e lido da mantissa/expoente decimal do app e
formatado pela propria calc_fmt_valor.

Uso: python3 tools/test_calculadora.py
Requer: clang, ld.lld, unicorn.
Desenvolvido por tiagoclc
"""
import os
import shutil
import struct
import subprocess
import sys
import tempfile

from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
from unicorn.arm64_const import UC_ARM64_REG_LR, UC_ARM64_REG_SP, UC_ARM64_REG_X0

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
MEM = 4 * 1024 * 1024
SENTINEL = BASE + MEM - 0x1000

WRAPPER = r"""
.section .text,"ax",@progbits
.globl calc_test_seq, calc_test_fmt, calc_test_buf
// calc_test_seq: x0=str de teclas (ASCII, sem NUL final
// incluido); alimenta calc_entrada_tecla uma a uma.
calc_test_seq:
    stp x19, x30, [sp, #-16]!
    mov x19, x0
1:  ldrb w0, [x19], #1
    cbz w0, 9f
    bl calc_entrada_tecla
    b 1b
9:  ldp x19, x30, [sp], #16
    ret
// calc_test_fmt: formata o valor visivel (entrada se a
// digitar, senao acumulador) em calc_test_buf.
calc_test_fmt:
    stp x29, x30, [sp, #-16]!
    adr x0, calc_digitando
    ldr w0, [x0]
    cbz w0, 1f
    adr x0, calc_entrada
    ldr x0, [x0]
    adr x1, calc_entrada_exp
    ldr w1, [x1]
    b 2f
1:  adr x0, calc_acum
    ldr x0, [x0]
    adr x1, calc_acum_exp
    ldr w1, [x1]
2:  adr x2, calc_test_buf
    bl calc_fmt_valor
    ldp x29, x30, [sp], #16
    ret
.section .bss,"aw",@nobits
calc_test_buf: .space 64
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
    src = os.path.join(tmp, "calc_test.S")
    with open(src, "w") as f:
        with open(os.path.join(ROOT, "factory-apps/calculadora.S")) as g:
            f.write(g.read())
        f.write(WRAPPER)
    ld = os.path.join(tmp, "link.ld")
    with open(ld, "w") as f:
        f.write(LINKER)
    obj = os.path.join(tmp, "calc_test.o")
    elf = os.path.join(tmp, "calc_test.elf")
    subprocess.run(["clang", "--target=aarch64-none-elf",
                    "-I", os.path.join(ROOT, "factory-apps"),
                    "-c", src, "-o", obj], check=True)
    subprocess.run(["ld.lld", "-T", ld, obj, "-o", elf], check=True)
    nm = shutil.which("llvm-nm") or shutil.which("nm")
    out = subprocess.run([nm, elf], capture_output=True, text=True)
    syms = {}
    for line in out.stdout.splitlines():
        parts = line.split()
        if len(parts) == 3:
            syms[parts[2]] = int(parts[0], 16)
    binp = os.path.join(tmp, "calc_test.bin")
    subprocess.run(["ld.lld", "--oformat=binary", "-T", ld, obj,
                    "-o", binp], check=True)
    with open(binp, "rb") as f:
        return f.read(), syms


class Calc:
    def __init__(self, code, syms):
        self.syms = syms
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, code)
        self.uc.reg_write(UC_ARM64_REG_SP, BASE + MEM - 0x10000)

    def call(self, name, arg=0):
        self.uc.reg_write(UC_ARM64_REG_X0, arg)
        self.uc.reg_write(UC_ARM64_REG_LR, SENTINEL)
        self.uc.emu_start(self.syms[name], SENTINEL, count=200000)
        return self.uc.reg_read(UC_ARM64_REG_X0)

    def teclas(self, seq):
        addr = BASE + MEM - 0x8000
        self.uc.mem_write(addr, seq.encode() + b"\0")
        self.call("calc_test_seq", addr)

    def visor(self):
        self.call("calc_test_fmt")
        buf = self.uc.mem_read(self.syms["calc_test_buf"], 64)
        return bytes(buf).split(b"\0")[0].decode("latin-1")

    def caso(self, seq, esperado):
        self.teclas("C" + seq)
        obtido = self.visor()
        estado = "ok" if obtido == esperado else "FALHOU"
        print(f"  {seq!r:18} -> {obtido!r:12} esperado {esperado!r} {estado}")
        return obtido == esperado


def main():
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
    calc = Calc(code, syms)
    casos = [
        ("200+10%=", "220"),     # percentagem sobre a base
        ("200-10%=", "180"),
        ("50%=", "0,5"),         # percentagem sozinha
        ("50%", "0,5"),
        ("200*10%=", "20"),      # multiplicacao: direta
        ("200/10%=", "2000"),    # divisao: direta
        ("199+10%=", "218,9"),   # decimal exato
        ("7/2=", "3"),           # divisao inteira c/ resto
        ("2+3*4=", "20"),        # encadeamento esquerda-direita
        ("1,5+1,5=", "3"),       # ponto decimal (virgula)
        ("10%+5=", "5,1"),
        ("200+10%B=", "202"),    # apagar: entrada 20 -> 2
    ]
    ok = all([calc.caso(seq, esp) for seq, esp in casos])
    # resto da divisao inteira continua registado
    calc.teclas("C7/2=")
    resto = struct.unpack("<q", calc.uc.mem_read(
        calc.syms["calc_resto"], 8))[0]
    tem = struct.unpack("<i", calc.uc.mem_read(
        calc.syms["calc_tem_resto"], 4))[0]
    print(f"  resto 7/2: {resto} (tem_resto={tem})")
    ok = ok and resto == 1 and tem == 1
    print("test_calculadora:", "OK" if ok else "FALHOU")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
