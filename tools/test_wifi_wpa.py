#!/usr/bin/env python3
"""Provas de wifi_wpa.S (WPA2/WPA3) no Unicorn.

Vetores oficiais: SHA-1 (FIPS 180-1), HMAC-SHA1 (RFC 2202),
PBKDF2-HMAC-SHA1 (RFC 6070), PMK WPA2 (IEEE 802.11, SSID
"IEEE"/"password"), AES-128/256 (FIPS 197), AES-CMAC
(RFC 4493) e AES keywrap (RFC 3394). PTK/MIC/PMKID e todo
o SAE (H2E SSWU, hunting-and-pecking, commit/confirm) sao
conferidos contra referencias independentes em Python
(hashlib/hmac + EC afim P-256 + AES proprio abaixo) e por
acordo entre os dois lados do SAE. Nao prova driver, radio
nem Pi real; wifi_wpa.S nao esta ligado ao boot/Makefile.

Uso: python3 tools/test_wifi_wpa.py
Requer: clang, ld.lld, unicorn.
Creditos: Desenvolvido por tiagoclc
"""
import hashlib
import hmac as hmac_mod
import os
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.expanduser("~/.local/unicorn-pkg"))

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
MEM = 0x400000
SENTINEL = BASE + MEM - 0x1000
FAILS = []

STUBS = """
.section .bss,"aw",@nobits
.align 4
buf_a: .space 8192
buf_b: .space 8192
buf_c: .space 8192
buf_d: .space 8192
buf_e: .space 8192
buf_f: .space 8192
buf_g: .space 8192
buf_h: .space 8192
out_a: .space 8192
out_b: .space 8192
out_c: .space 8192
out_d: .space 8192
.section .text,"ax",@progbits
.globl _start
_start: ret
"""


def check(cond, msg):
    print(("OK   " if cond else "FALHA ") + msg)
    if not cond:
        FAILS.append(msg)


def build(tmp):
    src = os.path.join(tmp, "t.S")
    with open(src, "w") as f:
        f.write(STUBS)
        for name in ("tls_crypto.S", "wifi_wpa.S"):
            with open(os.path.join(ROOT, name)) as g:
                f.write(g.read())
    ld = os.path.join(tmp, "l.ld")
    with open(ld, "w") as f:
        f.write("SECTIONS { . = 0x100000; .text : { *(.text) } "
                ".rodata : { *(.rodata) } .data : { *(.data) } "
                ".bss : { *(.bss) } }")
    obj, elf, binp = (os.path.join(tmp, x)
                      for x in ("t.o", "t.elf", "t.bin"))
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c", src,
                    "-o", obj], check=True)
    subprocess.run(["ld.lld", "-T", ld, obj, "-o", elf], check=True)
    subprocess.run(["ld.lld", "--oformat=binary", "-T", ld, obj,
                    "-o", binp], check=True)
    out = subprocess.run(["nm", elf], capture_output=True, text=True)
    syms = {}
    for line in out.stdout.splitlines():
        parts = line.split()
        if len(parts) == 3:
            syms[parts[2]] = int(parts[0], 16)
    with open(binp, "rb") as f:
        return f.read(), syms


class Asm:
    def __init__(self, code, syms):
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        from unicorn.arm64_const import UC_ARM64_REG_SP
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, code)
        self.syms = syms
        self.sp = BASE + MEM - 0x10000
        self.uc.reg_write(UC_ARM64_REG_SP, self.sp)

    def call(self, name, *args):
        from unicorn import arm64_const as C
        regs = [C.UC_ARM64_REG_X0, C.UC_ARM64_REG_X1, C.UC_ARM64_REG_X2,
                C.UC_ARM64_REG_X3, C.UC_ARM64_REG_X4, C.UC_ARM64_REG_X5,
                C.UC_ARM64_REG_X6, C.UC_ARM64_REG_X7]
        for reg, val in zip(regs, args):
            self.uc.reg_write(reg, val & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(C.UC_ARM64_REG_SP, self.sp)
        self.uc.reg_write(C.UC_ARM64_REG_X30, SENTINEL)
        self.uc.emu_start(self.syms[name], SENTINEL,
                          count=2000000000)
        return self.uc.reg_read(C.UC_ARM64_REG_X0) & 0xFFFFFFFF

    def call_regs(self, name, *args):
        """Como call, mas devolve (x0, x1, x2) com sinal."""
        from unicorn import arm64_const as C
        r0 = self.call(name, *args)
        def s32(v):
            return v - 2**32 if v >= 2**31 else v
        return (s32(r0),
                s32(self.uc.reg_read(C.UC_ARM64_REG_X1) & 0xFFFFFFFF),
                s32(self.uc.reg_read(C.UC_ARM64_REG_X2) & 0xFFFFFFFF))

    def put(self, sym, data, off=0):
        addr = self.syms[sym] + off
        self.uc.mem_write(addr, data)
        return addr

    def get(self, sym, n, off=0):
        return bytes(self.uc.mem_read(self.syms[sym] + off, n))

    def zero(self, sym, n=8192):
        self.uc.mem_write(self.syms[sym], b"\0" * n)


def s32(v):
    return v - 2**32 if v >= 2**31 else v


# ---------- referencia AES (independente) ----------
def _gf_mul(a, b):
    r = 0
    for _ in range(8):
        if b & 1:
            r ^= a
        a = ((a << 1) ^ 0x1B) & 0xFF if a & 0x80 else a << 1
        b >>= 1
    return r


def _sbox():
    box = []
    for x in range(256):
        inv = 0 if x == 0 else pow(x, 254, 0x11B) if False else None
        if x:
            # inverso em GF(2^8) por forca bruta (so p/ referencia)
            inv = next(y for y in range(1, 256)
                       if _gf_mul(x, y) == 1)
        s = inv
        for rot in (1, 2, 3, 4):
            s ^= ((inv << rot) | (inv >> (8 - rot))) & 0xFF
        box.append((s ^ 0x63) & 0xFF)
    return box


SBOX = _sbox()
INV_SBOX = [SBOX.index(i) for i in range(256)]


def aes_expand(key):
    nk = len(key) // 4
    nr = nk + 6
    w = [list(key[4 * i:4 * i + 4]) for i in range(nk)]
    rcon = 1
    for i in range(nk, 4 * (nr + 1)):
        t = list(w[i - 1])
        if i % nk == 0:
            t = [SBOX[t[1]] ^ rcon, SBOX[t[2]], SBOX[t[3]],
                 SBOX[t[0]]]
            rcon = _gf_mul(rcon, 2)
        elif nk > 6 and i % nk == 4:
            t = [SBOX[c] for c in t]
        w.append([a ^ b for a, b in zip(w[i - nk], t)])
    return w, nr


def aes_encrypt(key, block):
    w, nr = aes_expand(key)
    s = [block[i] ^ w[i // 4][i % 4] for i in range(16)]
    for rnd in range(1, nr + 1):
        s = [SBOX[s[(i % 4) + 4 * ((i // 4 + i % 4) % 4)]]
             for i in range(16)]
        if rnd < nr:
            out = [0] * 16
            for c in range(4):
                a = s[4 * c:4 * c + 4]
                for r in range(4):
                    out[4 * c + r] = (
                        _gf_mul(a[r], 2) ^ _gf_mul(a[(r + 1) % 4], 3)
                        ^ a[(r + 2) % 4] ^ a[(r + 3) % 4])
            s = out
        s = [s[i] ^ w[4 * rnd + i // 4][i % 4] for i in range(16)]
    return bytes(s)


def aes_decrypt(key, block):
    w, nr = aes_expand(key)
    s = [block[i] ^ w[4 * nr + i // 4][i % 4] for i in range(16)]
    for rnd in range(nr - 1, -1, -1):
        s = [INV_SBOX[s[(i % 4) + 4 * ((i // 4 - i % 4) % 4)]]
             for i in range(16)]
        s = [s[i] ^ w[4 * rnd + i // 4][i % 4] for i in range(16)]
        if rnd > 0:
            out = [0] * 16
            coef = (14, 11, 13, 9)
            for c in range(4):
                a = s[4 * c:4 * c + 4]
                for r in range(4):
                    out[4 * c + r] = 0
                    for k in range(4):
                        out[4 * c + r] ^= _gf_mul(
                            a[k], coef[(k - r) % 4])
            s = out
    return bytes(s)


def cmac_ref(key, msg):
    def dbl(b):
        n = int.from_bytes(b, "big")
        n = ((n << 1) & (2**128 - 1)) ^ (0x87 if b[0] & 0x80 else 0)
        return n.to_bytes(16, "big")
    l = aes_encrypt(key, bytes(16))
    k1, k2 = dbl(l), dbl(dbl(l))
    if len(msg) and len(msg) % 16 == 0:
        last = bytes(a ^ b for a, b in zip(msg[-16:], k1))
        body = msg[:-16]
    else:
        rem = msg[len(msg) // 16 * 16:]
        padded = rem + b"\x80" + bytes(15 - len(rem))
        last = bytes(a ^ b for a, b in zip(padded, k2))
        body = msg[:len(msg) // 16 * 16]
    x = bytes(16)
    for i in range(0, len(body), 16):
        x = aes_encrypt(key, bytes(a ^ b for a, b in
                                   zip(body[i:i + 16], x)))
    return aes_encrypt(key, bytes(a ^ b for a, b in zip(last, x)))


def key_wrap_ref(kek, plain):
    n = len(plain) // 8
    a = b"\xa6" * 8
    r = [plain[8 * i:8 * i + 8] for i in range(n)]
    for j in range(6):
        for i in range(n):
            b = aes_encrypt(kek, a + r[i])
            t = n * j + i + 1
            a = (int.from_bytes(b[:8], "big") ^ t).to_bytes(8, "big")
            r[i] = b[8:]
    return a + b"".join(r)


# ---------- referencias WPA ----------
def prf_ref(key, label, data, length):
    out, i = b"", 0
    while len(out) < length:
        out += hmac_mod.new(key, label + b"\0" + data + bytes([i]),
                            hashlib.sha1).digest()
        i += 1
    return out[:length]


def kdf_ref(key, label, context, length):
    out, i = b"", 1
    while len(out) < length:
        out += hmac_mod.new(
            key, i.to_bytes(2, "little") + label + context +
            (length * 8).to_bytes(2, "little"),
            hashlib.sha256).digest()
        i += 1
    return out[:length]


def ptk_context(aa, spa, anonce, snonce):
    return (min(aa, spa) + max(aa, spa) + min(anonce, snonce)
            + max(anonce, snonce))


# ---------- referencia EC P-256 / SAE ----------
P = int("ffffffff00000001000000000000000000000000"
        "ffffffffffffffffffffffff", 16)
B_COEF = int("5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63b"
             "ce3c3e27d2604b", 16)
ORDER = int("ffffffff00000000ffffffffffffffffbce6faada7179e84f3b"
            "9cac2fc632551", 16)


def ec_add(p1, p2):
    if p1 is None:
        return p2
    if p2 is None:
        return p1
    x1, y1 = p1
    x2, y2 = p2
    if x1 == x2 and (y1 + y2) % P == 0:
        return None
    if p1 == p2:
        lam = (3 * x1 * x1 - 3) * pow(2 * y1, P - 2, P) % P
    else:
        lam = (y2 - y1) * pow(x2 - x1, P - 2, P) % P
    x3 = (lam * lam - x1 - x2) % P
    return x3, (lam * (x1 - x3) - y1) % P


def ec_mul(k, point):
    r = None
    for i in range(k.bit_length() - 1, -1, -1):
        r = ec_add(r, r)
        if (k >> i) & 1:
            r = ec_add(r, point)
    return r


def pt_bytes(point):
    return point[0].to_bytes(32, "big") + point[1].to_bytes(32, "big")


def bytes_pt(data):
    return (int.from_bytes(data[:32], "big"),
            int.from_bytes(data[32:], "big"))


def sswu_ref(u):
    a, b, z = P - 3, B_COEF, P - 10
    tv1 = pow((z * z * pow(u, 4, P) + z * u * u) % P, P - 2, P) \
        if (z * z * pow(u, 4, P) + z * u * u) % P else 0
    x1 = b * pow(z * a % P, P - 2, P) % P if tv1 == 0 else \
        (-b * pow(a, P - 2, P)) % P * (1 + tv1) % P
    gx1 = (pow(x1, 3, P) + a * x1 + b) % P
    x2 = z * u * u % P * x1 % P
    gx2 = (pow(x2, 3, P) + a * x2 + b) % P
    y1 = pow(gx1, (P + 1) // 4, P)
    if y1 * y1 % P == gx1:
        x, y = x1, y1
    else:
        x, y = x2, pow(gx2, (P + 1) // 4, P)
    if (u & 1) != (y & 1):
        y = P - y
    return x, y


def hkdf_ref(salt, ikm, info, length):
    prk = hmac_mod.new(salt, ikm, hashlib.sha256).digest()
    out, t, i = b"", b"", 1
    while len(out) < length:
        t = hmac_mod.new(prk, t + info + bytes([i]),
                         hashlib.sha256).digest()
        out += t
        i += 1
    return out[:length]


def sae_pt_ref(password, ident, ssid):
    pts = []
    for info in (b"SAE Hash to Element u1 P1",
                 b"SAE Hash to Element u2 P2"):
        val = hkdf_ref(ssid, password + ident, info, 48)
        pts.append(sswu_ref(int.from_bytes(val, "big") % P))
    return ec_add(pts[0], pts[1])


def sae_pwe_h2e_ref(pt, mac_a, mac_b):
    val = hmac_mod.new(bytes(32), max(mac_a, mac_b)
                       + min(mac_a, mac_b), hashlib.sha256).digest()
    val = int.from_bytes(val, "big") % (ORDER - 1) + 1
    return ec_mul(val, pt)


def sae_pwe_hnp_ref(password, ident, mac_a, mac_b):
    key = max(mac_a, mac_b) + min(mac_a, mac_b)
    counter = 1
    while counter <= 255:
        seed = hmac_mod.new(key, password + ident + bytes([counter]),
                            hashlib.sha256).digest()
        value = kdf_ref(seed, b"SAE Hunting and Pecking",
                        P.to_bytes(32, "big"), 32)
        x = int.from_bytes(value, "big")
        if x < P:
            gx = (pow(x, 3, P) - 3 * x + B_COEF) % P
            y = pow(gx, (P + 1) // 4, P)
            if y * y % P == gx:
                if (seed[-1] & 1) != (y & 1):
                    y = P - y
                return (x, y), counter
        counter += 1
    raise AssertionError("H&P sem resultado")


def sae_commit_ref(pwe, rand, mask):
    scalar = (rand + mask) % ORDER
    elem = ec_mul(mask, pwe)
    return scalar, (elem[0], P - elem[1])


def sae_shared_ref(pwe, rand, peer_scalar, peer_elem):
    t = ec_add(ec_mul(peer_scalar, pwe), peer_elem)
    return ec_mul(rand, t)[0].to_bytes(32, "big")


def sae_kck_pmk_ref(kx, own_scalar, peer_scalar):
    ctx = ((own_scalar + peer_scalar) % ORDER).to_bytes(32, "big")
    seed = hmac_mod.new(bytes(32), kx, hashlib.sha256).digest()
    out = kdf_ref(seed, b"SAE KCK and PMK", ctx, 64)
    return out[:32], out[32:], ctx[:16]


def sae_confirm_ref(kck, send_confirm, own_s, own_e, peer_s, peer_e):
    msg = (send_confirm.to_bytes(2, "little")
           + own_s.to_bytes(32, "big") + pt_bytes(own_e)
           + peer_s.to_bytes(32, "big") + pt_bytes(peer_e))
    return hmac_mod.new(kck, msg, hashlib.sha256).digest()


def main():
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
    a = Asm(code, syms)

    def put(sym, data):
        a.zero(sym, max(len(data), 64))
        return a.put(sym, data)

    # ---- simbolos / aliases ----
    for name in ("wifi_sha1", "wifi_hmac_sha1",
                 "wifi_pbkdf2_hmac_sha1", "wifi_wpa2_pmk",
                 "wifi_wpa_pmkid", "wifi_wpa_prf_sha1",
                 "wifi_wpa_kdf_sha256", "wifi_wpa_ptk_sha1",
                 "wifi_wpa_ptk_sha256", "wifi_wpa_ptk_akm",
                 "wifi_wpa_akm_info", "wifi_wpa_mic",
                 "wifi_wpa_mic_verify", "wifi_aes_block_encrypt",
                 "wifi_aes_block_decrypt", "wifi_aes_cmac",
                 "wifi_wpa_gtk_wrap", "wifi_wpa_gtk_unwrap",
                 "wifi_sae_pt_h2e", "wifi_sae_pwe_h2e",
                 "wifi_sae_pwe_hnp", "wifi_sae_commit",
                 "wifi_sae_commit_validate",
                 "wifi_sae_shared_secret", "wifi_sae_kck_pmk",
                 "wifi_sae_confirm", "wifi_sae_confirm_verify"):
        check(name in syms, f"simbolo {name}")
    check(syms["wifi_wpa_gtk_wrap"] == syms["wifi_wpa_key_wrap"]
          and syms["wifi_wpa_gtk_unwrap"]
          == syms["wifi_wpa_key_unwrap"], "aliases gtk/key wrap")

    # ---- SHA-1 / HMAC-SHA1 ----
    for msg, esperado in (
            (b"abc",
             "a9993e364706816aba3e25717850c26c9cd0d89d"),
            (b"", "da39a3ee5e6b4b0d3255bfef95601890afd80709"),
            (b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomno"
             b"pnopq",
             "84983e441c3bd26ebaae4aa1f95129e5e54670f1")):
        r = a.call("wifi_sha1", put("buf_a", msg or b"\0"),
                   len(msg), a.syms["out_a"])
        check(r == 0 and a.get("out_a", 20).hex() == esperado,
              f"SHA-1 FIPS len={len(msg)}")
    for n in (55, 56, 63, 64, 65, 119, 120, 128, 1000):
        msg = bytes((i * 7 + 1) % 256 for i in range(n))
        a.call("wifi_sha1", put("buf_a", msg), n, a.syms["out_a"])
        check(a.get("out_a", 20) == hashlib.sha1(msg).digest(),
              f"SHA-1 fronteira len={n}")
    for chave, msg, esperado in (
            (b"\x0b" * 20, b"Hi There",
             "b617318655057264e28bc0b6fb378c8ef146be00"),
            (b"Jefe", b"what do ya want for nothing?",
             "effcdf6ae5eb2fa2d27416d5f184df9c259a7c79"),
            (b"\xaa" * 20, b"\xdd" * 50,
             "125d7342b9ac11cd91a39af48aa17b4f63f175d3"),
            (b"\xaa" * 80,
             b"Test Using Larger Than Block-Size Key - Hash Key First",
             "aa4ae5e15272d00e95705637ce8a3b55ed402112")):
        r = a.call("wifi_hmac_sha1", put("buf_a", chave), len(chave),
                   put("buf_b", msg), len(msg), a.syms["out_a"])
        check(r == 0 and a.get("out_a", 20).hex() == esperado,
              "HMAC-SHA1 RFC 2202")

    # ---- PBKDF2 / PMK ----
    for iters, esperado in (
            (1, "0c60c80f961f0e71f3a9b524af6012062fe037a6"),
            (2, "ea6c014dc72d6f8ccd1ed92ace1d41f0d8de8957"),
            (4096, "4b007901b765489abead49d926f721d065a429c1")):
        r = a.call("wifi_pbkdf2_hmac_sha1", put("buf_a", b"password"),
                   8, put("buf_b", b"salt"), 4, iters,
                   a.syms["out_a"], 20)
        check(r == 0 and a.get("out_a", 20).hex() == esperado,
              f"PBKDF2 RFC 6070 c={iters}")
    senha = b"password"
    r = a.call("wifi_wpa2_pmk", put("buf_a", senha), len(senha),
               put("buf_b", b"IEEE"), 4, a.syms["out_a"])
    pmk = a.get("out_a", 32)
    check(r == 0 and pmk.hex() ==
          "f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762"
          "e9710a12e", "PMK WPA2 vetor IEEE")
    pilha = bytes(a.uc.mem_read(a.sp - 8192, 8192))
    check(senha not in pilha,
          "senha nao fica na pilha apos PMK")
    for ssid, pw in ((b"CasaTeste", b"senha-da-casa-123"),
                     (b"X" * 32, b"12345678")):
        a.call("wifi_wpa2_pmk", put("buf_a", pw), len(pw),
               put("buf_b", ssid), len(ssid), a.syms["out_a"])
        check(a.get("out_a", 32) == hashlib.pbkdf2_hmac(
            "sha1", pw, ssid, 4096, 32), f"PMK referencia {ssid[:8]}")
    check(s32(a.call("wifi_wpa2_pmk", put("buf_a", b"curta"), 5,
                     put("buf_b", b"IEEE"), 4,
                     a.syms["out_a"])) == -1,
          "PMK recusa passphrase <8")
    check(s32(a.call("wifi_wpa2_pmk", put("buf_a", b"password"), 8,
                     put("buf_b", b"X" * 33), 33,
                     a.syms["out_a"])) == -1,
          "PMK recusa SSID >32")

    # ---- PMKID / PRF / KDF ----
    aa = bytes.fromhex("0013182c5a01")
    spa = bytes.fromhex("5c3c27a1b2c3")
    a.call("wifi_wpa_pmkid", put("buf_a", pmk), put("buf_b", aa),
           put("buf_c", spa), a.syms["out_a"])
    check(a.get("out_a", 16) == hmac_mod.new(
        pmk, b"PMK Name" + aa + spa, hashlib.sha1).digest()[:16],
        "PMKID referencia")
    for rotulo, dados, n in ((b"Pairwise key expansion",
                              bytes(range(76)), 48),
                             (b"", b"", 20), (b"teste", b"dados", 64)):
        a.call("wifi_wpa_prf_sha1", put("buf_a", pmk), 32,
               put("buf_b", rotulo or b"\0"), len(rotulo),
               put("buf_c", dados or b"\0"), len(dados),
               a.syms["out_a"], n)
        check(a.get("out_a", n) == prf_ref(pmk, rotulo, dados, n),
              f"PRF-SHA1 referencia n={n}")
        a.call("wifi_wpa_kdf_sha256", put("buf_a", pmk), 32,
               put("buf_b", rotulo or b"\0"), len(rotulo),
               put("buf_c", dados or b"\0"), len(dados),
               a.syms["out_a"], n)
        check(a.get("out_a", n) == kdf_ref(pmk, rotulo, dados, n),
              f"KDF-SHA256 referencia n={n}")

    # ---- PTK ----
    anonce = bytes(range(32))
    snonce = bytes(range(32, 64))
    ctx = ptk_context(aa, spa, anonce, snonce)
    for nome, ref in (("wifi_wpa_ptk_sha1",
                       prf_ref(pmk, b"Pairwise key expansion",
                               ctx, 48)),
                      ("wifi_wpa_ptk_sha256",
                       kdf_ref(pmk, b"Pairwise key expansion",
                               ctx, 48))):
        r = a.call(nome, put("buf_a", pmk), put("buf_b", aa),
                   put("buf_c", spa), put("buf_d", anonce),
                   put("buf_e", snonce), a.syms["out_a"], 48)
        check(r == 0 and a.get("out_a", 48) == ref,
              f"{nome} CCMP 48 referencia")
        # trocar AA/SPA e nonces nao muda (min/max)
        a.call(nome, a.syms["buf_a"], a.syms["buf_c"],
               a.syms["buf_b"], a.syms["buf_e"], a.syms["buf_d"],
               a.syms["out_b"], 48)
        check(a.get("out_b", 48) == ref,
              f"{nome} simetrico min/max")
    ptk = prf_ref(pmk, b"Pairwise key expansion", ctx, 48)
    for akm, esperado in ((1, (2, 1, 1)), (2, (2, 1, 1)),
                          (5, (3, 2, 2)), (6, (3, 2, 2)),
                          (8, (3, 2, 2)), (3, (-1, 0, 0)),
                          (24, (-1, 0, 0))):
        check(a.call_regs("wifi_wpa_akm_info", akm) == esperado,
              f"AKM {akm} info {esperado}")
    r = a.call("wifi_wpa_ptk_akm", put("buf_a", pmk),
               put("buf_b", aa), put("buf_c", spa),
               put("buf_d", anonce), put("buf_e", snonce),
               a.syms["out_a"], 48, 2)
    check(r == 0 and a.get("out_a", 48) == ptk,
          "PTK por AKM 2 = PRF-SHA1")
    check(s32(a.call("wifi_wpa_ptk_akm", a.syms["buf_a"],
                     a.syms["buf_b"], a.syms["buf_c"],
                     a.syms["buf_d"], a.syms["buf_e"],
                     a.syms["out_a"], 48, 99)) == -1,
          "PTK AKM desconhecido recusado")
    check(s32(a.call("wifi_wpa_ptk_sha1", a.syms["buf_a"],
                     a.syms["buf_b"], a.syms["buf_c"],
                     a.syms["buf_d"], a.syms["buf_e"],
                     a.syms["out_a"], 15)) == -1,
          "PTK len<16 recusado")

    # ---- AES / CMAC / keywrap ----
    for chave, claro, esperado in (
            (bytes(range(16)),
             bytes.fromhex("00112233445566778899aabbccddeeff"),
             "69c4e0d86a7b0430d8cdb78070b4c55a"),
            (bytes(range(32)),
             bytes.fromhex("00112233445566778899aabbccddeeff"),
             "8ea2b7ca516745bfeafc49904b496089"),
            (bytes(16), bytes(16),
             "66e94bd4ef8a2c3b884cfa59ca342b2e")):
        r = a.call("wifi_aes_block_encrypt", put("buf_a", chave),
                   len(chave), put("buf_b", claro), a.syms["out_a"])
        check(r == 0 and a.get("out_a", 16).hex() == esperado,
              f"AES-{len(chave) * 8} cifrar FIPS 197")
        r = a.call("wifi_aes_block_decrypt", a.syms["buf_a"],
                   len(chave), put("buf_b", bytes.fromhex(esperado)),
                   a.syms["out_a"])
        check(r == 0 and a.get("out_a", 16) == claro,
              f"AES-{len(chave) * 8} decifrar FIPS 197")
        check(aes_encrypt(chave, claro).hex() == esperado
              and aes_decrypt(chave, bytes.fromhex(esperado)) == claro,
              "referencia AES Python confere FIPS 197")
    check(s32(a.call("wifi_aes_block_encrypt",
                     put("buf_a", bytes(24)), 24,
                     put("buf_b", bytes(16)),
                     a.syms["out_a"])) == -1,
          "AES-192 nao suportado (documentado)")
    chave_cmac = bytes.fromhex("2b7e151628aed2a6abf7158809cf4f3c")
    msgs_cmac = (
        (b"", "bb1d6929e95937287fa37d129b756746"),
        (bytes.fromhex("6bc1bee22e409f96e93d7e117393172a"),
         "070a16b46b4d4144f79bdd9dd04a287c"),
        (bytes.fromhex("6bc1bee22e409f96e93d7e117393172a"
                       "ae2d8a571e03ac9c9eb76fac45af8e51"
                       "30c81c46a35ce411"),
         "dfa66747de9ae63030ca32611497c827"),
        (bytes.fromhex("6bc1bee22e409f96e93d7e117393172a"
                       "ae2d8a571e03ac9c9eb76fac45af8e51"
                       "30c81c46a35ce411e5fbc1191a0a52ef"
                       "f69f2445df4f9b17ad2b417be66c3710"),
         "51f0bebf7e3b9d92fc49741779363cfe"))
    for msg, esperado in msgs_cmac:
        r = a.call("wifi_aes_cmac", put("buf_a", chave_cmac), 16,
                   put("buf_b", msg or b"\0"), len(msg),
                   a.syms["out_a"])
        check(r == 0 and a.get("out_a", 16).hex() == esperado
              and cmac_ref(chave_cmac, msg).hex() == esperado,
              f"AES-CMAC RFC 4493 len={len(msg)}")
    for kek, esperado in (
            (bytes(range(16)),
             "1fa68b0a8112b447aef34bd8fb5a7b829d3e862371d2cfe5"),
            (bytes(range(32)),
             "64e8c3f9ce0f5ba263e9777905818a2a93c8191e7d6e8ae7")):
        claro = bytes.fromhex("00112233445566778899aabbccddeeff")
        r = s32(a.call("wifi_wpa_gtk_wrap", put("buf_a", kek),
                       len(kek), put("buf_b", claro), 16,
                       a.syms["out_a"]))
        check(r == 24 and a.get("out_a", 24).hex() == esperado
              and key_wrap_ref(kek, claro).hex() == esperado,
              f"keywrap RFC 3394 KEK-{len(kek) * 8}")
        r = s32(a.call("wifi_wpa_gtk_unwrap", a.syms["buf_a"],
                       len(kek), put("buf_b", bytes.fromhex(esperado)),
                       24, a.syms["out_a"]))
        check(r == 16 and a.get("out_a", 16) == claro,
              f"keyunwrap RFC 3394 KEK-{len(kek) * 8}")
    kek = ptk[16:32]
    for gtk in (bytes(range(16)), bytes(range(32))):
        n = s32(a.call("wifi_wpa_gtk_wrap", put("buf_a", kek), 16,
                       put("buf_b", gtk), len(gtk), a.syms["out_a"]))
        embrulhado = a.get("out_a", n)
        check(n == len(gtk) + 8
              and embrulhado == key_wrap_ref(kek, gtk),
              f"GTK {len(gtk)} wrap referencia")
        r = s32(a.call("wifi_wpa_gtk_unwrap", a.syms["buf_a"], 16,
                       put("buf_b", embrulhado), n, a.syms["out_b"]))
        check(r == len(gtk) and a.get("out_b", len(gtk)) == gtk,
              f"GTK {len(gtk)} unwrap ida-e-volta")
        mau = bytearray(embrulhado)
        mau[-1] ^= 1
        a.put("out_b", b"\xaa" * len(gtk))
        r = s32(a.call("wifi_wpa_gtk_unwrap", a.syms["buf_a"], 16,
                       put("buf_b", bytes(mau)), n, a.syms["out_b"]))
        check(r == -1 and a.get("out_b", len(gtk)) == bytes(len(gtk)),
              f"GTK {len(gtk)} adulterada recusada e saida zerada")
    check(s32(a.call("wifi_wpa_gtk_wrap", put("buf_a", kek), 16,
                     put("buf_b", bytes(15)), 15,
                     a.syms["out_a"])) == -1,
          "keywrap len nao multiplo de 8 recusado")

    # ---- MIC EAPOL ----
    eapol = bytearray(121)
    eapol[0:4] = bytes.fromhex("02030075")
    eapol[4] = 2
    eapol[5:7] = (0x010a).to_bytes(2, "big")
    eapol[17:49] = snonce
    # campo MIC (81..96) a zeros, como quem calcula
    kck = ptk[:16]
    mic_sha1 = hmac_mod.new(kck, bytes(eapol),
                            hashlib.sha1).digest()[:16]
    mic_cmac = cmac_ref(kck, bytes(eapol))
    for desc, esperado in ((2, mic_sha1), (3, mic_cmac)):
        r = a.call("wifi_wpa_mic", put("buf_a", kck), desc,
                   put("buf_b", bytes(eapol)), len(eapol),
                   a.syms["out_a"])
        check(r == 0 and a.get("out_a", 16) == esperado,
              f"MIC descritor {desc} referencia")
        r = a.call("wifi_wpa_mic_verify", a.syms["buf_a"], desc,
                   a.syms["buf_b"], len(eapol),
                   put("buf_c", esperado))
        check(r == 0, f"MIC descritor {desc} verifica")
        mau = bytearray(esperado)
        mau[0] ^= 1
        r = s32(a.call("wifi_wpa_mic_verify", a.syms["buf_a"], desc,
                       a.syms["buf_b"], len(eapol),
                       put("buf_c", bytes(mau))))
        check(r == -1, f"MIC descritor {desc} adulterado recusado")
    check(s32(a.call("wifi_wpa_mic", put("buf_a", kck), 1,
                     put("buf_b", bytes(eapol)), len(eapol),
                     a.syms["out_a"])) == -1,
          "MIC descritor 1 (TKIP/MD5) nao suportado")

    # ---- SAE H2E: PT e PWE ----
    mac_a = bytes.fromhex("0013182c5a01")
    mac_b = bytes.fromhex("5c3c27a1b2c3")
    senha_sae = b"senha-do-wifi-2027"
    ssid = b"CasaTeste"
    pt_ref = sae_pt_ref(senha_sae, b"", ssid)
    r = a.call("wifi_sae_pt_h2e", put("buf_a", senha_sae),
               len(senha_sae), 0, 0, put("buf_b", ssid), len(ssid),
               a.syms["out_a"])
    pt = a.get("out_a", 64)
    check(r == 0 and pt == pt_bytes(pt_ref),
          "SAE PT H2E/SSWU referencia")
    pilha = bytes(a.uc.mem_read(a.sp - 8192, 8192))
    check(senha_sae not in pilha,
          "senha nao fica na pilha apos PT H2E")
    pt_id_ref = sae_pt_ref(senha_sae, b"telemovel", ssid)
    a.call("wifi_sae_pt_h2e", put("buf_a", senha_sae), len(senha_sae),
           put("buf_c", b"telemovel"), 9, put("buf_b", ssid),
           len(ssid), a.syms["out_a"])
    check(a.get("out_a", 64) == pt_bytes(pt_id_ref)
          and a.get("out_a", 64) != pt,
          "SAE PT com identificador referencia")
    pwe_ref = sae_pwe_h2e_ref(pt_ref, mac_a, mac_b)
    r = a.call("wifi_sae_pwe_h2e", put("buf_a", pt),
               put("buf_b", mac_a), put("buf_c", mac_b),
               a.syms["out_a"])
    pwe = a.get("out_a", 64)
    check(r == 0 and pwe == pt_bytes(pwe_ref),
          "SAE PWE H2E referencia")
    a.call("wifi_sae_pwe_h2e", a.syms["buf_a"], a.syms["buf_c"],
           a.syms["buf_b"], a.syms["out_b"])
    check(a.get("out_b", 64) == pwe, "SAE PWE H2E MACs trocados")
    check(s32(a.call("wifi_sae_pwe_h2e",
                     put("buf_a", bytes(64)), put("buf_b", mac_a),
                     put("buf_c", mac_b), a.syms["out_a"])) == -1,
          "SAE PWE recusa PT fora da curva")

    # ---- SAE hunting-and-pecking ----
    pwe_hnp_ref, contador = sae_pwe_hnp_ref(senha_sae, b"",
                                            mac_a, mac_b)
    r = a.call("wifi_sae_pwe_hnp", put("buf_a", senha_sae),
               len(senha_sae), 0, 0, put("buf_b", mac_a),
               put("buf_c", mac_b), a.syms["out_a"])
    check(r == 0 and a.get("out_a", 64) == pt_bytes(pwe_hnp_ref),
          f"SAE PWE hunting-and-pecking referencia "
          f"(contador {contador})")
    a.call("wifi_sae_pwe_hnp", a.syms["buf_a"], len(senha_sae), 0, 0,
           a.syms["buf_c"], a.syms["buf_b"], a.syms["out_b"])
    check(a.get("out_b", 64) == a.get("out_a", 64),
          "SAE PWE H&P MACs trocados")

    # ---- SAE commit/confirm dos dois lados ----
    rand_a = int.from_bytes(hashlib.sha256(b"rand-a").digest(),
                            "big") % (ORDER - 2) + 1
    mask_a = int.from_bytes(hashlib.sha256(b"mask-a").digest(),
                            "big") % (ORDER - 2) + 1
    rand_b = int.from_bytes(hashlib.sha256(b"rand-b").digest(),
                            "big") % (ORDER - 2) + 1
    mask_b = int.from_bytes(hashlib.sha256(b"mask-b").digest(),
                            "big") % (ORDER - 2) + 1
    commits = {}
    for lado, rand, mask in (("a", rand_a, mask_a),
                             ("b", rand_b, mask_b)):
        r = a.call("wifi_sae_commit", put("buf_a", pwe),
                   put("buf_b", rand.to_bytes(32, "big")),
                   put("buf_c", mask.to_bytes(32, "big")),
                   a.syms["out_a"], a.syms["out_b"])
        scalar = int.from_bytes(a.get("out_a", 32), "big")
        elem = bytes_pt(a.get("out_b", 64))
        ref_scalar, ref_elem = sae_commit_ref(pwe_ref, rand, mask)
        check(r == 0 and scalar == ref_scalar and elem == ref_elem,
              f"SAE commit lado {lado} referencia")
        commits[lado] = (scalar, elem)
    scalar_a, elem_a = commits["a"]
    scalar_b, elem_b = commits["b"]
    r = a.call("wifi_sae_commit_validate",
               put("buf_a", scalar_a.to_bytes(32, "big")),
               put("buf_b", pt_bytes(elem_a)),
               put("buf_c", scalar_b.to_bytes(32, "big")),
               put("buf_d", pt_bytes(elem_b)))
    check(r == 0, "SAE commit do par valida")
    r = s32(a.call("wifi_sae_commit_validate",
                   a.syms["buf_a"], a.syms["buf_b"],
                   a.syms["buf_a"], a.syms["buf_b"]))
    check(r == -1, "SAE commit reflectido recusado")
    for mau_scalar, msg in ((1, "scalar=1"), (0, "scalar=0"),
                            (ORDER, "scalar=r")):
        r = s32(a.call(
            "wifi_sae_commit_validate", a.syms["buf_a"],
            a.syms["buf_b"],
            put("buf_c", mau_scalar.to_bytes(32, "big")),
            a.syms["buf_d"]))
        check(r == -1, f"SAE commit {msg} recusado")
    r = s32(a.call("wifi_sae_commit_validate", a.syms["buf_a"],
                   a.syms["buf_b"],
                   put("buf_c", scalar_b.to_bytes(32, "big")),
                   put("buf_d", bytes(64))))
    check(r == -1, "SAE element fora da curva recusado")
    check(s32(a.call("wifi_sae_commit", put("buf_a", pwe),
                     put("buf_b", bytes(32)),
                     put("buf_c", mask_a.to_bytes(32, "big")),
                     a.syms["out_a"], a.syms["out_b"])) == -1,
          "SAE commit rand=0 recusado")
    check(s32(a.call(
        "wifi_sae_commit", put("buf_a", pwe),
        put("buf_b", (1).to_bytes(32, "big")),
        put("buf_c", (ORDER - 1).to_bytes(32, "big")),
        a.syms["out_a"], a.syms["out_b"])) == -1,
        "SAE commit scalar<=1 recusado (sortear outra vez)")

    kx = {}
    for lado, rand, peer_s, peer_e in (
            ("a", rand_a, scalar_b, elem_b),
            ("b", rand_b, scalar_a, elem_a)):
        r = a.call("wifi_sae_shared_secret", put("buf_a", pwe),
                   put("buf_b", rand.to_bytes(32, "big")),
                   put("buf_c", peer_s.to_bytes(32, "big")),
                   put("buf_d", pt_bytes(peer_e)), a.syms["out_a"])
        kx[lado] = a.get("out_a", 32)
        check(r == 0 and kx[lado] == sae_shared_ref(
            pwe_ref, rand, peer_s, peer_e),
            f"SAE segredo partilhado lado {lado} referencia")
    check(kx["a"] == kx["b"], "SAE os dois lados chegam ao mesmo K")
    kck_ref, pmk_sae_ref, pmkid_ref = sae_kck_pmk_ref(
        kx["a"], scalar_a, scalar_b)
    r = a.call("wifi_sae_kck_pmk", put("buf_a", kx["a"]),
               put("buf_b", scalar_a.to_bytes(32, "big")),
               put("buf_c", scalar_b.to_bytes(32, "big")),
               a.syms["out_a"], a.syms["out_b"], a.syms["out_c"])
    check(r == 0 and a.get("out_a", 32) == kck_ref
          and a.get("out_b", 32) == pmk_sae_ref
          and a.get("out_c", 16) == pmkid_ref,
          "SAE KCK/PMK/PMKID referencia")
    # PMK do SAE alimenta o PTK SHA-256 (AKM 8)
    ctx_sae = ptk_context(mac_a, mac_b, anonce, snonce)
    a.call("wifi_wpa_ptk_akm", put("buf_a", pmk_sae_ref),
           put("buf_b", mac_a), put("buf_c", mac_b),
           put("buf_d", anonce), put("buf_e", snonce),
           a.syms["out_a"], 48, 8)
    check(a.get("out_a", 48) == kdf_ref(
        pmk_sae_ref, b"Pairwise key expansion", ctx_sae, 48),
        "PTK AKM 8 a partir da PMK SAE")
    confirms = {}
    for lado, own_s, own_e, peer_s, peer_e in (
            ("a", scalar_a, elem_a, scalar_b, elem_b),
            ("b", scalar_b, elem_b, scalar_a, elem_a)):
        r = a.call("wifi_sae_confirm", put("buf_a", kck_ref), 1,
                   put("buf_b", own_s.to_bytes(32, "big")),
                   put("buf_c", pt_bytes(own_e)),
                   put("buf_d", peer_s.to_bytes(32, "big")),
                   put("buf_e", pt_bytes(peer_e)), a.syms["out_a"])
        confirms[lado] = a.get("out_a", 32)
        check(r == 0 and confirms[lado] == sae_confirm_ref(
            kck_ref, 1, own_s, own_e, peer_s, peer_e),
            f"SAE confirm lado {lado} referencia")
    # cada lado verifica o confirm do outro (ordem trocada)
    r = a.call("wifi_sae_confirm_verify", put("buf_a", kck_ref), 1,
               put("buf_b", scalar_b.to_bytes(32, "big")),
               put("buf_c", pt_bytes(elem_b)),
               put("buf_d", scalar_a.to_bytes(32, "big")),
               put("buf_e", pt_bytes(elem_a)),
               a.syms["out_a"], put("buf_f", confirms["b"]))
    check(r == 0, "SAE confirm do par verifica")
    mau = bytearray(confirms["b"])
    mau[0] ^= 1
    r = s32(a.call("wifi_sae_confirm_verify", a.syms["buf_a"], 1,
                   a.syms["buf_b"], a.syms["buf_c"], a.syms["buf_d"],
                   a.syms["buf_e"], a.syms["out_a"],
                   put("buf_f", bytes(mau))))
    check(r == -1, "SAE confirm adulterado recusado")
    check(s32(a.call("wifi_sae_confirm", put("buf_a", kck_ref), 0,
                     put("buf_b", scalar_a.to_bytes(32, "big")),
                     put("buf_c", pt_bytes(elem_a)),
                     put("buf_d", scalar_b.to_bytes(32, "big")),
                     put("buf_e", pt_bytes(elem_b)),
                     a.syms["out_a"])) == -1,
          "SAE send-confirm=0 recusado")
    # senha errada -> PWE diferente -> K/confirm nao batem
    pt_mau = sae_pt_ref(b"senha-errada-123", b"", ssid)
    pwe_mau = sae_pwe_h2e_ref(pt_mau, mac_a, mac_b)
    scalar_mau, elem_mau = sae_commit_ref(pwe_mau, rand_b, mask_b)
    kx_mau = sae_shared_ref(pwe_mau, rand_b, scalar_a, elem_a)
    check(kx_mau != kx["a"],
          "SAE senha errada da segredo diferente")

    # ---- casos limite extra ----
    a.call("wifi_pbkdf2_hmac_sha1", put("buf_a", b"senha-longa"),
           11, put("buf_b", b"salt"), 4, 100, a.syms["out_a"], 128)
    check(a.get("out_a", 128) == hashlib.pbkdf2_hmac(
        "sha1", b"senha-longa", b"salt", 100, 128),
        "PBKDF2 saida 128 (varios blocos)")
    chave256 = bytes(range(32))
    msg_cmac = bytes(range(100))
    a.call("wifi_aes_cmac", put("buf_a", chave256), 32,
           put("buf_b", msg_cmac), len(msg_cmac), a.syms["out_a"])
    check(a.get("out_a", 16) == cmac_ref(chave256, msg_cmac),
          "AES-256-CMAC referencia")
    check(s32(a.call("wifi_wpa_gtk_unwrap",
                     put("buf_a", bytes(24)), 24,
                     put("buf_b", bytes(24)), 24,
                     a.syms["out_a"])) == -1,
          "keyunwrap KEK-192 nao suportada")
    pwe_id_ref, _ = sae_pwe_hnp_ref(senha_sae, b"telemovel",
                                    mac_a, mac_b)
    a.call("wifi_sae_pwe_hnp", put("buf_a", senha_sae),
           len(senha_sae), put("buf_c", b"telemovel"), 9,
           put("buf_b", mac_a), put("buf_d", mac_b),
           a.syms["out_a"])
    check(a.get("out_a", 64) == pt_bytes(pwe_id_ref),
          "SAE PWE H&P com identificador referencia")
    r = a.call("wifi_sae_kck_pmk", put("buf_a", kx["a"]),
               put("buf_b", scalar_a.to_bytes(32, "big")),
               put("buf_c", scalar_b.to_bytes(32, "big")),
               a.syms["out_a"], a.syms["out_b"], 0)
    check(r == 0 and a.get("out_a", 32) == kck_ref
          and a.get("out_b", 32) == pmk_sae_ref,
          "SAE KCK/PMK com PMKID NULL")
    check(s32(a.call("wifi_sae_pt_h2e", put("buf_a", senha_sae),
                     len(senha_sae), 0, 0, put("buf_b", ssid), 0,
                     a.syms["out_a"])) == -1,
          "SAE PT SSID vazio recusado")
    check(s32(a.call("wifi_wpa_mic_verify", put("buf_a", kck), 2,
                     put("buf_b", bytes(eapol)), len(eapol),
                     0)) == -1,
          "MIC verify esperado NULL recusado")


    print()
    if FAILS:
        print(f"FALHOU: {len(FAILS)}")
        for msg in FAILS:
            print(" -", msg)
        return 1
    print("Wi-Fi WPA2/WPA3 (wifi_wpa.S): TODOS OK "
          "(isolado, sem driver/Pi real)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
