#!/usr/bin/env python3
"""Teste host do DNS em assembly (v0.7), via emulacao (Unicorn).

Extrai de net.S os utilitarios + a seccao TCP/DNS (1b), monta
com clang/ld.lld, corre o codigo AArch64 real e simula o
servidor DNS com frames Ethernet/IP/UDP forjados em Python:
consulta emitida (qname/RD/checksums), resposta A com
compressao, cadeia CNAME, cache com TTL, NXDOMAIN, resposta
truncada (TC), sem registo A, ID errado ignorado, timeout com
3 tentativas, IP literal, nomes invalidos, reserva 8.8.8.8
sem DNS do DHCP e o comando `tcp <nome> <porta>` completo
(resolucao + SYN para o IP resolvido).

Isto prova a logica DNS/TCP, NAO o hardware: USB/LAN9514 e
rede real continuam por testar no Pi.

Requer: clang, ld.lld, nm, python3-unicorn (pip install unicorn)
Uso: python3 tools/test_dns.py
"""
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
DNS_IP = bytes([192, 168, 1, 1])
MY_MAC = bytes([0x02, 0x50, 0x69, 0x4F, 0x53, 0x01])
SRV_MAC = bytes([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF])


def extract(path, start_marker, end_marker):
    s = open(path).read()
    a = s.index(start_marker)
    b = s.index(end_marker, a)
    return s[a:b]


def build_harness(tmp):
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
// stubs do ambiente
net_now_ms:
    ldr     x0, =fake_ms
    ldr     x0, [x0]
    ret
delay_ms:                       // avanca o tempo falso
    ldr     x1, =fake_ms
    ldr     x2, [x1]
    add     x2, x2, x0
    str     x2, [x1]
    ret
net_send_frame:                 // x0=frame w1=len (hook em Python le)
    mov     w0, #0
    ret
net_poll:                       // avanca 50ms e injeta resposta forcada
    stp     x19, x30, [sp, #-16]!
    ldr     x0, =fake_ms
    ldr     x1, [x0]
    add     x1, x1, #50
    str     x1, [x0]
    ldr     x0, =inject_idx
    ldr     w1, [x0]
    ldr     x2, =inject_count
    ldr     w2, [x2]
    cmp     w1, w2
    b.ge    9f
    add     w3, w1, #1
    str     w3, [x0]
    and     w3, w1, #7
    lsl     w3, w3, #9          // slot de 512 bytes
    ldr     x0, =inject_buf
    add     x0, x0, x3
    ldr     x2, =inject_lens
    and     w3, w1, #7
    ldr     w2, [x2, x3, lsl #2]
    sub     w2, w2, #14         // IP total length
    mov     w1, #20             // IHL
    bl      dns_input
    mov     w0, #1
    b       8f
9:  mov     w0, #0
8:  ldp     x19, x30, [sp], #16
    ret
print_string:                   // captura texto p/ assercoes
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
print_dec:                      // decimal sem sinal p/ text_buf
    stp     x19, x30, [sp, #-32]!
    mov     w19, w0
    add     x1, sp, #31
    strb    wzr, [x1]
    cbnz    w19, 1f
    sub     x1, x1, #1
    mov     w2, #'0'
    strb    w2, [x1]
    b       3f
1:  cbz     w19, 3f
    mov     w2, #10
    udiv    w3, w19, w2
    msub    w4, w3, w2, w19
    add     w4, w4, #'0'
    sub     x1, x1, #1
    strb    w4, [x1]
    mov     w19, w3
    b       1b
3:  mov     x0, x1
    bl      print_string
    ldp     x19, x30, [sp], #32
    ret
uart_try_getc:
    ldr     x0, =script_uart
    ldr     w0, [x0]
    ret
{utils}
{print_ip}
{be}
{tcp}
.section .data,"aw",@progbits
.align 3
fake_ms:    .quad 100000
net_ready:  .word 1
net_mac:    .byte 0x02,0x50,0x69,0x4F,0x53,0x01
net_ip:     .byte 192,168,1,50
net_mask:   .byte 255,255,255,0
net_gw:     .byte 192,168,1,1
net_dns:    .byte 192,168,1,1
script_uart: .word -1
.section .bss,"aw",@nobits
.align 3
inject_idx:   .word 0
inject_count: .word 0
inject_lens:  .space 32
inject_buf:   .space 4096
text_len:     .word 0
text_buf:     .space 8192
line_buffer:  .space 256
net_frame_buf: .space 1600
io_buf:       .space 4096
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


def encode_name(name):
    out = b""
    for label in name.rstrip(".").split("."):
        out += bytes([len(label)]) + label.encode()
    return out + b"\0"


def wrap_udp(src_ip, dst_ip, sport, dport, payload):
    udp = struct.pack(">HHHH", sport, dport, 8 + len(payload), 0) + payload
    pseudo = src_ip + dst_ip + struct.pack(">BBH", 0, 17, len(udp))
    udp = udp[:6] + struct.pack(">H", csum(pseudo + udp)) + udp[8:]
    ip = struct.pack(">BBHHHBBH", 0x45, 0, 20 + len(udp), 1, 0x4000,
                     64, 17, 0) + src_ip + dst_ip
    ip = ip[:10] + struct.pack(">H", csum(ip)) + ip[12:]
    return MY_MAC + SRV_MAC + b"\x08\x00" + ip + udp


def dns_response(query, answers, rcode=0, tc=False, id_delta=0,
                 src_ip=DNS_IP):
    """answers: lista de (nome_ou_None_p/_ponteiro, tipo, ttl, rdata)."""
    qdns = query[42:]
    qid, flags = struct.unpack(">HH", qdns[:4])
    # pergunta: qname + qtype/qclass
    i = 12
    while qdns[i] != 0:
        i += qdns[i] + 1
    question = qdns[12:i + 5]
    sport = struct.unpack(">H", query[34:36])[0]
    rflags = 0x8180 | rcode | (0x0200 if tc else 0)
    msg = struct.pack(">HHHHHH", (qid + id_delta) & 0xFFFF, rflags,
                      1, len(answers), 0, 0) + question
    for name, rtype, ttl, rdata in answers:
        owner = b"\xc0\x0c" if name is None else encode_name(name)
        msg += owner + struct.pack(">HHIH", rtype, 1, ttl,
                                   len(rdata)) + rdata
    return wrap_udp(src_ip, MY_IP, 53, sport, msg)


def parse_query(fr):
    assert fr[12:14] == b"\x08\x00", "ethertype"
    assert csum(fr[14:34]) == 0, "checksum IP da consulta invalido"
    assert fr[23] == 17, "nao e UDP"
    udp = fr[34:]
    ulen = struct.unpack(">H", udp[4:6])[0]
    udp = udp[:ulen]
    pseudo = fr[26:30] + fr[30:34] + struct.pack(">BBH", 0, 17, ulen)
    assert csum(pseudo + udp) == 0, "checksum UDP da consulta invalido"
    sport, dport = struct.unpack(">HH", udp[:4])
    dns = udp[8:]
    qid, flags, qd = struct.unpack(">HHH", dns[:6])
    labels, i = [], 12
    while dns[i] != 0:
        labels.append(dns[i + 1:i + 1 + dns[i]].decode())
        i += dns[i] + 1
    qtype, qclass = struct.unpack(">HH", dns[i + 1:i + 5])
    return dict(dst=fr[30:34], sport=sport, dport=dport, id=qid,
                flags=flags, qd=qd, name=".".join(labels),
                qtype=qtype, qclass=qclass)


def main():
    try:
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN, UC_HOOK_CODE
        from unicorn.arm64_const import (UC_ARM64_REG_X0, UC_ARM64_REG_X1,
                                         UC_ARM64_REG_X2, UC_ARM64_REG_X3,
                                         UC_ARM64_REG_SP, UC_ARM64_REG_LR)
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
    state = {"captured": [], "responder": None, "queued": 0}

    def on_send(uc_, address, size, _):
        ptr = uc_.reg_read(UC_ARM64_REG_X0)
        ln = uc_.reg_read(UC_ARM64_REG_X1) & 0xFFFFFFFF
        fr = bytes(uc_.mem_read(ptr, ln))
        state["captured"].append(fr)
        # responder so a consultas DNS (UDP -> 53)
        if (state["responder"] and len(fr) > 42 and fr[12:14] == b"\x08\x00"
                and fr[23] == 17
                and struct.unpack(">H", fr[36:38])[0] == 53):
            for resp in state["responder"](fr) or []:
                slot = state["queued"] % 8
                uc_.mem_write(syms["inject_buf"] + slot * 512, resp)
                uc_.mem_write(syms["inject_lens"] + slot * 4,
                              struct.pack("<I", len(resp)))
                state["queued"] += 1
                uc_.mem_write(syms["inject_count"],
                              struct.pack("<I", state["queued"]))

    uc.hook_add(UC_HOOK_CODE, on_send, begin=syms["net_send_frame"],
                end=syms["net_send_frame"])

    def call(name, *args):
        for r, a in zip(regs, args):
            uc.reg_write(r, a & 0xFFFFFFFFFFFFFFFF)
        uc.reg_write(UC_ARM64_REG_SP, BASE + RAM - 0x1000)
        uc.reg_write(UC_ARM64_REG_LR, SENTINEL)
        uc.emu_start(syms[name], SENTINEL, count=5000000)
        return uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF

    def rd32(name):
        return struct.unpack("<I", uc.mem_read(syms[name], 4))[0]

    def wr32(name, v):
        uc.mem_write(syms[name], struct.pack("<I", v & 0xFFFFFFFF))

    def text():
        n = rd32("text_len")
        return bytes(uc.mem_read(syms["text_buf"], n)).decode(
            "ascii", "replace")

    def reset(responder=None):
        call("dns_cache_clear")
        wr32("dns_pending", 0)
        wr32("tcp_state", 0)
        wr32("text_len", 0)
        wr32("inject_idx", 0)
        wr32("inject_count", 0)
        state["captured"] = []
        state["queued"] = 0
        state["responder"] = responder

    io = syms["io_buf"]

    def resolve(name):
        uc.mem_write(io, name.encode() + b"\0")
        uc.mem_write(io + 512, b"\0" * 4)
        code = call("net_resolve", io, io + 512)
        return code, bytes(uc.mem_read(io + 512, 4))

    def queries():
        return [f for f in state["captured"]
                if len(f) > 42 and f[23] == 17
                and struct.unpack(">H", f[36:38])[0] == 53]

    # ARP do gateway/servidor DNS conhecido (senao sai ARP, nao DNS)
    uc.mem_write(io, DNS_IP)
    uc.mem_write(io + 16, SRV_MAC)
    call("arp_learn", io, io + 16)

    # 1) A simples com ponteiro de compressao no dono
    reset(lambda q: [dns_response(
        q, [(None, 1, 300, bytes([203, 0, 113, 7]))])])
    code, ip = resolve("exemplo.com")
    assert code == 0 and ip == bytes([203, 0, 113, 7]), (code, ip)
    qs = queries()
    assert len(qs) == 1
    q = parse_query(qs[0])
    assert q["dst"] == DNS_IP and q["dport"] == 53 and q["qd"] == 1
    assert q["flags"] & 0x0100, "RD nao pedido"
    assert q["name"] == "exemplo.com" and q["qtype"] == 1 \
        and q["qclass"] == 1, q
    print("consulta + resposta A (compressao) OK:", q)

    # 2) cache: outra caixa nao consulta; apos TTL consulta outra vez
    state["captured"] = []
    code, ip = resolve("EXEMPLO.com")
    assert code == 0 and ip == bytes([203, 0, 113, 7])
    assert queries() == [], "cache nao foi usada"
    fake = struct.unpack("<Q", uc.mem_read(syms["fake_ms"], 8))[0]
    uc.mem_write(syms["fake_ms"], struct.pack("<Q", fake + 301000))
    code, ip = resolve("exemplo.com")
    assert code == 0 and len(queries()) == 1, "TTL nao expirou"
    print("cache com TTL (hit sem caixa, expira) OK")

    # 3) cadeia CNAME -> A
    reset(lambda q: [dns_response(q, [
        (None, 5, 60, encode_name("exemplo.com")),
        ("exemplo.com", 1, 60, bytes([198, 51, 100, 9])),
    ])])
    code, ip = resolve("www.exemplo.com")
    assert code == 0 and ip == bytes([198, 51, 100, 9]), (code, ip)
    print("cadeia CNAME -> A OK")

    # 4) NXDOMAIN e outros RCODE: erro 4, sem repetir consulta
    reset(lambda q: [dns_response(q, [], rcode=3)])
    code, _ = resolve("naoexiste.example")
    assert code == 4 and rd32("dns_rcode") == 3, code
    assert len(queries()) == 1
    print("NXDOMAIN -> erro 4 com RCODE OK")

    # 5) timeout: 3 tentativas, erro 3
    reset(None)
    t0 = struct.unpack("<Q", uc.mem_read(syms["fake_ms"], 8))[0]
    code, _ = resolve("silencio.example")
    t1 = struct.unpack("<Q", uc.mem_read(syms["fake_ms"], 8))[0]
    assert code == 3 and len(queries()) == 3, (code, len(queries()))
    assert 5900 <= t1 - t0 <= 7000, t1 - t0
    print(f"timeout apos 3 tentativas OK ({t1 - t0} ms falsos)")

    # 6) ID errado ignorado; a resposta certa a seguir ganha
    reset(lambda q: [
        dns_response(q, [(None, 1, 60, bytes([10, 0, 0, 1]))],
                     id_delta=1),
        dns_response(q, [(None, 1, 60, bytes([203, 0, 113, 8]))]),
    ])
    code, ip = resolve("certo.example")
    assert code == 0 and ip == bytes([203, 0, 113, 8]), (code, ip)
    print("resposta com ID errado ignorada OK")

    # 7) TC (truncada) e sem registo A: erro 5
    reset(lambda q: [dns_response(q, [], tc=True)])
    assert resolve("grande.example")[0] == 5
    reset(lambda q: [dns_response(
        q, [(None, 16, 60, b"\x05hello")])])
    assert resolve("texto.example")[0] == 5
    print("TC e sem A -> erro 5 OK")

    # 8) IP literal e nomes invalidos nao tocam na rede
    reset(None)
    code, ip = resolve("203.0.113.99")
    assert code == 0 and ip == bytes([203, 0, 113, 99])
    for bad in ("", "-x.com", "x-.com", "a..b", ".exemplo.com",
                "999.1.1.1", "a" * 64 + ".com", "com espaco.com",
                "under_score.com"):
        assert resolve(bad)[0] == 1, bad
    assert queries() == []
    print("IP literal + nomes invalidos sem rede OK")

    # 9) ponto final aceite; sem rede da erro 2 (cache continua a dar)
    reset(lambda q: [dns_response(
        q, [(None, 1, 60, bytes([203, 0, 113, 10]))])])
    code, ip = resolve("exemplo.org.")
    assert code == 0 and ip == bytes([203, 0, 113, 10]), (code, ip)
    assert parse_query(queries()[0])["name"] == "exemplo.org"
    wr32("net_ready", 0)
    assert resolve("outro.example")[0] == 2
    assert resolve("exemplo.org")[0] == 0, "cache devia responder"
    wr32("net_ready", 1)
    print("ponto final OK; sem rede erro 2; cache responde OK")

    # 10) sem DNS do DHCP: reserva 8.8.8.8 documentada
    reset(lambda q: [dns_response(
        q, [(None, 1, 60, bytes([203, 0, 113, 11]))],
        src_ip=bytes([8, 8, 8, 8]))])
    uc.mem_write(syms["net_dns"], b"\0\0\0\0")
    code, ip = resolve("reserva.example")
    assert code == 0 and ip == bytes([203, 0, 113, 11]), (code, ip)
    assert parse_query(queries()[0])["dst"] == bytes([8, 8, 8, 8])
    uc.mem_write(syms["net_dns"], DNS_IP)
    print("reserva 8.8.8.8 sem DNS do DHCP OK")

    # 11) cmd_tcp com nome: resolve e manda SYN p/ o IP resolvido
    reset(lambda q: [dns_response(
        q, [(None, 1, 60, bytes([203, 0, 113, 7]))])])
    uc.mem_write(syms["line_buffer"], b"tcp exemplo.net 80 ola\0")
    call("cmd_tcp")
    syns = [f for f in state["captured"]
            if len(f) > 42 and f[23] == 6 and f[47] == 0x02]
    assert len(syns) == 1, state["captured"]
    assert syns[0][30:34] == bytes([203, 0, 113, 7])
    assert struct.unpack(">H", syns[0][36:38])[0] == 80
    assert syns[0][47] == 0x02, "nao e SYN"
    assert "DNS: resolvendo exemplo.net" in text(), text()
    assert "DNS: exemplo.net = 203.0.113.7" in text(), text()
    print("cmd_tcp <nome>: DNS + SYN p/ IP resolvido OK")

    # 12) cmd_tcp com IP literal: sem DNS (regressao)
    reset(None)
    uc.mem_write(io, bytes([192, 168, 1, 10]))
    uc.mem_write(io + 16, SRV_MAC)
    call("arp_learn", io, io + 16)
    uc.mem_write(syms["line_buffer"], b"tcp 192.168.1.10 7777 oi\0")
    call("cmd_tcp")
    syns = [f for f in state["captured"]
            if len(f) > 42 and f[23] == 6 and f[47] == 0x02]
    assert len(syns) == 1 and queries() == []
    assert "resolvendo" not in text(), text()
    print("cmd_tcp <IP literal> sem DNS OK")

    # 13) cmd_tcp com NXDOMAIN: mensagem clara, sem SYN
    reset(lambda q: [dns_response(q, [], rcode=3)])
    uc.mem_write(syms["line_buffer"], b"tcp naoexiste.example 80\0")
    call("cmd_tcp")
    syns = [f for f in state["captured"]
            if len(f) > 42 and f[23] == 6 and f[47] == 0x02]
    assert syns == []
    assert "servidor respondeu erro (RCODE 3" in text(), text()
    print("cmd_tcp NXDOMAIN: erro claro sem SYN OK")

    print("TODOS OS TESTES HOST DNS OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
