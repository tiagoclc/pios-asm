#!/usr/bin/env python3
"""Teste host do TCP/mail em assembly, via emulacao (Unicorn).

Extrai de net.S os utilitarios + a seccao TCP (1b) e de
mail.S alguns helpers de texto, monta com clang/ld.lld,
corre o codigo AArch64 real em Unicorn e simula o par com
frames Ethernet/IP/TCP forjados em Python: ARP, SYN,
SYN-ACK, dados nos dois sentidos, ACK, fora de ordem,
retransmissao por timeout, FIN e RST. Verifica seq/ack e
checksums dos frames que o assembly emite.

Isto prova a logica da pilha, NAO o hardware: USB/LAN9514,
SD e framebuffer continuam por testar no Pi/QEMU.

Requer: clang, ld.lld, nm, python3-unicorn (pip install unicorn)
Uso: python3 tools/test_tcp_host.py
"""
import os
import re
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
RAM = 0x4000000  # mail rico v0.8 tem buffers grandes
SENTINEL = 0xDEAD0000


def extract(path, start_marker, end_marker):
    s = open(path).read()
    a = s.index(start_marker)
    b = s.index(end_marker, a)
    return s[a:b]


def build_harness(tmp, with_mail=False):
    net = os.path.join(ROOT, "net.S")
    mail = os.path.join(ROOT, "mail.S")
    utils = extract(net, "// net_memcpy:", "// net_print_mac:")
    be = extract(net, "// net_store_be16:", "// ------------------------------------------------------------\n// DHCP:")
    tcp = extract(net, "// ============================================================\n// 1b. TCP",
                  "// ============================================================\n// 2. WI-FI")
    helpers = ""
    for fn, nxt in ([] if with_mail else [("mail_strlen", "mail_strcpy"),
                    ("mail_strcpy", "mail_streq"),
                    ("mail_streq", "mail_prefix_ci"),
                    ("mail_prefix_ci", "mail_set_status"),
                    ("mail_edit_key", "mail_key")]):
        helpers += extract(mail, f"// {fn}:", f"// {nxt}:")
    mail_all = open(mail).read() if with_mail else ""
    mail_stubs = """
bnet_close:  // sem Navegador: pool vazio; CSS desligado
wcss_compute:
wcss_inherit:
    ret
fs_read_file:                   // x0=nome x1=buf w2=max -> w0=bytes/-1
    ldr     x3, =fs_mode
    ldr     w3, [x3]
    cbz     w3, 9f
    ldr     x3, =fs_cap_len
    ldr     w3, [x3]
    cmp     w2, w3
    b.le    1f
    mov     w2, w3
1:  ldr     x0, =fs_capture
    mov     w3, #0
2:  cmp     w3, w2
    b.ge    3f
    ldrb    w4, [x0, x3]
    strb    w4, [x1, x3]
    add     w3, w3, #1
    b       2b
3:  mov     w0, w2
    ret
9:  mov     w0, #-1
    ret
fs_write_file:                  // x0=nome x1=buf w2=len -> w0=0
    ldr     x3, =fs_cap_len
    str     w2, [x3]
    ldr     x0, =fs_capture
    mov     w3, #0
1:  cmp     w3, w2
    b.ge    2f
    ldrb    w4, [x1, x3]
    strb    w4, [x0, x3]
    add     w3, w3, #1
    b       1b
2:  mov     w0, #0
    ret
fill_rect:
fill_rounded_rect:
draw_text_t:
draw_text_p:
draw_button:
menu_ctx_open:
app_on_open:
app_raise:
editor_load:
sh_load_csv:
sl_load_prs:
md_open_loaded:
    ret
fs_read_path:
fs_write_path:
fs_list_path:
fs_mkdir:
md_decode_image:
md_load_name:
pia_api_http_get:
    mov     w0, #-1
    ret
// TLS doble: este cenario e TCP/e-mail em texto simples; o
// TLS real prova-se em test_tls*.py. Regista o ALPN limpo.
tls_set_alpn:
    ldr     x9, =stub_tls_alpn_len
    str     w1, [x9]
    mov     w0, #0
    ret
tls_connect:
tls_upgrade:
    mov     w0, #-2
    ret
tls_send:
tls_recv:
    mov     w0, #-1
    ret
tls_close:
    mov     w0, #0
    ret
tls_last_error:
    mov     w0, #-2
    ret
tls_last_x509_error:
    mov     w0, #0
    ret
uptime_seconds:
    mov     w0, #0
    ret
font_p_tables:                  // stub: tabelas a zero, altura 8
    ldr     x0, =font_stub_adv
    ldr     x1, =font_stub_off
    ldr     x2, =font_stub_bmp
    mov     w3, #8
    ret
.section .data,"aw",@progbits
.align 3
md_file_len: .word 0
stub_tls_alpn_len: .word 8
md_img_w: .word 0
md_img_h: .word 0
clip_on: .word 0
clip_x0: .word 0
clip_x1: .word 1024
clip_y0: .word 0
clip_y1: .word 768
draw_off_x: .word 0
draw_off_y: .word 0
fb_pitch: .word 4096
fb_ptr: .quad md_img_buf
ed_filename: .space 128
clock_offset: .quad 0
cal_base_year: .word 2027
cal_base_month: .word 1
cal_base_day: .word 1
md_img_buf: .space 1048576
font_stub_adv: .space 512
font_stub_off: .space 2048
font_stub_bmp: .space 8192
md_file_buf: .space 1048576
.section .text,"ax",@progbits
""" if with_mail else ""
    harness = f"""
.section .text,"ax",@progbits
.globl _start
_start:
    ret
// stubs do ambiente
net_now_ms:
    ldr     x0, =fake_ms
    ldr     x0, [x0]
    ret
net_send_frame:                 // x0=frame w1=len -> captura
    ldr     x2, =cap_count
    ldr     w3, [x2]
    add     w4, w3, #1
    str     w4, [x2]
    ldr     x2, =cap_len
    str     w1, [x2]
    ldr     x2, =cap_buf
    mov     w3, #0
1:  cmp     w3, w1
    b.ge    2f
    ldrb    w4, [x0, x3]
    strb    w4, [x2, x3]
    add     w3, w3, #1
    b       1b
2:  mov     w0, #0
    ret
print_string:
putc:
print_dec:
net_print_ip:
uart_try_getc:
    mov     w0, #-1
    ret
delay_ms:
net_poll:
    mov     w0, #0
    ret
{utils}
{be}
{tcp}
{helpers}
{mail_stubs}
{mail_all}
.section .data,"aw",@progbits
.align 3
fake_ms:    .quad 0
net_ready:  .word 1
net_mac:    .byte 0x02,0x50,0x69,0x4F,0x53,0x01
net_ip:     .byte 192,168,1,50
net_mask:   .byte 255,255,255,0
net_gw:     .byte 192,168,1,1
net_dns:    .byte 192,168,1,1
win_cur_id: .word 11
win_cur_x:  .word 70
win_cur_y:  .word 40
win_cur_w:  .word 760
win_cur_h:  .word 560
win_content_x:.word 78
win_content_y:.word 76
win_content_w:.word 744
win_content_h:.word 516
win_focused:.word 1
fs_mode:    .word 0
.section .bss,"aw",@nobits
.align 3
cap_count:  .word 0
cap_len:    .word 0
line_buffer:.space 128
net_frame_buf:.space 1600
cap_buf:    .space 1600
io_buf:     .space 4096
fs_cap_len: .word 0
fs_capture: .space 1024
"""
    src = os.path.join(tmp, "harness.S")
    obj = os.path.join(tmp, "harness.o")
    elf = os.path.join(tmp, "harness.elf")
    binf = os.path.join(tmp, "harness.bin")
    open(src, "w").write(harness)
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c", src,
                    "-o", obj], check=True)
    ldscript = os.path.join(tmp, "harness.ld")
    open(ldscript, "w").write(
        "SECTIONS { . = 0x%x; .text : { *(.text) } "
        ".rodata : { *(.rodata) } .data : { *(.data) } "
        ".bss : { *(.bss) } }" % BASE)
    subprocess.run(["ld.lld", "-T", ldscript, obj, "-o", elf], check=True)
    subprocess.run(["ld.lld", "-T", ldscript, "--oformat=binary", obj,
                    "-o", binf], check=True)
    syms = {}
    out = subprocess.run(["nm", elf], capture_output=True, text=True,
                         check=True).stdout
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 3:
            syms[parts[2]] = int(parts[0], 16)
    return open(binf, "rb").read(), syms


def csum(data):
    if len(data) % 2:
        data += b"\0"
    s = sum(struct.unpack(">%dH" % (len(data) // 2), data))
    while s >> 16:
        s = (s & 0xFFFF) + (s >> 16)
    return (~s) & 0xFFFF


def frame_tcp(src_ip, dst_ip, sport, dport, seq, ack, flags, payload=b"",
              win=4096):
    src_mac = bytes([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF])
    dst_mac = bytes([0x02, 0x50, 0x69, 0x4F, 0x53, 0x01])
    tcp = struct.pack(">HHIIBBHHH", sport, dport, seq, ack, 5 << 4,
                      flags, win, 0, 0) + payload
    pseudo = src_ip + dst_ip + struct.pack(">BBH", 0, 6, len(tcp))
    tcp = tcp[:16] + struct.pack(">H", csum(pseudo + tcp)) + tcp[18:]
    ip = struct.pack(">BBHHHBBH", 0x45, 0, 20 + len(tcp), 1, 0x4000,
                     64, 6, 0) + src_ip + dst_ip
    ip = ip[:10] + struct.pack(">H", csum(ip)) + ip[12:]
    return dst_mac + src_mac + b"\x08\x00" + ip + tcp


def parse_tcp(fr):
    assert fr[12:14] == b"\x08\x00", "ethertype"
    ihl = (fr[14] & 0xF) * 4
    total = struct.unpack(">H", fr[16:18])[0]
    assert csum(fr[14:14 + ihl]) == 0, "checksum IP emitido invalido"
    src, dst = fr[26:30], fr[30:34]
    seg = fr[14 + ihl:14 + total]
    pseudo = src + dst + struct.pack(">BBH", 0, 6, len(seg))
    assert csum(pseudo + seg) == 0, "checksum TCP emitido invalido"
    sport, dport, seq, ack = struct.unpack(">HHII", seg[:12])
    doff = (seg[12] >> 4) * 4
    return dict(sport=sport, dport=dport, seq=seq, ack=ack,
                flags=seg[13], win=struct.unpack(">H", seg[14:16])[0],
                payload=seg[doff:])


def main():
    try:
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        from unicorn.arm64_const import (UC_ARM64_REG_X0, UC_ARM64_REG_X1,
                                         UC_ARM64_REG_X2, UC_ARM64_REG_X3,
                                         UC_ARM64_REG_SP, UC_ARM64_REG_LR,
                                         UC_ARM64_REG_PC)
    except ImportError:
        print("Falta unicorn: pip install unicorn")
        return 2
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build_harness(tmp)
    uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
    uc.mem_map(BASE, RAM)
    uc.mem_map(SENTINEL & ~0xFFF, 0x1000)
    uc.mem_write(BASE, code)
    regs = [UC_ARM64_REG_X0, UC_ARM64_REG_X1, UC_ARM64_REG_X2,
            UC_ARM64_REG_X3]
    from unicorn import UC_HOOK_MEM_INVALID
    from unicorn.arm64_const import UC_ARM64_REG_PC
    def _invalid(uc, access, addr, size, value, data):
        pc = uc.reg_read(UC_ARM64_REG_PC)
        near = sorted(((a, n) for n, a in syms.items() if a <= pc),
                      reverse=True)[:2]
        print(f"INVALID addr={addr:#x} pc={pc:#x} near={near}")
        return False
    uc.hook_add(UC_HOOK_MEM_INVALID, _invalid)

    def call(name, *args):
        for r, a in zip(regs, args):
            uc.reg_write(r, a & 0xFFFFFFFFFFFFFFFF)
        uc.reg_write(UC_ARM64_REG_SP, BASE + RAM - 0x1000)
        uc.reg_write(UC_ARM64_REG_LR, SENTINEL)
        uc.emu_start(syms[name], SENTINEL, count=2000000)
        return uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF

    def rd32(name):
        return struct.unpack("<I", uc.mem_read(syms[name], 4))[0]

    def wr32(name, v):
        uc.mem_write(syms[name], struct.pack("<I", v))

    def captured():
        n = rd32("cap_len")
        return bytes(uc.mem_read(syms["cap_buf"], n))

    def set_ms(v):
        uc.mem_write(syms["fake_ms"], struct.pack("<Q", v))

    io = syms["io_buf"]
    server_ip = bytes([192, 168, 1, 10])
    my_ip = bytes([192, 168, 1, 50])

    # helpers de texto do mail.S
    uc.mem_write(io, b"Subject: ola\0")
    assert call("mail_strlen", io) == 12
    uc.mem_write(io + 64, b"subject:\0")
    assert call("mail_prefix_ci", io, io + 64) == 1
    uc.mem_write(io, b"abc\0")
    assert call("mail_edit_key", io, 16, ord("d")) == 1
    assert bytes(uc.mem_read(io, 5)) == b"abcd\0"
    assert call("mail_edit_key", io, 16, 8) == 1
    assert bytes(uc.mem_read(io, 4)) == b"abc\0"
    print("helpers mail.S OK")

    # net_parse_ip
    uc.mem_write(io, b"192.168.1.10:7777\0")
    end = call("net_parse_ip", io, io + 64)
    assert bytes(uc.mem_read(io + 64, 4)) == server_ip
    assert end == io + 12
    uc.mem_write(io, b"999.1.1.1\0")
    assert call("net_parse_ip", io, io + 64) == 0
    print("net_parse_ip OK")

    # ligar sem cache ARP: sai pedido ARP, nao SYN
    uc.mem_write(io, server_ip)
    assert call("tcp_connect", io, 7777) == 0
    assert rd32("tcp_state") == 1
    fr = captured()
    assert fr[12:14] == b"\x08\x06" and fr[38:42] == server_ip, \
        "esperava ARP request"
    print("ARP request OK")

    # aprender MAC e retransmitir SYN apos RTO
    uc.mem_write(io, server_ip)
    uc.mem_write(io + 16, bytes([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]))
    call("arp_learn", io, io + 16)
    set_ms(1500)
    call("tcp_tick")
    syn = parse_tcp(captured())
    iss = syn["seq"]
    lport = syn["sport"]
    assert syn["flags"] == 0x02 and syn["dport"] == 7777
    assert syn["win"] == 4096
    print(f"SYN OK (iss={iss} porta local={lport})")

    # SYN-ACK do servidor
    fr = frame_tcp(server_ip, my_ip, 7777, lport, 1000, iss + 1, 0x12)
    uc.mem_write(io, fr)
    call("tcp_input", io, 20, len(fr) - 14)
    assert rd32("tcp_state") == 2, "nao estabeleceu"
    ack = parse_tcp(captured())
    assert ack["flags"] == 0x10 and ack["ack"] == 1001
    assert ack["seq"] == iss + 1
    print("handshake SYN/SYN-ACK/ACK OK")

    # enviar dados e receber ACK
    uc.mem_write(io, b"ola\n")
    assert call("tcp_send", io, 4) == 4
    seg = parse_tcp(captured())
    assert seg["payload"] == b"ola\n" and seg["seq"] == iss + 1
    assert seg["flags"] & 0x08
    fr = frame_tcp(server_ip, my_ip, 7777, lport, 1001, iss + 5, 0x10)
    uc.mem_write(io, fr)
    call("tcp_input", io, 20, len(fr) - 14)
    assert rd32("tcp_tx_len") == 0
    print("envio + ACK OK")

    # receber dados em sequencia
    fr = frame_tcp(server_ip, my_ip, 7777, lport, 1001, iss + 5, 0x18,
                   b"resposta\n")
    uc.mem_write(io, fr)
    call("tcp_input", io, 20, len(fr) - 14)
    ack = parse_tcp(captured())
    assert ack["ack"] == 1010
    n = call("tcp_recv", io + 512, 64)
    assert bytes(uc.mem_read(io + 512, n)) == b"resposta\n"
    print("rececao ordenada + ACK OK")

    # fora de ordem: descartado com ACK duplicado
    fr = frame_tcp(server_ip, my_ip, 7777, lport, 1020, iss + 5, 0x18,
                   b"futuro")
    uc.mem_write(io, fr)
    call("tcp_input", io, 20, len(fr) - 14)
    ack = parse_tcp(captured())
    assert ack["ack"] == 1010
    assert call("tcp_recv", io + 512, 64) == 0
    print("fora de ordem descartado OK")

    # retransmissao por timeout
    uc.mem_write(io, b"abc")
    assert call("tcp_send", io, 3) == 3
    first = parse_tcp(captured())
    set_ms(1500 + 2500)
    call("tcp_tick")
    again = parse_tcp(captured())
    assert again["seq"] == first["seq"] and again["payload"] == b"abc"
    print("retransmissao por RTO OK")
    # ACK final dos dados
    fr = frame_tcp(server_ip, my_ip, 7777, lport, 1010, iss + 8, 0x10)
    uc.mem_write(io, fr)
    call("tcp_input", io, 20, len(fr) - 14)
    assert rd32("tcp_tx_len") == 0

    # fecho gracioso: FIN nosso, FIN+ACK do servidor
    call("tcp_close")
    fin = parse_tcp(captured())
    assert fin["flags"] & 0x01 and fin["seq"] == iss + 8
    assert rd32("tcp_state") == 3
    fr = frame_tcp(server_ip, my_ip, 7777, lport, 1010, iss + 9, 0x11)
    uc.mem_write(io, fr)
    call("tcp_input", io, 20, len(fr) - 14)
    assert rd32("tcp_state") == 0 and rd32("tcp_eof") == 1
    print("FIN nos dois sentidos OK")

    # RST recusa
    uc.mem_write(io, server_ip)
    assert call("tcp_connect", io, 7777) == 0
    syn = parse_tcp(captured())
    fr = frame_tcp(server_ip, my_ip, 7777, syn["sport"], 0,
                   syn["seq"] + 1, 0x14)
    uc.mem_write(io, fr)
    call("tcp_input", io, 20, len(fr) - 14)
    assert rd32("tcp_state") == 0 and rd32("tcp_err") == 2
    print("RST/recusado OK")

    # checksum mau e descartado (sem mudar estado)
    uc.mem_write(io, server_ip)
    assert call("tcp_connect", io, 7777) == 0
    syn = parse_tcp(captured())
    fr = bytearray(frame_tcp(server_ip, my_ip, 7777, syn["sport"],
                             5000, syn["seq"] + 1, 0x12))
    fr[-1] ^= 0xFF
    uc.mem_write(io, bytes(fr))
    call("tcp_input", io, 20, len(fr) - 14)
    assert rd32("tcp_state") == 1, "SYN-ACK com checksum mau aceite!"
    print("checksum invalido descartado OK")
    print("TODOS OS TESTES HOST TCP OK")
    return mail_scenario()


def mail_scenario():
    """POP3/SMTP/chat/mail.cfg com o assembly real de mail.S."""
    from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
    from unicorn.arm64_const import (UC_ARM64_REG_X0, UC_ARM64_REG_X1,
                                     UC_ARM64_REG_X2, UC_ARM64_REG_X3,
                                     UC_ARM64_REG_SP, UC_ARM64_REG_LR)
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build_harness(tmp, with_mail=True)
    uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
    uc.mem_map(BASE, RAM)
    uc.mem_map(SENTINEL & ~0xFFF, 0x1000)
    uc.mem_write(BASE, code)
    regs = [UC_ARM64_REG_X0, UC_ARM64_REG_X1, UC_ARM64_REG_X2,
            UC_ARM64_REG_X3]
    from unicorn import UC_HOOK_MEM_INVALID
    from unicorn.arm64_const import UC_ARM64_REG_PC
    def _invalid2(uc, access, addr, size, value, data):
        pc = uc.reg_read(UC_ARM64_REG_PC)
        near = sorted(((a, n) for n, a in syms.items() if a <= pc),
                      reverse=True)[:2]
        print(f"INVALID addr={addr:#x} pc={pc:#x} near={near}")
        return False
    uc.hook_add(UC_HOOK_MEM_INVALID, _invalid2)

    def call(name, *args):
        for r, a in zip(regs, args):
            uc.reg_write(r, a & 0xFFFFFFFFFFFFFFFF)
        uc.reg_write(UC_ARM64_REG_SP, BASE + RAM - 0x1000)
        uc.reg_write(UC_ARM64_REG_LR, SENTINEL)
        try:
            uc.emu_start(syms[name], SENTINEL, count=5000000)
        except Exception:
            pc = uc.reg_read(UC_ARM64_REG_PC)
            near = sorted(((a, n) for n, a in syms.items()
                           if a <= pc), reverse=True)[:3]
            print(f"EXCECAO em {name} pc={pc:#x} near={near}")
            raise
        return uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF

    def rd32(name):
        return struct.unpack("<I", uc.mem_read(syms[name], 4))[0]

    def wr32(name, v):
        uc.mem_write(syms[name], struct.pack("<I", v))

    def cstr(name, maxlen=200):
        data = bytes(uc.mem_read(syms[name], maxlen))
        return data.split(b"\0")[0].decode()

    io = syms["io_buf"]
    server_ip = bytes([192, 168, 1, 10])
    my_ip = bytes([192, 168, 1, 50])
    state = {"srv_seq": 2000, "cli_ack": 0, "lport": 0, "sport": 0}

    def captured():
        n = rd32("cap_len")
        fr = bytes(uc.mem_read(syms["cap_buf"], n))
        if fr[12:14] != b"\x08\x00":
            return None
        seg = parse_tcp(fr)
        state["cli_ack"] = seg["seq"] + len(seg["payload"]) + \
            (1 if seg["flags"] & 0x03 else 0)
        return seg

    def inject(payload=b"", flags=0x18):
        fr = frame_tcp(server_ip, my_ip, state["sport"],
                       state["lport"], state["srv_seq"],
                       state["cli_ack"], flags, payload)
        state["srv_seq"] += len(payload) + (1 if flags & 0x03 else 0)
        uc.mem_write(io, fr)
        call("tcp_input", io, 20, len(fr) - 14)

    def connect(sport):
        """Apos mail_start_*: SYN capturado -> SYN-ACK -> tick."""
        syn = captured()
        assert syn and syn["flags"] == 0x02 and syn["dport"] == sport, syn
        state["lport"] = syn["sport"]
        state["sport"] = sport
        state["srv_seq"] = 2000
        inject(b"", flags=0x12)          # SYN-ACK
        assert rd32("tcp_state") == 2
        captured()                        # ACK do handshake
        call("mail_tick")

    def expect_send(text):
        call("mail_tick")
        seg = captured()
        assert seg and seg["payload"] == text, (seg, text)

    # config: campos diretos (mail_cfg_load testado no fim)
    wr32("mail_inited", 1)
    fields = ["192.168.1.10", "2525", "192.168.1.10", "8110",
              "eu@teste.local", "segredo", "eu@teste.local",
              "192.168.1.10", "7777", "pios"]
    for i, v in enumerate(fields):
        uc.mem_write(syms["mail_cfg_fields"] + i * 64,
                     v.encode() + b"\0")
    uc.mem_write(io, server_ip)
    uc.mem_write(io + 16, bytes([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]))
    call("arp_learn", io, io + 16)

    # ---- POP3 completo ----
    call("mail_start_pop")
    connect(8110)
    inject(b"+OK POP3 teste\r\n")
    expect_send(b"USER eu@teste.local\r\n")
    inject(b"+OK\r\n")
    expect_send(b"PASS segredo\r\n")
    inject(b"+OK caixa aberta\r\n")
    expect_send(b"STAT\r\n")
    inject(b"+OK 1 123\r\n")
    expect_send(b"RETR 1\r\n")
    inject(b"+OK 123 bytes\r\n")
    call("mail_tick")
    inject(b"From: servidor@teste.local\r\n"
           b"Subject: Ola do teste\r\n"
           b"\r\n"
           b"Corpo da mensagem.\r\n"
           b"..ponto inicial\r\n"
           b".\r\n")
    expect_send(b"QUIT\r\n")
    inject(b"+OK adeus\r\n")
    call("mail_tick")
    assert rd32("mail_sess") == 0 and rd32("mail_db_n") == 1
    # email.db v0.8: indice RAM stride 320, assunto em +32;
    # raw em mail_db_buf + u32(idx+24), len u32(idx+28)
    idx = syms["mail_db_idx"]
    subj = bytes(uc.mem_read(idx + 32, 128)).split(b"\0")[0]
    raw_off = struct.unpack("<I", uc.mem_read(idx + 24, 4))[0]
    raw_len = struct.unpack("<I", uc.mem_read(idx + 28, 4))[0]
    body = bytes(uc.mem_read(syms["mail_db_buf"] + raw_off, raw_len))
    assert subj == b"Ola do teste", subj
    assert b"Corpo da mensagem." in body and b".ponto inicial" in body, body
    print("POP3 completo (USER/PASS/STAT/RETR/QUIT) OK:", cstr("mail_status_buf"))

    # ---- SMTP completo ----
    uc.mem_write(syms["mail_cmp_to"], b"dest@teste.local\0")
    uc.mem_write(syms["mail_cmp_subject"], b"Assunto teste\0")
    # corpo rico v0.8 vive no hdoc (html.S), nao em mail_cmp_body
    uc.mem_write(io, b"linha um\n.ponto\n\0")
    call("hdoc_load_text", io)
    wr32("mail_mode", 2)
    call("mail_start_smtp")
    connect(2525)
    inject(b"220 teste SMTP\r\n")
    expect_send(b"HELO pios.local\r\n")
    inject(b"250 teste\r\n")
    expect_send(b"MAIL FROM:<eu@teste.local>\r\n")
    inject(b"250 OK\r\n")
    expect_send(b"RCPT TO:<dest@teste.local>\r\n")
    inject(b"250 OK\r\n")
    expect_send(b"DATA\r\n")
    inject(b"354 vai\r\n")
    call("mail_tick")
    seg = captured()
    assert b"Subject: Assunto teste\r\n" in seg["payload"], seg
    # MIME multipart/alternative: texto em base64; descodificar
    # e conferir corpo + ponto inicial; fim DATA = CRLF.CRLF
    import base64 as _b64
    assert seg["payload"].endswith(b"\r\n.\r\n"), seg
    _parts = seg["payload"].split(b"Content-Transfer-Encoding: base64\r\n\r\n")
    _decoded = b""
    for _part in _parts[1:]:
        _chunk = _part.split(b"\r\n--")[0].replace(b"\r\n", b"")
        try:
            _decoded += _b64.b64decode(_chunk)
        except Exception:
            pass
    assert b"linha um" in _decoded and b".ponto" in _decoded, _decoded
    inject(b"250 OK aceite\r\n")
    expect_send(b"QUIT\r\n")
    inject(b"221 adeus\r\n")
    call("mail_tick")
    assert rd32("mail_sess") == 0 and rd32("mail_mode") == 0
    print("SMTP completo (HELO/MAIL/RCPT/DATA/QUIT) OK:", cstr("mail_status_buf"))

    # ---- chat ----
    call("mail_start_chat")
    connect(7777)
    seg = captured()
    assert seg["payload"] == b"NICK pios\n", seg
    inject(b"pc: ola do PC\n")
    call("mail_tick")
    hist = bytes(uc.mem_read(syms["mail_chat_hist"], 24 * 100))
    assert b"pc: ola do PC" in hist
    uc.mem_write(syms["mail_chat_input"], b"ola do Pi\0")
    call("mail_key", 12, 13)
    seg = captured()
    assert seg["payload"] == b"ola do Pi\n", seg
    call("mail_chat_disconnect")
    assert rd32("mail_sess") == 0
    print("chat NICK/enviar/receber OK")

    # ---- desenho/clique/teclas (fumo, sem crash) ----
    for mode in (0, 1, 2, 3):
        wr32("mail_mode", mode)
        call("mail_draw_app", 11)
    wr32("mail_mode", 0)
    call("mail_draw_app", 12)
    wr32("mail_mode", 3)
    call("mail_draw_app", 12)
    wr32("mail_mode", 0)
    # clique Escrever (botao 1) -> compose; escrever Para/Assunto/corpo
    call("mail_click", 11, 181, 49, 0)  # Escrever (botao 1)
    assert rd32("mail_mode") == 2
    for ch in b"dest@teste.local":
        call("mail_key", 11, ch)
    call("mail_key", 11, 9)               # Tab
    for ch in b"Assunto":
        call("mail_key", 11, ch)
    call("mail_key", 11, 9)
    for ch in b"corpo da mensagem":
        call("mail_key", 11, ch)
    call("mail_key", 11, 13)              # Enter no corpo
    call("mail_draw_app", 11)
    # clique Voltar (botao 1 em compose) -> lista; clique linha -> ler
    call("mail_click", 11, 181, 49, 0)  # Voltar (botao 1)
    assert rd32("mail_mode") == 0
    call("mail_click", 11, 100, 140, 0)  # linha lista rica
    assert rd32("mail_mode") == 1
    call("mail_key", 11, 257)             # scroll baixo
    call("mail_draw_app", 11)
    # Config: clique campo 0, escrever, Tab
    wr32("mail_mode", 0)
    call("mail_click", 11, 417, 49, 0)  # Config (botao 3)
    assert rd32("mail_mode") == 3
    call("mail_click", 11, 200, 81, 0)  # campo config 0
    call("mail_key", 11, ord("9"))
    call("mail_key", 11, 8)
    call("mail_key", 11, 9)
    call("mail_draw_app", 11)
    wr32("mail_mode", 0)
    print("desenho/clique/teclas Email+Mensagens OK (sem crash)")

    # ---- mail.cfg guardar/carregar ----
    assert call("mail_cfg_save") == 0
    cap = bytes(uc.mem_read(syms["fs_capture"], rd32("fs_cap_len")))
    assert b"smtp_ip=192.168.1.10\n" in cap and b"nick=pios\n" in cap, cap
    uc.mem_write(syms["mail_cfg_fields"], b"\0" * 640)
    wr32("fs_mode", 1)
    call("mail_cfg_load")
    f0 = bytes(uc.mem_read(syms["mail_cfg_fields"], 64)).split(b"\0")[0]
    f9 = bytes(uc.mem_read(syms["mail_cfg_fields"] + 9 * 64, 64))\
        .split(b"\0")[0]
    assert f0 == b"192.168.1.10" and f9 == b"pios", (f0, f9)
    print("mail.cfg guardar/carregar OK")
    print("TODOS OS TESTES HOST mail.S OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
