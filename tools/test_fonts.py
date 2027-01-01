#!/usr/bin/env python3
"""Prova das fontes selecionaveis e do instalador TTF/OTF.

Compila um harness minimo que inclui fonts.S exatamente como
o boot fara (depois de gui.S/fs.S), com globais do gui
substituidos e as funcoes fs_* interceptadas no Unicorn por
um sistema de arquivos em memoria (mock na fronteira da API
do PiOSFS; a logica de parse/instalacao/registro e o assembly
real). Nao depende de fonts.S ja estar ligado no boot.S.

Verifica:
  - enumeracao das 10 familias incluidas, mono, estilos
    reais vs sintetizados (italico DejaVu);
  - metricas reais: font_measure de textos tipicos da UI
    nas 10 fontes (12/15/21px) contra tools/fonts_manifest.json
    (avancos hmtx dos subsets), identificando a fonte mais
    larga e a mais estreita p/ as capturas da integracao;
  - layouts nao quebram: font_draw_fit respeita a largura
    maxima em todas as fontes;
  - rasterizacao AA: glifos com acentos (a, c, a-til, euro)
    em todas as familias, alfa e avancos coerentes;
  - instalacao: TTF de exemplo (Caladea, OFL, em /tmp)
    analisada (familia/estilo), instalada em /Sistema/Fontes,
    usada p/ medir/desenhar, fonte da interface pelo nome,
    removida com queda p/ DejaVu Sans; incluidas protegidas;
  - formato nao suportado avisa sem fingir: OTF/CFF -> erro 2
    com mensagem clara, TTC/WOFF -> erro 1; arquivo CFF em
    /Sistema/Fontes fica listado com erro e pode ser removido;
  - cache de glifos (hits) e papeis/tamanho da interface.
Grava uma amostra visual em /tmp/fontes-amostra.png.

Uso: python3 tools/test_fonts.py
"""
import json
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x80000
MEM = 96 * 1024 * 1024
FB = BASE + 48 * 1024 * 1024
SCRATCH = BASE + 56 * 1024 * 1024

HARNESS = r"""
.equ FB_WIDTH, 1024
.equ FB_HEIGHT, 768
.section .text,"ax",@progbits
.globl _start
_start:
    b .
fill_rect:
    ret
fs_read_path:
    ret
fs_write_path:
    ret
fs_mkdir:
    ret
fs_list_path:
    ret
fs_delete_tree:
    ret
.include "fonts.S"
.section .data,"aw",@progbits
.align 3
fb_ptr: .quad 0
fb_pitch: .word 4096
fb_width: .word 1024
fb_height: .word 768
draw_off_x: .word 0
draw_off_y: .word 0
clip_on: .word 0
clip_x0: .word 0
clip_y0: .word 0
clip_x1: .word 0
clip_y1: .word 0
"""

UI_TEXTS = ["Configurações", "Gerenciador de arquivos",
            "Instalar fonte", "Aparência", "Planilha",
            "Apresentações", "Salvar", "Cancelar", "Wi-Fi",
            "Bluetooth", "Armazenamento", "Sobre",
            "Editor de texto", "Música", "Vídeo", "Lixeira",
            "Desenvolvido por tiagoclc"]


def build(tmp):
    src = os.path.join(tmp, "harness.S")
    with open(src, "w") as f:
        f.write(HARNESS)
    obj = os.path.join(tmp, "harness.o")
    elf = os.path.join(tmp, "harness.elf")
    img = os.path.join(tmp, "harness.img")
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                    src, "-o", obj], check=True, cwd=ROOT)
    ld = os.path.join(ROOT, "linker.ld")
    subprocess.run(["ld.lld", "-T", ld, obj, "-o", elf], check=True)
    subprocess.run(["ld.lld", "--oformat=binary", "-T", ld,
                    obj, "-o", img], check=True)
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
    with open(img, "rb") as f:
        return f.read(), syms


class FS:
    """PiOSFS simulado na fronteira fs_* (dict caminho->bytes)."""

    def __init__(self):
        self.files = {}
        self.dirs = {"/", "/Sistema", "/Documentos"}

    def read(self, uc, k):
        path = k.cstr(k.reg(0))
        buf, maxn = k.reg(1), k.reg(2) & 0xFFFFFFFF
        data = self.files.get(path)
        if data is None:
            return -1
        n = min(len(data), maxn)
        uc.mem_write(buf, data[:n])
        return n

    def write(self, uc, k):
        path = k.cstr(k.reg(0))
        buf, n = k.reg(1), k.reg(2) & 0xFFFFFFFF
        parent = path.rsplit("/", 1)[0] or "/"
        if parent not in self.dirs:
            return 1
        self.files[path] = bytes(uc.mem_read(buf, n))
        return 0

    def mkdir(self, uc, k):
        path = k.cstr(k.reg(0))
        if path in self.dirs:
            return -1
        parent = path.rsplit("/", 1)[0] or "/"
        if parent not in self.dirs:
            return -1
        self.dirs.add(path)
        return 1

    def list(self, uc, k):
        path = k.cstr(k.reg(0))
        out, maxn = k.reg(1), k.reg(2) & 0xFFFFFFFF
        if path not in self.dirs:
            return -1
        entries = []
        for d in sorted(self.dirs):
            if d != path and (d.rsplit("/", 1)[0] or "/") == path:
                entries.append((d.rsplit("/", 1)[1], 0, 1))
        for p in sorted(self.files):
            if (p.rsplit("/", 1)[0] or "/") == path:
                entries.append((p.rsplit("/", 1)[1],
                                len(self.files[p]), 0))
        for i, (name, size, typ) in enumerate(entries[:maxn]):
            ent = bytearray(48)
            nb = name.encode()[:31]
            ent[:len(nb)] = nb
            struct.pack_into("<I", ent, 32, size)
            struct.pack_into("<I", ent, 36, i + 1)
            struct.pack_into("<I", ent, 40, typ)
            uc.mem_write(out + i * 48, bytes(ent))
        return min(len(entries), maxn)

    def delete(self, uc, k):
        path = k.cstr(k.reg(0))
        if path in self.files:
            del self.files[path]
            return 0
        return -1


class Kernel:
    def __init__(self, code, syms):
        from unicorn import (Uc, UC_ARCH_ARM64, UC_HOOK_CODE,
                             UC_MODE_LITTLE_ENDIAN)
        from unicorn.arm64_const import UC_ARM64_REG_SP
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, code)
        self.syms = syms
        self.fs = FS()
        self.uc.reg_write(UC_ARM64_REG_SP, BASE + MEM - 0x10000)
        self.uc.mem_write(syms["fb_ptr"], struct.pack("<Q", FB))
        self.hooks = {
            syms["fs_read_path"]: lambda uc: self._ret(
                uc, self.fs.read(uc, self)),
            syms["fs_write_path"]: lambda uc: self._ret(
                uc, self.fs.write(uc, self)),
            syms["fs_mkdir"]: lambda uc: self._ret(
                uc, self.fs.mkdir(uc, self)),
            syms["fs_list_path"]: lambda uc: self._ret(
                uc, self.fs.list(uc, self)),
            syms["fs_delete_tree"]: lambda uc: self._ret(
                uc, self.fs.delete(uc, self)),
        }
        for addr in self.hooks:
            self.uc.hook_add(UC_HOOK_CODE, self._hook,
                             begin=addr, end=addr)
        self.scratch_off = 0

    def _hook(self, uc, address, size, _):
        fn = self.hooks.get(address)
        if fn:
            fn(uc)

    def reg(self, n):
        from unicorn import arm64_const
        return self.uc.reg_read(getattr(arm64_const,
                                        f"UC_ARM64_REG_X{n}"))

    def _ret(self, uc, val):
        from unicorn.arm64_const import (UC_ARM64_REG_PC,
                                         UC_ARM64_REG_X0,
                                         UC_ARM64_REG_X30)
        uc.reg_write(UC_ARM64_REG_X0, val & 0xFFFFFFFFFFFFFFFF)
        uc.reg_write(UC_ARM64_REG_PC, uc.reg_read(UC_ARM64_REG_X30))

    def alloc(self, data):
        addr = SCRATCH + self.scratch_off
        if isinstance(data, str):
            data = data.encode()
        self.uc.mem_write(addr, data)
        self.scratch_off += (len(data) + 15) & ~15
        return addr

    def cstr(self, addr):
        out = bytearray()
        while True:
            b = self.uc.mem_read(addr + len(out), 1)[0]
            if b == 0:
                return out.decode("utf-8", "replace")
            out.append(b)

    def call(self, name, *args):
        from unicorn.arm64_const import (UC_ARM64_REG_PC,
                                         UC_ARM64_REG_X30)
        from unicorn import arm64_const
        for i, a in enumerate(args):
            self.uc.reg_write(getattr(arm64_const,
                                      f"UC_ARM64_REG_X{i}"),
                              a & 0xFFFFFFFFFFFFFFFF)
        sentinel = BASE + MEM - 0x1000
        self.uc.reg_write(UC_ARM64_REG_X30, sentinel)
        self.uc.emu_start(self.syms[name], sentinel,
                          count=200_000_000)
        return self.reg(0) & 0xFFFFFFFF

    def call_s(self, name, *args):
        v = self.call(name, *args)
        return v - 2**32 if v >= 2**31 else v

    def word(self, name):
        return struct.unpack(
            "<I", self.uc.mem_read(self.syms[name], 4))[0]


def expected_measure(manifest, fam, style, size, text):
    """Replica exata da aritmetica do assembly."""
    charset = manifest["charset"]
    idx = {c: i for i, c in enumerate(charset)}
    styles = fam["styles"]
    si = style
    if styles[si] is None:
        si = 1 if style == 3 else 0
    m = styles[si]
    total256 = 0
    for ch in text:
        adv = m["adv"][idx[ord(ch)]]
        v = adv * size * 256
        v += m["upem"] // 2
        total256 += v // m["upem"]
    return (total256 + 128) // 256


def main():
    fails = []

    def check(cond, msg):
        print(("OK   " if cond else "FALHA ") + msg)
        if not cond:
            fails.append(msg)

    manifest = json.load(open(os.path.join(
        ROOT, "tools", "fonts_manifest.json")))
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
        print(f"harness: {len(code)} bytes (inclui fonts_data.inc)")
        k = Kernel(code, syms)

        # --- enumeracao ---
        n = k.call("font_count")
        check(n == 10, f"font_count inicial = 10 ({n})")
        names = [k.cstr(k.call("font_name", i)) for i in range(n)]
        print("     familias:", ", ".join(names))
        check(names == [f["name"] for f in manifest["families"]],
              "nomes das 10 familias conferem com o manifesto")
        check(k.call("font_is_mono", 5) == 1 and
              k.call("font_is_mono", 0) == 0,
              "mono: DejaVu Sans Mono sim, DejaVu Sans nao")
        check(k.call("font_has_style", 0, 2) == 1,
              "italico DejaVu Sans = sintetizado (1)")
        check(k.call("font_has_style", 1, 3) == 2,
              "negrito-italico Carlito = real (2)")
        check(k.call("font_has_style", 4, 2) == 1,
              "italico DejaVu Serif = sintetizado (1)")

        # --- metricas reais vs manifesto ---
        totals = {}
        bad = 0
        for fid, fam in enumerate(manifest["families"]):
            totals[fid] = 0
            for size, style in ((12, 0), (15, 0), (15, 1),
                                (15, 2), (15, 3), (21, 1)):
                for text in UI_TEXTS:
                    got = k.call("font_measure", k.alloc(text + "\0"),
                                 fid, size, style)
                    exp = expected_measure(manifest, fam, style,
                                           size, text)
                    if got != exp:
                        bad += 1
                        if bad <= 5:
                            print(f"     medida difere: {fam['name']} "
                                  f"{size}px estilo{style} {text!r} "
                                  f"asm={got} esperado={exp}")
                    if size == 15 and style == 0:
                        totals[fid] += got
        check(bad == 0,
              f"font_measure == metricas hmtx em "
              f"{10 * 6 * len(UI_TEXTS)} medicoes ({bad} diferencas)")
        widest = max(totals, key=totals.get)
        narrowest = min(totals, key=totals.get)
        print(f"     mais larga (15px): {names[widest]} "
              f"(soma UI {totals[widest]}px)")
        print(f"     mais estreita (15px): {names[narrowest]} "
              f"(soma UI {totals[narrowest]}px)")
        for fid in range(10):
            print(f"       {names[fid]:20s} soma={totals[fid]}px "
                  f"'Configurações'="
                  f"{k.call('font_measure', k.alloc('Configurações\0'), fid, 15, 0)}px")

        # --- layouts: font_draw_fit nao passa da largura ---
        bad = 0
        for fid in range(10):
            for maxw in (90, 130, 220):
                w = k.call("font_draw_fit", 10, 10,
                           k.alloc("Gerenciador de arquivos\0"),
                           0x101E24, fid, 15, 0, maxw)
                if w > maxw:
                    bad += 1
        check(bad == 0,
              "font_draw_fit respeita 90/130/220px nas 10 fontes")

        # --- raster AA com acentos ---
        bad = 0
        for fid, fam in enumerate(manifest["families"]):
            for ch in "Aáçãé€":
                buf = k.alloc(bytes(4096))
                w = k.call("font_render_glyph", fid, 21, 0, ord(ch),
                           buf, 4096)
                h = k.reg(1) & 0xFFFFFFFF
                adv256 = k.reg(2) & 0xFFFFFFFF
                alpha = bytes(k.uc.mem_read(buf, w * h)) if w * h else b""
                exp = expected_measure(manifest, fam, 0, 21, ch)
                if not (w > 0 and h > 0 and alpha and
                        max(alpha) > 200 and
                        abs((adv256 + 128) // 256 - exp) <= 1):
                    bad += 1
                    print(f"     glifo mau: {fam['name']} {ch!r} "
                          f"w={w} h={h} adv256={adv256}")
        check(bad == 0,
              "glifos A/á/ç/ã/é/€ rasterizados (AA) nas 10 fontes")

        # --- cache ---
        stats = k.alloc(bytes(16))
        k.call("font_cache_stats", stats)
        hits, misses = struct.unpack(
            "<II", k.uc.mem_read(stats, 8))
        check(hits > 0 and misses > 0,
              f"cache de glifos: hits={hits} misses={misses}")

        # --- interface: familia + tamanho + papeis ---
        check(k.call_s("font_ui_set_by_name",
                       k.alloc("Carlito\0")) == 1,
              "font_ui_set_by_name(Carlito) = 1")
        k.call("font_ui_set_size", 17)
        check(k.call("font_ui_size_get") == 17,
              "tamanho da interface = 17")
        ws = [k.call(f"font_width_ui_{r}",
                     k.alloc("Configurações\0"))
              for r in ("small", "body", "title")]
        check(ws[0] < ws[1] < ws[2],
              f"papeis pequeno/corpo/titulo crescem: {ws}")
        lhs = [k.call("font_ui_line_height", r) for r in range(3)]
        check(all(v > 0 for v in lhs) and lhs[0] < lhs[2],
              f"alturas de linha dos papeis: {lhs}")
        k.call("font_ui_set_size", 15)
        k.call("font_ui_set", 0)

        # --- instalacao TTF de exemplo ---
        example = os.path.join(ROOT, "files-exemplo",
                               "Caladea-Regular.ttf")
        if not os.path.exists(example):
            check(False, f"TTF de exemplo em falta: {example}")
            data = b""
        else:
            data = open(example, "rb").read()
        k.fs.files["/Documentos/Caladea-Regular.ttf"] = data
        info = k.alloc(bytes(128))
        err = k.call("font_install_info",
                     k.alloc("/Documentos/Caladea-Regular.ttf\0"),
                     info)
        raw = bytes(k.uc.mem_read(info, 128))
        family = raw[:48].split(b"\0")[0].decode()
        style = raw[48:80].split(b"\0")[0].decode()
        check(err == 0 and family == "Caladea" and
              style == "Regular",
              f"dialogo le familia/estilo da fonte: "
              f"{family!r}/{style!r} (erro {err})")
        check(k.call("font_count") == 10,
              "analisar nao instala (continua 10)")
        new_id = k.call_s("font_install_file",
                          k.alloc("/Documentos/Caladea-Regular.ttf\0"))
        check(new_id == 10 and k.call("font_count") == 11,
              f"instalada com id {new_id}, total 11")
        check("/Sistema/Fontes/Caladea-Regular.ttf" in k.fs.files,
              "arquivo copiado para /Sistema/Fontes")
        check(k.cstr(k.call("font_name", 10)) == "Caladea" and
              k.call("font_is_installed", 10) == 1 and
              k.call("font_is_installed", 0) == 0,
              "enumeracao distingue instalada vs incluida")
        w_inst = k.call("font_measure",
                        k.alloc("Apresentações çãé\0"), 10, 15, 0)
        check(w_inst > 0,
              f"fonte instalada mede texto com acentos: {w_inst}px")
        buf = k.alloc(bytes(4096))
        w = k.call("font_render_glyph", 10, 21, 0, ord("á"),
                   buf, 4096)
        h = k.reg(1) & 0xFFFFFFFF
        check(w > 0 and h > 0,
              f"glifo á da instalada rasterizado {w}x{h}")
        check(k.call_s("font_ui_set_by_name",
                       k.alloc("Caladea\0")) == 10,
              "fonte da interface pode ser a instalada")
        k.call("font_scan_installed")
        check(k.call("font_ui_get") == 10 and
              k.call("font_count") == 11,
              "re-varredura preserva instalada e fonte da UI")
        check(k.call_s("font_remove_installed", 0) == -9,
              "remover incluida/padrao e recusado (-9)")
        check(k.call_s("font_remove_installed", 10) == 0 and
              k.call("font_count") == 10,
              "remover instalada funciona")
        check(k.call("font_ui_get") == 0,
              "UI volta a DejaVu Sans apos remover a sua fonte")

        # --- CFF/TTC/WOFF: erro claro, sem fingir ---
        def fake_sfnt(tag, tables):
            out = bytearray()
            out += tag + struct.pack(">HHHH", len(tables), 0, 0, 0)
            off = 12 + 16 * len(tables)
            body = bytearray()
            for t, payload in tables:
                out += t + struct.pack(">III", 0, off, len(payload))
                body += payload
                off += len(payload)
            return bytes(out + body)

        cff = fake_sfnt(b"OTTO", [(b"CFF ", b"\x01\x00\x04\x02")])
        info = k.alloc(bytes(128))
        err = k.call("font_parse_info", k.alloc(cff), len(cff), info)
        msg = k.cstr(k.call("font_error_str", err))
        check(err == 2 and "CFF" in msg,
              f"OTF/CFF -> erro 2 com mensagem: {msg[:60]}...")
        for tag, nome in ((b"ttcf", "TTC"), (b"wOFF", "WOFF")):
            err = k.call("font_parse_info",
                         k.alloc(tag + bytes(64)), 68, info)
            check(err == 1, f"{nome} -> erro 1 (nao suportado)")
        k.fs.files["/Documentos/Falsa.otf"] = cff
        r = k.call_s("font_install_file",
                     k.alloc("/Documentos/Falsa.otf\0"))
        check(r == -2 and
              "/Sistema/Fontes/Falsa.otf" not in k.fs.files,
              "instalar CFF recusado (-2), nada copiado")
        # CFF ja em /Sistema/Fontes: listado com erro, removivel
        k.fs.dirs.add("/Sistema/Fontes")
        k.fs.files["/Sistema/Fontes/Falsa.otf"] = cff
        k.call("font_scan_installed")
        check(k.call("font_count") == 11 and
              k.call("font_entry_error", 10) == 2,
              "CFF em /Sistema/Fontes listado com erro 2")
        check(k.call_s("font_remove_installed", 10) == 0,
              "entrada CFF pode ser removida")

        # --- instalada negrito: estilo real + sintese ---
        bold = open("/usr/share/fonts/truetype/noto/"
                    "NotoSans-Bold.ttf", "rb").read()
        k.fs.files["/Documentos/NotoSans-Bold.ttf"] = bold
        bid = k.call_s("font_install_file",
                       k.alloc("/Documentos/NotoSans-Bold.ttf\0"))
        check(bid == 10 and k.call("font_has_style", 10, 1) == 2
              and k.call("font_has_style", 10, 3) == 1,
              "instalada Bold: negrito real, italico sintetizado")
        buf = k.alloc(bytes(8192))
        w = k.call("font_render_glyph", 10, 28, 3, ord("R"),
                   buf, 8192)
        check(w > 0, "negrito-italico sintetizado rasteriza")
        k.call_s("font_remove_installed", 10)
        check(k.call("font_measure", k.alloc("Configurações\0"),
                     1, 8, 0) > 0 and
              k.call("font_measure", k.alloc("Configurações\0"),
                     1, 64, 0) > 300,
              "tamanhos extremos 8px e 64px medem")

        # --- amostra visual (mais larga/estreita + seletor) ---
        k.uc.mem_write(FB, bytes(1024 * 768 * 4))
        # fundo papel
        px = struct.pack("<I", 0x00F2EDE3)
        k.uc.mem_write(FB, px * (1024 * 768))
        y = 16
        for fid in (widest, narrowest, 1, 3):
            k.call("font_draw", 16, y,
                   k.alloc(f"{names[fid]}: Configurações, "
                           f"Apresentações, çãé €\0"),
                   0x101E24, fid, 21, 0)
            y += 34
        k.call("font_draw_selector", 16, y + 8, 520, 1, 0, 10)
        try:
            from PIL import Image
            raw = bytes(k.uc.mem_read(FB, 1024 * 768 * 4))
            img = Image.frombytes("RGBA", (1024, 768), raw, "raw",
                                  "BGRA")
            img.convert("RGB").save("/tmp/fontes-amostra.png")
            print("     amostra: /tmp/fontes-amostra.png")
        except Exception as e:
            print(f"     amostra nao gravada: {e}")

    print("FALHOU: " + ", ".join(fails) if fails
          else "Fontes: enumeracao, metricas, raster, "
               "instalacao e erros OK.")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
