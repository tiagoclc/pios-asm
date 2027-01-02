#!/usr/bin/env python3
"""Provas do firmware Wi-Fi nas imagens SD minimas (v0.12).

Gera pi3/pi4/pi5/all com --p1-mb 33 --size-mb 42 em pasta
temporaria e verifica, lendo as imagens geradas (nao as
constantes de quem as gerou, alem dos conjuntos esperados):

  - tamanho exacto 42 MiB; MBR: particao 1 de 33 MiB FAT32,
    particao 2 de 8 MiB PiOSFS;
  - FAT de arranque inalterada: so firmware de boot/kernel/
    config/licencas de sempre, nenhum brcmfmac* nem licenca
    Wi-Fi na raiz FAT (nomes longos VFAT lidos do diretorio);
  - /Sistema/Firmware no PiOSFS com exactamente o conjunto da
    placa (trios com nome especifico do modelo, sem genericos;
    all = uniao sem duplicar), licencas Cypress/Synaptics da
    placa, tamanho+SHA-256 fixados em tools/mkfs.py (de
    firmware/WIFI.md), entradas marcadas sistema/protegido
    (flags bit0, dono guard) e fsck PiOSFS sem problemas;
  - margem livre na particao 2 de 8 MiB mesmo no "all".

Nao prova driver nem hardware real: prova o conteudo da
imagem que o kernel vai abrir. Uso:
    python3 tools/test_wifi_firmware_imagem.py
Desenvolvido por tiagoclc.
"""
import hashlib
import os
import struct
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mkfs

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FAILS = []


def check(cond, msg):
    print(("OK   " if cond else "FALHA ") + msg)
    if not cond:
        FAILS.append(msg)


# Raiz FAT esperada por placa (firmware de arranque de sempre;
# o firmware Wi-Fi NAO vai aqui).
FAT_ESPERADO = {
    "pi3": ["bootcode.bin", "start.elf", "fixup.dat",
            "bcm2710-rpi-3-b.dtb", "bcm2710-rpi-3-b-plus.dtb",
            "LICENCE.broadcom", "BCM43430A1.hcd", "BCM-LEGAL.txt",
            "kernel8.img", "config.txt",
            "LICENSE-MIT-PiOS-ASM.txt", "DejaVu-LICENSE.txt"],
    "pi4": ["start4.elf", "fixup4.dat", "bcm2711-rpi-4-b.dtb",
            "bcm2711-rpi-400.dtb", "bcm2711-rpi-cm4.dtb",
            "LICENCE.broadcom", "BCM4345C0.hcd", "BCM-LEGAL.txt",
            "kernel8-2711.img", "config.txt",
            "LICENSE-MIT-PiOS-ASM.txt", "DejaVu-LICENSE.txt"],
    "pi5": ["bcm2712-rpi-5-b.dtb", "LICENCE.broadcom",
            "BCM4345C0.hcd", "BCM-LEGAL.txt", "kernel_2712.img",
            "config.txt", "LICENSE-MIT-PiOS-ASM.txt",
            "DejaVu-LICENSE.txt"],
}
FAT_ESPERADO["all"] = list(dict.fromkeys(
    FAT_ESPERADO["pi3"] + FAT_ESPERADO["pi4"] + FAT_ESPERADO["pi5"]))


def particoes(img):
    assert img[510:512] == b"\x55\xaa"
    partes = []
    for i in range(2):
        off = 446 + i * 16
        lba, n = struct.unpack_from("<II", img, off + 8)
        partes.append((img[off + 4], lba * 512, n * 512))
    return partes


def raiz_fat(img, inicio):
    """Nomes (LFN) da raiz FAT32: le BPB, FAT e cadeia da raiz."""
    bs = img[inicio:inicio + 512]
    bps, spc = struct.unpack_from("<HB", bs, 11)
    reservados, nfats = struct.unpack_from("<HB", bs, 14)
    fat_sectores = struct.unpack_from("<I", bs, 36)[0]
    raiz_cluster = struct.unpack_from("<I", bs, 44)[0]
    assert bs[82:90] == b"FAT32   ", bs[82:90]
    fat_off = inicio + reservados * bps
    dados_off = inicio + (reservados + nfats * fat_sectores) * bps

    def cluster_bytes(c):
        off = dados_off + (c - 2) * spc * bps
        return img[off:off + spc * bps]

    nomes, lfn = [], []
    c = raiz_cluster
    while 2 <= c < 0x0FFFFFF8:
        bloco = cluster_bytes(c)
        for i in range(0, len(bloco), 32):
            e = bloco[i:i + 32]
            if e[0] == 0x00:
                return nomes
            if e[0] == 0xE5:
                lfn = []
                continue
            if e[11] == 0x0F:                    # entrada LFN
                bruto = e[1:11] + e[14:26] + e[28:32]
                lfn.append((e[0] & 0x1F, bruto))
                continue
            if e[11] & 0x08:                     # rotulo do volume
                lfn = []
                continue
            if lfn:
                bruto = b"".join(b for _, b in sorted(lfn))
                nome = bruto.decode("utf-16-le").split("\x00")[0]
            else:
                nome = e[0:11].decode("ascii").strip()
            nomes.append(nome)
            lfn = []
        c = struct.unpack_from("<I", img, fat_off + c * 4)[0] \
            & 0x0FFFFFFF
    return nomes


def conjunto_esperado(placa):
    placas = ["pi3", "pi4", "pi5"] if placa == "all" else [placa]
    nomes = []
    for p in placas:
        for nome in mkfs.WIFI_FIRMWARE[p] + mkfs.WIFI_LICENCES[p]:
            if nome not in nomes:
                nomes.append(nome)
    return nomes


def main():
    with tempfile.TemporaryDirectory() as td:
        for placa in ("pi3", "pi4", "pi5", "all"):
            saida = os.path.join(td, f"pios-asm-{placa}-min.img")
            r = subprocess.run(
                [sys.executable,
                 os.path.join(ROOT, "tools", "make_sd_image.py"),
                 "--board", placa, "--p1-mb", "33",
                 "--size-mb", "42", "--no-download",
                 "--output", saida],
                capture_output=True, text=True)
            check(r.returncode == 0,
                  f"{placa}: geracao minima (rc={r.returncode})"
                  + ("" if r.returncode == 0 else "\n" + r.stdout
                     + r.stderr))
            if r.returncode != 0:
                continue
            with open(saida, "rb") as f:
                img = f.read()
            check(len(img) == 42 * 1024 * 1024,
                  f"{placa}: imagem de 42 MiB exactos "
                  f"({len(img)} bytes)")
            (t1, o1, n1), (t2, o2, n2) = particoes(img)
            check((t1, o1, n1) == (0x0C, 1024 * 1024, 33 * 1024 * 1024)
                  and (t2, n2) == (0x83, 8 * 1024 * 1024),
                  f"{placa}: MBR p1 FAT32 33 MiB + p2 8 MiB")
            fat = raiz_fat(img, o1)
            check(sorted(fat) == sorted(FAT_ESPERADO[placa]),
                  f"{placa}: raiz FAT inalterada ({len(fat)} "
                  f"ficheiros, sem firmware Wi-Fi)")
            check(not any(n.startswith("brcmfmac") or
                          "wifi" in n for n in fat),
                  f"{placa}: nenhum brcmfmac*/licenca Wi-Fi na FAT")
            p2 = img[o2:o2 + n2]
            info, probs = mkfs.check_image(p2)
            check(not probs, f"{placa}: fsck PiOSFS limpo {probs}")
            por_caminho = {e["path"]: e for e in info["entries"]}
            pasta = por_caminho.get("Sistema/Firmware")
            check(pasta is not None and pasta["type"] == 1
                  and pasta["flags"] & 1 and pasta["owner"] == 0,
                  f"{placa}: /Sistema/Firmware pasta de sistema "
                  f"(flags={pasta and pasta['flags']}, "
                  f"dono={pasta and pasta['owner']})")
            presentes = sorted(
                e["path"].split("/", 2)[2]
                for e in info["entries"]
                if e["path"].startswith("Sistema/Firmware/")
                and e["type"] == 0)
            esperados = sorted(conjunto_esperado(placa))
            check(presentes == esperados,
                  f"{placa}: conjunto exacto em /Sistema/Firmware "
                  f"({len(presentes)} ficheiros)")
            check(all(".raspberrypi," in n for n in presentes
                      if n.startswith("brcmfmac")),
                  f"{placa}: sem nomes genericos brcmfmac")
            total = 0
            integros = True
            for nome in esperados:
                e = por_caminho[f"Sistema/Firmware/{nome}"]
                dados = mkfs.read_entry(p2, info, e)
                tamanho, sha = mkfs.WIFI_SHA256[nome]
                total += tamanho
                if not (e["size"] == tamanho
                        and hashlib.sha256(dados).hexdigest() == sha
                        and e["flags"] & 1 and e["owner"] == 0):
                    integros = False
                    print(f"      diverge: {nome} size={e['size']} "
                          f"flags={e['flags']} dono={e['owner']}")
            check(integros,
                  f"{placa}: tamanho+SHA-256+protecao de todos "
                  f"({total} bytes de firmware+licencas)")
            livre = info["free_blocks"] * 512
            check(livre > 0,
                  f"{placa}: margem na p2 de 8 MiB "
                  f"(usado {info['used_blocks'] * 512}, "
                  f"livre {livre} bytes)")
            os.remove(saida)   # /tmp pode ser pequeno (tmpfs)
    if FAILS:
        print(f"\n{len(FAILS)} FALHA(S)")
        sys.exit(1)
    print("\ntest_wifi_firmware_imagem OK: pi3/pi4/pi5/all "
          "minimas de 42 MiB, FAT inalterada, "
          "/Sistema/Firmware exacto e integro")


if __name__ == "__main__":
    main()
