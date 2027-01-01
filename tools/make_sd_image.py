#!/usr/bin/env python3
"""Constroi a imagem completa do cartao SD do PiOS-ASM (v0.6.2).

Layout (128 MiB):
  - MBR com 2 particoes
  - Particao 1: FAT32 64 MiB, tipo 0x0C, bootavel, offset 1 MiB
      bootcode.bin, start.elf, fixup.dat (firmware oficial Raspberry Pi)
      config.txt, kernel8.img (PiOS-ASM)
      BCM43430A1.hcd (patchram Bluetooth)
      LICENCE.broadcom, LICENCE.broadcom_bcm43xx, BCM-LEGAL.txt
  - Particao 2: PiOSFS v2 (imagem de 32 MiB do tools/mkfs.py) em
      particao de 63 MiB tipo 0x83. O fs.S localiza-a pela entrada 2
      do MBR (qualquer tipo); >70001 setores permite o comando sdtest.

FAT32 e escrito em Python puro (sem root, sem loop devices, sem mtools).
Os ficheiros oficiais sao descarregados das fontes oficiais para
tools/firmware/ na primeira execucao (usa --no-download para falhar
em vez de descarregar). Licencas: ver README.

Uso:
  python3 tools/make_sd_image.py [--output pios-asm-pi3-v0.6.2-sd.img]
"""
import argparse
import os
import struct
import subprocess
import sys
import tempfile
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FW_DIR = os.path.join(ROOT, "tools", "firmware")

# nome local -> URL oficial
FIRMWARE = {
    "bootcode.bin": "https://raw.githubusercontent.com/raspberrypi/firmware/stable/boot/bootcode.bin",
    "start.elf": "https://raw.githubusercontent.com/raspberrypi/firmware/stable/boot/start.elf",
    "fixup.dat": "https://raw.githubusercontent.com/raspberrypi/firmware/stable/boot/fixup.dat",
    "LICENCE.broadcom": "https://raw.githubusercontent.com/raspberrypi/firmware/stable/boot/LICENCE.broadcom",
    "BCM43430A1.hcd": "https://raw.githubusercontent.com/RPi-Distro/bluez-firmware/master/broadcom/BCM43430A1.hcd",
    "BCM-LEGAL.txt": "https://raw.githubusercontent.com/RPi-Distro/bluez-firmware/master/broadcom/BCM-LEGAL.txt",
}

SECTOR = 512
IMG_SIZE = 128 * 1024 * 1024
P1_OFFSET = 1 * 1024 * 1024
P1_SIZE = 64 * 1024 * 1024
P2_OFFSET = P1_OFFSET + P1_SIZE
P2_SIZE = IMG_SIZE - P2_OFFSET  # 63 MiB


def fetch_firmware(no_download=False):
    os.makedirs(FW_DIR, exist_ok=True)
    paths = {}
    for name, url in FIRMWARE.items():
        path = os.path.join(FW_DIR, name)
        if not os.path.exists(path) or os.path.getsize(path) == 0:
            if no_download:
                sys.exit(f"falta {path} (sem --no-download descarrega de {url})")
            print(f"a descarregar {name} de {url}")
            urllib.request.urlretrieve(url, path)
        paths[name] = path
    return paths


# ---------------- FAT32 (escrita, diretorio raiz apenas) ----------------

def lfn_checksum(short11):
    s = 0
    for b in short11:
        s = (((s & 1) << 7) | (s >> 1)) + b
        s &= 0xFF
    return s


def short_name(name, taken):
    base, _, ext = name.rpartition(".")
    if not base:
        base, ext = ext, ""
    clean = "".join(c if c.isalnum() or c in "$%'-_@~`!(){}^#&" else "_"
                    for c in base.upper())
    ext = "".join(c if c.isalnum() else "_" for c in ext.upper())[:3]
    cand = clean[:8]
    n = 1
    while True:
        s = (cand.ljust(8) + ext.ljust(3)).encode("ascii")
        if s not in taken:
            taken.add(s)
            return s
        n += 1
        suffix = f"~{n}"
        cand = clean[:8 - len(suffix)] + suffix


def lfn_entries(name, short11):
    """Entradas LFN (ordem inversa) se o nome nao for 8.3 simples."""
    if name == name.upper() and len(name.split(".")[0]) <= 8 and \
            ("." not in name or len(name.split(".")[1]) <= 3):
        return b""
    raw = name.encode("utf-16-le") + b"\x00\x00"
    raw += b"\xff" * ((26 - len(raw) % 26) % 26)
    chunks = [raw[i:i + 26] for i in range(0, len(raw), 26)]
    cksum = lfn_checksum(short11)
    out = b""
    for i in range(len(chunks) - 1, -1, -1):
        e = bytearray(32)
        e[0] = (i + 1) | (0x40 if i == len(chunks) - 1 else 0)
        c = chunks[i]
        e[1:11] = c[0:10]
        e[11] = 0x0F          # atributo LFN
        e[12] = 0
        e[13] = cksum
        e[14:26] = c[10:22]
        e[26:28] = b"\x00\x00"
        e[28:32] = c[22:26]
        out += bytes(e)
    return out


def build_fat32(files):
    """files: lista (nome, bytes). Devolve imagem da particao FAT32."""
    total_sectors = P1_SIZE // SECTOR
    reserved = 32
    nfats = 2
    spc = 1  # setores por cluster
    # tamanho da FAT iterativo
    fat_sectors = 1
    while True:
        data_sectors = total_sectors - reserved - nfats * fat_sectors
        clusters = data_sectors // spc
        need = ((clusters + 2) * 4 + SECTOR - 1) // SECTOR
        if need <= fat_sectors:
            break
        fat_sectors = need
    data_start = reserved + nfats * fat_sectors

    img = bytearray(P1_SIZE)
    # Boot sector FAT32
    bs = bytearray(SECTOR)
    bs[0:3] = b"\xeb\x58\x90"
    bs[3:11] = b"PIOS-ASM"
    struct.pack_into("<H", bs, 11, SECTOR)       # bytes/setor
    bs[13] = spc                                  # setores/cluster
    struct.pack_into("<H", bs, 14, reserved)      # setores reservados
    bs[16] = nfats
    struct.pack_into("<H", bs, 17, 0)             # entradas raiz (FAT32=0)
    struct.pack_into("<H", bs, 19, 0)             # total16
    bs[21] = 0xF8                                 # media
    struct.pack_into("<H", bs, 22, 0)             # FAT16 size
    struct.pack_into("<H", bs, 24, 63)            # setores/pista
    struct.pack_into("<H", bs, 26, 255)           # cabecas
    struct.pack_into("<I", bs, 28, P1_OFFSET // SECTOR)  # hidden
    struct.pack_into("<I", bs, 32, total_sectors)
    struct.pack_into("<I", bs, 36, fat_sectors)   # FAT32 size
    struct.pack_into("<H", bs, 40, 0)             # flags
    struct.pack_into("<H", bs, 42, 0)             # versao
    struct.pack_into("<I", bs, 44, 2)             # cluster raiz
    struct.pack_into("<H", bs, 48, 1)             # FSInfo
    struct.pack_into("<H", bs, 50, 6)             # backup boot
    bs[64] = 0x80                                 # drive
    bs[66] = 0x29                                 # assinatura estendida
    struct.pack_into("<I", bs, 67, 0x50494F53)    # volume id "PIOS"
    bs[71:82] = b"PIOS-BOOT  "
    bs[82:90] = b"FAT32   "
    bs[510:512] = b"\x55\xaa"
    img[0:SECTOR] = bs
    img[6 * SECTOR:7 * SECTOR] = bs               # backup
    # FSInfo
    fsinfo = bytearray(SECTOR)
    struct.pack_into("<I", fsinfo, 0, 0x41615252)
    struct.pack_into("<I", fsinfo, 484, 0x61417272)
    struct.pack_into("<I", fsinfo, 488, 0xFFFFFFFF)  # free (desconhecido)
    struct.pack_into("<I", fsinfo, 492, 3)           # proximo livre
    struct.pack_into("<I", fsinfo, 508, 0xAA550000)
    img[SECTOR:2 * SECTOR] = fsinfo
    img[7 * SECTOR:8 * SECTOR] = fsinfo

    fat = bytearray(fat_sectors * SECTOR)
    struct.pack_into("<I", fat, 0, 0x0FFFFFF8)    # cluster 0
    struct.pack_into("<I", fat, 4, 0xFFFFFFFF)    # cluster 1
    # Diretorio raiz pode ocupar >1 cluster (rotulo + LFN +
    # entradas): reservar os clusters da raiz ANTES de alocar
    # ficheiros, senao as entradas transbordam para o cluster
    # do primeiro ficheiro e corrompem-no (bootcode.bin).
    n_entries = 1 + sum((len(name) + 12) // 13 + 1 for name, _ in files)
    root_clusters = max(1, (n_entries * 32 + SECTOR * spc - 1) // (SECTOR * spc))
    for i in range(root_clusters):
        c = 2 + i
        nxt = c + 1 if i < root_clusters - 1 else 0x0FFFFFFF
        struct.pack_into("<I", fat, c * 4, nxt)
    next_cluster = 2 + root_clusters

    def alloc(data):
        nonlocal next_cluster
        n = max(1, (len(data) + SECTOR * spc - 1) // (SECTOR * spc))
        first = next_cluster
        for i in range(n):
            c = first + i
            nxt = c + 1 if i < n - 1 else 0x0FFFFFFF
            struct.pack_into("<I", fat, c * 4, nxt)
            off = (data_start + (c - 2) * spc) * SECTOR
            chunk = data[i * SECTOR * spc:(i + 1) * SECTOR * spc]
            img[off:off + len(chunk)] = chunk
        next_cluster += n
        return first

    # diretorio raiz: rotulo + ficheiros
    entries = bytearray()
    vol = bytearray(32)
    vol[0:11] = b"PIOS-BOOT  "
    vol[11] = 0x08
    entries += vol
    taken = set()
    for name, data in files:
        first = alloc(data)
        short = short_name(name, taken)
        entries += lfn_entries(name, short)
        e = bytearray(32)
        e[0:11] = short
        e[11] = 0x20                              # arquivo
        struct.pack_into("<H", e, 20, (first >> 16) & 0xFFFF)
        struct.pack_into("<H", e, 26, first & 0xFFFF)
        struct.pack_into("<I", e, 28, len(data))
        entries += e
    root_off = data_start * SECTOR
    img[root_off:root_off + len(entries)] = entries

    for i in range(nfats):
        off = (reserved + i * fat_sectors) * SECTOR
        img[off:off + len(fat)] = fat
    return bytes(img)


def build_mbr():
    mbr = bytearray(SECTOR)
    parts = [
        (0x80, 0x0C, P1_OFFSET // SECTOR, P1_SIZE // SECTOR),
        (0x00, 0x83, P2_OFFSET // SECTOR, P2_SIZE // SECTOR),
    ]
    for i, (boot, ptype, lba, count) in enumerate(parts):
        off = 446 + i * 16
        mbr[off] = boot
        mbr[off + 1:off + 4] = b"\x00\x02\x00"     # CHS inicial (ignorado)
        mbr[off + 4] = ptype
        mbr[off + 5:off + 8] = b"\xfe\xff\xff"     # CHS final
        struct.pack_into("<I", mbr, off + 8, lba)
        struct.pack_into("<I", mbr, off + 12, count)
    mbr[510:512] = b"\x55\xaa"
    return bytes(mbr)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--output", default=os.path.join(
        os.path.dirname(ROOT), "pios-asm-pi3-v0.6.2-sd.img"))
    ap.add_argument("--no-download", action="store_true")
    args = ap.parse_args()

    fw = fetch_firmware(args.no_download)
    kernel = os.path.join(ROOT, "kernel8.img")
    if not os.path.exists(kernel):
        sys.exit("kernel8.img nao existe — corre `make` primeiro")
    with open(kernel, "rb") as f:
        kernel_data = f.read()
    with open(os.path.join(ROOT, "config.txt"), "rb") as f:
        config_data = f.read()

    files = []
    for name in ["bootcode.bin", "start.elf", "fixup.dat"]:
        files.append((name, open(fw[name], "rb").read()))
    files.append(("config.txt", config_data))
    files.append(("kernel8.img", kernel_data))
    for name in ["BCM43430A1.hcd", "LICENCE.broadcom", "BCM-LEGAL.txt"]:
        files.append((name, open(fw[name], "rb").read()))
    # licencas do nosso codigo (MIT) e da fonte (DejaVu)
    for name in ["LICENSE-MIT-PiOS-ASM.txt", "DejaVu-LICENSE.txt"]:
        files.append((name, open(os.path.join(
            ROOT, "licences", name), "rb").read()))

    # PiOSFS v2 via mkfs.py (32 MiB geridos = maximo do bitmap)
    with tempfile.TemporaryDirectory() as td:
        piosfs = os.path.join(td, "piosfs.img")
        subprocess.run([sys.executable, os.path.join(ROOT, "tools", "mkfs.py"),
                        os.path.join(ROOT, "files-exemplo"), piosfs,
                        "--size-mb", "32"], check=True)
        with open(piosfs, "rb") as f:
            piosfs_data = f.read()
    assert len(piosfs_data) <= P2_SIZE

    img = bytearray(IMG_SIZE)
    img[0:SECTOR] = build_mbr()
    fat = build_fat32(files)
    img[P1_OFFSET:P1_OFFSET + len(fat)] = fat
    img[P2_OFFSET:P2_OFFSET + len(piosfs_data)] = piosfs_data
    with open(args.output, "wb") as f:
        f.write(img)
    print(f"imagem escrita: {args.output} ({len(img)} bytes)")
    for name, data in files:
        print(f"  part1/{name}: {len(data)} bytes")
    print(f"  part2 PiOSFS: {len(piosfs_data)} bytes em particao de {P2_SIZE}")


if __name__ == "__main__":
    main()
