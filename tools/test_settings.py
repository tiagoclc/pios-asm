#!/usr/bin/env python3
"""Verifica a persistencia das Configuracoes (v0.7) no Unicorn.

Kernel inteiro com SD em memoria (PiOSFS v4 do mkfs.py, harness
de test_wallpaper.py): muda volume, tema, ampliacao/rotulos do
dock, som de inicializacao/cliques, rede/Bluetooth e data/hora
base, chama settings_save, zera as variaveis (simula reiniciar)
e settings_load tem de restaurar tudo do settings.cfg.
Sem SD (disco zerado) settings_load mantem os padroes sem crash.

Uso: python3 tools/test_settings.py   (requer make antes)
"""
import os
import struct
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_wallpaper import Kernel, build_symbols, make_disk

PREFS = [
    # (variavel, valor de teste, padrao apos zerar)
    ("cfg_startup_snd", 0, 1),
    ("cfg_click_snd", 1, 0),
    ("cfg_dock_mag", 0, 1),
    ("cfg_dock_labels", 0, 1),
    ("cfg_theme", 1, 0),
    ("cfg_net_on", 0, 1),
    ("cfg_bt_on", 1, 0),
    ("cal_base_year", 2027, 2026),
    ("cal_base_month", 6, 1),
    ("cal_base_day", 15, 1),
]


def main():
    fails = []

    def check(cond, msg):
        print(("OK  " if cond else "FALHA ") + msg)
        if not cond:
            fails.append(msg)

    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build_symbols(tmp)
        disk = make_disk(tmp)
        k = Kernel(code, syms, disk)
        vol = {"v": 35}
        from unicorn.arm64_const import UC_ARM64_REG_X0

        def set_vol(uc):
            vol["v"] = uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF
            k._ret(uc, 0)

        k.hooks[syms["sound_get_volume"]] = \
            lambda uc: k._ret(uc, vol["v"])
        k.hooks[syms["sound_set_volume"]] = set_vol

        for name, val, _ in PREFS:
            k.set_word(name, val)
        k.uc.mem_write(syms["clock_offset"], struct.pack("<q", 3723))
        r = k.call("settings_save")
        check(r == 0, f"settings_save grava no PiOSFS (r={r})")
        cfg = k.read_cfg()
        print("     settings.cfg:\n" + "\n".join(
            "       " + ln for ln in cfg.splitlines()))
        for key in ("volume=35", "tema=1", "rede=0", "bluetooth=1",
                    "ano=2027", "mes=6", "dia=15"):
            check(key in cfg, f"settings.cfg tem {key}")

        # reiniciar: padroes nas variaveis, volume diferente
        for name, _, padrao in PREFS:
            k.set_word(name, padrao)
        k.uc.mem_write(syms["clock_offset"], struct.pack("<q", 0))
        vol["v"] = 80
        k.call("settings_load")
        for name, val, _ in PREFS:
            check(k.word(name) == val,
                  f"{name} restaurado = {val} (veio {k.word(name)})")
        off = struct.unpack("<q", k.uc.mem_read(
            syms["clock_offset"], 8))[0]
        check(off == 3723, f"clock_offset restaurado = 3723 ({off})")
        check(vol["v"] == 35, f"volume restaurado = 35 ({vol['v']})")

        # sem SD: disco zerado, padroes ficam, sem crash
        k2 = Kernel(code, syms, bytearray(len(disk)))
        for name, _, padrao in PREFS:
            k2.set_word(name, padrao)
        k2.call("settings_load")
        check(all(k2.word(n) == p for n, _, p in PREFS),
              "sem SD: settings_load mantem padroes")

    print("FALHOU: " + ", ".join(fails) if fails
          else "Configuracoes: persistencia OK.")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
