#!/usr/bin/env python3
"""Cria/verifica imagens PiOSFS para a particao 2 do cartao SD.

Uso:
    python3 tools/mkfs.py PASTA SAIDA.img [--size-mb N]
    python3 tools/mkfs.py --check IMAGEM.img
    python3 tools/mkfs.py --selftest

Formato v2 (blocos de 512 bytes, relativos ao inicio da particao):
  bloco 0      superbloco: magic "PIOSFS02", u32 versao=2 @8,
               u32 n_ficheiros @12, u32 table_lba @16,
               u32 table_blocks @20, u32 data_start @24,
               u32 total_blocks @28, u32 bitmap_lba @32,
               u32 bitmap_blocks @36
  table_lba..  tabela (8 blocos, 64 entradas de 64 bytes):
               nome[32] NUL (nome vazio = entrada livre),
               u32 tamanho @32, u32 start_lba (relativo) @36
  bitmap_lba.. bitmap de blocos usados (1 bit/bloco, LSB primeiro);
               cobre ate 65536 blocos (32 MB geridos)
  data_start.. dados contiguos de cada ficheiro

O kernel le imagens v1 ("PIOSFS01") mas so escreve em v2.
Gravar na particao 2 (Linux, cuidado com o dispositivo!):
    sudo dd if=SAIDA.img of=/dev/sdX2 bs=512 conv=notrunc
"""
import argparse, os, struct, sys

BLOCK = 512
MAGIC2 = b"PIOSFS02"
MAGIC1 = b"PIOSFS01"
TABLE_BLOCKS = 8
MAX_MANAGED = 65536


def build_image(files, size_mb=0):
    names = sorted(files)
    if len(names) > 64:
        sys.exit("maximo 64 ficheiros (tabela de 8 blocos)")
    for n in names:
        if len(n.encode()) > 31:
            sys.exit(f"nome demasiado longo (max 31 bytes): {n}")
    table_lba = 1
    data_blocks = sum(max(1, (len(files[n]) + BLOCK - 1) // BLOCK)
                      for n in names)
    total = 1 + TABLE_BLOCKS + 1 + data_blocks
    if size_mb:
        total = max(total, size_mb * 1024 * 1024 // BLOCK)
    while True:
        bitmap_blocks = max(1, (min(total, MAX_MANAGED) + 4095) // 4096)
        bitmap_lba = table_lba + TABLE_BLOCKS
        data_start = bitmap_lba + bitmap_blocks
        if data_start + data_blocks <= total:
            break
        total = data_start + data_blocks
    img = bytearray(total * BLOCK)
    entries, lba = [], data_start
    for n in names:
        data = files[n]
        blocks = max(1, (len(data) + BLOCK - 1) // BLOCK)
        entries.append((n, len(data), lba))
        img[lba * BLOCK:lba * BLOCK + len(data)] = data
        lba += blocks
    struct.pack_into("<8sIIIIIIII", img, 0, MAGIC2, 2, len(names),
                     table_lba, TABLE_BLOCKS, data_start, total,
                     bitmap_lba, bitmap_blocks)
    for i, (n, size, start) in enumerate(entries):
        off = table_lba * BLOCK + i * 64
        img[off:off + len(n.encode())] = n.encode()
        struct.pack_into("<II", img, off + 32, size, start)
    used = set(range(data_start))
    for n, size, start in entries:
        blocks = max(1, (size + BLOCK - 1) // BLOCK)
        used.update(range(start, start + blocks))
    for b in used:
        img[bitmap_lba * BLOCK + b // 8] |= 1 << (b % 8)
    return img


def parse_image(img):
    magic = bytes(img[0:8])
    if magic not in (MAGIC1, MAGIC2):
        raise ValueError(f"magic invalido: {magic!r}")
    ver, count, table_lba, table_blocks, data_start = \
        struct.unpack_from("<IIIII", img, 8)
    total = bitmap_lba = bitmap_blocks = 0
    if magic == MAGIC2:
        total, bitmap_lba, bitmap_blocks = \
            struct.unpack_from("<III", img, 28)
    slots = table_blocks * 8 if magic == MAGIC2 else count
    entries = []
    for i in range(slots):
        off = table_lba * BLOCK + i * 64
        name = bytes(img[off:off + 32]).split(b"\0")[0].decode()
        if not name:
            continue
        size, start = struct.unpack_from("<II", img, off + 32)
        entries.append((name, size, start))
    return dict(magic=magic, version=ver, count=count,
                table_lba=table_lba, table_blocks=table_blocks,
                data_start=data_start, total=total,
                bitmap_lba=bitmap_lba, bitmap_blocks=bitmap_blocks,
                entries=entries)


def check_image(img):
    info = parse_image(img)
    problems = []
    if info["count"] != len(info["entries"]):
        problems.append(f"contagem {info['count']} != entradas "
                        f"{len(info['entries'])}")
    seen = {}
    for name, size, start in info["entries"]:
        blocks = max(1, (size + BLOCK - 1) // BLOCK)
        for b in range(start, start + blocks):
            if b in seen:
                problems.append(f"bloco {b} partilhado por "
                                f"{seen[b]} e {name}")
            seen[b] = name
            if info["magic"] == MAGIC2:
                byte = img[info["bitmap_lba"] * BLOCK + b // 8]
                if not (byte >> (b % 8)) & 1:
                    problems.append(f"bloco {b} de {name} livre no bitmap")
    return info, problems


def simulate_write_delete(img):
    errors = []
    img = bytearray(img)
    info = parse_image(img)
    if info["magic"] != MAGIC2:
        return ["simulacao so para v2"]
    bmp = info["bitmap_lba"] * BLOCK

    def alloc(nblocks):
        run = 0
        for b in range(info["data_start"],
                       min(info["total"], MAX_MANAGED)):
            used = (img[bmp + b // 8] >> (b % 8)) & 1
            run = 0 if used else run + 1
            if run >= nblocks:
                return b - nblocks + 1
        return -1

    def set_bmp(start, nblocks, val):
        for b in range(start, start + nblocks):
            if val:
                img[bmp + b // 8] |= 1 << (b % 8)
            else:
                img[bmp + b // 8] &= ~(1 << (b % 8))

    def write_file(name, data):
        nblocks = max(1, (len(data) + BLOCK - 1) // BLOCK)
        start = alloc(nblocks)
        if start < 0:
            return False
        img[start * BLOCK:start * BLOCK + len(data)] = data
        slot = None
        old = None
        for i in range(info["table_blocks"] * 8):
            off = info["table_lba"] * BLOCK + i * 64
            nm = bytes(img[off:off + 32]).split(b"\0")[0].decode()
            if nm == name:
                slot = i
                old = struct.unpack_from("<II", img, off + 32)
                break
            if not nm and slot is None:
                slot = i
        if slot is None:
            return False
        off = info["table_lba"] * BLOCK + slot * 64
        img[off:off + 64] = bytes(64)
        img[off:off + len(name.encode())] = name.encode()
        struct.pack_into("<II", img, off + 32, len(data), start)
        set_bmp(start, nblocks, 1)
        if old:
            set_bmp(old[1], max(1, (old[0] + BLOCK - 1) // BLOCK), 0)
        return True

    def delete_file(name):
        for i in range(info["table_blocks"] * 8):
            off = info["table_lba"] * BLOCK + i * 64
            nm = bytes(img[off:off + 32]).split(b"\0")[0].decode()
            if nm == name:
                size, start = struct.unpack_from("<II", img, off + 32)
                img[off] = 0
                set_bmp(start, max(1, (size + BLOCK - 1) // BLOCK), 0)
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
    entries = {n: (s, st) for n, s, st in info2["entries"]}
    if "teste.txt" in entries:
        s, st = entries["teste.txt"]
        if bytes(img[st * BLOCK:st * BLOCK + s]) != b"versao curta\n":
            errors.append("conteudo apos overwrite errado")
    else:
        errors.append("teste.txt desapareceu")
    if not delete_file("teste.txt"):
        errors.append("delete teste.txt falhou")
    recount()
    info3, probs = check_image(img)
    errors += probs
    if any(n == "teste.txt" for n, _, _ in info3["entries"]):
        errors.append("teste.txt continua apos delete")
    return errors


def selftest():
    files = {"ola.txt": b"Ola do PiOSFS!\n",
             "grande.bin": bytes(range(256)) * 20}
    img = build_image(files, size_mb=4)
    info, probs = check_image(img)
    assert not probs, probs
    assert info["magic"] == MAGIC2 and info["version"] == 2
    for name, size, start in info["entries"]:
        assert bytes(img[start * BLOCK:start * BLOCK + size]) == files[name]
    errs = simulate_write_delete(img)
    assert not errs, errs
    print("selftest OK: criar v2, reler, simular write/overwrite/delete")


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("folder", nargs="?")
    ap.add_argument("output", nargs="?")
    ap.add_argument("--size-mb", type=int, default=0,
                    help="tamanho minimo em MB (usa >=4 p/ espaco escrita)")
    ap.add_argument("--check", metavar="IMG")
    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args()
    if args.selftest:
        selftest()
        return
    if args.check:
        img = open(args.check, "rb").read()
        info, probs = check_image(img)
        print(f"{args.check}: {info['magic'].decode()} "
              f"v{info['version']}, {len(info['entries'])} ficheiros")
        for n, s, st in info["entries"]:
            print(f"  {n}  {s} bytes  lba {st}")
        errs = simulate_write_delete(img) if info["magic"] == MAGIC2 else []
        for p in probs + errs:
            print("  PROBLEMA:", p)
        if probs or errs:
            sys.exit(1)
        print("  check OK" + (" (incl. simulacao write/delete)"
                                if info["magic"] == MAGIC2 else ""))
        return
    if not args.folder or not args.output:
        ap.error("PASTA e SAIDA.img obrigatorios (ou --check/--selftest)")
    files = {}
    for n in sorted(os.listdir(args.folder)):
        p = os.path.join(args.folder, n)
        if os.path.isfile(p):
            files[n] = open(p, "rb").read()
    img = build_image(files, size_mb=args.size_mb)
    with open(args.output, "wb") as f:
        f.write(img)
    info = parse_image(img)
    print(f"{args.output}: {len(files)} ficheiros, "
          f"{len(img) // BLOCK} blocos ({len(img)} bytes), PiOSFS v2")
    for n, s, st in info["entries"]:
        print(f"  {n}  {s} bytes  lba {st}")


if __name__ == "__main__":
    main()
