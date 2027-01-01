#!/usr/bin/env python3
"""Teste host Bluetooth (v0.8) via Unicorn, com HCI falso.

Extrai de net.S a seccao Bluetooth (HCI/patchram/scan/
pareamento/perfis) e corre o assembly AArch64 real contra
um controlador falso em Python que responde aos comandos
H4 capturados em bt_putc e injeta eventos em bt_getc:
- bt_power_on: reset/versao/BD_ADDR, patchram em falta nao
  bloqueia, SSP+autenticacao+classe+descobrivel ligados.
- scan: Inquiry Result c/ RSSI + Extended c/ nome no EIR,
  classe/tipo, nome remoto pedido depois.
- pareamento SSP (fone): IO Capability, confirmacao,
  Simple Pairing Complete, link key guardada, autenticacao
  e encriptacao; export/import de pareados (persistencia).
- pareamento PIN legado (telefone, PIN 1234).
- reconexao com Link Key Request respondido da tabela.
- pareamento de entrada (Connection Request aceite).
- desparear apaga chave local e no controlador.
- HID: L2CAP PSM 0x11/0x13 e relatorio recebido.
- A2DP: L2CAP PSM 0x19 + AVDTP Discover/GetCapabilities;
  devolve 3 = sinalizacao sem audio (falta codec SBC).
- bt_power_off: scan off + BT_ON=0.

Prova as sequencias HCI/L2CAP, NAO o radio: nada testado
em Pi real nem com fone/caixa/telefone fisicos.
Requer: clang, ld.lld, nm, unicorn.
Uso: python3 tools/test_bluetooth.py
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
FONE = bytes([0x11, 0x22, 0x33, 0x44, 0x55, 0x66])      # LE
FONE_CLASS = 0x240404                                    # audio
TEL = bytes([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF])
TEL_CLASS = 0x5A020C                                     # telefone
KEY = bytes([0x42] * 16)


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
    bt = extract(net, "// bt_hci_cmd: x0=pacote H4",
                 "bt_status_print:")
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
bt_putc:                        // hook Python le w0
    mov     w0, #0
    ret
bt_getc_deadline:               // x0=prazo -> byte da fila ou -1
    ldr     x1, =rx_head
    ldr     w2, [x1]
    ldr     x3, =rx_tail
    ldr     w4, [x3]
    cmp     w2, w4
    b.ge    1f
    ldr     x3, =rx_buf
    ldrb    w0, [x3, x2]
    add     w2, w2, #1
    str     w2, [x1]
    ret
1:  ldr     x1, =fake_ms        // fila vazia: saltar p/ prazo
    str     x0, [x1]
    mov     w0, #-1
    ret
bt_drain_rx:
    ret
bt_uart_init:
    ret
net_mbox_set_expander_gpio:     // w0=gpio w1=valor (captura)
    ldr     x2, =mbox_gpio
    str     w0, [x2]
    ldr     x2, =mbox_val
    str     w1, [x2]
    mov     w0, #0
    ret
fs_read_file:
    mov     w0, #-1             // sem .hcd no PiOSFS falso
    ret
uart_try_getc:
    mov     w0, #-1
    ret
net_print_mac:
    ret
bt_status_print:
    ret
bt_bonds_changed:               // gancho de persistencia
    ldr     x0, =bonds_changed_count
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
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
{utils}
{print_ip}
{bt}
.section .rodata,"a",@progbits
bt_cmd_reset:   .byte 0x01, 0x03, 0x0C, 0x00
bt_cmd_version: .byte 0x01, 0x01, 0x10, 0x00
bt_cmd_bdaddr:  .byte 0x01, 0x09, 0x10, 0x00
msg_bt_none:    .asciz "BT: sem resposta.\\n"
.section .data,"aw",@progbits
.align 3
fake_ms:    .quad 0
.section .bss,"aw",@nobits
.align 3
rx_head:    .word 0
rx_tail:    .word 0
rx_buf:     .space 65536
text_len:   .word 0
text_buf:   .space 8192
mbox_gpio:  .word 0
mbox_val:   .word 0
bonds_changed_count:.word 0
bt_present: .word 0
bt_power_ok:.word 0
bt_hci_ver: .word 0
bt_hci_rev: .word 0
bt_lmp_ver: .word 0
bt_lmp_subver:.word 0
bt_manufacturer:.word 0
bt_evt_len: .word 0
bt_bdaddr:  .space 8
bt_evt_buf: .space 260
io_buf:     .space 4096
line_buffer:.space 256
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


def evt(code, params):
    return bytes([0x04, code, len(params)]) + params


def cmd_complete(opcode, extra=b"", status=0):
    return evt(0x0E, bytes([1]) + struct.pack("<H", opcode)
               + bytes([status]) + extra)


def cmd_status(opcode, status=0):
    return evt(0x0F, bytes([status, 1]) + struct.pack("<H", opcode))


class FakeHCI:
    def __init__(self, uc, syms):
        self.uc = uc
        self.syms = syms
        self.tx = bytearray()
        self.commands = []          # (opcode, params)
        self.acl = []               # (handle, cid, data)
        self.scenario = "ssp"       # ssp | pin | linkkey
        self.pair_addr = FONE
        self.handle = 0x0041

    def enqueue(self, data):
        tail = struct.unpack("<I", self.uc.mem_read(
            self.syms["rx_tail"], 4))[0]
        self.uc.mem_write(self.syms["rx_buf"] + tail, data)
        self.uc.mem_write(self.syms["rx_tail"],
                          struct.pack("<I", tail + len(data)))

    def on_putc(self, uc, address, size, user):
        from unicorn.arm64_const import UC_ARM64_REG_W0
        self.tx.append(uc.reg_read(UC_ARM64_REG_W0) & 0xFF)
        self.parse()

    def parse(self):
        while self.tx:
            t = self.tx[0]
            if t == 0x01:
                if len(self.tx) < 4:
                    return
                opcode = self.tx[1] | (self.tx[2] << 8)
                ln = self.tx[3]
                if len(self.tx) < 4 + ln:
                    return
                params = bytes(self.tx[4:4 + ln])
                del self.tx[:4 + ln]
                self.commands.append((opcode, params))
                self.on_command(opcode, params)
            elif t == 0x02:
                if len(self.tx) < 5:
                    return
                handle = (self.tx[1] | (self.tx[2] << 8)) & 0x0FFF
                ln = self.tx[3] | (self.tx[4] << 8)
                if len(self.tx) < 5 + ln:
                    return
                data = bytes(self.tx[5:5 + ln])
                del self.tx[:5 + ln]
                cid = struct.unpack("<H", data[2:4])[0]
                self.acl.append((handle, cid, data[4:]))
                self.on_acl(handle, cid, data[4:])
            else:
                del self.tx[0]

    def on_command(self, opcode, p):
        e = self.enqueue
        if opcode == 0x1001:        # Read Local Version
            e(cmd_complete(opcode, bytes([9]) + struct.pack("<H", 0x1234)
                           + bytes([9]) + struct.pack("<HH", 0x000F, 0x2222)))
        elif opcode == 0x1009:      # Read BD_ADDR
            e(cmd_complete(opcode, bytes([0x01, 0x02, 0x03, 0x04, 0x05, 0xB8])))
        elif opcode == 0x1005:      # Read Buffer Size
            e(cmd_complete(opcode, struct.pack("<HBHH", 1024, 255, 8, 8)))
        elif opcode == 0x0401:      # Inquiry
            e(cmd_status(opcode))
            # fone: Result with RSSI
            r = (FONE + bytes([1, 0])
                 + FONE_CLASS.to_bytes(3, "little")
                 + struct.pack("<H", 0x1234) + bytes([0xC0]))  # -64
            e(evt(0x22, bytes([1]) + r))
            # telefone: Extended + EIR com nome
            name = b"Telefone do Ze"
            eir = bytes([len(name) + 1, 0x09]) + name
            eir += bytes(240 - len(eir))
            r = (TEL + bytes([2, 0])
                 + TEL_CLASS.to_bytes(3, "little")
                 + struct.pack("<H", 0x2345) + bytes([0xD8]) + eir)
            e(evt(0x2F, bytes([1]) + r))
            e(evt(0x01, bytes([0])))
        elif opcode == 0x0419:      # Remote Name Request
            e(cmd_status(opcode))
            addr = p[:6]
            name = b"Fone X" if addr == FONE else b"Telefone do Ze"
            e(evt(0x07, bytes([0]) + addr + name + bytes(248 - len(name))))
        elif opcode == 0x0405:      # Create Connection
            self.pair_addr = p[:6]
            e(cmd_status(opcode))
            if self.scenario == "ssp":
                e(evt(0x31, self.pair_addr))                    # IO Cap Req
                e(evt(0x33, self.pair_addr
                      + struct.pack("<I", 123456)))             # Confirm
                e(evt(0x36, bytes([0]) + self.pair_addr))       # SSP Done
                e(evt(0x18, self.pair_addr + KEY + bytes([4])))  # Link Key
            elif self.scenario == "pin":
                e(evt(0x16, self.pair_addr))                    # PIN Req
                e(evt(0x18, self.pair_addr + KEY + bytes([0])))
            elif self.scenario == "linkkey":
                e(evt(0x17, self.pair_addr))                    # Link Key Req
            e(evt(0x03, bytes([0]) + struct.pack("<H", self.handle)
                  + self.pair_addr + bytes([1, 0])))            # Conn Done
        elif opcode == 0x0411:      # Authentication Requested
            e(cmd_status(opcode))
            e(evt(0x06, bytes([0]) + struct.pack("<H", self.handle)))
        elif opcode == 0x0413:      # Set Connection Encryption
            e(cmd_status(opcode))
            e(evt(0x08, bytes([0]) + struct.pack("<H", self.handle)
                  + bytes([1])))
        elif opcode == 0x0406:      # Disconnect
            e(cmd_status(opcode))
            e(evt(0x05, bytes([0]) + struct.pack("<H", self.handle)
                  + bytes([0x13])))
        else:
            e(cmd_complete(opcode))

    def acl_pkt(self, cid, payload):
        data = struct.pack("<HH", len(payload), cid) + payload
        return (bytes([0x02]) + struct.pack("<HH", self.handle, len(data))
                + data)

    def on_acl(self, handle, cid, data):
        e = self.enqueue
        if cid == 1:                # L2CAP signaling
            code, ident = data[0], data[1]
            ln = struct.unpack("<H", data[2:4])[0]
            params = data[4:4 + ln]
            if code == 0x02:        # Connection Request
                psm, scid = struct.unpack("<HH", params[:4])
                dcid = 0x50 + psm
                resp = struct.pack("<HHHH", dcid, scid, 0, 0)
                e(self.acl_pkt(1, bytes([0x03, ident])
                               + struct.pack("<H", len(resp)) + resp))
                # peer Configuration Request
                cfg = struct.pack("<HH", scid, 0) + bytes([1, 2]) \
                    + struct.pack("<H", 672)
                e(self.acl_pkt(1, bytes([0x04, 0x77])
                               + struct.pack("<H", len(cfg)) + cfg))
            elif code == 0x04:      # Configuration Request
                scid = struct.unpack("<H", params[:2])[0]
                resp = struct.pack("<HHH", scid, 0, 0)
                e(self.acl_pkt(1, bytes([0x05, ident])
                               + struct.pack("<H", len(resp)) + resp))
        elif data and (data[0] & 0x03) == 0:    # AVDTP command
            label = data[0] & 0xF0
            signal = data[1]
            if signal == 0x01:      # Discover: 1 sink SEID 1
                e(self.acl_pkt(0x42, bytes([label | 2, 0x01,
                                            (1 << 2), 0x08])))
            elif signal == 0x02:    # Get Capabilities: SBC
                caps = bytes([0x07, 0x06, 0x21, 0x15, 0x02, 0x35,
                              0x02, 0x02])
                e(self.acl_pkt(0x42, bytes([label | 2, 0x02]) + caps))


def main():
    from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_ARM, UC_HOOK_CODE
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
    fake = FakeHCI(uc, syms)
    from unicorn import UC_HOOK_MEM_INVALID
    from unicorn.arm64_const import UC_ARM64_REG_PC
    inv = {v: k for k, v in syms.items()}

    def on_invalid(uc_, access, address, size, value, data):
        pc = uc_.reg_read(UC_ARM64_REG_PC)
        near = max((a for a in inv if a <= pc), default=0)
        print("mem invalida pc=%#x (%s+%#x) addr=%#x" % (
            pc, inv.get(near, "?"), pc - near, address))
        return False
    uc.hook_add(UC_HOOK_MEM_INVALID, on_invalid)
    uc.hook_add(UC_HOOK_CODE, fake.on_putc,
                begin=syms["bt_putc"], end=syms["bt_putc"])

    def call(name, x0=0, x1=0, x2=0):
        uc.reg_write(UC_ARM64_REG_X0, x0)
        uc.reg_write(UC_ARM64_REG_X1, x1)
        uc.reg_write(UC_ARM64_REG_X2, x2)
        uc.reg_write(UC_ARM64_REG_LR, SENTINEL)
        uc.emu_start(syms[name], SENTINEL, count=8000000)
        return uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF

    def rd32(name):
        return struct.unpack("<I", uc.mem_read(syms[name], 4))[0]

    def entry(table, i):
        return bytes(uc.mem_read(syms[table] + i * 80, 80))

    def opcodes():
        return [op for op, _ in fake.commands]

    # ---- power on ----
    check("bt_power_on", call("bt_power_on") == 0 and rd32("bt_enabled") == 1)
    ops = opcodes()
    check("SSP+auth+classe+descobrivel ligados",
          0x0C56 in ops and 0x0C20 in ops and 0x0C24 in ops
          and 0x0C1A in ops and 0x0C01 in ops)
    check("BD_ADDR lido", bytes(uc.mem_read(syms["bt_bdaddr"], 6))
          == bytes([0xB8, 5, 4, 3, 2, 1]))

    # ---- scan + nomes ----
    check("bt_scan encontra 2", call("bt_scan") == 2)
    e0, e1 = entry("bt_scan_table", 0), entry("bt_scan_table", 1)
    check("fone: classe audio + RSSI -64",
          e0[:6] == FONE
          and struct.unpack("<I", e0[8:12])[0] == FONE_CLASS
          and struct.unpack("<i", e0[12:16])[0] == -64)
    check("telefone: nome do EIR + classe",
          e1[:6] == TEL and e1[16:30] == b"Telefone do Ze"
          and struct.unpack("<I", e1[8:12])[0] == TEL_CLASS)
    call("bt_scan_names")
    e0 = entry("bt_scan_table", 0)
    check("nome remoto do fone", e0[16:22] == b"Fone X")

    # ---- pareamento SSP ----
    uc.mem_write(syms["io_buf"], FONE)
    fake.scenario = "ssp"
    rc = call("bt_pair", syms["io_buf"], 0)
    check("bt_pair SSP fone", rc == 0)
    check("passkey SSP guardado", rd32("bt_pair_passkey") == 123456)
    check("1 pareado com chave+handle+auth+enc",
          rd32("bt_bond_count") == 1
          and entry("bt_bond_table", 0)[48:64] == KEY
          and struct.unpack("<H", entry("bt_bond_table", 0)[64:66])[0]
          == 0x41
          and entry("bt_bond_table", 0)[70] == 1
          and entry("bt_bond_table", 0)[71] == 1)
    check("gancho de persistencia chamado",
          rd32("bonds_changed_count") >= 1)
    ops = opcodes()
    check("IO cap reply + confirmacao + auth + encriptacao",
          0x042B in ops and 0x042C in ops and 0x0411 in ops
          and 0x0413 in ops)

    # export/import
    n = call("bt_bonds_export", syms["io_buf"] + 100, 1024)
    saved = bytes(uc.mem_read(syms["io_buf"] + 100, n))
    uc.mem_write(syms["bt_bond_count"], struct.pack("<I", 0))
    uc.mem_write(syms["io_buf"] + 200, saved)
    check("export/import pareados",
          n > 16 and call("bt_bonds_import", syms["io_buf"] + 200, n) == 0
          and rd32("bt_bond_count") == 1
          and entry("bt_bond_table", 0)[48:64] == KEY)
    bad = bytearray(saved)
    bad[20] ^= 0xFF
    uc.mem_write(syms["io_buf"] + 200, bytes(bad))
    check("import com checksum mau recusado",
          call("bt_bonds_import", syms["io_buf"] + 200, n) != 0)

    # ---- reconexao com link key ----
    # marcar desligado (import nao traz handle)
    fake.scenario = "linkkey"
    uc.mem_write(syms["io_buf"], FONE)
    fake.commands.clear()
    check("bt_connect com chave guardada",
          call("bt_connect", syms["io_buf"]) == 0)
    replies = [p for op, p in fake.commands if op == 0x040B]
    check("Link Key Reply com a chave certa",
          len(replies) == 1 and replies[0][6:22] == KEY)

    # ---- HID ----
    check("bt_hid_connect", call("bt_hid_connect", syms["io_buf"]) == 0)
    report = bytes([0xA1, 0x01, 0x00, 0x04, 0, 0, 0, 0, 0, 0])
    fake.enqueue(fake.acl_pkt(0x41, report))
    n = call("bt_hid_poll", 1000)
    check("relatorio HID recebido",
          n == len(report)
          and bytes(uc.mem_read(syms["bt_hid_report"], n)) == report)

    # ---- A2DP sinalizacao ----
    check("bt_a2dp_connect sinalizacao sem audio (3)",
          call("bt_a2dp_connect", syms["io_buf"]) == 3
          and rd32("bt_a2dp_seid") == 1
          and rd32("bt_a2dp_caps_len") == 8
          and rd32("bt_a2dp_state") == 1)

    # ---- desparear ----
    fake.commands.clear()
    check("bt_unpair", call("bt_unpair", syms["io_buf"]) == 0
          and rd32("bt_bond_count") == 0)
    check("Delete Stored Link Key enviado", 0x0C12 in opcodes())

    # ---- pareamento PIN ----
    fake.scenario = "pin"
    uc.mem_write(syms["io_buf"], TEL)
    uc.mem_write(syms["io_buf"] + 50, b"1234\0")
    fake.commands.clear()
    check("bt_pair PIN telefone",
          call("bt_pair", syms["io_buf"], syms["io_buf"] + 50) == 0)
    pins = [p for op, p in fake.commands if op == 0x040D]
    check("PIN 1234 respondido",
          len(pins) == 1 and pins[0][6] == 4 and pins[0][7:11] == b"1234")

    # ---- pareamento de entrada ----
    fake.scenario = "ssp"
    incoming = bytes([0x01, 0x02, 0x03, 0x04, 0x05, 0x06])
    fake.enqueue(evt(0x04, incoming
                     + TEL_CLASS.to_bytes(3, "little") + bytes([1])))
    fake.enqueue(evt(0x31, incoming))
    fake.enqueue(evt(0x33, incoming + struct.pack("<I", 654321)))
    fake.enqueue(evt(0x18, incoming + KEY + bytes([4])))
    fake.enqueue(evt(0x03, bytes([0]) + struct.pack("<H", 0x42)
                     + incoming + bytes([1, 1])))
    fake.commands.clear()
    for _ in range(5):
        call("bt_service", 100)
    check("ligacao de entrada aceite + pareado",
          0x0409 in opcodes() and rd32("bt_bond_count") == 2)

    # ---- power off ----
    fake.commands.clear()
    check("bt_power_off", call("bt_power_off") == 0
          and rd32("bt_enabled") == 0 and rd32("mbox_val") == 0)
    scan_off = [p for op, p in fake.commands if op == 0x0C1A]
    check("scan enable=0 ao desligar",
          len(scan_off) >= 1 and scan_off[-1] == bytes([0]))

    bad_checks = [n for n, ok in checks if not ok]
    print("\n%d/%d verificacoes OK" % (len(checks) - len(bad_checks),
                                       len(checks)))
    return 1 if bad_checks else 0


if __name__ == "__main__":
    sys.exit(main())
