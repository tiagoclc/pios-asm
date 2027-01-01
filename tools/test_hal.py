#!/usr/bin/env python3
"""Teste host da camada multi-placa (hal.S), via Unicorn.

Corre o assembly AArch64 real: deteccao por device tree
(FDT sintetico com compatible brcm,bcm2837/2711/2712 e DT
invalido), tabelas de enderecos por placa (hal_field),
estado honesto dos drivers (hal_driver_status), layout
escalavel a 1024x768 / 1920x1080 / 3840x2160 (hal_layout)
e tetos H.264 por placa (hal_h264_target).

Prova a logica e as metricas 4K, NAO hardware: Pi 4/Pi 5
continuam por provar em placa real (docs/PLACAS.md).
Requer: clang, ld.lld, nm, unicorn. Uso: python3 tools/test_hal.py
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
DTB_ADDR = BASE + 0x800000
OUT_ADDR = BASE + 0x810000


def build(tmp):
    harness = f"""
.equ FB_WIDTH, 1024
.equ FB_HEIGHT, 768
.equ PIOS_BOARD_ASM, 3
.section .text,"ax",@progbits
.globl _start
_start:
    ret
print_string:
    ret
print_dec:
    ret
putc:
    ret
.include "{ROOT}/hal.S"
"""
    src = os.path.join(tmp, "h.S")
    obj = os.path.join(tmp, "h.o")
    elf = os.path.join(tmp, "h.elf")
    binf = os.path.join(tmp, "h.bin")
    open(src, "w").write(harness)
    subprocess.run(["clang", "--target=aarch64-none-elf",
                    "-DPIOS_BOARD=3", "-c", src, "-o", obj], check=True)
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


def make_dtb(compatible):
    """FDT minimo: raiz com propriedade compatible."""
    strings = b"compatible\x00"
    val = compatible + b"\x00"
    pad = lambda b: b + b"\x00" * ((-len(b)) % 4)
    struct_block = b""
    struct_block += struct.pack(">I", 1) + pad(b"\x00")          # BEGIN_NODE ""
    struct_block += struct.pack(">III", 3, len(val), 0) + pad(val)  # PROP
    struct_block += struct.pack(">I", 2)                          # END_NODE
    struct_block += struct.pack(">I", 9)                          # END
    off_struct = 40
    off_strings = off_struct + len(struct_block)
    total = off_strings + len(strings)
    header = struct.pack(">10I", 0xD00DFEED, total, off_struct,
                         off_strings, 40, 17, 16, 0, len(strings),
                         len(struct_block))
    return header + struct_block + strings


def main():
    from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_ARM
    from unicorn.arm64_const import (UC_ARM64_REG_SP, UC_ARM64_REG_LR,
                                     UC_ARM64_REG_X0, UC_ARM64_REG_X1,
                                     UC_ARM64_REG_X2)
    checks = []

    def check(name, cond):
        checks.append((name, bool(cond)))
        print(("OK  " if cond else "FALHA ") + name)

    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
    uc = Uc(UC_ARCH_ARM64, UC_MODE_ARM)
    uc.mem_map(BASE, RAM)
    uc.mem_write(BASE, code)
    uc.reg_write(UC_ARM64_REG_SP, BASE + RAM - 0x1000)

    def call(name, x0=0, x1=0, x2=0):
        uc.reg_write(UC_ARM64_REG_X0, x0)
        uc.reg_write(UC_ARM64_REG_X1, x1)
        uc.reg_write(UC_ARM64_REG_X2, x2)
        uc.reg_write(UC_ARM64_REG_LR, SENTINEL)
        uc.emu_start(syms[name], SENTINEL, count=200000)
        return uc.reg_read(UC_ARM64_REG_X0)

    def word(sym):
        return struct.unpack("<I", uc.mem_read(syms[sym], 4))[0]

    # --- deteccao por device tree ---
    for compat, board in ((b"raspberrypi,3-model-b\x00brcm,bcm2837", 3),
                          (b"raspberrypi,4-model-b\x00brcm,bcm2711", 4),
                          (b"raspberrypi,5-model-b\x00brcm,bcm2712", 5)):
        dtb = make_dtb(compat)
        uc.mem_write(DTB_ADDR, dtb)
        call("hal_detect", DTB_ADDR)
        check(f"DT {compat.split(b',')[-1].decode()} -> Pi {board}",
              word("hal_board") == board and word("hal_board_source") == 1)
    check("mismatch: imagem Pi3 em DT Pi5 assinalado",
          word("hal_board_mismatch") == 1)
    # DT invalido: nao pode crashar nem inventar placa do DT
    uc.mem_write(DTB_ADDR, b"\xde\xad\xbe\xef" * 16)
    call("hal_detect", DTB_ADDR)
    check("DT invalido -> fonte nao e DT (MIDR/build)",
          word("hal_board_source") in (2, 3))
    call("hal_detect", 0)
    check("sem DT (x0=0) -> fonte nao e DT",
          word("hal_board_source") in (2, 3))

    # --- tabelas por placa ---
    expect = {
        3: (0x3F000000, 0x3F201000, 0x3F300000, 0x40000000, 0),
        4: (0xFE000000, 0xFE201000, 0xFE340000, 0xFF841000, 0xFF842000),
        5: (0x107C000000, 0x107D001000, 0x107C0FF000,
            0x107FFF9000, 0x107FFFA000),
    }
    for board, (peri, uart, emmc, irq, gicc) in expect.items():
        uc.mem_write(DTB_ADDR, make_dtb(b"brcm,bcm%d" %
                                        (2837 if board == 3 else
                                         2711 if board == 4 else 2712)))
        call("hal_detect", DTB_ADDR)
        got = tuple(call("hal_field", f) for f in (0, 2, 4, 7, 8))
        check(f"Pi{board} peri/uart/emmc/irq/gicc {got}",
              got == (peri, uart, emmc, irq, gicc))
    # estado honesto: GENET/RP1 sem driver, Pi3 implementado
    uc.mem_write(DTB_ADDR, make_dtb(b"brcm,bcm2711"))
    call("hal_detect", DTB_ADDR)
    check("Pi4 ETH (GENET) = sem driver (2)",
          call("hal_driver_status", 5) == 2)
    check("Pi4 USB-A (xHCI) = sem driver (2)",
          call("hal_driver_status", 4) == 2)
    uc.mem_write(DTB_ADDR, make_dtb(b"brcm,bcm2712"))
    call("hal_detect", DTB_ADDR)
    check("Pi5 FB (KMS) = sem driver (2)",
          call("hal_driver_status", 2) == 2)
    check("Pi5 GPIO (RP1) = sem driver (2)",
          call("hal_driver_status", 1) == 2)
    uc.mem_write(DTB_ADDR, make_dtb(b"brcm,bcm2837"))
    call("hal_detect", DTB_ADDR)
    check("Pi3 ETH (LAN9514) = implementado (0)",
          call("hal_driver_status", 5) == 0)
    # depuracao USB gadget (usbgadget.S / docs/DEPURACAO-USB.md):
    # campo 13 = base DWC2 gadget; subsistema 10 = 1 (implementado,
    # por provar em hardware; Pi3 so Zero/3A+ explicito, nunca 3B)
    for compat, base in ((b"brcm,bcm2837", 0x3F980000),
                         (b"brcm,bcm2711", 0xFE980000),
                         (b"brcm,bcm2712", 0x100480000)):
        uc.mem_write(DTB_ADDR, make_dtb(compat))
        call("hal_detect", DTB_ADDR)
        check(f"gadget DWC2 {compat.decode()} base={hex(call('hal_field', 13))}",
              call("hal_field", 13) == base
              and call("hal_driver_status", 10) == 1)

    # --- layout escalavel ate 4K ---
    for (w, h, scale_q16, fb) in ((1024, 768, 65536, 1024 * 768 * 4),
                                  (1920, 1080, 92160, 1920 * 1080 * 4),
                                  (3840, 2160, 184320, 3840 * 2160 * 4)):
        rc = call("hal_layout", w, h, OUT_ADDR)
        vals = struct.unpack("<7I", uc.mem_read(OUT_ADDR, 28))
        fb_bytes = struct.unpack("<Q", uc.mem_read(OUT_ADDR + 32, 8))[0]
        check(f"layout {w}x{h}: escala_q16={vals[2]} fb={fb_bytes}",
              rc == 0 and vals[0] == w and vals[1] == h
              and vals[2] == scale_q16 and fb_bytes == fb)
    rc = call("hal_layout", 3840, 2160, OUT_ADDR)
    dock, title, icon = struct.unpack("<3I", uc.mem_read(OUT_ADDR + 20, 12))
    check(f"layout 4K dock={dock} titulo={title} icone={icon}",
          (dock, title, icon) == (202, 106, 157))
    check("layout clamp 8000x4000 -> 3840x2160",
          call("hal_layout", 8000, 4000, OUT_ADDR) == 0
          and struct.unpack("<2I", uc.mem_read(OUT_ADDR, 8)) == (3840, 2160))
    check("layout invalido -> -1",
          call("hal_layout", 0, 768, OUT_ADDR) == 0xFFFFFFFF)

    # --- tetos H.264 (desenho, nao promessa) ---
    for board, wh in ((3, (1280, 720)), (4, (1920, 1080)),
                      (5, (3840, 2160))):
        rc = call("hal_h264_target", board, OUT_ADDR)
        got = struct.unpack("<2I", uc.mem_read(OUT_ADDR, 8))
        check(f"H.264 alvo Pi{board} {got} estado=sem driver",
              got == wh and rc == 2)

    bad = [n for n, ok in checks if not ok]
    print(f"\n{len(checks) - len(bad)}/{len(checks)} verificacoes OK")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
