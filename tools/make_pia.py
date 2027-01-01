#!/usr/bin/env python3
"""Empacota aplicativos .pia do PiOS-ASM (formato: docs/PIA.md).

Uso:
  python3 tools/make_pia.py
      Gera files-exemplo/exemplo.pia a partir de examples/ola.S
      (assembly; nome "Ola" com acento, icone 32x32 gerado).
  python3 tools/make_pia.py --elf app.elf --nome "Meu App" \
      --versao 1.0 --autor "Eu" --descricao "..." \
      [--icone icone.argb --icone-largura 32 --icone-altura 32] \
      --saida meu-app.pia
      Empacota um ELF AArch64 ligado em 0x08000000 (sdk/pia.ld);
      a entrada e o simbolo pia_entrada (ou --simbolo NOME).
  python3 tools/make_pia.py --codigo app.bin --entrada-offset 0 \
      --nome "Meu App" --saida meu-app.pia
      Empacota codigo binario cru (posicao-independente ou
      ligado para 0x08000000).

O icone e ARGB8888 cru (u32 por pixel, alfa 0=transparente),
no maximo 64x64. Sem --icone, o pacote vai sem icone
(exceto o exemplo, que gera um).
"""
import argparse
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PIA_BASE = 0x08000000
HDR = 256
MAX_CODE = 1048576


def fnv1a(data):
    h = 0x811C9DC5
    for i, b in enumerate(data):
        if 36 <= i < 40:
            b = 0
        h ^= b
        h = (h * 0x01000193) & 0xFFFFFFFF
    return h


def build_pia(code, nome, versao="1.0", autor="", descricao="",
              icon=None, icon_w=0, icon_h=0, entry_offset=0,
              api_version=1):
    """Monta o pacote .pia (bytes). Levanta ValueError se invalido."""
    nome_b = nome.encode("utf-8")
    if not (1 <= len(nome_b) <= 27) or b"/" in nome_b \
            or nome_b.startswith(b".") \
            or any(b < 0x20 or b == 0x7F for b in nome_b):
        raise ValueError(f"nome invalido (1..27 bytes, sem '/'): {nome!r}")
    versao_b = versao.encode("ascii")
    if not (1 <= len(versao_b) <= 15):
        raise ValueError(f"versao invalida (1..15 ASCII): {versao!r}")
    autor_b = autor.encode("utf-8")
    if len(autor_b) > 31:
        raise ValueError("autor com mais de 31 bytes")
    descricao_b = descricao.encode("utf-8")
    if len(descricao_b) > 63:
        raise ValueError("descricao com mais de 63 bytes")
    if len(code) % 4:
        code = code + b"\0" * (4 - len(code) % 4)
    if not (4 <= len(code) <= MAX_CODE):
        raise ValueError(f"codigo com {len(code)} bytes (4..{MAX_CODE})")
    if entry_offset % 4 or not (0 <= entry_offset < len(code)):
        raise ValueError(f"entrada invalida: {entry_offset}")
    if icon:
        if not (1 <= icon_w <= 64 and 1 <= icon_h <= 64):
            raise ValueError("icone fora de 1..64 x 1..64")
        if len(icon) != icon_w * icon_h * 4:
            raise ValueError("icone com tamanho errado (ARGB8888)")
        icon_off, icon_fmt = HDR, 1
        code_off = (HDR + len(icon) + 15) & ~15
    else:
        icon, icon_w, icon_h, icon_off, icon_fmt = b"", 0, 0, 0, 0
        code_off = HDR
    total = code_off + len(code)
    hdr = bytearray(HDR)
    hdr[0:4] = b"PIA1"
    struct.pack_into("<IIIIIIII", hdr, 8, HDR, api_version, 0,
                     entry_offset, code_off, len(code), total, 0)
    struct.pack_into("<IIII", hdr, 40, icon_off, icon_w, icon_h, icon_fmt)
    hdr[56:56 + len(nome_b)] = nome_b
    hdr[88:88 + len(versao_b)] = versao_b
    hdr[104:104 + len(autor_b)] = autor_b
    hdr[136:136 + len(descricao_b)] = descricao_b
    pacote = bytearray(total)
    pacote[0:HDR] = hdr
    if icon:
        pacote[HDR:HDR + len(icon)] = icon
    pacote[code_off:code_off + len(code)] = code
    struct.pack_into("<I", pacote, 36, fnv1a(bytes(pacote)))
    return bytes(pacote)


def elf_image_and_entry(path, simbolo="pia_entrada"):
    """Le um ELF64 AArch64 ligado em PIA_BASE: devolve
    (imagem_bytes, entry_offset). Parser minimo, sem deps."""
    with open(path, "rb") as f:
        elf = f.read()
    if elf[:4] != b"\x7fELF" or elf[4] != 2 or elf[5] != 1:
        raise ValueError(f"{path}: nao e ELF64 little-endian")
    e_phoff, = struct.unpack_from("<Q", elf, 32)
    e_phentsize, e_phnum = struct.unpack_from("<HH", elf, 54)
    e_shoff, = struct.unpack_from("<Q", elf, 40)
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", elf, 58)
    segmentos = []
    for i in range(e_phnum):
        off = e_phoff + i * e_phentsize
        p_type, _flags, p_offset, p_vaddr, _paddr, p_filesz, p_memsz = \
            struct.unpack_from("<IIQQQQQ", elf, off)
        if p_type == 1 and p_filesz:  # PT_LOAD
            segmentos.append((p_vaddr, p_offset, p_filesz))
    if not segmentos:
        raise ValueError(f"{path}: sem segmentos PT_LOAD")
    base = min(v for v, _, _ in segmentos)
    if base != PIA_BASE:
        raise ValueError(
            f"{path}: ligado em {base:#x}, esperado {PIA_BASE:#x} "
            "(usar sdk/pia.ld)")
    fim = max(v + n for v, _, n in segmentos)
    imagem = bytearray(fim - base)
    for vaddr, offset, filesz in segmentos:
        imagem[vaddr - base:vaddr - base + filesz] = \
            elf[offset:offset + filesz]
    # simbolo de entrada via .symtab/.strtab
    entrada = None
    secoes = []
    for i in range(e_shnum):
        off = e_shoff + i * e_shentsize
        sh_name, sh_type = struct.unpack_from("<II", elf, off)
        sh_offset, sh_size = struct.unpack_from("<QQ", elf, off + 24)
        sh_link, = struct.unpack_from("<I", elf, off + 40)
        sh_entsize, = struct.unpack_from("<Q", elf, off + 56)
        secoes.append((sh_name, sh_type, sh_offset, sh_size,
                       sh_link, sh_entsize))
    for _n, sh_type, sh_off, sh_size, sh_link, sh_entsize in secoes:
        if sh_type != 2 or not sh_entsize:  # SHT_SYMTAB
            continue
        str_off = secoes[sh_link][2]
        for j in range(sh_size // sh_entsize):
            off = sh_off + j * sh_entsize
            st_name, = struct.unpack_from("<I", elf, off)
            st_value, = struct.unpack_from("<Q", elf, off + 8)
            fim_nome = elf.index(b"\0", str_off + st_name)
            nome = elf[str_off + st_name:fim_nome].decode()
            if nome == simbolo:
                entrada = st_value - PIA_BASE
    if entrada is None:
        raise ValueError(f"{path}: simbolo {simbolo!r} nao encontrado")
    return bytes(imagem), entrada


def assemble(src):
    """Monta assembly com clang+ld.lld em PIA_BASE -> (codigo, entrada)."""
    with tempfile.TemporaryDirectory() as tmp:
        obj = os.path.join(tmp, "app.o")
        elf = os.path.join(tmp, "app.elf")
        subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                        src, "-o", obj], check=True)
        subprocess.run(["ld.lld", "-T", os.path.join(ROOT, "sdk/pia.ld"),
                        obj, "-o", elf], check=True)
        return elf_image_and_entry(elf)


def icone_exemplo():
    """Icone 32x32: fundo petroleo arredondado, circulo ambar,
    letra O branca simples (ARGB8888)."""
    w = h = 32
    px = bytearray(w * h * 4)
    for y in range(h):
        for x in range(w):
            # cantos arredondados (raio 7)
            cx = min(x, w - 1 - x)
            cy = min(y, h - 1 - y)
            if cx < 7 and cy < 7 and (7 - cx) ** 2 + (7 - cy) ** 2 > 49:
                cor = 0x00000000
            elif (x - 15.5) ** 2 + (y - 15.5) ** 2 <= 100:
                cor = 0xFFE88B3A          # circulo ambar
                if (x - 15.5) ** 2 + (y - 15.5) ** 2 <= 36:
                    cor = 0xFF0E4A5A      # miolo petroleo (anel = O)
            else:
                cor = 0xFF0E4A5A
            struct.pack_into("<I", px, (y * w + x) * 4, cor)
    return bytes(px), w, h


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--elf", help="ELF AArch64 ligado em 0x08000000")
    ap.add_argument("--codigo", help="codigo binario cru")
    ap.add_argument("--entrada-offset", type=int, default=0)
    ap.add_argument("--simbolo", default="pia_entrada")
    ap.add_argument("--nome")
    ap.add_argument("--versao", default="1.0")
    ap.add_argument("--autor", default="")
    ap.add_argument("--descricao", default="")
    ap.add_argument("--icone", help="arquivo ARGB8888 cru")
    ap.add_argument("--icone-largura", type=int, default=0)
    ap.add_argument("--icone-altura", type=int, default=0)
    ap.add_argument("--saida")
    args = ap.parse_args()

    if not args.elf and not args.codigo:
        # exemplo nosso: examples/ola.S -> files-exemplo/exemplo.pia
        code, entrada = assemble(os.path.join(ROOT, "examples/ola.S"))
        icon, iw, ih = icone_exemplo()
        pacote = build_pia(code, "Olá", "1.0", "PiOS-ASM",
                           "Exemplo: janela e widgets do sistema",
                           icon, iw, ih, entrada)
        saida = args.saida or os.path.join(ROOT, "files-exemplo/exemplo.pia")
    else:
        if not args.nome or not args.saida:
            ap.error("--nome e --saida sao obrigatorios com --elf/--codigo")
        if args.elf:
            code, entrada = elf_image_and_entry(args.elf, args.simbolo)
        else:
            with open(args.codigo, "rb") as f:
                code = f.read()
            entrada = args.entrada_offset
        icon = None
        if args.icone:
            with open(args.icone, "rb") as f:
                icon = f.read()
        pacote = build_pia(code, args.nome, args.versao, args.autor,
                           args.descricao, icon, args.icone_largura,
                           args.icone_altura, entrada)
        saida = args.saida
    with open(saida, "wb") as f:
        f.write(pacote)
    print(f"{saida}: {len(pacote)} bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
