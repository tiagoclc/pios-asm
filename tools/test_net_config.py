#!/usr/bin/env python3
"""Teste host IP estatico vs DHCP (v0.8), via Unicorn.

Extrai de net.S utilitarios + seccao 1b (config/ARP/DNS/NTP/
TCP) + parser DHCP e corre o assembly real:
- net_config_apply estatico invalido recusado sem mudar nada
  (gateway fora da rede, mascara nao contigua, broadcast).
- estatico valido: net_ready, DHCP parado, gratuitous ARP
  com o IP manual, rota externa via gateway manual (ARP do
  gateway, frame com IP origem manual), rota interna direta.
- DNS manual: primario nao responde, secundario responde
  na 2a tentativa.
- ACK DHCP tardio ignorado em modo estatico.
- voltar a DHCP: IP limpo, DISCOVER, OFFER/ACK aplicam
  IP/mascara/gateway/DNS primario+secundario do servidor.
- reaplicar estatico depois do DHCP.

Prova a logica, NAO o hardware LAN9514. Wi-Fi sem driver
continua fora disto (so Ethernet).
Requer: clang, ld.lld, nm, unicorn.
Uso: python3 tools/test_net_config.py
Desenvolvido por tiagoclc.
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
MY_MAC = bytes([0x02, 0x50, 0x69, 0x4F, 0x53, 0x01])
PEER_MAC = bytes([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF])
STATIC = dict(ip=bytes([10, 0, 0, 50]), mask=bytes([255, 255, 255, 0]),
              gw=bytes([10, 0, 0, 1]), dns=bytes([10, 0, 0, 53]),
              dns2=bytes([10, 0, 0, 54]))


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
    dhcp = extract(net, "\nnet_dhcp_parse:\n",
                   "// ------------------------------------------------------------\n"
                   "// net_poll:")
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
net_send_frame:                 // captura (hook Python le)
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    ldr     x0, =cap_count
    ldr     w1, [x0]
    and     w2, w1, #15
    ldr     x3, =cap_lens
    str     w20, [x3, x2, lsl #2]
    ldr     x3, =cap_buf
    lsl     w2, w2, #11
    add     x3, x3, x2
    mov     w2, #0
1:  cmp     w2, w20
    b.ge    2f
    ldrb    w4, [x19, x2]
    strb    w4, [x3, x2]
    add     w2, w2, #1
    b       1b
2:  add     w1, w1, #1
    ldr     x0, =cap_count
    str     w1, [x0]
    mov     w0, #0
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
net_send_gratuitous_arp:        // captura simplificada
    stp     x19, x30, [sp, #-16]!
    ldr     x0, =gratuitous_count
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    ldr     x0, =net_ip
    ldr     w0, [x0]
    ldr     x1, =gratuitous_ip
    str     w0, [x1]
    ldp     x19, x30, [sp], #16
    ret
net_poll:                       // avanca tempo + injeta DNS
    stp     x19, x30, [sp, #-16]!
    ldr     x0, =fake_ms
    ldr     x1, [x0]
    add     x1, x1, #50
    str     x1, [x0]
    ldr     x0, =inject_len
    ldr     w2, [x0]
    cbz     w2, 9f
    str     wzr, [x0]
    ldr     x0, =inject_buf
    mov     w1, #20
    sub     w2, w2, #14
    bl      dns_input
9:  mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret
dhcp_parse_wrap:                // x0=frame w1=IP total
    stp     x19, x21, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w21, #20
    str     w1, [sp, #40]
    bl      net_dhcp_parse
    ldr     x30, [sp, #16]
    ldp     x19, x21, [sp], #48
    ret
print_string:
    ret
putc:
    ret
print_dec:
    ret
uart_try_getc:
    mov     w0, #-1
    ret
{utils}
{print_ip}
{be}
{tcp}
{dhcp}
.section .rodata,"a",@progbits
msg_net_dhcp_ok:.asciz "DHCP "
msg_net_dhcp_gw:.asciz " gw "
.section .data,"aw",@progbits
.align 3
fake_ms:    .quad 100000
net_dev_addr:.word 2
net_mac:    .byte 0x02,0x50,0x69,0x4F,0x53,0x01
net_dhcp_xid:.word 0x11223344
.section .bss,"aw",@nobits
.align 3
cap_count:  .word 0
cap_lens:   .space 64
cap_buf:    .space 32768
inject_len: .word 0
inject_buf: .space 2048
gratuitous_count:.word 0
gratuitous_ip:.space 4
net_ready:  .word 0

net_ip:     .space 4
net_mask:   .space 4
net_gw:     .space 4
net_dns:    .space 4
net_dhcp_state:.word 0
net_dhcp_retries:.word 0
net_dhcp_lease:.word 0
net_dhcp_deadline:.quad 0
net_dhcp_offered:.space 4
net_dhcp_server:.space 4
net_dhcp_mask:.space 4
net_dhcp_gw:.space 4
net_dhcp_dns:.space 4
net_dhcp_dns2:.space 4
net_dhcp_ntp:.space 4
net_frame_buf:.space 1600
line_buffer:.space 256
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


def dhcp_frame(msg_type, yiaddr, server, mask, gw, dns_list):
    bootp = bytearray(240)
    bootp[0] = 2
    struct.pack_into("<I", bootp, 4, 0x11223344)
    bootp[16:20] = yiaddr
    bootp[236:240] = bytes([0x63, 0x82, 0x53, 0x63])
    opts = bytes([53, 1, msg_type, 54, 4]) + server
    opts += bytes([1, 4]) + mask + bytes([3, 4]) + gw
    dns = b"".join(dns_list)
    opts += bytes([6, len(dns)]) + dns + bytes([255])
    payload = bytes(bootp) + opts
    udp = struct.pack(">HHHH", 67, 68, 8 + len(payload), 0) + payload
    total = 20 + len(udp)
    hdr = struct.pack(">BBHHHBBH", 0x45, 0, total, 1, 0x4000, 64,
                      17, 0) + server + b"\xff\xff\xff\xff"
    hdr = hdr[:10] + struct.pack(">H", csum(hdr)) + hdr[12:]
    return b"\xff" * 6 + PEER_MAC + b"\x08\x00" + hdr + udp


def main():
    from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_ARM, UC_HOOK_CODE
    from unicorn.arm64_const import (UC_ARM64_REG_SP, UC_ARM64_REG_LR,
                                     UC_ARM64_REG_X0, UC_ARM64_REG_X1,
                                     UC_ARM64_REG_X2, UC_ARM64_REG_W1)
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

    def call(name, x0=0, x1=0, x2=0, x3=0):
        from unicorn.arm64_const import UC_ARM64_REG_X3
        uc.reg_write(UC_ARM64_REG_X0, x0)
        uc.reg_write(UC_ARM64_REG_X1, x1)
        uc.reg_write(UC_ARM64_REG_X2, x2)
        uc.reg_write(UC_ARM64_REG_X3, x3)
        uc.reg_write(UC_ARM64_REG_LR, SENTINEL)
        uc.emu_start(syms[name], SENTINEL, count=8000000)
        return uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF

    def rd32(name):
        return struct.unpack("<I", uc.mem_read(syms[name], 4))[0]

    def rdip(name):
        return bytes(uc.mem_read(syms[name], 4))

    def caps():
        out = []
        for i in range(rd32("cap_count")):
            ln = struct.unpack("<I", uc.mem_read(
                syms["cap_lens"] + (i & 15) * 4, 4))[0]
            out.append(bytes(uc.mem_read(
                syms["cap_buf"] + (i & 15) * 2048, ln)))
        return out

    def apply(dhcp, ip=b"\0" * 4, mask=b"\0" * 4, gw=b"\0" * 4,
              dns=b"\0" * 4, dns2=b"\0" * 4):
        uc.mem_write(syms["io_buf"],
                     struct.pack("<I", dhcp) + ip + mask + gw + dns + dns2)
        return call("net_config_apply", syms["io_buf"])

    # responder DNS: so o secundario responde
    dns_queries = []

    def on_send(uc_, address, size, user):
        frame_ptr = uc_.reg_read(UC_ARM64_REG_X0)
        ln = uc_.reg_read(UC_ARM64_REG_W1)
        f = bytes(uc_.mem_read(frame_ptr, ln))
        if len(f) < 42 or f[12:14] != b"\x08\x00" or f[23] != 17:
            return
        dst = f[30:34]
        sport, dport = struct.unpack(">HH", f[34:38])
        if dport != 53:
            return
        dns_queries.append(dst)
        if dst != STATIC["dns2"]:
            return                      # primario morto
        query = f[42:]
        qend = query.index(b"\0", 12) + 1
        question = query[12:qend + 4]
        answer = (b"\xc0\x0c" + struct.pack(">HHIH", 1, 1, 300, 4)
                  + bytes([203, 0, 113, 7]))
        resp = (query[:2] + struct.pack(">HHHHH", 0x8180, 1, 1, 0, 0)
                + question + answer)
        udp = struct.pack(">HHHH", 53, sport, 8 + len(resp), 0) + resp
        total = 20 + len(udp)
        hdr = struct.pack(">BBHHHBBH", 0x45, 0, total, 1, 0x4000, 64,
                          17, 0) + dst + STATIC["ip"]
        hdr = hdr[:10] + struct.pack(">H", csum(hdr)) + hdr[12:]
        frame = MY_MAC + PEER_MAC + b"\x08\x00" + hdr + udp
        uc_.mem_write(syms["inject_buf"], frame)
        uc_.mem_write(syms["inject_len"], struct.pack("<I", len(frame)))

    uc.hook_add(UC_HOOK_CODE, on_send,
                begin=syms["net_send_frame"], end=syms["net_send_frame"])

    # ---- invalidos ----
    check("gateway fora da rede recusado",
          apply(0, STATIC["ip"], STATIC["mask"], bytes([192, 168, 1, 1]),
                STATIC["dns"]) == 1 and rd32("net_ready") == 0)
    check("mascara nao contigua recusada",
          apply(0, STATIC["ip"], bytes([255, 255, 0, 255]),
                STATIC["gw"], STATIC["dns"]) == 1)
    check("IP broadcast recusado",
          apply(0, bytes([10, 0, 0, 255]), STATIC["mask"],
                STATIC["gw"], STATIC["dns"]) == 1)

    # ---- estatico valido ----
    uc.mem_write(syms["net_dhcp_state"], struct.pack("<I", 2))
    check("estatico aplicado",
          apply(0, STATIC["ip"], STATIC["mask"], STATIC["gw"],
                STATIC["dns"], STATIC["dns2"]) == 0)
    check("ready + DHCP parado + valores em uso",
          rd32("net_ready") == 1 and rd32("net_dhcp_state") == 0
          and rdip("net_ip") == STATIC["ip"]
          and rdip("net_gw") == STATIC["gw"]
          and rdip("net_dns") == STATIC["dns"]
          and rdip("net_dns2") == STATIC["dns2"])
    check("gratuitous ARP com IP manual",
          rd32("gratuitous_count") >= 1
          and rdip("gratuitous_ip") == STATIC["ip"])

    # rotas/ARP
    uc.mem_write(syms["io_buf"], bytes([8, 8, 8, 8]))
    hop = call("net_next_hop", syms["io_buf"])
    check("rota externa via gateway manual",
          bytes(uc.mem_read(hop, 4)) == STATIC["gw"])
    uc.mem_write(syms["io_buf"], bytes([10, 0, 0, 9]))
    hop = call("net_next_hop", syms["io_buf"])
    check("rota interna direta",
          bytes(uc.mem_read(hop, 4)) == bytes([10, 0, 0, 9]))
    uc.mem_write(syms["cap_count"], struct.pack("<I", 0))
    uc.mem_write(syms["io_buf"], bytes([8, 8, 8, 8]) + b"ping")
    rc = call("net_send_ipv4", syms["io_buf"], 1,
              syms["io_buf"] + 4, 4)
    sent = caps()
    arp = [f for f in sent if f[12:14] == b"\x08\x06"]
    check("sem MAC: ARP do gateway, sender=IP manual",
          rc == 1 and len(arp) == 1 and arp[0][38:42] == STATIC["gw"]
          and arp[0][28:32] == STATIC["ip"])
    for ip in [STATIC["gw"], STATIC["dns"], STATIC["dns2"]]:
        uc.mem_write(syms["io_buf"], ip + PEER_MAC)
        call("arp_learn", syms["io_buf"], syms["io_buf"] + 4)
    uc.mem_write(syms["cap_count"], struct.pack("<I", 0))
    uc.mem_write(syms["io_buf"], bytes([8, 8, 8, 8]) + b"ping")
    rc = call("net_send_ipv4", syms["io_buf"], 1,
              syms["io_buf"] + 4, 4)
    sent = caps()
    check("frame externo: MAC do gateway, IP origem manual",
          rc == 0 and len(sent) == 1 and sent[0][:6] == PEER_MAC
          and sent[0][26:30] == STATIC["ip"]
          and sent[0][30:34] == bytes([8, 8, 8, 8]))

    # DNS manual com fallback p/ secundario
    uc.mem_write(syms["io_buf"], b"exemplo.pt\0")
    rc = call("net_resolve", syms["io_buf"], syms["io_buf"] + 100)
    check("DNS primario morto -> secundario responde",
          rc == 0
          and bytes(uc.mem_read(syms["io_buf"] + 100, 4))
          == bytes([203, 0, 113, 7])
          and dns_queries[0] == STATIC["dns"]
          and STATIC["dns2"] in dns_queries)

    # ACK DHCP tardio ignorado
    frame = dhcp_frame(5, bytes([192, 168, 1, 99]),
                       bytes([192, 168, 1, 1]),
                       bytes([255, 255, 255, 0]),
                       bytes([192, 168, 1, 1]),
                       [bytes([192, 168, 1, 1])])
    uc.mem_write(syms["net_dhcp_state"], struct.pack("<I", 2))
    uc.mem_write(syms["io_buf"], frame)
    call("dhcp_parse_wrap", syms["io_buf"], len(frame) - 14)
    check("ACK DHCP ignorado em estatico",
          rdip("net_ip") == STATIC["ip"])

    # ---- voltar a DHCP ----
    check("voltar a DHCP limpa IP e recomeca",
          apply(1) == 0 and rd32("net_ready") == 0
          and rdip("net_ip") == b"\0" * 4
          and rd32("net_dhcp_state") == 1)
    offer = dhcp_frame(2, bytes([192, 168, 1, 99]),
                       bytes([192, 168, 1, 1]),
                       bytes([255, 255, 255, 0]),
                       bytes([192, 168, 1, 1]),
                       [bytes([192, 168, 1, 53]),
                        bytes([192, 168, 1, 54])])
    uc.mem_write(syms["io_buf"], offer)
    call("dhcp_parse_wrap", syms["io_buf"], len(offer) - 14)
    check("OFFER -> request", rd32("net_dhcp_state") == 2)
    ack = dhcp_frame(5, bytes([192, 168, 1, 99]),
                     bytes([192, 168, 1, 1]),
                     bytes([255, 255, 255, 0]),
                     bytes([192, 168, 1, 1]),
                     [bytes([192, 168, 1, 53]),
                      bytes([192, 168, 1, 54])])
    uc.mem_write(syms["io_buf"], ack)
    call("dhcp_parse_wrap", syms["io_buf"], len(ack) - 14)
    check("ACK aplica IP/gw/DNS1+DNS2 do DHCP",
          rd32("net_ready") == 1
          and rdip("net_ip") == bytes([192, 168, 1, 99])
          and rdip("net_gw") == bytes([192, 168, 1, 1])
          and rdip("net_dns") == bytes([192, 168, 1, 53])
          and rdip("net_dns2") == bytes([192, 168, 1, 54]))

    # reaplicar estatico
    check("reaplicar estatico apos DHCP",
          apply(0, STATIC["ip"], STATIC["mask"], STATIC["gw"],
                STATIC["dns"], STATIC["dns2"]) == 0
          and rdip("net_ip") == STATIC["ip"]
          and call("net_config_is_static") == 1)
    call("net_config_get", syms["io_buf"])
    got = bytes(uc.mem_read(syms["io_buf"], 24))
    check("net_config_get devolve o desejado",
          struct.unpack("<I", got[:4])[0] == 0
          and got[4:8] == STATIC["ip"] and got[20:24] == STATIC["dns2"])

    bad = [n for n, ok in checks if not ok]
    print("\n%d/%d verificacoes OK" % (len(checks) - len(bad), len(checks)))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
