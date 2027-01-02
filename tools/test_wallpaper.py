#!/usr/bin/env python3
"""Verifica o plano de fundo (v0.7) no Unicorn.

Carrega o kernel inteiro (kernel8.img + simbolos do ELF),
com o SD substituido por um disco em memoria (hook em
sd_read_blocks/sd_write_blocks, PiOSFS v4 do mkfs.py) e o
som neutralizado. Prova, chamando o assembly real:
  - wp_set_file("/Usuário/Imagens/teste.png") descodifica, escala
    para a cache 1024x768 e grava fundo=arquivo:... em
    settings.cfg;
  - settings_load (arranque) restaura o mesmo fundo
    (cache identica, checksum igual);
  - arquivo apagado -> settings_load volta ao padrao,
    sem crash;
  - fundo incluido e padrao gravam/restauram fundo=...;
  - bmp/jpg/gif da pasta Imagens tambem aplicam.
Nao prova SD/QEMU/hardware: prova a logica e a persistencia.

Uso: python3 tools/test_wallpaper.py   (requer make antes)
"""
import hashlib
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x80000
MEM = 160 * 1024 * 1024
SENTINEL = BASE + MEM - 0x1000
PART2_LBA = 4096
DISK_BYTES = 16 * 1024 * 1024


def build_symbols(tmp):
    obj = os.path.join(tmp, "boot.o")
    elf = os.path.join(tmp, "kernel.elf")
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                    os.path.join(ROOT, "boot.S"), "-o", obj],
                   check=True, cwd=ROOT)
    subprocess.run(["ld.lld", "-T", os.path.join(ROOT, "linker.ld"),
                    obj, "-o", elf], check=True)
    import shutil
    nm = shutil.which("llvm-nm") or shutil.which("nm")
    out = subprocess.run([nm, elf], capture_output=True, text=True)
    syms = {}
    for line in out.stdout.splitlines():
        parts = line.split()
        if len(parts) == 3:
            try:
                syms[parts[2]] = int(parts[0], 16)
            except ValueError:
                pass
    # codigo do mesmo ELF dos simbolos (kernel8.img em disco
    # pode estar desatualizado face as fontes)
    img = os.path.join(tmp, "kernel8.img")
    subprocess.run(["ld.lld", "--oformat=binary", "-T",
                    os.path.join(ROOT, "linker.ld"), obj,
                    "-o", img], check=True)
    with open(img, "rb") as f:
        return f.read(), syms


def make_disk(tmp):
    img = os.path.join(tmp, "v3.img")
    subprocess.run([sys.executable, os.path.join(ROOT, "tools/mkfs.py"),
                    os.path.join(ROOT, "files-exemplo"), img,
                    "--size-mb", "8"],
                   check=True, capture_output=True)
    with open(img, "rb") as f:
        piosfs = f.read()
    disk = bytearray(DISK_BYTES)
    ent = 446 + 16
    disk[ent + 4] = 0x83
    struct.pack_into("<I", disk, ent + 8, PART2_LBA)
    struct.pack_into("<I", disk, ent + 12, len(piosfs) // 512)
    disk[510] = 0x55
    disk[511] = 0xAA
    disk[PART2_LBA * 512:PART2_LBA * 512 + len(piosfs)] = piosfs
    return disk


class Kernel:
    def __init__(self, code, syms, disk):
        from unicorn import (Uc, UC_ARCH_ARM64, UC_HOOK_CODE,
                             UC_MODE_LITTLE_ENDIAN)
        from unicorn.arm64_const import UC_ARM64_REG_SP
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, code)
        self.syms = syms
        self.disk = disk
        self.uc.reg_write(UC_ARM64_REG_SP, BASE + MEM - 0x10000)
        # sessao guard (v0.8): sem ela users_perm_path nega
        # escrita em /Sistema e instalacao .pia
        if "session_uid" in syms:
            self.uc.mem_write(syms["session_uid"],
                              struct.pack("<i", 0))
            self.uc.mem_write(syms["session_role"],
                              struct.pack("<i", 2))
            self.uc.mem_write(syms["session_name"], b"guard\0")
        self.hooks = {
            syms["sd_read_blocks"]: self._sd_read,
            syms["sd_write_blocks"]: self._sd_write,
            syms["sound_get_volume"]: lambda uc: self._ret(uc, 70),
            syms["sound_set_volume"]: lambda uc: self._ret(uc, 0),
            syms["print_string"]: lambda uc: self._ret(uc, 0),
            syms["print_dec"]: lambda uc: self._ret(uc, 0),
            syms["uart_putc"]: lambda uc: self._ret(uc, 0),
        }
        for addr in self.hooks:
            self.uc.hook_add(UC_HOOK_CODE, self._hook,
                             begin=addr, end=addr)

    def _ret(self, uc, val):
        from unicorn.arm64_const import (UC_ARM64_REG_PC,
                                         UC_ARM64_REG_X0,
                                         UC_ARM64_REG_X30)
        uc.reg_write(UC_ARM64_REG_X0, val & 0xFFFFFFFFFFFFFFFF)
        uc.reg_write(UC_ARM64_REG_PC, uc.reg_read(UC_ARM64_REG_X30))

    def _sd_read(self, uc):
        from unicorn.arm64_const import (UC_ARM64_REG_X0,
                                         UC_ARM64_REG_X1,
                                         UC_ARM64_REG_X2)
        lba = uc.reg_read(UC_ARM64_REG_X0)
        count = uc.reg_read(UC_ARM64_REG_X1) & 0xFFFFFFFF
        buf = uc.reg_read(UC_ARM64_REG_X2)
        uc.mem_write(buf, bytes(
            self.disk[lba * 512:(lba + count) * 512]))
        self._ret(uc, 0)

    def _sd_write(self, uc):
        from unicorn.arm64_const import (UC_ARM64_REG_X0,
                                         UC_ARM64_REG_X1,
                                         UC_ARM64_REG_X2)
        lba = uc.reg_read(UC_ARM64_REG_X0)
        count = uc.reg_read(UC_ARM64_REG_X1) & 0xFFFFFFFF
        buf = uc.reg_read(UC_ARM64_REG_X2)
        data = bytes(uc.mem_read(buf, count * 512))
        self.disk[lba * 512:(lba + count) * 512] = data
        self._ret(uc, 0)

    def _hook(self, uc, address, size, _):
        fn = self.hooks.get(address)
        if fn:
            fn(uc)

    def call(self, name, x0=0, x1=0, x2=0):
        from unicorn.arm64_const import (UC_ARM64_REG_X0,
                                         UC_ARM64_REG_X1,
                                         UC_ARM64_REG_X2,
                                         UC_ARM64_REG_X30)
        for reg, val in ((UC_ARM64_REG_X0, x0), (UC_ARM64_REG_X1, x1),
                         (UC_ARM64_REG_X2, x2)):
            self.uc.reg_write(reg, val & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(UC_ARM64_REG_X30, SENTINEL)
        self.uc.emu_start(self.syms[name], SENTINEL,
                          count=2000000000)
        return struct.unpack(
            "<i", struct.pack("<I", self.uc.reg_read(
                UC_ARM64_REG_X0) & 0xFFFFFFFF))[0]

    def word(self, name):
        return struct.unpack("<i", self.uc.mem_read(
            self.syms[name], 4))[0]

    def set_word(self, name, val):
        self.uc.mem_write(self.syms[name], struct.pack("<i", val))

    def put_str(self, addr, s):
        self.uc.mem_write(addr, s.encode() + b"\0")
        return addr

    def cache_hash(self):
        data = bytes(self.uc.mem_read(self.syms["wp_cache"],
                                      1024 * 768 * 4))
        return hashlib.sha256(data).hexdigest()[:16]

    def read_cfg(self):
        buf = self.syms["wp_tmp_path"]  # reutilizado so p/ leitura
        name = self.put_str(self.syms["set_cfg_buf"],
                            "/Sistema/Configurações/settings.cfg")
        # ler para um buffer afastado (md_scratch)
        n = self.call("fs_read_file", name, self.syms["md_scratch"],
                      4096)
        if n <= 0:
            return ""
        return bytes(self.uc.mem_read(
            self.syms["md_scratch"], n)).decode("utf-8", "replace")

    def reset_wp(self):
        self.set_word("wp_kind", 0)
        self.set_word("wp_cache_valid", 0)
        self.uc.mem_write(self.syms["wp_path"], b"\0" * 256)
        self.uc.mem_write(self.syms["wp_cache"],
                          b"\0" * (1024 * 768 * 4))


def main():
    fails = []

    def check(cond, msg):
        print(("OK  " if cond else "FALHA ") + msg)
        if not cond:
            fails.append(msg)

    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build_symbols(tmp)
        disk = make_disk(tmp)
        k = Kernel(code, syms, disk)
        scratch = syms["md_scratch"]

        # imagem de arquivo (png) numa pasta do PiOSFS v4
        path = k.put_str(scratch, "/Usuário/Imagens/teste.png")
        r = k.call("wp_set_file", path)
        check(r == 0 and k.word("wp_kind") == 2
              and k.word("wp_cache_valid") == 1,
              f"wp_set_file png da pasta (r={r})")
        h1 = k.cache_hash()
        check(h1 != hashlib.sha256(
            b"\0" * (1024 * 768 * 4)).hexdigest()[:16],
            f"cache renderizada (sha {h1})")
        cfg = k.read_cfg()
        check("fundo=arquivo:/Usuário/Imagens/teste.png" in cfg,
              "settings.cfg tem fundo=arquivo:/Usuário/Imagens/teste.png")
        print("     settings.cfg:\n" + "\n".join(
            "       " + ln for ln in cfg.splitlines()))

        # arranque: restaurar do settings.cfg
        k.reset_wp()
        k.call("settings_load")
        check(k.word("wp_kind") == 2 and k.word("wp_cache_valid") == 1
              and k.cache_hash() == h1,
              "settings_load restaura arquivo, cache identica")

        # outros formatos da pasta
        for ext in ("jpg", "gif", "bmp"):
            path = k.put_str(scratch, f"/Usuário/Imagens/teste.{ext}")
            r = k.call("wp_set_file", path)
            check(r == 0 and k.word("wp_kind") == 2,
                  f"wp_set_file {ext} (r={r})")

        # arquivo sumiu -> padrao sem crash
        path = k.put_str(scratch, "/Usuário/Imagens/teste.png")
        k.call("wp_set_file", path)
        name = k.put_str(scratch, "/Usuário/Imagens/teste.png")
        k.call("fs_delete_file", name)
        k.reset_wp()
        k.call("settings_load")
        check(k.word("wp_kind") == 0
              and k.word("wp_cache_valid") == 0,
              "arquivo apagado: volta ao padrao")

        # fundo incluido grava e restaura
        r = k.call("wp_set_builtin", 1)
        check(r == 0 and k.word("wp_kind") == 1
              and k.word("wp_builtin") == 1,
              "wp_set_builtin Noite")
        h2 = k.cache_hash()
        check("fundo=incluido:1" in k.read_cfg(),
              "settings.cfg tem fundo=incluido:1")
        k.reset_wp()
        k.call("settings_load")
        check(k.word("wp_kind") == 1 and k.word("wp_builtin") == 1
              and k.cache_hash() == h2,
              "settings_load restaura incluido, cache identica")

        # foto de exemplo (embutida) pelo mesmo caminho
        r = k.call("wp_set_builtin", 3)
        check(r == 0 and k.word("wp_cache_valid") == 1,
              "wp_set_builtin Foto exemplo (decode+escala)")

        # voltar ao padrao grava e restaura
        k.call("wp_set_default")
        check(k.word("wp_kind") == 0
              and "fundo=padrao" in k.read_cfg(),
              "wp_set_default grava fundo=padrao")
        k.set_word("wp_kind", 1)
        k.call("settings_load")
        check(k.word("wp_kind") == 0,
              "settings_load com fundo=padrao fica padrao")

    print("FALHAS:", len(fails))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
