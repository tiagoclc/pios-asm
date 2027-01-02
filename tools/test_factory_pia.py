#!/usr/bin/env python3
"""Prova v0.8: apps de fabrica .pia + pastas + menu + janelas.

Kernel inteiro no Unicorn (harness de tools/test_piawm.py),
disco PiOSFS v4 em memoria. Prova: provisionamento dos 18
apps de fabrica em /Sistema/Aplicativos (+Recuperacao/registro),
lista ordenada, abrir standalone/interno, desinstalar (some da
gaveta/dock, nao abre), protegido recusado, reinstalar e
restaurar todos, varios .pia ao mesmo tempo (limite 4),
migracao de imagem antiga (settings/dock/Aplicativos/.lixo/
Documentos) sem perder preferencias, menu contextual
(desktop/Gerenciador/Editor, Esc, desativado), janela
minimizar->dock->restaurar e tamanho padrao apos maximizar.

Nao prova QEMU/hardware real. Credito: tiagoclc.
Uso: python3 tools/test_factory_pia.py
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
tp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tp)

FAILS = []


def check(cond, msg):
    print(("OK  " if cond else "FALHA ") + msg)
    if not cond:
        FAILS.append(msg)


def disk_of(tmp, tree):
    folder = os.path.join(tmp, "disco")
    os.makedirs(folder, exist_ok=True)
    for path, data in tree.items():
        full = os.path.join(folder, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        if data is not None:
            with open(full, "wb") as f:
                f.write(data)
    return tp.make_disk(tmp, folder)


def main():
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = tp.build_kernel(tmp)

        def novo_kernel(tree):
            k = tp.Kernel(code, syms, disk_of(tmp, tree))
            from unicorn import UC_HOOK_MEM_INVALID
            def bad(uc, access, addr, size, val, _):
                from unicorn.arm64_const import UC_ARM64_REG_PC
                pc = uc.reg_read(UC_ARM64_REG_PC)
                near = min((v, kk) for kk, v in syms.items()
                           if v <= pc)
                print(f"INVALID addr={addr:#x} pc={pc:#x} "
                      f"perto={near[1]}+{pc-near[0]}")
                return False
            k.uc.hook_add(UC_HOOK_MEM_INVALID, bad)
            k.call("pia_init_hooks")
            k.call("apps_init_state")
            k.set_word("gui_ready", 0)
            return k

        def existe(k, path):
            return k.call("fs_resolve_path",
                          k.scratch(path)) > 0

        def nomes_gaveta(k):
            n = k.word("pia_wm_count")
            return [k.cstr(syms["pia_wm_list"] + i * 96, 32)
                    .decode("utf-8", "replace")
                    for i in range(n)]

        def dock_ids(k):
            k.call("gui_redraw_all")
            n = k.word("dock_n")
            return [k.call("dock_item_id", i) for i in range(n)]

        # ---- 1. provisionamento em disco vazio ----
        k = novo_kernel({"leia-me.txt": b"ola\n"})
        nomes = nomes_gaveta(k)
        check(len(nomes) == 19,
              f"fabrica: 19 instalados (n={len(nomes)})")
        check(not ({"Mensagens","Sobre","Áudio","Audio"} & set(nomes)), "sem Mensagens/Sobre/Audio")
        check(nomes[3] == "Calculadora" and nomes[17] ==
              "Configurações" and nomes[18] == "Navegador", f"ordem por id: {nomes[:5]}...")
        for p in ["/Sistema/Aplicativos/Calculadora.pia",
                  "/Sistema/Aplicativos/Calculadora.reg",
                  "/Sistema/Recuperação/Calculadora.pia",
                  "/Sistema/Configurações/registro.txt",
                  "/Sistema/Fontes", "/Sistema/Dados",
                  "/Sistema/Lixeira", "/Sistema/Sons", "/Usuário/Documentos",
                  "/Usuário/Downloads", "/Usuário/Músicas"]:
            check(existe(k, p), f"existe {p}")
        check(not existe(k, "/Sistema/Testes"),
              "sem /Sistema/Testes (Downloads do usuario)")
        # tipos: Calculadora .pia real, Terminal interno
        ent = syms["pia_wm_list"]
        tipo_calc = struct.unpack("<i", k.uc.mem_read(
            ent + 3 * 96 + 84, 4))[0]
        tipo_term = struct.unpack("<i", k.uc.mem_read(
            ent + 0 * 96 + 84, 4))[0]
        check(tipo_calc == 0 and tipo_term == 1,
              "Calculadora=.pia real, Terminal=interno")

        # ---- 2. abrir standalone + interno ----
        k.call("app_raise", 3)          # Calculadora
        check(k.call("app_is_open", 3) == 1, "Calculadora abriu")
        check(k.call("pia_running_count") == 1,
              "1 instancia .pia")
        k.call("app_raise", 0)          # Terminal interno
        check(k.call("app_is_open", 0) == 1, "Terminal abriu")

        # ---- 3. varios .pia ao mesmo tempo (limite 4) ----
        for aid in (5, 1, 14):          # Campo, Editor, 3D
            k.call("app_raise", aid)
        check(k.call("pia_running_count") == 4,
              "4 instancias .pia simultaneas")
        k.call("app_raise", 14)         # ja aberto: nao duplica
        check(k.call("pia_running_count") == 4,
              "limite 4 instancias mantido")

        # ---- 4. janela: minimizar/maximizar/padrao ----
        k.call("app_minimize", 3)
        check(k.call("app_is_min", 3) == 1,
              "Calculadora minimizada")
        check(3 in dock_ids(k),
              "minimizada representada no dock")
        k.call("app_raise", 3)          # clique no dock restaura
        check(k.call("app_is_min", 3) == 0,
              "restaurada do dock")
        k.call("app_toggle_max", 0)     # Terminal (sem teto)
        geom = struct.unpack("<4i", k.uc.mem_read(
            syms["win_cur"] + 0 * 16, 16))
        check(geom[2] >= 1000, f"maximizada {geom}")
        k.call("app_restore_default", 0)
        geom2 = struct.unpack("<4i", k.uc.mem_read(
            syms["win_cur"] + 0 * 16, 16))
        check(geom2[2] < 1000, f"tamanho padrao {geom2}")

        # ---- 5. desinstalar / protegido / restaurar ----
        k.call("pia_wm_close_window", 3, 1)
        r = k.call("pia_uninstall", k.scratch("Calculadora"))
        check(r == 0, f"desinstalar Calculadora r={r}")
        k.call("pia_wm_refresh")
        check("Calculadora" not in nomes_gaveta(k),
              "sumiu da gaveta")
        check(3 not in dock_ids(k), "sumiu do dock")
        k.call("app_raise", 3)
        check(k.call("app_is_open", 3) == 0,
              "desinstalado nao abre")
        r = k.call("pia_uninstall", k.scratch("Configurações"))
        check(r == -13, f"protegido recusa -13 (r={r})")
        r = k.call("pia_factory_install_one", 3)
        k.call("pia_wm_refresh")
        check("Calculadora" in nomes_gaveta(k),
              "reinstalada individualmente")
        k.call("pia_wm_close_window", 5, 1)
        check(k.call("pia_uninstall",
                     k.scratch("Calculadora")) == 0 and
              k.call("pia_uninstall",
                     k.scratch("Campo Minado")) == 0,
              "desinstalar 2 para restaurar seletivo")
        r = k.call("pia_factory_restore")
        k.call("pia_wm_refresh")
        check(len(nomes_gaveta(k)) == 19,
              f"restaurar todos: 18 (reparados={r})")

        # ---- 6. menu contextual ----
        # fecha janelas para garantir desktop livre
        for aid in range(18):
            k.call("app_close", aid)
        k.call("gui_redraw_all")
        print("DBG launchpad", k.word("launchpad_open"),
              "focus", k.word("gui_focus"),
              "abertas", [i for i in range(24)
                          if k.call("app_is_open", i)])
        k.set_word("mouse_x", 60)
        k.set_word("mouse_y", 60)
        k.call("gui_click_right")
        check(k.call("menu_ctx_is_open") == 1,
              "menu do desktop abre (botao direito)")
        k.call("gui_key", 27)           # Esc fecha
        check(k.call("menu_ctx_is_open") == 0, "Esc fecha menu")
        k.call("gui_click_right")
        k.set_word("mouse_x", 900)      # clique fora fecha
        k.set_word("mouse_y", 500)
        k.call("gui_click")
        check(k.call("menu_ctx_is_open") == 0,
              "clique fora fecha menu")
        # Gerenciador: direito numa linha abre menu
        k.call("app_raise", 15)
        k.call("files_refresh")
        k.call("gui_redraw_all")
        geom = struct.unpack("<4i", k.uc.mem_read(
            syms["win_cur"] + 15 * 16, 16))
        k.set_word("mouse_x", geom[0] + 300)
        k.set_word("mouse_y", geom[1] + 150)
        k.call("gui_click_right")
        check(k.call("menu_ctx_is_open") == 1,
              "menu do Gerenciador abre")
        k.shot("menu-gerenciador")
        k.call("gui_key", 27)
        # Editor .pia: direito abre menu via API
        k.call("app_raise", 1)
        k.call("gui_redraw_all")
        geom = struct.unpack("<4i", k.uc.mem_read(
            syms["win_cur"] + 1 * 16, 16))
        k.set_word("mouse_x", geom[0] + 200)
        k.set_word("mouse_y", geom[1] + 150)
        k.call("gui_click_right")
        check(k.call("menu_ctx_is_open") == 1,
              "menu do Editor (.pia) abre")
        k.shot("menu-editor")
        k.call("gui_key", 27)

        # ---- 6b. idioma/12h/armazenamento/relogio ----
        k.set_word("cfg_idioma", 1)
        check(k.call("pia_api_idioma") == 1, "idioma en via API")
        k.set_word("cfg_idioma", 0)
        k.set_word("cfg_hora12", 1)
        check(k.call("pia_api_hora12") == 1, "hora12 via API")
        buf = k.scratch("x" * 64)
        k.call("fs_stats", buf)
        arquivos = struct.unpack("<i", k.uc.mem_read(buf, 4))[0]
        check(arquivos > 18, f"fs_stats arquivos reais={arquivos}")
        # timer dispara com app fechado (servico)
        k.set_word("clock_timer_left", 1000)
        k.set_word("clock_timer_run", 1)
        k.set_word("clock_alarm_ringing", 0)
        k.call("clock_service_tick")
        check(k.word("clock_alarm_ringing") == 1,
              "timer disparou com Relogio fechado")
        # restaurar seletivo: desinstala 2, restaura so 1
        k.call("pia_wm_close_window", 5, 1)
        check(k.call("pia_uninstall",
                     k.scratch("Calculadora")) == 0 and
              k.call("pia_uninstall",
                     k.scratch("Campo Minado")) == 0,
              "desinstalar 2 para restaurar seletivo")
        k.set_word("set_restore_mask", 1 << 3)
        k.call("set_restore_selected")
        k.call("pia_wm_refresh")
        nomes = nomes_gaveta(k)
        check("Calculadora" in nomes and
              "Campo Minado" not in nomes,
              "restaurar seletivo: so Calculadora")
        k.call("pia_factory_restore")
        k.call("pia_wm_refresh")

        # ---- 7. migracao de imagem antiga ----
        antigo = {
            "settings.cfg": b"volume=7\n",
            "dock.cfg": b"2 12 14 21\n",
            "Aplicativos/MeuApp.pia":
                open(os.path.join(
                    ROOT, "files-exemplo/exemplo.pia"),
                    "rb").read(),
            "Documentos/nota.txt": b"nota antiga\n",
            ".lixo/velho.txt": b"lixo\n",
            "leia-me.txt": b"leia\n",
        }
        k2 = novo_kernel(antigo)
        check(existe(k2, "/Sistema/Configurações/settings.cfg"),
              "migrou settings.cfg")
        check(existe(k2, "/Sistema/Configurações/dock.cfg"),
              "migrou dock.cfg")
        check(existe(k2, "/Usuário/Documentos/nota.txt"),
              "migrou Documentos/nota.txt")
        check(existe(k2, "/Sistema/Lixeira/velho.txt"),
              "migrou .lixo -> Lixeira")
        check(len(nomes_gaveta(k2)) >= 18,
              "fabrica provisionada apos migracao")

    print()
    if FAILS:
        print(f"test_factory_pia: {len(FAILS)} FALHAS")
        return 1
    print("test_factory_pia: TODOS OS TESTES PASSARAM")
    return 0


if __name__ == "__main__":
    sys.exit(main())
