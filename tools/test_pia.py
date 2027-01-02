#!/usr/bin/env python3
"""Verifica o formato/carregador .pia (pia.S) no Unicorn.

Compila fs4.S + fs.S + pia.S com stubs (disco em memoria como em
tools/test_fs.py; desenho/widgets/som/rede/Bluetooth
registados em memoria), instala o exemplo.pia num PiOSFS
v3 real, abre-o como o gestor de janelas faria (launch ->
dispatch_draw/clique/tecla/fechar -> unload), testa rede
HTTP com mock TCP/DNS, pacotes invalidos, o exemplo em C
compilado e empacotado, desinstalar e fsck no fim.

Nao prova QEMU/hardware: prova o fluxo e a API.
Uso: python3 tools/test_pia.py
Requer: clang, ld.lld, unicorn.
"""
import importlib.util
import os
import shutil
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
MEM = 64 * 1024 * 1024
SENTINEL = BASE + MEM - 0x1000
PIA_BASE = 0x10000000
PART2_LBA = 4096
DISK_BYTES = 16 * 1024 * 1024

spec = importlib.util.spec_from_file_location(
    "make_pia", os.path.join(ROOT, "tools/make_pia.py"))
make_pia = importlib.util.module_from_spec(spec)
spec.loader.exec_module(make_pia)

STUBS = r"""
.section .text,"ax",@progbits
.globl sd_read_blocks, sd_write_blocks, sd_flush
.globl print_string, print_dec
.globl putc, strcmp, disk_buf, sector_buf, part2_lba
.globl part2_sectors, line_buffer, arg1, arg2, data_buf, out_buf
.globl bnet_close
bnet_close:  // sem Navegador neste harness: pool vazio
    ret
sd_read_blocks:
    ldr x3, =disk_buf
    lsl x0, x0, #9
    add x3, x3, x0
    lsl w1, w1, #9
1:  cbz w1, 2f
    ldrb w4, [x3], #1
    strb w4, [x2], #1
    sub w1, w1, #1
    b 1b
2:  mov w0, #0
    ret
sd_write_blocks:
    ldr x3, =disk_buf
    lsl x0, x0, #9
    add x3, x3, x0
    lsl w1, w1, #9
1:  cbz w1, 2f
    ldrb w4, [x2], #1
    strb w4, [x3], #1
    sub w1, w1, #1
    b 1b
2:  mov w0, #0
    ret
sd_flush:
    mov w0, #0
    ret
print_string:
print_dec:
putc:
    ret
strcmp:
1:  ldrb w2, [x0], #1
    ldrb w3, [x1], #1
    cmp w2, w3
    b.ne 2f
    cbnz w2, 1b
    mov w0, #0
    ret
2:  mov w0, #1
    ret
// ---- desenho/widgets: registar chamadas ----
.globl fill_rect, blend_pixel, draw_text_p, draw_button2
.globl draw_switch_pill, draw_slider, fill_rounded_rect
.globl fill_circle, text_width_p, draw_offset_set, clip_set
.globl clip_set_full, uart_try_getc
fill_rect:
    ldr x9, =stub_fill_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ldr x9, =stub_fill_last
    str w0, [x9]
    str w1, [x9, #4]
    str w2, [x9, #8]
    str w3, [x9, #12]
    str w4, [x9, #16]
    ret
blend_pixel:
    ldr x9, =stub_pixel_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ret
// stub_log_str: x2=str -> acrescenta a stub_text_log + \n
stub_log_str:
    ldr x9, =stub_text_len
    ldr w10, [x9]
    ldr x11, =stub_text_log
    add x11, x11, w10, uxtw
1:  ldrb w12, [x2], #1
    cbz w12, 2f
    strb w12, [x11], #1
    add w10, w10, #1
    b 1b
2:  mov w12, #10
    strb w12, [x11], #1
    add w10, w10, #1
    strb wzr, [x11]
    str w10, [x9]
    ret
draw_text_p:
    ldr x9, =stub_text_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    b stub_log_str
draw_button2:
    ldr x9, =stub_btn_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    mov x2, x4
    cbz x2, 1f
    b stub_log_str
1:  ret
draw_switch_pill:
    ldr x9, =stub_switch_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ldr x9, =stub_switch_frac
    str w2, [x9]
    ret
draw_slider:
    ldr x9, =stub_slider_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ldr x9, =stub_slider_frac
    str w3, [x9]
    ret
fill_rounded_rect:
    ldr x9, =stub_rrect_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ret
fill_circle:
    ldr x9, =stub_circle_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ret
text_width_p:
    mov w1, #0
1:  ldrb w2, [x0], #1
    cbz w2, 2f
    add w1, w1, #7
    b 1b
2:  mov w0, w1
    ret
draw_offset_set:
    ldr x9, =stub_off_x
    str w0, [x9]
    ldr x9, =stub_off_y
    str w1, [x9]
    ret
clip_set:
    ldr x9, =stub_clip
    str w0, [x9]
    str w1, [x9, #4]
    str w2, [x9, #8]
    str w3, [x9, #12]
    ret
clip_set_full:
    ldr x9, =stub_clip_full_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ret
uart_try_getc:
    mov w0, #-1
    ret
// ---- som ----
.globl sound_beep, sound_click, sound_set_volume
.globl sound_get_volume, sound_voice_on, sound_voice_off
.globl sound_pcm_start, sound_audio_stop, clock_now
sound_beep:
    ldr x9, =stub_beep_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ldr x9, =stub_beep_freq
    str w0, [x9]
    ldr x9, =stub_beep_dur
    str w1, [x9]
    mov w0, #0
    ret
sound_click:
    ret
sound_set_volume:
    ldr x9, =stub_volume
    str w0, [x9]
    ret
sound_get_volume:
    ldr x9, =stub_volume
    ldr w0, [x9]
    ret
sound_voice_on:
    mov w0, #0
    ret
sound_voice_off:
    ret
sound_pcm_start:
    mov w0, #0
    ret
sound_audio_stop:
    ldr x9, =stub_som_parar_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ret
clock_now:
    mov w0, #20
    mov w1, #36
    mov w2, #0
    ret
// ---- data/relogio (extensoes API v0.8) ----
.globl cal_today, clock_offset, cal_base_year
.globl cal_base_month, cal_base_day
menu_ctx_open:
pia_wm_click_content_window:
menubar_draw:
    mov w0, #0
    ret
cal_today:
    mov w0, #2027
    mov w1, #1
    mov w2, #1
    ret
// ---- rede mock ----
.globl net_poll, net_resolve, tcp_connect, tcp_send
.globl tcp_recv, tcp_close, tcp_abort, bt_probe
net_poll:
    mov w0, #0
    ret
net_resolve:
    mov w2, #93
    strb w2, [x1]
    mov w2, #184
    strb w2, [x1, #1]
    mov w2, #216
    strb w2, [x1, #2]
    mov w2, #34
    strb w2, [x1, #3]
    ldr x9, =stub_dns_ret
    ldr w0, [x9]
    ret
tcp_connect:
    ldr x9, =stub_tcp_porta
    str w1, [x9]
    ldr x9, =tcp_state
    mov w10, #2
    str w10, [x9]
    ldr x9, =tcp_eof
    str wzr, [x9]
    ldr x9, =tcp_err
    str wzr, [x9]
    mov w0, #0
    ret
tcp_send:
    ldr x9, =stub_tcp_req_len
    ldr w10, [x9]
    ldr x11, =stub_tcp_req
    add x11, x11, w10, uxtw
    mov w12, #0
1:  cmp w12, w1
    b.ge 2f
    ldrb w13, [x0, x12]
    strb w13, [x11, x12]
    add w12, w12, #1
    b 1b
2:  add w10, w10, w1
    str w10, [x9]
    strb wzr, [x11, x12]
    mov w0, w1
    ret
tcp_recv:
    ldr x9, =stub_tcp_resp_len
    ldr w10, [x9]
    ldr x11, =stub_tcp_resp_pos
    ldr w12, [x11]
    cmp w12, w10
    b.ge 9f
    sub w13, w10, w12
    cmp w13, w1
    b.le 1f
    mov w13, w1
1:  ldr x14, =stub_tcp_resp
    add x14, x14, w12, uxtw
    mov w15, #0
2:  cmp w15, w13
    b.ge 3f
    ldrb w16, [x14, x15]
    strb w16, [x0, x15]
    add w15, w15, #1
    b 2b
3:  add w12, w12, w13
    str w12, [x11]
    cmp w12, w10
    b.lt 4f
    ldr x9, =tcp_eof
    mov w10, #1
    str w10, [x9]
4:  mov w0, w13
    ret
9:  mov w0, #0
    ret
// ---- TLS doble (v0.10): regista ALPN/porta/host, serve
// stub_tcp_resp e fecha limpo (last_error=0) ----
.globl tls_connect, tls_send, tls_recv, tls_close
.globl tls_upgrade, tls_last_error, tls_last_x509_error
.globl tls_set_alpn
tls_set_alpn:
    ldr x9, =stub_tls_alpn_len
    str w1, [x9]
    ldr x9, =stub_tls_alpn
    mov w10, #0
1:  cmp w10, w1
    b.ge 2f
    ldrb w11, [x0, x10]
    strb w11, [x9, x10]
    add w10, w10, #1
    b 1b
2:  strb wzr, [x9, x10]
    mov w0, #0
    ret
tls_connect:
    ldr x9, =stub_tls_connect_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ldr x9, =stub_tls_porta
    str w1, [x9]
    ldr x9, =stub_tls_host
    mov w10, #0
1:  cmp w10, w3
    b.ge 2f
    ldrb w11, [x2, x10]
    strb w11, [x9, x10]
    add w10, w10, #1
    b 1b
2:  strb wzr, [x9, x10]
    ldr x9, =stub_tls_connect_ret
    ldr w0, [x9]
    ret
tls_upgrade:
    mov w0, #-1
    ret
tls_send:
    b tcp_send
tls_recv:
    ldr x9, =stub_tcp_resp_len
    ldr w10, [x9]
    ldr x11, =stub_tcp_resp_pos
    ldr w12, [x11]
    cmp w12, w10
    b.ge 9f
    sub w13, w10, w12
    cmp w13, w1
    b.le 1f
    mov w13, w1
1:  ldr x14, =stub_tcp_resp
    add x14, x14, w12, uxtw
    mov w15, #0
2:  cmp w15, w13
    b.ge 3f
    ldrb w16, [x14, x15]
    strb w16, [x0, x15]
    add w15, w15, #1
    b 2b
3:  add w12, w12, w13
    str w12, [x11]
    mov w0, w13
    ret
9:  mov w0, #-1
    ret
tls_close:
    ldr x9, =stub_tls_close_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ret
tls_last_error:
    ldr x9, =stub_tls_last_error
    ldr w0, [x9]
    ret
tls_last_x509_error:
    ldr x9, =stub_tls_x509_error
    ldr w0, [x9]
    ret
tcp_close:
tcp_abort:
    ldr x9, =tcp_state
    str wzr, [x9]
    ret
bt_probe:
    ldr x9, =bt_present
    mov w10, #1
    str w10, [x9]
    ldr x9, =bt_power_ok
    str w10, [x9]
    ldr x9, =bt_hci_ver
    mov w10, #6
    str w10, [x9]
    mov w0, #0
    ret
.section .data,"aw",@progbits
.align 3
.globl net_ready, net_link, net_speed, net_dhcp_state
.globl net_ip, net_mask, net_gw, net_dns, net_mac
.globl tcp_state, tcp_eof, tcp_err
.globl bt_present, bt_power_ok, bt_hci_ver, bt_hci_rev
.globl bt_lmp_ver, bt_manufacturer, bt_bdaddr
.globl pia_install_hook, pia_uninstall_hook, pia_info_hook
.globl pia_app_count_hook, pia_app_open_hook
net_ready: .word 1
net_link: .word 1
net_speed: .word 100
net_dhcp_state: .word 3
net_ip: .byte 192,168,1,50
net_mask: .byte 255,255,255,0
net_gw: .byte 192,168,1,1
net_dns: .byte 192,168,1,1
net_mac: .byte 0xB8,0x27,0xEB,1,2,3,0,0
tcp_state: .word 0
tcp_eof: .word 0
tcp_err: .word 0
bt_present: .word 0
bt_power_ok: .word 0
bt_hci_ver: .word 0
bt_hci_rev: .word 0
bt_lmp_ver: .word 0
bt_manufacturer: .word 0
bt_bdaddr: .space 8
pia_install_hook: .quad 0
pia_uninstall_hook: .quad 0
pia_info_hook: .quad 0
pia_app_count_hook: .quad 0
pia_app_open_hook: .quad 0
stub_volume: .word 80
mouse_x: .word 0
mouse_y: .word 0
clipboard_len: .word 0
cfg_idioma: .word 0
cfg_hora12: .word 0
clipboard_buf: .space 8192
.section .bss,"aw",@nobits
.align 3
sector_buf: .space 512
line_buffer: .space 512
part2_lba: .word 0
part2_sectors: .word 0
arg1: .space 512
arg2: .space 512
data_buf: .space 262144
out_buf: .space 65536
stub_fill_n: .word 0
stub_fill_last: .space 20
stub_pixel_n: .word 0
stub_text_n: .word 0
stub_text_len: .word 0
stub_btn_n: .word 0
stub_switch_n: .word 0
stub_switch_frac: .word 0
stub_slider_n: .word 0
stub_slider_frac: .word 0
stub_rrect_n: .word 0
stub_circle_n: .word 0
stub_off_x: .word 0
.section .data,"aw",@progbits
clock_offset: .word 0
cal_base_year: .word 2027
cal_base_month: .word 1
cal_base_day: .word 1
.section .bss,"aw",@nobits
stub_off_y: .word 0
stub_clip: .space 16
stub_clip_full_n: .word 0
stub_beep_n: .word 0
stub_beep_freq: .word 0
stub_beep_dur: .word 0
stub_som_parar_n: .word 0
stub_dns_ret: .word 0
stub_tcp_porta: .word 0
stub_tcp_req_len: .word 0
stub_tcp_resp_len: .word 0
stub_tcp_resp_pos: .word 0
stub_text_log: .space 8192
stub_tcp_req: .space 2048
stub_tcp_resp: .space 4096
stub_tls_connect_n: .word 0
stub_tls_close_n: .word 0
stub_tls_porta: .word 0
stub_tls_connect_ret: .word 0
stub_tls_last_error: .word 0
stub_tls_x509_error: .word 0
stub_tls_alpn_len: .word 0
stub_tls_alpn: .space 32
stub_tls_host: .space 128
disk_buf: .space 16777216
.section .text,"ax",@progbits

// sessao guard p/ permissoes (utilizadores v0.8): estes
// testes exercitam fs/pia/files como guard; a matriz de
// permissoes/ocultacao prova-se em tools/test_session.py.
.section .text,"ax",@progbits
.globl users_perm_path, users_home_path, users_is_admin
.globl session_uid, session_role, session_name, users_internal
users_perm_path:
    mov w0, #1
    ret
.globl fs_immutable_path
fs_immutable_path:
    mov w0, #0
    ret
users_is_admin:
    mov w0, #1
    ret
users_home_path:
    adr x1, 1f
2:  ldrb w2, [x1], #1
    strb w2, [x0], #1
    cbnz w2, 2b
    ret
1:  .asciz "Usuario"
.section .data,"aw",@progbits
.align 3
users_internal: .word 0
session_uid: .word 0
session_role: .word 2
session_name: .asciz "guard"
    .space 24
.section .text,"ax",@progbits
"""

LINKER = """
ENTRY(fs_mount)
SECTIONS { . = 0x100000;
  .text : { *(.text) } .rodata : { *(.rodata) }
  .data : { *(.data) } .bss : { *(.bss) } }
"""


def build(tmp):
    src = os.path.join(tmp, "test.S")
    with open(src, "w") as f:
        f.write(STUBS)
        for nome in ("fs4.S", "fs.S", "pia.S"):
            with open(os.path.join(ROOT, nome)) as g:
                f.write(g.read())
    ld = os.path.join(tmp, "link.ld")
    with open(ld, "w") as f:
        f.write(LINKER)
    obj = os.path.join(tmp, "test.o")
    elf = os.path.join(tmp, "test.elf")
    subprocess.run(["clang", "--target=aarch64-none-elf", "-I", ROOT,
                    "-c", src, "-o", obj], check=True)
    subprocess.run(["ld.lld", "-T", ld, obj, "-o", elf], check=True)
    nm = shutil.which("llvm-nm") or shutil.which("llvm-nm-23") \
        or shutil.which("nm")
    out = subprocess.run([nm, elf], capture_output=True, text=True)
    syms = {}
    for line in out.stdout.splitlines():
        parts = line.split()
        if len(parts) == 3:
            syms[parts[2]] = int(parts[0], 16)
    binp = os.path.join(tmp, "test.bin")
    subprocess.run(["ld.lld", "--oformat=binary", "-T", ld, obj,
                    "-o", binp], check=True)
    with open(binp, "rb") as f:
        return f.read(), syms


def make_disk(piosfs):
    disk = bytearray(DISK_BYTES)
    ent = 446 + 16
    disk[ent + 4] = 0x83
    struct.pack_into("<I", disk, ent + 8, PART2_LBA)
    struct.pack_into("<I", disk, ent + 12, len(piosfs) // 512)
    disk[510] = 0x55
    disk[511] = 0xAA
    disk[PART2_LBA * 512:PART2_LBA * 512 + len(piosfs)] = piosfs
    return bytes(disk)


class Pia:
    def __init__(self, code, syms):
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_map(PIA_BASE, 4 * 1024 * 1024)
        self.uc.mem_write(BASE, code)
        self.syms = syms
        from unicorn.arm64_const import UC_ARM64_REG_SP
        self.uc.reg_write(UC_ARM64_REG_SP, BASE + MEM - 0x10000)
        self.sp0 = BASE + MEM - 0x10000

    def call_addr(self, addr, x0=0, x1=0, x2=0, x3=0, x4=0,
                  sentinelas=False):
        from unicorn.arm64_const import (
            UC_ARM64_REG_X0, UC_ARM64_REG_X1, UC_ARM64_REG_X2,
            UC_ARM64_REG_X3, UC_ARM64_REG_X4, UC_ARM64_REG_X30,
            UC_ARM64_REG_SP)
        regs = [UC_ARM64_REG_X0, UC_ARM64_REG_X1, UC_ARM64_REG_X2,
                UC_ARM64_REG_X3, UC_ARM64_REG_X4]
        for reg, val in zip(regs, (x0, x1, x2, x3, x4)):
            self.uc.reg_write(reg, val & 0xFFFFFFFFFFFFFFFF)
        if sentinelas:
            from unicorn import arm64_const
            for i in range(19, 29):
                self.uc.reg_write(
                    getattr(arm64_const, f"UC_ARM64_REG_X{i}"),
                    0xA000 + i)
        self.uc.reg_write(UC_ARM64_REG_SP, self.sp0)
        self.uc.reg_write(UC_ARM64_REG_X30, SENTINEL)
        self.uc.emu_start(addr, SENTINEL, count=200000000)
        if sentinelas:
            from unicorn import arm64_const
            for i in range(19, 29):
                v = self.uc.reg_read(
                    getattr(arm64_const, f"UC_ARM64_REG_X{i}"))
                assert v == 0xA000 + i, f"x{i} nao preservado: {v:#x}"
            sp = self.uc.reg_read(UC_ARM64_REG_SP)
            assert sp == self.sp0, f"pilha nao reposta: {sp:#x}"
        return struct.unpack(
            "<i", struct.pack("<I", self.uc.reg_read(
                UC_ARM64_REG_X0) & 0xFFFFFFFF))[0]

    def call(self, name, *args, **kw):
        return self.call_addr(self.syms[name], *args, **kw)

    def word(self, name):
        return struct.unpack("<i", self.uc.mem_read(
            self.syms[name], 4))[0]

    def put_str(self, sym, s):
        self.uc.mem_write(self.syms[sym], s.encode() + b"\0")
        return self.syms[sym]

    def api_ptr(self, offset):
        return struct.unpack("<Q", self.uc.mem_read(
            self.syms["pia_api_table"] + offset, 8))[0]

    def text_log(self):
        n = self.word("stub_text_len")
        return bytes(self.uc.mem_read(
            self.syms["stub_text_log"], n)).decode("latin-1")


def check(cond, msg):
    if not cond:
        raise AssertionError(msg)
    print(f"  ok: {msg}")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
        # disco PiOSFS v4 com exemplo.pia + quebrado.pia
        with open(os.path.join(ROOT, "files-exemplo/exemplo.pia"),
                  "rb") as f:
            exemplo = f.read()
        quebrado = bytearray(exemplo)
        quebrado[-1] ^= 0xFF          # checksum deixa de conferir
        arvore = os.path.join(tmp, "arvore")
        os.makedirs(arvore)
        with open(os.path.join(arvore, "exemplo.pia"), "wb") as f:
            f.write(exemplo)
        with open(os.path.join(arvore, "quebrado.pia"), "wb") as f:
            f.write(bytes(quebrado))
        with open(os.path.join(arvore, "nota.txt"), "w") as f:
            f.write("ola\n")
        img = os.path.join(tmp, "fs.img")
        subprocess.run([sys.executable,
                        os.path.join(ROOT, "tools/mkfs.py"),
                        arvore, img, "--layout", "tree",
                         "--size-mb", "8"],
                       check=True, capture_output=True)
        with open(img, "rb") as f:
            piosfs = f.read()

        p = Pia(code, syms)
        p.uc.mem_write(syms["disk_buf"], make_disk(piosfs))
        check(p.call("fs_mount") == 0, "fs_mount v3")
        check(p.call("fs_resolve_path",
                     p.put_str("arg1", "/exemplo.pia")) > 0,
              "exemplo.pia na raiz do disco de teste")

        print("parse:")
        p.uc.mem_write(syms["data_buf"], exemplo)
        r = p.call("pia_parse", syms["data_buf"], len(exemplo),
                   syms["out_buf"])
        check(r == 0, "parse valido")
        info = bytes(p.uc.mem_read(syms["out_buf"], 128))
        check(info[:32].split(b"\0")[0].decode() == "Olá", "nome Olá")
        check(info[32:48].split(b"\0")[0] == b"1.0", "versao 1.0")
        api, entrada, coff, ctam, total, iw, ih = \
            struct.unpack_from("<IIIIIII", info, 80)
        check(api == 1 and total == len(exemplo) and iw == 32
              and ih == 32 and ctam > 0, "api/total/icone/codigo")

        def parse_mutado(mut, msg, esperado):
            dados = bytearray(exemplo)
            mut(dados)
            p.uc.mem_write(syms["data_buf"], bytes(dados))
            r = p.call("pia_parse", syms["data_buf"], len(dados),
                       syms["out_buf"])
            check(r == esperado, f"{msg} -> {esperado} (foi {r})")

        def fix_checksum(d):
            struct.pack_into("<I", d, 36, make_pia.fnv1a(bytes(d)))
        parse_mutado(lambda d: d.__setitem__(0, 0x58),
                     "magic errado", -1)
        p.uc.mem_write(syms["data_buf"], exemplo)
        check(p.call("pia_parse", syms["data_buf"], 100,
                     syms["out_buf"]) == -2, "truncado -> -2")
        parse_mutado(lambda d: (struct.pack_into("<I", d, 12, 99),
                                fix_checksum(d)), "api 99", -3)
        parse_mutado(lambda d: d.__setitem__(-1, d[-1] ^ 1),
                     "checksum", -4)
        parse_mutado(lambda d: (d.__setitem__(56, 0x2F),
                                fix_checksum(d)), "nome com /", -5)
        parse_mutado(lambda d: (struct.pack_into("<I", d, 20, 999999),
                                fix_checksum(d)), "entrada fora", -6)
        parse_mutado(lambda d: (struct.pack_into("<I", d, 44, 65),
                                fix_checksum(d)), "icone 65", -7)

        print("instalar/listar:")
        check(p.call("pia_list", syms["out_buf"], 16) == 0,
              "lista vazia sem instalados")
        r = p.call("pia_install", p.put_str("arg1", "/quebrado.pia"))
        check(r == -4, f"instalar corrompido recusado ({r})")
        check(p.call("pia_list", syms["out_buf"], 16) == 0,
              "nada instalado apos recusa")
        r = p.call("pia_install", p.put_str("arg1", "/exemplo.pia"))
        check(r == 0, f"instalar exemplo (novo) r={r}")
        r = p.call("pia_install", p.put_str("arg1", "/exemplo.pia"))
        check(r == 1, "reinstalar = atualizado")
        n = p.call("pia_list", syms["out_buf"], 16)
        check(n == 1, "lista com 1 app")
        ent = bytes(p.uc.mem_read(syms["out_buf"], 96))
        check(ent[:32].split(b"\0")[0].decode() == "Olá"
              and ent[32:48].split(b"\0")[0] == b"1.0",
              "entrada da lista nome/versao")
        check(struct.unpack_from("<I", ent, 48)[0] == len(exemplo),
              "entrada da lista tamanho")
        r = p.call("fs_read_path",
                   p.put_str("arg1", "/Sistema/Aplicativos/Olá.reg"),
                   syms["out_buf"], 4096)
        reg = bytes(p.uc.mem_read(syms["out_buf"], r)).decode()
        check("nome=Olá" in reg and "versao=1.0" in reg
              and "icone=32x32" in reg and "sem data" in reg,
              f"registo .reg: {reg.splitlines()}")
        r = p.call("pia_read_icon", p.put_str("arg1", "Olá"),
                   syms["out_buf"], 16384)
        check(r == (32 << 16 | 32), "icone 32x32")
        centro = struct.unpack_from(
            "<I", bytes(p.uc.mem_read(syms["out_buf"], 4096)),
            (16 * 32 + 16) * 4)[0]
        check(centro == 0xFF0E4A5A, "pixel central do icone")

        print("abrir/desenhar/eventos (gestor simulado):")
        p.call("pia_init_hooks")
        check(p.api_ptr(0) != 0, "tabela API presente")
        r = p.call("pia_launch", p.put_str("arg1", "Olá"),
                   sentinelas=True)
        check(r == 0 and p.word("pia_running") == 1, "launch ok")
        check(p.call("pia_launch", p.put_str("arg1", "Olá")) == -11,
              "segundo launch recusado (-11)")
        desc = bytes(p.uc.mem_read(syms["pia_current_desc"], 128))
        tam, larg, alt = struct.unpack_from("<III", desc, 0)
        desenhar = struct.unpack_from("<Q", desc, 32)[0]
        check(tam == 128 and larg == 520 and alt == 380,
              "desc tamanho/janela 520x380")
        check(PIA_BASE <= desenhar < PIA_BASE + 1048576,
              "callback desenhar dentro do codigo")
        r = p.call("pia_dispatch_draw", 100, 80, 520, 380,
                   sentinelas=True)
        check(r == 1, "dispatch_draw")
        check(p.word("stub_off_x") == 100
              and p.word("stub_off_y") == 80, "offset do conteudo")
        clip = struct.unpack("<iiii", p.uc.mem_read(
            syms["stub_clip"], 16))
        check(clip == (100, 80, 620, 460), f"clip {clip}")
        check(p.word("stub_btn_n") >= 2
              and p.word("stub_switch_n") == 1
              and p.word("stub_slider_n") == 1
              and p.word("stub_switch_frac") == 256,
              "widgets do sistema desenhados")
        log = p.text_log()
        check("Olá, PiOS!" in log and "Tocar som" in log
              and "Testar rede" in log, "textos desenhados")
        # clique Tocar som -> beep
        r = p.call("pia_dispatch_clique", 100, 120, 0, 1)
        check(r == 1 and p.word("stub_beep_n") == 1
              and p.word("stub_beep_freq") == 880, "clique som -> beep")
        # alternador off -> sem beep
        p.call("pia_dispatch_clique", 60, 170, 0, 1)
        p.call("pia_dispatch_draw", 100, 80, 520, 380)
        check(p.word("stub_switch_frac") == 0, "alternador desligado")
        p.call("pia_dispatch_clique", 100, 120, 0, 1)
        check(p.word("stub_beep_n") == 1, "sem beep com som desligado")
        # deslizante -> volume 50
        p.call("pia_dispatch_clique", 194, 240, 0, 1)
        check(p.word("stub_volume") == 50, "deslizante define volume")
        # rede: mock HTTP
        resp = b"HTTP/1.0 200 OK\r\nContent-Type: text/html\r\n\r\nOla rede!"
        p.uc.mem_write(syms["stub_tcp_resp"], resp)
        p.uc.mem_write(syms["stub_tcp_resp_len"],
                       struct.pack("<i", len(resp)))
        p.uc.mem_write(syms["stub_tcp_resp_pos"], struct.pack("<i", 0))
        p.uc.mem_write(syms["stub_tcp_req_len"], struct.pack("<i", 0))
        r = p.call("pia_dispatch_clique", 100, 300, 0, 1)
        req = bytes(p.uc.mem_read(
            syms["stub_tcp_req"], p.word("stub_tcp_req_len")))
        check(b"GET / HTTP/1.0" in req
              and b"Host: example.com" in req,
              f"pedido HTTP: {req.splitlines()[:2]}")
        check(p.word("stub_tcp_porta") == 80, "porta 80")
        p.call("pia_dispatch_draw", 100, 80, 520, 380)
        check("Rede: OK, 9 bytes" in p.text_log(),
              "estado de rede desenhado")
        # teclas
        check(p.call("pia_dispatch_tecla", ord("+")) == 1
              and p.word("stub_volume") == 60, "tecla + volume")
        r = p.call("pia_dispatch_tecla", ord("q"))
        check(r == 2 and p.word("pia_close_requested") == 1,
              "tecla q pede fechar (sair)")
        check(p.call("pia_dispatch_fechar") == 1, "fechar aprovado")
        check(p.call("pia_unload") == 0
              and p.word("pia_running") == 0, "unload limpo")

        print("API direta (https/bluetooth/notificacao):")
        # https via TLS (doble): corpo, porta 443, ALPN http/1.1
        resp = b"HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nOla https!"
        p.uc.mem_write(syms["stub_tcp_resp"], resp)
        p.uc.mem_write(syms["stub_tcp_resp_len"],
                       struct.pack("<i", len(resp)))
        p.uc.mem_write(syms["stub_tcp_resp_pos"], struct.pack("<i", 0))
        p.uc.mem_write(syms["stub_tcp_req_len"], struct.pack("<i", 0))
        r = p.call_addr(p.api_ptr(320),
                        p.put_str("arg1", "https://example.com/"),
                        syms["out_buf"], 4096, 5000)
        corpo = bytes(p.uc.mem_read(syms["out_buf"], max(r, 0)))
        req = bytes(p.uc.mem_read(
            syms["stub_tcp_req"], p.word("stub_tcp_req_len")))
        check(r == 10 and corpo == b"Ola https!",
              f"https corpo via TLS ({r} {corpo!r})")
        check(p.word("stub_tls_porta") == 443
              and p.word("stub_tls_connect_n") == 1
              and bytes(p.uc.mem_read(syms["stub_tls_host"], 12))
              == b"example.com\0",
              "https tls_connect 443/host")
        check(p.word("stub_tls_alpn_len") == 8
              and bytes(p.uc.mem_read(syms["stub_tls_alpn"], 9))
              == b"http/1.1\0",
              "https ALPN http/1.1 reposto")
        check(b"GET / HTTP/1.0" in req
              and b"Host: example.com" in req,
              f"https pedido: {req.splitlines()[:2]}")
        # certificado mau: -30, sem fallback para http
        p.uc.mem_write(syms["stub_tls_connect_ret"],
                       struct.pack("<i", -8))
        p.uc.mem_write(syms["stub_tls_last_error"],
                       struct.pack("<i", -8))
        p.uc.mem_write(syms["stub_tls_x509_error"],
                       struct.pack("<i", -5))
        p.uc.mem_write(syms["stub_tcp_req_len"], struct.pack("<i", 0))
        r = p.call_addr(p.api_ptr(320),
                        p.put_str("arg1", "https://example.com/"),
                        syms["out_buf"], 4096, 5000)
        check(r == -30 and p.word("stub_tcp_req_len") == 0,
              f"https certificado nome errado -> -30 ({r})")
        for sym in ("stub_tls_connect_ret", "stub_tls_last_error",
                    "stub_tls_x509_error"):
            p.uc.mem_write(syms[sym], struct.pack("<i", 0))
        r = p.call_addr(p.api_ptr(344), syms["out_buf"], 16)
        check(r == -20, "bluetooth_procurar -> -20 esqueleto")
        p.call_addr(p.api_ptr(328), syms["out_buf"])
        check(struct.unpack_from("<I", bytes(p.uc.mem_read(
            syms["out_buf"], 40)), 32)[0] == 0,
              "bluetooth suporte=0 honesto")
        check(p.call_addr(p.api_ptr(336)) == 0, "bluetooth_sondar")
        p.call_addr(p.api_ptr(328), syms["out_buf"])
        check(struct.unpack_from("<I", bytes(p.uc.mem_read(
            syms["out_buf"], 40)), 0)[0] == 1, "bluetooth presente")
        p.uc.mem_write(syms["arg1"],
                       "Olá da notificacao".encode("latin-1") + b"\0")
        p.call_addr(p.api_ptr(352), syms["arg1"])
        check(p.word("pia_notification_pending") == 1,
              "notificacao enfileirada")
        n = p.call("pia_notification_take", syms["out_buf"], 128)
        check(bytes(p.uc.mem_read(syms["out_buf"], n))
              == "Olá da notificacao".encode("latin-1"),
              "notificacao entregue ao gestor")
        # relogio/rede_estado
        p.call_addr(p.api_ptr(256), syms["out_buf"])
        check(struct.unpack("<IIII", p.uc.mem_read(
            syms["out_buf"], 16)) == (20, 36, 0, 0),
              "relogio 20:36 sem data")
        p.call_addr(p.api_ptr(264), syms["out_buf"])
        est = bytes(p.uc.mem_read(syms["out_buf"], 40))
        check(struct.unpack_from("<I", est, 0)[0] == 1
              and est[16:20] == bytes([192, 168, 1, 50]),
              "rede_estado pronto/IP")

        print("exemplo C compilado/empacotado/aberto:")
        obj = os.path.join(tmp, "ola_c.o")
        elf = os.path.join(tmp, "ola_c.elf")
        subprocess.run(["clang", "--target=aarch64-none-elf", "-O2",
                        "-ffreestanding", "-nostdlib", "-fno-pic", "-c",
                        os.path.join(ROOT, "examples/ola_c.c"),
                        "-o", obj], check=True)
        subprocess.run(["ld.lld", "-T",
                        os.path.join(ROOT, "sdk/pia.ld"), obj,
                        "-o", elf], check=True)
        codigo_c, entrada_c = make_pia.elf_image_and_entry(elf)
        icon, iw, ih = make_pia.icone_exemplo()
        pacote_c = make_pia.build_pia(
            codigo_c, "Olá C", "1.0", "PiOS-ASM",
            "Exemplo em C", icon, iw, ih, entrada_c)
        p.uc.mem_write(syms["data_buf"], pacote_c)
        check(p.call("pia_parse", syms["data_buf"], len(pacote_c),
                     syms["out_buf"]) == 0, "parse do .pia em C")
        r = p.call("fs_write_path",
                   p.put_str("arg1", "/exemplo-c.pia"),
                   syms["data_buf"], len(pacote_c))
        check(r == 0, "gravar exemplo-c.pia no disco")
        check(p.call("pia_install",
                     p.put_str("arg1", "/exemplo-c.pia")) == 0,
              "instalar app C")
        check(p.call("pia_list", syms["out_buf"], 16) == 2,
              "lista com 2 apps")
        check(p.call("pia_launch", p.put_str("arg1", "Olá C")) == 0,
              "abrir app C")
        antes = p.word("stub_beep_n")
        check(p.call("pia_dispatch_draw", 60, 60, 520, 380) == 1,
              "desenhar app C")
        check("Olá, PiOS! (C)" in p.text_log(), "texto do app C")
        p.call("pia_dispatch_clique", 100, 120, 0, 1)
        check(p.word("stub_beep_n") == antes + 1, "som do app C")
        check(p.call("pia_dispatch_fechar") == 1, "fechar app C")
        p.call("pia_unload")

        print("desinstalar/fsck:")
        check(p.call("pia_uninstall", p.put_str("arg1", "Olá")) == 0,
              "desinstalar Olá")
        check(p.call("pia_uninstall",
                     p.put_str("arg1", "Olá C")) == 0,
              "desinstalar Olá C")
        check(p.call("pia_list", syms["out_buf"], 16) == 0,
              "lista vazia apos desinstalar")
        check(p.call("pia_uninstall", p.put_str("arg1", "Olá")) == -9,
              "desinstalar de novo -> -9")
        check(p.call("fs_resolve_path",
                     p.put_str("arg1", "/Sistema/Aplicativos/Olá.reg")) < 0,
              ".reg removido")
        extraida = bytes(p.uc.mem_read(
            syms["disk_buf"] + PART2_LBA * 512, len(piosfs)))
        img2 = os.path.join(tmp, "fs2.img")
        with open(img2, "wb") as f:
            f.write(extraida)
        r = subprocess.run([sys.executable,
                            os.path.join(ROOT, "tools/mkfs.py"),
                            "--check", img2],
                           capture_output=True, text=True)
        check(r.returncode == 0,
              f"fsck PiOSFS: {r.stdout.strip()} {r.stderr.strip()}")
    print("test_pia: TODOS OS TESTES PASSARAM")


if __name__ == "__main__":
    main()
