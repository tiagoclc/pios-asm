#!/usr/bin/env python3
"""Verifica o PiOSFS v4 ligado ao kernel (fs.S+fs4.S) no Unicorn.

Compila fs.S com stubs minimos e um disco em memoria
(sd_read_blocks/sd_write_blocks sobre disk_buf), mete MBR +
imagem real do tools/mkfs.py (v4 organizado) e chama a API
assembly: montar, listar arvore, criar pasta/ficheiro dentro,
renomear, mover, apagar recursivo, lixeira Sistema/Lixeira,
fragmentacao (extents), nome de 255 bytes, profundidade 32,
espaco usado/livre u64, breadcrumb, recuperacao do diario
(confirmado reaplica, rasgado descarta) e recusa de formatos
antigos (v1/v2/v3). No fim extrai a
particao do disco em memoria e corre o fsck do mkfs.py.

Nao prova SD/QEMU/hardware (o QEMU nao tem o SD no controlador
certo para este caminho): prova a logica do PiOSFS.

Uso: python3 tools/test_fs.py
Requer: clang, ld.lld, unicorn.
"""
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
MEM = 128 * 1024 * 1024
SENTINEL = BASE + MEM - 0x1000
PART2_LBA = 4096
DISK_BYTES = 16 * 1024 * 1024

STUBS = r"""
.section .text,"ax",@progbits
.globl sd_read_blocks, sd_write_blocks, sd_flush, print_string, print_dec
.globl putc, strcmp, disk_buf, sector_buf, part2_lba
.globl part2_sectors, line_buffer, arg1, arg2, data_buf, out_buf
sd_read_blocks:
    ldr x3, =disk_buf
    lsl x0, x0, #9
    add x3, x3, x0
    lsl w1, w1, #9
1:  cbz w1, 2f
    ldrb w4, [x3], #1
    strb w4, [x2], #1
    sub w1, w1, #1
    b 1b
2:  mov w0, #0
    ret
sd_write_blocks:
    ldr x3, =disk_buf
    lsl x0, x0, #9
    add x3, x3, x0
    lsl w1, w1, #9
1:  cbz w1, 2f
    ldrb w4, [x2], #1
    strb w4, [x3], #1
    sub w1, w1, #1
    b 1b
2:  mov w0, #0
    ret
sd_flush:
    mov w0, #0
    ret
print_string:
print_dec:
putc:
    ret
strcmp:
1:  ldrb w2, [x0], #1
    ldrb w3, [x1], #1
    cmp w2, w3
    b.ne 2f
    cbnz w2, 1b
    mov w0, #0
    ret
2:  mov w0, #1
    ret
.section .bss,"aw",@nobits
.align 3
sector_buf: .space 512
line_buffer: .space 512
part2_lba: .word 0
part2_sectors: .word 0
arg1: .space 1024
arg2: .space 1024
data_buf: .space 1048576
out_buf: .space 65536
path_buf: .space 1024
disk_buf: .space 16777216
.section .text,"ax",@progbits

// sessao guard p/ permissoes (utilizadores v0.8): estes
// testes exercitam fs/pia/files como guard; a matriz de
// permissoes/ocultacao prova-se em tools/test_session.py.
.section .text,"ax",@progbits
.globl users_perm_path, users_home_path, users_is_admin
.globl session_uid, session_role, session_name
users_perm_path:
    mov w0, #1
    ret
.globl fs_immutable_path
fs_immutable_path:
    mov w0, #0
    ret
users_is_admin:
    mov w0, #1
    ret
users_home_path:
    adr x1, 1f
2:  ldrb w2, [x1], #1
    strb w2, [x0], #1
    cbnz w2, 2b
    ret
1:  .asciz "Usuario"
.section .data,"aw",@progbits
.align 3
session_uid: .word 0
session_role: .word 2
session_name: .asciz "guard"
    .space 24
.section .text,"ax",@progbits
"""

LINKER = """
ENTRY(fs_mount)
SECTIONS { . = 0x100000;
  .text : { *(.text) } .rodata : { *(.rodata) }
  .data : { *(.data) } .bss : { *(.bss) } }
"""


def build(tmp):
    src = os.path.join(tmp, "test.S")
    with open(src, "w") as f:
        f.write(STUBS)
        for nome in ("fs4.S", "fs.S"):
            with open(os.path.join(ROOT, nome)) as g:
                f.write(g.read())
    ld = os.path.join(tmp, "link.ld")
    with open(ld, "w") as f:
        f.write(LINKER)
    obj = os.path.join(tmp, "test.o")
    elf = os.path.join(tmp, "test.elf")
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c", src,
                    "-o", obj], check=True)
    subprocess.run(["ld.lld", "-T", ld, obj, "-o", elf], check=True)
    import shutil
    nm = shutil.which("llvm-nm") or shutil.which("nm")
    out = subprocess.run([nm, elf], capture_output=True, text=True)
    syms = {}
    for line in out.stdout.splitlines():
        parts = line.split()
        if len(parts) == 3:
            syms[parts[2]] = int(parts[0], 16)
    binp = os.path.join(tmp, "test.bin")
    subprocess.run(["ld.lld", "--oformat=binary", "-T", ld, obj,
                    "-o", binp], check=True)
    with open(binp, "rb") as f:
        return f.read(), syms


def mkfs_image(tmp, name, extra):
    img = os.path.join(tmp, name)
    subprocess.run([sys.executable, os.path.join(ROOT, "tools/mkfs.py"),
                    os.path.join(ROOT, "files-exemplo"), img] + extra,
                   check=True, capture_output=True)
    with open(img, "rb") as f:
        return f.read()


def make_disk(piosfs):
    disk = bytearray(DISK_BYTES)
    ent = 446 + 16
    disk[ent + 4] = 0x83
    struct.pack_into("<I", disk, ent + 8, PART2_LBA)
    struct.pack_into("<I", disk, ent + 12, len(piosfs) // 512)
    disk[510] = 0x55
    disk[511] = 0xAA
    disk[PART2_LBA * 512:PART2_LBA * 512 + len(piosfs)] = piosfs
    return bytes(disk)



def make_old_image(magic):
    img = bytearray(4 * 512)
    img[0:8] = magic
    return bytes(img)


class FS:
    def __init__(self, code, syms):
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, code)
        self.syms = syms
        from unicorn.arm64_const import UC_ARM64_REG_SP
        self.uc.reg_write(UC_ARM64_REG_SP, BASE + MEM - 0x10000)

    def load_disk(self, piosfs):
        self.uc.mem_write(self.syms["disk_buf"], make_disk(piosfs))
        self.piosfs_len = len(piosfs)

    def extract_piosfs(self):
        return bytes(self.uc.mem_read(
            self.syms["disk_buf"] + PART2_LBA * 512, self.piosfs_len))

    def call(self, name, x0=0, x1=0, x2=0, x3=0):
        from unicorn.arm64_const import (
            UC_ARM64_REG_X0, UC_ARM64_REG_X1, UC_ARM64_REG_X2,
            UC_ARM64_REG_X3, UC_ARM64_REG_X30)
        for reg, val in ((UC_ARM64_REG_X0, x0), (UC_ARM64_REG_X1, x1),
                         (UC_ARM64_REG_X2, x2), (UC_ARM64_REG_X3, x3)):
            self.uc.reg_write(reg, val & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(UC_ARM64_REG_X30, SENTINEL)
        self.uc.emu_start(self.syms[name], SENTINEL,
                          count=100000000)
        return struct.unpack(
            "<i", struct.pack("<I", self.uc.reg_read(
                UC_ARM64_REG_X0) & 0xFFFFFFFF))[0]

    def word(self, name):
        return struct.unpack("<i", self.uc.mem_read(
            self.syms[name], 4))[0]

    def put_str(self, sym, s):
        self.uc.mem_write(self.syms[sym], s.encode() + b"\0")
        return self.syms[sym]

    def path(self, s, sym="arg1"):
        return self.put_str(sym, s)

    def resolve(self, p):
        return self.call("fs_resolve_path", self.path(p))

    def list_dir(self, dir_id):
        n = self.call("fs_list_dir", dir_id, self.syms["out_buf"], 64)
        if n < 0:
            return n, []
        out = []
        for i in range(n):
            raw = self.uc.mem_read(self.syms["out_buf"] + i * 288, 288)
            name = raw[:256].split(b"\0")[0].decode()
            size = struct.unpack_from("<Q", raw, 256)[0]
            eid, typ, parent = struct.unpack_from("<IIi", raw, 264)
            out.append(dict(name=name, size=size, id=eid, type=typ,
                            parent=parent))
        return n, out

    def list_path(self, p):
        return self.list_dir(self.resolve(p))

    def read(self, p, maxlen=1048576, strict=True):
        fn = "fs_read_path" if strict else "fs_read_file"
        n = self.call(fn, self.path(p), self.syms["data_buf"], maxlen)
        if n < 0:
            return n, b""
        return n, bytes(self.uc.mem_read(self.syms["data_buf"], n))

    def write(self, p, data):
        self.uc.mem_write(self.syms["data_buf"], data)
        return self.call("fs_write_file", self.path(p),
                         self.syms["data_buf"], len(data))

    def space(self):
        r = self.call("fs_space_info", self.syms["out_buf"])
        if r != 0:
            return r, None
        raw = self.uc.mem_read(self.syms["out_buf"], 64)
        total, used, free = struct.unpack_from("<QQQ", raw, 0)
        entries, max_entries, version, block = \
            struct.unpack_from("<IIII", raw, 24)
        free_blocks, total_blocks = struct.unpack_from("<QQ", raw, 40)
        return r, dict(total=total, used=used, free=free,
                       entries=entries, max_entries=max_entries,
                       version=version, block=block,
                       free_blocks=free_blocks,
                       total_blocks=total_blocks)

    def path_of(self, eid):
        n = self.call("fs_path_of", eid, self.syms["out_buf"], 1024)
        if n < 0:
            return n, ""
        return n, bytes(self.uc.mem_read(
            self.syms["out_buf"], n)).decode()


def main():
    fails = []

    def check(cond, msg):
        print(("OK  " if cond else "FALHA ") + msg)
        if not cond:
            fails.append(msg)

    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
        v4 = mkfs_image(tmp, "v4.img", ["--size-mb", "8"])
        fs = FS(code, syms)

        # ---------- v4: arvore de exemplos ----------
        fs.load_disk(v4)
        check(fs.call("fs_mount") == 0 and fs.word("fs_version") == 4,
              "v4 montado (versao 4)")
        n, root = fs.list_dir(0)
        names = {e["name"]: e for e in root}
        check({"Sistema", "Usuário"} <= set(names),
              f"raiz organizada: {sorted(names)}")
        check(all(names[d]["type"] == 1 for d in
                  ("Sistema", "Usuário")),
              "pastas sao tipo=1")
        _, docs = fs.list_path("Usuário/Documentos")
        check({e["name"] for e in docs}
              == {"folha.csv", "leia-me.txt", "nota.txt",
                  "ola.txt", "slides.prs", "sobre.txt"},
              f"Usuário/Documentos/: {[e['name'] for e in docs]}")
        _, mus = fs.list_path("Usuário/Músicas")
        check({e["name"] for e in mus}
              == {"escala.mid", "exemplo.aac", "exemplo.m4a",
                  "tema.mid", "teste.flac", "teste.mp3",
                  "teste.wav"}, "Músicas/ completa")
        _, vids = fs.list_path("Usuário/Vídeos")
        check({e["name"] for e in vids}
              == {"video.avi", "video.h264", "video.mp4"},
              "Vídeos/ completa (MJPEG + H.264 MP4/Annex B)")
        n, data = fs.read("Usuário/Documentos/folha.csv")
        with open(os.path.join(ROOT, "files-exemplo/folha.csv"),
                  "rb") as f:
            check(data == f.read(), "ler Documentos/folha.csv exacto")
        r, sp = fs.space()
        # 47 entradas: as 46 anteriores + Sistema/Firmware/
        # (pasta do firmware Wi-Fi, v0.12; vazia sem
        # --firmware-wifi, mas sempre criada por mkfs.py)
        check(r == 0 and sp["total"] == sp["used"] + sp["free"]
              and sp["version"] == 4 and sp["max_entries"] == 1024
              and sp["entries"] == 47
              and sp["total"] == 8 * 1024 * 1024,
              f"espaco coerente: {sp}")

        # ---------- criar pasta + ficheiro dentro ----------
        proj = fs.call("fs_mkdir", fs.path("Usuário/Documentos/Projetos"))
        check(proj > 0, f"mkdir Documentos/Projetos id={proj}")
        check(fs.call("fs_mkdir", fs.path("Usuário/Documentos/Projetos")) < 0
              and fs.word("fs_last_error") == 3,
              "mkdir duplicado falha (erro 3 ja existe)")
        check(fs.write("Usuário/Documentos/Projetos/plano.txt",
                       b"plano v4\n" * 200) == 0,
              "escrever ficheiro dentro da pasta")
        n, data = fs.read("Usuário/Documentos/Projetos/plano.txt")
        check(data == b"plano v4\n" * 200, "reler ficheiro aninhado")
        check(fs.write("SemPasta/x.txt", b"x") != 0,
              "escrever sem pasta pai falha")
        fid = fs.resolve("Usuário/Documentos/Projetos/plano.txt")
        n, pth = fs.path_of(fid)
        check(pth == "/Usuário/Documentos/Projetos/plano.txt",
              f"breadcrumb fs_path_of: {pth}")
        check(fs.call("fs_parent_of", fid) == proj,
              "fs_parent_of aponta para Projetos")
        check(fs.resolve("Usuário/Documentos/Projetos/../folha.csv")
              == fs.resolve("Usuário/Documentos/folha.csv"),
              "caminho com .. resolve")

        # ---------- renomear / mover ----------
        check(fs.call("fs_move",
                      fs.path("Usuário/Documentos/Projetos/plano.txt"),
                      fs.path("Usuário/Documentos/Projetos/plano-final.txt",
                              "arg2")) == 0,
              "renomear ficheiro (fs_move mesma pasta)")
        check(fs.call("fs_move",
                      fs.path("Usuário/Documentos/Projetos/plano-final.txt"),
                      fs.path("Usuário/Documentos/plano-final.txt",
                              "arg2")) == 0,
              "mover ficheiro entre pastas")
        check(fs.read("Usuário/Documentos/plano-final.txt")[1]
              == b"plano v4\n" * 200, "conteudo apos mover")
        check(fs.call("fs_move", fs.path("Usuário/Documentos"),
                      fs.path("Usuário/Documentos/Projetos/Docs",
                              "arg2")) < 0
              and fs.word("fs_last_error") == 9,
              "mover pasta para dentro de si falha (erro 9)")
        check(fs.call("fs_move", fs.path("Usuário/Documentos/Projetos"),
                      fs.path("Usuário/Documentos/Trabalhos", "arg2")) == 0,
              "renomear pasta")
        check(fs.resolve("Usuário/Documentos/Trabalhos") > 0,
              "pasta renomeada resolve pelo caminho novo")

        # ---------- fragmentacao: extents ----------
        pat = lambda c, n: bytes((c + i) % 251 for i in range(n))
        check(fs.write("a.bin", pat(1, 100000)) == 0, "frag: a.bin")
        check(fs.write("b.bin", pat(2, 100000)) == 0, "frag: b.bin")
        check(fs.write("c.bin", pat(3, 100000)) == 0, "frag: c.bin")
        check(fs.call("fs_delete_file", fs.path("b.bin")) == 0,
              "frag: apagar b.bin (buraco no meio)")
        check(fs.write("d.bin", pat(4, 150000)) == 0,
              "frag: d.bin 150KB atravessa o buraco (sem contiguo)")
        n, data = fs.read("d.bin")
        check(data == pat(4, 150000), "frag: d.bin relido exacto")
        n, data = fs.read("c.bin")
        check(data == pat(3, 100000), "frag: c.bin intacto")
        # sobrescrever a crescer e a encolher
        check(fs.write("d.bin", pat(5, 200000)) == 0
              and fs.read("d.bin")[1] == pat(5, 200000),
              "sobrescrever a crescer")
        check(fs.write("d.bin", b"curto\n") == 0
              and fs.read("d.bin")[1] == b"curto\n",
              "sobrescrever a encolher")
        check(fs.write("vazio.txt", b"") == 0
              and fs.read("vazio.txt") == (0, b""),
              "ficheiro vazio (0 blocos)")

        # ---------- copia bloco a bloco (sem limite 512KB) ----------
        check(fs.write("grande.bin", pat(7, 700000)) == 0,
              "copia: grande.bin 700KB")
        check(fs.call("fs_copy_path", fs.path("grande.bin"),
                      fs.path("Usuário/Documentos/copia-grande.bin",
                              "arg2")) == 0,
              "fs_copy_path 700KB entre pastas")
        check(fs.read("Usuário/Documentos/copia-grande.bin")[1]
              == pat(7, 700000), "copia relida exacta")
        check(fs.call("fs_copy_path", fs.path("grande.bin"),
                      fs.path("Usuário/Documentos/copia-grande.bin",
                              "arg2")) < 0
              and fs.word("fs_last_error") == 3,
              "copia p/ destino existente falha (erro 3)")
        check(fs.call("fs_delete_file", fs.path("grande.bin")) == 0
              and fs.call("fs_delete_file",
                          fs.path("Usuário/Documentos/copia-grande.bin")) == 0,
              "copia: limpar grandes")

        # ---------- legado: raiz, fallback, lixeira antiga ----------
        check(fs.write("settings.cfg", b"volume=70\n") == 0
              and fs.read("settings.cfg", strict=False)[1]
              == b"volume=70\n", "legado settings.cfg na raiz")
        n, data = fs.read("teste.flac", strict=False)
        check(n == 61958, "legado fs_read_file acha nome base "
                          "em Usuário/Músicas/ (fallback media)")
        check(fs.call("fs_rename_file", fs.path("Usuário/Documentos/ola.txt"),
                      fs.path("Sistema/Lixeira/ola.txt", "arg2")) == 0,
              "legado rename p/ .lixo/ola.txt (pasta real)")
        _, lixo = fs.list_path("Sistema/Lixeira")
        check([e["name"] for e in lixo] == ["ola.txt"],
              "lixeira contem ola.txt")
        check(fs.call("fs_rename_file", fs.path("Sistema/Lixeira/ola.txt"),
                      fs.path("Usuário/Documentos/ola.txt", "arg2")) == 0,
              "restaurar da lixeira")

        # ---------- fs_trash_path com colisao ----------
        check(fs.call("fs_trash_path", fs.path("Usuário/Documentos/ola.txt")) == 0,
              "fs_trash_path ola.txt")
        check(fs.write("Usuário/Documentos/ola.txt", b"outro ola\n") == 0,
              "recriar ola.txt")
        check(fs.call("fs_trash_path", fs.path("Usuário/Documentos/ola.txt")) == 0,
              "fs_trash_path outra vez (colisao)")
        _, lixo = fs.list_path("Sistema/Lixeira")
        check({e["name"] for e in lixo}
              == {"ola.txt", "ola.txt-2"},
              f"colisao ganha sufixo: {[e['name'] for e in lixo]}")
        check(fs.call("fs_delete_tree", fs.path("Sistema/Lixeira")) < 0,
              "apagar a propria .lixo recusado")
        for e in lixo:
            fs.call("fs_delete_tree_id", e["id"])
        _, lixo = fs.list_path("Sistema/Lixeira")
        check(lixo == [], "esvaziar lixeira filho a filho")

        # ---------- apagar pasta recursivo + espaco ----------
        check(fs.write("Usuário/Documentos/Trabalhos/fundo.txt",
                       pat(7, 50000)) == 0, "preparar subarvore")
        _, sp0 = fs.space()
        check(fs.call("fs_delete_tree",
                      fs.path("Usuário/Documentos/Trabalhos")) == 0,
              "apagar pasta com conteudo (recursivo)")
        check(fs.resolve("Usuário/Documentos/Trabalhos") < 0
              and fs.resolve("Usuário/Documentos/Trabalhos/fundo.txt") < 0,
              "subarvore desapareceu")
        _, sp1 = fs.space()
        check(sp1["free"] > sp0["free"]
              and sp1["entries"] < sp0["entries"] + 1,
              f"espaco libertado: livre {sp0['free']} -> "
              f"{sp1['free']}")

        # ---------- profundidade ----------
        deep = ""
        ok_depth = True
        for i in range(32):
            deep = f"{deep}/n{i}" if deep else f"n{i}"
            if fs.call("fs_mkdir", fs.path(deep)) < 0:
                ok_depth = False
        check(ok_depth, "32 niveis de pastas")
        check(fs.call("fs_mkdir", fs.path(deep + "/n32")) < 0,
              "33o nivel recusado")
        check(fs.call("fs_delete_tree", fs.path("n0")) == 0,
              "apagar arvore profunda")

        # ---------- nome de 255 bytes UTF-8 ----------
        nome255 = "á" * 127 + "a"
        check(len(nome255.encode()) == 255
              and fs.write(f"Usuário/Documentos/{nome255}",
                           b"255!") == 0
              and fs.read(f"Usuário/Documentos/{nome255}")[1] == b"255!",
              "nome de 255 bytes UTF-8 escreve e relê")
        check(fs.write("Usuário/Documentos/" + "a" * 256, b"x") != 0,
              "nome de 256 bytes recusado")

        # fsck da imagem v4 depois de todas as operacoes asm
        img_path = os.path.join(tmp, "depois-v4.img")
        with open(img_path, "wb") as f:
            f.write(fs.extract_piosfs())
        r = subprocess.run(
            [sys.executable, os.path.join(ROOT, "tools/mkfs.py"),
             "--check", img_path], capture_output=True, text=True)
        check(r.returncode == 0,
              "fsck mkfs.py OK apos operacoes v4"
              + ("" if r.returncode == 0 else ": " + r.stdout))

        # ---------- formatos antigos recusados ----------
        for magic in (b"PIOSFS01", b"PIOSFS02", b"PIOSFS03"):
            fs.load_disk(make_old_image(magic))
            check(fs.call("fs_mount") == 2,
                  f"{magic.decode()} recusado (so v4 atual)")

        # ---------- diario: confirmado reaplica, rasgado nao ----
        sys.path.insert(0, os.path.join(ROOT, "tools"))
        import piosfs4 as p4
        base = p4.build_v4({"doc.txt": b"antes"}, 16384)
        img = bytearray(base.disk.image())
        lay = base.lay
        # transacao manual: renomear doc.txt -> novo.txt na
        # entrada (slot do doc) + superblocos seq+1
        ent = base.resolve("doc.txt")
        slot = ent["id"] - 1
        novo = bytearray(img[(lay["table_lba"] + slot) * 512:
                             (lay["table_lba"] + slot + 1) * 512])
        novo[:256] = b"novo.txt" + bytes(248)
        sb = bytearray(img[:512])
        seq = struct.unpack_from("<Q", sb, 72)[0] + 1
        struct.pack_into("<Q", sb, 72, seq)
        struct.pack_into("<I", sb, 88, 0)
        import zlib
        struct.pack_into("<I", sb, 88, zlib.crc32(bytes(sb)) & 0xFFFFFFFF)
        alvos = [lay["table_lba"] + slot, 0, 1]
        payload = [bytes(novo), bytes(sb), bytes(sb)]
        hdr = bytearray(512)
        hdr[:8] = b"PIOSJR04"
        struct.pack_into("<QII", hdr, 8, seq, 3, 1)
        tgt = bytearray(512)
        for i, a in enumerate(alvos):
            struct.pack_into("<Q", tgt, i * 8, a)
        crc = zlib.crc32(bytes(hdr) + bytes(tgt) +
                         b"".join(payload)) & 0xFFFFFFFF
        commit = bytearray(512)
        commit[:8] = b"PIOSJC04"
        struct.pack_into("<QI", commit, 8, seq, crc)
        jl = lay["journal_lba"]
        def por(im, lba, dados):
            im[lba * 512:(lba + 1) * 512] = dados
        img2 = bytearray(img)
        for i, p in enumerate(payload):
            por(img2, jl + 2 + i, p)
        por(img2, jl + 1, bytes(tgt))
        por(img2, jl, bytes(hdr))
        por(img2, jl + 2 + 3, bytes(commit))
        fs.load_disk(bytes(img2))
        check(fs.call("fs_mount") == 0
              and fs.resolve("novo.txt") > 0
              and fs.resolve("doc.txt") < 0,
              "diario confirmado reaplicado na montagem")
        # rasgado: confirmacao com CRC errado nao aplica
        img3 = bytearray(img2)
        commit[16] ^= 0xFF
        por(img3, jl + 2 + 3, bytes(commit))
        fs.load_disk(bytes(img3))
        check(fs.call("fs_mount") == 0
              and fs.resolve("doc.txt") > 0
              and fs.resolve("novo.txt") < 0,
              "diario rasgado descartado na montagem")

    print("RESULTADO:", "PASS" if not fails else f"{len(fails)} falhas")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
