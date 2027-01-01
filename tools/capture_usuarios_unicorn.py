#!/usr/bin/env python3
"""Captura Configurações > Usuários no Unicorn (rotulada).

O QEMU raspi3b nao monta o SD neste controlador, por isso a
janela Configuracoes (app de fabrica .pia) nao abre la sem
FS; o ecra de inicio de sessao prova-se no QEMU
(tools/test_login_qemu.py). Aqui o kernel inteiro corre no
Unicorn com framebuffer em RAM: guard + admin1 + maria
criados pelas funcoes reais, gui_draw_desktop e
app_draw_window(17) compostos. Nao e captura de Pi real.
Saida: screenshots/46-configuracoes-usuarios-unicorn.png
Uso: python3 tools/capture_usuarios_unicorn.py
Desenvolvido por tiagoclc.
"""
import os
import struct
import subprocess
import tempfile

from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_ARM
from unicorn.arm64_const import (UC_ARM64_REG_SP, UC_ARM64_REG_X0,
                                 UC_ARM64_REG_X30)

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def main():
    subprocess.run(["make"], cwd=ROOT, check=True,
                   capture_output=True)
    with tempfile.TemporaryDirectory() as tmp:
        elf = os.path.join(tmp, "kernel.elf")
        subprocess.run(["ld.lld", "-T", "linker.ld", "boot-pi3.o",
                        "-o", elf], cwd=ROOT, check=True)
        out = subprocess.run(["nm", elf], capture_output=True,
                             text=True).stdout
    syms = {}
    for line in out.splitlines():
        p = line.split()
        if len(p) == 3:
            syms[p[2]] = int(p[0], 16)
    uc = Uc(UC_ARCH_ARM64, UC_MODE_ARM)
    uc.mem_map(0, 256 * 1024 * 1024)
    with open(os.path.join(ROOT, "kernel8.img"), "rb") as f:
        uc.mem_write(0x80000, f.read())
    fb = 0x4000000
    sent = 0x2000000
    uc.reg_write(UC_ARM64_REG_SP, 0x3000000)

    def call(name, *args):
        for i, a in enumerate(args):
            uc.reg_write(UC_ARM64_REG_X0 + i, a)
        uc.reg_write(UC_ARM64_REG_X30, sent)
        uc.emu_start(syms[name], sent, count=200_000_000)
        return uc.reg_read(UC_ARM64_REG_X0)

    def word(name, v):
        uc.mem_write(syms[name], struct.pack("<I", v))

    uc.mem_write(syms["fb_ptr"], struct.pack("<Q", fb))
    word("fb_pitch", 4096)
    word("fb_width", 1024)
    word("fb_height", 768)
    buf = 0x2100000
    uc.mem_write(buf, b"g" * 16)
    call("users_init_guard", buf, 200)
    uc.mem_write(buf, b"guard\0")
    uc.mem_write(buf + 64, b"1234\0")
    assert call("users_login", buf, buf + 64, 4) == 3
    for nome, papel in (("admin1", 1), ("maria", 0)):
        uc.mem_write(buf, nome.encode() + b"\0")
        uc.mem_write(buf + 64, (nome + "123").encode() + b"\0")
        uc.mem_write(buf + 128, nome[0].encode() * 16)
        assert call("users_create", buf, papel, buf + 64,
                    len(nome) + 3, buf + 128, 200) > 0
    word("set_section", 11)         # Usuários
    uc.mem_write(syms["app_open"] + 17, b"\1")
    word("gui_focus", 17)
    uc.mem_write(syms["win_cur"] + 17 * 16,
                 struct.pack("<4i", 112, 84, 800, 560))

    from PIL import Image

    def frame():
        img = Image.frombytes(
            "RGBA", (1024, 768),
            bytes(uc.mem_read(fb, 1024 * 768 * 4)))
        r, g, b, a = img.split()    # fb e BGRA
        return Image.merge("RGBA", (b, g, r, a)).convert("RGB")

    call("gui_draw_desktop")
    desktop = frame()
    uc.mem_write(fb, bytes(1024 * 768 * 4))
    call("clip_set_full")
    call("app_draw_window", 17)
    window = frame().crop((112, 84, 912, 644))
    desktop.paste(window, (112, 84))
    out = os.path.join(
        ROOT, "screenshots",
        "46-configuracoes-usuarios-unicorn.png")
    desktop.save(out)
    print("captura (Unicorn)", out)


if __name__ == "__main__":
    main()
