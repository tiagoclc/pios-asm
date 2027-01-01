#!/usr/bin/env python3
"""Prova da interface Wi-Fi (Configurações) no Unicorn.

Sem driver SDIO: a lista real vem vazia. Aqui injetam-se
redes de teste (rotulado) nas tabelas wifi_scan_* para
provar selecionar, senha mostrar/ocultar, ligar guardar a
rede conhecida com a senha cifrada ChaCha20-Poly1305
(settings.cfg sem a senha legível), reler/decifrar,
esquecer e Atualizar voltar à lista vazia honesta.
Não prova driver, rádio nem Pi real.
Desenvolvido por tiagoclc.
"""
import importlib.util
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
spec = importlib.util.spec_from_file_location(
    "test_piawm", os.path.join(ROOT, "tools/test_piawm.py"))
piawm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(piawm)
FAILS = []


def check(cond, msg):
    print(("OK  " if cond else "FALHA ") + msg)
    if not cond:
        FAILS.append(msg)


def make_disk(tmp):
    img = os.path.join(tmp, "exemplos.img")
    subprocess.run(
        [sys.executable, os.path.join(ROOT, "tools/mkfs.py"),
         os.path.join(ROOT, "files-exemplo"), img,
         "--size-mb", "32", "--com-fabrica"],
        check=True, capture_output=True)
    piosfs = open(img, "rb").read()
    disk = bytearray(48 * 1024 * 1024)
    ent = 446 + 16
    disk[ent + 4] = 0x83
    struct.pack_into("<I", disk, ent + 8, 4096)
    struct.pack_into("<I", disk, ent + 12, len(piosfs) // 512)
    disk[510] = 0x55
    disk[511] = 0xAA
    disk[4096 * 512:4096 * 512 + len(piosfs)] = piosfs
    return disk


def main():
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = piawm.build_kernel(tmp)
        k = piawm.Kernel(code, syms, make_disk(tmp))
        k.call("fs_mount")
        k.call("users_boot")
        k.call("pia_init_hooks")
        k.call("font_scan_installed")
        k.call("settings_load")
        k.call("apps_init_state")
        # sessão guard (users_boot termina a sessão)
        k.set_word("session_uid", 0)
        k.set_word("session_role", 2)
        k.uc.mem_write(syms["session_name"], b"guard\0")

        def cstr(name, n=128):
            return bytes(k.uc.mem_read(syms[name], n)).split(b"\0")[0]

        # lista vazia honesta sem driver
        k.call("wifi_scan_refresh")
        check(k.word("wifi_scan_n") == 0,
              "sem driver: lista vazia")
        check(k.word("wifi_sel") in (-1, 0xFFFFFFFF),
              "sem driver: nada selecionado")

        # injetar redes de teste (rotulado)
        nets = [("CasaTeste", 82, 1), ("CafeAberto", 45, 0),
                ("Vizinho5G", 63, 1)]
        for i, (name, sig, sec) in enumerate(nets):
            k.uc.mem_write(syms["wifi_scan_names"] + i * 33,
                           name.encode() + b"\0")
            k.uc.mem_write(syms["wifi_scan_signal"] + i,
                           bytes([sig]))
            k.uc.mem_write(syms["wifi_scan_secure"] + i,
                           bytes([sec]))
        k.set_word("wifi_scan_n", len(nets))
        k.set_word("set_section", 1)
        k.call("app_raise", 17)
        k.call("gui_redraw_all")

        # selecionar a protegida e escrever a senha
        k.call("settings_action", 501, 0)
        check(k.word("wifi_sel") == 0, "seleciona CasaTeste")
        check(k.word("wifi_focus") == 1, "foco no campo da senha")
        secret = "segredo-teste-123"
        for ch in secret:
            k.call("settings_key", ord(ch))
        check(cstr("wifi_pass_buf", 64).decode() == secret,
              "senha escrita no campo")
        k.call("wifi_pass_display")
        check(cstr("wifi_pass_disp", 64) == b"*" * len(secret),
              "senha oculta por padrão")
        k.call("settings_action", 511, 0)
        k.call("wifi_pass_display")
        check(cstr("wifi_pass_disp", 64).decode() == secret,
              "Mostrar revela a senha")
        k.call("settings_action", 511, 0)

        # Ligar: guarda conhecida cifrada, sem ligar (sem driver)
        k.call("settings_action", 512, 0)
        check(cstr("cfg_wifi_ssid", 33) == b"CasaTeste",
              "rede conhecida guardada")
        enc = cstr("cfg_wifi_enc", 192)
        check(len(enc) == 56 + 2 * len(secret),
              f"cifrado hex nonce|texto|tag ({len(enc)} chars)")
        check(secret.encode() not in enc,
              "cifrado não contém a senha")
        check(k.word("wifi_connected") == 0,
              "sem driver: não finge ligado")

        # settings.cfg gravado sem senha legível
        buf = syms["md_scratch"] + 1024
        n = k.call("fs_read_file",
                   k.scratch("/Sistema/Configurações/settings.cfg"),
                   buf, 4096)
        cfg = bytes(k.uc.mem_read(buf, max(n, 0)))
        check(b"wifi_rede=CasaTeste" in cfg,
              "settings.cfg tem wifi_rede")
        check(b"wifi_senha_enc=" in cfg,
              "settings.cfg tem wifi_senha_enc")
        check(secret.encode() not in cfg,
              "settings.cfg NÃO contém a senha legível")

        # reler preferências e decifrar com a chave da conta
        k.uc.mem_write(syms["cfg_wifi_ssid"], b"\0" * 33)
        k.uc.mem_write(syms["cfg_wifi_enc"], b"\0" * 192)
        k.uc.mem_write(syms["wifi_pass_buf"], b"\0" * 64)
        k.call("settings_load")
        check(cstr("cfg_wifi_ssid", 33) == b"CasaTeste",
              "releitura restaura a rede conhecida")
        r = k.call("wifi_load_known_pass")
        check(r == 0 and cstr("wifi_pass_buf", 64).decode() == secret,
              "decifra com a chave derivada da conta")

        # cifrado adulterado é recusado (tag Poly1305)
        enc2 = bytearray(cstr("cfg_wifi_enc", 192))
        enc2[30] = ord("0") if enc2[30] != ord("0") else ord("1")
        k.uc.mem_write(syms["cfg_wifi_enc"], bytes(enc2) + b"\0")
        check(k.call("wifi_load_known_pass") != 0,
              "tag inválida recusa decifrar")

        # Esquecer limpa rede e cifrado
        k.call("settings_action", 514, 0)
        check(cstr("cfg_wifi_ssid", 33) == b"" and
              cstr("cfg_wifi_enc", 192) == b"",
              "Esquecer limpa a rede conhecida")

        # Atualizar volta à lista vazia (sem driver)
        k.call("settings_action", 500, 0)
        check(k.word("wifi_scan_n") == 0,
              "Atualizar sem driver: lista vazia")

        # avançado IP manual alterna
        k.call("settings_action", 513, 0)
        check(k.word("wifi_advanced") == 1, "Avançado abre IP manual")
        k.call("gui_redraw_all")
        k.call("settings_action", 513, 0)
        check(k.word("wifi_advanced") == 0, "Voltar às redes")

    print()
    if FAILS:
        print(f"FALHOU: {len(FAILS)}")
        return 1
    print("Wi-Fi interface/senha cifrada: TODOS OK "
          "(dados injetados, sem driver)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
