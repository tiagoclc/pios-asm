#!/usr/bin/env python3
"""Teste host da roda do mouse USB HID (v0.8), via Unicorn.

Extrai de usb.S o parser do descritor de report
(usb_mouse_parse_report_desc) e o descodificador
(usb_mouse_decode/extract) e corre o codigo AArch64 real com
descritores HID de rato comuns:
  1. padrao: 3 botoes + padding, X/Y/Wheel de 8 bits;
  2. com Report ID inicial;
  3. X/Y de 16 bits e roda de 8 bits;
  4. sem roda (boot protocol): parser recusa, decode cai
     para botoes/dx/dy com roda=0;
  5. report com ID errado: zeros.
Positivo = rodar para cima (convencao HID).

Isto prova parser/decode, NAO o hardware: rato fisico, DWC2
e hub continuam por testar num Pi real.

Uso: python3 tools/test_wheel.py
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

# Descritor classico de rato com roda (Microsoft/Logitech-like)
DESC_PADRAO = bytes([
    0x05, 0x01,        # Usage Page (Generic Desktop)
    0x09, 0x02,        # Usage (Mouse)
    0xA1, 0x01,        # Collection (Application)
    0x09, 0x01,        #   Usage (Pointer)
    0xA1, 0x00,        #   Collection (Physical)
    0x05, 0x09,        #     Usage Page (Button)
    0x19, 0x01,        #     Usage Minimum (1)
    0x29, 0x03,        #     Usage Maximum (3)
    0x15, 0x00,        #     Logical Minimum (0)
    0x25, 0x01,        #     Logical Maximum (1)
    0x95, 0x03,        #     Report Count (3)
    0x75, 0x01,        #     Report Size (1)
    0x81, 0x02,        #     Input (Data,Var,Abs)
    0x95, 0x01,        #     Report Count (1)
    0x75, 0x05,        #     Report Size (5)
    0x81, 0x03,        #     Input (Const,Var,Abs) padding
    0x05, 0x01,        #     Usage Page (Generic Desktop)
    0x09, 0x30,        #     Usage (X)
    0x09, 0x31,        #     Usage (Y)
    0x09, 0x38,        #     Usage (Wheel)
    0x15, 0x81,        #     Logical Minimum (-127)
    0x25, 0x7F,        #     Logical Maximum (127)
    0x75, 0x08,        #     Report Size (8)
    0x95, 0x03,        #     Report Count (3)
    0x81, 0x06,        #     Input (Data,Var,Rel)
    0xC0,              #   End Collection
    0xC0,              # End Collection
])

# Com Report ID 1 no inicio
DESC_REPORT_ID = bytes([
    0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x85, 0x01,
    0x09, 0x01, 0xA1, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x05,
    0x15, 0x00, 0x25, 0x01, 0x95, 0x05, 0x75, 0x01,
    0x81, 0x02,
    0x95, 0x01, 0x75, 0x03, 0x81, 0x03,
    0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x09, 0x38,
    0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x03,
    0x81, 0x06,
    0xC0, 0xC0,
])

# X/Y de 16 bits, roda de 8
DESC_16BIT = bytes([
    0x05, 0x01, 0x09, 0x02, 0xA1, 0x01,
    0x09, 0x01, 0xA1, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x03,
    0x15, 0x00, 0x25, 0x01, 0x95, 0x03, 0x75, 0x01,
    0x81, 0x02,
    0x95, 0x01, 0x75, 0x05, 0x81, 0x03,
    0x05, 0x01, 0x09, 0x30, 0x09, 0x31,
    0x16, 0x01, 0x80,  # Logical Minimum (-32767)
    0x26, 0xFF, 0x7F,  # Logical Maximum (32767)
    0x75, 0x10, 0x95, 0x02, 0x81, 0x06,
    0x09, 0x38,
    0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x01,
    0x81, 0x06,
    0xC0, 0xC0,
])

# Sem roda (so botoes X Y): parser tem de recusar
DESC_SEM_RODA = bytes([
    0x05, 0x01, 0x09, 0x02, 0xA1, 0x01,
    0x09, 0x01, 0xA1, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x03,
    0x15, 0x00, 0x25, 0x01, 0x95, 0x03, 0x75, 0x01,
    0x81, 0x02,
    0x95, 0x01, 0x75, 0x05, 0x81, 0x03,
    0x05, 0x01, 0x09, 0x30, 0x09, 0x31,
    0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x02,
    0x81, 0x06,
    0xC0, 0xC0,
])


def extract(path, start, end):
    s = open(path).read()
    a = s.index(start)
    b = s.index(end, a)
    return s[a:b]


def build(tmp):
    usb = os.path.join(ROOT, "usb.S")
    code = extract(usb, "\nusb_mouse_parse_report_desc:\n",
                   "\nusb_mouse_fetch_desc:")
    harness = f"""
.section .text,"ax",@progbits
.globl _start
_start:
    ret
{code}
.section .bss,"aw",@nobits
.align 3
usb_mouse_has_wheel: .word 0
usb_mouse_report_id: .word 0
usb_mouse_f_btn_off: .word 0
usb_mouse_f_x_off: .word 0
usb_mouse_f_x_size: .word 0
usb_mouse_f_y_off: .word 0
usb_mouse_f_y_size: .word 0
usb_mouse_f_wheel_off: .word 0
usb_mouse_f_wheel_size: .word 0
usb_mouse_usages: .space 16*4
buf_desc: .space 512
buf_report: .space 64
"""
    src = os.path.join(tmp, "harness.S")
    obj = os.path.join(tmp, "harness.o")
    elf = os.path.join(tmp, "harness.elf")
    ld = os.path.join(tmp, "harness.ld")
    open(src, "w").write(harness)
    open(ld, "w").write(
        f"SECTIONS {{ . = {BASE:#x}; .text : {{ *(.text) }} "
        ".rodata : { *(.rodata) } .data : { *(.data) } "
        ".bss : { *(.bss) } }")
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                    src, "-o", obj], check=True)
    subprocess.run(["ld.lld", "-T", ld, obj, "-o", elf],
                   check=True)
    out = subprocess.run(["nm", elf], capture_output=True,
                         text=True).stdout
    syms = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 3:
            try:
                syms[parts[2]] = int(parts[0], 16)
            except ValueError:
                pass
    binp = os.path.join(tmp, "harness.bin")
    subprocess.run(["ld.lld", "-T", ld, "--oformat=binary", obj,
                    "-o", binp], check=True)
    return open(binp, "rb").read(), syms


class VM:
    def __init__(self, blob, syms):
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        from unicorn.arm64_const import UC_ARM64_REG_SP
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, RAM)
        self.uc.mem_map(SENTINEL & ~0xFFF, 0x1000)
        self.uc.mem_write(BASE, blob)
        self.uc.reg_write(UC_ARM64_REG_SP, BASE + RAM - 0x10000)
        self.syms = syms

    def call(self, name, *args):
        from unicorn.arm64_const import (UC_ARM64_REG_X0,
                                         UC_ARM64_REG_X30)
        regs = [UC_ARM64_REG_X0 + i for i in range(8)]
        for r, a in zip(regs, args):
            self.uc.reg_write(r, a & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(UC_ARM64_REG_X30, SENTINEL)
        self.uc.emu_start(self.syms[name], SENTINEL, count=200000)
        return [self.uc.reg_read(r) & 0xFFFFFFFF for r in regs[:4]]

    def parse(self, desc):
        self.uc.mem_write(self.syms["buf_desc"], desc)
        return self.call("usb_mouse_parse_report_desc",
                         self.syms["buf_desc"], len(desc))[0]

    def decode(self, report):
        self.uc.mem_write(self.syms["buf_report"],
                          bytes(report) + b"\0" * 32)
        r = self.call("usb_mouse_decode", self.syms["buf_report"])
        return tuple(x - 0x100000000 if x >= 0x80000000 else x
                     for x in r)


def main():
    fails = []

    def check(cond, msg):
        print(("OK  " if cond else "FALHA ") + msg)
        if not cond:
            fails.append(msg)

    with tempfile.TemporaryDirectory() as tmp:
        blob, syms = build(tmp)
        vm = VM(blob, syms)

        # 1. padrao
        check(vm.parse(DESC_PADRAO) == 1, "descritor padrao: roda achada")
        check(vm.decode([0x01, 5, 0xFE, 1]) == (1, 5, -2, 1),
              "padrao: botao1 dx=5 dy=-2 roda=+1 (cima)")
        check(vm.decode([0x00, 0, 0, 0xFF]) == (0, 0, 0, -1),
              "padrao: roda=-1 (baixo)")
        check(vm.decode([0x02, 0x80, 0x7F, 0x81]) == (2, -128, 127, -127),
              "padrao: extremos com sinal")

        # 2. report ID
        check(vm.parse(DESC_REPORT_ID) == 1, "report ID: roda achada")
        check(vm.decode([1, 0x04, 3, 4, 0xFE]) == (4, 3, 4, -2),
              "report ID 1: botoes/dx/dy/roda certos")
        check(vm.decode([2, 0x04, 3, 4, 0xFE]) == (0, 0, 0, 0),
              "report ID errado: zeros")

        # 3. X/Y 16 bits
        check(vm.parse(DESC_16BIT) == 1, "16 bits: roda achada")
        rep = [0x01] + list(struct.pack("<hhb", -300, 1000, -3))
        check(vm.decode(rep) == (1, -300, 1000, -3),
              "16 bits: dx=-300 dy=1000 roda=-3")

        # 4. sem roda -> recusa e boot protocol
        check(vm.parse(DESC_SEM_RODA) == 0, "sem roda: parser recusa")
        check(vm.decode([0x02, 0xFB, 7, 9]) == (2, -5, 7, 0),
              "boot protocol: botoes/dx/dy, roda=0")

    print("FALHOU: " + ", ".join(fails) if fails
          else "Roda do mouse HID: parser/decode OK.")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
