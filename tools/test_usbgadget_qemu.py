#!/usr/bin/env python3
"""Teste QEMU da depuracao USB/log (usbgadget.S).

raspi4b (QEMU >= 9.2, ver tools/test_raspi4b_qemu.py): o DWC2
emulado responde aos registos mas e so host - nao tem modo
dispositivo/gadget nem forma de enumerar no PC. O resultado
honesto esperado e a linha de arranque com erro 2 (continua em
modo host) e o sistema a seguir para a GUI/shell sem pendurar.
Se um QEMU futuro suportar gadget, a linha "ativa" tambem passa
e fica dito qual das duas saiu.

raspi3b: linha honesta do Pi 3B (sem gadget, registo em memoria)
e, conduzindo a shell pela serie, os comandos usbgadget/log/help.

Enumeracao CDC-ACM real so hardware Pi 4/Pi 5 prova; protocolo e
registos sao provados em tools/test_usbgadget.py (Unicorn).
Uso: python3 tools/test_usbgadget_qemu.py
Desenvolvido por tiagoclc.
"""
import os
import select
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def find_qemu(machine):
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
        if machine in out:
            return c
    return None


def run(qemu, machine, kernel, script, boot_wait=6):
    p = subprocess.Popen(
        [qemu, "-M", machine, "-kernel", os.path.join(ROOT, kernel),
         "-serial", "stdio", "-display", "none"],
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

    try:
        drain(boot_wait)
        for item in script:
            s, wait = item[0], item[1]
            slow = item[2] if len(item) > 2 else 0.05
            for ch in s:
                p.stdin.write(ch.encode())
                p.stdin.flush()
                drain(slow)
            drain(wait)
    finally:
        p.kill()
    return out.decode(errors="replace")


def main():
    checks = []

    def check(name, cond):
        checks.append((name, bool(cond)))
        print(("OK  " if cond else "FALHA ") + name)

    subprocess.run(["make", "placas"], cwd=ROOT, check=True,
                   capture_output=True, text=True)

    qemu4 = find_qemu("raspi4b")
    if not qemu4:
        print("FALHA sem QEMU com raspi4b (precisa >= 9.2)")
        return 1
    print(f"QEMU raspi4b: {qemu4}")
    text = run(qemu4, "raspi4b", "kernel8-2711.img", [])
    print(text)
    check("raspi4b banner + placa Pi 4",
          "PiOS-ASM" in text and "Raspberry Pi 4 (BCM2711" in text)
    ativa = "Depuracao USB (CDC-ACM) ativa" in text
    erro2 = "nao arrancou (erro 2" in text
    check("raspi4b gadget: ativa ou erro 2 honesto (DWC2 QEMU so host)",
          ativa or erro2)
    print("  resultado raspi4b:", "gadget ativa" if ativa else
          "erro 2 (QEMU DWC2 so host, esperado)")
    check("raspi4b arranque segue (SMP/GUI sem pendurar)",
          "Nucleos secundarios online: 3/3" in text)

    qemu3 = find_qemu("raspi3b")
    if not qemu3:
        print("FALHA sem QEMU com raspi3b")
        return 1
    print(f"QEMU raspi3b: {qemu3}")
    text = run(qemu3, "raspi3b", "kernel8.img", [
        ("guard\t1234\n", 3, 0.45),          # inicio de sessao
        ("nova-senha\tnova-senha\n", 4, 0.45),  # troca pedida
        ("q", 2),                   # ambiente -> shell
        ("usbgadget\n", 2),
        ("log\n", 2),
        ("help\n", 2),
    ], boot_wait=25)
    print(text)
    check("raspi3b linha honesta Pi 3B sem gadget + registo",
          "Pi 3B nao tem USB gadget (hub LAN9514)" in text)
    check("raspi3b comando usbgadget mostra estado/registos",
          "USB gadget CDC-ACM: placa Pi 3" in text)
    check("raspi3b comando log mostra registo + cauda",
          "Registo depuracao: bytes=" in text
          and "cauda do registo" in text)
    check("raspi3b help lista usbgadget/log",
          "usbgadget [ligar|desligar|otg]" in text
          and "log [salvar|auto]" in text)

    bad = [n for n, ok in checks if not ok]
    print(f"\n{len(checks) - len(bad)}/{len(checks)} verificacoes OK "
          f"(QEMU, nao hardware)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
