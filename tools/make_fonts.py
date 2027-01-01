#!/usr/bin/env python3
"""Gera fonts_data.inc: 10 familias de fontes livres selecionaveis.

Cada estilo (Regular/Bold/Italic/BoldItalic) e guardado como um
subset TrueType (glyf) do subconjunto latino + acentos pt-BR,
sem hinting e sem tabelas que o motor (fonts.S) nao usa. E o
mesmo formato que o parser de fontes instaladas (.ttf/.otf com
glyf) le, por isso todos os tamanhos (8..64 px) e as metricas
reais por glifo saem do mesmo codigo assembly, com cache de
glifos rasterizados com anti-serrilha.

Familias (equivalentes livres do que foi pedido):
  DejaVu Sans (atual/padrao), Carlito (metrica da Calibri),
  Liberation Sans (Arial), Liberation Serif (Times),
  DejaVu Serif, DejaVu Sans Mono, Liberation Mono,
  Noto Sans, Noto Serif, Lato.
Ubuntu nao entra: o pacote da distribuicao obtido
(fonts-ubuntu 0.869) so traz fonte variavel; entre "Ubuntu ou
Lato" ficou a Lato, com os 4 estilos estaticos reais.
DejaVu Sans e DejaVu Serif nao tem italico instalado no
ambiente: o italico dessas duas e sintetizado por inclinacao
(shear) no motor, e a tabela marca isso (flags), sem fingir.

Licencas (arquivos em licences/): DejaVu (licenca propria
permissiva), Carlito/Liberation/Noto/Lato (SIL OFL 1.1).
Os subsets sao versoes modificadas (subconjunto de glifos)
distribuidas sob as mesmas licencas, com os avisos de
copyright nos arquivos de licenca.

Fontes de origem: /usr/share/fonts (pacotes da distribuicao
fonts-dejavu-core, fonts-dejavu-mono, fonts-liberation,
fonts-noto-core) e, para Carlito/Lato, que nao estavam
instaladas, os .deb oficiais do Ubuntu extraidos para
/tmp/fontpkgs (apt-get download fonts-crosextra-carlito
fonts-lato). Para regenerar noutra maquina: instale esses
pacotes ou passe diretorios extra como argumentos.

Uso: python3 tools/make_fonts.py [dir_extra ...]
Escreve fonts_data.inc e tools/fonts_manifest.json (metricas
esperadas para tools/test_fonts.py) e imprime o custo em
bytes de cada familia no kernel.
"""
import io
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Subconjunto: ASCII imprimivel + Latin-1 (acentos pt-BR) +
# pontuacao tipografica comum em documentos.
CHARSET = (list(range(32, 127)) + list(range(160, 256)) +
           [338, 339, 8211, 8212, 8216, 8217, 8220, 8221,
            8226, 8230, 8364, 8482])

# (nome, mono, licenca, [Regular, Bold, Italic, BoldItalic])
# None = estilo nao existe no ambiente (sintetizado no motor).
FAMILIES = [
    ("DejaVu Sans", 0, "DejaVu",
     ["DejaVuSans.ttf", "DejaVuSans-Bold.ttf", None, None]),
    ("Carlito", 0, "OFL-1.1",
     ["Carlito-Regular.ttf", "Carlito-Bold.ttf",
      "Carlito-Italic.ttf", "Carlito-BoldItalic.ttf"]),
    ("Liberation Sans", 0, "OFL-1.1",
     ["LiberationSans-Regular.ttf", "LiberationSans-Bold.ttf",
      "LiberationSans-Italic.ttf", "LiberationSans-BoldItalic.ttf"]),
    ("Liberation Serif", 0, "OFL-1.1",
     ["LiberationSerif-Regular.ttf", "LiberationSerif-Bold.ttf",
      "LiberationSerif-Italic.ttf", "LiberationSerif-BoldItalic.ttf"]),
    ("DejaVu Serif", 0, "DejaVu",
     ["DejaVuSerif.ttf", "DejaVuSerif-Bold.ttf", None, None]),
    ("DejaVu Sans Mono", 1, "DejaVu",
     ["DejaVuSansMono.ttf", "DejaVuSansMono-Bold.ttf",
      "DejaVuSansMono-Oblique.ttf", "DejaVuSansMono-BoldOblique.ttf"]),
    ("Liberation Mono", 1, "OFL-1.1",
     ["LiberationMono-Regular.ttf", "LiberationMono-Bold.ttf",
      "LiberationMono-Italic.ttf", "LiberationMono-BoldItalic.ttf"]),
    ("Noto Sans", 0, "OFL-1.1",
     ["NotoSans-Regular.ttf", "NotoSans-Bold.ttf",
      "NotoSans-Italic.ttf", "NotoSans-BoldItalic.ttf"]),
    ("Noto Serif", 0, "OFL-1.1",
     ["NotoSerif-Regular.ttf", "NotoSerif-Bold.ttf",
      "NotoSerif-Italic.ttf", "NotoSerif-BoldItalic.ttf"]),
    ("Lato", 0, "OFL-1.1",
     ["Lato-Regular.ttf", "Lato-Bold.ttf",
      "Lato-Italic.ttf", "Lato-BoldItalic.ttf"]),
]

SEARCH_DIRS = ["/usr/share/fonts", "/tmp/fontpkgs/extracted/usr/share/fonts"]
DROP_TABLES = ["GSUB", "GPOS", "GDEF", "kern", "DSIG", "FFTM",
               "prep", "fpgm", "cvt ", "gasp", "hdmx", "VDMX",
               "LTSH", "PCLT", "meta", "STAT", "fvar", "gvar",
               "HVAR", "MVAR", "avar", "MATH", "name", "post",
               "OS/2", "BASE", "JSTF", "EBDT", "EBLC", "CBDT",
               "CBLC", "sbix", "COLR", "CPAL", "SVG "]


def find_font(filename, extra_dirs):
    for base in extra_dirs + SEARCH_DIRS:
        for dirpath, _dirs, files in os.walk(base):
            if filename in files:
                return os.path.join(dirpath, filename)
    return None


def subset_font(path):
    """Devolve (bytes do subset, dict de metricas)."""
    from fontTools import subset
    opts = subset.Options(
        hinting=False, layout_features=[], name_IDs=[],
        notdef_outline=True, glyph_names=False,
        drop_tables=DROP_TABLES, recalc_bounds=True,
        recalc_timestamp=False)
    font = subset.load_font(path, opts)
    ss = subset.Subsetter(options=opts)
    ss.populate(unicodes=CHARSET)
    ss.subset(font)
    for tag in list(font.keys()):
        if tag in DROP_TABLES:
            del font[tag]
    cmap = font.getBestCmap()
    missing = [c for c in CHARSET if c not in cmap]
    hmtx = font["hmtx"]
    adv = []
    for c in CHARSET:
        gname = cmap.get(c)
        adv.append(hmtx[gname][0] if gname else 0)
    metrics = {
        "upem": font["head"].unitsPerEm,
        "asc": font["hhea"].ascent,
        "desc": font["hhea"].descent,
        "num_glyphs": len(font.getGlyphOrder()),
        "missing": missing,
        "adv": adv,
    }
    buf = io.BytesIO()
    font.save(buf)
    return buf.getvalue(), metrics


def main():
    extra_dirs = sys.argv[1:]
    out = []
    out.append("// fonts_data.inc - GERADO por tools/make_fonts.py.")
    out.append("// 10 familias livres, subsets TrueType (glyf) do")
    out.append("// subconjunto latino + acentos pt-BR, lidos pelo")
    out.append("// motor em fonts.S (o mesmo parser das fontes")
    out.append("// instaladas .ttf/.otf). Licencas em licences/:")
    out.append("// DejaVu-LICENSE.txt e OFL-1.1-*.txt (Carlito,")
    out.append("// Liberation, Noto, Lato). Subsets = versoes")
    out.append("// modificadas sob as mesmas licencas.")
    out.append("// Tabela font_builtin_table: 88 bytes por familia:")
    out.append("//   +0  quad nome        +8  quad licenca")
    out.append("//   +16 word flags       +20 word reservado")
    out.append("//   +24 4x (quad ptr, word tamanho, word reservado)")
    out.append("//       estilos Regular, Bold, Italic, BoldItalic")
    out.append("//       (ptr=0: estilo sintetizado no motor)")
    out.append("// flags: 1=mono 2=bold real 4=italic real")
    out.append("//        8=bolditalic real")
    out.append('.section .rodata,"a",@progbits')
    out.append(".align 3")
    out.append("font_builtin_table:")

    manifest = {"charset": CHARSET, "families": []}
    blobs = []          # (rotulo, bytes)
    total = 0
    for fi, (name, mono, lic, styles) in enumerate(FAMILIES):
        flags = mono
        entries = []
        fam_manifest = {"name": name, "mono": mono, "licence": lic,
                        "styles": []}
        fam_bytes = 0
        for si, filename in enumerate(styles):
            if filename is None:
                entries.append((0, 0))
                fam_manifest["styles"].append(None)
                continue
            path = find_font(filename, extra_dirs)
            if path is None:
                sys.exit(f"fonte nao encontrada: {filename} "
                         f"(instale os pacotes da distribuicao ou "
                         f"passe o diretorio como argumento)")
            data, metrics = subset_font(path)
            label = f"font_data_{fi}_{si}"
            blobs.append((label, data, name, filename))
            entries.append((label, len(data)))
            fam_bytes += len(data)
            if si == 1:
                flags |= 2
            elif si == 2:
                flags |= 4
            elif si == 3:
                flags |= 8
            metrics["file"] = filename
            metrics["bytes"] = len(data)
            fam_manifest["styles"].append(metrics)
            if metrics["missing"]:
                print(f"aviso: {filename} sem glifos para "
                      f"{metrics['missing']}")
        fam_manifest["bytes"] = fam_bytes
        manifest["families"].append(fam_manifest)
        total += fam_bytes
        print(f"{name:20s} {fam_bytes:7d} bytes no kernel")
        out.append(f"    .quad font_name_{fi}, font_lic_{fi}")
        out.append(f"    .word {flags}, 0")
        for label, size in entries:
            if label:
                out.append(f"    .quad {label}")
                out.append(f"    .word {size}, 0")
            else:
                out.append("    .quad 0")
                out.append("    .word 0, 0")
    out.append(f".equ FONT_BUILTIN_COUNT, {len(FAMILIES)}")
    out.append(f".equ FONT_BUILTIN_BYTES, {total}")
    for fi, (name, _mono, lic, _styles) in enumerate(FAMILIES):
        out.append(f'font_name_{fi}: .asciz "{name}"')
        out.append(f'font_lic_{fi}: .asciz "{lic}"')
    for label, data, name, filename in blobs:
        out.append(f"// {name} - {filename} (subset, {len(data)} bytes)")
        out.append(".align 2")
        out.append(f"{label}:")
        for i in range(0, len(data), 24):
            out.append("    .byte " +
                       ",".join(str(b) for b in data[i:i + 24]))
    out.append(f"font_data_end:")
    with open(os.path.join(ROOT, "fonts_data.inc"), "w") as f:
        f.write("\n".join(out) + "\n")
    with open(os.path.join(ROOT, "tools", "fonts_manifest.json"),
              "w") as f:
        json.dump(manifest, f)
    print(f"TOTAL {total} bytes ({total / 1024:.1f} KiB) em "
          f"{len(FAMILIES)} familias; fonts_data.inc escrito")


if __name__ == "__main__":
    main()
