#!/usr/bin/env python3
"""Provas de tls_crypto.S no Unicorn (vetores NIST/RFC).

SHA-256/384/512 incrementais e one-shot (hashlib + NIST),
HMAC/HKDF (RFC 4231/5869), AES-128/256-GCM (vetores
McGrew-Viega/NIST SP 800-38D), P-256/P-384 ECDH e ECDSA
(referencia EC em Python + gerador), RSA PKCS#1 v1.5 e PSS
2048/3072/4096 (assinaturas geradas com Node crypto sobre
mensagem fixa, embutidas abaixo) e Ed25519 (RFC 8032 +
referencia de assinatura em Python).

Uso: python3 tools/test_tls_crypto.py
Requer: clang, ld.lld, unicorn.
"""
import hashlib
import hmac as hmac_mod
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
MEM = 0x400000
SENTINEL = BASE + MEM - 0x1000
FAILS = []

STUBS = """
.section .bss,"aw",@nobits
.align 4
buf1: .space 8192
buf2: .space 8192
buf3: .space 8192
out_buf: .space 8192
tag_buf: .space 64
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
        with open(os.path.join(ROOT, "tls_crypto.S")) as g:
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
        self.uc.emu_start(self.syms[name], SENTINEL, count=500000000)
        return self.uc.reg_read(C.UC_ARM64_REG_X0) & 0xFFFFFFFF

    def put(self, sym, data):
        self.uc.mem_write(self.syms[sym], data)
        return self.syms[sym]

    def get(self, sym, n):
        return bytes(self.uc.mem_read(self.syms[sym], n))


# ---------- referencias Python ----------
CURVES = {
    "p256": dict(
        p=int("ffffffff00000001000000000000000000000000"
              "ffffffffffffffffffffffff", 16),
        b=int("5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63b"
              "ce3c3e27d2604b", 16),
        gx=int("6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4"
               "a13945d898c296", 16),
        gy=int("4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececb"
               "b6406837bf51f5", 16),
        n=int("ffffffff00000000ffffffffffffffffbce6faada7179e84f3b"
              "9cac2fc632551", 16), coord=32),
    "p384": dict(
        p=int("ffffffffffffffffffffffffffffffffffffffffffffffff"
              "fffffffffffffffeffffffff0000000000000000ffffffff", 16),
        b=int("b3312fa7e23ee7e4988e056be3f82d19181d9c6efe81411203"
              "14088f5013875ac656398d8a2ed19d2a85c8edd3ec2aef", 16),
        gx=int("aa87ca22be8b05378eb1c71ef320ad746e1d3b628ba79b9859"
               "f741e082542a385502f25dbf55296c3a545e3872760ab7", 16),
        gy=int("3617de4a96262c6f5d9e98bf9292dc29f8f41dbd289a147ce"
               "9da3113b5f0b8c00a60b1ce1d7e819d7a431d7c90ea0e5f", 16),
        n=int("ffffffffffffffffffffffffffffffffffffffffffffffff"
              "c7634d81f4372ddf581a0db248b0a77aecec196accc52973", 16),
        coord=48),
}


def ec_mul(c, k, P):
    p = c["p"]

    def add(P, Q):
        if P is None:
            return Q
        if Q is None:
            return P
        x1, y1 = P
        x2, y2 = Q
        if x1 == x2 and (y1 + y2) % p == 0:
            return None
        if P == Q:
            l = (3 * x1 * x1 - 3) * pow(2 * y1, p - 2, p) % p
        else:
            l = (y2 - y1) * pow(x2 - x1, p - 2, p) % p
        x3 = (l * l - x1 - x2) % p
        return x3, (l * (x1 - x3) - y1) % p

    R = None
    for i in range(k.bit_length() - 1, -1, -1):
        R = add(R, R)
        if (k >> i) & 1:
            R = add(R, P)
    return R


def ec_pub(c, d):
    Q = ec_mul(c, d, (c["gx"], c["gy"]))
    return (b"\x04" + Q[0].to_bytes(c["coord"], "big") +
            Q[1].to_bytes(c["coord"], "big"))


def ecdsa_sign(c, d, digest, k):
    e = int.from_bytes(digest[:c["coord"]], "big")
    R = ec_mul(c, k, (c["gx"], c["gy"]))
    r = R[0] % c["n"]
    s = pow(k, c["n"] - 2, c["n"]) * (e + r * d) % c["n"]
    return r, s


def der_int(v):
    b = v.to_bytes(max(1, (v.bit_length() + 7) // 8), "big")
    if b[0] & 0x80:
        b = b"\x00" + b
    return b"\x02" + bytes([len(b)]) + b


def ed25519_sign(seed, msg):
    h = hashlib.sha512(seed).digest()
    a = int.from_bytes(h[:32], "little")
    a &= (1 << 254) - 8
    a |= 1 << 254
    q = 2**255 - 19
    d = -121665 * pow(121666, q - 2, q) % q
    By = 4 * pow(5, q - 2, q) % q
    xx = (By * By - 1) * pow(d * By * By + 1, q - 2, q) % q
    Bx = pow(xx, (q + 3) // 8, q)
    if (Bx * Bx - xx) % q:
        Bx = Bx * pow(2, (q - 1) // 4, q) % q
    if Bx & 1:
        Bx = q - Bx

    def add(P, Q):
        x1, y1 = P
        x2, y2 = Q
        t = d * x1 * x2 * y1 * y2 % q
        return ((x1 * y2 + x2 * y1) * pow(1 + t, q - 2, q) % q,
                (y1 * y2 + x1 * x2) * pow(1 - t, q - 2, q) % q)

    def mul(k, P):
        R = (0, 1)
        for i in range(k.bit_length() - 1, -1, -1):
            R = add(R, R)
            if (k >> i) & 1:
                R = add(R, P)
        return R

    def enc(P):
        b = bytearray(P[1].to_bytes(32, "little"))
        if P[0] & 1:
            b[31] |= 0x80
        return bytes(b)

    A = mul(a, (Bx, By))
    pub = enc(A)
    r = int.from_bytes(hashlib.sha512(h[32:] + msg).digest(),
                       "little")
    L = 2**252 + 27742317777372353535851937790883648493
    R = mul(r % L, (Bx, By))
    k = int.from_bytes(hashlib.sha512(enc(R) + pub + msg).digest(),
                       "little")
    S = (r + k * a) % L
    return pub, enc(R) + S.to_bytes(32, "little")


def hkdf_ref(h, salt, ikm, info, length):
    prk = hmac_mod.new(salt, ikm, h).digest()
    out, t, i = b"", b"", 1
    while len(out) < length:
        t = hmac_mod.new(prk, t + info + bytes([i]), h).digest()
        out += t
        i += 1
    return out[:length]


# ---------- testes ----------
def test_hash(a):
    S = a.syms
    for nome, h, ln in (("tls_sha256", hashlib.sha256, 32),
                        ("tls_sha384", hashlib.sha384, 48),
                        ("tls_sha512", hashlib.sha512, 64)):
        for n in (0, 3, 55, 56, 63, 64, 65, 111, 112, 127, 128,
                  129, 1000):
            m = bytes((i * 13 + 7) & 0xFF for i in range(n))
            a.put("buf1", m)
            a.call(nome, S["buf1"], n, S["out_buf"])
            check(a.get("out_buf", ln) == h(m).digest(),
                  f"{nome} len={n} = hashlib")
    a.put("buf1", b"abc")
    a.call("tls_sha384", S["buf1"], 3, S["out_buf"])
    check(a.get("out_buf", 48).hex() ==
          "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a"
          "43ff5bed8086072ba1e7cc2358baeca134c825a7",
          "SHA-384('abc') vetor NIST")
    # incremental em pedacos irregulares
    m = bytes(range(256)) * 3
    a.put("buf1", m)
    for nome, h, ln in (("sha256", hashlib.sha256, 32),
                        ("sha384", hashlib.sha384, 48),
                        ("sha512", hashlib.sha512, 64)):
        a.call(f"tls_{nome}_init", S["buf2"])
        off, passo = 0, 1
        while off < len(m):
            take = min(passo, len(m) - off)
            a.call(f"tls_{nome}_update", S["buf2"],
                   S["buf1"] + off, take)
            off += take
            passo = passo % 97 + 1
        a.call(f"tls_{nome}_final", S["buf2"], S["out_buf"])
        check(a.get("out_buf", ln) == h(m).digest(),
              f"{nome} incremental = hashlib")
    # HMAC
    a.put("buf1", b"\x0b" * 20)
    a.put("buf2", b"Hi There")
    a.call("tls_hmac_sha256", S["buf1"], 20, S["buf2"], 8,
           S["out_buf"])
    check(a.get("out_buf", 32).hex() ==
          "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376"
          "c2e32cff7", "HMAC-SHA256 RFC 4231/1")
    for nome, h, ln in (("tls_hmac_sha256", hashlib.sha256, 32),
                        ("tls_hmac_sha384", hashlib.sha384, 48)):
        for klen in (0, 20, 64, 100, 200):
            key = bytes((i * 7 + 1) & 0xFF for i in range(klen))
            msg = b"mensagem de teste " * 10
            a.put("buf1", key)
            a.put("buf2", msg)
            a.call(nome, S["buf1"], klen, S["buf2"], len(msg),
                   S["out_buf"])
            check(a.get("out_buf", ln) ==
                  hmac_mod.new(key, msg, h).digest(),
                  f"{nome} klen={klen} = hmac")
    # HKDF
    salt = bytes.fromhex("000102030405060708090a0b0c")
    ikm, info = b"\x0b" * 22, bytes.fromhex("f0f1f2f3f4f5f6f7f8f9")
    a.put("buf1", salt)
    a.put("buf2", ikm)
    a.put("buf3", info)
    r = a.call("tls_hkdf_sha256", S["buf1"], len(salt), S["buf2"],
               len(ikm), S["buf3"], len(info), S["out_buf"], 42)
    check(r == 0 and a.get("out_buf", 42).hex() ==
          "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d"
          "56ecc4c5bf34007208d5b887185865", "HKDF-SHA256 RFC 5869/1")
    r = a.call("tls_hkdf_sha384", S["buf1"], len(salt), S["buf2"],
               len(ikm), S["buf3"], len(info), S["out_buf"], 100)
    check(r == 0 and a.get("out_buf", 100) ==
          hkdf_ref(hashlib.sha384, salt, ikm, info, 100),
          "HKDF-SHA384 = referencia")
    r = a.call("tls_hkdf_sha384", 0, 0, S["buf2"], len(ikm),
               S["buf3"], len(info), S["out_buf"], 48)
    check(r == 0 and a.get("out_buf", 48) ==
          hkdf_ref(hashlib.sha384, bytes(48), ikm, info, 48),
          "HKDF salt vazio = zeros")
    r = a.call("tls_hkdf_sha256", S["buf1"], len(salt), S["buf2"],
               len(ikm), S["buf3"], 513, S["out_buf"], 32)
    check(r == 0xFFFFFFFF, "HKDF info>512 recusado")
    r = a.call("tls_hkdf_sha256", S["buf1"], len(salt), S["buf2"],
               len(ikm), S["buf3"], len(info), S["out_buf"], 8161)
    check(r == 0xFFFFFFFF, "HKDF saida>255*hlen recusada")


def test_aes_gcm(a):
    S = a.syms
    casos = [
        ("aes128_gcm", bytes(16), bytes(12), b"", b"", "",
         "58e2fccefa7e3061367f1d57a4e7455a"),
        ("aes128_gcm", bytes(16), bytes(12), b"", bytes(16),
         "0388dace60b6a392f328c2b971b2fe78",
         "ab6e47d42cec13bdf53a67b21257bddf"),
        ("aes256_gcm", bytes(32), bytes(12), b"", bytes(16),
         "cea7403d4d606b6e074ec5d3baf39d18",
         "d0d1c8a799996bf0265b98b5d48ab919"),
    ]
    k = bytes.fromhex("feffe9928665731c6d6a8f9467308308")
    iv = bytes.fromhex("cafebabefacedbaddecaf888")
    pt = bytes.fromhex(
        "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d"
        "8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657"
        "ba637b39")
    aad = bytes.fromhex("feedfacedeadbeeffeedfacedeadbeefabaddad2")
    casos.append(("aes128_gcm", k, iv, aad, pt,
                  "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e03"
                  "5c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba"
                  "30b396a0aac973d58e091",
                  "5bc94fbc3221a5db94fae95ae7121a47"))
    casos.append(("aes256_gcm", k + k, iv, aad, pt,
                  "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c975"
                  "98a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61"
                  "e6393ba7a0abcc9f662",
                  "76fc6ece0f4e1768cddf8853bb2d551b"))
    for nome, key, nonce, aad, pt, ct_hex, tag_hex in casos:
        a.put("buf1", key)
        a.put("buf2", nonce)
        a.put("buf3", aad + pt)
        r = a.call(nome + "_seal", S["buf1"], S["buf2"], S["buf3"],
                   len(aad), S["buf3"] + len(aad), len(pt),
                   S["out_buf"], S["tag_buf"])
        check(r == 0 and a.get("out_buf", len(pt)).hex() == ct_hex
              and a.get("tag_buf", 16).hex() == tag_hex,
              f"{nome} vetor NIST/McGrew (len={len(pt)})")
        ct, tag = a.get("out_buf", len(pt)), a.get("tag_buf", 16)
        a.put("buf3", aad + ct)
        a.put("tag_buf", tag)
        r = a.call(nome + "_open", S["buf1"], S["buf2"], S["buf3"],
                   len(aad), S["buf3"] + len(aad), len(pt),
                   S["out_buf"], S["tag_buf"])
        check(r == 0 and a.get("out_buf", len(pt)) == pt,
              f"{nome} abrir")
        a.put("tag_buf", bytes([tag[0] ^ 1]) + tag[1:])
        a.put("out_buf", b"Z" * max(1, len(pt)))
        r = a.call(nome + "_open", S["buf1"], S["buf2"], S["buf3"],
                   len(aad), S["buf3"] + len(aad), len(pt),
                   S["out_buf"], S["tag_buf"])
        check(r == 0xFFFFFFFF and
              a.get("out_buf", max(1, len(pt))) ==
              b"Z" * max(1, len(pt)),
              f"{nome} tag errada recusa sem escrever")
    # roundtrip varios tamanhos + in-place
    for nome, klen in (("aes128_gcm", 16), ("aes256_gcm", 32)):
        key = bytes((i * 3 + 1) & 0xFF for i in range(klen))
        nonce = bytes(range(12))
        for alen, plen in ((0, 0), (1, 1), (13, 15), (16, 16),
                           (17, 31), (100, 255), (0, 1024)):
            aad = bytes((i * 5) & 0xFF for i in range(alen))
            pt = bytes((i * 11 + 2) & 0xFF for i in range(plen))
            a.put("buf1", key)
            a.put("buf2", nonce)
            a.put("buf3", aad + pt)
            a.call(nome + "_seal", S["buf1"], S["buf2"], S["buf3"],
                   alen, S["buf3"] + alen, plen, S["buf3"] + alen,
                   S["tag_buf"])
            ct = a.get("buf3", alen + plen)[alen:]
            tag = a.get("tag_buf", 16)
            check(plen == 0 or ct != pt,
                  f"{nome} in-place cifra aad={alen} len={plen}")
            a.call(nome + "_open", S["buf1"], S["buf2"], S["buf3"],
                   alen, S["buf3"] + alen, plen, S["buf3"] + alen,
                   S["tag_buf"])
            check(a.get("buf3", alen + plen)[alen:] == pt,
                  f"{nome} roundtrip aad={alen} len={plen}")


def test_ec(a):
    S = a.syms
    for nome, c in CURVES.items():
        coord = c["coord"]
        for d in (1, 2, 3, 12345):
            a.put("buf1", d.to_bytes(coord, "big"))
            r = a.call(f"{nome}_public", S["buf1"], S["out_buf"])
            check(r == 0 and
                  a.get("out_buf", 1 + 2 * coord) == ec_pub(c, d),
                  f"{nome}_public d={d} = referencia")
        da = int.from_bytes(bytes(range(1, coord + 1)), "big")
        db = int.from_bytes(bytes(range(coord + 1, 2 * coord + 1)),
                            "big")
        pa, pb = ec_pub(c, da), ec_pub(c, db)
        a.put("buf1", da.to_bytes(coord, "big"))
        a.put("buf2", pb)
        r = a.call(f"{nome}_ecdh", S["buf1"], S["buf2"], S["out_buf"])
        seg = a.get("out_buf", coord)
        esperado = ec_mul(c, da, ec_mul(c, db,
                                        (c["gx"], c["gy"])))[0]
        check(r == 0 and seg == esperado.to_bytes(coord, "big"),
              f"{nome}_ecdh = referencia")
        a.put("buf1", db.to_bytes(coord, "big"))
        a.put("buf2", pa)
        a.call(f"{nome}_ecdh", S["buf1"], S["buf2"], S["out_buf"])
        check(a.get("out_buf", coord) == seg,
              f"{nome}_ecdh simetrico")
        mau = bytearray(pb)
        mau[10] ^= 1
        a.put("buf1", da.to_bytes(coord, "big"))
        a.put("buf2", bytes(mau))
        check(a.call(f"{nome}_ecdh", S["buf1"], S["buf2"],
                     S["out_buf"]) == 0xFFFFFFFF,
              f"{nome}_ecdh par fora da curva recusado")
        mau[0] = 3
        a.put("buf2", bytes(mau))
        check(a.call(f"{nome}_ecdh", S["buf1"], S["buf2"],
                     S["out_buf"]) == 0xFFFFFFFF,
              f"{nome}_ecdh prefixo != 04 recusado")
        for d in (0, c["n"]):
            a.put("buf1", d.to_bytes(coord, "big"))
            check(a.call(f"{nome}_public", S["buf1"],
                         S["out_buf"]) == 0xFFFFFFFF,
                  f"{nome}_public priv fora de [1,n) recusada")
        # ECDSA
        dig = hashlib.sha384(b"sample").digest()
        r_, s_ = ecdsa_sign(c, da, dig, 987654321)
        a.put("buf1", pa)
        a.put("buf2", dig)
        a.put("buf3", r_.to_bytes(coord, "big") +
              s_.to_bytes(coord, "big"))
        check(a.call(f"ecdsa_{nome}_verify", S["buf1"], S["buf2"],
                     len(dig), S["buf3"],
                     S["buf3"] + coord) == 0,
              f"ecdsa_{nome}_verify aceita")
        der_body = der_int(r_) + der_int(s_)
        der = b"\x30" + bytes([len(der_body)]) + der_body
        a.put("buf3", der)
        check(a.call(f"ecdsa_{nome}_verify_der", S["buf1"],
                     S["buf2"], len(dig), S["buf3"],
                     len(der)) == 0,
              f"ecdsa_{nome}_verify_der aceita")
        a.put("buf3", der + b"\x00")
        check(a.call(f"ecdsa_{nome}_verify_der", S["buf1"],
                     S["buf2"], len(dig), S["buf3"],
                     len(der) + 1) == 0xFFFFFFFF,
              f"ecdsa_{nome}_verify_der lixo no fim recusado")
        a.put("buf3", (r_ ^ 1).to_bytes(coord, "big") +
              s_.to_bytes(coord, "big"))
        check(a.call(f"ecdsa_{nome}_verify", S["buf1"], S["buf2"],
                     len(dig), S["buf3"],
                     S["buf3"] + coord) == 0xFFFFFFFF,
              f"ecdsa_{nome}_verify r adulterado recusado")
        for rr, ss in ((0, s_), (r_, 0), (c["n"], s_)):
            a.put("buf3", rr.to_bytes(coord, "big") +
                  ss.to_bytes(coord, "big"))
            check(a.call(f"ecdsa_{nome}_verify", S["buf1"],
                         S["buf2"], len(dig), S["buf3"],
                         S["buf3"] + coord) == 0xFFFFFFFF,
                  f"ecdsa_{nome}_verify r/s fora do intervalo")
        # digest maior que a ordem (truncar a esquerda)
        dig512 = hashlib.sha512(b"outra").digest()
        r_, s_ = ecdsa_sign(c, da, dig512, 13579)
        a.put("buf2", dig512)
        a.put("buf3", r_.to_bytes(coord, "big") +
              s_.to_bytes(coord, "big"))
        check(a.call(f"ecdsa_{nome}_verify", S["buf1"], S["buf2"],
                     len(dig512), S["buf3"],
                     S["buf3"] + coord) == 0,
              f"ecdsa_{nome}_verify digest SHA-512 truncado")


# Chaves/assinaturas geradas com Node crypto (generateKeyPairSync
# rsa, sign pkcs1/pss salt=hash, mgf1=hash) sobre a mensagem
# "PiOS-ASM TLS v0.10 rsa verify". So material publico.
RSA_MSG = b"PiOS-ASM TLS v0.10 rsa verify"
RSA_VECTORS = {
    2048: {"n": "a7dca2cba842456834ab37755fb9d6cc31aa63cfc3bec30d082a31d8d359602f37a5cd6887126e1385c46c22daa2247c4497d883f9663317536f3a219b834710510c3853a01580737baab490ec30b7eae74f93ea007e742be6f9f62ec25fd9427fc08f2f70b0ce5b1c98ea5530192fa6893bb4945b876a569a8e0c442e5e750e650b2bca3f13bfb001e06bd2a38527d74cefbb8fa7b21920dceb52fb8f1b85ed4d42539fc5fa78190c59492d3cd7257a80a38bd1a29655f6125337b8395cc75d1d4632de102b1d457e9a10db6f2d22b01a42faf8ac72c5e3b22c30a56c45665d6c16b17599daff3c43852e770ae5a67496c8c2793f9e9154d065b2a5ddf10ddf",
           "e": "010001", "sigs": {
               ("pkcs1", "sha256"): "82a260ecaa7726a7529b9b4e03ec5df1c854e55d79162bc8688c8497fa18c8cc15ed25e053bc24aa84f588e65f94dfd69a6cab545e7a79685617ecdbc7b0bf83eb55430226e30fa0a46cc23fd3d16da778e416b94d500a3ae3d5fa45897ac0ae3a20b3aee03cf924aeec774c5a5d6129557adad7d9e589cbc73cc88977b2cebeb6197f3b6f46868f4abe7aa37cad4a24f6c4f3553fa4e87fb230bbf19494ab01e4d0f86f8c81cb3b3fc4372e3575d40150c722f9a2403d454917f63dc75b893df143a05e55edc9e0ba294a5573360bd5cb23633c505569a57bf9b9ae244da50ebd2824dbbdae637646f73c3745ab805c4d4a61538e8e0bedd9195971a308a885",
               ("pkcs1", "sha384"): "94b3a96050c73ce923cfe490052a18b319f652c67bdf9c2f0c45a8009ebbfe388b3610456f319462a8ca822dbb165308c8ad5f8d9581f2f28df2d6ca0258df127f46b5a3368704215141c40e038d373afdfb443c1d50149414e415319a73fda133cab6f96c178c7b9cd07ae250b3b5b7bb401e0610e531aedb420cc0842304d0e46d18a65a3ba396328e508b8e0b1142ad8caf40e575e39edb566728edabeeffec345980bd6ce65151d207bbc672200ff5d761115b93cde0ea43309df85e229a751237ff3fea50a4cfe80b2729cf075fe494c3185b276386c76848814f4ab0620138336305b82b11932556950129ecc68b5d0795414cbb19c23bc0e196446404",
               ("pkcs1", "sha512"): "1a8f6a5588154b1eec76bc272a31003b67ce292b197cc7190eea3a6e28da65918007fa91fece7fc06aec23a07d998a40a344aab305563d1f0aa0274e1fc2d280f74b2982524c93a4be69c703ef5a6a800bfcb57b4f3fb45a82981b21407d44c142d93c7addcd5e79e0833917af1d537babb05e14acd477f7a7c3cdb6d996474745a287db1515b6998bfe7dd27ea84ab0367c62e25b9cba45a3b105220b8bb6adb60609315fadd8d6584fbdd0c4c19f97b41664d0e431ee8bf4e059433db7450a258a74c98a3423db3f7433ed0ced5c0581b6128d23f4faf71d723aa51c4907745cd55d4badf1ac47b188c51baa98c70ec72b98861e55ff87885b2edbf9d3a608",
               ("pss", "sha256"): "6a9fd7cfec34ef1c1721b8bc323371565e17c36155ea61a55542c00755207202685c66bc7bc738affc88b5beecbb1867c1514ef15d551e9719fe5f2535a7716b90baf5f70a49d5404fdd59fbdc22a17b563e4c279786de9d9ab680fa496cfc29cfa8cd40dea844e9af8ee535c37a8b5f8f7421a7fd4db5e8932eab85303ffa7a7704133ad34bbd31c0144e06ca383d1964c72bc31ab8c5ca9131893d8d5d37b4eb3413b5450b643b179c92ab0f738fbce856968f46e030bbc136655479f199c169f47c5031b11df76788d8b188ad805aad15b9479c8f3bf2ee5ec8abbe4803ba214e8fb991074c2b2b04c6c8982c59ce346edf136738694ed2718492ca7cfeb3",
               ("pss", "sha384"): "67d8dd8df5790ba73763d3d50c3f5a9e1b1f2154dc6ee545e04bc0b440b4560f06a29cb6c7b677f49640a682180452823db9a379b7ef8828a230cb7dc563bda4c7e2d3ca84816e535a6e23b2d35b154fc22b7a116f61db41a6323cbb5b59be8ac422cc8b30a36b3ea2b9da6693a3e961937b5786bb0d81004614bf0628a2c83fa7cf7e2633ac025ba3dd5e3c1c934990cf68b4f9f4b6235b2f87e4e0e359cf971f159d007c00b9cf7ed722dc17e6875ca40b7c972958f1c025252a67935894503e2f2a4b114e870e4bd12e68ac1c112ebdff506efdaced89b3d80d7d6b488dff6949288cf043a6a5d7aae637282c970b721321ec370dd25d26798675689d1cee",
               ("pss", "sha512"): "697afb95e02a2db8145fe709dc53ef7826aaff735dba53bbd05cf24043cde5e14b9eda0fa9b0eb57ae951b6fcf5d9cc2214e45326fdc6230544099e667036831e12968d65afe66a6c8fb9ea2d518d2a61d0a4f51939f297e2d1726ad4dc71e12dbd333bc7edd8b46d7b3184b50f952be5784cb278f9362d1da89e50efee597713aa1224de62a4b636206f04cebf14536458883907c0e1c599d6e432854be31098dafee6264b5dc546cf055f448e003a3d5b0cad14675a3bd1734f04be4bcf871ee4bc829373dd40d2ad524dba96cedbaff90b44016b0867987a93d5525fc963cac06462cb94e4c8ee31f740f8f921603793f3135ea2f493ae91942daea99ffea",
           }},
    3072: {"n": "91db7d1738606f3d029fa3e4f52b2ff35326013c0b3c1b824208ba4f3ebc47f2aa7761830106c758e0dff2f8522c12c8b2c0a7c3c4d48b31740ef9136bcd1a2d92749612b8cf81eeb9fd7087027787988e2f0f50b26f9ff66f1306d59c719b3395fe4a5e8418ae7af958635f0bb42ef6b901b8e753794bd143410e75f3276dd2488a15ce079547882c7a55837f47dcd916d499a31211ef3253cc7b5921aab4cda1b38656058cffd4d2772a2edaec050638df56e811d4a2a115e096c14c5fbecf21717dbf81090ba61c858bc3577de3b11211d0e7cc3c38b3fde467e2d36894ce3f91cd4f5859ce1925defafaed1b754a63af2e2ea068e68c381ed09042da62a38052015d6965bfeab4c67d92066661d20cbff1950b3e88566ee7e0c56bd3c8dbd88746e56d29a93a98c24e1fb3e36fc09c4f77f9fce17d6a71ee68abfc69414125faf6722b18358ae3c6d33bba485f52d37c356730326e8044d4ff6f9a2c254bf440e95dcd46c47ac4e1031d94ba10908610910cddc65febd316e9c795a1c397",
           "e": "010001", "sigs": {
               ("pkcs1", "sha384"): "2d4a5ecf2b3c6f9bb31e2b8e163e3a3b7ea7c6e70192cc0c41a299d425ccb7c84d0dc6d708fe1ee02a0c5d24a814d9902bca9b92a0548682db5a4e1b6fe62174263aee2b26479e1e66797cf8405d86db9fe3875c2c1dba0b6b3e92aff696ff95d2456662a842c85d8a16c06c25c5a71f65ac1f352cc1c49cb0fb547f1c59a7a377149711cd8608fa39d1c7fcbaf95b2378bda55cedc7377a048b7708d99b3e31851c3a8cfd82a134da1975979c8d97fc09ec7753a40fa4f785ee0406ca2351630dc1ba98e7817e7464b5eda0b0ca7bcfbfa43afd9418005e8c2de9902826d11b394a4b6dea00deb2aa5c5275428adff619cc8ee65cb8a72eaf14e88a2a0557ed14046fd8d88bc2ef56092cb8aea9ce4df7f32f005d23bc132047be72dde03c3328746efaa27a3e8f35fe6b4b8294d00408c8994a99c7b51c8edf1ba9e471316d1c0cde8aa7eac85c7b246bc10d500594a191b266631bc3c0442ca8d61d2f6f93b1a98a4b8a21dded76d17d151f0ca1f44b3d604ebeb1724eba8ba4636aaea8bd",
               ("pss", "sha256"): "5fb3cd073241af116f9cd02a82d368da48b42864fc41848ea95087c91a8eb17eea9fb395ee2c7e30575dd17eb221e2b8688350aba034b6b021af7e1135346cbf70a041c6b453c74e2f63343aadf966a54b843a0bc798c71ceadb3a12ac9e7575c2a6c9423f55a1f74a9dcaf8864cdd6579d7d70f3806983ff8a74f52b6d28ffe6a5ee99b38b0ffcbddd83beb1baec3a96c8080cb4de7f8a5fa2f6bd7edf0886799c338d6cd7acfebf56882e9f420c6cc84cdb1278d75a1a898f6c88b21efadf5b93f1394808fb9d23f5f89e286a1d6ffb291a43e86a19a6a9e4df7a0561f6d78fc398b4708bd03c12f72b2d4864ac676cdc665025fc8ac6c654f88abf87f301d64cf3594c8026496c932319f645cdc934cb0ceca5dbb2de37892a2acbf74802b1282daffef81cf4ac4f299fea778683193da4f3d337b9b9352f63b79855b511e7eba175ed12a71c4f904db4ff8a92abb3d3cc08a8ad99be3a034aff36102cbac92b29868817cd213880f70b6f8cd59d2c3808828b52f1d8a7481adeca2cd1fb1",
           }},
    4096: {"n": "acf2776674d4a37191c487f8877f953643db13841cb8aadeac4387f8040ac6b492c6cb378871a2de4cfba5ca673e1bf3bb29e11621fb5201f91427eec3f84eb00f8fc76903708080bd7b0ea27ff130c1f31fefa658546bff9bb28b13966fc1b4f1b6ff9867a31190b42e00e70595007e4d62959d7f9684a995309ddfedde615934f4e35858625666af2218fb8f5ead86843fe3c4791e5225bd0f7f8c980ee84b969090ba72cf47d2b68279da0a85a04bfa85920081b7415b7a1eadaa97da33a66f9a11c782eb60870030486c1fa254c4758ac6f21742b5219bdf91fae113221bfefc7e7c71d225338d15e9b3fe1b62b16b12ff81ed5f678ab75f18ef279914ec465abe8bec309f4b693934ad399397ae030e55fcf228dc383a57a01dee7825e10ea9c54a6786ea5b76906d78004deb7a2c26a061589da06c38530e45be3d72b277d6828c88e9e23e9912813694f9a23b92f51bdf8716956ec9584804a4c0edabba6b11b8bd71fc49128ffdf5a6ff6b90add9f32b2794a04c3877095bdf059971230e2143dd0fd0961386516c513bf6def01ba1f8ba4f0960e39db401f89e7df673ef914750baf068022ca396340e16ea63b71b8386f94c48b87f501fa6a04d7fd4bd047f9d6dd417b2d48f5bc12b5cce47e5d27136db2a452ff4df1f7ef70dc19af64a6ed10089be714066951232b312599a8bd00b452ae3e880414c1377b45b",
           "e": "010001", "sigs": {
               ("pkcs1", "sha512"): "0ba162cf9bf421bdfa6eff32e8569e429bce57a0b5ea8210f7a2118cd7629e22179ea8d6a0c06240b3cf50a2f31fd4c742be24ac5bddebb4606422e298278bf354d3ca42442ce1f574f35d0b6ada1ca8e1cab0f19bc25e4b69101bd00d3e9b66cac9eaeba62c2611fe3b71fbfd90e8272d3e045a06ad8350961243d4a68709d6b010f382fd2eb798f557345f04ac26bf58ebf7b65227cb5722c78975820a9b7069700bdaa6e120e00383cfca9c286ac7d11de387c7e12536659e7cc4eac368c096aab89133e593719f29a229a5598947fd0c0aa9b69dc471e4b1b96751349217bbbfae73060bbaaf8a3c75c57883f6bd010a3bd324307fd1f569652e1d32dc8ccf762ada5532132e17fffae00bc7660b02ee039a196f8c01a6ed0fe9b49267791c04f46f12abab289fa565a8c9c9e3c2ac4be882877991aab86ef16eb46997c16d695c27ddf7efd02c9eb9f13cd2b90741f030c08106467db5a57311aba6eb670c61924ce7d62379a33b4a89f3b033cd9df5d6d7db8e5b94fb42ada34e7f91ca94c73207936e88e76ce93258e81b2d13a0817cd99b1c109fb7949aaf5af931dafbb4dc55672095b265a579df9e277156f51ee0cb12ca01050fad06920cf5fc5f862da7bbc4d028c5ece453f76368b3cefdae536069d6db0707b0807b91c0c62dcc5dbf7c65eacd73e4dbd7e4e66ca825ca014ef417f0adf681c6347497183320",
               ("pss", "sha384"): "0d1e2ab5ab2faf48755456b2fe3d9e17780cafcc0a17abd5433a0c234b2234357998d757abb735728e04681bfc0cba506ed5892685296a38fe346d576cda116a7b8a19e567f72abaec4631e04196f79aca19b50b596377b5bdfdd3db6d5ab8d297d70517b7966f1b0cd500ec3fe5f6bc9875e312b8ce91c85ad56b3dbded13159a8c91c6221ad5e58feafab7ec8828d3c1ff9101ba2a16cc3ae0cc52afccaca5020a58437d5f18c44f75fb08b34c5e1079dc831b965ab6f4b48186ab9817821e75048bf6abac9880e0d02bb608ab0a60de51c6a9e6b5af45950031a39815a2d913beaebc29e56e245ceb1fe5571e04c704dbb899651e537c45e660d4a1cda9edda3b333f5d3cea577fc6c64fae965b667f14343657aa68477865844ce8870307033c5f27af9c49e12c6facaa1f3c16cfd4db2ac886735d7f3b31d6c05e8386de08bd12968fd37fcf3561ce812ba1bf724d9f200023f0cd482043a16971d10aa08aa073948050c8866e58bdbc023e3faa21d54ab7df04f54dd2e8b303e2a69cf6591b46acf97d016faf455129954f2a5bd67423c652af1c9b1c275ef57d288bc9de3b05298f050f63dfaa13245d81669f23f873febf00e4955f1a534516ce21a330767d94019d2e091b823b8cfb41950f93b8fd06178fec8ce4fbcbe8bd4303ed5207d52f2ef1530e64720982d6c3bea97f30eb30ded012ab1ca7d0665a88682f",
           }},
}


def test_rsa(a):
    S = a.syms
    for bits, vec in RSA_VECTORS.items():
        n = bytes.fromhex(vec["n"])
        e = bytes.fromhex(vec["e"])
        for (kind, hname), sig_hex in vec["sigs"].items():
            sig = bytes.fromhex(sig_hex)
            dig = getattr(hashlib, hname)(RSA_MSG).digest()
            alg = int(hname[3:])
            a.put("buf1", n)
            a.put("buf2", e)
            a.put("buf3", sig)
            a.put("out_buf", dig)
            fn = f"rsa_{kind}_verify"
            args = [S["buf1"], len(n), S["buf2"], len(e), S["buf3"],
                    S["out_buf"], alg]
            if kind == "pss":
                args.append(len(dig))
            check(a.call(fn, *args) == 0,
                  f"RSA-{bits} {kind} {hname} aceita")
            if kind == "pss":
                args[-1] = -1
                check(a.call(fn, *args) == 0,
                      f"RSA-{bits} pss {hname} salt auto")
                args[-1] = len(dig) + 1
                check(a.call(fn, *args) == 0xFFFFFFFF,
                      f"RSA-{bits} pss {hname} salt errado recusado")
                args[-1] = len(dig)
            mau = bytearray(sig)
            mau[-1] ^= 1
            a.put("buf3", bytes(mau))
            check(a.call(fn, *args) == 0xFFFFFFFF,
                  f"RSA-{bits} {kind} {hname} sig adulterada")
            a.put("buf3", sig)
            args_alg = list(args)
            args_alg[6] = 384 if alg != 384 else 256
            check(a.call(fn, *args_alg) == 0xFFFFFFFF,
                  f"RSA-{bits} {kind} alg trocado recusado")
        # sig == n, e par, n curto
        dig = hashlib.sha256(RSA_MSG).digest()
        a.put("buf1", n)
        a.put("buf2", e)
        a.put("buf3", n)
        a.put("out_buf", dig)
        check(a.call("rsa_pkcs1_verify", S["buf1"], len(n),
                     S["buf2"], len(e), S["buf3"], S["out_buf"],
                     256) == 0xFFFFFFFF,
              f"RSA-{bits} sig>=n recusada")
        a.put("buf2", b"\x01\x00\x02")
        a.put("buf3", bytes(len(n)))
        check(a.call("rsa_pkcs1_verify", S["buf1"], len(n),
                     S["buf2"], 3, S["buf3"], S["out_buf"],
                     256) == 0xFFFFFFFF,
              f"RSA-{bits} e par recusado")
        check(a.call("rsa_pkcs1_verify", S["buf1"], 128,
                     S["buf2"], len(e), S["buf3"], S["out_buf"],
                     256) == 0xFFFFFFFF,
              f"RSA-{bits} nlen<256 recusado")


def test_ed25519(a):
    S = a.syms
    pub = bytes.fromhex(
        "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68"
        "f707511a")
    sig = bytes.fromhex(
        "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065"
        "224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe246"
        "55141438e7a100b")
    a.put("buf1", pub)
    a.put("buf2", b"")
    a.put("buf3", sig)
    check(a.call("ed25519_verify", S["buf1"], S["buf2"], 0,
                 S["buf3"]) == 0, "Ed25519 RFC 8032 vetor 1")
    a.put("buf2", b"x")
    check(a.call("ed25519_verify", S["buf1"], S["buf2"], 1,
                 S["buf3"]) == 0xFFFFFFFF,
          "Ed25519 mensagem trocada recusada")
    for seed, msg in ((bytes(range(32)), b"ola"),
                      (b"\x9d" * 32, b"mensagem longa " * 20)):
        pub, sig = ed25519_sign(seed, msg)
        a.put("buf1", pub)
        a.put("buf2", msg)
        a.put("buf3", sig)
        check(a.call("ed25519_verify", S["buf1"], S["buf2"],
                     len(msg), S["buf3"]) == 0,
              "Ed25519 referencia Python aceita")
        mau = bytearray(sig)
        mau[40] ^= 1
        a.put("buf3", bytes(mau))
        check(a.call("ed25519_verify", S["buf1"], S["buf2"],
                     len(msg), S["buf3"]) == 0xFFFFFFFF,
              "Ed25519 sig adulterada recusada")
    # S >= L e A de ordem pequena (identidade)
    pub, sig = ed25519_sign(bytes(range(32)), b"ola")
    L = 2**252 + 27742317777372353535851937790883648493
    mau = bytearray(sig)
    mau[32:] = L.to_bytes(32, "little")
    a.put("buf1", pub)
    a.put("buf2", b"ola")
    a.put("buf3", bytes(mau))
    check(a.call("ed25519_verify", S["buf1"], S["buf2"], 3,
                 S["buf3"]) == 0xFFFFFFFF, "Ed25519 S>=L recusado")
    a.put("buf1", b"\x01" + bytes(31))
    a.put("buf3", sig)
    check(a.call("ed25519_verify", S["buf1"], S["buf2"], 3,
                 S["buf3"]) == 0xFFFFFFFF,
          "Ed25519 A identidade recusado")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
    a = Asm(code, syms)
    test_hash(a)
    test_aes_gcm(a)
    test_ec(a)
    test_rsa(a)
    test_ed25519(a)
    print()
    if FAILS:
        print(f"{len(FAILS)} FALHA(S)")
        return 1
    print("TUDO OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
