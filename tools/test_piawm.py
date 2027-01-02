#!/usr/bin/env python3
"""Verifica a integracao .pia no gestor de janelas (apps.S).

Kernel inteiro no Unicorn (como tools/test_wallpaper.py), SD
substituido por disco PiOSFS v4 em memoria, framebuffer em
memoria 1024x768. Instala 4 apps .pia de teste (callbacks
registam eventos), abre um pela gaveta (clique real em
gui_click), e prova: janela criada (titulo/icone/tamanho/
minimos do desc), conteudo desenhado, clique press/release,
tecla, notificacao->toast, redimensionar/maximizar, tick,
dock (temporario + fixado generico em dock.cfg), Alt+Tab,
um-de-cada-vez (-11), veto ao fechar, fechar pelo X, reabrir
por Configuracoes>Aplicativos (Abrir) e sair com retorno 2.
Capturas da gaveta/janela em /tmp/piawm/ (PPM; PNG se PIL).

Nao prova QEMU/hardware/SD real: prova a logica do gestor.
Uso: python3 tools/test_piawm.py   (requer make/clang/unicorn)
Credito: tiagoclc (autor do PiOS-ASM).
"""
import importlib.util
import os
import shutil
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x80000
MEM = 288 * 1024 * 1024
SENTINEL = BASE + MEM - 0x1000
FB = 0x0A000000  # fora do BSS (~139MiB) e das areas .pia (256-272MiB)
PIA_BASE = 0x10000000
PART2_LBA = 4096
DISK_BYTES = 16 * 1024 * 1024
SHOTS = "/tmp/piawm"

spec = importlib.util.spec_from_file_location(
    "make_pia", os.path.join(ROOT, "tools/make_pia.py"))
make_pia = importlib.util.module_from_spec(spec)
spec.loader.exec_module(make_pia)

# App de teste: regista eventos em variaveis (lidas do Unicorn
# pelos simbolos do ELF). Teclas: n=notificacao, v=veto, q=sair(2).
APP_SRC = r"""
.section .text,"ax",@progbits
.global pia_entrada
.global ev_draw, ev_click_n, ev_click_x, ev_click_y
.global ev_click_btn, ev_click_press, ev_key, ev_resize_w
.global ev_resize_h, ev_tick, ev_veto, ev_close_n
pia_entrada:
    mov     w0, #400
    str     w0, [x3, #4]
    mov     w0, #300
    str     w0, [x3, #8]
    mov     w0, #300
    str     w0, [x3, #12]
    mov     w0, #200
    str     w0, [x3, #16]
    mov     w0, #1
    str     w0, [x3, #20]           // flags: quer tick
    adr     x0, desenhar
    str     x0, [x3, #32]
    adr     x0, clique
    str     x0, [x3, #40]
    adr     x0, tecla
    str     x0, [x3, #48]
    adr     x0, redim
    str     x0, [x3, #56]
    adr     x0, fechar
    str     x0, [x3, #64]
    adr     x0, tick
    str     x0, [x3, #72]
    mov     w0, #0
    ret
desenhar:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    adr     x0, ev_draw
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    ldr     w0, =0x00DCE8D0
    ldr     x9, [x19, #56]          // limpar
    blr     x9
    mov     w0, #24
    mov     w1, #24
    adr     x2, txt
    ldr     w3, =0x0017323B
    mov     w4, #2
    ldr     x9, [x19, #48]          // texto
    blr     x9
    mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret
clique:
    adr     x9, ev_click_n
    ldr     w10, [x9]
    add     w10, w10, #1
    str     w10, [x9]
    adr     x9, ev_click_x
    str     w1, [x9]
    adr     x9, ev_click_y
    str     w2, [x9]
    adr     x9, ev_click_btn
    str     w3, [x9]
    adr     x9, ev_click_press
    str     w4, [x9]
    mov     w0, #1
    ret
tecla:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    adr     x9, ev_key
    str     w1, [x9]
    cmp     w1, #'q'
    b.eq    2f
    cmp     w1, #'v'
    b.ne    1f
    adr     x9, ev_veto
    ldr     w10, [x9]
    eor     w10, w10, #1
    str     w10, [x9]
    b       3f
1:  cmp     w1, #'n'
    b.ne    3f
    adr     x0, txt_notif
    ldr     x9, [x19, #352]         // notificacao
    blr     x9
3:  mov     w0, #1
    b       9f
2:  mov     w0, #2                  // pede fechar
9:  ldp     x19, x30, [sp], #16
    ret
redim:
    adr     x9, ev_resize_w
    str     w1, [x9]
    adr     x9, ev_resize_h
    str     w2, [x9]
    mov     w0, #1
    ret
fechar:
    adr     x9, ev_close_n
    ldr     w10, [x9]
    add     w10, w10, #1
    str     w10, [x9]
    adr     x9, ev_veto
    ldr     w0, [x9]
    eor     w0, w0, #1              // veto=1 -> devolve 0
    ret
tick:
    adr     x9, ev_tick
    ldr     w10, [x9]
    add     w10, w10, #1
    str     w10, [x9]
    mov     w0, #1
    ret
txt: .asciz "Teste WM"
txt_notif: .asciz "Ola do app .pia de teste"
.align 3
ev_draw: .word 0
ev_click_n: .word 0
ev_click_x: .word 0
ev_click_y: .word 0
ev_click_btn: .word 0
ev_click_press: .word 0
ev_key: .word 0
ev_resize_w: .word 0
ev_resize_h: .word 0
ev_tick: .word 0
ev_veto: .word 0
ev_close_n: .word 0
"""


def build_kernel(tmp):
    obj = os.path.join(tmp, "boot.o")
    elf = os.path.join(tmp, "kernel.elf")
    img = os.path.join(tmp, "kernel8.img")
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                    os.path.join(ROOT, "boot.S"), "-o", obj],
                   check=True, cwd=ROOT)
    subprocess.run(["ld.lld", "-T", os.path.join(ROOT, "linker.ld"),
                    obj, "-o", elf], check=True)
    subprocess.run(["ld.lld", "--oformat=binary", "-T",
                    os.path.join(ROOT, "linker.ld"), obj, "-o", img],
                   check=True)
    nm = shutil.which("llvm-nm") or shutil.which("nm")
    out = subprocess.run([nm, elf], capture_output=True, text=True)
    syms = {}
    for line in out.stdout.splitlines():
        parts = line.split()
        if len(parts) == 3:
            try:
                syms[parts[2]] = int(parts[0], 16)
            except ValueError:
                pass
    with open(img, "rb") as f:
        return f.read(), syms


def build_test_apps(tmp):
    """4 pacotes .pia com o mesmo codigo, nomes diferentes."""
    src = os.path.join(tmp, "teste.S")
    obj = os.path.join(tmp, "teste.o")
    elf = os.path.join(tmp, "teste.elf")
    with open(src, "w") as f:
        f.write(APP_SRC)
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                    src, "-o", obj], check=True)
    subprocess.run(["ld.lld", "-T", os.path.join(ROOT, "sdk/pia.ld"),
                    obj, "-o", elf], check=True)
    code, entry = make_pia.elf_image_and_entry(elf)
    nm = shutil.which("llvm-nm") or shutil.which("nm")
    out = subprocess.run([nm, elf], capture_output=True, text=True)
    syms = {}
    for line in out.stdout.splitlines():
        parts = line.split()
        if len(parts) == 3:
            try:
                syms[parts[2]] = int(parts[0], 16)
            except ValueError:
                pass
    icon = struct.pack("<4I", 0xFFE88B3A, 0xFF1E7A4F,
                       0xFF20508A, 0xFFFFFFFF)
    folder = os.path.join(tmp, "disco")
    os.makedirs(folder)
    names = ["Teste WM", "App Dois", "App Tres", "App Quatro"]
    for i, nome in enumerate(names):
        pkg = make_pia.build_pia(code, nome, versao="1.0",
                                 autor="tiagoclc", icon=icon,
                                 icon_w=2, icon_h=2,
                                 entry_offset=entry)
        with open(os.path.join(folder, f"app{i}.pia"), "wb") as f:
            f.write(pkg)
    shutil.copy(os.path.join(ROOT, "files-exemplo/exemplo.pia"),
                os.path.join(folder, "exemplo.pia"))
    return folder, names, syms


def make_disk(tmp, folder):
    img = os.path.join(tmp, "v3.img")
    subprocess.run([sys.executable, os.path.join(ROOT, "tools/mkfs.py"),
                    folder, img, "--size-mb", "8", "--layout", "tree"],
                   check=True, capture_output=True)
    with open(img, "rb") as f:
        piosfs = f.read()
    disk = bytearray(DISK_BYTES)
    ent = 446 + 16
    disk[ent + 4] = 0x83
    struct.pack_into("<I", disk, ent + 8, PART2_LBA)
    struct.pack_into("<I", disk, ent + 12, len(piosfs) // 512)
    disk[510] = 0x55
    disk[511] = 0xAA
    disk[PART2_LBA * 512:PART2_LBA * 512 + len(piosfs)] = piosfs
    return disk


class Kernel:
    def __init__(self, code, syms, disk):
        from unicorn import (Uc, UC_ARCH_ARM64, UC_HOOK_CODE,
                             UC_HOOK_MEM_INVALID,
                             UC_MODE_LITTLE_ENDIAN)
        from unicorn.arm64_const import (UC_ARM64_REG_SP,
                                         UC_ARM64_REG_X30)
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, code)
        self.syms = syms
        self.disk = disk
        self.uc.reg_write(UC_ARM64_REG_SP, BASE + MEM - 0x10000)
        # sessao guard (v0.8): sem ela users_perm_path nega
        # escrita em /Sistema e instalacao .pia
        if "session_uid" in syms:
            self.uc.mem_write(syms["session_uid"],
                              struct.pack("<i", 0))
            self.uc.mem_write(syms["session_role"],
                              struct.pack("<i", 2))
            self.uc.mem_write(syms["session_name"], b"guard\0")
        self.uc.mem_write(syms["fb_ptr"], struct.pack("<Q", FB))
        self.uc.mem_write(syms["fb_pitch"], struct.pack("<I", 4096))
        self.hooks = {
            syms["sd_read_blocks"]: self._sd_read,
            syms["sd_write_blocks"]: self._sd_write,
            syms["sound_click"]: lambda uc: self._ret(uc, 0),
            syms["sound_audio_stop"]: lambda uc: self._ret(uc, 0),
            syms["media_tick"]: lambda uc: self._ret(uc, 0),
            syms["mail_tick"]: lambda uc: self._ret(uc, 0),
            syms["print_string"]: lambda uc: self._ret(uc, 0),
            syms["print_dec"]: lambda uc: self._ret(uc, 0),
            syms["uart_putc"]: lambda uc: self._ret(uc, 0),
        }
        for addr in self.hooks:
            self.uc.hook_add(UC_HOOK_CODE, self._hook,
                             begin=addr, end=addr)
        if os.environ.get("PIOS_TRACE_SP"):
            for name in ("pia_factory_ensure", "pia_wm_refresh",
                         "dock_load_config", "trash_refresh",
                         "users_home_path", "fs_resolve_path",
                         "fm_build_tree", "fm_tree_walk",
                         "dock_rebuild", "files_refresh"):
                if name in syms:
                    self.uc.hook_add(
                        UC_HOOK_CODE,
                        lambda uc, a, sz, ud, n=name: print(
                            "SP", n, hex(uc.reg_read(UC_ARM64_REG_SP)),
                            "LR", hex(uc.reg_read(UC_ARM64_REG_X30)),
                            "stk48", hex(int.from_bytes(
                                uc.mem_read(uc.reg_read(
                                    UC_ARM64_REG_SP) + 48, 8),
                                "little"))),
                        begin=syms[name], end=syms[name])
        self.uc.hook_add(UC_HOOK_MEM_INVALID, self._invalid)

    def _ret(self, uc, val):
        from unicorn.arm64_const import (UC_ARM64_REG_PC,
                                         UC_ARM64_REG_X0,
                                         UC_ARM64_REG_X30,
                                         UC_ARM64_REG_SP)
        uc.reg_write(UC_ARM64_REG_X0, val & 0xFFFFFFFFFFFFFFFF)
        uc.reg_write(UC_ARM64_REG_PC, uc.reg_read(UC_ARM64_REG_X30))

    def _sd_read(self, uc):
        from unicorn.arm64_const import (UC_ARM64_REG_X0,
                                         UC_ARM64_REG_X1,
                                         UC_ARM64_REG_X2)
        lba = uc.reg_read(UC_ARM64_REG_X0)
        count = uc.reg_read(UC_ARM64_REG_X1) & 0xFFFFFFFF
        buf = uc.reg_read(UC_ARM64_REG_X2)
        uc.mem_write(buf, bytes(
            self.disk[lba * 512:(lba + count) * 512]))
        self._ret(uc, 0)

    def _sd_write(self, uc):
        from unicorn.arm64_const import (UC_ARM64_REG_X0,
                                         UC_ARM64_REG_X1,
                                         UC_ARM64_REG_X2)
        lba = uc.reg_read(UC_ARM64_REG_X0)
        count = uc.reg_read(UC_ARM64_REG_X1) & 0xFFFFFFFF
        buf = uc.reg_read(UC_ARM64_REG_X2)
        data = bytes(uc.mem_read(buf, count * 512))
        self.disk[lba * 512:(lba + count) * 512] = data
        self._ret(uc, 0)

    def _invalid(self, uc, access, address, size, value, _):
        from unicorn.arm64_const import (UC_ARM64_REG_PC,
                                         UC_ARM64_REG_X0,
                                         UC_ARM64_REG_X1,
                                         UC_ARM64_REG_X2,
                                         UC_ARM64_REG_X30,
                                         UC_ARM64_REG_SP)
        pc = uc.reg_read(UC_ARM64_REG_PC)
        near = sorted((abs(pc - a), n, a) for n, a in self.syms.items())[:3]
        print(f"memoria invalida access={access} addr={address:#x} "
              f"size={size} pc={pc:#x} x0={uc.reg_read(UC_ARM64_REG_X0):#x} "
              f"x1={uc.reg_read(UC_ARM64_REG_X1):#x} "
              f"x2={uc.reg_read(UC_ARM64_REG_X2):#x} "
              f"lr={uc.reg_read(UC_ARM64_REG_X30):#x} "
              f"sp={uc.reg_read(UC_ARM64_REG_SP):#x} perto={near}")
        return False

    def _hook(self, uc, address, size, _):
        fn = self.hooks.get(address)
        if fn:
            fn(uc)

    def call(self, name, x0=0, x1=0, x2=0, x3=0, x4=0, x5=0):
        from unicorn.arm64_const import (UC_ARM64_REG_X0,
                                         UC_ARM64_REG_X1,
                                         UC_ARM64_REG_X2,
                                         UC_ARM64_REG_X3,
                                         UC_ARM64_REG_X4, UC_ARM64_REG_X5,
                                         UC_ARM64_REG_X30)
        for reg, val in ((UC_ARM64_REG_X0, x0), (UC_ARM64_REG_X1, x1),
                         (UC_ARM64_REG_X2, x2), (UC_ARM64_REG_X3, x3),
                         (UC_ARM64_REG_X4, x4), (UC_ARM64_REG_X5, x5)):
            self.uc.reg_write(reg, val & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(UC_ARM64_REG_X30, SENTINEL)
        self.uc.emu_start(self.syms[name], SENTINEL,
                          count=2000000000)
        return struct.unpack(
            "<i", struct.pack("<I", self.uc.reg_read(
                UC_ARM64_REG_X0) & 0xFFFFFFFF))[0]

    def word(self, name):
        return struct.unpack("<i", self.uc.mem_read(
            self.syms[name], 4))[0]

    def set_word(self, name, val):
        self.uc.mem_write(self.syms[name], struct.pack("<i", val))

    def byte_at(self, name, idx):
        return self.uc.mem_read(self.syms[name] + idx, 1)[0]

    def cstr(self, addr, maxlen=128):
        data = bytes(self.uc.mem_read(addr, maxlen))
        return data.split(b"\0")[0]

    def put_str(self, addr, s):
        if isinstance(s, str):
            s = s.encode()
        self.uc.mem_write(addr, s + b"\0")
        return addr

    def scratch(self, s):
        return self.put_str(self.syms["md_scratch"], s)

    def pixel(self, x, y):
        return struct.unpack("<I", self.uc.mem_read(
            FB + y * 4096 + x * 4, 4))[0] & 0xFFFFFF

    def shot(self, name):
        os.makedirs(SHOTS, exist_ok=True)
        raw = bytes(self.uc.mem_read(FB, 1024 * 768 * 4))
        ppm = os.path.join(SHOTS, name + ".ppm")
        with open(ppm, "wb") as f:
            f.write(b"P6\n1024 768\n255\n")
            for i in range(0, len(raw), 4):
                f.write(raw[i + 2:i + 3] + raw[i + 1:i + 2] +
                        raw[i:i + 1])
        try:
            from PIL import Image
            img = Image.frombytes("RGBA", (1024, 768), raw, "raw",
                                  "BGRA")
            img.convert("RGB").save(os.path.join(SHOTS, name + ".png"))
        except Exception:
            pass
        return ppm


def main():
    fails = []

    def check(cond, msg):
        print(("OK  " if cond else "FALHA ") + msg)
        if not cond:
            fails.append(msg)

    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build_kernel(tmp)
        folder, names, app_syms = build_test_apps(tmp)
        disk = make_disk(tmp, folder)
        k = Kernel(code, syms, disk)

        def ev(name):
            return struct.unpack("<i", k.uc.mem_read(
                app_syms[name], 4))[0]

        k.call("pia_init_hooks")
        check(k.uc.mem_read(syms["pia_app_count_hook"], 8) != b"\0" * 8,
              "pia_init_hooks registou hooks")
        k.call("fs_mount")  # arranque real monta antes da GUI
        k.call("apps_init_state")
        if os.environ.get("PIOS_TRACE_SP"):
            print("fabrica n=", k.word("pia_wm_count"),
                  [k.cstr(syms["pia_wm_list"] + i * 96, 32)
                   for i in range(k.word("pia_wm_count"))],
                  "erro", k.word("pia_last_error"),
                  "fs_erro", k.word("fs_last_error"),
                  "inst1", k.call("pia_factory_install_one", 1),
                  "fs_erro2", k.word("fs_last_error"))
        k.set_word("gui_ready", 0)  # sem animacoes (delays)

        for i in range(4):
            r = k.call("pia_install", k.scratch(f"/app{i}.pia"))
            check(r in (0, 1), f"instalar app{i}.pia (r={r})")
        k.call("pia_wm_refresh")
        check(k.word("pia_wm_count") == 23,
              f"gaveta: 19 fabrica+4 instaladas (n={k.word('pia_wm_count')})")
        check(k.call("pia_wm_total") == 23, "gaveta: total 19+4=23")
        check(k.call("pia_wm_pages") == 3, "gaveta: 3 paginas")
        # indice do Teste WM na lista
        idx = None
        for i in range(23):
            nome = k.cstr(syms["pia_wm_list"] + i * 96, 32)
            if nome == b"Teste WM":
                idx = i
        check(idx is not None, f"Teste WM na lista (idx={idx})")
        dims = struct.unpack("<I", k.uc.mem_read(
            syms["pia_wm_icon_dims"] + idx * 4, 4))[0]
        check(dims == (2 << 16 | 2), f"icone em cache 2x2 ({dims:#x})")

        # gaveta pagina do Teste WM, captura, clique abre
        entry = idx
        k.set_word("launchpad_page", entry // 8)
        k.set_word("launchpad_open", 1)
        k.call("gui_draw_desktop")
        slot = entry % 8
        cx = 212 + (slot % 4) * 200
        cy = 250 + (slot // 4) * 220
        px = k.pixel(cx - 20, cy - 40)
        check((px >> 16) > 200 and 110 < ((px >> 8) & 0xFF) < 170,
              f"gaveta desenhou icone proprio da instalada ({px:#x})")
        print("     captura:", k.shot("gaveta"))
        k.set_word("mouse_x", cx)
        k.set_word("mouse_y", cy)
        k.call("gui_click")
        check(k.word("pia_running") == 1, "clique na gaveta abriu o app")
        check(k.byte_at("app_open", 19) == 1, "janela slot 19 aberta")
        check(k.word("gui_focus") == 19, "janela .pia com foco")
        check(k.word("launchpad_open") == 0, "gaveta fechou ao abrir")
        check(k.cstr(syms["pia_wm_title"], 64) == b"Teste WM",
              "titulo da janela = nome do app")
        geom = struct.unpack("<4i", k.uc.mem_read(
            syms["win_cur"] + 19 * 16, 16))
        check(geom[2] == 416 and geom[3] == 344,
              f"tamanho do desc 400x300+16/44 (geom={geom})")
        check(k.word("pia_wm_min_w") == 316
              and k.word("pia_wm_min_h") == 244,
              "minimos do desc 300x200+16/44")
        check(ev("ev_draw") >= 1, "desenhar chamado")
        wx, wy, ww, wh = geom
        check(k.pixel(wx + 200, wy + 200) == 0xDCE8D0,
              "conteudo pintado pelo app (limpar)")
        print("     captura:", k.shot("janela-pia"))
        k.call("dock_rebuild")
        dock_ids = [k.byte_at("dock_ids", i)
                    for i in range(k.word("dock_n"))]
        check(19 in dock_ids, f"dock temporario com .pia {dock_ids}")
        k.call("alttab_open", 0)
        alt_ids = [k.byte_at("alttab_ids", i)
                   for i in range(k.word("alttab_n"))]
        check(19 in alt_ids, f"Alt+Tab com .pia {alt_ids}")
        k.set_word("alttab_active", 0)

        # clique press/release no conteudo (50,60 rel. conteudo)
        n0 = ev("ev_click_n")
        k.set_word("mouse_x", wx + 8 + 50)
        k.set_word("mouse_y", wy + 36 + 60)
        k.call("gui_mouse_down")
        check(ev("ev_click_n") == n0 + 1 and ev("ev_click_x") == 50
              and ev("ev_click_y") == 60
              and ev("ev_click_press") == 1,
              "clique pressionado despachado rel. conteudo")
        k.call("gui_mouse_up")
        check(ev("ev_click_n") == n0 + 2
              and ev("ev_click_press") == 0,
              "clique largado despachado")

        # teclas: normal, notificacao->toast
        k.call("gui_key", ord("a"))
        check(ev("ev_key") == ord("a"), "tecla despachada")
        k.call("gui_key", ord("n"))
        check(b"Ola do app" in k.cstr(syms["pia_wm_toast_buf"]),
              "notificacao recolhida para toast")
        k.call("gui_draw_desktop")
        check(k.pixel(512, 32) != 0, "toast desenhado no topo")
        print("     captura:", k.shot("janela-toast"))

        # redimensionar + maximizar/restaurar
        k.call("app_set_geom", 19, wx, wy, 500, 400)
        check(k.word("pia_wm_resize_pending") == 1,
              "resize registado pelo gestor")
        k.call("pia_wm_flush_resize")
        check(ev("ev_resize_w") == 484 and ev("ev_resize_h") == 356,
              "redimensionar despachado (conteudo)")
        k.call("app_toggle_max", 19)
        geom = struct.unpack("<4i", k.uc.mem_read(
            syms["win_cur"] + 19 * 16, 16))
        check(geom == (12, 40, 1000, 632)
              and ev("ev_resize_w") == 984,
              f"maximizar + resize despachado ({geom})")
        k.call("app_toggle_max", 19)
        geom = struct.unpack("<4i", k.uc.mem_read(
            syms["win_cur"] + 19 * 16, 16))
        wx, wy, ww, wh = geom

        # tick periodico
        t0 = ev("ev_tick")
        act = k.call("pia_wm_periodic")
        check(ev("ev_tick") == t0 + 1 and act == 1,
              f"tick despachado, pede redesenho (acao={act})")

        # fixar generico no dock (dock.cfg ID 19)
        k.call("dock_toggle_pin", 19)
        buf = syms["md_scratch"] + 512
        n = k.call("fs_read_file", k.scratch("/Sistema/Configurações/dock.cfg"), buf, 256)
        cfg = bytes(k.uc.mem_read(buf, max(n, 0))).decode("latin1")
        check("19" in cfg.split(), f"dock.cfg com ID 19 ({cfg!r})")
        k.call("dock_toggle_pin", 19)
        favs = [k.byte_at("dock_favorites", i)
                for i in range(k.word("dock_fav_count"))]
        check(19 not in favs, f"desafixar remove do dock {favs}")

        # um de cada vez
        r = k.call("pia_wm_open_by_name", k.scratch("App Dois"))
        check(r == 0 and k.call("pia_running_count") == 2,
              "segundo app abre em janela propria (v0.8)")
        k.call("pia_wm_close_window", 19, 1)
        r = k.call("pia_wm_open_by_name", k.scratch("Teste WM"))
        check(r == 0, "abrir o mesmo app foca a janela")

        # veto ao fechar, depois fechar pelo X
        k.call("gui_key", ord("v"))
        check(k.call("pia_wm_close", 0) == 0
              and k.word("pia_running") == 1,
              "callback fechar vetou (janela fica)")
        k.call("gui_key", ord("v"))
        geom = struct.unpack("<4i", k.uc.mem_read(
            syms["win_cur"] + 19 * 16, 16))
        wx, wy, ww, wh = geom
        k.set_word("mouse_x", wx + ww - 14)
        k.set_word("mouse_y", wy + 14)
        k.call("gui_click")
        check(k.call("pia_running_count") == 1
              and k.byte_at("app_open", 19) == 0
              and k.byte_at("app_open", 20) == 1,
              "fechar pelo X: unload + janela destruida (App Dois fica)")
        check(ev("ev_close_n") >= 2, "fechar despachado")

        # reabrir por Configuracoes > Aplicativos (Abrir)
        k.set_word("set_section", 7)
        k.call("app_raise", 17)
        k.call("gui_draw_desktop")  # popula set_apps_dirents
        di = idx
        check(di is not None,
              f"Configuracoes lista Teste WM.pia (i={di})")
        print("     captura:", k.shot("config-aplicativos"))
        k.call("settings_action", 100 + di, 0)
        check(k.word("pia_running") == 1
              and k.byte_at("app_open", 19) == 1
              and k.word("gui_focus") == 19,
              "Abrir nas Configuracoes abriu a janela .pia")

        # sair com retorno 2 da tecla
        k.call("gui_key", ord("q"))
        check(k.call("pia_running_count") == 1
              and k.byte_at("app_open", 19) == 0,
              "retorno 2 fechou (fechar+unload; App Dois fica)")

    print("FALHAS:", len(fails))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
