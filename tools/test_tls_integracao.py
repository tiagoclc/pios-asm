#!/usr/bin/env python3
"""Integracao TLS v0.10 (frente D) no Unicorn.

Prova a INTEGRACAO, nao o TLS: tls_connect/tls_send/
tls_recv/tls_close/tls_upgrade/tls_last_error e o TCP/DNS
sao dobles em assembly que registam chamadas e servem
respostas de servidor escritas a mao. O handshake e a
verificacao de certificados sao da camada tls.S e provam-se
nos testes dela.

Cobre:
  - API .pia: https (443, porta propria, esquema em
    maiusculas), erros de certificado -29/-30/-31, falha
    TLS -32, sem fallback para http, http simples intacto;
  - e-mail: SMTPS 465 + AUTH LOGIN/PLAIN, STARTTLS 587
    (obrigatorio: sem oferta ou com certificado mau nao sai
    senha nem dados), SMTP local 25 como antes, IMAPS 993,
    IMAP 143 com STARTTLS, POP3S 995, POP3 110 como antes;
  - imagens https no HTML (ok e erro de certificado claro);
  - ALPN: e-mail limpa a oferta (tls_set_alpn("",0)) antes
    de SMTPS/IMAPS/POP3S/STARTTLS e o https repoe http/1.1;
  - textos de UI sem processo interno (verificacao na fonte).

Uso: python3 tools/test_tls_integracao.py
Requer: clang, ld.lld, unicorn.
Desenvolvido por tiagoclc.
"""
import base64
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
MEM = 96 * 1024 * 1024
SENTINEL = BASE + MEM - 0x1000
BUF = BASE + MEM - 0x400000

STUBS = r"""
.section .text,"ax",@progbits
// ---- desenho/janela/som (registar nao interessa aqui) ----
.globl fill_rect, blend_pixel, draw_text_p, draw_text_t
.globl draw_button, draw_button2, draw_switch_pill, draw_slider
.globl fill_rounded_rect, fill_circle, text_width_p, text_width
.globl draw_offset_set, clip_set, clip_set_full, uart_try_getc
.globl font_p_tables, fill_squircle_rect, gradient_squircle_rect
.globl bnet_close, wcss_compute, wcss_inherit
bnet_close:  // sem Navegador: pool vazio; CSS desligado
wcss_compute:
wcss_inherit:
    ret
fill_rect:
blend_pixel:
draw_text_p:
draw_text_t:
draw_button:
draw_button2:
draw_switch_pill:
draw_slider:
fill_rounded_rect:
fill_circle:
draw_offset_set:
clip_set:
clip_set_full:
fill_squircle_rect:
gradient_squircle_rect:
    ret
text_width_p:
text_width:
    mov w1, #0
1:  ldrb w2, [x0], #1
    cbz w2, 2f
    add w1, w1, #7
    b 1b
2:  mov w0, w1
    ret
uart_try_getc:
    mov w0, #-1
    ret
font_p_tables:
    ldr x0, =font_p0_adv
    ldr x1, =font_p0_off
    ldr x2, =font_p0_bmp
    ldr x3, =font_p0_h
    ldr w3, [x3]
    ret
.globl sound_beep, sound_click, sound_set_volume
.globl sound_get_volume, sound_voice_on, sound_voice_off
.globl sound_pcm_start, sound_audio_stop, clock_now, cal_today
sound_beep:
sound_pcm_start:
    mov w0, #0
    ret
sound_click:
sound_set_volume:
sound_voice_off:
sound_audio_stop:
    ret
sound_get_volume:
    mov w0, #80
    ret
sound_voice_on:
    mov w0, #0
    ret
clock_now:
    mov w0, #12
    mov w1, #0
    mov w2, #0
    ret
cal_today:
    mov w0, #2027
    mov w1, #1
    mov w2, #2
    ret
.globl menu_ctx_open, pia_wm_click_content_window, menubar_draw
menu_ctx_open:
pia_wm_click_content_window:
menubar_draw:
    mov w0, #0
    ret
// ---- arquivos: sem disco (config/db ficam em RAM) ----
.globl fs_read_file, fs_write_file, fs_read_path, fs_write_path
.globl fs_mkdir, fs_list_path, fs_stat_path, fs_move
.globl fs_delete_tree, fs_resolve_path, fs_list_dir
.globl fs_read_at, fs_mount, strcmp
fs_read_file:
fs_read_path:
fs_stat_path:
fs_list_path:
fs_resolve_path:
    mov w0, #-1
    ret
fs_list_dir:
fs_read_at:
    mov w0, #-1
    ret
fs_mount:
    mov w0, #0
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
fs_write_file:
fs_write_path:
fs_mkdir:
fs_move:
fs_delete_tree:
    mov w0, #0
    ret
.globl users_perm_path, users_home_path, users_is_admin
.globl fs_immutable_path
users_perm_path:
users_is_admin:
    mov w0, #1
    ret
fs_immutable_path:
    mov w0, #0
    ret
users_home_path:
    adr x1, 1f
2:  ldrb w2, [x1], #1
    strb w2, [x0], #1
    cbnz w2, 2b
    ret
1:  .asciz "Usuario"
// ---- imagens/anexos do e-mail ----
.globl md_decode_image, md_load_name, md_open_loaded
.globl sh_load_csv, sl_load_prs, app_raise, app_on_open
.globl editor_load
md_decode_image:
    ldr x0, =md_img_w
    mov w1, #4
    str w1, [x0]
    ldr x0, =md_img_h
    mov w1, #2
    str w1, [x0]
    mov w0, #0
    ret
md_load_name:
md_open_loaded:
sh_load_csv:
sl_load_prs:
app_raise:
app_on_open:
editor_load:
    mov w0, #-1
    ret
// ---- rede: TCP/DNS dobles com filas ----
.globl net_poll, net_now_ms, net_resolve, net_parse_dec
.globl net_parse_ip, net_memcpy, net_memset, uptime_seconds
.globl tcp_connect, tcp_send, tcp_recv, tcp_close, tcp_abort
net_poll:
    mov w0, #0
    ret
net_now_ms:
    ldr x0, =stub_now_ms
    ldr x0, [x0]
    ret
uptime_seconds:
    mov x0, #3600
    ret
net_memcpy:
    mov w3, #0
1:  cmp w3, w2
    b.ge 2f
    ldrb w4, [x1, x3]
    strb w4, [x0, x3]
    add w3, w3, #1
    b 1b
2:  ret
net_memset:
    mov w3, #0
1:  cmp w3, w2
    b.ge 2f
    strb w1, [x0, x3]
    add w3, w3, #1
    b 1b
2:  ret
net_parse_dec:
    mov w5, #0
    mov w2, #0
1:  ldrb w3, [x0]
    cmp w3, #'0'
    b.lt 2f
    cmp w3, #'9'
    b.gt 2f
    sub w3, w3, #'0'
    mov w4, #10
    mul w5, w5, w4
    add w5, w5, w3
    add x0, x0, #1
    mov w2, #1
    b 1b
2:  mov x1, x0
    mov w0, w5
    ret
net_parse_ip:
    mov x0, #0
    ret
net_resolve:
    // regista o nome, devolve 93.184.216.34 ou stub_dns_ret
    ldr x9, =stub_dns_name
    mov w10, #0
1:  ldrb w11, [x0, x10]
    strb w11, [x9, x10]
    cbz w11, 2f
    add w10, w10, #1
    cmp w10, #127
    b.lt 1b
    strb wzr, [x9, x10]
2:  mov w10, #93
    strb w10, [x1]
    mov w10, #184
    strb w10, [x1, #1]
    mov w10, #216
    strb w10, [x1, #2]
    mov w10, #34
    strb w10, [x1, #3]
    ldr x9, =stub_dns_ret
    ldr w0, [x9]
    ret
tcp_connect:
    ldr x9, =stub_tcp_connect_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ldr x9, =stub_tcp_porta
    str w1, [x9]
    ldr x9, =tcp_state
    mov w10, #2
    str w10, [x9]
    ldr x9, =tcp_eof
    str wzr, [x9]
    ldr x9, =tcp_err
    str wzr, [x9]
    ldr x9, =stub_tcp_connect_ret
    ldr w0, [x9]
    ret
// stub_append: x0=buf w1=len x2=destino x3=&len -> w0=len
stub_append:
    ldr w10, [x3]
    add x11, x2, w10, uxtw
    mov w12, #0
1:  cmp w12, w1
    b.ge 2f
    ldrb w13, [x0, x12]
    strb w13, [x11, x12]
    add w12, w12, #1
    b 1b
2:  add w10, w10, w1
    str w10, [x3]
    strb wzr, [x11, x12]
    mov w0, w1
    ret
tcp_send:
    ldr x2, =stub_plain_out
    ldr x3, =stub_plain_out_len
    b stub_append
// stub_drain: x0=buf w1=max x2=fonte x3=&len x4=&pos
//             w5=retorno quando vazio -> w0=bytes/retorno
stub_drain:
    ldr w10, [x3]
    ldr w11, [x4]
    cmp w11, w10
    b.ge 9f
    sub w12, w10, w11
    cmp w12, w1
    b.le 1f
    mov w12, w1
1:  ldr x13, =stub_chunk
    ldr w13, [x13]
    cbz w13, 2f
    cmp w12, w13
    b.le 2f
    mov w12, w13
2:  add x13, x2, w11, uxtw
    mov w14, #0
3:  cmp w14, w12
    b.ge 4f
    ldrb w15, [x13, x14]
    strb w15, [x0, x14]
    add w14, w14, #1
    b 3b
4:  add w11, w11, w12
    str w11, [x4]
    mov w0, w12
    ret
9:  mov w0, w5
    ret
tcp_recv:
    ldr x2, =stub_plain_in
    ldr x3, =stub_plain_in_len
    ldr x4, =stub_plain_in_pos
    mov w5, #0
    stp x29, x30, [sp, #-16]!
    bl stub_drain
    // tcp_rx_count = restante
    ldr x9, =stub_plain_in_len
    ldr w10, [x9]
    ldr x9, =stub_plain_in_pos
    ldr w11, [x9]
    sub w10, w10, w11
    ldr x9, =tcp_rx_count
    str w10, [x9]
    cbnz w10, 1f
    ldr x9, =stub_tcp_eof_on_drain
    ldr w10, [x9]
    cbz w10, 1f
    ldr x9, =stub_plain_in_len
    ldr w10, [x9]
    cbz w10, 1f
    ldr x9, =tcp_eof
    mov w10, #1
    str w10, [x9]
1:
    ldp x29, x30, [sp], #16
    ret
tcp_close:
    ldr x9, =stub_tcp_close_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ldr x9, =tcp_state
    str wzr, [x9]
    ret
tcp_abort:
    ldr x9, =stub_tcp_abort_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ldr x9, =tcp_state
    str wzr, [x9]
    ret
.globl bt_probe
bt_probe:
    mov w0, #1
    ret
// ---- TLS doble (contrato da frente C) ----
.globl tls_connect, tls_send, tls_recv, tls_close
.globl tls_upgrade, tls_last_error, tls_last_x509_error
.globl tls_set_alpn
tls_set_alpn:
    // x0=ptr x1=len: regista oferta ALPN (como tls.S)
    ldr x9, =stub_tls_alpn_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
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
    ldr x9, =stub_tls_alpn_len
    ldr w10, [x9]
    ldr x9, =stub_tls_alpn_at_connect
    str w10, [x9]
    // x0=ip x1=porta x2=nome x3=len
    ldr x9, =stub_tls_connect_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ldr x9, =stub_tls_porta
    str w1, [x9]
    ldr x9, =stub_tls_host_len
    str w3, [x9]
    ldr x9, =stub_tls_host
    mov w10, #0
1:  cmp w10, w3
    b.ge 2f
    ldrb w11, [x2, x10]
    strb w11, [x9, x10]
    add w10, w10, #1
    b 1b
2:  strb wzr, [x9, x10]
    ldr x9, =stub_tls_ip
    ldr w10, [x0]
    str w10, [x9]
    ldr x9, =stub_tls_connect_ret
    ldr w0, [x9]
    cbz w0, 3f
    ldr x9, =tcp_state
    str wzr, [x9]
    ret
3:  ldr x9, =tcp_state
    mov w10, #2
    str w10, [x9]
    ldr x9, =tcp_eof
    str wzr, [x9]
    ret
tls_upgrade:
    ldr x9, =stub_tls_alpn_len
    ldr w10, [x9]
    ldr x9, =stub_tls_alpn_at_connect
    str w10, [x9]
    // x0=nome w1=len
    ldr x9, =stub_tls_upgrade_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ldr x9, =stub_tls_host_len
    str w1, [x9]
    ldr x9, =stub_tls_host
    mov w10, #0
1:  cmp w10, w1
    b.ge 2f
    ldrb w11, [x0, x10]
    strb w11, [x9, x10]
    add w10, w10, #1
    b 1b
2:  strb wzr, [x9, x10]
    ldr x9, =stub_tls_upgrade_ret
    ldr w0, [x9]
    ret
tls_send:
    ldr x9, =stub_tls_send_err
    ldr w9, [x9]
    cbz w9, 1f
    mov w0, #-5
    ret
1:  ldr x2, =stub_tls_out
    ldr x3, =stub_tls_out_len
    b stub_append
tls_recv:
    ldr x2, =stub_tls_in
    ldr x3, =stub_tls_in_len
    ldr x4, =stub_tls_in_pos
    ldr x5, =stub_tls_recv_empty
    ldr w5, [x5]
    b stub_drain
tls_close:
    ldr x9, =stub_tls_close_n
    ldr w10, [x9]
    add w10, w10, #1
    str w10, [x9]
    ldr x9, =tcp_state
    str wzr, [x9]
    ret
tls_last_error:
    ldr x9, =stub_tls_last_error
    ldr w0, [x9]
    ret
tls_last_x509_error:
    ldr x9, =stub_tls_x509_error
    ldr w0, [x9]
    ret
.section .data,"aw",@progbits
.align 3
.globl net_ready, net_link, net_speed, net_dhcp_state
.globl net_ip, net_mask, net_gw, net_dns, net_mac
.globl tcp_state, tcp_eof, tcp_err, tcp_rx_count
.globl bt_present, bt_power_ok, bt_hci_ver, bt_hci_rev
.globl bt_lmp_ver, bt_manufacturer, bt_bdaddr
.globl pia_install_hook, pia_uninstall_hook, pia_info_hook
.globl pia_app_count_hook, pia_app_open_hook
.globl win_content_x, win_content_y, win_content_w, win_content_h
.globl win_cur_x, win_cur_y, fb_ptr, fb_pitch
.globl clip_on, clip_x0, clip_x1, clip_y0, clip_y1
.globl draw_off_x, draw_off_y, cal_base_year, cal_base_month
.globl cal_base_day, clock_offset, clock_offset
.globl session_uid, session_role, session_name, users_internal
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
tcp_rx_count: .word 0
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
win_content_x: .word 0
win_content_y: .word 40
win_content_w: .word 900
win_content_h: .word 600
win_cur_x: .word 0
win_cur_y: .word 0
fb_ptr: .quad stub_fb
fb_pitch: .word 4096
clip_on: .word 0
clip_x0: .word 0
clip_x1: .word 1024
clip_y0: .word 0
clip_y1: .word 768
draw_off_x: .word 0
draw_off_y: .word 0
cal_base_year: .word 2027
cal_base_month: .word 1
cal_base_day: .word 2
clock_offset: .quad 43200
users_internal: .word 0
session_uid: .word 0
session_role: .word 2
session_name: .asciz "guard"
    .space 24
mouse_x: .word 0
mouse_y: .word 0
clipboard_len: .word 0
cfg_idioma: .word 0
cfg_hora12: .word 0
ed_filename: .space 128
.globl fs_version
fs_version: .word 4
.section .bss,"aw",@nobits
.align 3
stub_fb: .space 1024*768*4
.globl md_file_buf, md_file_len, md_img_buf, md_img_w, md_img_h
md_file_buf: .space 1048576
md_file_len: .word 0
md_img_w: .word 0
md_img_h: .word 0
.align 3
md_img_buf: .space 1024*768*4
clipboard_buf: .space 8192
stub_now_ms: .quad 0
stub_chunk: .word 0
stub_dns_ret: .word 0
stub_tcp_connect_ret: .word 0
stub_tcp_connect_n: .word 0
stub_tcp_close_n: .word 0
stub_tcp_abort_n: .word 0
stub_tcp_porta: .word 0
stub_tcp_eof_on_drain: .word 0
stub_plain_in_len: .word 0
stub_plain_in_pos: .word 0
stub_plain_out_len: .word 0
stub_tls_connect_n: .word 0
stub_tls_upgrade_n: .word 0
stub_tls_close_n: .word 0
stub_tls_porta: .word 0
stub_tls_host_len: .word 0
stub_tls_ip: .word 0
stub_tls_connect_ret: .word 0
stub_tls_upgrade_ret: .word 0
stub_tls_last_error: .word 0
stub_tls_x509_error: .word 0
stub_tls_send_err: .word 0
stub_tls_recv_empty: .word 0
stub_tls_in_len: .word 0
stub_tls_in_pos: .word 0
stub_tls_out_len: .word 0
stub_tls_alpn_n: .word 0
stub_tls_alpn_len: .word 0
stub_tls_alpn_at_connect: .word 0
stub_tls_alpn: .space 32
stub_dns_name: .space 128
stub_tls_host: .space 128
stub_plain_in: .space 65536
stub_plain_out: .space 65536
stub_tls_in: .space 65536
stub_tls_out: .space 65536
.include "font_prop.inc"
.section .text,"ax",@progbits
"""

LINKER = """
SECTIONS { . = 0x100000;
  .text : { *(.text) } .rodata : { *(.rodata) }
  .data : { *(.data) } .bss : { *(.bss) } }
"""

fails = []


def check(nome, cond, extra=""):
    print(("OK   " if cond else "FALHA") + f" {nome} {extra}")
    if not cond:
        fails.append(nome)


def build(tmp):
    src = os.path.join(tmp, "test.S")
    with open(src, "w") as f:
        f.write(STUBS)
        for nome in ("mail.S", "pia.S"):
            with open(os.path.join(ROOT, nome)) as g:
                f.write(g.read())
    ld = os.path.join(tmp, "link.ld")
    with open(ld, "w") as f:
        f.write(LINKER)
    obj = os.path.join(tmp, "test.o")
    elf = os.path.join(tmp, "test.elf")
    binp = os.path.join(tmp, "test.bin")
    subprocess.run(["clang", "--target=aarch64-none-elf", "-I", ROOT,
                    "-c", src, "-o", obj], check=True)
    subprocess.run(["ld.lld", "-T", ld, obj, "-o", elf], check=True)
    out = subprocess.run(["nm", elf], capture_output=True,
                         text=True).stdout
    syms = {}
    for line in out.splitlines():
        p = line.split()
        if len(p) == 3:
            syms[p[2]] = int(p[0], 16)
    subprocess.run(["ld.lld", "--oformat=binary", "-T", ld, obj,
                    "-o", binp], check=True)
    with open(binp, "rb") as f:
        return f.read(), syms


class VM:
    def __init__(self, code, syms):
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        from unicorn.arm64_const import UC_ARM64_REG_SP
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, code)
        self.syms = syms
        self.sp0 = BASE + MEM - 0x10000
        self.uc.reg_write(UC_ARM64_REG_SP, self.sp0)

    def call(self, name, x0=0, x1=0, x2=0, x3=0):
        from unicorn.arm64_const import (
            UC_ARM64_REG_X0, UC_ARM64_REG_X1, UC_ARM64_REG_X2,
            UC_ARM64_REG_X3, UC_ARM64_REG_X30, UC_ARM64_REG_SP)
        for reg, val in zip(
                (UC_ARM64_REG_X0, UC_ARM64_REG_X1, UC_ARM64_REG_X2,
                 UC_ARM64_REG_X3), (x0, x1, x2, x3)):
            self.uc.reg_write(reg, val & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(UC_ARM64_REG_SP, self.sp0)
        self.uc.reg_write(UC_ARM64_REG_X30, SENTINEL)
        self.uc.emu_start(self.syms[name], SENTINEL,
                          count=200000000)
        v = self.uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF
        return struct.unpack("<i", struct.pack("<I", v))[0]

    def word(self, name):
        return struct.unpack(
            "<i", self.uc.mem_read(self.syms[name], 4))[0]

    def set_word(self, name, val):
        self.uc.mem_write(self.syms[name],
                          struct.pack("<i", val))

    def put(self, addr, data):
        if isinstance(data, str):
            data = data.encode()
        self.uc.mem_write(addr, data + b"\0")
        return addr

    def cstr(self, addr, maxlen=512):
        data = bytes(self.uc.mem_read(addr, maxlen))
        return data.split(b"\0")[0].decode("latin-1")

    def status(self):
        return self.cstr(self.syms["mail_status_buf"], 96)

    def queue(self, kind, data):
        if isinstance(data, str):
            data = data.encode()
        self.uc.mem_write(self.syms[f"stub_{kind}_in"], data)
        self.set_word(f"stub_{kind}_in_len", len(data))
        self.set_word(f"stub_{kind}_in_pos", 0)

    def out(self, kind):
        n = self.word(f"stub_{kind}_out_len")
        return bytes(self.uc.mem_read(
            self.syms[f"stub_{kind}_out"], n))

    def reset(self):
        for kind in ("plain", "tls"):
            self.set_word(f"stub_{kind}_in_len", 0)
            self.set_word(f"stub_{kind}_in_pos", 0)
            self.set_word(f"stub_{kind}_out_len", 0)
        for nome in ("stub_dns_ret", "stub_tcp_connect_ret",
                     "stub_tcp_connect_n", "stub_tcp_close_n",
                     "stub_tcp_abort_n", "stub_tcp_porta",
                     "stub_tls_connect_n", "stub_tls_upgrade_n",
                     "stub_tls_close_n", "stub_tls_porta",
                     "stub_tls_host_len", "stub_tls_connect_ret",
                     "stub_tls_upgrade_ret", "stub_tls_last_error",
                     "stub_tls_x509_error",
                     "stub_tls_send_err", "stub_tls_recv_empty",
                     "stub_tls_alpn_n",
                     "stub_chunk", "stub_tcp_eof_on_drain",
                     "tcp_state", "tcp_eof",
                     "tcp_err", "tcp_rx_count", "mail_sess",
                     "mail_sess_step", "pia_http_busy"):
            self.set_word(nome, 0)
        # vazio = ainda nao chegou nada (e-mail espera);
        # cenarios HTTPS poem -1 (servidor fecha apos a
        # resposta, Connection: close)
        self.set_word("stub_tls_alpn_len", 8)
        self.set_word("stub_tls_alpn_at_connect", -1)
        self.uc.mem_write(self.syms["stub_tls_alpn"],
                          b"http/1.1\0")
        self.uc.mem_write(self.syms["stub_now_ms"],
                          struct.pack("<q", 100000))
        self.call("mail_tls_reset")

    def cfg(self, idx, valor):
        addr = self.syms["mail_cfg_fields"] + idx * 64
        self.uc.mem_write(addr, valor.encode() + b"\0")

    def ticks(self, n=40):
        for _ in range(n):
            if self.word("mail_sess") == 0:
                break
            self.call("mail_tick")

    def feed(self, kind, data):
        # acrescenta a resposta do servidor a fila de entrada
        if isinstance(data, str):
            data = data.encode()
        pos = self.word(f"stub_{kind}_in_len")
        self.uc.mem_write(self.syms[f"stub_{kind}_in"] + pos, data)
        self.set_word(f"stub_{kind}_in_len", pos + len(data))

    def conversa(self, kind, respostas):
        # servidor causal: cada resposta so chega depois do
        # comando anterior ter sido enviado (um tick por
        # resposta), como num servidor a serio
        for resp in respostas:
            self.feed(kind, resp)
            self.call("mail_tick")
        self.ticks(5)


def http_resp(body):
    if isinstance(body, str):
        body = body.encode()
    return (b"HTTP/1.1 200 OK\r\nContent-Length: " +
            str(len(body)).encode() + b"\r\n\r\n" + body)


def main():
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
    vm = VM(code, syms)

    # ---------- API .pia ----------
    def http_get(url):
        vm.put(BUF, url)
        return vm.call("pia_api_http_get", BUF, BUF + 0x10000,
                       4096, 5000)

    vm.reset()
    vm.set_word("stub_tls_recv_empty", -1)
    vm.queue("tls", http_resp("ola https"))
    r = http_get("https://example.com/caminho?x=1#frag")
    corpo = bytes(vm.uc.mem_read(BUF + 0x10000, max(r, 0)))
    check("pia https 443 corpo", r == 9 and corpo == b"ola https",
          f"r={r} {corpo!r}")
    check("pia https tls_connect host/porta",
          vm.word("stub_tls_connect_n") == 1 and
          vm.word("stub_tls_porta") == 443 and
          vm.cstr(syms["stub_tls_host"]) == "example.com" and
          vm.word("stub_tls_host_len") == 11)
    req = vm.out("tls")
    check("pia https pedido sem fragmento, Host sem porta",
          req.startswith(b"GET /caminho?x=1 HTTP/1.0\r\n"
                         b"Host: example.com\r\n"), repr(req[:80]))
    check("pia https ALPN http/1.1 no connect",
          vm.word("stub_tls_alpn_at_connect") == 8 and
          vm.cstr(syms["stub_tls_alpn"]) == "http/1.1")
    check("pia https sem TCP simples e fecha TLS",
          vm.word("stub_tcp_connect_n") == 0 and
          vm.out("plain") == b"" and
          vm.word("stub_tls_close_n") == 1)

    vm.reset()
    vm.set_word("stub_tls_recv_empty", -1)
    vm.queue("tls", http_resp("ok"))
    r = http_get("HTTPS://example.com:8443/")
    check("pia https porta propria + maiusculas",
          r == 2 and vm.word("stub_tls_porta") == 8443 and
          b"Host: example.com:8443\r\n" in vm.out("tls"))

    for tls_err, x509_err, esperado, trecho in (
            (-8, -3, -29, "expirado"),
            (-8, -4, -29, "expirado"),
            (-8, -5, -30, "não corresponde"),
            (-8, -6, -31, "não confiável"),
            (-8, -7, -31, "não confiável"),
            (-9, 0, -31, "não confiável"),
            (-5, 0, -33, "por acertar"),
            (-6, 0, -32, "conexão segura"),
            (-2, 0, -27, "recusada"),
            (-3, 0, -23, "Tempo esgotado"),
            (-15, 0, -24, "Pedido inválido")):
        vm.reset()
        vm.set_word("stub_tls_connect_ret", tls_err)
        vm.set_word("stub_tls_last_error", tls_err)
        vm.set_word("stub_tls_x509_error", x509_err)
        r = http_get("https://example.com/")
        txt_addr = vm.call("pia_error_text", r & 0xFFFFFFFF)
        # pia_error_text devolve ponteiro em x0 (lido via call
        # como inteiro de 32 bits nao serve); ler de novo:
        from unicorn.arm64_const import UC_ARM64_REG_X0
        vm.call("pia_error_text", esperado & 0xFFFFFFFF)
        txt = vm.cstr(vm.uc.reg_read(UC_ARM64_REG_X0))
        check(f"pia https erro tls {tls_err}/{x509_err} -> {esperado}",
              r == esperado and trecho in txt and
              vm.word("stub_tcp_connect_n") == 0 and
              vm.out("plain") == b"" and vm.out("tls") == b"",
              f"r={r} txt={txt!r}")

    vm.reset()
    vm.set_word("stub_tcp_eof_on_drain", 1)
    vm.queue("plain", http_resp("ola http"))
    r = http_get("http://example.com/")
    check("pia http simples intacto",
          r == 8 and vm.word("stub_tcp_porta") == 80 and
          vm.word("stub_tls_connect_n") == 0 and
          vm.out("plain").startswith(b"GET / HTTP/1.0"))

    vm.reset()
    vm.queue("tls", b"HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nola")
    vm.set_word("stub_tls_recv_empty", -1)
    vm.set_word("stub_tls_last_error", -11)
    r = http_get("https://example.com/")
    check("pia https erro TLS a meio nao aceita parcial",
          r == -32, f"r={r}")

    vm.reset()
    r = http_get("https://usuario@example.com/")
    check("pia https URL com usuario recusada",
          r == -24 and vm.word("stub_tls_connect_n") == 0)
    vm.reset()
    r = http_get("https://")
    check("pia https sem servidor recusada", r == -24)

    # ---------- e-mail: preparacao ----------
    vm.call("mail_cfg_defaults")
    vm.call("mail_db_open")
    vm.set_word("mail_inited", 1)
    USER = "eu@exemplo.com"
    PASS = "senha-de-aplicativo"

    def cfg_mail(smtp_porta, entrada_porta):
        vm.cfg(0, "smtp.exemplo.com")
        vm.cfg(1, str(smtp_porta))
        vm.cfg(2, "imap.exemplo.com")
        vm.cfg(3, str(entrada_porta))
        vm.cfg(4, USER)
        vm.cfg(5, PASS)
        vm.cfg(6, USER)

    def compose():
        vm.call("mail_compose_new")
        vm.put(syms["mail_cmp_to"], "destino@exemplo.com")
        vm.put(syms["mail_cmp_subject"], "Assunto seguro")
        vm.put(BUF, "Corpo da mensagem.")
        vm.call("hdoc_insert_text", BUF)

    SMTP_OK = [b"220 smtp.exemplo.com\r\n",
               b"250-smtp.exemplo.com\r\n"
               b"250-AUTH LOGIN PLAIN\r\n250 OK\r\n",
               b"334 VXNlcm5hbWU6\r\n",
               b"334 UGFzc3dvcmQ6\r\n",
               b"235 Autenticado\r\n",
               b"250 OK\r\n", b"250 OK\r\n",
               b"354 Envie\r\n", b"250 Aceite\r\n",
               b"221 Adeus\r\n"]

    # SMTPS 465 + AUTH LOGIN
    vm.reset(); cfg_mail(465, 993); compose()
    vm.call("mail_start_smtp"); vm.conversa("tls", SMTP_OK)
    out = vm.out("tls")
    check("smtp 465 TLS + AUTH LOGIN + envio",
          vm.word("stub_tls_porta") == 465 and
          vm.cstr(syms["stub_tls_host"]) == "smtp.exemplo.com" and
          b"EHLO pios.local\r\n" in out and
          b"AUTH LOGIN\r\n" in out and
          base64.b64encode(USER.encode()) in out and
          base64.b64encode(PASS.encode()) in out and
          b"MAIL FROM:<eu@exemplo.com>" in out and
          b"Subject: Assunto seguro" in out and
          vm.out("plain") == b"" and vm.word("mail_sess") == 0,
          vm.status())
    check("smtp 465 ALPN vazio no connect (sem http/1.1)",
          vm.word("stub_tls_alpn_at_connect") == 0 and
          vm.word("stub_tls_alpn_len") == 0)
    fila = bytes(vm.uc.mem_read(syms["mail_outq"], 8192))
    check("smtp senha apagada da fila apos enviar",
          PASS.encode() not in fila and
          base64.b64encode(PASS.encode()) not in fila)

    # SMTPS 465 so AUTH PLAIN
    vm.reset(); cfg_mail(465, 993); compose()
    plain_ok = [r.replace(b"AUTH LOGIN PLAIN", b"AUTH PLAIN")
                for r in SMTP_OK if not r.startswith(b"334")]
    vm.call("mail_start_smtp"); vm.conversa("tls", plain_ok)
    esperado = base64.b64encode(
        b"\0" + USER.encode() + b"\0" + PASS.encode())
    check("smtp 465 AUTH PLAIN",
          b"AUTH PLAIN " + esperado in vm.out("tls") and
          b"AUTH LOGIN" not in vm.out("tls"), vm.status())

    # STARTTLS 587
    vm.reset(); cfg_mail(587, 993); compose()
    vm.call("mail_start_smtp")
    vm.conversa("plain",
                [b"220 smtp.exemplo.com\r\n",
                 b"250-smtp.exemplo.com\r\n"
                 b"250-STARTTLS\r\n250 AUTH LOGIN\r\n",
                 b"220 Pronto para TLS\r\n"])
    vm.conversa("tls", SMTP_OK[1:])
    plain = vm.out("plain")
    check("smtp 587 STARTTLS antes de senha/dados",
          vm.word("stub_tls_upgrade_n") == 1 and
          plain == b"EHLO pios.local\r\nSTARTTLS\r\n" and
          PASS.encode() not in plain and
          b"AUTH" not in plain and
          b"AUTH LOGIN" in vm.out("tls") and
          vm.word("mail_sess") == 0, vm.status())

    # 587 sem STARTTLS oferecido: nao cai para texto simples
    vm.reset(); cfg_mail(587, 993); compose()
    vm.call("mail_start_smtp")
    vm.conversa("plain", [b"220 smtp.exemplo.com\r\n",
                          b"250 AUTH LOGIN\r\n"])
    check("smtp 587 sem STARTTLS nao envia nada",
          vm.word("mail_sess") == 0 and
          "não oferece conexão segura" in vm.status() and
          vm.out("plain") == b"EHLO pios.local\r\n" and
          vm.word("stub_tls_upgrade_n") == 0, vm.status())

    # 587 certificado mau no upgrade
    vm.reset(); cfg_mail(587, 993); compose()
    vm.set_word("stub_tls_upgrade_ret", -8)
    vm.set_word("stub_tls_last_error", -8)
    vm.set_word("stub_tls_x509_error", -5)
    vm.call("mail_start_smtp")
    vm.conversa("plain",
                [b"220 smtp.exemplo.com\r\n",
                 b"250-STARTTLS\r\n250 OK\r\n",
                 b"220 Pronto\r\n"])
    check("smtp 587 certificado de outro servidor",
          vm.word("mail_sess") == 0 and
          "não corresponde a este servidor" in vm.status() and
          b"AUTH" not in vm.out("plain") and
          vm.out("tls") == b"", vm.status())

    # 465 certificado expirado ao ligar
    vm.reset(); cfg_mail(465, 993); compose()
    vm.set_word("stub_tls_connect_ret", -8)
    vm.set_word("stub_tls_last_error", -8)
    vm.set_word("stub_tls_x509_error", -3)
    vm.call("mail_start_smtp"); vm.ticks()
    check("smtp 465 certificado expirado",
          vm.word("mail_sess") == 0 and
          "Certificado expirado" in vm.status() and
          vm.out("plain") == b"" and vm.out("tls") == b"",
          vm.status())

    # AUTH recusado
    vm.reset(); cfg_mail(465, 993); compose()
    vm.call("mail_start_smtp")
    vm.conversa("tls", [r.replace(b"235 Autenticado",
                                  b"535 Recusado")
                        for r in SMTP_OK])
    check("smtp AUTH recusado nao envia a mensagem",
          vm.word("mail_sess") == 0 and
          "Login recusado" in vm.status() and
          b"MAIL FROM" not in vm.out("tls"), vm.status())

    # SMTP local 25 como antes (HELO, sem AUTH, sem TLS)
    vm.reset(); cfg_mail(25, 110); compose()
    vm.cfg(0, "192.168.1.10")
    vm.call("mail_start_smtp")
    vm.conversa("plain",
                [b"220 local\r\n", b"250 OK\r\n", b"250 OK\r\n",
                 b"250 OK\r\n", b"354 Envie\r\n",
                 b"250 Aceite\r\n", b"221 Adeus\r\n"])
    check("smtp 25 local intacto",
          vm.out("plain").startswith(b"HELO pios.local\r\n") and
          b"AUTH" not in vm.out("plain") and
          vm.word("stub_tls_connect_n") == 0 and
          vm.word("mail_sess") == 0, vm.status())

    # ---------- IMAP ----------
    def imap_msg(n, assunto):
        raw = (f"From: remetente@exemplo.com\r\n"
               f"To: {USER}\r\nSubject: {assunto}\r\n\r\n"
               f"Corpo {n}.\r\n").encode()
        return (f"* {n} FETCH (BODY[] {{{len(raw)}}}\r\n"
                .encode() + raw + b")\r\n" +
                b"a005 OK Fetch concluido\r\n")

    IMAP_TLS = [b"* OK IMAP pronto\r\n",
                b"a002 OK Login ok\r\n",
                b"* 2 EXISTS\r\n* 0 RECENT\r\n"
                b"a003 OK Select ok\r\n",
                imap_msg(1, "Primeira"),
                imap_msg(2, "Segunda"),
                b"* BYE Adeus\r\na006 OK Logout ok\r\n"]

    db_antes = vm.word("mail_db_n")
    vm.reset(); cfg_mail(465, 993)
    vm.call("mail_start_pop"); vm.conversa("tls", IMAP_TLS)
    out = vm.out("tls")
    check("imap 993 login/select/fetch/logout",
          vm.word("stub_tls_porta") == 993 and
          vm.cstr(syms["stub_tls_host"]) == "imap.exemplo.com" and
          f'a002 LOGIN "{USER}" "{PASS}"'.encode() in out and
          b"a003 SELECT INBOX" in out and
          b"a005 FETCH 1 (BODY.PEEK[])" in out and
          b"a005 FETCH 2 (BODY.PEEK[])" in out and
          b"a006 LOGOUT" in out and
          vm.out("plain") == b"" and vm.word("mail_sess") == 0 and
          vm.word("mail_pop_received") == 2 and
          vm.word("mail_db_n") == db_antes + 2, vm.status())

    # IMAP 143 STARTTLS
    vm.reset(); cfg_mail(465, 143)
    vm.call("mail_start_pop")
    vm.conversa("plain", [b"* OK IMAP pronto\r\n",
                          b"a001 OK TLS\r\n"])
    vm.conversa("tls", IMAP_TLS[1:])
    check("imap 143 STARTTLS antes do LOGIN",
          vm.word("stub_tls_upgrade_n") == 1 and
          vm.out("plain") == b"a001 STARTTLS\r\n" and
          PASS.encode() not in vm.out("plain") and
          b"a002 LOGIN" in vm.out("tls") and
          vm.word("mail_pop_received") == 2, vm.status())

    # IMAP 143 recusado
    vm.reset(); cfg_mail(465, 143)
    vm.call("mail_start_pop")
    vm.conversa("plain", [b"* OK IMAP pronto\r\n",
                          b"a001 NO Sem TLS\r\n"])
    check("imap 143 STARTTLS recusado nao envia senha",
          vm.word("mail_sess") == 0 and
          "recusou a conexão segura" in vm.status() and
          b"LOGIN" not in vm.out("plain") and
          PASS.encode() not in vm.out("plain"), vm.status())

    # ---------- POP3 ----------
    POP = [b"+OK POP3 pronto\r\n", b"+OK usuario\r\n",
           b"+OK caixa\r\n", b"+OK 1 100\r\n",
           b"+OK mensagem\r\n"
           b"From: a@exemplo.com\r\nSubject: Via POP3\r\n\r\n"
           b"Ola.\r\n.\r\n",
           b"+OK adeus\r\n"]
    vm.reset(); cfg_mail(465, 995)
    vm.call("mail_start_pop"); vm.conversa("tls", POP)
    check("pop3 995 seguro",
          vm.word("stub_tls_porta") == 995 and
          b"USER " + USER.encode() in vm.out("tls") and
          vm.out("plain") == b"" and
          vm.word("mail_pop_received") == 1, vm.status())

    vm.reset(); cfg_mail(25, 110)
    vm.cfg(2, "192.168.1.10")
    vm.call("mail_start_pop"); vm.conversa("plain", POP)
    check("pop3 110 local intacto",
          vm.word("stub_tls_connect_n") == 0 and
          b"USER " in vm.out("plain") and
          vm.word("mail_pop_received") == 1, vm.status())

    # DNS nao resolve
    vm.reset(); cfg_mail(465, 993)
    vm.set_word("stub_dns_ret", 3)
    vm.call("mail_start_pop"); vm.ticks()
    check("servidor nao encontrado (DNS) claro",
          vm.word("mail_sess") == 0 and
          "encontrar o servidor" in vm.status() and
          vm.word("stub_tls_connect_n") == 0, vm.status())

    # ---------- imagens https ----------
    def img_slot(url):
        vm.call("mail_images_prepare")
        vm.put(BUF, url)
        # mail_img_slot devolve ponteiro em x0
        vm.call("mail_img_slot", BUF)
        from unicorn.arm64_const import UC_ARM64_REG_X0
        return vm.uc.reg_read(UC_ARM64_REG_X0)

    vm.reset()
    vm.set_word("stub_tls_recv_empty", -1)
    slot = img_slot("https://example.com/logo.png")
    vm.queue("tls", http_resp(b"\x89PNG dados"))
    vm.call("mail_img_load", slot)
    estado = struct.unpack(
        "<i", vm.uc.mem_read(slot + 200, 4))[0]
    check("imagem https carrega com TLS",
          estado == 1 and vm.word("stub_tls_porta") == 443 and
          vm.cstr(syms["stub_tls_host"]) == "example.com")

    vm.reset()
    slot = img_slot("https://example.com/logo.png")
    vm.set_word("stub_tls_connect_ret", -8)
    vm.set_word("stub_tls_last_error", -8)
    vm.set_word("stub_tls_x509_error", -6)
    vm.call("mail_img_load", slot)
    estado = struct.unpack(
        "<i", vm.uc.mem_read(slot + 200, 4))[0]
    msg = vm.cstr(slot + 204, 96)
    check("imagem https certificado nao confiavel claro",
          estado == 2 and "certificado não confiável" in msg,
          msg)

    # ---------- textos de UI ----------
    fontes = {}
    for nome in ("mail.S", "pia.S", "settings.S"):
        with open(os.path.join(ROOT, nome)) as f:
            fontes[nome] = f.read()
    ui = "\n".join(
        ln for nome, txt in fontes.items()
        for ln in txt.splitlines() if ".asciz" in ln)
    check("UI sem processo interno",
          "fase TLS" not in ui and "sem TLS ainda" not in ui and
          "Sem TLS:" not in ui and "QEMU" not in ui and
          "depois do TLS" not in ui)
    check("config do e-mail anuncia portas seguras",
          "465 ou 587" in fontes["mail.S"] and
          "993, 143 ou 995" in fontes["mail.S"])

    print("RESULTADO:", "PASS" if not fails else f"FALHA {fails}")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
