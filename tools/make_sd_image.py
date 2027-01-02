#!/usr/bin/env python3
"""Constroi a imagem completa do cartao SD do PiOS-ASM (v0.12).

Layout (omissao: cartao de 2 GiB; --size-gb/--size-mb muda):
  - MBR com 2 particoes
  - Particao 1: FAT32 64 MiB (omissao; --p1-mb 33 = minimo
    FAT32 valido, >=65525 clusters de 512 B), tipo 0x0C,
    bootavel, offset 1 MiB
      bootcode.bin, start.elf, fixup.dat (firmware oficial Raspberry Pi)
      config.txt (seccoes [pi3]/[pi4]/[pi5]), kernel8.img
      (Pi 3), kernel8-2711.img (Pi 4) e kernel_2712.img
      (Pi 5) quando compilados (make placas). So o Pi 3
      esta provado (QEMU raspi3b); Pi 4/Pi 5 por provar.
      BCM43430A1.hcd (patchram Bluetooth)
      LICENCE.broadcom, LICENCE.broadcom_bcm43xx, BCM-LEGAL.txt
  - Particao 2: PiOSFS v4 (tools/mkfs.py) a ocupar o resto do
      cartao (tipo 0x83): a area gerida e a particao inteira,
      em GB conforme o tamanho escolhido; entradas da tabela
      conforme o tamanho (2 GiB -> ~8192). O fs.S localiza-a
      pela entrada 2 do MBR (qualquer tipo). A imagem escreve-se
      esparsa: os zeros nao ocupam disco no PC. Inclui em
      /Sistema/Firmware o firmware Wi-Fi oficial da placa
      (trios .bin/.clm_blob/.txt com nome especifico do modelo
      + licencas Cypress/Synaptics, SHA-256 verificado pelo
      mkfs.py; --board all junta pi3+pi4+pi5 sem duplicar
      nomes nem genericos). O firmware Wi-Fi nao vai na FAT:
      a particao 1 leva so o firmware de arranque de sempre.

FAT32 e escrito em Python puro (sem root, sem loop devices, sem mtools).
Os ficheiros oficiais sao descarregados das fontes oficiais para
firmware/<placa>/ na primeira execucao (usa --no-download para falhar
em vez de descarregar). Licencas: ver README.

Uso:
  python3 tools/make_sd_image.py [--board pi3|pi4|pi5|all]
                                 [--size-gb 2 | --size-mb 42]
                                 [--p1-mb 33]
                                 [--output pios-asm-pi3-v0.12-sd.img]

Imagem minima de distribuicao: --p1-mb 33 --size-mb 42
(1 MiB de alinhamento + 33 MiB FAT32 + 8 MiB PiOSFS; com o
firmware Wi-Fi, o conteudo real da particao 2 vai de
~2,9 MiB (pi5) a ~6,2 MiB (all) com metadados, por isso os
8 MiB continuam a caber e deixam pelo menos ~1,8 MiB livres
p/ o primeiro arranque antes da expansao). Gravada num cartao maior,
expande no primeiro arranque p/ o resto do cartao.

--size-gb aceita o tamanho do cartao (16/32/64/128 confirmado
a gerar; teto do MBR/formato: 2 TiB). Tambem se pode gravar
a imagem pequena (2 GiB) num cartao maior: no primeiro
arranque o kernel le o CSD (CMD9), alarga a particao 2 e o
PiOSFS p/ o resto do cartao, com os arquivos intactos
(fs_expand_if_needed em fs.S; docs/PIOSFS-V4-E-USUARIOS.md).
Desenvolvido por tiagoclc.
"""
import argparse
import os
import struct
import subprocess
import sys
import tempfile
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# Firmware oficial separado por placa: firmware/pi3|pi4|pi5/
# (arquivos + licencas de cada placa; ver firmware/*/README.md
# e docs/PLACAS.md). A imagem de cada placa monta da sua pasta;
# --board all junta os tres conjuntos no mesmo cartao.
FW_BASE = "https://raw.githubusercontent.com/raspberrypi/firmware/stable/boot/"
BT_BASE = "https://raw.githubusercontent.com/RPi-Distro/bluez-firmware/master/broadcom/"

# placa -> (kernel, [(nome local, URL oficial), ...])
BOARD_FIRMWARE = {
    # Pi 3: bootcode.bin + start.elf/fixup.dat (VideoCore IV)
    "pi3": ("kernel8.img", [
        ("bootcode.bin", FW_BASE + "bootcode.bin"),
        ("start.elf", FW_BASE + "start.elf"),
        ("fixup.dat", FW_BASE + "fixup.dat"),
        ("bcm2710-rpi-3-b.dtb", FW_BASE + "bcm2710-rpi-3-b.dtb"),
        ("bcm2710-rpi-3-b-plus.dtb", FW_BASE + "bcm2710-rpi-3-b-plus.dtb"),
        ("LICENCE.broadcom", FW_BASE + "LICENCE.broadcom"),
        ("BCM43430A1.hcd", BT_BASE + "BCM43430A1.hcd"),
        ("BCM-LEGAL.txt", BT_BASE + "BCM-LEGAL.txt"),
    ]),
    # Pi 4: sem bootcode.bin (EEPROM); start4.elf/fixup4.dat
    "pi4": ("kernel8-2711.img", [
        ("start4.elf", FW_BASE + "start4.elf"),
        ("fixup4.dat", FW_BASE + "fixup4.dat"),
        ("bcm2711-rpi-4-b.dtb", FW_BASE + "bcm2711-rpi-4-b.dtb"),
        ("bcm2711-rpi-400.dtb", FW_BASE + "bcm2711-rpi-400.dtb"),
        ("bcm2711-rpi-cm4.dtb", FW_BASE + "bcm2711-rpi-cm4.dtb"),
        ("LICENCE.broadcom", FW_BASE + "LICENCE.broadcom"),
        ("BCM4345C0.hcd", BT_BASE + "BCM4345C0.hcd"),
        ("BCM-LEGAL.txt", BT_BASE + "BCM-LEGAL.txt"),
    ]),
    # Pi 5: sem start.elf (bootloader na EEPROM); so DTB +
    # config.txt + kernel_2712.img. KMS futuro precisa de
    # overlays/vc4-kms-v3d-pi5.dtbo (subpasta: FAT atual so
    # escreve a raiz - por fazer, dito em docs/PLACAS.md).
    "pi5": ("kernel_2712.img", [
        ("bcm2712-rpi-5-b.dtb", FW_BASE + "bcm2712-rpi-5-b.dtb"),
        ("LICENCE.broadcom", FW_BASE + "LICENCE.broadcom"),
        ("BCM4345C0.hcd", BT_BASE + "BCM4345C0.hcd"),
        ("BCM-LEGAL.txt", BT_BASE + "BCM-LEGAL.txt"),
    ]),
}

SECTOR = 512
P1_OFFSET = 1 * 1024 * 1024
P1_SIZE = 64 * 1024 * 1024   # omissao; --p1-mb ajusta (min 33)
P2_OFFSET = P1_OFFSET + P1_SIZE


def set_p1_size(mib):
    """Ajusta a particao 1; FAT32 exige >=65525 clusters
    (com clusters de 512 B, 33 MiB e o minimo em MiB
    inteiros: 66496 clusters)."""
    global P1_SIZE, P2_OFFSET
    size = int(mib * 1024 * 1024)
    size -= size % SECTOR
    total_sectors = size // SECTOR
    reserved, nfats = 32, 2
    fat_sectors = 1
    while True:
        clusters = total_sectors - reserved - nfats * fat_sectors
        need = ((clusters + 2) * 4 + SECTOR - 1) // SECTOR
        if need <= fat_sectors:
            break
        fat_sectors = need
    if clusters < 65525:
        sys.exit(f"particao 1 de {mib} MiB nao e FAT32 valido: "
                 f"{clusters} clusters (< 65525); minimo 33 MiB")
    P1_SIZE = size
    P2_OFFSET = P1_OFFSET + P1_SIZE


def img_size(size_gb, size_mb):
    if size_mb:
        return int(size_mb * 1024 * 1024)
    return int((size_gb or 2) * 1024 * 1024 * 1024)


def fetch_firmware(board, no_download=False):
    """Arquivos oficiais da placa em firmware/<board>/."""
    fw_dir = os.path.join(ROOT, "firmware", board)
    os.makedirs(fw_dir, exist_ok=True)
    paths = {}
    for name, url in BOARD_FIRMWARE[board][1]:
        path = os.path.join(fw_dir, name)
        if not os.path.exists(path) or os.path.getsize(path) == 0:
            if no_download:
                sys.exit(f"falta {path} (sem --no-download descarrega de {url})")
            print(f"a descarregar {board}/{name} de {url}")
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
    # LFN: ceil((len+1)/13) entradas (nome + NUL, 13 chars por
    # entrada) + 1 entrada curta; nomes de 13 chars pedem 2 LFN
    # (a formula antiga contava 1 e a raiz transbordava no Pi 4).
    n_entries = 1 + sum((len(name) + 13) // 13 + 1 for name, _ in files)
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
        if first + n - 2 > clusters:
            sys.exit("conteudo nao cabe na particao 1 FAT32 "
                     f"({P1_SIZE // (1024 * 1024)} MiB); "
                     "aumenta --p1-mb")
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


def build_mbr(total_size):
    mbr = bytearray(SECTOR)
    parts = [
        (0x80, 0x0C, P1_OFFSET // SECTOR, P1_SIZE // SECTOR),
        (0x00, 0x83, P2_OFFSET // SECTOR,
         (total_size - P2_OFFSET) // SECTOR),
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


def copy_sparse(src, out, out_offset, size):
    """Copia src[0:size] p/ out[out_offset:], saltando os
    buracos (SEEK_DATA/SEEK_HOLE; sem isso, varre a zeros)."""
    try:
        pos = 0
        while pos < size:
            try:
                data = os.lseek(src.fileno(), pos, os.SEEK_DATA)
            except OSError:
                break               # sem mais dados
            hole = os.lseek(src.fileno(), data, os.SEEK_HOLE)
            hole = min(hole, size)
            src.seek(data)
            out.seek(out_offset + data)
            restam = hole - data
            while restam > 0:
                chunk = src.read(min(1024 * 1024, restam))
                if not chunk:
                    break
                out.write(chunk)
                restam -= len(chunk)
            pos = hole
        return
    except (AttributeError, OSError):
        pass
    src.seek(0)
    pos = 0
    while pos < size:
        chunk = src.read(min(1024 * 1024, size - pos))
        if not chunk:
            break
        if any(chunk):
            out.seek(out_offset + pos)
            out.write(chunk)
        pos += len(chunk)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--board", choices=["pi3", "pi4", "pi5", "all"],
                    default="pi3",
                    help="placa da imagem (firmware/<placa>/ + kernel "
                         "dessa placa); all = cartao multi-placa")
    ap.add_argument("--output", default=None,
                    help="omissao: ../pios-asm-<placa>-v0.12-sd.img")
    ap.add_argument("--no-download", action="store_true")
    ap.add_argument("--size-gb", type=float, default=0,
                    help="tamanho do cartao em GiB (omissao 2)")
    ap.add_argument("--size-mb", type=float, default=0,
                    help="tamanho do cartao em MiB (testes)")
    ap.add_argument("--p1-mb", type=float, default=0,
                    help="tamanho da particao 1 FAT32 em MiB "
                         "(omissao 64; minimo FAT32 33)")
    args = ap.parse_args()
    if args.p1_mb:
        set_p1_size(args.p1_mb)
    if args.output is None:
        args.output = os.path.join(
            os.path.dirname(ROOT), f"pios-asm-{args.board}-v0.12-sd.img")
    boards = ["pi3", "pi4", "pi5"] if args.board == "all" else [args.board]

    with open(os.path.join(ROOT, "config.txt"), "rb") as f:
        config_data = f.read()
    files = []
    seen = set()
    for board in boards:
        fw = fetch_firmware(board, args.no_download)
        kernel_name = BOARD_FIRMWARE[board][0]
        kernel = os.path.join(ROOT, kernel_name)
        if not os.path.exists(kernel):
            sys.exit(f"{kernel_name} nao existe — corre `make placas` primeiro")
        # firmware + licencas da pasta da placa (sem duplicar
        # nomes partilhados no cartao multi-placa)
        for name, _url in BOARD_FIRMWARE[board][1]:
            if name in seen:
                continue
            seen.add(name)
            files.append((name, open(fw[name], "rb").read()))
        files.append((kernel_name, open(kernel, "rb").read()))
    files.append(("config.txt", config_data))
    # licencas do nosso codigo (MIT) e da fonte (DejaVu)
    for name in ["LICENSE-MIT-PiOS-ASM.txt", "DejaVu-LICENSE.txt"]:
        files.append((name, open(os.path.join(
            ROOT, "licences", name), "rb").read()))

    total_size = img_size(args.size_gb, args.size_mb)
    total_size -= total_size % SECTOR
    p2_size = total_size - P2_OFFSET
    if p2_size < 4 * 1024 * 1024:
        sys.exit("cartao pequeno demais: particao 2 < 4 MiB "
                 "(conteudo+metadados ~2,1 MiB; 8 MiB e a "
                 "margem segura da imagem minima)")
    if total_size // SECTOR > 0x100000000:
        sys.exit("cartao grande demais: teto de 2 TiB "
                 "(MBR + LBA/extents u32 do PiOSFS v4)")
    # PiOSFS v4 via mkfs.py a ocupar a particao 2 inteira
    with tempfile.TemporaryDirectory() as td:
        piosfs = os.path.join(td, "piosfs.img")
        subprocess.run([sys.executable, os.path.join(ROOT, "tools", "mkfs.py"),
                        os.path.join(ROOT, "files-exemplo"), piosfs,
                        "--size-mb", str(p2_size / (1024 * 1024)),
                        "--com-fabrica",
                        "--firmware-wifi", args.board], check=True)
        assert os.path.getsize(piosfs) == p2_size
        fat = build_fat32(files)
        with open(args.output, "wb") as out, \
                open(piosfs, "rb") as src:
            out.truncate(total_size)      # esparsa
            out.seek(0)
            out.write(build_mbr(total_size))
            out.seek(P1_OFFSET)
            out.write(fat)
            # copiar so os extents com dados da particao 2
            # (imagem esparsa: 64 GiB nao se leem a zeros)
            copy_sparse(src, out, P2_OFFSET, p2_size)
    print(f"imagem escrita: {args.output} ({total_size} bytes)")
    for name, data in files:
        print(f"  part1/{name}: {len(data)} bytes")
    print(f"  part2 PiOSFS v4: particao de {p2_size} bytes "
          f"({p2_size / 1024 ** 3:.2f} GiB geridos)")
    # resumo do firmware Wi-Fi injetado em /Sistema/Firmware
    # (nomes/tamanhos fixados em tools/mkfs.py, ja verificados
    # por SHA-256 durante a geracao da particao 2)
    sys.path.insert(0, os.path.join(ROOT, "tools"))
    import mkfs as _mkfs
    nomes = []
    for board in boards:
        for nome in (_mkfs.WIFI_FIRMWARE[board] +
                     _mkfs.WIFI_LICENCES[board]):
            if nome not in nomes:
                nomes.append(nome)
    total_fw = 0
    for nome in nomes:
        tamanho = _mkfs.WIFI_SHA256[nome][0]
        total_fw += tamanho
        print(f"  part2/Sistema/Firmware/{nome}: {tamanho} bytes")
    print(f"  part2/Sistema/Firmware: {len(nomes)} ficheiros, "
          f"{total_fw} bytes")


if __name__ == "__main__":
    main()
