#!/usr/bin/env python3
"""Fluxo de sessao no QEMU raspi3b (sem SD: sessao temporaria
em RAM, dito no ecra; o QEMU nao monta o SD neste
controlador, persistencia prova-se no modelo/Unicorn).

Arranque -> ecra de inicio de sessao -> senha errada recusada
-> guard/1234 -> aviso/troca da senha inicial -> ambiente ->
q p/ a shell com sessao. Capturas em screenshots/
44-qemu-inicio-sessao.png e 45-qemu-trocar-senha-inicial.png.
Configuracoes > Usuarios: tools/capture_usuarios_unicorn.py
(rotulado; sem FS a gaveta do QEMU fica vazia).
Uso: python3 tools/test_login_qemu.py
Desenvolvido por tiagoclc.
"""
import os
import select
import socket
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def main():
    subprocess.run(["make"], cwd=ROOT, check=True,
                   capture_output=True)
    mon = "/tmp/pios-login-monitor.sock"
    try:
        os.unlink(mon)
    except FileNotFoundError:
        pass
    p = subprocess.Popen(
        ["qemu-system-aarch64", "-M", "raspi3b", "-kernel",
         os.path.join(ROOT, "kernel8.img"), "-serial", "stdio",
         "-display", "none", "-monitor",
         f"unix:{mon},server,nowait"],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, cwd=ROOT)
    out = b""
    checks = []

    def check(name, cond):
        checks.append(bool(cond))
        print(("OK   " if cond else "FALHA ") + name, flush=True)

    def drain(wait):
        nonlocal out
        end = time.time() + wait
        while time.time() < end:
            r, _, _ = select.select([p.stdout], [], [], 0.2)
            if r:
                c = os.read(p.stdout.fileno(), 65536)
                if not c:
                    break
                out += c

    def send(s, wait=1.0):
        for ch in s:
            p.stdin.write(ch.encode())
            p.stdin.flush()
            drain(0.45)
        drain(wait)

    def shot(name):
        sk = socket.socket(socket.AF_UNIX)
        sk.connect(mon)
        sk.sendall(f"screendump /tmp/{name}.ppm\n".encode())
        time.sleep(0.8)
        sk.close()
        drain(0.3)
        from PIL import Image
        img = Image.open(f"/tmp/{name}.ppm").convert("RGB")
        return img

    try:
        drain(35)
        img = shot("login")
        check("arranque no ecra de inicio de sessao",
              img.getpixel((512, 200))[0] > 200)
        img.save(os.path.join(ROOT, "screenshots",
                              "44-qemu-inicio-sessao.png"))
        send("guard\t0000\n", 4)
        img = shot("login-erro")
        check("senha errada recusada (continua no login)",
              img.getpixel((512, 200))[0] > 200)
        send("\x7f\x7f\x7f\x7f1234\n", 5)
        img = shot("trocar")
        check("guard/1234 pede troca da senha inicial",
              img.getpixel((512, 200))[0] > 200)
        img.save(os.path.join(
            ROOT, "screenshots",
            "45-qemu-trocar-senha-inicial.png"))
        send("nova-senha\tnova-senha\n", 25)
        img = shot("desktop")
        check("ambiente depois da troca de senha",
              img.getpixel((512, 200))[0] < 80)
        send("q", 3)
        send("info\n", 3)
        text = out.decode(errors="replace")
        check("shell com sessao responde (pish @PiOS:)",
              "@PiOS:" in text)
    finally:
        p.kill()
    print("\n" + ("TODOS OK" if all(checks) else "FALHAS"))
    return 0 if all(checks) else 1


if __name__ == "__main__":
    sys.exit(main())
