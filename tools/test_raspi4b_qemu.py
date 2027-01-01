#!/usr/bin/env python3
"""Teste QEMU raspi4b da imagem Pi 4 (kernel8-2711.img).

O QEMU do sistema (8.2.2) so tem ate raspi3b; raspi4b existe
no QEMU >= 9.2. Este teste usa, por ordem: $QEMU_RASPI4,
~/workspace/qemu-raspi4/build9/qemu-system-aarch64 (compilado
sem sudo, ver docs/PLACAS.md) ou qemu-system-aarch64 do PATH
se ja tiver raspi4b. Sem nenhum, sai com erro claro.

Conduz a shell pela serie (placa/info/nucleo), entra na GUI
e guarda captura rotulada em
screens/41-qemu-raspi4b-inicio-sessao.png.

Emulador NAO e hardware: GENET/xHCI/EMMC2/mailbox reais do
Pi 4 continuam por provar na placa. Pi 5 nao tem maquina
QEMU conhecida; raspi4b e so aproximacao (muda USB,
Ethernet, GPIO/RP1, video, SMP/PSCI).
Uso: python3 tools/test_raspi4b_qemu.py
Desenvolvido por tiagoclc.
"""
import os
import select
import socket
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def find_qemu():
    cands = [os.environ.get("QEMU_RASPI4", ""),
             os.path.expanduser(
                 "~/workspace/qemu-raspi4/build9/qemu-system-aarch64"),
             "qemu-system-aarch64"]
    for c in cands:
        if not c:
            continue
        try:
            out = subprocess.run([c, "-M", "help"], capture_output=True,
                                 text=True, timeout=10).stdout
        except Exception:
            continue
        if "raspi4b" in out:
            ver = subprocess.run([c, "--version"], capture_output=True,
                                 text=True).stdout.splitlines()[0]
            return c, ver
    return None, None


def main():
    qemu, ver = find_qemu()
    if not qemu:
        print("FALHA sem QEMU com raspi4b (precisa >= 9.2; "
              "ver docs/PLACAS.md)")
        return 1
    print(f"QEMU: {qemu}\n{ver}")
    subprocess.run(["make", "pi4"], cwd=ROOT, check=True,
                   capture_output=True, text=True)
    mon = "/tmp/pios-raspi4b-monitor.sock"
    try:
        os.unlink(mon)
    except FileNotFoundError:
        pass
    p = subprocess.Popen(
        [qemu, "-M", "raspi4b", "-kernel",
         os.path.join(ROOT, "kernel8-2711.img"),
         "-serial", "stdio", "-display", "none",
         "-monitor", f"unix:{mon},server,nowait"],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    out = b""

    def drain(wait):
        nonlocal out
        time.sleep(wait)
        while True:
            r, _, _ = select.select([p.stdout], [], [], 0)
            if not r:
                break
            chunk = os.read(p.stdout.fileno(), 65536)
            if not chunk:
                break
            out += chunk

    def send(s, wait=2.0):
        p.stdin.write(s.encode())
        p.stdin.flush()
        drain(wait)

    try:
        drain(6)  # arranque vai direto a GUI (inicio de sessao)
        # captura do ambiente via monitor (PPM -> PNG rotulado)
        ppm = "/tmp/pios-raspi4b.ppm"
        s = socket.socket(socket.AF_UNIX)
        s.connect(mon)
        s.sendall(f"screendump {ppm}\n".encode())
        time.sleep(1.5)
        s.close()
        drain(1)
    finally:
        p.kill()
    text = out.decode(errors="replace")
    print(text)
    shot = os.path.join(ROOT, "screens", "41-qemu-raspi4b-inicio-sessao.png")
    shot_ok = False
    if os.path.exists(ppm) and os.path.getsize(ppm) > 1000:
        try:
            from PIL import Image
            Image.open(ppm).save(shot)
            shot_ok = True
            print(f"captura: {shot}")
        except Exception as e:
            print(f"captura falhou: {e}")
    checks = []

    def check(name, cond):
        checks.append((name, bool(cond)))
        print(("OK  " if cond else "FALHA ") + name)

    check("banner (raspi4b)", "PiOS-ASM" in text)
    check("placa detetada Pi 4", "Raspberry Pi 4 (BCM2711" in text)
    check("sem mismatch de imagem", "AVISO: imagem nao e desta placa"
          not in text)
    check("SMP 3/3 (spin table + MMU)", "Nucleos secundarios online: 3/3" in text)
    check("captura inicio de sessao raspi4b (nao preta)", shot_ok and os.path.getsize(shot) > 10000)
    bad = [n for n, ok in checks if not ok]
    print(f"\n{len(checks) - len(bad)}/{len(checks)} verificacoes OK "
          f"(emulador raspi4b, nao hardware Pi 4)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
