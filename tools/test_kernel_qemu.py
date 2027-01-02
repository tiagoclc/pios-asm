#!/usr/bin/env python3
"""Teste QEMU do nucleo v0.8: interrupcoes, escalonador, heap, SMP.

Compila (make) se preciso e corre o kernel8.img no QEMU
raspi3b, conduzindo a shell pela serial: banner, info (EL1),
nucleo (ticks/IRQ a avancar, somas SMP dos nucleos 1-3, heap),
heap (auto-teste), tarefas (A/B/C intercaladas so pela
preempcao do tick), arranque no ecra de inicio de sessao
(guard/1234, troca de senha, q p/ a shell), gui entra/sai
com o heartbeat a correr,
ntp sem rede (fallback honesto, sem RTC).

Prova no emulador, NAO em Pi real: USB/Ethernet/Bluetooth/SD
fisicos continuam por testar em hardware.
Requer: clang, ld.lld, qemu-system-aarch64.
Uso: python3 tools/test_kernel_qemu.py
Desenvolvido por tiagoclc.
"""
import os
import re
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def main():
    subprocess.run(["make"], cwd=ROOT, check=True,
                   capture_output=True, text=True)
    p = subprocess.Popen(
        ["qemu-system-aarch64", "-M", "raspi3b", "-kernel",
         os.path.join(ROOT, "kernel8.img"), "-serial", "stdio",
         "-display", "none", "-monitor", "none"],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    out = b""

    def drain(wait):
        nonlocal out
        time.sleep(wait)
        # leitura nao bloqueante via select
        import select
        while True:
            r, _, _ = select.select([p.stdout], [], [], 0)
            if not r:
                break
            chunk = os.read(p.stdout.fileno(), 65536)
            if not chunk:
                break
            out += chunk

    def send(s, wait=1.6):
        p.stdin.write(s.encode())
        p.stdin.flush()
        drain(wait)

    def type_slow(s, wait=2.0):
        for ch in s:
            p.stdin.write(ch.encode())
            p.stdin.flush()
            drain(0.45)
        drain(wait)

    try:
        drain(25)                   # arranque ate ao ecra de sessao
        type_slow("guard\t1234\n", 3)      # senha inicial
        type_slow("nova-senha\tnova-senha\n", 4)  # troca pedida
        send("q", 2)                # ambiente -> shell
        for cmd in ["info\n", "nucleo\n", "heap\n", "tarefas\n",
                    "nucleo\n", "ntp\n"]:
            send(cmd)
        send("gui\n", 4)
        send("q", 1.5)
        send("nucleo\n")
    finally:
        p.kill()
    text = out.decode(errors="replace")
    print(text)
    checks = []

    def check(name, cond):
        checks.append((name, bool(cond)))
        print(("OK  " if cond else "FALHA ") + name)

    check("banner + prompt", "PiOS-ASM" in text and "@PiOS:" in text)
    check("nucleos secundarios 3/3",
          "Nucleos secundarios online: 3/3" in text)
    check("EL1 apos descida de EL2", "Exception level: 1" in text)
    ticks = [int(m) for m in re.findall(r"ticks=(\d+)", text)]
    check("ticks/IRQ a avancar (%s)" % ticks,
          len(ticks) >= 2 and ticks[-1] > ticks[0] > 0)
    check("somas SMP corretas nos 3 nucleos",
          text.count("5000050000") >= 3)
    check("heap auto-teste OK", "Heap: auto-teste OK" in text)
    m = re.search(r"Tarefas A/B/C[^\n]*\n([ABC]+)", text)
    letters = m.group(1) if m else ""
    check("tarefas A/B/C completas (90 letras)", len(letters) == 90
          and letters.count("A") == 30 and letters.count("B") == 30
          and letters.count("C") == 30)
    check("preempcao intercala (nao e AAA...BBB...CCC)",
          bool(re.search(r"A+B+C+A", letters)))
    check("heartbeat correu", bool(re.search(r"heartbeat=[1-9]", text)))
    check("GUI entrou e saiu (prompt depois)",
          text.count("@PiOS:") >= 7)
    check("ntp sem rede: fallback sem RTC dito",
          "Sem RTC no Pi 3" in text)
    bad = [n for n, ok in checks if not ok]
    print("\n%d/%d verificacoes OK" % (len(checks) - len(bad), len(checks)))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
