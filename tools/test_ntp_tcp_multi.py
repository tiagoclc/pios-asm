#!/usr/bin/env python3
"""Teste host NTP + TCP multi-ligacao/listen (v0.8), via Unicorn.

Extrai de net.S os utilitarios + seccao 1b (TCP legado, DNS,
NTP 1c, TCP multi 1d) e corre o assembly AArch64 real com
pares forjados em Python:
- NTP com servidor da opcao DHCP 42: query UDP/123, resposta
  com originate ecoado, acerto de relogio/calendario em hora
  de verao de Lisboa (UTC+1) e de inverno (UTC+0), gravacao
  nas preferencias (settings_save chamado), base+uptime.
- NTP sem servidor DHCP: resolucao DNS assincrona de
  pool.ntp.org e query para o IP resolvido.
- NTP invalido (stratum 0, originate errado) ignorado;
  timeout mantem a hora anterior e agenda nova tentativa.
- TCP listen/accept com 2 clientes em simultaneo, eco nos
  dois, FIN/EOF, RST para porta fechada.
- TCP cliente: 2 ligacoes de saida em simultaneo.

Prova a logica, NAO o hardware (LAN9514/rede real por testar
no Pi). Requer: clang, ld.lld, nm, unicorn.
Uso: python3 tools/test_ntp_tcp_multi.py
Desenvolvido por tiagoclc.
"""
import calendar
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
RAM = 0x1000000
SENTINEL = 0xDEAD0000
MY_IP = bytes([192, 168, 1, 50])
MY_MAC = bytes([0x02, 0x50, 0x69, 0x4F, 0x53, 0x01])
SRV_MAC = bytes([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF])
GW_IP = bytes([192, 168, 1, 1])


def extract(path, start, end):
    s = open(path).read()
    a = s.index(start)
    b = s.index(end, a)
    return s[a:b]


def build(tmp):
    net = os.path.join(ROOT, "net.S")
    utils = extract(net, "// net_memcpy:", "// net_print_mac:")
    print_ip = extract(net, "// net_print_ip:",
                       "// ------------------------------------------------------------\n"
                       "// GPIO helpers")
    be = extract(net, "// net_store_be16:",
                 "// ------------------------------------------------------------\n// DHCP:")
    tcp = extract(net, "// ============================================================\n// 1b. TCP",
                  "// ============================================================\n// 2. WI-FI")
    harness = f"""
.section .text,"ax",@progbits
.globl _start
_start:
    ret
net_now_ms:
    ldr     x0, =fake_ms
    ldr     x0, [x0]
    ret
delay_ms:
    ldr     x1, =fake_ms
    ldr     x2, [x1]
    add     x2, x2, x0
    str     x2, [x1]
    ret
net_send_frame:                 // x0=frame w1=len -> fila de captura
    stp     x19, x21, [sp, #-32]!
    mov     x19, x0
    mov     w20, w1
    ldr     x0, =cap_count
    ldr     w21, [x0]
    and     w2, w21, #15
    ldr     x3, =cap_lens
    str     w20, [x3, x2, lsl #2]
    ldr     x3, =cap_buf
    lsl     w2, w2, #11         // slot 2048
    add     x3, x3, x2
    mov     w2, #0
1:  cmp     w2, w20
    b.ge    2f
    ldrb    w4, [x19, x2]
    strb    w4, [x3, x2]
    add     w2, w2, #1
    b       1b
2:  add     w21, w21, #1
    ldr     x0, =cap_count
    str     w21, [x0]
    mov     w0, #0
    ldp     x19, x21, [sp], #32
    ret
net_poll:
    mov     w0, #0
    ret
print_string:
    ldr     x1, =text_len
    ldr     w2, [x1]
    ldr     x3, =text_buf
    mov     w4, #0
1:  ldrb    w5, [x0, x4]
    cbz     w5, 2f
    strb    w5, [x3, x2]
    add     w2, w2, #1
    add     w4, w4, #1
    b       1b
2:  str     w2, [x1]
    ret
putc:
    ldr     x1, =text_len
    ldr     w2, [x1]
    ldr     x3, =text_buf
    strb    w0, [x3, x2]
    add     w2, w2, #1
    str     w2, [x1]
    ret
print_dec:
    stp     x19, x30, [sp, #-32]!
    mov     x19, x0
    add     x1, sp, #31
    strb    wzr, [x1]
    cbnz    x19, 1f
    sub     x1, x1, #1
    mov     w2, #'0'
    strb    w2, [x1]
    b       3f
1:  cbz     x19, 3f
    mov     x2, #10
    udiv    x3, x19, x2
    msub    x4, x3, x2, x19
    add     w4, w4, #'0'
    sub     x1, x1, #1
    strb    w4, [x1]
    mov     x19, x3
    b       1b
3:  mov     x0, x1
    bl      print_string
    ldp     x19, x30, [sp], #32
    ret
uart_try_getc:
    mov     w0, #-1
    ret
settings_save:
    ldr     x0, =save_count
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w0, #0
    ret
{utils}
{print_ip}
{be}
{tcp}
.section .data,"aw",@progbits
.align 3
fake_ms:    .quad 3600000
net_ready:  .word 1
net_mac:    .byte 0x02,0x50,0x69,0x4F,0x53,0x01
net_ip:     .byte 192,168,1,50
net_mask:   .byte 255,255,255,0
net_gw:     .byte 192,168,1,1
net_dns:    .byte 192,168,1,1
cal_base_year:  .word 2026
cal_base_month: .word 12
cal_base_day:   .word 31
cal_view_year:  .word 2026
cal_view_month: .word 12
clock_offset:   .quad 0
.section .bss,"aw",@nobits
.align 3
cap_count:  .word 0
cap_lens:   .space 64
cap_buf:    .space 32768
text_len:   .word 0
save_count: .word 0
text_buf:   .space 8192
line_buffer:.space 256
net_frame_buf:.space 1600
io_buf:     .space 4096
"""
    src = os.path.join(tmp, "h.S")
    obj = os.path.join(tmp, "h.o")
    elf = os.path.join(tmp, "h.elf")
    binf = os.path.join(tmp, "h.bin")
    open(src, "w").write(harness)
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c", src,
                    "-o", obj], check=True)
    ld = os.path.join(tmp, "h.ld")
    open(ld, "w").write(
        "SECTIONS { . = 0x%x; .text : { *(.text) } .rodata : { *(.rodata) } "
        ".data : { *(.data) } .bss : { *(.bss) } }" % BASE)
    subprocess.run(["ld.lld", "-T", ld, obj, "-o", elf], check=True)
    subprocess.run(["ld.lld", "-T", ld, "--oformat=binary", obj,
                    "-o", binf], check=True)
    syms = {}
    out = subprocess.run(["nm", elf], capture_output=True, text=True,
                         check=True).stdout
    for line in out.splitlines():
        p = line.split()
        if len(p) == 3:
            syms[p[2]] = int(p[0], 16)
    return open(binf, "rb").read(), syms


def csum(data):
    if len(data) % 2:
        data += b"\0"
    s = sum(struct.unpack(">%dH" % (len(data) // 2), data))
    while s >> 16:
        s = (s & 0xFFFF) + (s >> 16)
    return (~s) & 0xFFFF


def eth_ip(src_ip, proto, payload):
    total = 20 + len(payload)
    hdr = struct.pack(">BBHHHBBH", 0x45, 0, total, 1, 0x4000, 64,
                      proto, 0) + src_ip + MY_IP
    hdr = hdr[:10] + struct.pack(">H", csum(hdr)) + hdr[12:]
    return SRV_MAC + MY_MAC + b"\x08\x00" + hdr + payload


def udp_pkt(src_ip, sport, dport, payload):
    ln = 8 + len(payload)
    u = struct.pack(">HHHH", sport, dport, ln, 0) + payload
    pseudo = src_ip + MY_IP + struct.pack(">BBH", 0, 17, ln)
    u = u[:6] + struct.pack(">H", csum(pseudo + u)) + u[8:]
    return eth_ip(src_ip, 17, u)


def tcp_pkt(src_ip, sport, dport, seq, ack, flags, payload=b"", win=4096):
    t = struct.pack(">HHIIBBHHH", sport, dport, seq, ack, 0x50, flags,
                    win, 0, 0) + payload
    pseudo = src_ip + MY_IP + struct.pack(">BBH", 0, 6, len(t))
    t = t[:16] + struct.pack(">H", csum(pseudo + t)) + t[18:]
    return eth_ip(src_ip, 6, t)


def parse_frame(f):
    """-> dict com campos IP/UDP/TCP de um frame capturado."""
    d = {"dst_mac": f[0:6], "src_mac": f[6:12],
         "ethertype": struct.unpack(">H", f[12:14])[0]}
    if d["ethertype"] != 0x0800:
        return d
    ihl = (f[14] & 0xF) * 4
    d["proto"] = f[23]
    d["src_ip"] = f[26:30]
    d["dst_ip"] = f[30:34]
    total = struct.unpack(">H", f[16:18])[0]
    payload = f[14 + ihl:14 + total]
    d["payload"] = payload
    if d["proto"] in (6, 17) and len(payload) >= 4:
        d["sport"], d["dport"] = struct.unpack(">HH", payload[:4])
    if d["proto"] == 6 and len(payload) >= 20:
        d["seq"], d["ack"] = struct.unpack(">II", payload[4:12])
        d["flags"] = payload[13]
        hlen = (payload[12] >> 4) * 4
        d["data"] = payload[hlen:]
        pseudo = d["src_ip"] + d["dst_ip"] + struct.pack(
            ">BBH", 0, 6, len(payload))
        d["csum_ok"] = csum(pseudo + payload) == 0
    if d["proto"] == 17 and len(payload) >= 8:
        d["data"] = payload[8:]
    return d


def main():
    from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_ARM
    from unicorn.arm64_const import (UC_ARM64_REG_SP, UC_ARM64_REG_LR,
                                     UC_ARM64_REG_X0, UC_ARM64_REG_X1,
                                     UC_ARM64_REG_X2)
    checks = []

    def check(name, cond):
        checks.append((name, bool(cond)))
        print(("OK  " if cond else "FALHA ") + name)

    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
    uc = Uc(UC_ARCH_ARM64, UC_MODE_ARM)
    uc.mem_map(BASE, RAM)
    uc.mem_write(BASE, code)
    uc.reg_write(UC_ARM64_REG_SP, BASE + RAM - 0x10000)
    from unicorn import UC_HOOK_MEM_INVALID
    from unicorn.arm64_const import UC_ARM64_REG_PC
    inv_syms = {v: k for k, v in syms.items()}

    def on_invalid(uc_, access, address, size, value, data):
        pc = uc_.reg_read(UC_ARM64_REG_PC)
        near = max((a for a in inv_syms if a <= pc), default=0)
        print("mem invalida pc=%#x (%s+%#x) addr=%#x" % (
            pc, inv_syms.get(near, "?"), pc - near, address))
        return False
    uc.hook_add(UC_HOOK_MEM_INVALID, on_invalid)

    def call(name, x0=0, x1=0, x2=0):
        uc.reg_write(UC_ARM64_REG_X0, x0)
        uc.reg_write(UC_ARM64_REG_X1, x1)
        uc.reg_write(UC_ARM64_REG_X2, x2)
        uc.reg_write(UC_ARM64_REG_LR, SENTINEL)
        try:
            uc.emu_start(syms[name], SENTINEL, count=4000000)
        except Exception:
            from unicorn.arm64_const import UC_ARM64_REG_PC
            pc = uc.reg_read(UC_ARM64_REG_PC)
            inv = {v: k for k, v in syms.items()}
            near = max((a for a in inv if a <= pc), default=0)
            print("excecao em", name, hex(pc), inv.get(near), hex(pc-near))
            raise
        return uc.reg_read(UC_ARM64_REG_X0)

    def rd32(name):
        return struct.unpack("<I", uc.mem_read(syms[name], 4))[0]

    def rd64(name):
        return struct.unpack("<q", uc.mem_read(syms[name], 8))[0]

    def wr32(name, v):
        uc.mem_write(syms[name], struct.pack("<I", v & 0xFFFFFFFF))

    def wr64(name, v):
        uc.mem_write(syms[name], struct.pack("<q", v))

    def caps():
        n = rd32("cap_count")
        out = []
        for i in range(n):
            ln = struct.unpack("<I", uc.mem_read(
                syms["cap_lens"] + (i & 15) * 4, 4))[0]
            out.append(bytes(uc.mem_read(
                syms["cap_buf"] + (i & 15) * 2048, ln)))
        return out

    def clear_caps():
        wr32("cap_count", 0)

    def inject(frame, fn):
        uc.mem_write(syms["io_buf"], frame)
        total = struct.unpack(">H", frame[16:18])[0]
        return call(fn, syms["io_buf"], 20, total)

    def text():
        return bytes(uc.mem_read(syms["text_buf"],
                                 rd32("text_len"))).decode(
                                     errors="replace")

    # ARP: aprender gateway e clientes
    for ip in [GW_IP, bytes([192, 168, 1, 60]), bytes([192, 168, 1, 61]),
               bytes([203, 0, 113, 10])]:
        uc.mem_write(syms["io_buf"], ip + SRV_MAC)
        call("arp_learn", syms["io_buf"], syms["io_buf"] + 4)

    # ---------- NTP via servidor DHCP (verao, UTC+1) ----------
    uc.mem_write(syms["ntp_dhcp_server"], GW_IP)
    clear_caps()
    call("ntp_on_network_up")
    call("ntp_tick")
    sent = [parse_frame(f) for f in caps()]
    q = [s for s in sent if s.get("proto") == 17 and s.get("dport") == 123]
    check("NTP query UDP/123 para servidor DHCP",
          len(q) == 1 and q[0]["dst_ip"] == GW_IP)
    ntp_req = q[0]["data"]
    check("NTP query LI/VN/modo cliente", ntp_req[0] == 0x23)
    originate = ntp_req[40:48]
    local_port = q[0]["sport"]

    def ntp_response(server_ip, unix, stratum=1, orig=None):
        ntp_sec = unix + 2208988800
        payload = bytearray(48)
        payload[0] = 0x24  # LI0 VN4 modo 4
        payload[1] = stratum
        payload[24:32] = orig if orig is not None else originate
        struct.pack_into(">I", payload, 40, ntp_sec)
        return udp_pkt(server_ip, 123, local_port, bytes(payload))

    # resposta invalida: stratum 0 e originate errado
    summer = calendar.timegm((2027, 7, 15, 12, 0, 0))
    inject(ntp_response(GW_IP, summer, stratum=0), "ntp_input")
    inject(ntp_response(GW_IP, summer, orig=b"\0" * 8), "ntp_input")
    check("NTP invalido ignorado", rd32("ntp_synced") == 0)
    inject(ntp_response(GW_IP, summer), "ntp_input")
    check("NTP sincronizado (verao)", rd32("ntp_synced") == 1)
    check("hora local Lisboa verao = 13:00",
          (rd32("wall_year"), rd32("wall_month"), rd32("wall_day"),
           rd32("wall_hour"), rd32("wall_min")) == (2027, 7, 15, 13, 0))
    check("calendario base atualizado",
          (rd32("cal_base_year"), rd32("cal_base_month"),
           rd32("cal_base_day")) == (2027, 7, 15))
    # uptime falso = 3600 s; clock_offset = 13*3600 - 3600
    check("clock_offset = hora - uptime",
          rd64("clock_offset") == 13 * 3600 - 3600)
    check("settings_save chamado apos acerto", rd32("save_count") >= 1)
    check("mensagem NTP com data", "15/07/2027 13:00" in text())
    epoch_ms = call("wall_now_unix_ms")
    check("wall_now_unix_ms ~ epoch do servidor",
          abs(epoch_ms - summer * 1000) < 5000)

    # inverno UTC+0: forcar novo acerto
    wr32("ntp_synced", 0)
    wr64("ntp_next_try_ms", 0)
    clear_caps()
    call("ntp_tick")
    q = [parse_frame(f) for f in caps()
         if parse_frame(f).get("dport") == 123]
    originate = q[0]["data"][40:48]
    local_port = q[0]["sport"]
    winter = calendar.timegm((2027, 1, 15, 12, 0, 0))
    inject(ntp_response(GW_IP, winter), "ntp_input")
    check("hora local Lisboa inverno = 12:00",
          (rd32("wall_month"), rd32("wall_hour")) == (1, 12))

    # ---------- NTP via DNS pool.ntp.org ----------
    wr32("ntp_synced", 0)
    uc.mem_write(syms["ntp_dhcp_server"], b"\0\0\0\0")
    wr64("ntp_next_try_ms", 0)
    clear_caps()
    call("ntp_tick")
    sent = [parse_frame(f) for f in caps()]
    dns_q = [s for s in sent if s.get("dport") == 53]
    check("sem DHCP NTP: consulta DNS pool.ntp.org",
          len(dns_q) == 1 and b"pool" in dns_q[0]["data"]
          and b"ntp" in dns_q[0]["data"])
    # construir resposta DNS A -> 203.0.113.10
    query = dns_q[0]["data"]
    dns_id = query[:2]
    qname_end = query.index(b"\0", 12) + 1
    question = query[12:qname_end + 4]
    answer = (b"\xc0\x0c" + struct.pack(">HHIH", 1, 1, 300, 4)
              + bytes([203, 0, 113, 10]))
    dns_resp = (dns_id + struct.pack(">HHHHH", 0x8180, 1, 1, 0, 0)
                + question + answer)
    inject(udp_pkt(GW_IP, 53, dns_q[0]["sport"], dns_resp), "dns_input")
    clear_caps()
    call("ntp_tick")
    sent = [parse_frame(f) for f in caps()]
    q = [s for s in sent if s.get("dport") == 123]
    check("NTP query para IP resolvido",
          len(q) == 1 and q[0]["dst_ip"] == bytes([203, 0, 113, 10]))
    originate = q[0]["data"][40:48]
    local_port = q[0]["sport"]
    inject(ntp_response(bytes([203, 0, 113, 10]), summer), "ntp_input")
    check("NTP sincronizado via pool", rd32("ntp_synced") == 1)

    # ---------- NTP timeout: mantem hora, agenda retry ----------
    wr32("ntp_synced", 0)
    uc.mem_write(syms["ntp_dhcp_server"], GW_IP)
    wr64("ntp_next_try_ms", 0)
    call("ntp_tick")  # envia query
    for _ in range(6):
        wr64("fake_ms", rd64("fake_ms") + 3000)
        call("ntp_tick")
    check("NTP timeout: estado idle + erro + retry agendado",
          rd32("ntp_state") == 0 and rd32("ntp_last_error") == 2
          and rd64("ntp_next_try_ms") > rd64("fake_ms"))
    check("NTP timeout nao mexe na data guardada",
          rd32("cal_base_year") == 2027)

    # ---------- TCP listen + 2 clientes + eco ----------
    check("tcp_listen 7778", call("tcp_listen", 7778) == 0)
    c1 = bytes([192, 168, 1, 60])
    c2 = bytes([192, 168, 1, 61])
    clear_caps()
    inject(tcp_pkt(c1, 5000, 7778, 1000, 0, 0x02), "tcp_input")
    sent = [parse_frame(f) for f in caps()]
    synack = [s for s in sent if s.get("flags") == 0x12]
    check("SYN cliente1 -> SYN-ACK", len(synack) == 1
          and synack[0]["ack"] == 1001 and synack[0]["csum_ok"])
    iss1 = synack[0]["seq"]
    inject(tcp_pkt(c1, 5000, 7778, 1001, iss1 + 1, 0x10), "tcp_input")
    h1 = call("tcp_accept")
    check("accept cliente1", h1 >= 0
          and call("tcp_conn_state", h1) == 2)
    clear_caps()
    inject(tcp_pkt(c2, 5001, 7778, 2000, 0, 0x02), "tcp_input")
    sent = [parse_frame(f) for f in caps()]
    synack2 = [s for s in sent if s.get("flags") == 0x12]
    iss2 = synack2[0]["seq"]
    inject(tcp_pkt(c2, 5001, 7778, 2001, iss2 + 1, 0x10), "tcp_input")
    h2 = call("tcp_accept")
    check("accept cliente2 em simultaneo", h2 >= 0 and h2 != h1)
    # dados dos dois, eco nos dois
    inject(tcp_pkt(c1, 5000, 7778, 1001, iss1 + 1, 0x18, b"ola1"),
           "tcp_input")
    inject(tcp_pkt(c2, 5001, 7778, 2001, iss2 + 1, 0x18, b"ola2"),
           "tcp_input")
    clear_caps()
    call("tcp_echo_poll")
    sent = [parse_frame(f) for f in caps()]
    echoes = sorted(s["data"] for s in sent if s.get("data"))
    check("eco para os 2 clientes", echoes == [b"ola1", b"ola2"])
    check("eco com checksum valido",
          all(s["csum_ok"] for s in sent if s.get("proto") == 6))
    # FIN do cliente1 -> EOF e fecho pelo eco
    inject(tcp_pkt(c1, 5000, 7778, 1005, iss1 + 5, 0x11), "tcp_input")
    check("EOF cliente1", call("tcp_conn_eof", h1) == 1)
    clear_caps()
    call("tcp_echo_poll")
    sent = [parse_frame(f) for f in caps()]
    check("servidor fecha com FIN apos EOF",
          any(s.get("flags", 0) & 0x01 for s in sent))
    check("cliente2 continua ligado", call("tcp_conn_state", h2) == 2)
    # SYN para porta fechada -> RST+ACK
    clear_caps()
    inject(tcp_pkt(c1, 5002, 9999, 3000, 0, 0x02), "tcp_input")
    sent = [parse_frame(f) for f in caps()]
    check("SYN porta fechada -> RST+ACK",
          any(s.get("flags") == 0x14 and s["ack"] == 3001 for s in sent))
    call("tcp_unlisten")
    call("tcp_conn_abort", h1)
    call("tcp_conn_abort", h2)

    # ---------- TCP cliente: 2 ligacoes de saida ----------
    clear_caps()
    uc.mem_write(syms["io_buf"], GW_IP)
    ha = call("tcp_conn_connect", syms["io_buf"], 80)
    uc.mem_write(syms["io_buf"], c1)
    hb = call("tcp_conn_connect", syms["io_buf"], 81)
    sent = [parse_frame(f) for f in caps()]
    syns = [s for s in sent if s.get("flags") == 0x02]
    check("2 SYN de saida em simultaneo", ha >= 0 and hb >= 0
          and ha != hb and len(syns) == 2)
    by_port = {s["dport"]: s for s in syns}
    inject(tcp_pkt(GW_IP, 80, by_port[80]["sport"], 5000,
                   by_port[80]["seq"] + 1, 0x12), "tcp_input")
    inject(tcp_pkt(c1, 81, by_port[81]["sport"], 6000,
                   by_port[81]["seq"] + 1, 0x12), "tcp_input")
    check("2 clientes estabelecidos",
          call("tcp_conn_state", ha) == 2
          and call("tcp_conn_state", hb) == 2)
    uc.mem_write(syms["io_buf"], b"ping-a")
    check("send cliente A", call("tcp_conn_send", ha,
                                 syms["io_buf"], 6) == 6)
    inject(tcp_pkt(GW_IP, 80, by_port[80]["sport"], 5001,
                   by_port[80]["seq"] + 7, 0x18, b"pong-a"), "tcp_input")
    n = call("tcp_conn_recv", ha, syms["io_buf"] + 100, 64)
    got = bytes(uc.mem_read(syms["io_buf"] + 100, n))
    check("recv cliente A", got == b"pong-a")
    call("tcp_conn_close", ha)
    call("tcp_conn_close", hb)

    bad = [n for n, ok in checks if not ok]
    print("\n%d/%d verificacoes OK" % (len(checks) - len(bad), len(checks)))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
