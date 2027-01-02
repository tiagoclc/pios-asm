#!/usr/bin/env python3
"""Cria/verifica imagens PiOSFS v4 para a particao 2 do SD.

Uso:
    python3 tools/mkfs.py PASTA SAIDA.img [--size-mb N | --size-gb N]
    python3 tools/mkfs.py PASTA SAIDA.img --layout tree
    python3 tools/mkfs.py PASTA SAIDA.img --com-fabrica \
        --firmware-wifi pi3|pi4|pi5|all
    python3 tools/mkfs.py --check IMAGEM.img
    python3 tools/mkfs.py --selftest

--firmware-wifi injeta em Sistema/Firmware o firmware oficial
do chip Wi-Fi da placa (trios .bin/.clm_blob/.txt com o nome
especifico de cada modelo, de firmware/<placa>/, mais as
licencas Cypress/Synaptics de firmware/; ver firmware/WIFI.md
e docs/WIFI.md). Sem nomes genericos: o
generico 43430 e antigo (sem WPA3) e os restantes genericos
duplicam o conteudo dos especificos. "all" junta os conjuntos
das tres placas sem duplicar nomes (cartao multi-placa).
Cada ficheiro e verificado contra tamanho+SHA-256 fixados
abaixo; falta ou divergencia aborta, nunca gera imagem sem
firmware em silencio. O kernel abre os nomes especificos em
/Sistema/Firmware/ (o PiOSFS marca Sistema/* como sistema/
protegido, dono guard).

Formato v4 (blocos de 512 bytes, relativos ao inicio da
particao; detalhe completo em tools/piosfs4.py e
docs/PIOSFS-V4-E-USUARIOS.md):
  bloco 0/1     superbloco + copia de reserva (CRC32)
  table_lba..   tabela: 1 entrada de 512 B por bloco, nome ate
                255 bytes UTF-8, tamanho u64, pai, tipo, flags
                de sistema, dono, modo, 16 extents inline +
                cadeia de overflow
  bitmap_lba..  bitmap 1 bit/bloco (area gerida = particao
                inteira, em GB conforme o cartao/imagem)
  journal_lba.. diario de transacoes de metadados (64 blocos
                de metadados por transacao no maximo)
  data_start..  dados por extents copy-on-write

So o formato atual v4 e lido/escrito; formatos antigos nao
sao lidos nem convertidos (nunca foram instalados em maquina
real, sem compatibilidade a manter).

Entradas: configuravel com --max-entries; omissao ~1 por
256 KB da area, entre 1024 e 65536 (2 GB -> 8192,
16 GB ou mais -> 65536, o teto da tabela/cache do kernel).
Imagem pequena gravada num cartao maior expande no primeiro
arranque p/ o resto do cartao (kernel, fs_expand_if_needed);
gerar ja no tamanho do cartao com --size-gb tambem funciona
(64 confirmado). Teto do formato: 2 TiB (MBR/LBA/extents u32).
Tamanho: --size-mb/--size-gb e o tamanho exato da area
(particao); sem tamanho, ajusta ao conteudo com folga.
Imagens grandes escrevem-se esparsas (buracos a zero nao
ocupam disco no PC; ao gravar no cartao vao a zeros).

Layout de exemplos: os ficheiros do nivel superior da PASTA
sao organizados em pastas em portugues (Usuário/Documentos,
Músicas, Imagens, Vídeos, Downloads; .cfg em
Sistema/Configurações) e cria-se a estrutura v0.13
(Sistema/... + Usuário/...). Subpastas ja existentes na
PASTA sao copiadas como estao. --layout tree copia a arvore
tal e qual, sem organizar. A imagem nasce com a conta
suprema guard (senha inicial 1234, aviso de troca) em
Sistema/Configurações/usuarios.db.

Gravar na particao 2 (Linux, cuidado com o dispositivo!):
    sudo dd if=SAIDA.img of=/dev/sdX2 bs=512 conv=notrunc

Desenvolvido por tiagoclc.
"""
import argparse
import hashlib
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import piosfs4 as p4

BLOCK = 512
MAGIC4 = p4.MAGIC4
MAX_NAME = 255
MAX_DEPTH = 32

SISTEMA_DIRS = ["Sistema", "Sistema/Configurações",
                "Sistema/Fontes", "Sistema/Aplicativos",
                "Sistema/Dados", "Sistema/Recuperação",
                "Sistema/Lixeira", "Sistema/Sons",
                "Sistema/Firmware",
                "Usuário", "Usuário/Documentos",
                "Usuário/Imagens", "Usuário/Músicas",
                "Usuário/Vídeos", "Usuário/Downloads"]


def arvore_v09(tree):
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
        reg = (f"nome={nome}\nversao=0.12\nautor=tiagoclc\n"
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
        b"PiOS-ASM v0.13: aplicativos de fabrica instalados\n"
    return arvore_v09(tree)


# Firmware Wi-Fi oficial por placa (firmware/WIFI.md): so os
# trios com nome especifico do modelo que cada imagem arranca
# (pelos DTB de firmware/<placa>/). Pi 3: 3B (43430, .bin e o
# build 43436s) + 3B+ (43455). Pi 4: 4B e CM4 com 43455, Pi 400
# e CM4 rev.9 com 43456. Pi 5: 5B (43455). Os nomes genericos
# brcmfmac<chip>-sdio.* ficam de fora: o generico 43430 e a
# versao antiga sem extsae/mfp (sem WPA3) e os genericos
# 43455/43456 sao copias byte a byte dos especificos.
# Conteudos repetidos entre nomes especificos (ex.: o trio
# 43455 do 3B+/4B/CM4/5B) vao repetidos de proposito: o
# kernel escolhe pelo nome do modelo, sem links no PiOSFS.
WIFI_FIRMWARE = {
    "pi3": [
        "brcmfmac43430-sdio.raspberrypi,3-model-b.bin",
        "brcmfmac43430-sdio.raspberrypi,3-model-b.clm_blob",
        "brcmfmac43430-sdio.raspberrypi,3-model-b.txt",
        "brcmfmac43455-sdio.raspberrypi,3-model-b-plus.bin",
        "brcmfmac43455-sdio.raspberrypi,3-model-b-plus.clm_blob",
        "brcmfmac43455-sdio.raspberrypi,3-model-b-plus.txt",
    ],
    "pi4": [
        "brcmfmac43455-sdio.raspberrypi,4-model-b.bin",
        "brcmfmac43455-sdio.raspberrypi,4-model-b.clm_blob",
        "brcmfmac43455-sdio.raspberrypi,4-model-b.txt",
        "brcmfmac43455-sdio.raspberrypi,4-compute-module.bin",
        "brcmfmac43455-sdio.raspberrypi,4-compute-module.clm_blob",
        "brcmfmac43455-sdio.raspberrypi,4-compute-module.txt",
        "brcmfmac43456-sdio.raspberrypi,400.bin",
        "brcmfmac43456-sdio.raspberrypi,400.clm_blob",
        "brcmfmac43456-sdio.raspberrypi,400.txt",
        "brcmfmac43456-sdio.raspberrypi,4-compute-module.bin",
        "brcmfmac43456-sdio.raspberrypi,4-compute-module.clm_blob",
        "brcmfmac43456-sdio.raspberrypi,4-compute-module.txt",
    ],
    "pi5": [
        "brcmfmac43455-sdio.raspberrypi,5-model-b.bin",
        "brcmfmac43455-sdio.raspberrypi,5-model-b.clm_blob",
        "brcmfmac43455-sdio.raspberrypi,5-model-b.txt",
    ],
}
# Licencas que acompanham os binarios de cada placa (textos em
# firmware/): 43430 .clm_blob e 43455 sao Cypress; o .bin do
# 3B (43436s) e o 43456 sao Synaptics. Pi 5 so precisa Cypress.
WIFI_LICENCES = {
    "pi3": ["LICENCE.cypress-wifi.txt",
            "LICENCE.synaptics-wifi.txt"],
    "pi4": ["LICENCE.cypress-wifi.txt",
            "LICENCE.synaptics-wifi.txt"],
    "pi5": ["LICENCE.cypress-wifi.txt"],
}
# nome -> (bytes, SHA-256) fixados de firmware/WIFI.md (fonte
# RPi-Distro/firmware-nonfree, commit 323b1ec66b69...). Nomes
# especificos com o mesmo conteudo partilham tamanho/hash.
_WIFI_43430_BIN = (442211, "68b9bcc9855d91733cd44c21de4cb507c9"
                           "1b0d32d838c0696def5eb96c99e2de")
_WIFI_43430_CLM = (4733, "3376b9c9b32d16bf762e21c7fafb66536"
                         "5070ae240d092498d0d1987c22022aa")
_WIFI_43430_TXT = (1121, "fc3949a4c32f07c18308e7e145c7615be"
                         "314158e7d714a80e04e4791f16495f9")
_WIFI_43455_BIN = (609309, "d608f866582519c0a28d86db43040f4"
                           "f1b98dd1d153e72e9752586546b4a36c3")
_WIFI_43455_CLM = (2676, "9823842cae9fb9a5dd1e5fb31f595516"
                         "ec7deee341354bef30bb3026eee29cc1")
_WIFI_43455_TXT = (2074, "ca709be81a78bdb6932936374f39943a"
                         "cbd7af07fae6151011127599a3ce9e3d")
_WIFI_43456_BIN = (593869, "dc4429f13b59f8c271e940c28b2a197"
                           "455a8e02270fcc7a2f9036aa1e4c739fb")
_WIFI_43456_CLM = (7163, "2dbd7d22fc9af0eb560ceab45b19646d"
                         "211bc7b34a1dd00c6bfac5dd6ba25e8a")
_WIFI_43456_TXT = (2053, "44e0bb322dc1f39a4b0a89f30ffdd28b"
                         "c93f7d7aaf534d06d229fe56f6198194")
WIFI_SHA256 = {
    "brcmfmac43430-sdio.raspberrypi,3-model-b.bin": _WIFI_43430_BIN,
    "brcmfmac43430-sdio.raspberrypi,3-model-b.clm_blob":
        _WIFI_43430_CLM,
    "brcmfmac43430-sdio.raspberrypi,3-model-b.txt": _WIFI_43430_TXT,
    "brcmfmac43455-sdio.raspberrypi,3-model-b-plus.bin":
        _WIFI_43455_BIN,
    "brcmfmac43455-sdio.raspberrypi,3-model-b-plus.clm_blob":
        _WIFI_43455_CLM,
    "brcmfmac43455-sdio.raspberrypi,3-model-b-plus.txt":
        _WIFI_43455_TXT,
    "brcmfmac43455-sdio.raspberrypi,4-model-b.bin": _WIFI_43455_BIN,
    "brcmfmac43455-sdio.raspberrypi,4-model-b.clm_blob":
        _WIFI_43455_CLM,
    "brcmfmac43455-sdio.raspberrypi,4-model-b.txt": _WIFI_43455_TXT,
    "brcmfmac43455-sdio.raspberrypi,4-compute-module.bin":
        _WIFI_43455_BIN,
    "brcmfmac43455-sdio.raspberrypi,4-compute-module.clm_blob":
        _WIFI_43455_CLM,
    "brcmfmac43455-sdio.raspberrypi,4-compute-module.txt":
        _WIFI_43455_TXT,
    "brcmfmac43456-sdio.raspberrypi,400.bin": _WIFI_43456_BIN,
    "brcmfmac43456-sdio.raspberrypi,400.clm_blob": _WIFI_43456_CLM,
    "brcmfmac43456-sdio.raspberrypi,400.txt": _WIFI_43456_TXT,
    "brcmfmac43456-sdio.raspberrypi,4-compute-module.bin":
        _WIFI_43456_BIN,
    "brcmfmac43456-sdio.raspberrypi,4-compute-module.clm_blob":
        _WIFI_43456_CLM,
    "brcmfmac43456-sdio.raspberrypi,4-compute-module.txt":
        _WIFI_43456_TXT,
    "brcmfmac43455-sdio.raspberrypi,5-model-b.bin": _WIFI_43455_BIN,
    "brcmfmac43455-sdio.raspberrypi,5-model-b.clm_blob":
        _WIFI_43455_CLM,
    "brcmfmac43455-sdio.raspberrypi,5-model-b.txt": _WIFI_43455_TXT,
    "LICENCE.cypress-wifi.txt":
        (9258, "9907354e6c53679d74a79c485f24867aa76964503"
               "314aa3d79a4986211953473"),
    "LICENCE.synaptics-wifi.txt":
        (7439, "c1de87a4507d410a00f8d3237e1178de76e0f2dce"
               "1a8987da9bf94f7a2545ea7"),
}


def _wifi_ler_verificado(caminho, nome):
    if not os.path.exists(caminho):
        raise ValueError(
            f"falta firmware Wi-Fi {caminho} "
            f"(ver firmware/WIFI.md)")
    with open(caminho, "rb") as f:
        dados = f.read()
    tamanho, sha = WIFI_SHA256[nome]
    real = hashlib.sha256(dados).hexdigest()
    if len(dados) != tamanho or real != sha:
        raise ValueError(
            f"firmware Wi-Fi {caminho} diverge do fixado em "
            f"firmware/WIFI.md: {len(dados)} bytes sha256={real}, "
            f"esperado {tamanho} bytes sha256={sha}")
    return dados


def com_firmware_wifi(tree, placas):
    """Injeta Sistema/Firmware com os conjuntos das placas.

    placas: "pi3"|"pi4"|"pi5"|"all" ou lista delas. "all"
    junta pi3+pi4+pi5 sem duplicar nomes (licencas partilhadas
    entram uma vez). Os ficheiros ficam sob Sistema/, logo o
    PiOSFS marca-os sistema/protegido (FLAG_SYSTEM, guard)."""
    if isinstance(placas, str):
        placas = [placas]
    if "all" in placas:
        placas = [p for p in placas if p != "all"] + \
            ["pi3", "pi4", "pi5"]
    placas = list(dict.fromkeys(placas))
    for placa in placas:
        if placa not in WIFI_FIRMWARE:
            raise ValueError(f"placa desconhecida: {placa!r} "
                             f"(pi3|pi4|pi5|all)")
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    tree.setdefault("Sistema", None)
    tree.setdefault("Sistema/Firmware", None)
    for placa in placas:
        for nome in WIFI_FIRMWARE[placa]:
            dados = _wifi_ler_verificado(
                os.path.join(root, "firmware", placa, nome), nome)
            destino = f"Sistema/Firmware/{nome}"
            if destino in tree and tree[destino] != dados:
                raise ValueError(f"{destino} ja existe com outro "
                                 f"conteudo na arvore")
            tree[destino] = dados
        for nome in WIFI_LICENCES[placa]:
            dados = _wifi_ler_verificado(
                os.path.join(root, "firmware", nome), nome)
            destino = f"Sistema/Firmware/{nome}"
            if destino in tree and tree[destino] != dados:
                raise ValueError(f"{destino} ja existe com outro "
                                 f"conteudo na arvore")
            tree[destino] = dados
    return tree


EXT_FOLDERS = {}
for _ext in (".txt", ".md", ".csv", ".prs", ".doc", ".rtf"):
    EXT_FOLDERS[_ext] = "Usuário/Documentos"
for _ext in (".wav", ".flac", ".mp3", ".aac", ".m4a", ".ogg",
             ".mid", ".midi"):
    EXT_FOLDERS[_ext] = "Usuário/Músicas"
for _ext in (".bmp", ".jpg", ".jpeg", ".png", ".gif", ".svg",
             ".psd", ".ppm", ".pgm"):
    EXT_FOLDERS[_ext] = "Usuário/Imagens"
for _ext in (".avi", ".mp4", ".mkv", ".mov", ".mjpeg",
             ".h264", ".264"):
    EXT_FOLDERS[_ext] = "Usuário/Vídeos"


def validate_name(name):
    p4.validate_name(name)


def split_path(path):
    parts = [q for q in path.split("/") if q not in ("", ".")]
    if ".." in parts:
        raise ValueError(f"caminho com '..': {path!r}")
    if len(parts) > MAX_DEPTH:
        raise ValueError(f"profundidade > {MAX_DEPTH}: {path!r}")
    for q in parts:
        validate_name(q)
    return parts


def nblocks(size):
    return (size + BLOCK - 1) // BLOCK


def _fit_total_blocks(tree, max_entries=None):
    data_blocks = sum(nblocks(len(d)) for d in tree.values()
                      if d is not None)
    total = max(8192, data_blocks * 2 + 4096)
    while True:
        lay = p4.layout(total, max_entries)
        if lay["data_start"] + data_blocks + 64 <= total:
            return total
        total = lay["data_start"] + data_blocks + 4096


def build_fs(tree, size_mb=0, size_gb=0, max_entries=None,
             sparse=False):
    tree = dict(tree)
    for path in tree:
        split_path(path)
    if size_gb:
        total = int(size_gb * 1024 * 1024 * 1024) // BLOCK
    elif size_mb:
        total = int(size_mb * 1024 * 1024) // BLOCK
    else:
        total = _fit_total_blocks(tree, max_entries)
    lay = p4.layout(total, max_entries)
    data_blocks = sum(nblocks(len(d)) for d in tree.values()
                      if d is not None)
    if lay["data_start"] + data_blocks > total:
        raise ValueError(
            f"conteudo ({data_blocks} blocos) nao cabe na area "
            f"de {total} blocos (metadados ate ao bloco "
            f"{lay['data_start']})")
    return p4.build_v4(tree, total, sparse=sparse,
                       max_entries=max_entries)


def build_image(tree, size_mb=0, size_gb=0, max_entries=None):
    fs = build_fs(tree, size_mb=size_mb, size_gb=size_gb,
                  max_entries=max_entries, sparse=False)
    return fs.disk.image()


def write_image(path, tree, size_mb=0, size_gb=0,
                max_entries=None):
    fs = build_fs(tree, size_mb=size_mb, size_gb=size_gb,
                  max_entries=max_entries, sparse=True)
    total = fs.lay["total"]
    with open(path, "wb") as f:
        f.truncate(total * BLOCK)
        for lba, blk in sorted(fs.disk.data.items()):
            f.seek(lba * BLOCK)
            f.write(blk)
    return fs


class FileDisk:
    """Disco por blocos sobre ficheiro; escrita so em overlay
    (o --check nunca altera a imagem no disco)."""

    def __init__(self, path):
        self.path = path
        self.total = os.path.getsize(path) // BLOCK
        self.sparse = True
        self.writes = 0
        self.crash_after = None
        self.torn_at = None
        self._overlay = {}
        self._f = open(path, "rb")

    def read(self, lba):
        if lba in self._overlay:
            return self._overlay[lba]
        self._f.seek(lba * BLOCK)
        data = self._f.read(BLOCK)
        return data + bytes(BLOCK - len(data))

    def write(self, lba, blk):
        assert len(blk) == BLOCK and 0 <= lba < self.total
        self.writes += 1
        self._overlay[lba] = bytes(blk)

    def flush(self):
        pass

    def close(self):
        self._f.close()


def _info_from_fs(fs):
    entries = []
    for e in fs.entries():
        ent = dict(e)
        ent["path"] = fs.path_of(e["id"])
        ent["start"] = e["extents"][0][0] if e["extents"] else 0
        entries.append(ent)
    total, used, free = fs.space_info()
    return dict(magic=MAGIC4, version=4, count=fs.n_entries,
                table_lba=fs.lay["table_lba"],
                table_blocks=fs.lay["table_blocks"],
                max_entries=fs.lay["max_entries"],
                slots=fs.lay["max_entries"],
                data_start=fs.lay["data_start"],
                data_min=fs.lay.get("data_min",
                                    fs.lay["data_start"]),
                total=total, used_blocks=used, free_blocks=free,
                bitmap_lba=fs.lay["bitmap_lba"],
                bitmap_blocks=fs.lay["bitmap_blocks"],
                journal_lba=fs.lay["journal_lba"],
                journal_blocks=fs.lay["journal_blocks"],
                seq=fs.seq, entries=entries)


def parse_image(img):
    if len(img) < BLOCK:
        raise ValueError("imagem demasiado pequena")
    magic = bytes(img[0:8])
    if magic != MAGIC4:
        raise ValueError(f"magic invalido (so PiOSFS v4): {magic!r}")
    fs = p4.PiOSFS4(p4.Disk.from_image(bytes(img)))
    return _info_from_fs(fs)


def read_entry(img, info, e):
    if e.get("overflow"):
        disk = p4.Disk.from_image(bytes(img))
        fs = p4.PiOSFS4(disk)
        ent = fs.entry(e["id"])
        data = b"".join(disk.read(b)
                        for st, n in fs._all_extents(ent)
                        for b in range(st, st + n))
    else:
        data = b"".join(bytes(img[b * BLOCK:(b + 1) * BLOCK])
                        for st, n in e["extents"]
                        for b in range(st, st + n))
    return data[:e["size"]]


def check_image(img):
    if len(img) < BLOCK or bytes(img[0:8]) != MAGIC4:
        raise ValueError("magic invalido (so PiOSFS v4)")
    fs = p4.PiOSFS4(p4.Disk.from_image(bytes(img)))
    return _info_from_fs(fs), fs.check_image()


def check_file(path):
    with open(path, "rb") as f:
        magic = f.read(8)
    if magic != MAGIC4:
        raise ValueError("magic invalido (so PiOSFS v4)")
    disk = FileDisk(path)
    try:
        fs = p4.PiOSFS4(disk)
        return _info_from_fs(fs), fs.check_image()
    finally:
        disk.close()


def space_info(img, info):
    return info["used_blocks"], info["free_blocks"]


def scan_folder(folder, layout):
    tree = {}
    for base, dirs, files in os.walk(folder):
        dirs.sort()
        rel = os.path.relpath(base, folder)
        for d in dirs:
            q = d if rel == "." else f"{rel}/{d}"
            tree[q.replace(os.sep, "/")] = None
        for fn in sorted(files):
            q = fn if rel == "." else f"{rel}/{fn}"
            q = q.replace(os.sep, "/")
            with open(os.path.join(base, fn), "rb") as fh:
                data = fh.read()
            if layout == "examples" and "/" not in q:
                ext = os.path.splitext(fn)[1].lower()
                if fn.endswith(".cfg"):
                    q = f"Sistema/Configurações/{fn}"
                elif ext in EXT_FOLDERS:
                    q = f"{EXT_FOLDERS[ext]}/{fn}"
                else:
                    q = f"Usuário/Downloads/{fn}"
            tree[q] = data
    if layout == "examples":
        arvore_v09(tree)
    return tree


def selftest():
    nome255 = "á" * 127 + "a"
    tree = {
        "leia-me.txt": b"raiz\n",
        "Usuário/Documentos/nota.txt": b"doc\n",
        "Usuário/Documentos/Projetos/fundo.txt": b"fundo" * 300,
        f"Usuário/Documentos/{nome255}": b"255!",
        "Usuário/Músicas/tema.wav": bytes(range(256)) * 20,
        "Usuário/Imagens/vazio.png": b"",
    }
    img = build_image(tree, size_mb=8)
    info, probs = check_image(img)
    assert not probs, probs
    assert info["magic"] == MAGIC4 and info["version"] == 4
    assert info["max_entries"] == 1024, info["max_entries"]
    by_path = {e["path"]: e for e in info["entries"]}
    for path, data in tree.items():
        assert path in by_path, path
        if data is not None:
            assert read_entry(img, info, by_path[path]) == data, path
    assert "Sistema/Configurações/usuarios.db" in by_path
    assert by_path["Usuário/Documentos"]["type"] == 1
    fs = build_fs(tree, size_gb=2, sparse=True)
    assert fs.lay["max_entries"] == 8192
    assert fs.lay["total"] * BLOCK == 2 * 1024 ** 3
    total, used, free = fs.space_info()
    assert free > 3_900_000, (total, used, free)
    assert fs.check_image() == []
    assert EXT_FOLDERS[".wav"] == "Usuário/Músicas"
    arv = arvore_v09({})
    for d in SISTEMA_DIRS:
        assert d in arv, d
    fab = com_fabrica({})
    pia = [q for q in fab if q.startswith("Sistema/Aplicativos/")
           and q.endswith(".pia")]
    assert len(pia) == 19, pia
    assert "Sistema/Configurações/registro.txt" in fab
    assert "Sistema/Firmware" in fab
    assert not any("Mensagens" in q for q in fab)
    # firmware Wi-Fi: conjuntos exactos por placa, sem
    # genericos, licencas certas, hash/tamanho fixados, e
    # "all" = uniao sem duplicar nomes
    conjuntos = {}
    for placa in ("pi3", "pi4", "pi5", "all"):
        arv = com_firmware_wifi({}, placa)
        nomes = sorted(q.split("/", 2)[2] for q in arv
                       if q.startswith("Sistema/Firmware/")
                       and arv[q] is not None)
        conjuntos[placa] = nomes
        for nome in nomes:
            dados = arv[f"Sistema/Firmware/{nome}"]
            tamanho, sha = WIFI_SHA256[nome]
            assert len(dados) == tamanho, nome
            assert hashlib.sha256(dados).hexdigest() == sha, nome
            if nome.startswith("brcmfmac"):
                assert ".raspberrypi," in nome, nome
    assert conjuntos["pi3"] == sorted(
        WIFI_FIRMWARE["pi3"] + WIFI_LICENCES["pi3"])
    assert conjuntos["pi4"] == sorted(
        WIFI_FIRMWARE["pi4"] + WIFI_LICENCES["pi4"])
    assert conjuntos["pi5"] == sorted(
        WIFI_FIRMWARE["pi5"] + WIFI_LICENCES["pi5"])
    assert "LICENCE.synaptics-wifi.txt" not in conjuntos["pi5"]
    assert conjuntos["all"] == sorted(
        set(conjuntos["pi3"]) | set(conjuntos["pi4"]) |
        set(conjuntos["pi5"]))
    # imagem de 8 MiB (particao 2 da imagem minima de 42 MiB)
    # com o conjunto "all": conteudo integro e protegido
    arv = com_firmware_wifi({}, "all")
    img = build_image(arv, size_mb=8)
    info, probs = check_image(img)
    assert not probs, probs
    by_path = {e["path"]: e for e in info["entries"]}
    assert by_path["Sistema/Firmware"]["type"] == 1
    assert by_path["Sistema/Firmware"]["flags"] & 1
    for nome in conjuntos["all"]:
        e = by_path[f"Sistema/Firmware/{nome}"]
        assert e["flags"] & 1, nome      # sistema/protegido
        assert e["owner"] == 0, nome     # guard
        dados = read_entry(img, info, e)
        assert hashlib.sha256(dados).hexdigest() == \
            WIFI_SHA256[nome][1], nome
    print("selftest OK: v4 pastas/unicode/nome255/vazio, "
          "2 GB esparso, exemplos, fabrica, firmware Wi-Fi "
          "pi3/pi4/pi5/all em 8 MiB")


def fmt_bytes(n):
    if n >= 1024 ** 3:
        return f"{n / 1024 ** 3:.1f}".replace(".", ",") + " GB"
    if n >= 1024 ** 2:
        return f"{n / 1024 ** 2:.1f}".replace(".", ",") + " MB"
    return f"{n} bytes"


def print_listing(info):
    print(f"{info['magic'].decode()} v{info['version']}, "
          f"{len(info['entries'])} entradas "
          f"(max {info['max_entries']}), "
          f"usado {fmt_bytes(info['used_blocks'] * BLOCK)}, "
          f"livre {fmt_bytes(info['free_blocks'] * BLOCK)} "
          f"({info['total']} blocos geridos)")
    for e in sorted(info["entries"], key=lambda x: x["path"]):
        if e["type"] == 1:
            print(f"  {e['path']}/  (pasta, id {e['id']})")
        else:
            print(f"  {e['path']}  {e['size']} bytes  id {e['id']}")


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("folder", nargs="?")
    ap.add_argument("output", nargs="?")
    ap.add_argument("--size-mb", type=float, default=0,
                    help="tamanho exato da area em MiB")
    ap.add_argument("--size-gb", type=float, default=0,
                    help="tamanho exato da area em GiB")
    ap.add_argument("--max-entries", type=int, default=0,
                    help="entradas da tabela (1024..65536; "
                         "omissao conforme o tamanho)")
    ap.add_argument("--layout", choices=("examples", "tree"),
                    default="examples",
                    help="examples: organizar em Usuário/... "
                         "(omissao); tree: copiar tal e qual")
    ap.add_argument("--check", metavar="IMG")
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--com-fabrica", action="store_true",
                    help="pré-instalar apps de fábrica .pia em "
                         "Sistema/Aplicativos (+Recuperação)")
    ap.add_argument("--firmware-wifi",
                    choices=("pi3", "pi4", "pi5", "all"),
                    default=None,
                    help="injetar em Sistema/Firmware o firmware "
                         "Wi-Fi oficial da placa (trios com nome "
                         "especifico + licencas Cypress/Synaptics, "
                         "SHA-256 verificado); all junta as tres")
    args = ap.parse_args()
    try:
        if args.selftest:
            selftest()
            return
        if args.check:
            info, probs = check_file(args.check)
            print(f"{args.check}: ", end="")
            print_listing(info)
            for q in probs:
                print("  PROBLEMA:", q)
            if probs:
                sys.exit(1)
            print("  check OK (fsck v4)")
            return
        if not args.folder or not args.output:
            ap.error("PASTA e SAIDA.img obrigatorios "
                     "(ou --check/--selftest)")
        tree = scan_folder(args.folder, args.layout)
        if args.com_fabrica:
            com_fabrica(tree)
        if args.firmware_wifi:
            com_firmware_wifi(tree, args.firmware_wifi)
        write_image(args.output, tree, size_mb=args.size_mb,
                    size_gb=args.size_gb,
                    max_entries=args.max_entries or None)
        info, probs = check_file(args.output)
        assert not probs, probs
        print(f"{args.output}: {info['total']} blocos "
              f"({fmt_bytes(info['total'] * BLOCK)}), PiOSFS v4")
        print_listing(info)
    except (ValueError, OSError) as exc:
        sys.exit(f"erro: {exc}")


if __name__ == "__main__":
    main()
