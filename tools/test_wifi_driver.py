#!/usr/bin/env python3
"""Prova do driver Wi-Fi FullMAC (wifi.S) no Unicorn.

Corre o assembly AArch64 real contra um modelo Python do
chip Broadcom/Cypress por SDIO (CMD52/53, CCCR, janela
backplane F1, chipcommon+EROM+cores com wrappers/reset,
RAM do chip, SDPCM com sequencias/janela/fcmask/glom,
BCDC ioctls/iovars, eventos escan/join/link, dados
Ethernet). Cobre: probe 43430 (Pi 3) e 43455 (Pi 4/5),
upload firmware+NVRAM+token+CLM, ver/MAC/event_msgs,
escan com parse de IEs (open/WPA2/WPA3/misto, duplicados),
join open/WPA2/WPA3/misto e senha errada, RSSI, TX/RX,
flow-control, glom, timeouts e erros honestos.

NAO prova hardware: nenhum Pi real, nenhum firmware real,
registos F1/layouts marcados [HW] em wifi.S por confirmar
na placa. Requer: clang, ld.lld, nm, unicorn.
Uso: python3 tools/test_wifi_driver.py
Desenvolvido por tiagoclc.
"""
import binascii
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
RAM = 0x1000000
SENTINEL = 0xDEAD0000
FW_ADDR = BASE + 0x200000
NVRAM_ADDR = BASE + 0x300000
CLM_ADDR = BASE + 0x310000
STR_ADDR = BASE + 0x320000
OUT_ADDR = BASE + 0x330000
MAC = bytes([0x02, 0x11, 0x22, 0x33, 0x44, 0x55])

# codigos wifi.S
OK, EINVAL, ENODEV, EIO, ETIMEOUT, EPROTO, EFLOW = 0, 1, 2, 3, 4, 5, 6
ENOLINK, EFW, ECHIP, EBCDC, EJOIN, ENOSPC, ESEC = 7, 8, 9, 10, 11, 12, 13
SEC_OPEN, SEC_WEP, SEC_WPA2, SEC_WPA3, SEC_MIXED, SEC_OTHER = range(6)

CHECKS = []


def check(cond, msg):
    CHECKS.append(bool(cond))
    print(("OK  " if cond else "FALHA ") + msg)


def build(tmp):
    harness = f"""
.section .text,"ax",@progbits
.globl _start
_start:
    ret
mock_cmd52:
    ret
mock_cmd53:
    ret
mock_delay:
    ret
mock_now:
    ret
mock_rx_cb:                     // x0=frame x1=len
    ldr     x2, =cb_count
    ldr     w3, [x2]
    add     w3, w3, #1
    str     w3, [x2]
    ldr     x2, =cb_len
    str     w1, [x2]
    ldr     x2, =cb_buf
    mov     x3, #0
1:  cmp     x3, x1
    b.ge    2f
    ldrb    w4, [x0, x3]
    strb    w4, [x2, x3]
    add     x3, x3, #1
    b       1b
2:  ret
.include "{ROOT}/wifi.S"
.section .data,"aw",@progbits
.align 3
ops_table:
    .quad mock_cmd52, mock_cmd53, mock_delay, mock_now, 0
ops_table_cb:
    .quad mock_cmd52, mock_cmd53, mock_delay, mock_now, mock_rx_cb
.section .bss,"aw",@nobits
.align 3
cb_count:   .word 0
cb_len:     .word 0
cb_buf:     .space 2048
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
            try:
                syms[p[2]] = int(p[0], 16)
            except ValueError:
                pass
    return open(binf, "rb").read(), syms


# ------------------------------------------------------------
# Modelo do chip
# ------------------------------------------------------------
def rsn_ie(akms):
    body = struct.pack("<H", 1) + bytes([0, 0x0F, 0xAC, 4])  # grupo CCMP
    body += struct.pack("<H", 1) + bytes([0, 0x0F, 0xAC, 4])  # pairwise
    body += struct.pack("<H", len(akms))
    for a in akms:
        body += bytes([0, 0x0F, 0xAC, a])
    return bytes([48, len(body)]) + body


def bss_info(ssid, bssid, rssi, channel, cap, ies):
    fixed = 180
    total = fixed + len(ies)
    b = bytearray(total)
    struct.pack_into("<I", b, 0, 109)          # version
    struct.pack_into("<I", b, 4, total)        # length
    b[8:14] = bssid
    struct.pack_into("<H", b, 14, 100)         # beacon
    struct.pack_into("<H", b, 16, cap)
    b[18] = len(ssid)
    b[19:19 + len(ssid)] = ssid
    struct.pack_into("<I", b, 52, 4)           # rateset count
    struct.pack_into("<h", b, 120, 0x1000 | channel)  # chanspec
    struct.pack_into("<h", b, 126, rssi)
    struct.pack_into("<H", b, 164, fixed)      # ie_offset
    struct.pack_into("<I", b, 168, len(ies))   # ie_length
    b[fixed:] = ies
    return bytes(b)


NETWORKS = {
    b"CasaTeste": dict(sec=SEC_WPA2, password=b"senha-teste-123",
                       bssid=bytes([0, 0x11, 0x22, 0x33, 0x44, 1])),
    b"CafeAberto": dict(sec=SEC_OPEN, password=b"",
                        bssid=bytes([0, 0x11, 0x22, 0x33, 0x44, 2])),
    b"Vizinho5G": dict(sec=SEC_WPA3, password=b"sae-senha-456",
                       bssid=bytes([0, 0x11, 0x22, 0x33, 0x44, 3])),
    b"MistaTeste": dict(sec=SEC_MIXED, password=b"mista-789-abc",
                        bssid=bytes([0, 0x11, 0x22, 0x33, 0x44, 4])),
}


class Chip:
    def __init__(self, uc, chip_raw=0x4330, rev=1, family=43430,
                 ramsize=0x80000, arm_part=0x83E):
        self.uc = uc
        self.chip_raw, self.rev, self.family = chip_raw, rev, family
        self.ramsize, self.arm_part = ramsize, arm_part
        self.ram = bytearray(ramsize)
        self.cccr = {0x02: 0x06, 0x04: 0, 0x07: 0x02}
        self.f1 = {0x1000A: 0, 0x1000B: 0, 0x1000C: 0,
                   0x1000E: 0, 0x1000F: 0}
        self.window = 0
        self.cores = {}       # wrapper -> dict(ioctl, resetctl, part)
        self.core_bases = {}
        self._build_cores()
        self.rx_stream = bytearray()
        self.host_seq_next = 0
        self.dongle_seq = 0
        self.credit = 8
        self.fcmask = 0
        self.f2_ready = False
        self.fw_running = False
        self.boot_error = None
        self.expected_fw = None
        self.expected_nvram = None
        self.iovars = {}
        self.ioctl_log = []
        self.event_msgs = None
        self.clm = bytearray()
        self.clm_flags = []
        self.country = None
        self.mac = bytearray(MAC)
        self.up = False
        self.linked_ssid = None
        self.suppress_escan = False
        self.escan_aborted = False
        self.echo_data = False
        self.glom_echo = False
        self.data_tx = []
        self.seq_errors = 0
        self.proto_errors = []

    def _build_cores(self):
        defs = [(0x800, 0x18000000, 0x18001000),
                (0x80E, 0x18004000, 0x18005000),
                (0x812, 0x18006000, 0x18007000),
                (0x829, 0x18008000, 0x18009000),
                (0x827, 0x1800A000, 0x1800B000),
                (self.arm_part, 0x1800C000, 0x1800D000)]
        erom = bytearray()
        for part, base, wrap in defs:
            self.core_bases[part] = (base, wrap)
            # SOCRAM comeca em reset; ARM/D11 a correr ROM
            self.cores[wrap] = dict(part=part, ioctl=1,
                                    resetctl=1 if part == 0x80E else 0)
            erom += struct.pack("<I", 1 | (part << 8) | (2 << 29))
            erom += struct.pack("<I", 0x43B)
            erom += struct.pack("<I", base | 5)
            erom += struct.pack("<I", wrap | 5 | (2 << 6))
        erom += struct.pack("<I", 0xF)
        self.erom = bytes(erom)
        self.erom_addr = 0x18100000

    # ---- backplane ----
    def bp_read(self, addr, length):
        out = bytearray()
        for a in range(addr, addr + length):
            out.append(self.bp_read8(a))
        return bytes(out)

    def bp_read8(self, a):
        if a < self.ramsize:
            return self.ram[a]
        if 0x18000000 <= a < 0x18001000:
            off = a - 0x18000000
            if off < 4:
                val = self.chip_raw | (self.rev << 16) | (1 << 28)
                return (val >> (8 * off)) & 0xFF
            if 0xFC <= off < 0x100:
                return (self.erom_addr >> (8 * (off - 0xFC))) & 0xFF
            return 0
        if self.erom_addr <= a < self.erom_addr + len(self.erom):
            return self.erom[a - self.erom_addr]
        for wrap, core in self.cores.items():
            if wrap <= a < wrap + 0x1000:
                off = a - wrap
                if off in (0x408, 0x409, 0x40A, 0x40B):
                    return (core["ioctl"] >> (8 * (off - 0x408))) & 0xFF
                if off in (0x500, 0x501, 0x502, 0x503):
                    clk = 1 if (core["resetctl"] == 0
                                and core["ioctl"] & 1) else 0
                    return clk if off == 0x500 else 0
                if off in (0x800, 0x801, 0x802, 0x803):
                    return (core["resetctl"]
                            >> (8 * (off - 0x800))) & 0xFF
                return 0
        self.proto_errors.append(f"bp read invalido {a:#x}")
        return 0

    def bp_write(self, addr, data):
        # registos de wrapper sao palavras: tratar por palavra
        if len(data) == 4:
            for wrap, core in self.cores.items():
                if addr == wrap + 0x408:
                    core["ioctl"] = struct.unpack("<I", data)[0]
                    return
                if addr == wrap + 0x800:
                    old = core["resetctl"]
                    core["resetctl"] = struct.unpack("<I", data)[0] & 1
                    if (core["part"] == self.arm_part and old == 1
                            and core["resetctl"] == 0):
                        self._fw_boot()
                    return
        for i, byte in enumerate(data):
            a = addr + i
            if a < self.ramsize:
                self.ram[a] = byte
            else:
                self.proto_errors.append(f"bp write invalido {a:#x}")

    def _fw_boot(self):
        if self.expected_fw is not None:
            if bytes(self.ram[:len(self.expected_fw)]) != self.expected_fw:
                self.boot_error = "firmware na RAM difere"
                return
        token = struct.unpack_from("<I", self.ram, self.ramsize - 4)[0]
        nlen = token & 0xFFFF
        if ((~token >> 16) & 0xFFFF) != nlen or nlen == 0:
            self.boot_error = f"token NVRAM invalido {token:#x}"
            return
        nvram = bytes(self.ram[self.ramsize - 4 - nlen:
                               self.ramsize - 4])
        if self.expected_nvram is not None:
            exp = self.expected_nvram
            exp = exp + b"\0" * ((-len(exp)) % 4)
            if nvram != exp:
                self.boot_error = "NVRAM na RAM difere"
                return
        self.f2_ready = True
        self.fw_running = True

    # ---- CMD52/53 ----
    def cmd52(self, rw, func, addr, data, outptr):
        if func == 0:
            if rw:
                self.cccr[addr] = data & 0xFF
            else:
                if addr == 0x03:      # IOR: F1 sempre, F2 apos fw
                    val = 0x02 | (0x04 if self.f2_ready else 0)
                elif addr == 0x05:    # INT pendente
                    val = 0x04 if self.rx_stream else 0
                else:
                    val = self.cccr.get(addr, 0)
                if outptr:
                    self.uc.mem_write(outptr, bytes([val]))
            return 0
        if func == 1:
            if addr in self.f1:
                if rw:
                    self.f1[addr] = data & 0xFF
                    self.window = (self.f1[0x1000A] << 8
                                   | self.f1[0x1000B] << 16
                                   | self.f1[0x1000C] << 24)
                else:
                    val = self.f1[addr]
                    if addr == 0x1000E and val & 0x10:
                        val |= 0x80   # HT disponivel
                    if outptr:
                        self.uc.mem_write(outptr, bytes([val]))
                return 0
            return 1
        return 1

    def cmd53(self, rw, func, addr, buf, length, inc):
        if func == 1:
            bp = self.window | (addr & 0x7FFF)
            if rw:
                self.bp_write(bp, bytes(self.uc.mem_read(buf, length)))
            else:
                self.uc.mem_write(buf, self.bp_read(bp, length))
            return 0
        if func == 2:
            if rw:
                self._sdpcm_rx(bytes(self.uc.mem_read(buf, length)))
            else:
                if length > len(self.rx_stream):
                    self.proto_errors.append(
                        f"F2 read {length} > stream {len(self.rx_stream)}")
                    chunk = bytes(self.rx_stream) + b"\0" * (
                        length - len(self.rx_stream))
                    self.rx_stream.clear()
                else:
                    chunk = bytes(self.rx_stream[:length])
                    del self.rx_stream[:length]
                self.uc.mem_write(buf, chunk)
            return 0
        return 1

    # ---- SDPCM ----
    def _frame(self, chan, payload, seq=None):
        total = 12 + len(payload)
        if seq is None:
            seq = self.dongle_seq
            self.dongle_seq = (self.dongle_seq + 1) & 0xFF
        window = (self.host_seq_next + self.credit) & 0xFF
        hdr = struct.pack("<HHBBBBBBH", total, (~total) & 0xFFFF,
                          seq, chan, 0, 12, self.fcmask, window, 0)
        return hdr + payload

    def queue(self, chan, payload):
        self.rx_stream += self._frame(chan, payload)

    def _sdpcm_rx(self, data):
        if len(data) < 12:
            self.proto_errors.append("frame curto")
            return
        length, nlength = struct.unpack_from("<HH", data, 0)
        if length != len(data) or (length ^ nlength) != 0xFFFF:
            self.proto_errors.append(f"frametag {length}/{nlength:#x}")
            return
        seq, chan, doffset = data[4], data[5] & 0xF, data[7]
        if seq != self.host_seq_next:
            self.seq_errors += 1
            self.proto_errors.append(
                f"seq host {seq} esperado {self.host_seq_next}")
        self.host_seq_next = (seq + 1) & 0xFF
        payload = data[doffset:]
        if chan == 0:
            self._bcdc(payload)
        elif chan == 2:
            self._data(payload)
        else:
            self.proto_errors.append(f"canal TX {chan}")

    def _data(self, payload):
        if len(payload) < 4:
            self.proto_errors.append("data sem BCDC hdr")
            return
        eth = payload[4:]
        self.data_tx.append(eth)
        if self.glom_echo:
            sub1 = self._frame(2, payload[:4] + eth)
            sub2 = self._frame(2, payload[:4] + eth[::-1])
            pad = lambda b: b + b"\0" * ((-len(b)) % 4)
            glom_payload = pad(sub1) + pad(sub2)
            outer = self._frame(3, glom_payload, seq=self.dongle_seq)
            # doffset do glom = 12, subframes logo a seguir
            self.rx_stream += outer
        elif self.echo_data:
            self.queue(2, payload[:4] + eth)

    def event(self, etype, status=0, reason=0, flags=0,
              addr=b"\0" * 6, data=b""):
        emsg = struct.pack(">HHIIIII", 1, flags, etype, status,
                           reason, 0, len(data))
        emsg += addr + b"wl0\0" + b"\0" * 12 + bytes([0, 0])
        assert len(emsg) == 48, len(emsg)
        eth = bytes(self.mac) + addr + struct.pack(">H", 0x886C)
        self.queue(1, bytes([0x20, 0, 0, 0]) + eth + emsg + data)

    # ---- BCDC ----
    def _bcdc(self, payload):
        cmd, length, flags, _ = struct.unpack_from("<IIII", payload, 0)
        reqid = flags >> 16
        is_set = bool(flags & 2)
        data = payload[16:16 + length]
        resp, status = self._ioctl(cmd, is_set, data)
        rflags = (reqid << 16) | (1 if status else 0)
        self.queue(0, struct.pack("<IIII", cmd, len(resp), rflags,
                                  status & 0xFFFFFFFF) + resp)
        # eventos pendentes depois da resposta
        for ev in getattr(self, "_pending_events", []):
            ev()
        self._pending_events = []

    def _ioctl(self, cmd, is_set, data):
        self.ioctl_log.append((cmd, is_set, bytes(data)))
        if cmd == 2:                    # UP
            self.up = True
            return b"", 0
        if cmd == 3:                    # DOWN
            self.up = False
            self.linked_ssid = None
            return b"", 0
        if cmd == 26:                   # SET_SSID
            ssid_len = struct.unpack_from("<I", data, 0)[0]
            ssid = data[4:4 + ssid_len]
            self._pending_events = [lambda: self._join_events(ssid)]
            return b"", 0
        if cmd == 52:                   # DISASSOC
            self.linked_ssid = None
            self._pending_events = [
                lambda: self.event(16, flags=0)]
            return b"", 0
        if cmd == 127:                  # GET_RSSI
            if self.linked_ssid:
                return struct.pack("<i", -57), 0
            return b"", 1
        if cmd in (262, 263):           # GET_VAR/SET_VAR
            name, _, rest = data.partition(b"\0")
            return self._iovar(name.decode(), cmd == 263, rest)
        return b"", 0xFFFFFFE9          # -23 desconhecido

    def _join_events(self, ssid):
        net = NETWORKS.get(ssid)
        if net is None:
            self.event(0, status=3)     # SET_SSID no networks
            self.event(16, flags=0)
            return
        sec = net["sec"]
        ok = True
        if sec == SEC_OPEN:
            ok = self.iovars.get("wsec", 0) == 0
        elif sec == SEC_WPA2:
            ok = (self.iovars.get("wsec") == 4
                  and self.iovars.get("wpa_auth") == 0x80
                  and self.iovars.get("sup_wpa") == 1
                  and self.iovars.get("wsec_pmk") == net["password"])
        elif sec == SEC_WPA3:
            ok = (self.iovars.get("wsec") == 4
                  and self.iovars.get("wpa_auth") == 0x40000
                  and self.iovars.get("mfp") == 2
                  and self.iovars.get("sae_password") == net["password"])
        elif sec == SEC_MIXED:
            ok = (self.iovars.get("wpa_auth") == 0x40080
                  and self.iovars.get("wsec_pmk") == net["password"]
                  and self.iovars.get("sae_password") == net["password"])
        if not ok:
            self.event(0, status=0, addr=net["bssid"])
            self.event(1, status=0, addr=net["bssid"])
            self.event(3, status=1, addr=net["bssid"])   # AUTH fail
            self.event(16, flags=0, addr=net["bssid"])
            return
        self.linked_ssid = ssid
        for etype in (0, 1, 3, 7):
            self.event(etype, status=0, addr=net["bssid"])
        self.event(16, status=0, flags=1, addr=net["bssid"])

    def _iovar(self, name, is_set, data):
        if not is_set:
            if name == "ver":
                return (f"BCM{self.family}/1 wl0: modelo-teste "
                        f"version 7.45.0\0").encode(), 0
            if name == "cur_etheraddr":
                return bytes(self.mac), 0
            if name in self.iovars and isinstance(self.iovars[name], int):
                return struct.pack("<i", self.iovars[name]), 0
            return b"", 0xFFFFFFE9
        # set
        if name == "event_msgs":
            self.event_msgs = bytes(data)
        elif name == "cur_etheraddr":
            self.mac = bytearray(data[:6])
        elif name == "country":
            self.country = bytes(data)
        elif name == "wsec_pmk":
            klen, kflags = struct.unpack_from("<HH", data, 0)
            self.iovars["wsec_pmk"] = bytes(data[4:4 + klen])
            self.iovars["wsec_pmk_flags"] = kflags
        elif name == "sae_password":
            self.iovars["sae_password"] = bytes(data)
        elif name == "clmload":
            flag, dlen, crc = struct.unpack_from("<HHI", data, 0)
            chunk = data[8:8 + dlen]
            if binascii.crc32(chunk) & 0xFFFFFFFF != crc:
                return b"", 1
            self.clm += chunk
            self.clm_flags.append(flag)
        elif name == "escan":
            action, sync = struct.unpack_from("<HH", data, 4)
            if action == 1 and not self.suppress_escan:
                self._pending_events = [
                    lambda: self._escan_events(sync)]
            elif action == 2:
                self.escan_aborted = True
        elif len(data) >= 4:
            self.iovars[name] = struct.unpack_from("<i", data, 0)[0]
        else:
            self.iovars[name] = bytes(data)
        return b"", 0

    def _escan_events(self, sync):
        def result(bss_list, status):
            body = b"".join(bss_list)
            data = struct.pack("<IIHH", 12 + len(body), 1, sync,
                               len(bss_list)) + body
            self.event(69, status=status, data=data)
        casa = NETWORKS[b"CasaTeste"]["bssid"]
        cafe = NETWORKS[b"CafeAberto"]["bssid"]
        viz = NETWORKS[b"Vizinho5G"]["bssid"]
        mista = NETWORKS[b"MistaTeste"]["bssid"]
        result([
            bss_info(b"CasaTeste", casa, -50, 6, 0x11,
                     bytes([0, 9]) + b"CasaTeste" + rsn_ie([2])),
            bss_info(b"CafeAberto", cafe, -70, 1, 0x01,
                     bytes([0, 10]) + b"CafeAberto"),
        ], status=8)                    # parcial
        result([
            bss_info(b"Vizinho5G", viz, -60, 36, 0x11,
                     bytes([0, 9]) + b"Vizinho5G" + rsn_ie([8])),
            bss_info(b"MistaTeste", mista, -65, 11, 0x11,
                     bytes([0, 10]) + b"MistaTeste" + rsn_ie([2, 8])),
            bss_info(b"CasaTeste", casa, -45, 6, 0x11,
                     bytes([0, 9]) + b"CasaTeste" + rsn_ie([2])),
        ], status=8)
        result([], status=0)            # fim


# ------------------------------------------------------------
# Runner Unicorn
# ------------------------------------------------------------
class Runner:
    def __init__(self, code, syms, chip_kwargs=None, use_cb=False):
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_ARM, UC_HOOK_CODE
        from unicorn.arm64_const import (UC_ARM64_REG_SP, UC_ARM64_REG_LR,
                                         UC_ARM64_REG_X0)
        self.syms = syms
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_ARM)
        self.uc.mem_map(BASE, RAM)
        self.uc.mem_write(BASE, code)
        self.uc.reg_write(UC_ARM64_REG_SP, BASE + RAM - 0x1000)
        self.chip = Chip(self.uc, **(chip_kwargs or {}))
        self.fake_ms = 0
        self.mocks = {syms["mock_cmd52"]: "cmd52",
                      syms["mock_cmd53"]: "cmd53",
                      syms["mock_delay"]: "delay",
                      syms["mock_now"]: "now"}
        self.uc.hook_add(UC_HOOK_CODE, self._hook)
        self.call("wifi_drv_set_ops",
                  syms["ops_table_cb" if use_cb else "ops_table"])
        self.call("wifi_drv_clear")

    def _hook(self, uc, address, size, _):
        kind = self.mocks.get(address)
        if kind is None:
            return
        from unicorn.arm64_const import (UC_ARM64_REG_LR, UC_ARM64_REG_X0,
                                         UC_ARM64_REG_X1, UC_ARM64_REG_X2,
                                         UC_ARM64_REG_X3, UC_ARM64_REG_X4,
                                         UC_ARM64_REG_X5, UC_ARM64_REG_PC)
        args = [uc.reg_read(r) for r in (UC_ARM64_REG_X0, UC_ARM64_REG_X1,
                                         UC_ARM64_REG_X2, UC_ARM64_REG_X3,
                                         UC_ARM64_REG_X4, UC_ARM64_REG_X5)]
        if kind == "cmd52":
            ret = self.chip.cmd52(*args[:5])
        elif kind == "cmd53":
            ret = self.chip.cmd53(*args[:6])
        elif kind == "delay":
            self.fake_ms += args[0]
            ret = 0
        else:
            ret = self.fake_ms
        uc.reg_write(UC_ARM64_REG_X0, ret & 0xFFFFFFFFFFFFFFFF)
        uc.reg_write(UC_ARM64_REG_PC, uc.reg_read(UC_ARM64_REG_LR))

    def call(self, name, *args, count=20_000_000):
        from unicorn.arm64_const import (UC_ARM64_REG_LR, UC_ARM64_REG_X0,
                                         UC_ARM64_REG_X1, UC_ARM64_REG_X2,
                                         UC_ARM64_REG_X3, UC_ARM64_REG_X4,
                                         UC_ARM64_REG_X5)
        regs = (UC_ARM64_REG_X0, UC_ARM64_REG_X1, UC_ARM64_REG_X2,
                UC_ARM64_REG_X3, UC_ARM64_REG_X4, UC_ARM64_REG_X5)
        for reg, val in zip(regs, args):
            self.uc.reg_write(reg, val & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(UC_ARM64_REG_LR, SENTINEL)
        self.uc.emu_start(self.syms[name], SENTINEL, count=count)
        val = self.uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF
        return val - 0x100000000 if val & 0x80000000 else val

    def word(self, sym):
        return struct.unpack("<i", self.uc.mem_read(self.syms[sym], 4))[0]

    def mem(self, addr, n):
        return bytes(self.uc.mem_read(addr, n))

    def put_str(self, data, addr=STR_ADDR):
        if isinstance(data, str):
            data = data.encode()
        self.uc.mem_write(addr, data + b"\0")
        return addr, len(data)

    def load_fw(self, fw_len=400_000, with_clm=True):
        fw = bytes(((i * 7 + 3) & 0xFF) for i in range(fw_len))
        nvram = (b"manfid=0x2d0\nprodid=0x0726\nmacaddr="
                 b"02:11:22:33:44:55\nccode=PT\n" + b"#" * 2000 + b"\n")
        clm = bytes(((i * 13 + 1) & 0xFF) for i in range(2500))
        self.uc.mem_write(FW_ADDR, fw)
        self.uc.mem_write(NVRAM_ADDR, nvram)
        self.uc.mem_write(CLM_ADDR, clm)
        self.chip.expected_fw = fw
        self.chip.expected_nvram = nvram
        ret = self.call("wifi_drv_load_firmware", FW_ADDR, len(fw),
                        NVRAM_ADDR, len(nvram),
                        CLM_ADDR if with_clm else 0,
                        len(clm) if with_clm else 0,
                        count=100_000_000)
        return ret, fw, nvram, clm

    def join(self, ssid, password, sec, timeout=5000):
        s_addr, s_len = self.put_str(ssid, STR_ADDR)
        p_addr, p_len = self.put_str(password, STR_ADDR + 0x100)
        return self.call("wifi_drv_join", s_addr, s_len, p_addr, p_len,
                         sec, timeout)


def scan_entries(r):
    out = []
    base = r.syms["wifi_drv_scan_results"]
    for i in range(r.word("wifi_drv_scan_count")):
        e = r.mem(base + i * 64, 64)
        out.append(dict(
            ssid=e[:33].split(b"\0")[0], bssid=e[33:39], sec=e[39],
            rssi=struct.unpack_from("<h", e, 40)[0],
            chanspec=struct.unpack_from("<H", e, 42)[0],
            akm=struct.unpack_from("<I", e, 48)[0]))
    return out


def scenario_pi3(code, syms):
    print("== Pi 3 / CYW43438 (43430) ==")
    r = Runner(code, syms)
    check(r.call("wifi_drv_probe_chip") == OK, "probe chip 43430")
    check(r.word("wifi_drv_chip_id") == 0x4330
          and r.word("wifi_drv_chip_rev") == 1
          and r.word("wifi_drv_chip_family") == 43430
          and r.word("wifi_drv_ramsize") == 0x80000,
          "familia 43430, ramsize 512K")
    check(r.word("wifi_drv_arm_core_id") == 0x83E, "core ARM CR4 via EROM")
    ret, fw, nvram, clm = r.load_fw()
    check(ret == OK, f"upload firmware+NVRAM+CLM (ret={ret}, "
                     f"boot_error={r.chip.boot_error})")
    check(r.chip.fw_running and r.chip.f2_ready,
          "ARM libertado, F2 ready")
    check(bytes(r.chip.ram[:len(fw)]) == fw, "firmware integro na RAM")
    ver = r.mem(r.syms["wifi_drv_fw_ver"], 64).split(b"\0")[0]
    check(b"43430" in ver, f"BCDC ver: {ver!r}")
    check(r.mem(r.syms["wifi_drv_mac"], 6) == MAC, "MAC cur_etheraddr")
    check(r.chip.event_msgs is not None
          and r.chip.event_msgs[0] == 1 and r.chip.event_msgs[1] == 16,
          "event_msgs ext ver1/len16")
    check(bytes(r.chip.clm) == clm
          and r.chip.clm_flags[0] & 1 and r.chip.clm_flags[-1] & 2,
          "CLM remontado com begin/end + CRC")
    check(r.word("wifi_drv_state") == 2, "estado fw carregado")

    addr, _ = r.put_str("PT")
    check(r.call("wifi_drv_set_country", addr) == OK
          and r.chip.country[:2] == b"PT", "country PT")
    check(r.call("wifi_drv_up") == OK and r.word("wifi_drv_state") == 3,
          "up + infra/auth")

    check(r.call("wifi_drv_scan", 5000) == OK, "escan completo")
    entries = {e["ssid"]: e for e in scan_entries(r)}
    check(len(entries) == 4, f"scan 4 redes unicas {sorted(entries)}")
    check(entries[b"CasaTeste"]["sec"] == SEC_WPA2
          and entries[b"CasaTeste"]["rssi"] == -45,
          "CasaTeste WPA2, duplicado atualiza RSSI -45")
    check(entries[b"CafeAberto"]["sec"] == SEC_OPEN, "CafeAberto open")
    check(entries[b"Vizinho5G"]["sec"] == SEC_WPA3
          and entries[b"Vizinho5G"]["akm"] == (1 << 8),
          "Vizinho5G WPA3-SAE pelo AKM")
    check(entries[b"MistaTeste"]["sec"] == SEC_MIXED, "MistaTeste misto")
    check(r.word("wifi_drv_state") == 3, "estado volta a up apos scan")

    check(r.join(b"CasaTeste", b"senha-errada-1", SEC_WPA2) == EJOIN
          and r.word("wifi_drv_link") == 0, "senha errada: EJOIN sem link")
    check(r.join(b"CasaTeste", b"senha-teste-123", SEC_WPA2) == OK
          and r.word("wifi_drv_link") == 1
          and r.word("wifi_drv_state") == 6, "join WPA2 linked")
    check(r.chip.iovars.get("wsec") == 4
          and r.chip.iovars.get("wpa_auth") == 0x80
          and r.chip.iovars.get("sup_wpa") == 1
          and r.chip.iovars.get("wsec_pmk") == b"senha-teste-123"
          and r.chip.iovars.get("wsec_pmk_flags") == 1,
          "iovars WPA2 (wsec/wpa_auth/sup_wpa/wsec_pmk)")
    check(r.mem(r.syms["wifi_drv_bssid"], 6)
          == NETWORKS[b"CasaTeste"]["bssid"], "BSSID do evento LINK")
    check(r.call("wifi_drv_get_rssi") == -57, "RSSI -57 dBm")

    # TX/RX Ethernet com echo
    frame = (bytes([0, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE]) + MAC
             + struct.pack(">H", 0x0800) + b"ola-pios-wifi" * 4)
    r.uc.mem_write(OUT_ADDR, frame)
    r.chip.echo_data = True
    check(r.call("wifi_drv_tx", OUT_ADDR, len(frame)) == OK, "TX Ethernet")
    check(r.chip.data_tx and r.chip.data_tx[-1] == frame,
          "frame Ethernet integro no chip")
    check(r.call("wifi_drv_poll", 4) >= 1, "poll RX")
    n = r.call("wifi_drv_recv", OUT_ADDR + 0x1000, 1600)
    check(n == len(frame)
          and r.mem(OUT_ADDR + 0x1000, n) == frame, "RX echo integro")

    # flow-control: janela fecha, TX recusa, reabre
    r.chip.credit = 0
    r.chip.event(54)                    # IF event com janela fechada
    r.call("wifi_drv_poll", 4)
    check(r.call("wifi_drv_tx", OUT_ADDR, len(frame)) == EFLOW,
          "sem credito SDPCM: EFLOW")
    r.chip.credit = 4
    r.chip.event(54)
    r.call("wifi_drv_poll", 4)
    check(r.call("wifi_drv_tx", OUT_ADDR, len(frame)) == OK,
          "credito reposto: TX ok")
    r.call("wifi_drv_poll", 4)
    r.call("wifi_drv_recv", OUT_ADDR + 0x1000, 1600)

    # glom: dois subframes num so frame
    r.chip.echo_data = False
    r.chip.glom_echo = True
    check(r.call("wifi_drv_tx", OUT_ADDR, len(frame)) == OK, "TX p/ glom")
    r.call("wifi_drv_poll", 4)
    n1 = r.call("wifi_drv_recv", OUT_ADDR + 0x1000, 1600)
    n2 = r.call("wifi_drv_recv", OUT_ADDR + 0x2000, 1600)
    check(n1 == len(frame) and n2 == len(frame)
          and r.mem(OUT_ADDR + 0x2000, n2) == frame[::-1],
          f"glom: 2 subframes entregues n1={n1} n2={n2} "
          f"rxframes={r.word('wifi_drv_rx_frames')} "
          f"erros={r.word('wifi_drv_rx_errors')}")
    r.chip.glom_echo = False

    check(r.call("wifi_drv_disconnect") == OK
          and r.word("wifi_drv_link") == 0, "disconnect")
    check(r.call("wifi_drv_tx", OUT_ADDR, len(frame)) == ENOLINK,
          "TX sem link: ENOLINK")

    check(r.join(b"CafeAberto", b"", SEC_OPEN) == OK
          and r.chip.iovars.get("wsec") == 0, "join open")
    r.call("wifi_drv_disconnect")
    r.call("wifi_drv_poll", 4)
    check(r.join(b"Vizinho5G", b"sae-senha-456", SEC_WPA3) == OK
          and r.chip.iovars.get("wpa_auth") == 0x40000
          and r.chip.iovars.get("mfp") == 2
          and r.chip.iovars.get("sae_password") == b"sae-senha-456",
          "join WPA3-SAE (wpa_auth/mfp/sae_password)")
    r.call("wifi_drv_disconnect")
    r.call("wifi_drv_poll", 4)
    check(r.join(b"MistaTeste", b"mista-789-abc", SEC_MIXED) == OK
          and r.chip.iovars.get("wpa_auth") == 0x40080
          and r.chip.iovars.get("mfp") == 1,
          "join misto WPA2/WPA3")
    r.call("wifi_drv_disconnect")
    r.call("wifi_drv_poll", 4)

    check(r.join(b"CasaTeste", b"senha-teste-123", SEC_WEP) == ESEC,
          "WEP nao suportado: ESEC")
    check(r.join(b"CasaTeste", b"curta", SEC_WPA2) == ESEC,
          "senha curta WPA2: ESEC")
    check(r.join(b"NaoExiste", b"", SEC_OPEN, timeout=800) == EJOIN,
          "SSID desconhecido: EJOIN")

    # timeout de scan + abort
    r.chip.suppress_escan = True
    check(r.call("wifi_drv_scan", 300) == ETIMEOUT
          and r.chip.escan_aborted, "scan timeout + abort escan")
    r.chip.suppress_escan = False

    # iovar desconhecido propaga erro BCDC
    addr, _ = r.put_str("iovar_que_nao_existe")
    ret = r.call("wifi_drv_iovar_get", addr, OUT_ADDR, 16, 1000)
    check(ret == EBCDC and r.word("wifi_drv_last_bcdc_status") != 0,
          "iovar desconhecido: EBCDC com status")

    # status struct
    check(r.call("wifi_drv_status", OUT_ADDR) == OK, "status")
    st = struct.unpack("<14i", r.mem(OUT_ADDR, 56))
    check(st[1] == 0x4330 and st[3] == 0x80000 and st[10] > 0
          and st[11] > 0, f"status chip/ramsize/tx/rx {st}")
    check(r.chip.seq_errors == 0 and not r.chip.proto_errors,
          f"sem erros SDPCM no modelo {r.chip.proto_errors}")
    check(r.call("wifi_drv_stop") == OK
          and r.word("wifi_drv_state") == 1, "stop: ARM em reset, probed")


def scenario_pi45(code, syms):
    print("== Pi 4/5 / CYW43455 (43455) + callback RX ==")
    r = Runner(code, syms,
               chip_kwargs=dict(chip_raw=0x4345, rev=6, family=43455,
                                ramsize=0xC0000, arm_part=0x847),
               use_cb=True)
    check(r.call("wifi_drv_probe_chip") == OK
          and r.word("wifi_drv_chip_family") == 43455
          and r.word("wifi_drv_ramsize") == 0xC0000
          and r.word("wifi_drv_arm_core_id") == 0x847,
          "familia 43455, ramsize 768K, ARM CA7")
    ret, fw, _, _ = r.load_fw(fw_len=600_000)
    check(ret == OK and r.chip.fw_running,
          f"upload 600K no 43455 (ret={ret})")
    check(r.call("wifi_drv_up") == OK, "up 43455")
    check(r.call("wifi_drv_scan", 5000) == OK
          and r.word("wifi_drv_scan_count") == 4, "scan 43455")
    check(r.join(b"CasaTeste", b"senha-teste-123", SEC_WPA2) == OK,
          "join WPA2 43455")
    frame = (bytes([0, 1, 2, 3, 4, 5]) + MAC
             + struct.pack(">H", 0x0806) + b"\0" * 28)
    r.uc.mem_write(OUT_ADDR, frame)
    r.chip.echo_data = True
    check(r.call("wifi_drv_tx", OUT_ADDR, len(frame)) == OK, "TX 43455")
    r.call("wifi_drv_poll", 4)
    check(r.word("cb_count") == 1 and r.word("cb_len") == len(frame)
          and r.mem(r.syms["cb_buf"], len(frame)) == frame,
          "RX entregue por callback")
    check(r.call("wifi_drv_recv", OUT_ADDR, 1600) == 0,
          "fila vazia com callback")


def scenario_errors(code, syms):
    print("== Erros honestos ==")
    r = Runner(code, syms, chip_kwargs=dict(chip_raw=0x9999, rev=0))
    check(r.call("wifi_drv_probe_chip") == ECHIP, "chip desconhecido: ECHIP")
    r2 = Runner(code, syms)
    check(r2.load_fw()[0] == ENODEV, "load sem probe: ENODEV")
    check(r2.call("wifi_drv_probe_chip") == OK, "probe p/ erro fw")
    ret, _, _, _ = r2.load_fw(fw_len=600_000)   # > RAM 512K
    check(ret == EFW and not r2.chip.fw_running,
          "firmware maior que RAM: EFW sem arrancar")
    check(r2.call("wifi_drv_scan", 100) == ENOLINK,
          "scan sem firmware: ENOLINK")
    check(r2.join(b"CasaTeste", b"senha-teste-123", SEC_WPA2) == ENOLINK,
          "join sem firmware: ENOLINK")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
    assert syms["wifi_ssid_buf"] < FW_ADDR, "bss invade scratch do teste"
    scenario_pi3(code, syms)
    scenario_pi45(code, syms)
    scenario_errors(code, syms)
    print()
    if not all(CHECKS):
        print(f"FALHOU: {CHECKS.count(False)}/{len(CHECKS)}")
        return 1
    print(f"Wi-Fi driver (modelo SDIO/SDPCM/BCDC): TODOS OK "
          f"({len(CHECKS)} verificacoes, sem hardware)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
