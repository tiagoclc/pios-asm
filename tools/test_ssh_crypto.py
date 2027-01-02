#!/usr/bin/env python3
"""Provas da assinatura Ed25519 de tls_crypto.S no Unicorn.

Frente A da v0.11 (SSH): ed25519_public / ed25519_sign (e
aliases tls_ed25519_public / tls_ed25519_sign), reusando a
verificacao existente ed25519_verify como juiz.

Cobertura:
- vetores RFC 8032 TEST 1/2/3 (seed -> pub e assinatura
  exatas, byte a byte);
- aliases no mesmo endereco e chamaveis;
- ed25519_verify existente aceita as assinaturas geradas;
- assinatura adulterada (R e S), pub trocada e mensagem
  trocada sao recusadas;
- mensagem vazia e mensagem grande (10000 bytes), mais
  tamanhos de fronteira do SHA-512, conferidos contra uma
  referencia Ed25519 independente em Python (afim, RFC 8032);
- determinismo (assinar duas vezes da o mesmo), S < L e
  seed/mensagem nao modificados pela assinatura.

Uso: python3 tools/test_ssh_crypto.py
Requer: clang, ld.lld, unicorn.
Creditos: Desenvolvido por tiagoclc
"""
import hashlib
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
L = 2**252 + 27742317777372353535851937790883648493

STUBS = """
.section .bss,"aw",@nobits
.align 4
seed_buf: .space 64
msg_buf: .space 16384
pub_buf: .space 64
sig_buf: .space 128
.section .text,"ax",@progbits
.globl _start
_start: ret
"""

# RFC 8032, seccao 7.1: TEST 1, TEST 2, TEST 3
VETORES = [
    ("TEST 1",
     "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac"
     "031cae7f60",
     "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a"
     "68f707511a",
     "",
     "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e0"
     "65224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595b"
     "be24655141438e7a100b"),
    ("TEST 2",
     "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf"
     "6ed4fb8a6fb",
     "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55"
     "f12af4660c",
     "72",
     "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb37622"
     "23ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb430"
     "2aeeb00d291612bb0c00"),
    ("TEST 3",
     "c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a"
     "2e0b4458f7",
     "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb91"
     "1548908025",
     "af82",
     "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680"
     "d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716e"
     "d28dc027beceea1ec40a"),
]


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


# ---------- referencia Ed25519 independente (Python, afim) ----------
def ref_public_sign(seed, msg):
    h = hashlib.sha512(seed).digest()
    a = int.from_bytes(h[:32], "little")
    a &= (1 << 254) - 8
    a |= 1 << 254
    q = 2**255 - 19
    d = -121665 * pow(121666, q - 2, q) % q
    by = 4 * pow(5, q - 2, q) % q
    xx = (by * by - 1) * pow(d * by * by + 1, q - 2, q) % q
    bx = pow(xx, (q + 3) // 8, q)
    if (bx * bx - xx) % q:
        bx = bx * pow(2, (q - 1) // 4, q) % q
    if bx & 1:
        bx = q - bx

    def add(p, r):
        x1, y1 = p
        x2, y2 = r
        t = d * x1 * x2 * y1 * y2 % q
        return ((x1 * y2 + x2 * y1) * pow(1 + t, q - 2, q) % q,
                (y1 * y2 + x1 * x2) * pow(1 - t, q - 2, q) % q)

    def mul(k, p):
        r = (0, 1)
        for i in range(k.bit_length() - 1, -1, -1):
            r = add(r, r)
            if (k >> i) & 1:
                r = add(r, p)
        return r

    def enc(p):
        b = bytearray(p[1].to_bytes(32, "little"))
        if p[0] & 1:
            b[31] |= 0x80
        return bytes(b)

    pub = enc(mul(a, (bx, by)))
    r = int.from_bytes(hashlib.sha512(h[32:] + msg).digest(),
                       "little") % L
    r_enc = enc(mul(r, (bx, by)))
    k = int.from_bytes(hashlib.sha512(r_enc + pub + msg).digest(),
                       "little") % L
    s = (r + k * a) % L
    return pub, r_enc + s.to_bytes(32, "little")


def assinar(a, seed, msg, nome_sign="ed25519_sign",
            nome_public="ed25519_public"):
    """Devolve (ret_public, pub, ret_sign, sig)."""
    s = a.syms
    a.put("seed_buf", seed)
    a.put("msg_buf", msg)
    a.put("pub_buf", bytes(64))
    a.put("sig_buf", bytes(128))
    ret_pub = a.call(nome_public, s["seed_buf"], s["pub_buf"])
    pub = a.get("pub_buf", 32)
    ret_sig = a.call(nome_sign, s["seed_buf"], s["msg_buf"],
                     len(msg), s["sig_buf"])
    sig = a.get("sig_buf", 64)
    return ret_pub, pub, ret_sig, sig


def verificar(a, pub, msg, sig):
    s = a.syms
    a.put("pub_buf", pub)
    a.put("msg_buf", msg)
    a.put("sig_buf", sig)
    return a.call("ed25519_verify", s["pub_buf"], s["msg_buf"],
                  len(msg), s["sig_buf"])


def test_vetores(a):
    for nome, seed_h, pub_h, msg_h, sig_h in VETORES:
        seed, pub, msg, sig = (bytes.fromhex(x) for x in
                               (seed_h, pub_h, msg_h, sig_h))
        check(len(seed) == 32 and len(pub) == 32 and len(sig) == 64,
              f"RFC 8032 {nome}: tamanhos do vetor")
        ret_pub, pub_asm, ret_sig, sig_asm = assinar(a, seed, msg)
        check(ret_pub == 0, f"RFC 8032 {nome}: public ret=0")
        check(pub_asm == pub, f"RFC 8032 {nome}: pub exata")
        check(ret_sig == 0, f"RFC 8032 {nome}: sign ret=0")
        check(sig_asm == sig, f"RFC 8032 {nome}: assinatura exata")
        check(int.from_bytes(sig_asm[32:], "little") < L,
              f"RFC 8032 {nome}: S < L")
        check(verificar(a, pub_asm, msg, sig_asm) == 0,
              f"RFC 8032 {nome}: verify existente aceita")


def test_aliases(a):
    s = a.syms
    for base, alias in (("ed25519_public", "tls_ed25519_public"),
                        ("ed25519_sign", "tls_ed25519_sign"),
                        ("ed25519_verify", "tls_ed25519_verify")):
        check(s.get(base) is not None and s.get(base) == s.get(alias),
              f"alias {alias} = {base}")
    nome, seed_h, pub_h, msg_h, sig_h = VETORES[0]
    seed, pub, msg, sig = (bytes.fromhex(x) for x in
                           (seed_h, pub_h, msg_h, sig_h))
    ret_pub, pub_asm, ret_sig, sig_asm = assinar(
        a, seed, msg, nome_sign="tls_ed25519_sign",
        nome_public="tls_ed25519_public")
    check(ret_pub == 0 and pub_asm == pub,
          "alias tls_ed25519_public chamavel e exato")
    check(ret_sig == 0 and sig_asm == sig,
          "alias tls_ed25519_sign chamavel e exato")


def test_adulterada(a):
    seed = bytes(range(32))
    msg = b"ssh: mensagem de prova"
    _, pub, _, sig = assinar(a, seed, msg)
    check(verificar(a, pub, msg, sig) == 0,
          "adulteracao: original aceite")
    for rotulo, pos in (("R", 0), ("R meio", 17), ("S", 32),
                        ("S fim", 63)):
        mau = bytearray(sig)
        mau[pos] ^= 1
        check(verificar(a, pub, msg, bytes(mau)) == 0xFFFFFFFF,
              f"assinatura adulterada em {rotulo} recusada")
    mau_pub = bytearray(pub)
    mau_pub[5] ^= 1
    check(verificar(a, bytes(mau_pub), msg, sig) == 0xFFFFFFFF,
          "pub trocada recusada")
    check(verificar(a, pub, msg + b"!", sig) == 0xFFFFFFFF,
          "mensagem trocada recusada")
    check(verificar(a, pub, b"", sig) == 0xFFFFFFFF,
          "mensagem vazia contra assinatura de outra recusada")


def test_referencia(a):
    casos = [
        ("vazia", bytes(32), b""),
        ("1 byte", b"\xff" * 32, b"\x00"),
        ("fronteira SHA-512 111B", bytes(range(32, 64)),
         bytes((i * 7 + 1) & 0xFF for i in range(111))),
        ("fronteira SHA-512 112B", bytes(range(32, 64)),
         bytes((i * 7 + 1) & 0xFF for i in range(112))),
        ("grande 10000B", bytes((i * 31 + 5) & 0xFF
                                 for i in range(32)),
         bytes((i * 13 + 7) & 0xFF for i in range(10000))),
    ]
    for rotulo, seed, msg in casos:
        pub_ref, sig_ref = ref_public_sign(seed, msg)
        ret_pub, pub, ret_sig, sig = assinar(a, seed, msg)
        check(ret_pub == 0 and pub == pub_ref,
              f"referencia {rotulo}: pub exata")
        check(ret_sig == 0 and sig == sig_ref,
              f"referencia {rotulo}: assinatura exata")
        check(verificar(a, pub, msg, sig) == 0,
              f"referencia {rotulo}: verify existente aceita")
        # seed e mensagem intactos depois de assinar
        check(a.get("seed_buf", 32) == seed,
              f"referencia {rotulo}: seed nao modificada")
    # determinismo na mensagem grande
    seed = bytes((i * 31 + 5) & 0xFF for i in range(32))
    msg = bytes((i * 13 + 7) & 0xFF for i in range(10000))
    _, _, _, sig1 = assinar(a, seed, msg)
    _, _, _, sig2 = assinar(a, seed, msg)
    check(sig1 == sig2, "determinismo: assinar 2x da o mesmo")
    check(a.get("msg_buf", len(msg)) == msg,
          "mensagem grande nao modificada")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
    a = Asm(code, syms)
    test_vetores(a)
    test_aliases(a)
    test_adulterada(a)
    test_referencia(a)
    print()
    if FAILS:
        print(f"{len(FAILS)} FALHA(S)")
        return 1
    print("TUDO OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
