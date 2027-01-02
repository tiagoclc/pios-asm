#!/usr/bin/env python3
"""Constroi os pacotes .pia dos aplicativos de fabrica.

Todos os aplicativos padrao sao assembly AArch64 e usam
so a API publica (docs/PIA.md). Os migrados tem fonte
propria nesta pasta; os que ainda usam um modulo interno
do sistema partilham interno.S (o pacote e real e
desinstalavel; abrir pela gaveta/Configuracoes abre o
modulo interno -- ver docs/PIA.md).

Uso:
  python3 factory-apps/build_factory_apps.py
      Gera factory-apps/pacotes/<slug>.pia (19 pacotes).
  python3 factory-apps/build_factory_apps.py --check
      Verifica que os pacotes gravados sao os que as
      fontes atuais geram (sem escrever nada).

Desenvolvido por tiagoclc
"""
import argparse
import importlib.util
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
AQUI = os.path.join(ROOT, "factory-apps")
PACOTES = os.path.join(AQUI, "pacotes")
VERSAO = "0.13"
AUTOR = "tiagoclc"

spec = importlib.util.spec_from_file_location(
    "make_pia", os.path.join(ROOT, "tools/make_pia.py"))
make_pia = importlib.util.module_from_spec(spec)
spec.loader.exec_module(make_pia)

# id, nome, slug, fonte (None=interno.S), tipo, protegido,
# descricao, cor escura, cor clara, glifo
# tipo: "pia" = codigo .pia real; "interno" = modulo interno
APPS = [
    (0, "Terminal", "terminal", None, "interno", False,
     "Terminal do sistema", 0x0E4A5A, 0x1B7A8C, "term"),
    (1, "Editor de Texto", "editor", "editor.S", "pia", False,
     "Editor de texto simples", 0x1E7A4F, 0x35A468, "E"),
    (2, "Calendário", "calendario", None, "interno", False,
     "Calendário mensal", 0x7A3E6E, 0xA35C93, "31"),
    (3, "Calculadora", "calculadora", "calculadora.S", "pia", False,
     "Calculadora de inteiros", 0xC05A1E, 0xE88B3A, "="),
    (4, "Relógio", "relogio", None, "interno", False,
     "Relógio analógico e digital", 0x20508A, 0x3A74B8, "relogio"),
    (5, "Campo Minado", "campo-minado", "campo-minado.S", "pia", False,
     "Jogo Campo Minado 9x9", 0xA93424, 0xD94F3D, "mina"),
    (6, "Monitor de Recursos", "monitor", None, "interno", False,
     "Monitor de recursos do sistema", 0x145A5E, 0x2E8A8E, "barras"),
    (7, "MIDI", "midi", None, "interno", False,
     "Leitor e piano MIDI", 0x5A2E7A, 0x8E5AA3, "M"),
    (8, "Imagens", "imagens", None, "interno", False,
     "Visualizador de imagens", 0x1E6E7A, 0x35A4BC, "imagem"),
    (9, "Música", "musica", None, "interno", False,
     "Leitor de música", 0xA32E5E, 0xD95E8E, "nota"),
    (10, "E-mail", "email", None, "interno", False,
     "Correio eletrónico", 0x20508A, 0x3A74B8, "carta"),
    (11, "Vídeo", "video", None, "interno", False,
     "Leitor de vídeo", 0x7A1E2E, 0xB93A4D, "play"),
    (12, "Planilha", "planilha", None, "interno", False,
     "Folha de cálculo", 0x1E7A4F, 0x35A468, "grelha"),
    (13, "Apresentações", "apresentacoes", None, "interno", False,
     "Apresentações de slides", 0xB96A1E, 0xE8A83A, "slide"),
    (14, "3D", "tres-d", "tres-d.S", "pia", False,
     "Cubo 3D rotativo", 0x2E3A7A, 0x5E6EA3, "cubo"),
    (15, "Gerenciador de arquivos", "arquivos", None, "interno", True,
     "Gerenciador de arquivos", 0x2E6E8E, 0x5E9EB8, "pasta"),
    (16, "Lixeira", "lixeira", None, "interno", True,
     "Lixeira do sistema", 0x5A5A5A, 0x8A8A8A, "lixo"),
    (17, "Configurações", "configuracoes", None, "interno", True,
     "Configurações do sistema", 0x334A52, 0x5F7A8A, "engrenagem"),
    (18, "Navegador", "navegador", None, "interno", False,
     "Navegador web (HTTP/HTTPS, CSS e JavaScript)",
     0x0E5A7A, 0x35A4BC, "globo"),
]

# Fonte 5x7 minima para glifos de letra/digito.
FONTE = {
    "E": ["11111", "10000", "11110", "10000", "10000", "10000", "11111"],
    "M": ["10001", "11011", "10101", "10101", "10001", "10001", "10001"],
    "P": ["11110", "10001", "10001", "11110", "10000", "10000", "10000"],
    "i": ["00100", "00000", "01100", "00100", "00100", "00100", "01110"],
    "3": ["11110", "00001", "00001", "01110", "00001", "00001", "11110"],
    "1": ["00100", "01100", "00100", "00100", "00100", "00100", "01110"],
    "=": ["00000", "00000", "11111", "00000", "11111", "00000", "00000"],
    ">": ["10000", "01000", "00100", "00010", "00100", "01000", "10000"],
    "_": ["00000", "00000", "00000", "00000", "00000", "00000", "11111"],
}


def _mistura(c1, c2, t):
    return tuple(round(a + (b - a) * t) for a, b in zip(c1, c2))


def icone(app):
    """Icone 32x32 ARGB: squircle (raio 22,4%), gradiente
    vertical cor clara->escura e glifo branco simples."""
    _id, _nome, _slug, _fonte, _tipo, _prot, _desc, esc, cla, glifo = app
    w = h = 32
    px = [[0] * w for _ in range(h)]
    ce = ((esc >> 16) & 255, (esc >> 8) & 255, esc & 255)
    cc = ((cla >> 16) & 255, (cla >> 8) & 255, cla & 255)
    r = 7.17                      # 22,4% de 32
    for y in range(h):
        for x in range(w):
            cx = min(x, w - 1 - x)
            cy = min(y, h - 1 - y)
            if cx < r and cy < r and \
                    (r - cx) ** 2 + (r - cy) ** 2 > r * r:
                continue          # fora do squircle: transparente
            cor = _mistura(cc, ce, y / (h - 1))
            px[y][x] = 0xFF000000 | (cor[0] << 16) | (cor[1] << 8) | cor[2]

    def por(x, y, cor=0xFFFFFFFF):
        if 0 <= x < w and 0 <= y < h and px[y][x]:
            px[y][x] = cor

    def ret(x, y, rw, rh, cor=0xFFFFFFFF):
        for yy in range(y, y + rh):
            for xx in range(x, x + rw):
                por(xx, yy, cor)

    def circulo(cx, cy, raio, cor=0xFFFFFFFF):
        for yy in range(cy - raio, cy + raio + 1):
            for xx in range(cx - raio, cx + raio + 1):
                if (xx - cx) ** 2 + (yy - cy) ** 2 <= raio * raio:
                    por(xx, yy, cor)

    def linha(x0, y0, x1, y1, cor=0xFFFFFFFF):
        n = max(abs(x1 - x0), abs(y1 - y0), 1)
        for i in range(n + 1):
            por(round(x0 + (x1 - x0) * i / n),
                round(y0 + (y1 - y0) * i / n), cor)

    def texto(s, escala=2):
        tw = len(s) * 6 * escala - escala
        x0 = (w - tw) // 2
        y0 = (h - 7 * escala) // 2
        for ci, ch in enumerate(s):
            for ry, linha_bits in enumerate(FONTE[ch]):
                for rx, bit in enumerate(linha_bits):
                    if bit == "1":
                        ret(x0 + (ci * 6 + rx) * escala,
                            y0 + ry * escala, escala, escala)

    if glifo == "term":
        texto(">_")
    elif glifo == "pi":
        texto("Pi")
    elif glifo in ("E", "M", "31", "="):
        texto(glifo)
    elif glifo == "relogio":
        circulo(16, 16, 10)
        circulo(16, 16, 8, 0xFF000000 | esc)
        linha(16, 16, 16, 10)
        linha(16, 16, 20, 18)
    elif glifo == "mina":
        for dx, dy in [(0, -11), (0, 11), (-11, 0), (11, 0),
                       (-8, -8), (8, 8), (-8, 8), (8, -8)]:
            linha(16, 16, 16 + dx, 16 + dy)
        circulo(16, 16, 7, 0xFF17323B)
        circulo(13, 13, 2)
    elif glifo == "barras":
        for i, alt in enumerate((7, 12, 17)):
            ret(8 + i * 6, 24 - alt, 4, alt)
    elif glifo == "imagem":
        circulo(11, 11, 3, 0xFFFFC65C)
        for x in range(6, 27):
            topo = 24 - abs(x - 13)
            ret(x, topo, 1, 25 - topo)
    elif glifo == "nota":
        ret(18, 7, 3, 14)
        ret(18, 7, 7, 4)
        circulo(14, 22, 4)
    elif glifo == "carta":
        ret(6, 10, 20, 13)
        linha(6, 10, 16, 18, 0xFF000000 | esc)
        linha(26, 10, 16, 18, 0xFF000000 | esc)
    elif glifo == "balao":
        ret(7, 8, 18, 13)
        for i in range(5):
            ret(11 + i, 21 + i, 5 - i, 1)
        for i in range(3):
            circulo(12 + i * 4, 14, 1, 0xFF000000 | esc)
    elif glifo == "play":
        for i in range(14):
            ret(11 + i, 9 + i // 2, 1, 14 - i)
    elif glifo == "ondas":
        for i, alt in enumerate((6, 12, 18, 12, 6)):
            ret(7 + i * 4, 16 - alt // 2, 2, alt)
    elif glifo == "grelha":
        ret(7, 7, 18, 18)
        for i in (13, 19):
            ret(i, 7, 1, 18, 0xFF000000 | esc)
            ret(7, i, 18, 1, 0xFF000000 | esc)
    elif glifo == "slide":
        ret(6, 8, 20, 14)
        for i in range(7):
            ret(13 + i, 11 + i // 2, 1, 7 - i)
        ret(14, 24, 4, 3)
    elif glifo == "cubo":
        for (x0, y0, x1, y1) in [
                (9, 12, 16, 7), (16, 7, 23, 12), (23, 12, 23, 21),
                (23, 21, 16, 26), (16, 26, 9, 21), (9, 21, 9, 12),
                (9, 12, 16, 17), (16, 17, 23, 12), (16, 17, 16, 26)]:
            linha(x0, y0, x1, y1)
            linha(x0, y0 + 1, x1, y1 + 1)
    elif glifo == "pasta":
        ret(6, 11, 9, 4)
        ret(6, 14, 20, 11, 0xFFFFC65C)
    elif glifo == "lixo":
        ret(9, 10, 14, 3)
        ret(11, 13, 10, 12)
        ret(14, 7, 4, 3)
        for x in (14, 17):
            ret(x, 15, 1, 8, 0xFF000000 | esc)
    elif glifo == "globo":
        circulo(16, 16, 11)
        circulo(16, 16, 9, 0xFFBFE3F2)
        for yy in (11, 16, 21):
            linha(7, yy, 25, yy, 0xFF0E5A7A)
        for xx in (11, 16, 21):
            linha(xx, 7, xx, 25, 0xFF0E5A7A)
        circulo(16, 16, 2, 0xFFE88B3A)
    elif glifo == "engrenagem":
        for dx, dy in [(0, -11), (0, 11), (-11, 0), (11, 0),
                       (-8, -8), (8, 8), (-8, 8), (8, -8)]:
            ret(14 + dx, 14 + dy, 4, 4)
        circulo(16, 16, 8)
        circulo(16, 16, 3, 0xFF000000 | esc)
    else:
        texto("P")
    dados = bytearray()
    for y in range(h):
        for x in range(w):
            dados += struct.pack("<I", px[y][x])
    return bytes(dados), w, h


def reg_texto(app, tamanho):
    """Conteudo do .reg de um app de fabrica instalado.
    Tem de coincidir com o que pia.S grava (pia_factory_*)."""
    app_id, nome, _slug, _fonte, tipo, protegido = app[:6]
    return (
        f"nome={nome}\n"
        f"versao={VERSAO}\n"
        f"autor={AUTOR}\n"
        "api=1\n"
        "icone=32x32\n"
        f"tamanho={tamanho}\n"
        "origem=fabrica\n"
        f"id_sistema={app_id}\n"
        f"tipo={'pia' if tipo == 'pia' else 'interno'}\n"
        f"protegido={1 if protegido else 0}\n"
        "instalado=sem data (o PiOS-ASM nao tem relogio de data)\n"
    )


def compilar(fonte):
    """Assembly -> (codigo, entrada). -I factory-apps para
    o .include "comum.inc" das fontes."""
    with tempfile.TemporaryDirectory() as tmp:
        obj = os.path.join(tmp, "app.o")
        elf = os.path.join(tmp, "app.elf")
        subprocess.run(
            ["clang", "--target=aarch64-none-elf", "-I", AQUI,
             "-c", os.path.join(AQUI, fonte), "-o", obj], check=True)
        subprocess.run(
            ["ld.lld", "-T", os.path.join(ROOT, "sdk/pia.ld"),
             obj, "-o", elf], check=True)
        return make_pia.elf_image_and_entry(elf)


def construir():
    """Devolve {slug: bytes do pacote} para os 19 apps."""
    codigos = {}
    pacotes = {}
    for app in APPS:
        _id, nome, slug, fonte, _tipo, _prot, desc = app[:7]
        fonte = fonte or "interno.S"
        if fonte not in codigos:
            codigos[fonte] = compilar(fonte)
        codigo, entrada = codigos[fonte]
        icon, iw, ih = icone(app)
        pacotes[slug] = make_pia.build_pia(
            codigo, nome, VERSAO, AUTOR, desc, icon, iw, ih, entrada)
    return pacotes


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--check", action="store_true",
                    help="so verificar os pacotes gravados")
    args = ap.parse_args()
    pacotes = construir()
    if args.check:
        maus = []
        for slug, dados in sorted(pacotes.items()):
            caminho = os.path.join(PACOTES, slug + ".pia")
            try:
                with open(caminho, "rb") as f:
                    gravado = f.read()
            except OSError:
                gravado = None
            if gravado != dados:
                maus.append(slug)
        if maus:
            print("pacotes desatualizados:", ", ".join(maus))
            return 1
        print(f"factory-apps: {len(pacotes)} pacotes atualizados")
        return 0
    os.makedirs(PACOTES, exist_ok=True)
    for app in APPS:
        slug = app[2]
        caminho = os.path.join(PACOTES, slug + ".pia")
        with open(caminho, "wb") as f:
            f.write(pacotes[slug])
        print(f"{caminho}: {len(pacotes[slug])} bytes "
              f"({app[1]}, {app[4]})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
