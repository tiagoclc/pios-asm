#!/usr/bin/env python3
"""Teste host da depuracao USB CDC-ACM (usbgadget.S), via Unicorn.

Corre o assembly AArch64 real contra registos DWC2 simulados
(hooks de leitura/escrita: GINTSTS/GRXSTSP/DIEPINT com semantica
W1C/pop, FIFOs com filas). Simula a enumeracao que um PC faria:
reset, EnumDone HS, GET_DESCRIPTOR (device/config/string/
qualifier/other-speed, com parse independente dos descritores),
SET_ADDRESS (endereco so apos o status), SET_CONFIGURATION,
SET/GET_LINE_CODING, SET_CONTROL_LINE_STATE + notificacao
SERIAL_STATE, bulk OUT -> shell, bulk IN <- consola, stall em
pedido invalido, halt de endpoint, registo -> depuracao.log
(fs_write_path simulado) e, na imagem Pi 3, a recusa honesta no
3B (sem tocar no DWC2), o arranque explicito tipo Zero/3A+ e a
recusa com host USB ativo.

Prova o protocolo e a programacao de registos, NAO hardware:
enumeracao real no Pi 4/Pi 5 (VBUS, PHY, tempos) so a placa
prova. Ver docs/DEPURACAO-USB.md.
Requer: clang, ld.lld, nm, unicorn.
Uso: python3 tools/test_usbgadget.py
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

# offsets DWC2
GUSBCFG, GRSTCTL, GINTSTS, GINTMSK = 0x0C, 0x10, 0x14, 0x18
GRXSTSP, GRXFSIZ, GNPTXFSIZ = 0x20, 0x24, 0x28
GSNPSID, GHWCFG2, GHWCFG3 = 0x40, 0x48, 0x4C
DIEPTXF1, DIEPTXF3 = 0x104, 0x10C
DCFG, DCTL, DSTS, DAINT, DAINTMSK = 0x800, 0x804, 0x808, 0x818, 0x81C
DIEPCTL, DOEPCTL, FIFO = 0x900, 0xB00, 0x1000


def build(tmp, board):
    harness = f"""
.equ PIOS_BOARD_ASM, {board}
.section .text,"ax",@progbits
.globl _start
_start:
    ret
print_string:
    ret
print_dec:
    ret
print_hex:
    ret
putc:
    ret
strcmp:
    mov w0, #1
    ret
usb_power_on:
    ret
delay_ms:
    ret
fs_write_path:
    ldr x3, =stub_fs_name
    str x0, [x3]
    ldr x3, =stub_fs_buf
    str x1, [x3]
    ldr x3, =stub_fs_len
    str w2, [x3]
    mov w0, #0
    ret
.include "{ROOT}/usbgadget.S"
.section .bss,"aw",@nobits
.align 3
hal_board: .word 0
usb_ready: .word 0
stub_fs_name: .quad 0
stub_fs_buf: .quad 0
stub_fs_len: .word 0
line_buffer: .space 128
"""
    src = os.path.join(tmp, f"h{board}.S")
    obj = os.path.join(tmp, f"h{board}.o")
    elf = os.path.join(tmp, f"h{board}.elf")
    binf = os.path.join(tmp, f"h{board}.bin")
    open(src, "w").write(harness)
    subprocess.run(["clang", "--target=aarch64-none-elf",
                    f"-DPIOS_BOARD={board}", "-c", src, "-o", obj],
                   check=True)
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


class FakeDwc2:
    """Registos DWC2 simulados com semantica W1C/pop/FIFO."""

    def __init__(self, uc, base):
        self.uc = uc
        self.base = base
        self.gintsts = 0
        self.rx_queue = []          # valores GRXSTSP por entregar
        self.fifo_in = {0: [], 2: []}   # palavras PC -> Pi
        self.fifo_out = {0: [], 1: [], 3: []}  # palavras Pi -> PC
        self.epint = {}             # offset -> valor (W1C)
        uc.mem_map(base, 0x10000)
        self.w(GSNPSID, 0x4F54300A)
        self.w(GHWCFG2, 0x00000000)
        self.w(GHWCFG3, 1024 << 16)     # dfifo_depth = 1024 palavras
        self.w(GRSTCTL, 1 << 31)        # AHB idle
        from unicorn import UC_HOOK_MEM_READ, UC_HOOK_MEM_WRITE
        uc.hook_add(UC_HOOK_MEM_READ, self.on_read)
        uc.hook_add(UC_HOOK_MEM_WRITE, self.on_write)

    def w(self, off, val):
        self.uc.mem_write(self.base + off, struct.pack("<I", val & 0xFFFFFFFF))

    def r(self, off):
        return struct.unpack("<I", self.uc.mem_read(self.base + off, 4))[0]

    def on_read(self, uc, access, addr, size, value, data):
        if not (self.base <= addr < self.base + 0x10000):
            return
        off = addr - self.base
        if off == GINTSTS:
            self.w(off, self.gintsts)
        elif off == GRXSTSP:
            val = self.rx_queue.pop(0) if self.rx_queue else 0
            self.w(off, val)
            if not self.rx_queue:
                self.gintsts &= ~(1 << 4)
        elif off == GRSTCTL:
            # hardware limpa CSFTRST/flush sozinho
            self.w(off, self.r(off) & ~0x31)
        elif off in (DIEPCTL + 0x18, DIEPCTL + 0x20 + 0x18,
                     DIEPCTL + 0x60 + 0x18):
            self.w(off, 0xFFFF)         # DTXFSTS: espaco de sobra
        elif off in self.epint:
            self.w(off, self.epint[off])
        elif FIFO <= off < FIFO + 0x4000 and off % 0x1000 == 0:
            ep = (off - FIFO) // 0x1000
            q = self.fifo_in.get(ep, [])
            self.w(off, q.pop(0) if q else 0)

    def on_write(self, uc, access, addr, size, value, data):
        if not (self.base <= addr < self.base + 0x10000):
            return
        off = addr - self.base
        if off == GINTSTS:
            self.gintsts &= ~value      # W1C
        elif off in self.epint or off in (
                DIEPCTL + 0x08, DIEPCTL + 0x28, DIEPCTL + 0x68,
                DOEPCTL + 0x08, DOEPCTL + 0x48):
            self.epint[off] = self.epint.get(off, 0) & ~value
        elif FIFO <= off < FIFO + 0x4000 and off % 0x1000 == 0:
            ep = (off - FIFO) // 0x1000
            if ep in self.fifo_out:
                self.fifo_out[ep].append(value)

    # --- lado PC ---
    def setup(self, pkt):
        """Enfileira SETUP (dados + complete) e levanta RxFLvl."""
        words = struct.unpack("<II", pkt)
        self.fifo_in[0].extend(words)
        self.rx_queue.append((6 << 17) | (8 << 4) | 0)
        self.rx_queue.append((4 << 17) | 0)
        self.gintsts |= 1 << 4

    def out_data(self, ep, data, complete=True):
        pad = data + b"\x00" * ((-len(data)) % 4)
        self.fifo_in[ep].extend(struct.unpack("<%dI" % (len(pad) // 4), pad))
        self.rx_queue.append((2 << 17) | (len(data) << 4) | ep)
        if complete:
            self.rx_queue.append((3 << 17) | ep)
        self.gintsts |= 1 << 4

    def out_status(self):
        self.rx_queue.append((3 << 17) | 0)
        self.gintsts |= 1 << 4

    def in_complete(self, ep):
        self.epint[DIEPCTL + 0x20 * ep + 0x08] = 1
        self.w(DAINT, 1 << ep)
        self.gintsts |= 1 << 18

    def take_fifo(self, ep, nbytes):
        words, self.fifo_out[ep] = self.fifo_out[ep], []
        raw = b"".join(struct.pack("<I", w) for w in words)
        return raw[:nbytes]


def main():
    from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_ARM
    from unicorn.arm64_const import (UC_ARM64_REG_LR, UC_ARM64_REG_SP,
                                     UC_ARM64_REG_W0, UC_ARM64_REG_X0,
                                     UC_ARM64_REG_X1)
    checks = []

    def check(name, cond):
        checks.append((name, bool(cond)))
        print(("OK  " if cond else "FALHA ") + name)

    with tempfile.TemporaryDirectory() as tmp:
        code4, syms4 = build(tmp, 4)
        code3, syms3 = build(tmp, 3)

    def make_uc(code, syms):
        uc = Uc(UC_ARCH_ARM64, UC_MODE_ARM)
        uc.mem_map(BASE, RAM)
        uc.mem_write(BASE, code)
        uc.reg_write(UC_ARM64_REG_SP, BASE + RAM - 0x1000)

        def call(name, x0=0, x1=0):
            uc.reg_write(UC_ARM64_REG_X0, x0)
            uc.reg_write(UC_ARM64_REG_X1, x1)
            uc.reg_write(UC_ARM64_REG_LR, SENTINEL)
            uc.emu_start(syms[name], SENTINEL, count=2000000)
            return uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF

        def word(sym):
            return struct.unpack("<I", uc.mem_read(syms[sym], 4))[0]

        def setword(sym, val):
            uc.mem_write(syms[sym], struct.pack("<I", val & 0xFFFFFFFF))

        return uc, call, word, setword

    # ================= Pi 4: enumeracao CDC-ACM =================
    uc, call, word, setword = make_uc(code4, syms4)
    setword("hal_board", 4)
    dwc = FakeDwc2(uc, 0xFE980000)
    call("usbg_early_init")
    check("Pi4 arranque: gadget ativo aguardando host",
          word("usbg_active") == 1 and word("usbg_state") == 1
          and word("usbg_error") == 0)
    check("GUSBCFG ForceDevMode=1 ForceHostMode=0",
          dwc.r(GUSBCFG) >> 30 == 1 and not (dwc.r(GUSBCFG) >> 29) & 1)
    check("FIFOs RX512/NPTX128/EP1 256/EP3 64 (depth 1024)",
          dwc.r(GRXFSIZ) == 512
          and dwc.r(GNPTXFSIZ) == (512 << 16) | 128
          and dwc.r(DIEPTXF1) == (640 << 16) | 256
          and dwc.r(DIEPTXF3) == (896 << 16) | 64)
    check("EP0 armado p/ SETUP, DCTL ligado (sem SftDiscon)",
          dwc.r(DOEPCTL + 0x10) == 0x60080008
          and dwc.r(DOEPCTL) & (1 << 31)
          and not dwc.r(DCTL) & 2)
    for ch in b"PiOS-ASM boot\n":
        call("usbg_console_putc", ch)
    check("consola -> registo + anel TX antes de enumerar",
          word("dbg_log_count") == 14 and word("usbg_tx_count") == 14)

    def poll():
        call("usbg_poll_hw")

    def control_in(pkt, expect_len):
        """SETUP de leitura: devolve os dados IN completos."""
        dwc.setup(pkt)
        poll()
        data = b""
        while len(data) < expect_len:
            chunk = dwc.take_fifo(0, 64)
            if not chunk:
                break
            data += chunk
            dwc.in_complete(0)
            poll()
        return data[:expect_len]

    def finish_status_out():
        dwc.out_status()
        poll()

    def control_out(pkt):
        dwc.setup(pkt)
        poll()
        dwc.in_complete(0)      # status IN
        poll()

    # reset + enumdone HS
    dwc.gintsts |= 1 << 12
    poll()
    check("USBReset: estado aguardando, contador=1",
          word("usbg_state") == 1 and word("usbg_reset_count") == 1)
    dwc.w(DSTS, 0)
    dwc.gintsts |= 1 << 13
    poll()
    check("EnumDone HS: bulk MPS 512", word("usbg_bulk_mps") == 512)

    # GET_DESCRIPTOR device
    dev = control_in(bytes([0x80, 6, 0, 1, 0, 0, 64, 0]), 18)
    check("descritor device: USB2.0 IAD CDC, MPS0 64, 1 config",
          len(dev) == 18 and dev[1] == 1
          and struct.unpack("<H", dev[2:4])[0] == 0x0200
          and dev[4:7] == bytes([0xEF, 0x02, 0x01])
          and dev[7] == 64 and dev[17] == 1)
    finish_status_out()

    # GET_DESCRIPTOR config (75 bytes, 2 blocos EP0)
    cfg = control_in(bytes([0x80, 6, 0, 2, 0, 0, 255, 0]), 75)
    finish_status_out()
    total = struct.unpack("<H", cfg[2:4])[0] if len(cfg) >= 4 else 0
    eps = {}
    ifaces = []
    cdc_funcs = []
    i = 0
    while i + 2 <= len(cfg):
        ln, typ = cfg[i], cfg[i + 1]
        if ln == 0:
            break
        d = cfg[i:i + ln]
        if typ == 4:
            ifaces.append((d[2], d[5], d[6], d[7], d[4]))
        elif typ == 5:
            eps[d[2]] = (d[3], struct.unpack("<H", d[4:6])[0])
        elif typ == 0x24:
            cdc_funcs.append(d[2])
        i += ln
    check("descritor config: 75B, 2 interfaces CDC-ACM + dados",
          total == 75 and len(cfg) == 75
          and ifaces == [(0, 0x02, 0x02, 0x01, 1), (1, 0x0A, 0, 0, 2)])
    check("descritor config: IAD + funcionais CDC (header/call/acm/union)",
          cfg[9:11] == bytes([8, 11]) and cdc_funcs == [0, 1, 2, 6])
    check("endpoints EP1 IN bulk512, EP2 OUT bulk512, EP3 IN intr64",
          eps == {0x81: (2, 512), 0x02: (2, 512), 0x83: (3, 64)})

    # other-speed: bulk 64
    other = control_in(bytes([0x80, 6, 0, 7, 0, 0, 255, 0]), 75)
    finish_status_out()
    check("other-speed: tipo 7 e bulk MPS 64",
          other[1] == 7
          and struct.unpack("<H", other[65:67])[0] == 64
          and struct.unpack("<H", other[72:74])[0] == 64)
    # qualifier + string produto
    qual = control_in(bytes([0x80, 6, 0, 6, 0, 0, 64, 0]), 10)
    finish_status_out()
    s = control_in(bytes([0x80, 6, 2, 3, 0x16, 0x04, 255, 0]), 46)
    finish_status_out()
    check("qualifier + string produto UTF-16LE",
          qual[1] == 6 and s[1] == 3
          and s[2:].decode("utf-16-le") == "PiOS-ASM Depuracao USB")

    # SET_ADDRESS 5: endereco so depois do status
    dwc.setup(bytes([0, 5, 5, 0, 0, 0, 0, 0]))
    poll()
    before = (dwc.r(DCFG) >> 4) & 0x7F
    dwc.in_complete(0)
    poll()
    check("SET_ADDRESS: DCFG=5 so apos status IN",
          before == 0 and ((dwc.r(DCFG) >> 4) & 0x7F) == 5
          and word("usbg_address") == 5)

    # SET_CONFIGURATION 1
    control_out(bytes([0, 9, 1, 0, 0, 0, 0, 0]))
    check("SET_CONFIGURATION: configurado, EP1/2/3 ativos, EP2 armado",
          word("usbg_configured") == 1 and word("usbg_state") == 3
          and dwc.r(DIEPCTL + 0x20) & (1 << 15)
          and dwc.r(DIEPCTL + 0x60) & (1 << 15)
          and dwc.r(DOEPCTL + 0x40) & (1 << 31)
          and dwc.r(DOEPCTL + 0x40 + 0x10) == (1 << 19) | 512)
    # notificacao SERIAL_STATE apos configurar
    poll()
    notif = dwc.take_fifo(3, 10)
    check("notificacao SERIAL_STATE DCD+DSR no EP3",
          notif[:2] == bytes([0xA1, 0x20])
          and struct.unpack("<H", notif[8:10])[0] == 3)
    dwc.in_complete(3)
    poll()
    boot_log = dwc.take_fifo(1, dwc.r(DIEPCTL + 0x20 + 0x10) & 0x7FFFF)
    check("bulk IN ao configurar: registo de arranque vai p/ o PC",
          boot_log == b"PiOS-ASM boot\n")
    dwc.in_complete(1)
    poll()

    # SET_LINE_CODING 9600 8N1 + GET_LINE_CODING
    dwc.setup(bytes([0x21, 0x20, 0, 0, 0, 0, 7, 0]))
    poll()
    dwc.out_data(2 - 2, struct.pack("<IBBB", 9600, 0, 0, 8))
    poll()
    dwc.in_complete(0)
    poll()
    lc = control_in(bytes([0xA1, 0x21, 0, 0, 0, 0, 7, 0]), 7)
    finish_status_out()
    check("SET/GET_LINE_CODING: 9600 8N1 guardado e devolvido",
          struct.unpack("<IBBB", lc) == (9600, 0, 0, 8))

    # SET_CONTROL_LINE_STATE DTR+RTS
    control_out(bytes([0x21, 0x22, 3, 0, 0, 0, 0, 0]))
    poll()
    notif = dwc.take_fifo(3, 10)
    check("SET_CONTROL_LINE_STATE: DTR/RTS + SERIAL_STATE",
          word("usbg_dtr") == 1 and word("usbg_rts") == 1
          and notif[:2] == bytes([0xA1, 0x20]))
    dwc.in_complete(3)
    poll()

    # bulk OUT: PC escreve comando -> shell (usbg_try_getc)
    dwc.out_data(2, b"help\n")
    poll()
    got = bytes(call("usbg_try_getc") & 0xFF for _ in range(5))
    check("bulk OUT -> entrada da shell (help\\n)", got == b"help\n")

    # bulk IN: consola -> PC
    for ch in b"ola pc\n":
        call("usbg_console_putc", ch)
    poll()
    sent = dwc.take_fifo(1, dwc.r(DIEPCTL + 0x20 + 0x10) & 0x7FFFF)
    check("bulk IN: consola chega ao PC e anel TX drena",
          sent == b"ola pc\n" and word("usbg_tx_count") == 0)
    dwc.in_complete(1)
    poll()

    # pedido invalido -> stall EP0
    dwc.setup(bytes([0xFF, 0xFF, 0, 0, 0, 0, 0, 0]))
    poll()
    check("pedido invalido: STALL no EP0",
          bool(dwc.r(DIEPCTL) & (1 << 20))
          and bool(dwc.r(DOEPCTL) & (1 << 20)))

    # SET_FEATURE halt EP1 + GET_STATUS endpoint + CLEAR_FEATURE
    control_out(bytes([0x02, 3, 0, 0, 0x81, 0, 0, 0]))
    poll()
    st = control_in(bytes([0x82, 0, 0, 0, 0x81, 0, 2, 0]), 2)
    finish_status_out()
    control_out(bytes([0x02, 1, 0, 0, 0x81, 0, 0, 0]))
    poll()
    check("halt EP1: GET_STATUS=1 e CLEAR_FEATURE repoe",
          struct.unpack("<H", st)[0] == 1 and word("usbg_ep_halt") == 0)

    # registo -> depuracao.log (fs simulado)
    rc = call("dbg_log_save", 1)
    name_ptr = struct.unpack("<Q", uc.mem_read(syms4["stub_fs_name"], 8))[0]
    buf_ptr = struct.unpack("<Q", uc.mem_read(syms4["stub_fs_buf"], 8))[0]
    ln = word("stub_fs_len")
    name = uc.mem_read(name_ptr, 14).split(b"\x00")[0]
    content = bytes(uc.mem_read(buf_ptr, ln))
    check("log salvar: depuracao.log com o registo da consola",
          rc == 0 and name == b"depuracao.log"
          and content.startswith(b"PiOS-ASM boot\n"))

    # registos callee-saved preservados (shell tem x19/x20 vivos
    # atraves de uart_putc/uart_try_getc -> poll/console)
    from unicorn.arm64_const import (UC_ARM64_REG_X19, UC_ARM64_REG_X20,
                                     UC_ARM64_REG_X21, UC_ARM64_REG_X22,
                                     UC_ARM64_REG_X23, UC_ARM64_REG_X24)
    regs = [UC_ARM64_REG_X19, UC_ARM64_REG_X20, UC_ARM64_REG_X21,
            UC_ARM64_REG_X22, UC_ARM64_REG_X23, UC_ARM64_REG_X24]
    for i, r in enumerate(regs):
        uc.reg_write(r, 0xA500 + i)
    call("usbg_poll_hw")
    call("usbg_console_putc", ord("x"))
    call("usbg_try_getc")
    check("x19-x24 preservados por poll/console/try_getc",
          all(uc.reg_read(r) == 0xA500 + i for i, r in enumerate(regs)))

    call("usbg_stop")
    check("usbg_stop: soft-disconnect e inativo",
          word("usbg_active") == 0 and bool(dwc.r(DCTL) & 2))

    # ================= Pi 3: recusa honesta / OTG explicito =====
    uc, call, word, setword = make_uc(code3, syms3)
    setword("hal_board", 3)
    call("usbg_early_init")     # sem MMIO mapeado: tocar falhava
    check("Pi3 arranque: gadget nao arranca sozinho (3B sem OTG)",
          word("usbg_active") == 0)
    rc = call("usbg_start", 0)
    check("Pi3 usbgadget ligar: recusa explicada (codigo 7)",
          rc == 7 and word("usbg_active") == 0)
    dwc3 = FakeDwc2(uc, 0x3F980000)
    rc = call("usbg_start", 1)  # Zero/3A+ simulado
    check("Pi3 usbgadget otg (Zero/3A+ simulado): arranca",
          rc == 0 and word("usbg_active") == 1)
    call("usbg_stop")
    setword("usb_ready", 1)
    rc = call("usbg_start", 1)
    check("host USB ativo: gadget recusa o mesmo DWC2 (codigo 6)",
          rc == 6 and word("usbg_active") == 0)
    for ch in b"log pi3\n":
        call("usbg_console_putc", ch)
    rc = call("dbg_log_save", 1)
    check("Pi3 sem gadget: registo em memoria grava na mesma",
          rc == 0 and word("dbg_log_count") == 8)

    bad = [n for n, ok in checks if not ok]
    print(f"\n{len(checks) - len(bad)}/{len(checks)} verificacoes OK "
          f"(Unicorn, DWC2 simulado - nao e hardware)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
