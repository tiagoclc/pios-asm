#!/usr/bin/env python3
"""Teste host da heap do nucleo (v0.8), via Unicorn.

Extrai a seccao HEAP de boot.S, monta com clang/ld.lld e corre
o assembly AArch64 real: heap_selftest interno, alloc/free,
alinhamento, reutilizacao de buracos (fragmentacao),
coalescencia total, realloc com preservacao, double-free
contado sem corromper e alocacao impossivel.

Prova a logica do alocador, NAO hardware.
Requer: clang, ld.lld, nm, unicorn. Uso: python3 tools/test_heap.py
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


def extract(path, start, end):
    s = open(path).read()
    a = s.index(start)
    b = s.index(end, a)
    return s[a:b]


def build(tmp):
    heap = extract(os.path.join(ROOT, "boot.S"),
                   "// ---------- Heap (HEAP-INICIO", "// HEAP-FIM")
    harness = f"""
.equ HEAP_ARENA_SIZE, 65536
.equ HEAP_MAGIC, 0x50494F53
.section .text,"ax",@progbits
.globl _start
_start:
    ret
{heap}
.section .bss,"aw",@nobits
.align 3
heap_base:   .quad 0
heap_size:   .quad 0
heap_allocs: .quad 0
heap_frees:  .quad 0
heap_errors: .quad 0
.align 4
arena:
heap_arena:  .space 65536
stats_buf:   .space 64
"""
    src = os.path.join(tmp, "h.S")
    obj = os.path.join(tmp, "h.o")
    elf = os.path.join(tmp, "h.elf")
    binf = os.path.join(tmp, "h.bin")
    open(src, "w").write(harness)
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c", src,
                    "-o", obj], check=True)
    ld = os.path.join(tmp, "h.ld")
    open(ld, "w").write(
        "SECTIONS { . = 0x%x; .text : { *(.text) } .rodata : { *(.rodata) } "
        ".data : { *(.data) } .bss : { *(.bss) } }" % BASE)
    subprocess.run(["ld.lld", "-T", ld, obj, "-o", elf], check=True)
    subprocess.run(["ld.lld", "-T", ld, "--oformat=binary", obj,
                    "-o", binf], check=True)
    syms = {}
    out = subprocess.run(["nm", elf], capture_output=True, text=True,
                         check=True).stdout
    for line in out.splitlines():
        p = line.split()
        if len(p) == 3:
            syms[p[2]] = int(p[0], 16)
    return open(binf, "rb").read(), syms


def main():
    from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_ARM
    from unicorn.arm64_const import (UC_ARM64_REG_SP, UC_ARM64_REG_LR,
                                     UC_ARM64_REG_X0, UC_ARM64_REG_X1)
    checks = []

    def check(name, cond):
        checks.append((name, bool(cond)))
        print(("OK  " if cond else "FALHA ") + name)

    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
    uc = Uc(UC_ARCH_ARM64, UC_MODE_ARM)
    uc.mem_map(BASE, RAM)
    uc.mem_write(BASE, code)
    uc.reg_write(UC_ARM64_REG_SP, BASE + RAM - 0x10000)

    def call(name, x0=0, x1=0):
        uc.reg_write(UC_ARM64_REG_X0, x0)
        uc.reg_write(UC_ARM64_REG_X1, x1)
        uc.reg_write(UC_ARM64_REG_LR, SENTINEL)
        uc.emu_start(syms[name], SENTINEL, count=2000000)
        return uc.reg_read(UC_ARM64_REG_X0)

    arena = syms["arena"]
    call("heap_init", arena, 65536)
    rc = call("heap_selftest")
    check("heap_selftest interno (rc=%d)" % rc, rc == 0)

    # cenario de fragmentacao controlado pelo host
    call("heap_init", arena, 65536)
    a = call("kmalloc", 1000)
    b = call("kmalloc", 2000)
    c = call("kmalloc", 1000)
    check("allocs nao nulos e alinhados 16",
          a and b and c and a % 16 == 0 and b % 16 == 0 and c % 16 == 0)
    check("allocs nao se sobrepoem", a < b < c and b - a >= 1000)
    uc.mem_write(a, b"A" * 1000)
    call("kfree", b)
    d = call("kmalloc", 1500)
    check("first-fit reutiliza o buraco de B", d == b)
    check("dados de A intactos", uc.mem_read(a, 1000) == b"A" * 1000)
    e = call("krealloc", a, 5000)
    check("realloc cresce e preserva", e and uc.mem_read(e, 1000) == b"A" * 1000)
    check("alloc impossivel devolve 0", call("kmalloc", 10_000_000) == 0)
    err0 = struct.unpack("<Q", uc.mem_read(syms["heap_errors"], 8))[0]
    call("kfree", c)
    call("kfree", c)  # double-free
    err1 = struct.unpack("<Q", uc.mem_read(syms["heap_errors"], 8))[0]
    check("double-free contado", err1 == err0 + 1)
    call("kfree", 0)  # no-op
    call("kfree", d)
    call("kfree", e)
    call("heap_stats", syms["stats_buf"])
    total, used, free, largest, blocks, errors = struct.unpack(
        "<6Q", uc.mem_read(syms["stats_buf"], 48))
    check("coalescencia total (1 bloco livre)",
          blocks == 1 and used == 0 and free == total == largest)
    # encher a arena com blocos pequenos e libertar alternados
    ptrs = []
    while True:
        p = call("kmalloc", 512)
        if not p:
            break
        ptrs.append(p)
    check("arena enche sem crash (%d blocos de 512)" % len(ptrs),
          len(ptrs) > 100)
    for p in ptrs[::2]:
        call("kfree", p)
    big = call("kmalloc", 4096)
    check("fragmentado: 4 KiB nao cabe nos buracos de 512", big == 0)
    for p in ptrs[1::2]:
        call("kfree", p)
    call("heap_stats", syms["stats_buf"])
    total, used, free, largest, blocks, errors = struct.unpack(
        "<6Q", uc.mem_read(syms["stats_buf"], 48))
    check("apos libertar tudo volta a 1 bloco", blocks == 1 and used == 0)

    bad = [n for n, ok in checks if not ok]
    print("\n%d/%d verificacoes OK" % (len(checks) - len(bad), len(checks)))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
