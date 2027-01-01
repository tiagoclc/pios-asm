#!/usr/bin/env python3
"""Provas do PiOSFS v4: formato, journaling com corte de energia
simulado em CADA escrita de bloco, permissoes, limites novos
(nome 255 B, milhares de entradas, area de GB esparsa), conversao
v1/v2/v3 sem perder dados/preferencias/apps, e o nucleo assembly
fs4.S no Unicorn (CRC32, SHA-256, permissoes, nomes, superbloco,
validacao do diario) contra o modelo tools/piosfs4.py.

Nao prova SD/QEMU/Pi real nem flush do cartao: prova o formato e
o protocolo. Uso: python3 tools/test_piosfs_v4.py
Requer: clang, ld.lld, unicorn (parte assembly).
"""
import copy
import hashlib
import os
import struct
import subprocess
import sys
import tempfile
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mkfs
import piosfs4 as p

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GUARD = dict(uid=0, role=p.ROLE_GUARD, name="guard")
FAILS = []


def check(cond, msg):
    print(("OK   " if cond else "FALHA ") + msg)
    if not cond:
        FAILS.append(msg)


def fresh(tree=None, total=65536, **kw):
    kw.setdefault("guard_salt", b"g" * 16)
    kw.setdefault("guard_iters", 50)
    fs = p.build_v4(tree or {}, total, **kw)
    fs.session = dict(GUARD)
    return fs


def clone(fs):
    disk = p.Disk(fs.disk.total, sparse=fs.disk.sparse)
    disk.data = copy.deepcopy(fs.disk.data)
    out = p.PiOSFS4(disk)
    out.session = dict(GUARD)
    return out


# ------------------------------------------------------------------
def test_limites():
    fs = fresh()
    nome255 = "á" * 127 + "a"          # 255 bytes UTF-8
    assert len(nome255.encode()) == 255
    fs.write_file(f"Usuário/Documentos/{nome255}.txt".replace(
        ".txt", "")[:0] + f"Usuário/Documentos/{nome255}", b"255!")
    check(fs.read_file(f"Usuário/Documentos/{nome255}") == b"255!",
          "nome de 255 bytes UTF-8 grava e le")
    try:
        fs.write_file("Usuário/Documentos/" + "a" * 256, b"x")
        check(False, "nome de 256 bytes devia falhar")
    except ValueError:
        check(True, "nome de 256 bytes recusado")
    check(fs.check_image() == [], "fsck limpo apos nome 255")

    # milhares de entradas (v3: 256 no total), area de 2 GB esparsa
    fs = fresh(total=4194304, sparse=True)
    check(fs.lay["max_entries"] == 8192 and
          fs.lay["total"] * 512 == 2 * 1024 ** 3,
          f"2 GB esparsos, max_entries={fs.lay['max_entries']}")
    for i in range(2000):
        fs.write_file(f"Usuário/Documentos/f{i:04d}.txt", b"x" * 10)
    check(fs.n_entries > 2000 and
          fs.read_file("Usuário/Documentos/f1999.txt") == b"x" * 10,
          f"2000 arquivos criados (entradas={fs.n_entries})")

    # enderecamento alem de 7 GB: marcar bitmap ate ~7 GB usado
    fs = fresh(total=16777216, sparse=True)     # 8 GiB
    bmp = fs._bitmap()
    limite = 14_500_000                          # blocos ~7,4 GB
    for b in range(fs.lay["data_start"], limite):
        bmp[b // 8] |= 1 << (b % 8)
    for i in range(fs.lay["bitmap_blocks"]):
        blk = bytes(bmp[i * 512:(i + 1) * 512])
        if any(blk):
            fs.disk.write(fs.lay["bitmap_lba"] + i, blk)
    fs = p.PiOSFS4(fs.disk)
    fs.session = dict(GUARD)
    e = fs.write_file("Usuário/Downloads/longe.bin", b"longe" * 300)
    check(e["extents"][0][0] >= limite and
          fs.read_file("Usuário/Downloads/longe.bin") == b"longe" * 300,
          f"arquivo gravado alem de 7 GB (bloco {e['extents'][0][0]})")


def test_permissoes():
    fs = fresh({"Sistema/Aplicativos/app.pia": b"PIA",
                "Usuário/Documentos/nota.txt": b"nota"})
    users = fs.load_users()
    users[0].update(hash=p.hash_password("senha-guard",
                                         users[0]["salt"], 50),
                    flags=0)
    fs.save_users(users, GUARD)
    check(fs.login("guard", "senha-guard")[0] == "ok",
          "login guard (administrador supremo)")
    maria = fs.create_user(GUARD, "maria", p.ROLE_COMUM,
                           password="senha-maria", salt=b"m" * 16,
                           iters=50)
    joao = fs.create_user(GUARD, "joao", p.ROLE_ADMIN,
                          password="senha-joao", salt=b"j" * 16,
                          iters=50)
    check(fs.login("maria", "senha-maria")[0] == "ok",
          "login utilizador comum")
    check(fs.login("maria", "errada")[0] == "senha-errada",
          "senha errada recusada")
    fs.login("maria", "senha-maria")
    # comum: sistema protegido
    for op, fn in [
            ("escrever /Sistema", lambda: fs.write_file(
                "Sistema/Aplicativos/app.pia", b"hack")),
            ("apagar /Sistema", lambda: fs.delete(
                "Sistema/Aplicativos/app.pia")),
            ("renomear /Sistema", lambda: fs.move(
                "Sistema/Aplicativos/app.pia",
                "Sistema/Aplicativos/x.pia")),
            ("criar em /Sistema", lambda: fs.write_file(
                "Sistema/novo.txt", b"x")),
            ("criar utilizador", lambda: fs.create_user(
                fs.session, "eve", p.ROLE_COMUM))]:
        try:
            fn()
            check(False, f"comum devia ser negado: {op}")
        except p.PermError:
            check(True, f"comum negado: {op}")
    check(fs.read_file("Sistema/Aplicativos/app.pia") == b"PIA",
          "comum le/executa arquivo do sistema (modo outros)")
    # comum: pasta propria sim, alheia conforme modo
    fs.write_file("Usuário/maria/Documentos/meu.txt", b"meu")
    check(fs.read_file("Usuário/maria/Documentos/meu.txt") == b"meu",
          "comum escreve na pasta propria")
    fs.login("joao", "senha-joao")
    fs.write_file("Sistema/Aplicativos/app.pia", b"PIA2")
    check(fs.read_file("Sistema/Aplicativos/app.pia") == b"PIA2",
          "administrador altera arquivo do sistema")
    fs.delete("Sistema/Aplicativos/app.pia")
    check(fs.resolve("Sistema/Aplicativos/app.pia") is None,
          "administrador apaga arquivo do sistema")
    # administrador tem os mesmos poderes do guard: ve tudo
    fs.login("maria", "senha-maria")
    fs.write_file("Usuário/maria/Documentos/segredo.txt", b"s",
                  mode=p.MODE_PRIVATE)
    fs.login("joao", "senha-joao")
    check(fs.read_file("Usuário/maria/Documentos/segredo.txt") == b"s",
          "administrador ve tudo (mesmos poderes do guard)")
    # guard pode tudo; guard nao se apaga
    fs.login("guard", "senha-guard")
    check(fs.read_file("Usuário/maria/Documentos/segredo.txt") == b"s",
          "guard le tudo")
    try:
        fs.delete_user(GUARD, "guard")
        check(False, "guard nao devia ser excluido")
    except p.PermError:
        check(True, "guard nao pode ser excluido")
    check(fs.check_image() == [], "fsck limpo apos permissoes")


def crash_matrix(nome, preparar, operacao, estado):
    """Corta apos cada escrita; recuperacao = antigo ou novo."""
    base = preparar()
    seco = clone(base)
    seco.disk.writes = 0
    operacao(seco)
    total = seco.disk.writes
    ok = True
    for corte in range(1, total + 1):
        fs = clone(base)
        fs.disk.writes = 0
        fs.disk.crash_after = corte
        try:
            operacao(fs)
        except p.Crash:
            pass
        fs.disk.crash_after = None
        rec = p.PiOSFS4(fs.disk)          # mount = recuperacao
        rec.session = dict(GUARD)
        probs = rec.check_image()
        est = estado(rec)
        if probs or est not in ("antigo", "novo"):
            ok = False
            print(f"  corte {corte}/{total}: estado={est} {probs[:2]}")
    check(ok, f"journaling {nome}: {total} pontos de corte, "
              f"sempre antigo-ou-novo e fsck limpo")


def test_journaling():
    def prep():
        return fresh({"Usuário/Documentos/a.txt": b"antigo" * 200})
    crash_matrix(
        "sobrescrever",
        prep,
        lambda fs: fs.write_file("Usuário/Documentos/a.txt",
                                 b"novo" * 300),
        lambda fs: "antigo" if fs.read_file(
            "Usuário/Documentos/a.txt") == b"antigo" * 200 else
            "novo" if fs.read_file(
                "Usuário/Documentos/a.txt") == b"novo" * 300 else "?")
    crash_matrix(
        "criar",
        prep,
        lambda fs: fs.write_file("Usuário/Documentos/b.txt",
                                 b"b" * 5000),
        lambda fs: "antigo" if fs.resolve(
            "Usuário/Documentos/b.txt") is None else
            "novo" if fs.read_file(
                "Usuário/Documentos/b.txt") == b"b" * 5000 else "?")
    crash_matrix(
        "apagar",
        prep,
        lambda fs: fs.delete("Usuário/Documentos/a.txt"),
        lambda fs: "novo" if fs.resolve(
            "Usuário/Documentos/a.txt") is None else
            "antigo" if fs.read_file(
                "Usuário/Documentos/a.txt") == b"antigo" * 200 else "?")
    crash_matrix(
        "mover/renomear",
        prep,
        lambda fs: fs.move("Usuário/Documentos/a.txt",
                           "Usuário/Imagens/a.txt"),
        lambda fs: "antigo" if fs.resolve(
            "Usuário/Documentos/a.txt") else
            "novo" if fs.resolve("Usuário/Imagens/a.txt") else "?")
    crash_matrix(
        "mkdir",
        prep,
        lambda fs: fs.mkdir("Usuário/Documentos/Projeto"),
        lambda fs: "novo" if fs.resolve(
            "Usuário/Documentos/Projeto") else "antigo")
    # escrita rasgada (metade do bloco) em cada ponto: metadados
    # rasgados sao detetados por CRC e descartados; dados rasgados
    # sao detetados pelo CRC de dados no fsck (nao reparaveis).
    base = prep()
    seco = clone(base)
    seco.disk.writes = 0
    seco.write_file("Usuário/Documentos/a.txt", b"novo" * 300)
    total = seco.disk.writes
    ok = True
    for rasga in range(1, total + 1):
        fs = clone(base)
        fs.disk.writes = 0
        fs.disk.torn_at = rasga
        fs.disk.crash_after = rasga   # rasgar = cortar a meio
        try:
            fs.write_file("Usuário/Documentos/a.txt", b"novo" * 300)
        except p.Crash:
            pass
        fs.disk.crash_after = None
        rec = p.PiOSFS4(fs.disk)
        rec.session = dict(GUARD)
        conteudo = rec.read_file("Usuário/Documentos/a.txt")
        probs = rec.check_image()
        estrutural = [x for x in probs if "CRC de dados" not in x]
        if estrutural or conteudo not in (b"antigo" * 200,
                                          b"novo" * 300):
            # rasgado nos dados: conteudo difere mas CRC acusa
            if not any("CRC de dados" in x for x in probs):
                ok = False
                print(f"  rasga {rasga}/{total}: {probs[:2]}")
    check(ok, f"escrita rasgada em {total} pontos: metadados "
              f"descartados por CRC, dados acusados por CRC")


def test_conversao():
    tree = {"Sistema/Configurações/settings.cfg": b"tema=noite\n",
            "Sistema/Aplicativos/calculadora.pia": b"PIA-CALC",
            "Sistema/Aplicativos/calculadora.reg": b"nome=Calculadora\n",
            "Usuário/Documentos/nota.txt": "olá\n".encode(),
            ".lixo/velho.txt": b"lixo\n"}
    for versao, img in [
            ("v3", bytes(mkfs.build_image_v3(tree, size_mb=8))),
            ("v2", bytes(mkfs.build_image_v2(
                {"ola.txt": b"ola v2\n", ".lixo/velho.txt": b"lixo\n",
                 "settings.cfg": b"tema=dia\n"}, size_mb=4)))]:
        fs = p.convert_image(img, guard_salt=b"c" * 16, guard_iters=50)
        fs.session = dict(GUARD)
        probs = fs.check_image()
        check(probs == [], f"conversao {versao}->v4 fsck limpo {probs}")
        if versao == "v3":
            check(fs.read_file(
                "Sistema/Configurações/settings.cfg") == b"tema=noite\n"
                and fs.read_file(
                    "Sistema/Aplicativos/calculadora.pia") == b"PIA-CALC"
                and fs.read_file(
                    "Usuário/Documentos/nota.txt") == "olá\n".encode(),
                "conversao v3 preserva preferencias, apps e dados")
            e = fs.resolve("Sistema/Aplicativos/calculadora.pia")
            check(e["flags"] & p.FLAG_SYSTEM and
                  e["owner"] == 0 and e["mode"] & 1,
                  "app convertido: sistema, dono guard, executavel")
        else:
            check(fs.read_file("ola.txt") == b"ola v2\n" and
                  fs.read_file(".lixo/velho.txt") == b"lixo\n",
                  "conversao v2 preserva arquivos e lixeira literal")
        check(fs.login("guard", "qualquer")[0] == "senha-errada"
              and fs.login("guard", "1234")[0] == "trocar-senha",
              f"conversao {versao}: guard 1234 + aviso de troca")
    # v1 manual (so leitura no kernel antigo)
    files = [("ola.txt", b"ola v1\n")]
    img = bytearray(4 * 512)
    struct.pack_into("<8sIIIII", img, 0, b"PIOSFS01", 1, 1, 1, 1, 2)
    img[512:512 + 7] = b"ola.txt"
    struct.pack_into("<II", img, 512 + 32, 7, 2)
    img[1024:1031] = b"ola v1\n"
    fs = p.convert_image(bytes(img), guard_salt=b"c" * 16,
                         guard_iters=50)
    fs.session = dict(GUARD)
    check(fs.read_file("ola.txt") == b"ola v1\n" and
          fs.check_image() == [], "conversao v1->v4 preserva dados")


# ------------------------------------------------------------------
# Assembly fs4.S no Unicorn
# ------------------------------------------------------------------
BASE, MEM = 0x100000, 16 * 1024 * 1024
SENTINEL = BASE + MEM - 0x1000
STUBS = r"""
.section .bss,"aw",@nobits
.align 3
.globl buf1, buf2, out_buf
buf1: .space 65536
buf2: .space 65536
out_buf: .space 65536
.section .text,"ax",@progbits
"""


def build_asm(tmp):
    src = os.path.join(tmp, "t.S")
    with open(src, "w") as f:
        f.write(STUBS)
        for nome in ("fs4.S", "users.S"):
            with open(os.path.join(ROOT, nome)) as g:
                f.write(g.read())
    ld = os.path.join(tmp, "l.ld")
    with open(ld, "w") as f:
        f.write("SECTIONS { . = 0x100000; .text : { *(.text) } "
                ".rodata : { *(.rodata) } .data : { *(.data) } "
                ".bss : { *(.bss) } }")
    obj, elf, binp = (os.path.join(tmp, x)
                      for x in ("t.o", "t.elf", "t.bin"))
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c", src,
                    "-o", obj], check=True)
    subprocess.run(["ld.lld", "-T", ld, obj, "-o", elf], check=True)
    subprocess.run(["ld.lld", "--oformat=binary", "-T", ld, obj,
                    "-o", binp], check=True)
    out = subprocess.run(["nm", elf], capture_output=True, text=True)
    syms = {}
    for line in out.stdout.splitlines():
        parts = line.split()
        if len(parts) == 3:
            syms[parts[2]] = int(parts[0], 16)
    with open(binp, "rb") as f:
        return f.read(), syms


class Asm:
    def __init__(self, code, syms):
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        from unicorn.arm64_const import UC_ARM64_REG_SP
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, code)
        self.syms = syms
        self.uc.reg_write(UC_ARM64_REG_SP, BASE + MEM - 0x10000)

    def call(self, name, *args):
        from unicorn.arm64_const import (
            UC_ARM64_REG_X0, UC_ARM64_REG_X1, UC_ARM64_REG_X2,
            UC_ARM64_REG_X3, UC_ARM64_REG_X4, UC_ARM64_REG_X5,
            UC_ARM64_REG_X30)
        regs = [UC_ARM64_REG_X0, UC_ARM64_REG_X1, UC_ARM64_REG_X2,
                UC_ARM64_REG_X3, UC_ARM64_REG_X4, UC_ARM64_REG_X5]
        for reg, val in zip(regs, args):
            self.uc.reg_write(reg, val & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(UC_ARM64_REG_X30, SENTINEL)
        self.uc.emu_start(self.syms[name], SENTINEL, count=200000000)
        return self.uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF

    def put(self, sym, data):
        self.uc.mem_write(self.syms[sym], data)
        return self.syms[sym]

    def get(self, sym, n):
        return bytes(self.uc.mem_read(self.syms[sym], n))


def test_asm():
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build_asm(tmp)
    a = Asm(code, syms)
    dados = bytes(range(256)) * 20
    a.put("buf1", dados)
    check(a.call("fs4_crc32", a.syms["buf1"], len(dados)) ==
          zlib.crc32(dados) & 0xFFFFFFFF, "asm fs4_crc32 = zlib")
    for msg in (b"", b"abc", b"a" * 55, b"a" * 56, b"a" * 64,
                b"PiOS-ASM" * 100):
        a.put("buf1", msg)
        a.call("fs4_sha256", a.syms["buf1"], len(msg), a.syms["out_buf"])
        check(a.get("out_buf", 32) == hashlib.sha256(msg).digest(),
              f"asm fs4_sha256 len={len(msg)}")
    sal = bytes(range(16))
    a.put("buf1", "senha-ç".encode())
    a.put("buf2", sal)
    a.call("fs4_pass_hash", a.syms["buf1"],
           len("senha-ç".encode()), a.syms["buf2"], 1000,
           a.syms["out_buf"])
    check(a.get("out_buf", 32) ==
          p.hash_password("senha-ç", sal, 1000),
          "asm fs4_pass_hash = modelo Python (sal+iteracoes)")
    # permissoes: matriz completa contra o modelo
    ok = True
    fs_modelo = fresh()
    for papel in (0, 1, 2):
        for dono in (0, 5):
            for modo in (0, p.MODE_FILE, p.MODE_DIR, p.MODE_PRIVATE):
                for flags in (0, 1):
                    for op in (4, 2, 1):
                        asm = a.call("fs4_perm_check", 5, papel, dono,
                                     modo, flags, op)
                        try:
                            fs_modelo.check(dict(owner=dono, mode=modo,
                                          flags=flags), op,
                                     session=dict(uid=5, role=papel,
                                                  name="x"))
                            modelo = 1
                        except p.PermError:
                            modelo = 0
                        ok = ok and asm == modelo
    check(ok, "asm fs4_perm_check = modelo em 144 combinacoes")
    # nomes
    casos = [("a", 1), ("á" * 127 + "a", 1), ("a" * 256, 0),
             (".", 0), ("..", 0), ("a/b", 0), ("", 0),
             ("nome com espaços.txt", 1)]
    ok = True
    for nome, esperado in casos:
        raw = nome.encode()
        a.put("buf1", raw)
        ok = ok and a.call("fs4_name_validate", a.syms["buf1"],
                           len(raw)) == esperado
    for raw in (b"\xff", b"\xc0\x80", b"\xed\xa0\x80", b"\xf4\x90\x80\x80",
                b"a\x01b", "á".encode()[:-1]):
        a.put("buf1", raw)
        ok = ok and a.call("fs4_name_validate", a.syms["buf1"],
                           len(raw)) == 0
    check(ok, "asm fs4_name_validate: 255 B ok, UTF-8 invalido nao")
    # superbloco + diario
    fs = fresh()
    sb = fs.disk.read(0)
    a.put("buf1", sb)
    check(a.call("fs4_super_validate", a.syms["buf1"]) == 1,
          "asm fs4_super_validate aceita superbloco v4")
    mau = bytearray(sb)
    mau[100] ^= 1
    a.put("buf1", bytes(mau))
    check(a.call("fs4_super_validate", a.syms["buf1"]) == 0,
          "asm fs4_super_validate recusa CRC errado")
    # transacao real capturada a meio: interromper apos confirmacao
    fs2 = clone(fs)
    fs2.disk.writes = 0
    # contar escritas ate ao ponto atomico via crash progressivo e
    # procurar um estado com diario confirmado por checkpointar
    achou = False
    for corte in range(1, 30):
        t = clone(fs)
        t.disk.writes = 0
        t.disk.crash_after = corte
        try:
            t.write_file("Usuário/Documentos/j.txt", b"j" * 100)
        except p.Crash:
            pass
        j = t.lay["journal_lba"]
        hdr = t.disk.read(j)
        if hdr[:8] == p.JR_MAGIC:
            n = struct.unpack_from("<I", hdr, 16)[0]
            if 1 <= n <= 256:
                a.put("buf1", hdr)
                a.uc.mem_write(a.syms["buf1"] + 512, t.disk.read(j + 1))
                payload = b"".join(t.disk.read(j + 2 + i)
                                   for i in range(n))
                a.uc.mem_write(a.syms["buf2"], payload)
                a.uc.mem_write(a.syms["out_buf"],
                               t.disk.read(j + 2 + n))
                r = a.call("fs4_journal_valid", a.syms["buf1"],
                           a.syms["buf1"] + 512, a.syms["buf2"], n,
                           a.syms["out_buf"])
                if r == 1:
                    achou = True
                    # adulterar payload -> invalido
                    a.uc.mem_write(a.syms["buf2"], b"\xFF")
                    r2 = a.call("fs4_journal_valid", a.syms["buf1"],
                                a.syms["buf1"] + 512, a.syms["buf2"],
                                n, a.syms["out_buf"])
                    check(r2 == 0, "asm fs4_journal_valid recusa "
                                   "payload adulterado")
                    break
    check(achou, "asm fs4_journal_valid aceita transacao confirmada")


def main():
    test_limites()
    test_permissoes()
    test_journaling()
    test_conversao()
    test_asm()
    print(f"\n{'TODOS OK' if not FAILS else 'FALHAS: ' + str(FAILS)}")
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(main())
