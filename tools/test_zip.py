#!/usr/bin/env python3
"""Provas de zip.S no Unicorn, contra zipfile/zlib do Python.

Nos dois sentidos:
  - zip_deflate (asm) -> zlib decompress cru; razao e bound.
  - zlib compress cru (niveis 0/1/6/9, estrategias, stored/
    fixo/dinamico) -> zip_inflate (asm); truncamentos e
    corrupcoes tem de dar erro, nunca crash/hang.
  - zip_create (asm) -> zipfile le (store/deflate, pasta,
    vazio, UTF-8, fallback store, determinismo).
  - zipfile escreve (comentario, extra, data descriptor,
    lixo prefixado) -> zip_count/info/find/extract (asm).
  - ZIPs hostis/corrompidos a mao: "../", absoluto, CRC mau,
    metodo 99, encriptado, ZIP64, local != central, tamanhos
    mentirosos, zip-bomb com teto de saida.
  - zip_crc32 e zip_name_safe contra tabelas de casos.

Uso: python3 tools/test_zip.py
Requer: clang, ld.lld, unicorn.
Desenvolvido por tiagoclc
"""
import io
import os
import random
import struct
import subprocess
import sys
import tempfile
import zipfile
import zlib

sys.path.insert(0, os.path.join(os.path.dirname(
    os.path.dirname(os.path.abspath(__file__))), "..", ".pios-pylibs"))
try:
    from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
    from unicorn import arm64_const as C
except ImportError:
    sys.path.insert(0, os.path.expanduser("~/workspace/.pios-pylibs"))
    from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
    from unicorn import arm64_const as C

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
MEM = 16 * 1024 * 1024
SENTINEL = BASE + MEM - 0x1000
IN = BASE + 6 * 1024 * 1024
OUT = BASE + 8 * 1024 * 1024
TMP = BASE + 10 * 1024 * 1024
STACK = BASE + 15 * 1024 * 1024
FAILS = []


def check(cond, msg):
    print(("OK   " if cond else "FALHA ") + msg)
    if not cond:
        FAILS.append(msg)


def build(tmp):
    src = os.path.join(tmp, "t.S")
    with open(src, "w") as f:
        f.write('.section .text,"ax",@progbits\n.globl _start\n'
                '_start: ret\n')
        with open(os.path.join(ROOT, "zip.S")) as g:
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
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, code)
        self.syms = syms
        self.uc.reg_write(C.UC_ARM64_REG_SP, STACK)

    def call(self, name, *args):
        regs = [C.UC_ARM64_REG_X0, C.UC_ARM64_REG_X1, C.UC_ARM64_REG_X2,
                C.UC_ARM64_REG_X3, C.UC_ARM64_REG_X4, C.UC_ARM64_REG_X5,
                C.UC_ARM64_REG_X6, C.UC_ARM64_REG_X7]
        for reg, val in zip(regs, args):
            self.uc.reg_write(reg, val & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(C.UC_ARM64_REG_X30, SENTINEL)
        self.uc.reg_write(C.UC_ARM64_REG_SP, STACK)
        self.uc.emu_start(self.syms[name], SENTINEL, count=300000000)
        v = self.uc.reg_read(C.UC_ARM64_REG_X0)
        return v - (1 << 64) if v >= (1 << 63) else v

    def put(self, addr, data):
        self.uc.mem_write(addr, data)
        return addr

    def get(self, addr, n):
        return bytes(self.uc.mem_read(addr, n))

    def needed(self):
        return struct.unpack("<Q", self.get(self.syms["zip_needed"], 8))[0]


def bound_create(entries):
    """entries: lista de (nome_bytes, dados_len, metodo)"""
    total = 22
    for nome, dlen, metodo in entries:
        total += 76 + 2 * len(nome) + dlen
        if metodo == 8 and dlen and not nome.endswith(b"/"):
            total += dlen // 8 + 16
    return total


def asm_create(a, entries, cap=None):
    """entries: lista de (nome_bytes, dados_bytes, metodo).
    Devolve (ret, zip_bytes_ou_None)."""
    bump = TMP
    structs = b""
    for nome, dados, metodo in entries:
        nome_ptr = a.put(bump, nome)
        bump += (len(nome) + 15) & ~15
        dados_ptr = a.put(bump, dados) if dados else 0
        bump += (len(dados) + 15) & ~15
        structs += struct.pack("<QQQQII", nome_ptr, len(nome),
                               dados_ptr, len(dados), metodo, 0)
    ent_ptr = a.put(bump, structs)
    if cap is None:
        cap = bound_create([(n, len(d), m) for n, d, m in entries])
    a.put(OUT + cap, b"\xAA" * 64)          # guarda anti-transbordo
    ret = a.call("zip_create", ent_ptr, len(entries), OUT, cap)
    guarda_ok = a.get(OUT + cap, 64) == b"\xAA" * 64
    if not guarda_ok:
        check(False, "zip_create escreveu alem de dst_cap")
    return ret, (a.get(OUT, ret) if ret >= 0 else None)


def asm_extract(a, zbytes, idx, cap):
    a.put(IN, zbytes)
    a.put(OUT + cap, b"\xAA" * 64)
    ret = a.call("zip_extract", IN, len(zbytes), idx, OUT, cap)
    if a.get(OUT + cap, 64) != b"\xAA" * 64:
        check(False, "zip_extract escreveu alem de dst_cap")
    return ret, (a.get(OUT, ret) if ret >= 0 else None)


def main():
    rng = random.Random(20270102)
    texto = (b"O PiOS-ASM e um sistema operativo em assembly "
             b"AArch64 para Raspberry Pi. ") * 1500     # ~117 KiB
    aleatorio = bytes(rng.randrange(256) for _ in range(65536))
    estruturado = b"".join(
        b"linha %06d: valor=%d estado=ok\n" % (i, i * 7 % 1000)
        for i in range(6000))                          # ~210 KiB

    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
    a = Asm(code, syms)

    # ---------- CRC32 ----------
    for dados in (b"", b"123456789", b"a", texto, aleatorio):
        a.put(IN, dados)
        got = a.call("zip_crc32", IN, len(dados)) & 0xFFFFFFFF
        check(got == zlib.crc32(dados) & 0xFFFFFFFF,
              "crc32 len=%d" % len(dados))

    # ---------- nome seguro ----------
    seguros = [b"a.txt", b"pasta/ficheiro.txt", b"pasta/", b".hidden",
               b"a..b", b"a/.hidden/b", b"nome com espacos.txt",
               "çãõ.txt".encode(), b"a" * 512, b"a/b/c/d.bin"]
    inseguros = [b"", b"/abs", b"../x", b"a/../b", b"a/..", b"..",
                 b".", b"a/./b", b"a//b", b"//a", b"a\\b", b"C:/x",
                 b"C:x", b"a\x00b", b"a\x01b", b"a" * 513, b"/",
                 b"a//", b"pasta/../..", b"./x"]
    for nome in seguros:
        a.put(IN, nome)
        check(a.call("zip_name_safe", IN, len(nome)) == 1,
              "nome seguro %r" % nome[:30])
    for nome in inseguros:
        a.put(IN, nome)
        check(a.call("zip_name_safe", IN, len(nome)) == 0,
              "nome inseguro %r" % nome[:30])

    # ---------- deflate asm -> zlib ----------
    casos = [b"", b"x", b"a" * 1000, texto, aleatorio, estruturado,
             bytes(range(256)) * 256,
             b"padrao!" + aleatorio[:40000] + b"padrao!" * 100,
             b"abc" + b"\x00" * 32765 + b"abc" + b"z" * 500]
    for dados in casos:
        a.put(IN, dados)
        bnd = a.call("zip_deflate_bound", len(dados))
        check(bnd == len(dados) + len(dados) // 8 + 16,
              "deflate_bound len=%d" % len(dados))
        ret = a.call("zip_deflate", IN, len(dados), OUT, bnd - 1)
        check(ret == -2 and a.needed() == bnd,
              "deflate cap curto -> -2/needed len=%d" % len(dados))
        ret = a.call("zip_deflate", IN, len(dados), OUT, bnd)
        comp = a.get(OUT, ret) if ret >= 0 else b""
        ok = ret >= 0 and zlib.decompress(comp, -15) == dados
        check(ok, "deflate->zlib len=%d comp=%d" % (len(dados), ret))
    # razao em texto repetitivo e zeros
    a.put(IN, texto)
    ret = a.call("zip_deflate", IN, len(texto), OUT,
                 len(texto) + len(texto) // 8 + 16)
    check(0 < ret < len(texto) // 20,
          "deflate texto %d -> %d (<5%%)" % (len(texto), ret))
    zeros = b"\x00" * 100000
    a.put(IN, zeros)
    ret = a.call("zip_deflate", IN, len(zeros), OUT,
                 len(zeros) + len(zeros) // 8 + 16)
    check(0 < ret < len(zeros) // 100,
          "deflate zeros %d -> %d (<1%%)" % (len(zeros), ret))
    check(a.call("zip_deflate", 0, 10, OUT, 100) == -1,
          "deflate src nulo -> -1")
    check(a.call("zip_deflate", IN, 10, 0, 100) == -1,
          "deflate dst nulo -> -1")

    # ---------- inflate asm <- zlib ----------
    for nivel in (0, 1, 6, 9):
        for dados in (b"", b"x", texto, aleatorio, estruturado):
            co = zlib.compressobj(nivel, zlib.DEFLATED, -15)
            comp = co.compress(dados) + co.flush()
            a.put(IN, comp)
            ret = a.call("zip_inflate", IN, len(comp), OUT,
                         max(len(dados), 1))
            ok = ret == len(dados) and a.get(OUT, ret) == dados
            check(ok, "zlib nivel %d -> inflate len=%d"
                  % (nivel, len(dados)))
    for estrategia in (zlib.Z_FILTERED, zlib.Z_HUFFMAN_ONLY,
                       zlib.Z_RLE, zlib.Z_FIXED):
        co = zlib.compressobj(6, zlib.DEFLATED, -15, 8, estrategia)
        comp = co.compress(estruturado) + co.flush()
        a.put(IN, comp)
        ret = a.call("zip_inflate", IN, len(comp), OUT, len(estruturado))
        check(ret == len(estruturado)
              and a.get(OUT, ret) == estruturado,
              "zlib estrategia %d -> inflate" % estrategia)
    # stored multi-bloco (nivel 0, >64 KiB)
    co = zlib.compressobj(0, zlib.DEFLATED, -15)
    comp = co.compress(aleatorio * 4) + co.flush()
    a.put(IN, comp)
    ret = a.call("zip_inflate", IN, len(comp), OUT, len(aleatorio) * 4)
    check(ret == len(aleatorio) * 4
          and a.get(OUT, ret) == aleatorio * 4,
          "inflate stored multi-bloco")
    # erros de inflate
    co = zlib.compressobj(9, zlib.DEFLATED, -15)
    comp = co.compress(texto) + co.flush()
    a.put(IN, comp)
    ret = a.call("zip_inflate", IN, len(comp), OUT, 1000)
    check(ret == -2 and a.needed() == 1001,
          "inflate dst pequeno -> -2/needed")
    a.put(IN, b"\xff\xff\xff\xff")
    check(a.call("zip_inflate", IN, 4, OUT, 100) == -3,
          "inflate BTYPE reservado -> -3")
    check(a.call("zip_inflate", 0, 4, OUT, 100) == -1,
          "inflate src nulo -> -1")
    # todos os prefixos proprios de um fluxo dinamico: erro
    maus = 0
    for corte in range(len(comp)):
        a.put(IN, comp[:corte])
        if a.call("zip_inflate", IN, corte, OUT, len(texto)) >= 0:
            maus += 1
    check(maus == 0, "inflate truncado em %d cortes -> sempre erro"
          % len(comp))
    # distancia alem do produzido (bloco fixo feito a mao):
    # BFINAL=1 BTYPE=01, literal 'A', match len=3 dist=2, EOB
    bits = []

    def mete(valor, n, inverter=False):
        seq = [(valor >> i) & 1 for i in range(n)]
        bits.extend(reversed(seq) if inverter else seq)

    def lit_fixo(simbolo):
        if simbolo < 144:
            mete(0x30 + simbolo, 8, True)
        elif simbolo < 256:
            mete(0x190 + simbolo - 144, 9, True)
        elif simbolo < 280:
            mete(simbolo - 256, 7, True)
        else:
            mete(0xC0 + simbolo - 280, 8, True)

    mete(1, 1)
    mete(1, 2)
    lit_fixo(ord("A"))
    lit_fixo(257)                    # comprimento 3
    mete(1, 5, True)                 # distancia simbolo 1 -> dist 2
    lit_fixo(256)
    fluxo = bytearray()
    for i in range(0, len(bits), 8):
        byte = 0
        for j, bit in enumerate(bits[i:i + 8]):
            byte |= bit << j
        fluxo.append(byte)
    a.put(IN, bytes(fluxo))
    check(a.call("zip_inflate", IN, len(fluxo), OUT, 100) == -3,
          "inflate distancia alem do inicio -> -3")
    # roundtrip asm->asm
    a.put(IN, estruturado)
    ret = a.call("zip_deflate", IN, len(estruturado), OUT,
                 len(estruturado) + len(estruturado) // 8 + 16)
    comp = a.get(OUT, ret)
    a.put(IN, comp)
    ret = a.call("zip_inflate", IN, len(comp), OUT, len(estruturado))
    check(ret == len(estruturado) and a.get(OUT, ret) == estruturado,
          "deflate->inflate asm roundtrip")

    # ---------- zip_create asm -> zipfile ----------
    entradas = [(b"ola.txt", b"Ola, Pombal!\n", 0),
                (b"texto.txt", texto, 8),
                (b"vazio.bin", b"", 8),
                (b"pasta/", b"", 0),
                (b"pasta/dentro.bin", aleatorio, 8),
                ("çãõ-utf8.txt".encode(), estruturado, 8),
                (b"cru.bin", aleatorio[:1000], 0)]
    ret, zbytes = asm_create(a, entradas)
    check(ret > 0, "zip_create ok (%d bytes)" % ret)
    zf = zipfile.ZipFile(io.BytesIO(zbytes))
    check(zf.testzip() is None, "zipfile testzip do ZIP asm")
    check(zf.namelist() == [n.decode() for n, _, _ in entradas],
          "zipfile namelist do ZIP asm")
    for nome, dados, _ in entradas:
        if nome.endswith(b"/"):
            continue
        check(zf.read(nome.decode()) == dados,
              "zipfile le %s" % nome.decode())
    infos = {i.filename: i for i in zf.infolist()}
    check(infos["texto.txt"].compress_type == zipfile.ZIP_DEFLATED,
          "texto ficou deflate")
    check(infos["pasta/dentro.bin"].compress_type
          == zipfile.ZIP_STORED,
          "aleatorio caiu p/ store (fallback)")
    check(infos["pasta/"].is_dir(), "entrada de pasta e diretorio")
    check(infos["ola.txt"].date_time == (1980, 1, 1, 0, 0, 0),
          "data DOS fixa 1980-01-01")
    check(infos["çãõ-utf8.txt"].flag_bits & 0x800, "flag UTF-8")
    ret2, zbytes2 = asm_create(a, entradas)
    check(zbytes2 == zbytes, "zip_create deterministico")
    # ZIP vazio
    ret, zbytes = asm_create(a, [])
    check(ret == 22
          and zipfile.ZipFile(io.BytesIO(zbytes)).namelist() == [],
          "zip_create vazio (22 B)")
    # erros de create
    ret, _ = asm_create(a, [(b"../evil", b"x", 0)])
    check(ret == -5, "create nome ../ -> -5")
    ret, _ = asm_create(a, [(b"/abs", b"x", 0)])
    check(ret == -5, "create nome absoluto -> -5")
    ret, _ = asm_create(a, [(b"a.txt", b"x", 9)])
    check(ret == -1, "create metodo 9 -> -1")
    ret, _ = asm_create(a, [(b"pasta/", b"dados", 0)])
    check(ret == -1, "create pasta com dados -> -1")
    bnd = bound_create([(n, len(d), m) for n, d, m in entradas])
    ret, _ = asm_create(a, entradas, cap=bnd - 1)
    check(ret == -2 and a.needed() == bnd,
          "create cap curto -> -2/needed=%d" % bnd)
    check(a.call("zip_create", TMP, 8193, OUT, 100) == -8,
          "create count 8193 -> -8")

    # ---------- zipfile -> asm ----------
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as zf:
        zf.writestr("ola.txt", b"Ola!\n",
                    compress_type=zipfile.ZIP_STORED)
        zf.writestr("texto.txt", texto,
                    compress_type=zipfile.ZIP_DEFLATED)
        zf.writestr("pasta/", b"")
        zf.writestr("pasta/bin.dat", aleatorio,
                    compress_type=zipfile.ZIP_DEFLATED)
        zi = zipfile.ZipInfo("com-extra.txt")
        zi.extra = struct.pack("<HH", 0x5455, 5) + b"\x01\x00\x00\x00\x00"
        zi.compress_type = zipfile.ZIP_DEFLATED
        zf.writestr(zi, estruturado)
        zf.comment = b"comentario do arquivo"
    zbytes = buf.getvalue()
    a.put(IN, zbytes)
    check(a.call("zip_count", IN, len(zbytes)) == 5,
          "zip_count de ZIP do zipfile (com comentario)")
    esperado = [("ola.txt", b"Ola!\n"), ("texto.txt", texto),
                ("pasta/", b""), ("pasta/bin.dat", aleatorio),
                ("com-extra.txt", estruturado)]
    zf = zipfile.ZipFile(io.BytesIO(zbytes))
    for idx, (nome, dados) in enumerate(esperado):
        a.put(IN, zbytes)
        info_ptr = TMP
        ret = a.call("zip_entry_info", IN, len(zbytes), idx, info_ptr)
        raw = a.get(info_ptr, 64)
        nome_ptr, nome_len = struct.unpack_from("<QQ", raw, 0)
        metodo, flags, crc = struct.unpack_from("<III", raw, 16)
        comp_sz, uncomp_sz = struct.unpack_from("<QQ", raw, 32)
        py = zf.infolist()[idx]
        ok = (ret == 0 and a.get(nome_ptr, nome_len) == nome.encode()
              and metodo == py.compress_type and crc == py.CRC
              and comp_sz == py.compress_size
              and uncomp_sz == py.file_size)
        check(ok, "zip_entry_info[%d] %s" % (idx, nome))
        ret, dados_out = asm_extract(a, zbytes, idx, max(len(dados), 1))
        check(ret == len(dados) and dados_out == dados,
              "zip_extract[%d] %s" % (idx, nome))
    a.put(IN, zbytes)
    nome = b"pasta/bin.dat"
    a.put(TMP, nome)
    check(a.call("zip_find", IN, len(zbytes), TMP, len(nome)) == 3,
          "zip_find existente")
    a.put(TMP, b"nao-existe.txt")
    check(a.call("zip_find", IN, len(zbytes), TMP, 14) == -4,
          "zip_find ausente -> -4")
    ret, _ = asm_extract(a, zbytes, 1, 1000)
    check(ret == -2 and a.needed() == len(texto),
          "extract cap curto -> -2/needed=uncomp")
    ret, _ = asm_extract(a, zbytes, 99, 1000)
    check(ret == -4, "extract indice fora -> -4")

    # data descriptor (escrita em stream nao-seekavel)
    class SemSeek(io.RawIOBase):
        def __init__(self):
            self.dados = bytearray()

        def write(self, b):
            self.dados += b
            return len(b)

        def seekable(self):
            return False

    ss = SemSeek()
    with zipfile.ZipFile(ss, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("fluxo.txt", texto)
    zdd = bytes(ss.dados)
    ret, dados_out = asm_extract(a, zdd, 0, len(texto))
    check(ret == len(texto) and dados_out == texto,
          "extract com data descriptor")
    # lixo prefixado (self-extracting)
    zpre = b"lixo prefixado nao-zip!" + zbytes
    a.put(IN, zpre)
    check(a.call("zip_count", IN, len(zpre)) == 5,
          "zip_count com lixo prefixado")
    ret, dados_out = asm_extract(a, zpre, 1, len(texto))
    check(ret == len(texto) and dados_out == texto,
          "extract com lixo prefixado")

    # ---------- hostil / corrompido ----------
    for nome in ("../evil.txt", "/abs.txt", "a/../../b.txt"):
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as zf:
            zf.writestr(nome, b"mau")
        ret, _ = asm_extract(a, buf.getvalue(), 0, 100)
        check(ret == -5, "extract nome hostil %r -> -5" % nome)

    def zip_simples():
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as zf:
            zf.writestr("a.txt", b"conteudo de teste 12345",
                        compress_type=zipfile.ZIP_STORED)
        return bytearray(buf.getvalue())

    z = zip_simples()
    z[35] ^= 0xFF                       # byte dos dados (store)
    ret, _ = asm_extract(a, bytes(z), 0, 100)
    check(ret == -7, "extract CRC mau -> -7")

    z = zip_simples()
    cd = z.find(b"PK\x01\x02")
    struct.pack_into("<H", z, 8, 99)            # metodo local
    struct.pack_into("<H", z, cd + 10, 99)      # metodo central
    ret, _ = asm_extract(a, bytes(z), 0, 100)
    check(ret == -6, "extract metodo 99 -> -6")

    z = zip_simples()
    struct.pack_into("<H", z, cd + 8, 0x0001)   # flag encriptado
    ret, _ = asm_extract(a, bytes(z), 0, 100)
    check(ret == -6, "extract encriptado -> -6")

    z = zip_simples()
    struct.pack_into("<I", z, cd + 20, 0xFFFFFFFF)  # comp ZIP64
    a.put(IN, bytes(z))
    ret = a.call("zip_entry_info", IN, len(z), 0, TMP) & 0xFFFFFFFF
    check(ret == (-6) & 0xFFFFFFFF, "info ZIP64 -> -6 (w0)")
    ret, _ = asm_extract(a, bytes(z), 0, 100)
    check(ret == -6, "extract ZIP64 -> -6")

    z = zip_simples()
    z[30] = ord("X")                    # nome local != central
    ret, _ = asm_extract(a, bytes(z), 0, 100)
    check(ret == -3, "extract local != central -> -3")

    z = zip_simples()
    struct.pack_into("<I", z, cd + 24, 10)      # uncomp mentiroso
    ret, _ = asm_extract(a, bytes(z), 0, 100)
    check(ret == -3, "extract uncomp mentiroso (store) -> -3")

    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("t.txt", texto)
    z = bytearray(buf.getvalue())
    cd = z.find(b"PK\x01\x02")
    struct.pack_into("<I", z, cd + 24, len(texto) - 1)
    ret, _ = asm_extract(a, bytes(z), 0, len(texto))
    check(ret == -3, "extract uncomp mentiroso (deflate) -> -3")

    # zip-bomb: 10 MiB de zeros, teto de 1 MiB
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("bomba.bin", b"\x00" * (10 * 1024 * 1024))
    ret, _ = asm_extract(a, buf.getvalue(), 0, 1024 * 1024)
    check(ret == -2 and a.needed() == 10 * 1024 * 1024,
          "extract zip-bomb com teto -> -2/needed")

    for mau, rotulo in ((b"", "vazio"), (b"isto nao e zip", "lixo"),
                        (zbytes[:len(zbytes) - 10], "truncado")):
        a.put(IN, mau)
        check(a.call("zip_count", IN, len(mau)) == -3,
              "zip_count %s -> -3" % rotulo)

    # roundtrip asm create -> asm extract
    ret, zbytes = asm_create(a, entradas)
    for idx, (nome, dados, _) in enumerate(entradas):
        ret, dados_out = asm_extract(a, zbytes, idx, max(len(dados), 1))
        check(ret == len(dados) and dados_out == dados,
              "roundtrip asm %s" % nome.decode())

    print()
    if FAILS:
        print("%d FALHAS:" % len(FAILS))
        for f in FAILS:
            print(" -", f)
        return 1
    print("TODOS OS TESTES PASSARAM")
    return 0


if __name__ == "__main__":
    sys.exit(main())
