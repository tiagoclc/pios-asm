#!/usr/bin/env python3
"""Cria/verifica/converte imagens PiOSFS para a particao 2 do SD.

Uso:
    python3 tools/mkfs.py PASTA SAIDA.img [--size-mb N]
    python3 tools/mkfs.py PASTA SAIDA.img --layout tree
    python3 tools/mkfs.py PASTA SAIDA.img --version 2
    python3 tools/mkfs.py --check IMAGEM.img
    python3 tools/mkfs.py --convert ANTIGA.img NOVA.img [--size-mb N]
    python3 tools/mkfs.py --selftest

Formato v3 (blocos de 512 bytes, relativos ao inicio da particao):
  bloco 0       superbloco: magic "PIOSFS03", u32 versao=3 @8,
                u32 n_entradas @12, u32 table_lba @16,
                u32 table_blocks @20, u32 data_start @24,
                u32 total_blocks @28, u32 bitmap_lba @32,
                u32 bitmap_blocks @36, u32 fat_lba @40,
                u32 fat_blocks @44, u32 entry_size=64 @48,
                u32 flags @52 (0)
  table_lba..   tabela (32 blocos, 256 entradas de 64 bytes):
                nome[32] NUL (vazio = livre; so o nome base,
                sem '/'), u32 tamanho @32, u32 primeiro_bloco @36
                (0 = ficheiro vazio/pasta), u32 pai @40
                (0 = raiz, senao slot_do_pai+1), u32 tipo @44
                (0 = ficheiro, 1 = pasta), resto reservado (0)
  bitmap_lba..  bitmap de blocos usados (1 bit/bloco, LSB
                primeiro); cobre ate 65536 blocos (32 MB geridos)
  fat_lba..     FAT: u32 por bloco; 0 = livre, 0xFFFFFFFF = fim
                da cadeia, senao bloco seguinte do ficheiro.
                Alocacao por blocos encadeados: sem exigencia de
                contiguidade (fragmentacao nao bloqueia escrita).
  data_start..  dados dos ficheiros, bloco a bloco via FAT

Formato v2 ("PIOSFS02"): igual ate @36, sem FAT; dados contiguos
a partir de start_lba @36, sem pastas (nome pode conter o prefixo
literal ".lixo/" da lixeira antiga). Formato v1 ("PIOSFS01"):
sem bitmap, so leitura no kernel. O kernel le v1/v2/v3 e escreve
em v2 (plano) e v3 (pastas). Nao ha conversao no kernel: usa
--convert no PC (preserva ficheiros; ".lixo/<nome>" v2 vira a
pasta real .lixo/ com o ficheiro dentro).

Layout de exemplos (omissao em v3): os ficheiros do nivel
superior da PASTA sao organizados em pastas em portugues --
Documentos/, Musicas/, Imagens/, Videos/ (com acentos UTF-8:
"Músicas", "Vídeos") -- e cria-se a pasta .lixo/ (lixeira).
leia-me.txt, nota.txt, ola.txt e *.cfg ficam na raiz (shell,
Editor e configuracoes esperam-nos ai). Subpastas ja existentes
na PASTA sao copiadas como estao. --layout tree copia a arvore
tal e qual, sem organizar. --version 2 cria imagem plana v2
(como antes: so ficheiros do nivel superior).

Limites v3: 256 entradas (ficheiros+pastas), nome base ate 31
bytes UTF-8, profundidade ate 16, area gerida ate 32 MB,
ficheiro ate ao espaco livre (tamanho u32). Sem datas, permissoes
nem links.

Gravar na particao 2 (Linux, cuidado com o dispositivo!):
    sudo dd if=SAIDA.img of=/dev/sdX2 bs=512 conv=notrunc
"""
import argparse
import os
import struct
import sys

BLOCK = 512
MAGIC1 = b"PIOSFS01"
MAGIC2 = b"PIOSFS02"
MAGIC3 = b"PIOSFS03"
TABLE_BLOCKS_V2 = 8
TABLE_BLOCKS_V3 = 32
MAX_MANAGED = 65536          # blocos cobertos pelo bitmap (32 MB)
MAX_ENTRIES_V3 = TABLE_BLOCKS_V3 * 8
MAX_DEPTH = 16
FAT_END = 0xFFFFFFFF

# Organizacao dos exemplos (layout "examples", omissao em v3).
ROOT_KEEP = set()
SISTEMA_DIRS = ["Sistema", "Sistema/Configurações",
                "Sistema/Fontes", "Sistema/Aplicativos",
                "Sistema/Dados", "Sistema/Recuperação",
                "Sistema/Lixeira", "Sistema/Sons",
                "Usuário", "Usuário/Documentos",
                "Usuário/Imagens", "Usuário/Músicas",
                "Usuário/Vídeos", "Usuário/Downloads"]


def arvore_v08(tree):
    for d in SISTEMA_DIRS:
        tree.setdefault(d, None)
    return tree


def com_fabrica(tree):
    """Pré-instala apps de fábrica (factory-apps/pacotes)."""
    import importlib.util
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    spec = importlib.util.spec_from_file_location(
        "build_factory_apps",
        os.path.join(root, "factory-apps", "build_factory_apps.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    for (aid, nome, slug, fonte, tipo, protegido, desc,
         cor_e, cor_c, glifo) in mod.APPS:
        caminho = os.path.join(root, "factory-apps", "pacotes",
                               slug + ".pia")
        with open(caminho, "rb") as f:
            dados = f.read()
        tree[f"Sistema/Aplicativos/{nome}.pia"] = dados
        tree[f"Sistema/Recuperação/{nome}.pia"] = dados
        reg = (f"nome={nome}\nversao=0.8\nautor=tiagoclc\n"
               f"api=1\nicone=32x32\ntamanho={len(dados)}\n"
               f"origem=fabrica\nid_sistema={aid}\n"
               f"tipo={'pia' if tipo == 'pia' else 'interno'}\n"
               f"protegido={1 if protegido else 0}\n"
               "instalado=sem data (o PiOS-ASM nao tem relogio "
               "de data)\n")
        tree[f"Sistema/Aplicativos/{nome}.reg"] = \
            reg.encode("utf-8")
    sons = os.path.join(root, "sons", "alarme.mp3")
    if os.path.exists(sons):
        with open(sons, "rb") as f:
            tree["Sistema/Sons/alarme.mp3"] = f.read()
    tree["Sistema/Configurações/registro.txt"] = \
        b"PiOS-ASM v0.8: aplicativos de fabrica instalados\n"
    return arvore_v08(tree)
EXT_FOLDERS = {}
for _ext in (".txt", ".md", ".csv", ".prs", ".doc", ".rtf"):
    EXT_FOLDERS[_ext] = "Usuário/Documentos"
for _ext in (".wav", ".flac", ".mp3", ".aac", ".m4a", ".ogg", ".mid",
             ".midi"):
    EXT_FOLDERS[_ext] = "Usuário/Músicas"
for _ext in (".bmp", ".jpg", ".jpeg", ".png", ".gif", ".svg",
             ".psd", ".ppm", ".pgm"):
    EXT_FOLDERS[_ext] = "Usuário/Imagens"
for _ext in (".avi", ".mp4", ".mkv", ".mov", ".mjpeg"):
    EXT_FOLDERS[_ext] = "Usuário/Vídeos"


def validate_name(name):
    raw = name.encode("utf-8")
    if not (1 <= len(raw) <= 31):
        raise ValueError(f"nome com {len(raw)} bytes (max 31): {name!r}")
    if name in (".", "..") or "/" in name or "\0" in name:
        raise ValueError(f"nome invalido: {name!r}")
    if any(ord(c) < 0x20 or ord(c) == 0x7F for c in name):
        raise ValueError(f"nome com caracteres de controlo: {name!r}")


def split_path(path):
    parts = [p for p in path.split("/") if p not in ("", ".")]
    if ".." in parts:
        raise ValueError(f"caminho com '..': {path!r}")
    if len(parts) > MAX_DEPTH:
        raise ValueError(f"profundidade > {MAX_DEPTH}: {path!r}")
    for p in parts:
        validate_name(p)
    return parts


def nblocks(size):
    return (size + BLOCK - 1) // BLOCK


# ----------------------------------------------------------------
# Construcao v3: tree = dict caminho -> bytes (ficheiro) ou None
# (pasta explicita; pastas pai sao criadas automaticamente).
# ----------------------------------------------------------------

def build_image_v3(tree, size_mb=0):
    # Expandir pastas pai e ordenar: pais antes dos filhos.
    entries = {}             # caminho -> (tipo, dados|None)
    for path, data in tree.items():
        parts = split_path(path)
        if not parts:
            continue
        for i in range(1, len(parts)):
            entries.setdefault("/".join(parts[:i]), (1, None))
        entries["/".join(parts)] = (1, None) if data is None \
            else (0, bytes(data))
    if len(entries) > MAX_ENTRIES_V3:
        raise ValueError(f"maximo {MAX_ENTRIES_V3} entradas "
                         f"(ficheiros+pastas), tem {len(entries)}")
    order = sorted(entries, key=lambda p: (p.count("/"), p))
    slot = {p: i for i, p in enumerate(order)}

    data_blocks = sum(nblocks(len(d)) for t, d in entries.values()
                      if t == 0)
    total = 1 + TABLE_BLOCKS_V3 + 1 + 1 + data_blocks
    if size_mb:
        total = max(total, size_mb * 1024 * 1024 // BLOCK)
    total = min(total, MAX_MANAGED)
    while True:
        bitmap_blocks = max(1, (total + 4095) // 4096)
        fat_blocks = max(1, (total + 127) // 128)
        table_lba = 1
        bitmap_lba = table_lba + TABLE_BLOCKS_V3
        fat_lba = bitmap_lba + bitmap_blocks
        data_start = fat_lba + fat_blocks
        if data_start + data_blocks <= total:
            break
        total = data_start + data_blocks
        if total > MAX_MANAGED:
            raise ValueError("nao cabe na area gerida de 32 MB")

    img = bytearray(total * BLOCK)
    used = set(range(data_start))
    lba = data_start
    meta = {}
    for path in order:
        typ, data = entries[path]
        if typ == 0 and data:
            nb = nblocks(len(data))
            first = lba
            img[lba * BLOCK:lba * BLOCK + len(data)] = data
            for b in range(lba, lba + nb):
                nxt = b + 1 if b + 1 < lba + nb else FAT_END
                struct.pack_into("<I", img, fat_lba * BLOCK + b * 4,
                                 nxt)
                used.add(b)
            lba += nb
            meta[path] = (len(data), first)
        else:
            meta[path] = (0, 0)
    struct.pack_into("<8sIIIIIIIIIIII", img, 0, MAGIC3, 3,
                     len(order), table_lba, TABLE_BLOCKS_V3,
                     data_start, total, bitmap_lba, bitmap_blocks,
                     fat_lba, fat_blocks, 64, 0)
    for path in order:
        typ, _ = entries[path]
        size, first = meta[path]
        parent = path.rsplit("/", 1)[0] if "/" in path else None
        parent_id = slot[parent] + 1 if parent else 0
        name = path.rsplit("/", 1)[-1]
        off = table_lba * BLOCK + slot[path] * 64
        raw = name.encode("utf-8")
        img[off:off + len(raw)] = raw
        struct.pack_into("<IIII", img, off + 32, size, first,
                         parent_id, typ)
    for b in used:
        img[bitmap_lba * BLOCK + b // 8] |= 1 << (b % 8)
    for b in range(total, bitmap_blocks * 4096):
        img[bitmap_lba * BLOCK + b // 8] |= 1 << (b % 8)
    return img


# ----------------------------------------------------------------
# Construcao v2 (plana, contigua) -- comportamento antigo.
# ----------------------------------------------------------------

def build_image_v2(files, size_mb=0):
    names = sorted(files)
    if len(names) > 64:
        raise ValueError("maximo 64 ficheiros (tabela de 8 blocos)")
    for n in names:
        if len(n.encode()) > 31:
            raise ValueError(f"nome demasiado longo (max 31 bytes): {n}")
    table_lba = 1
    data_blocks = sum(max(1, nblocks(len(files[n]))) for n in names)
    total = 1 + TABLE_BLOCKS_V2 + 1 + data_blocks
    if size_mb:
        total = max(total, size_mb * 1024 * 1024 // BLOCK)
    total = min(total, MAX_MANAGED)
    while True:
        bitmap_blocks = max(1, (total + 4095) // 4096)
        bitmap_lba = table_lba + TABLE_BLOCKS_V2
        data_start = bitmap_lba + bitmap_blocks
        if data_start + data_blocks <= total:
            break
        total = data_start + data_blocks
        if total > MAX_MANAGED:
            raise ValueError("nao cabe na area gerida de 32 MB")
    img = bytearray(total * BLOCK)
    entries, lba = [], data_start
    for n in names:
        data = files[n]
        blocks = max(1, nblocks(len(data)))
        entries.append((n, len(data), lba))
        img[lba * BLOCK:lba * BLOCK + len(data)] = data
        lba += blocks
    struct.pack_into("<8sIIIIIIII", img, 0, MAGIC2, 2, len(names),
                     table_lba, TABLE_BLOCKS_V2, data_start, total,
                     bitmap_lba, bitmap_blocks)
    for i, (n, size, start) in enumerate(entries):
        off = table_lba * BLOCK + i * 64
        img[off:off + len(n.encode())] = n.encode()
        struct.pack_into("<II", img, off + 32, size, start)
    used = set(range(data_start))
    for n, size, start in entries:
        used.update(range(start, start + max(1, nblocks(size))))
    for b in used:
        img[bitmap_lba * BLOCK + b // 8] |= 1 << (b % 8)
    for b in range(total, bitmap_blocks * 4096):
        img[bitmap_lba * BLOCK + b // 8] |= 1 << (b % 8)
    return img


def build_image(files, size_mb=0, version=3):
    """Compat: dict nome->bytes. Chaves com '/' sao caminhos v3."""
    if version == 2:
        return build_image_v2(files, size_mb=size_mb)
    tree = dict(files)
    return build_image_v3(tree, size_mb=size_mb)


# ----------------------------------------------------------------
# Leitura / fsck
# ----------------------------------------------------------------

def parse_image(img):
    if len(img) < BLOCK:
        raise ValueError("imagem demasiado pequena")
    magic = bytes(img[0:8])
    if magic not in (MAGIC1, MAGIC2, MAGIC3):
        raise ValueError(f"magic invalido: {magic!r}")
    ver, count, table_lba, table_blocks, data_start = \
        struct.unpack_from("<IIIII", img, 8)
    total = bitmap_lba = bitmap_blocks = 0
    fat_lba = fat_blocks = 0
    if magic in (MAGIC2, MAGIC3):
        total, bitmap_lba, bitmap_blocks = \
            struct.unpack_from("<III", img, 28)
    if magic == MAGIC3:
        fat_lba, fat_blocks = struct.unpack_from("<II", img, 40)
    if not total:
        total = len(img) // BLOCK
    slots = table_blocks * 8 if magic in (MAGIC2, MAGIC3) else count
    entries = []
    for i in range(slots):
        off = table_lba * BLOCK + i * 64
        if off + 64 > len(img):
            break
        raw = bytes(img[off:off + 32])
        name = raw.split(b"\0")[0].decode("utf-8", "replace")
        if not name:
            continue
        size, start = struct.unpack_from("<II", img, off + 32)
        parent, typ = (0, 0)
        if magic == MAGIC3:
            parent, typ = struct.unpack_from("<II", img, off + 40)
        entries.append(dict(slot=i, id=i + 1, name=name, size=size,
                            start=start, parent=parent, type=typ))
    # Caminhos (v3 via pai; v1/v2 o nome ja pode ser ".lixo/x").
    by_id = {e["id"]: e for e in entries}
    for e in entries:
        if magic != MAGIC3:
            e["path"] = e["name"]
            continue
        parts, cur, guard = [], e, 0
        while cur is not None and guard <= MAX_DEPTH + 2:
            parts.append(cur["name"])
            cur = by_id.get(cur["parent"]) if cur["parent"] else None
            guard += 1
        e["path"] = "/".join(reversed(parts))
    return dict(magic=magic, version=ver, count=count,
                table_lba=table_lba, table_blocks=table_blocks,
                data_start=data_start, total=total,
                bitmap_lba=bitmap_lba, bitmap_blocks=bitmap_blocks,
                fat_lba=fat_lba, fat_blocks=fat_blocks,
                slots=slots, entries=entries)


def file_blocks(img, info, e):
    """Lista de blocos de dados da entrada (cadeia FAT ou contiguo)."""
    if e["type"] == 1:
        return []
    if info["magic"] == MAGIC3:
        blocks, b, guard = [], e["start"], 0
        while b not in (0, FAT_END) and guard <= info["total"]:
            blocks.append(b)
            off = info["fat_lba"] * BLOCK + b * 4
            if off + 4 > len(img):
                break
            b = struct.unpack_from("<I", img, off)[0]
            guard += 1
        return blocks
    return list(range(e["start"],
                      e["start"] + max(1, nblocks(e["size"]))))


def read_entry(img, info, e):
    data = b"".join(bytes(img[b * BLOCK:(b + 1) * BLOCK])
                    for b in file_blocks(img, info, e))
    return data[:e["size"]]


def check_image(img):
    """fsck simples: devolve (info, problemas)."""
    info = parse_image(img)
    problems = []
    magic = info["magic"]
    if info["count"] != len(info["entries"]):
        problems.append(f"contagem {info['count']} != entradas "
                        f"{len(info['entries'])}")
    if info["data_start"] > info["total"]:
        problems.append("data_start alem do total de blocos")
    if magic == MAGIC3:
        if info["fat_blocks"] * 128 < info["total"]:
            problems.append("FAT pequena demais para total_blocks")
        if info["fat_lba"] + info["fat_blocks"] > info["data_start"]:
            problems.append("FAT sobrepoe a area de dados")
    by_id = {e["id"]: e for e in info["entries"]}
    seen_sibling = set()
    for e in info["entries"]:
        try:
            if magic == MAGIC3:
                validate_name(e["name"])
            elif len(e["name"].encode()) > 31:
                problems.append(f"nome longo: {e['name']!r}")
        except ValueError as exc:
            problems.append(str(exc))
        key = (e["parent"], e["name"])
        if key in seen_sibling:
            problems.append(f"nome duplicado na mesma pasta: "
                            f"{e['path']}")
        seen_sibling.add(key)
        if magic == MAGIC3:
            if e["type"] not in (0, 1):
                problems.append(f"tipo invalido em {e['path']}")
            if e["parent"]:
                p = by_id.get(e["parent"])
                if p is None:
                    problems.append(f"pai inexistente: {e['path']}")
                elif p["type"] != 1:
                    problems.append(f"pai nao e pasta: {e['path']}")
            # ciclo/profundidade na cadeia de pais
            cur, depth, seen = e, 0, set()
            while cur["parent"]:
                if cur["id"] in seen:
                    problems.append(f"ciclo de pais: {e['path']}")
                    break
                seen.add(cur["id"])
                cur = by_id.get(cur["parent"])
                if cur is None:
                    break
                depth += 1
            if depth + 1 > MAX_DEPTH:
                problems.append(f"profundidade > {MAX_DEPTH}: "
                                f"{e['path']}")
            if e["type"] == 1 and (e["size"] or e["start"]):
                problems.append(f"pasta com tamanho/blocos: "
                                f"{e['path']}")
    owner = {}
    for e in info["entries"]:
        blocks = file_blocks(img, info, e)
        if magic == MAGIC3 and e["type"] == 0:
            if len(blocks) != nblocks(e["size"]):
                problems.append(
                    f"{e['path']}: cadeia com {len(blocks)} blocos, "
                    f"tamanho pede {nblocks(e['size'])}")
            if e["size"] == 0 and e["start"] != 0:
                problems.append(f"{e['path']}: vazio com bloco inicial")
        for b in blocks:
            if not (info["data_start"] <= b < info["total"]):
                problems.append(f"{e['path']}: bloco {b} fora da "
                                f"area de dados")
            if b in owner:
                problems.append(f"bloco {b} partilhado por "
                                f"{owner[b]} e {e['path']}")
            owner[b] = e["path"]
    if magic in (MAGIC2, MAGIC3):
        bmp = info["bitmap_lba"] * BLOCK
        for b in range(info["total"]):
            bit = (img[bmp + b // 8] >> (b % 8)) & 1
            expected = 1 if (b < info["data_start"]
                             or b in owner) else 0
            if bit != expected:
                kind = "usado mas sem dono (vazado)" if bit \
                    else "de ficheiro mas livre no bitmap"
                problems.append(f"bloco {b} {kind}")
                if len(problems) > 20:
                    break
    if magic == MAGIC3:
        fat = info["fat_lba"] * BLOCK
        for b in range(info["total"]):
            val = struct.unpack_from("<I", img, fat + b * 4)[0]
            if b not in owner and val != 0:
                problems.append(f"FAT[{b}]={val:#x} mas bloco livre")
                break
    return info, problems


def space_info(img, info):
    total = info["total"]
    if info["magic"] in (MAGIC2, MAGIC3):
        bmp = info["bitmap_lba"] * BLOCK
        used = sum((img[bmp + b // 8] >> (b % 8)) & 1
                   for b in range(total))
    else:
        used = info["data_start"] + sum(
            max(1, nblocks(e["size"])) for e in info["entries"])
    return used, total - used


def tree_of(img):
    """Arvore caminho->bytes/None de qualquer versao (p/ converter)."""
    info = parse_image(img)
    tree = {}
    for e in info["entries"]:
        if e["type"] == 1:
            tree[e["path"]] = None
        else:
            tree[e["path"]] = read_entry(img, info, e)
    if info["magic"] != MAGIC3:
        # ".lixo/<nome>" literal v1/v2 vira pasta real .lixo/.
        pass                    # o caminho ja tem essa forma
    return tree


# ----------------------------------------------------------------
# Pasta de origem -> arvore
# ----------------------------------------------------------------

def scan_folder(folder, layout):
    tree = {}
    for base, dirs, files in os.walk(folder):
        dirs.sort()
        rel = os.path.relpath(base, folder)
        for d in dirs:
            p = d if rel == "." else f"{rel}/{d}"
            tree[p.replace(os.sep, "/")] = None
        for f in sorted(files):
            p = f if rel == "." else f"{rel}/{f}"
            p = p.replace(os.sep, "/")
            with open(os.path.join(base, f), "rb") as fh:
                data = fh.read()
            if layout == "examples" and "/" not in p:
                ext = os.path.splitext(f)[1].lower()
                if f.endswith(".cfg"):
                    p = f"Sistema/Configurações/{f}"
                elif ext == ".pia":
                    # por instalar: Downloads do utilizador
                    # (instalados so em Sistema/Aplicativos)
                    p = f"Usuário/Downloads/{f}"
                elif ext in EXT_FOLDERS:
                    p = f"{EXT_FOLDERS[ext]}/{f}"
                elif ext in (".ttf", ".otf"):
                    # por instalar: Downloads (o instalador
                    # copia para Sistema/Fontes)
                    p = f"Usuário/Downloads/{f}"
                else:
                    p = f"Usuário/Downloads/{f}"
            tree[p] = data
    if layout == "examples":
        arvore_v08(tree)
    return tree


def simulate_write_delete_v2(img):
    """Simulacao antiga (so v2): write/overwrite/delete em Python."""
    errors = []
    img = bytearray(img)
    info = parse_image(img)
    if info["magic"] != MAGIC2:
        return ["simulacao so para v2"]
    bmp = info["bitmap_lba"] * BLOCK

    def alloc(nb):
        run = 0
        for b in range(info["data_start"],
                       min(info["total"], MAX_MANAGED)):
            used = (img[bmp + b // 8] >> (b % 8)) & 1
            run = 0 if used else run + 1
            if run >= nb:
                return b - nb + 1
        return -1

    def set_bmp(start, nb, val):
        for b in range(start, start + nb):
            if val:
                img[bmp + b // 8] |= 1 << (b % 8)
            else:
                img[bmp + b // 8] &= ~(1 << (b % 8))

    def write_file(name, data):
        nb = max(1, nblocks(len(data)))
        start = alloc(nb)
        if start < 0:
            return False
        img[start * BLOCK:start * BLOCK + len(data)] = data
        slot = old = None
        for i in range(info["table_blocks"] * 8):
            off = info["table_lba"] * BLOCK + i * 64
            nm = bytes(img[off:off + 32]).split(b"\0")[0].decode()
            if nm == name:
                slot, old = i, struct.unpack_from("<II", img,
                                                  off + 32)
                break
            if not nm and slot is None:
                slot = i
        if slot is None:
            return False
        off = info["table_lba"] * BLOCK + slot * 64
        img[off:off + 64] = bytes(64)
        img[off:off + len(name.encode())] = name.encode()
        struct.pack_into("<II", img, off + 32, len(data), start)
        set_bmp(start, nb, 1)
        if old:
            set_bmp(old[1], max(1, nblocks(old[0])), 0)
        return True

    def delete_file(name):
        for i in range(info["table_blocks"] * 8):
            off = info["table_lba"] * BLOCK + i * 64
            nm = bytes(img[off:off + 32]).split(b"\0")[0].decode()
            if nm == name:
                size, start = struct.unpack_from("<II", img, off + 32)
                img[off] = 0
                set_bmp(start, max(1, nblocks(size)), 0)
                return True
        return False

    def recount():
        n = sum(1 for i in range(info["table_blocks"] * 8)
                if img[info["table_lba"] * BLOCK + i * 64])
        struct.pack_into("<I", img, 12, n)

    if not write_file("teste.txt", b"ola escrita\n" * 100):
        errors.append("write teste.txt falhou")
    if not write_file("teste.txt", b"versao curta\n"):
        errors.append("overwrite teste.txt falhou")
    recount()
    info2, probs = check_image(img)
    errors += probs
    ent = {e["name"]: e for e in info2["entries"]}
    if "teste.txt" in ent:
        if read_entry(img, info2, ent["teste.txt"]) != \
                b"versao curta\n":
            errors.append("conteudo apos overwrite errado")
    else:
        errors.append("teste.txt desapareceu")
    if not delete_file("teste.txt"):
        errors.append("delete teste.txt falhou")
    recount()
    _, probs = check_image(img)
    errors += probs
    return errors


def selftest():
    # v3 com pastas aninhadas, unicode e ficheiro vazio.
    tree = {
        ".lixo": None,
        "leia-me.txt": b"raiz\n",
        "Documentos/nota.txt": b"doc\n",
        "Documentos/Projetos/fundo.txt": b"fundo" * 300,
        "Músicas/tema.wav": bytes(range(256)) * 20,
        "Imagens/vazio.png": b"",
    }
    img = build_image_v3(tree, size_mb=4)
    info, probs = check_image(img)
    assert not probs, probs
    assert info["magic"] == MAGIC3 and info["version"] == 3
    by_path = {e["path"]: e for e in info["entries"]}
    for path, data in tree.items():
        assert path in by_path, path
        if data is not None:
            assert read_entry(img, info, by_path[path]) == data, path
    assert by_path["Documentos"]["type"] == 1
    assert by_path["Músicas/tema.wav"]["parent"] == \
        by_path["Músicas"]["id"]
    # layout de exemplos
    assert EXT_FOLDERS[".wav"] == "Usuário/Músicas"
    assert EXT_FOLDERS[".avi"] == "Usuário/Vídeos"
    arv = arvore_v08({})
    for d in SISTEMA_DIRS:
        assert d in arv, d
    fab = com_fabrica({})
    pia = [p for p in fab if p.startswith("Sistema/Aplicativos/")
           and p.endswith(".pia")]
    assert len(pia) == 18, pia
    assert "Sistema/Configurações/registro.txt" in fab
    assert not any("Mensagens" in p for p in fab)
    # v2 plano + simulacao + conversao v2->v3 com lixeira literal.
    files = {"ola.txt": b"Ola do PiOSFS!\n",
             ".lixo/velho.txt": b"lixo\n",
             "grande.bin": bytes(range(256)) * 20}
    img2 = build_image_v2(files, size_mb=4)
    info2, probs = check_image(img2)
    assert not probs, probs
    assert not simulate_write_delete_v2(img2)
    img3 = build_image_v3(tree_of(img2), size_mb=4)
    info3, probs = check_image(img3)
    assert not probs, probs
    paths = {e["path"] for e in info3["entries"]}
    assert ".lixo/velho.txt" in paths and ".lixo" in paths
    e = {x["path"]: x for x in info3["entries"]}[".lixo/velho.txt"]
    assert read_entry(img3, info3, e) == b"lixo\n"
    print("selftest OK: v3 pastas/unicode/vazio, v2 plano+simulacao, "
          "conversao v2->v3 (.lixo real)")


def print_listing(info, img):
    used, free = space_info(img, info)
    print(f"{info['magic'].decode()} v{info['version']}, "
          f"{len(info['entries'])} entradas, "
          f"usado {used * BLOCK} bytes, livre {free * BLOCK} bytes "
          f"({info['total']} blocos geridos)")
    for e in sorted(info["entries"], key=lambda x: x["path"]):
        if e["type"] == 1:
            print(f"  {e['path']}/  (pasta, id {e['id']})")
        else:
            print(f"  {e['path']}  {e['size']} bytes  "
                  f"bloco {e['start']}  id {e['id']}")


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("folder", nargs="?")
    ap.add_argument("output", nargs="?")
    ap.add_argument("--size-mb", type=int, default=0,
                    help="tamanho minimo em MB (max. 32 geridos)")
    ap.add_argument("--version", type=int, choices=(2, 3),
                    default=3, help="versao a criar (omissao: 3)")
    ap.add_argument("--layout", choices=("examples", "tree"),
                    default="examples",
                    help="examples: organizar em Documentos/"
                         "Músicas/Imagens/Vídeos (omissao); "
                         "tree: copiar a arvore tal e qual")
    ap.add_argument("--check", metavar="IMG")
    ap.add_argument("--convert", nargs=2, metavar=("IN", "OUT"),
                    help="converter imagem v1/v2/v3 para v3")
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--com-fabrica", action="store_true",
                    help="pré-instalar apps de fábrica .pia em "
                         "Sistema/Aplicativos (+Recuperação)")
    args = ap.parse_args()
    try:
        if args.selftest:
            selftest()
            return
        if args.check:
            img = open(args.check, "rb").read()
            info, probs = check_image(img)
            print(f"{args.check}: ", end="")
            print_listing(info, img)
            errs = simulate_write_delete_v2(img) \
                if info["magic"] == MAGIC2 else []
            for p in probs + errs:
                print("  PROBLEMA:", p)
            if probs or errs:
                sys.exit(1)
            print("  check OK" + (" (incl. simulacao write/delete)"
                                    if info["magic"] == MAGIC2
                                    else " (fsck v3)"))
            return
        if args.convert:
            src, dst = args.convert
            img = open(src, "rb").read()
            info, probs = check_image(img)
            if probs:
                for p in probs:
                    print("  PROBLEMA na origem:", p)
                sys.exit(1)
            out = build_image_v3(tree_of(img),
                                 size_mb=args.size_mb)
            with open(dst, "wb") as f:
                f.write(out)
            info = parse_image(out)
            print(f"{dst}: convertido de {src} para PiOSFS v3, "
                  f"{len(out) // BLOCK} blocos ({len(out)} bytes)")
            print_listing(info, out)
            return
        if not args.folder or not args.output:
            ap.error("PASTA e SAIDA.img obrigatorios "
                     "(ou --check/--convert/--selftest)")
        if args.version == 2:
            files = {}
            for n in sorted(os.listdir(args.folder)):
                p = os.path.join(args.folder, n)
                if os.path.isfile(p):
                    files[n] = open(p, "rb").read()
            img = build_image_v2(files, size_mb=args.size_mb)
        else:
            tree = scan_folder(args.folder, args.layout)
            if args.com_fabrica:
                com_fabrica(tree)
            img = build_image_v3(tree, size_mb=args.size_mb)
        with open(args.output, "wb") as f:
            f.write(img)
        info, probs = check_image(img)
        assert not probs, probs
        print(f"{args.output}: {len(img) // BLOCK} blocos "
              f"({len(img)} bytes), PiOSFS v{args.version}")
        print_listing(info, img)
    except (ValueError, OSError) as exc:
        sys.exit(f"erro: {exc}")


if __name__ == "__main__":
    main()
