#!/usr/bin/env python3
"""Capturas reais das interfaces no QEMU raspi3b (v0.9).

Arranca o kernel8.img com a imagem SD, entra na GUI pela
serial (comando gui), conduz com teclas serie (gui_key) e
rato USB emulado quando disponivel, e guarda screendumps
do monitor QEMU convertidos para PNG em screenshots/.

Uso: python3 tools/capture_screens.py [sd.img]
Sem argumento usa /tmp/pios-v09-sd.img.
Desenvolvido por tiagoclc.
"""
import os
import socket
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "screenshots")


class Qemu:
    def __init__(self, sd_img):
        self.ser_path = "/tmp/pios-cap-serial.sock"
        self.mon_path = "/tmp/pios-cap-monitor.sock"
        for p in (self.ser_path, self.mon_path):
            try:
                os.unlink(p)
            except FileNotFoundError:
                pass
        args = ["qemu-system-aarch64", "-M", "raspi3b",
                "-kernel", os.path.join(ROOT, "kernel8.img"),
                "-drive", f"file={sd_img},format=raw,if=sd",
                "-serial", f"unix:{self.ser_path},server,nowait",
                "-monitor", f"unix:{self.mon_path},server,nowait",
                "-display", "none"]  # sem USB emulado: pendura
                # a enumeracao DWC2 no QEMU; teclas serie WASD
        self.p = subprocess.Popen(args, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT)
        for _ in range(50):
            if os.path.exists(self.ser_path) and \
                    os.path.exists(self.mon_path):
                break
            time.sleep(0.2)
        self.ser = socket.socket(socket.AF_UNIX)
        self.ser.connect(self.ser_path)
        self.ser.settimeout(0.3)
        self.mon = socket.socket(socket.AF_UNIX)
        self.mon.connect(self.mon_path)
        self.mon.settimeout(2)
        self.log = b""

    def drain(self, wait=1.0):
        end = time.time() + wait
        while time.time() < end:
            try:
                data = self.ser.recv(65536)
                if data:
                    self.log += data
            except socket.timeout:
                pass

    def send(self, s, wait=1.0):
        if isinstance(s, str):
            s = s.encode()
        self.ser.sendall(s)
        self.drain(wait)

    def monitor(self, cmd, wait=0.6):
        self.mon.sendall((cmd + "\n").encode())
        time.sleep(wait)
        try:
            while True:
                data = self.mon.recv(65536)
                if not data:
                    break
        except socket.timeout:
            pass

    def shot(self, name, wait=1.2):
        self.drain(wait)
        ppm = f"/tmp/pios-cap-{name}.ppm"
        self.monitor(f"screendump {ppm}", 1.0)
        from PIL import Image
        img = Image.open(ppm).convert("RGB")
        os.makedirs(OUT, exist_ok=True)
        path = os.path.join(OUT, name + ".png")
        img.save(path)
        print(f"captura {path} {img.size}")
        return path

    def mouse(self, dx, dy):
        # monitor: movimento relativo do rato emulado
        self.monitor(f"mouse_move {dx} {dy}", 0.4)

    def click(self, button=1):
        self.monitor(f"mouse_button {button}", 0.4)
        self.monitor("mouse_button 0", 0.6)

    def quit(self):
        try:
            self.monitor("quit", 0.5)
        except Exception:
            pass
        self.p.kill()


def main():
    sd = sys.argv[1] if len(sys.argv) > 1 else "/tmp/pios-v09-sd.img"
    q = Qemu(sd)
    try:
        q.drain(3)
        print(q.log.decode(errors="replace")[-2000:])
        q.send("gui\n", 4)
        q.shot("00-teste-ambiente")
        print(q.log.decode(errors="replace")[-2000:])
    finally:
        q.quit()


if __name__ == "__main__":
    main()
