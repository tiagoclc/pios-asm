#!/usr/bin/env python3
"""Provas de tls_x509.S no Unicorn, com cadeias geradas por openssl.

Cadeias boas RSA/ECDSA(P-256/P-384)/Ed25519/RSASSA-PSS e negativas:
expirado, ainda nao valido, nome errado, wildcard, cadeia quebrada,
assinatura adulterada, intermedio nao-CA, pathLen, EKU/KU errados,
SHA-1, DER malformado, limites e argumentos. A ancora Mozilla
embutida (tls_roots.inc) e exercitada com uma cadeia estranha
(esperado -6) e conferida contra o gerador.

A frente A (tls_crypto.S) ainda nao existe nesta frente: os seus
externs sao stubs em assembly interceptados por hook do Unicorn e
verificados a serio em Python (RSA v1.5/PSS, ECDSA, Ed25519,
SHA-384). SHA-256 (fs4.S) e SHA-512 (crypto.S) sao os reais.
Isto prova o parser/validacao e a ABI assumida, nao a frente A.

Uso: python3 tools/test_tls_x509.py   (requer clang, ld.lld,
unicorn, openssl)
Desenvolvido por tiagoclc
"""
import hashlib
import os
import struct
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
MEM = 0x400000
SENTINEL = BASE + MEM - 0x1000
FAILS = []
STUB_CALLS = {}

STUBS = """
.section .bss,"aw",@nobits
.align 4
buf_certs: .space 70000
buf_roots: .space 70000
buf_host: .space 512
.section .text,"ax",@progbits
.globl _start
_start: ret
tls_sha384: ret
ecdsa_p256_verify: ret
ecdsa_p384_verify: ret
rsa_pkcs1_verify: ret
rsa_pss_verify: ret
ed25519_verify: ret
"""


def check(cond, msg):
    print(("OK   " if cond else "FALHA ") + msg)
    if not cond:
        FAILS.append(msg)


def sh(*args, **kw):
    return subprocess.run(args, check=True, capture_output=True,
                          text=True, **kw)


# ---------- geracao de certificados com openssl ----------
class CA:
    def __init__(self, td):
        self.td = td

    def p(self, name):
        return os.path.join(self.td, name)

    def key_rsa(self, name, bits=2048):
        sh("openssl", "genpkey", "-algorithm", "RSA",
           "-pkeyopt", "rsa_keygen_bits:%d" % bits,
           "-out", self.p(name + ".key"))
        return name

    def key_ec(self, name, curve):
        sh("openssl", "genpkey", "-algorithm", "EC",
           "-pkeyopt", "ec_paramgen_curve:" + curve,
           "-out", self.p(name + ".key"))
        return name

    def key_ed(self, name):
        sh("openssl", "genpkey", "-algorithm", "ED25519",
           "-out", self.p(name + ".key"))
        return name

    def _extfile(self, name, exts):
        path = self.p(name + ".ext")
        with open(path, "w") as f:
            f.write("[ext]\n" + "\n".join(exts) + "\n")
        return path

    def _der(self, name):
        sh("openssl", "x509", "-in", self.p(name + ".pem"),
           "-outform", "DER", "-out", self.p(name + ".der"))
        with open(self.p(name + ".der"), "rb") as f:
            return f.read()

    def root(self, name, cn, days=3650, digest="-sha256", ca=True):
        exts = ["basicConstraints=critical,CA:%s" % ("TRUE" if ca
                                                     else "FALSE"),
                "keyUsage=critical,keyCertSign,cRLSign",
                "subjectKeyIdentifier=hash"]
        args = ["openssl", "req", "-x509", "-new",
                "-key", self.p(name + ".key"),
                "-subj", "/CN=" + cn, "-days", str(days),
                "-out", self.p(name + ".pem")]
        if digest:
            args.append(digest)
        for e in exts:
            args += ["-addext", e]
        sh(*args)
        return self._der(name)

    def issue(self, name, cn, ca_name, exts, days=365,
              digest="-sha256", sigopt=()):
        sh("openssl", "req", "-new", "-key", self.p(name + ".key"),
           "-subj", "/CN=" + cn, "-out", self.p(name + ".csr"))
        args = ["openssl", "x509", "-req", "-in", self.p(name + ".csr"),
                "-CA", self.p(ca_name + ".pem"),
                "-CAkey", self.p(ca_name + ".key"),
                "-CAcreateserial", "-days", str(days),
                "-extfile", self._extfile(name, exts),
                "-extensions", "ext",
                "-out", self.p(name + ".pem")]
        if digest:
            args.append(digest)
        for s in sigopt:
            args += ["-sigopt", s]
        sh(*args)
        return self._der(name)


EXT_INTER = ["basicConstraints=critical,CA:TRUE,pathlen:0",
             "keyUsage=critical,keyCertSign,cRLSign",
             "extendedKeyUsage=serverAuth,clientAuth",
             "subjectKeyIdentifier=hash",
             "authorityKeyIdentifier=keyid"]
EXT_INTER_P1 = ["basicConstraints=critical,CA:TRUE,pathlen:1",
                "keyUsage=critical,keyCertSign,cRLSign",
                "subjectKeyIdentifier=hash",
                "authorityKeyIdentifier=keyid"]
EXT_LEAF = ["basicConstraints=critical,CA:FALSE",
            "keyUsage=critical,digitalSignature",
            "extendedKeyUsage=serverAuth",
            "subjectAltName=DNS:example.com,DNS:www.example.com",
            "subjectKeyIdentifier=hash",
            "authorityKeyIdentifier=keyid"]


def records(*ders):
    return b"".join(struct.pack("<I", len(d)) + d for d in ders)


# ---------- stubs da frente A, a verificar a serio ----------
CURVES = {
    256: (0xffffffff00000001000000000000000000000000ffffffffffffffffffffffff,
          0xffffffff00000001000000000000000000000000fffffffffffffffffffffffc,
          0x5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b,
          0xffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551),
    384: (0xfffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeffffffff0000000000000000ffffffff,
          0xfffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeffffffff0000000000000000fffffffc,
          0xb3312fa7e23ee7e4988e056be3f82d19181d9c6efe8141120314088f5013875ac656398d8a2ed19d2a85c8edd3ec2aef,
          0xffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf581a0db248b0a77aecec196accc52973),
}
DIGESTINFO = {
    256: bytes.fromhex("3031300d060960864801650304020105000420"),
    384: bytes.fromhex("3041300d060960864801650304020205000430"),
    512: bytes.fromhex("3051300d060960864801650304020305000440"),
}
HASHFN = {256: hashlib.sha256, 384: hashlib.sha384, 512: hashlib.sha512}


def ec_add(P, Q, p, a):
    if P is None:
        return Q
    if Q is None:
        return P
    x1, y1 = P
    x2, y2 = Q
    if x1 == x2 and (y1 + y2) % p == 0:
        return None
    if P == Q:
        m = (3 * x1 * x1 + a) * pow(2 * y1, -1, p) % p
    else:
        m = (y2 - y1) * pow(x2 - x1, -1, p) % p
    x3 = (m * m - x1 - x2) % p
    return (x3, (m * (x1 - x3) - y1) % p)


def ec_mul(k, P, p, a):
    R = None
    while k:
        if k & 1:
            R = ec_add(R, P, p, a)
        P = ec_add(P, P, p, a)
        k >>= 1
    return R


def ecdsa_verify(bits, pub, digest, r_b, s_b):
    p, a, b, n = CURVES[bits]
    size = bits // 8
    if len(pub) != 2 * size + 1 or pub[0] != 4:
        return 1
    Q = (int.from_bytes(pub[1:1 + size], "big"),
         int.from_bytes(pub[1 + size:], "big"))
    if (Q[1] * Q[1] - (Q[0] ** 3 + a * Q[0] + b)) % p != 0:
        return 1
    r = int.from_bytes(r_b, "big")
    s = int.from_bytes(s_b, "big")
    if not (1 <= r < n and 1 <= s < n):
        return 1
    z = int.from_bytes(digest, "big")
    excess = len(digest) * 8 - bits
    if excess > 0:
        z >>= excess
    w = pow(s, -1, n)
    # G conhecido via Q nao chega: usar gerador tabelado
    G = GENERATORS[bits]
    P = ec_add(ec_mul(z * w % n, G, p, a),
               ec_mul(r * w % n, Q, p, a), p, a)
    return 0 if P is not None and P[0] % n == r else 1


GENERATORS = {
    256: (0x6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296,
          0x4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5),
    384: (0xaa87ca22be8b05378eb1c71ef320ad746e1d3b628ba79b9859f741e082542a385502f25dbf55296c3a545e3872760ab7,
          0x3617de4a96262c6f5d9e98bf9292dc29f8f41dbd289a147ce9da3113b5f0b8c00a60b1ce1d7e819d7a431d7c90ea0e5f),
}


def mgf1(seed, length, hash_alg):
    out = b""
    counter = 0
    while len(out) < length:
        out += HASHFN[hash_alg](seed + struct.pack(">I", counter)).digest()
        counter += 1
    return out[:length]


def rsa_verify(mod, exp, digest, hash_alg, sig, padding, salt_len):
    n = int.from_bytes(mod, "big")
    e = int.from_bytes(exp, "big")
    s = int.from_bytes(sig, "big")
    k = len(mod)
    if s >= n or len(sig) != k:
        return 1
    em = pow(s, e, n).to_bytes(k, "big")
    if padding == 1:
        t = DIGESTINFO[hash_alg] + digest
        expected = b"\x00\x01" + b"\xff" * (k - len(t) - 3) + b"\x00" + t
        return 0 if em == expected else 1
    if padding == 2:
        hlen = len(digest)
        if k < hlen + salt_len + 2 or em[-1] != 0xbc:
            return 1
        masked = em[:k - hlen - 1]
        h = em[k - hlen - 1:k - 1]
        top_bits = 8 * k - (n.bit_length() - 1)  # emBits=modBits-1
        if masked[0] >> (8 - top_bits):
            return 1
        db = bytes(x ^ y for x, y in
                   zip(masked, mgf1(h, k - hlen - 1, hash_alg)))
        db = bytes([db[0] & (0xff >> top_bits)]) + db[1:]
        if db[:k - hlen - salt_len - 2] != b"\x00" * (k - hlen - salt_len - 2):
            return 1
        if db[k - hlen - salt_len - 2] != 1:
            return 1
        salt = db[len(db) - salt_len:] if salt_len else b""
        m_hash = HASHFN[hash_alg](b"\x00" * 8 + digest + salt).digest()
        return 0 if m_hash == h else 1
    return 1


def ed25519_verify(pub, msg, sig):
    p = 2 ** 255 - 19
    d = -121665 * pow(121666, -1, p) % p
    L = 2 ** 252 + 27742317777372353535851937790883648493

    def decode(data):
        y = int.from_bytes(data, "little") & ((1 << 255) - 1)
        sign = data[31] >> 7
        x = pow((y * y - 1) * pow(d * y * y + 1, -1, p) % p,
                (p + 3) // 8, p)
        if (d * x * x * y * y + x * x - y * y + 1) % p != 0:
            x = x * pow(2, (p - 1) // 4, p) % p
        if x & 1 != sign:
            x = p - x
        return (x, y)

    def add(P, Q):
        x1, y1 = P
        x2, y2 = Q
        t = d * x1 * x2 * y1 * y2 % p
        return ((x1 * y2 + x2 * y1) * pow(1 + t, -1, p) % p,
                (y1 * y2 + x1 * x2) * pow(1 - t, -1, p) % p)

    def mul(k, P):
        R = (0, 1)
        while k:
            if k & 1:
                R = add(R, P)
            P = add(P, P)
            k >>= 1
        return R

    if len(pub) != 32 or len(sig) != 64:
        return 1
    A = decode(pub)
    R = decode(sig[:32])
    S = int.from_bytes(sig[32:], "little")
    if S >= L:
        return 1
    By = 4 * pow(5, -1, p) % p
    B = decode(By.to_bytes(32, "little"))
    h = int.from_bytes(hashlib.sha512(sig[:32] + pub + msg).digest(),
                       "little")
    return 0 if mul(S, B) == add(R, mul(h, A)) else 1


# ---------- harness Unicorn ----------
def build(tmp):
    src = os.path.join(tmp, "t.S")
    with open(src, "w") as f:
        f.write(STUBS)
        for nome in ("fs4.S", "crypto.S", "tls_x509.S"):
            with open(os.path.join(ROOT, nome)) as g:
                f.write(g.read())
    ld = os.path.join(tmp, "l.ld")
    with open(ld, "w") as f:
        f.write("SECTIONS { . = 0x100000; .text : { *(.text) } "
                ".rodata : { *(.rodata) } .data : { *(.data) } "
                ".bss : { *(.bss) } }")
    obj, elf, binp = (os.path.join(tmp, x)
                      for x in ("t.o", "t.elf", "t.bin"))
    sh("clang", "--target=aarch64-none-elf", "-I" + ROOT,
       "-c", src, "-o", obj)
    sh("ld.lld", "-T", ld, obj, "-o", elf)
    sh("ld.lld", "--oformat=binary", "-T", ld, obj, "-o", binp)
    out = sh("nm", elf).stdout
    syms = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 3:
            syms[parts[2]] = int(parts[0], 16)
    with open(binp, "rb") as f:
        return f.read(), syms


class Asm:
    def __init__(self, code, syms):
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        from unicorn import UC_HOOK_CODE
        from unicorn.arm64_const import UC_ARM64_REG_SP
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, code)
        self.syms = syms
        self.uc.reg_write(UC_ARM64_REG_SP, BASE + MEM - 0x10000)
        self.stubs = {syms[n]: n for n in
                      ("tls_sha384", "ecdsa_p256_verify",
                       "ecdsa_p384_verify", "rsa_pkcs1_verify",
                       "rsa_pss_verify", "ed25519_verify")}
        self.uc.hook_add(UC_HOOK_CODE, self._hook)

    def _read(self, addr, n):
        return bytes(self.uc.mem_read(addr, n))

    def _hook(self, uc, addr, size, _):
        name = self.stubs.get(addr)
        if name is None:
            return
        from unicorn import arm64_const as C
        STUB_CALLS[name] = STUB_CALLS.get(name, 0) + 1
        x = [uc.reg_read(getattr(C, "UC_ARM64_REG_X%d" % i))
             for i in range(8)]
        result = 1
        if name == "tls_sha384":
            uc.mem_write(x[2],
                         hashlib.sha384(self._read(x[0], x[1])).digest())
            result = 0
        elif name in ("ecdsa_p256_verify", "ecdsa_p384_verify"):
            bits = 256 if "p256" in name else 384
            size = bits // 8
            result = ecdsa_verify(bits, self._read(x[0], 2 * size + 1),
                                  self._read(x[1], x[2]),
                                  self._read(x[3], size),
                                  self._read(x[4], size))
        elif name in ("rsa_pkcs1_verify", "rsa_pss_verify"):
            padding = 1 if name == "rsa_pkcs1_verify" else 2
            salt = x[7] if padding == 2 else 0
            digest = self._read(x[5], x[6] // 8)
            result = rsa_verify(self._read(x[0], x[1]),
                                self._read(x[2], x[3]),
                                digest, x[6],
                                self._read(x[4], x[1]),
                                padding, salt)
        elif name == "ed25519_verify":
            result = ed25519_verify(self._read(x[0], 32),
                                    self._read(x[1], x[2]),
                                    self._read(x[3], 64))
        uc.reg_write(C.UC_ARM64_REG_X0, result)
        uc.reg_write(C.UC_ARM64_REG_PC, uc.reg_read(C.UC_ARM64_REG_X30))

    def call(self, name, *args):
        from unicorn import arm64_const as C
        for i, val in enumerate(args):
            self.uc.reg_write(getattr(C, "UC_ARM64_REG_X%d" % i),
                              val & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(C.UC_ARM64_REG_SP, BASE + MEM - 0x10000)
        self.uc.reg_write(C.UC_ARM64_REG_X30, SENTINEL)
        self.uc.emu_start(self.syms[name], SENTINEL,
                          timeout=30_000_000, count=500_000_000)
        v = self.uc.reg_read(C.UC_ARM64_REG_X0) & 0xFFFFFFFF
        return v - 2 ** 32 if v >= 2 ** 31 else v

    def put(self, sym, data):
        self.uc.mem_write(self.syms[sym], data)
        return self.syms[sym]

    def verify(self, certs, host, epoch, roots=None):
        cp = self.put("buf_certs", certs)
        hp = self.put("buf_host", host.encode())
        if roots is None:
            return self.call("x509_verify_chain", cp, len(certs), hp,
                             len(host), epoch)
        rp = self.put("buf_roots", roots)
        return self.call("x509_verify_chain_roots", cp, len(certs), hp,
                         len(host), epoch, rp, len(roots))


def main():
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
        a = Asm(code, syms)
        ca = CA(tmp)
        agora = int(time.time()) + 3600

        # --- cadeia RSA boa: raiz -> intermedio -> folha
        ca.key_rsa("root")
        root = ca.root("root", "Raiz Teste")
        ca.key_rsa("inter")
        inter = ca.issue("inter", "Intermedio Teste", "root", EXT_INTER)
        ca.key_rsa("leaf")
        leaf = ca.issue("leaf", "example.com", "inter", EXT_LEAF)
        out = subprocess.run(
            ["openssl", "verify", "-CAfile", ca.p("root.pem"),
             "-untrusted", ca.p("inter.pem"), ca.p("leaf.pem")],
            capture_output=True, text=True)
        check(out.returncode == 0,
              "openssl confirma a cadeia RSA de teste")
        r = a.verify(records(leaf, inter), "example.com", agora,
                     records(root))
        check(r == 0, "RSA boa folha+intermedio -> raiz: 0 (veio %d)" % r)
        r = a.verify(records(leaf, inter, root), "www.example.com",
                     agora, records(root))
        check(r == 0, "RSA boa com raiz apresentada: 0 (veio %d)" % r)
        r = a.verify(records(leaf, inter), "EXAMPLE.COM.", agora,
                     records(root))
        check(r == 0, "hostname maiusculas+ponto final: 0 (veio %d)" % r)

        # --- negativas sobre a cadeia RSA
        casos = [
            ("expirado (epoch +400d)", records(leaf, inter),
             "example.com", agora + 400 * 86400, records(root), -3),
            ("ainda nao valido (epoch -2d)", records(leaf, inter),
             "example.com", agora - 2 * 86400, records(root), -4),
            ("nome errado", records(leaf, inter), "outro.example.com",
             agora, records(root), -5),
            ("cadeia quebrada: folha+raiz sem intermedio",
             records(leaf, root), "example.com", agora,
             records(root), -6),
            ("cadeia quebrada: folha so, raiz nao e emissora",
             records(leaf), "example.com", agora, records(root), -6),
            ("epoch 0 (relogio por acertar)", records(leaf, inter),
             "example.com", 0, records(root), -1),
            ("hostname com underscore", records(leaf, inter),
             "bad_host.example.com", agora, records(root), -1),
        ]
        for nome, certs, host, epoch, roots, esperado in casos:
            r = a.verify(certs, host, epoch, roots)
            check(r == esperado, "%s: %d (veio %d)"
                  % (nome, esperado, r))
        # assinatura adulterada: ultimo byte e da assinatura
        mau = leaf[:-1] + bytes([leaf[-1] ^ 1])
        r = a.verify(records(mau, inter), "example.com", agora,
                     records(root))
        check(r == -7, "assinatura da folha adulterada: -7 (veio %d)" % r)
        mau_i = inter[:-1] + bytes([inter[-1] ^ 1])
        r = a.verify(records(leaf, mau_i), "example.com", agora,
                     records(root))
        check(r == -7, "assinatura do intermedio adulterada: -7 "
              "(veio %d)" % r)
        # DER malformado
        for nome, der in [("truncado", leaf[:-10]),
                          ("lixo no fim", leaf + b"\x00"),
                          ("comprimento indefinido",
                           leaf[:1] + b"\x80" + leaf[2:])]:
            r = a.verify(records(der, inter), "example.com", agora,
                         records(root))
            check(r == -2, "DER %s: -2 (veio %d)" % (nome, r))
        r = a.verify(records(*([leaf] * 7)), "example.com", agora,
                     records(root))
        check(r == -12, "7 certificados: -12 (veio %d)" % r)
        r = a.verify(struct.pack("<I", 20000), "example.com", agora,
                     records(root))
        check(r == -12, "registo >16KiB: -12 (veio %d)" % r)
        r = a.call("x509_verify_chain_roots", 0, 10,
                   a.put("buf_host", b"example.com"), 11, agora,
                   a.put("buf_roots", records(root)),
                   len(records(root)))
        check(r == -1, "certs NULL: -1 (veio %d)" % r)

        # --- EKU/KU/SAN/wildcard/IP/SHA-1
        ca.key_rsa("leaf_eku")
        leaf_eku = ca.issue("leaf_eku", "example.com", "inter",
                            [e.replace("serverAuth", "clientAuth")
                             for e in EXT_LEAF])
        r = a.verify(records(leaf_eku, inter), "example.com", agora,
                     records(root))
        check(r == -9, "EKU so clientAuth: -9 (veio %d)" % r)
        ca.key_rsa("leaf_ku")
        leaf_ku = ca.issue("leaf_ku", "example.com", "inter",
                           [e.replace("digitalSignature",
                                      "keyEncipherment")
                            for e in EXT_LEAF])
        r = a.verify(records(leaf_ku, inter), "example.com", agora,
                     records(root))
        check(r == -11, "KU sem digitalSignature: -11 (veio %d)" % r)
        ca.key_rsa("leaf_nosan")
        leaf_nosan = ca.issue(
            "leaf_nosan", "example.com", "inter",
            [e for e in EXT_LEAF if not e.startswith("subjectAltName")])
        r = a.verify(records(leaf_nosan, inter), "example.com", agora,
                     records(root))
        check(r == -5, "sem SAN (CN ignorado): -5 (veio %d)" % r)
        ca.key_rsa("leaf_wild")
        leaf_wild = ca.issue(
            "leaf_wild", "wild", "inter",
            [e.replace("DNS:example.com,DNS:www.example.com",
                       "DNS:*.example.com") for e in EXT_LEAF])
        for host, esperado in [("www.example.com", 0),
                               ("example.com", -5),
                               ("a.b.example.com", -5)]:
            r = a.verify(records(leaf_wild, inter), host, agora,
                         records(root))
            check(r == esperado, "wildcard %s: %d (veio %d)"
                  % (host, esperado, r))
        ca.key_rsa("leaf_ip")
        leaf_ip = ca.issue(
            "leaf_ip", "ip", "inter",
            [e.replace("DNS:example.com,DNS:www.example.com",
                       "IP:127.0.0.1") for e in EXT_LEAF])
        for host, esperado in [("127.0.0.1", 0), ("127.0.0.2", -5),
                               ("999.1.1.1", -1)]:
            r = a.verify(records(leaf_ip, inter), host, agora,
                         records(root))
            check(r == esperado, "SAN IP %s: %d (veio %d)"
                  % (host, esperado, r))
        ca.key_rsa("leaf_sha1")
        leaf_sha1 = ca.issue("leaf_sha1", "example.com", "inter",
                             EXT_LEAF, digest="-sha1")
        r = a.verify(records(leaf_sha1, inter), "example.com", agora,
                     records(root))
        check(r == -10, "assinatura SHA-1: -10 (veio %d)" % r)

        # --- nao-CA como intermedio e pathLen
        ca.key_rsa("sub")
        sub = ca.issue("sub", "example.com", "leaf", EXT_LEAF)
        r = a.verify(records(sub, leaf, inter), "example.com", agora,
                     records(root))
        check(r == -8, "intermedio CA:FALSE: -8 (veio %d)" % r)
        ca.key_rsa("inter1")
        inter1 = ca.issue("inter1", "Intermedio Um", "root",
                          EXT_INTER_P1)
        ca.key_rsa("inter2")
        inter2 = ca.issue("inter2", "Intermedio Dois", "inter1",
                          EXT_INTER)
        ca.key_rsa("leaf2")
        leaf2 = ca.issue("leaf2", "example.com", "inter2", EXT_LEAF)
        r = a.verify(records(leaf2, inter2, inter1), "example.com",
                     agora, records(root))
        check(r == 0, "pathLen=1 com um intermedio abaixo: 0 "
              "(veio %d)" % r)
        ca.key_rsa("inter0")
        inter0 = ca.issue("inter0", "Intermedio Zero", "root",
                          EXT_INTER)  # pathlen:0
        ca.key_rsa("inter0b")
        inter0b = ca.issue("inter0b", "Sub Intermedio", "inter0",
                           EXT_INTER)
        ca.key_rsa("leaf3")
        leaf3 = ca.issue("leaf3", "example.com", "inter0b", EXT_LEAF)
        r = a.verify(records(leaf3, inter0b, inter0), "example.com",
                     agora, records(root))
        check(r == -8, "pathLen=0 violado: -8 (veio %d)" % r)

        # --- RSASSA-PSS a assinar o intermedio
        ca.key_rsa("inter_pss")
        inter_pss = ca.issue(
            "inter_pss", "Intermedio PSS", "root", EXT_INTER,
            sigopt=("rsa_padding_mode:pss", "rsa_pss_saltlen:32",
                    "rsa_mgf1_md:sha256"))
        texto = sh("openssl", "x509", "-in", ca.p("inter_pss.pem"),
                   "-noout", "-text").stdout
        check("rsassaPss" in texto,
              "openssl gerou mesmo RSASSA-PSS no intermedio")
        ca.key_rsa("leaf_pss")
        leaf_pss = ca.issue("leaf_pss", "example.com", "inter_pss",
                            EXT_LEAF)
        r = a.verify(records(leaf_pss, inter_pss), "example.com",
                     agora, records(root))
        check(r == 0, "cadeia com intermedio PSS: 0 (veio %d)" % r)

        # --- ECDSA P-384 raiz -> P-256 intermedio -> P-256 folha
        ca.key_ec("ec_root", "secp384r1")
        ec_root = ca.root("ec_root", "Raiz EC", digest="-sha384")
        ca.key_ec("ec_inter", "prime256v1")
        ec_inter = ca.issue("ec_inter", "Intermedio EC", "ec_root",
                            EXT_INTER, digest="-sha384")
        ca.key_ec("ec_leaf", "prime256v1")
        ec_leaf = ca.issue("ec_leaf", "example.com", "ec_inter",
                           EXT_LEAF, digest="-sha256")
        r = a.verify(records(ec_leaf, ec_inter), "example.com", agora,
                     records(ec_root))
        check(r == 0, "ECDSA P-384/P-256 boa: 0 (veio %d)" % r)
        mau = ec_leaf[:-1] + bytes([ec_leaf[-1] ^ 1])
        r = a.verify(records(mau, ec_inter), "example.com", agora,
                     records(ec_root))
        check(r == -7, "ECDSA assinatura adulterada: -7 (veio %d)" % r)
        r = a.verify(records(leaf, inter), "example.com", agora,
                     records(ec_root))
        check(r == -6, "raiz errada na loja: -6 (veio %d)" % r)

        # --- Ed25519 raiz -> folha
        ca.key_ed("ed_root")
        ed_root = ca.root("ed_root", "Raiz Ed", digest=None)
        ca.key_ed("ed_leaf")
        ed_leaf = ca.issue("ed_leaf", "example.com", "ed_root",
                           EXT_LEAF, digest=None)
        r = a.verify(records(ed_leaf), "example.com", agora,
                     records(ed_root))
        check(r == 0, "Ed25519 boa: 0 (veio %d)" % r)
        mau = ed_leaf[:-1] + bytes([ed_leaf[-1] ^ 1])
        r = a.verify(records(mau), "example.com", agora,
                     records(ed_root))
        check(r == -7, "Ed25519 assinatura adulterada: -7 (veio %d)" % r)

        # --- raizes Mozilla embutidas
        count = struct.unpack(
            "<I", bytes(a.uc.mem_read(syms["tls_roots_count"], 4)))[0]
        size = syms["tls_roots_data_end"] - syms["tls_roots_data"]
        data = bytes(a.uc.mem_read(syms["tls_roots_data"], size))
        pos, n = 0, 0
        while pos < size:
            ln = struct.unpack_from("<I", data, pos)[0]
            pos += 4 + ln
            n += 1
        check(pos == size and n == count and count >= 100,
              "tls_roots.inc: %d raizes, %d bytes, registos integros"
              % (count, size))
        t0 = time.time()
        r = a.verify(records(leaf, inter), "example.com", agora)
        check(r == -6, "cadeia de teste contra raizes Mozilla: -6 "
              "(veio %d, %.2fs de varredura)" % (r, time.time() - t0))
        # gerador deterministico e com nota MPL
        regen = os.path.join(tmp, "roots.inc")
        sh(sys.executable, os.path.join(ROOT, "tools",
                                        "make_tls_roots.py"),
           "--out", regen)
        with open(regen, "rb") as f:
            novo = f.read()
        with open(os.path.join(ROOT, "tls_roots.inc"), "rb") as f:
            atual = f.read()
        check(novo == atual and b"Mozilla Public License 2.0" in atual,
              "make_tls_roots.py reproduz tls_roots.inc (nota MPL)")

        # --- GeneralizedTime (raiz valida ate depois de 2049)
        ca.key_rsa("root_long")
        root_long = ca.root("root_long", "Raiz Longa", days=12000)
        ca.key_rsa("leaf_long")
        leaf_long = ca.issue("leaf_long", "example.com", "root_long",
                             EXT_LEAF)
        r = a.verify(records(leaf_long), "example.com", agora,
                     records(root_long))
        check(r == 0, "GeneralizedTime na raiz: 0 (veio %d)" % r)

        # --- RSA-4096 + SHA-512, ECDSA P-384 com SHA-512
        ca.key_rsa("root4k", bits=4096)
        root4k = ca.root("root4k", "Raiz 4096", digest="-sha512")
        ca.key_rsa("leaf4k")
        leaf4k = ca.issue("leaf4k", "example.com", "root4k", EXT_LEAF,
                          digest="-sha512")
        r = a.verify(records(leaf4k), "example.com", agora,
                     records(root4k))
        check(r == 0, "RSA-4096/SHA-512 boa: 0 (veio %d)" % r)
        ca.key_ec("ec_leaf384", "secp384r1")
        ec_leaf384 = ca.issue("ec_leaf384", "example.com", "ec_root",
                              EXT_LEAF, digest="-sha512")
        r = a.verify(records(ec_leaf384), "example.com", agora,
                     records(ec_root))
        check(r == 0, "ECDSA P-384/SHA-512 boa: 0 (veio %d)" % r)

        # --- fuzz deterministico: mutacoes nao podem rebentar
        import random
        rng = random.Random(20270102)
        base_certs = [bytearray(leaf), bytearray(inter)]
        codigos = {0, -1, -2, -3, -4, -5, -6, -7, -8, -9, -10,
                   -11, -12}
        maus = 0
        for i in range(200):
            certs = [bytearray(c) for c in base_certs]
            alvo = rng.randrange(2)
            op = rng.randrange(3)
            if op == 0:
                pos = rng.randrange(len(certs[alvo]))
                certs[alvo][pos] ^= 1 << rng.randrange(8)
            elif op == 1:
                certs[alvo] = certs[alvo][:rng.randrange(
                    1, len(certs[alvo]))]
            else:
                pos = rng.randrange(len(certs[alvo]))
                certs[alvo][pos] = rng.randrange(256)
            try:
                r = a.verify(records(bytes(certs[0]), bytes(certs[1])),
                             "example.com", agora, records(root))
            except Exception as exc:  # crash do emulador = falha
                maus += 1
                print("fuzz %d rebentou: %s" % (i, exc))
                continue
            if r not in codigos:
                maus += 1
                print("fuzz %d codigo estranho %d" % (i, r))
        check(maus == 0, "fuzz 200 mutacoes DER sem crash nem "
              "codigos estranhos")

        print("stubs frente A chamados:", STUB_CALLS)
        for nome in ("tls_sha384", "ecdsa_p256_verify",
                     "ecdsa_p384_verify", "rsa_pkcs1_verify",
                     "rsa_pss_verify", "ed25519_verify"):
            check(STUB_CALLS.get(nome, 0) > 0,
                  "extern %s foi exercitado" % nome)

    print()
    if FAILS:
        print("%d FALHAS" % len(FAILS))
        return 1
    print("todas as provas passaram")
    return 0


if __name__ == "__main__":
    sys.exit(main())
