#!/usr/bin/env python3
"""Provas de tls.S (cliente TLS 1.3, frente C v0.10) no Unicorn.

O que e real aqui: fs4.S (SHA-256), crypto.S (ChaCha20-
Poly1305, X25519, SHA-512) e tls.S inteiro (ClientHello SNI/
ALPN/key_share x25519+p256, HRR, transcript, key schedule,
Certificate/CertificateVerify/Finished, registos AEAD,
KeyUpdate, alertas, close_notify).

O que e STUB em Python (frentes A/B em paralelo, com a ABI
real declarada nos cabecalhos de tls_crypto.S/tls_x509.S):
sha384_hash, aes128/256_gcm_seal/open, p256_public/ecdh,
ecdsa_p256/p384_verify_der, rsa_pss_verify, ed25519_verify
(frente A) e x509_verify_chain (frente B, devolve ok/erro
controlado e regista os argumentos; formato [u32 LE][DER]). Os stubs sao implementacoes Python
independentes (AES-GCM, EC, RSA-PSS, Ed25519 puros), por
isso um handshake completo contra openssl prova a logica
de tls.S mas NAO prova as primitivas das frentes A/B nem a
validacao de cadeia da frente B. tcp_*/net_poll/net_now_ms/
wall_now_unix_ms sao uma ponte para sockets reais locais.

Provas:
 - vetores RFC 8448 (seccao 3) do key schedule;
 - entropia fraca/hook/require_hw;
 - handshakes contra `openssl s_server` local (-www):
   suites chacha/aes128/aes256-sha384, grupos x25519/p256,
   certificados EC P-256/P-384, RSA-2048 (rsa_pss), Ed25519,
   HelloRetryRequest (mask so x25519, servidor so p256);
 - servidor TLS falso em Python (chaves conhecidas):
   echo, NewSessionTicket, KeyUpdate do servidor com
   update_requested, KeyUpdate nosso, close_notify;
 - negativos: registo AEAD adulterado (openssl, byte
   trocado na flight cifrada), Finished errado com AEAD
   valido, CertificateVerify com assinatura errada, ALPN
   diferente, x509 a recusar, sem relogio, hostname mau.

Uso: python3 tools/test_tls.py
Requer: clang, ld.lld, unicorn, openssl.
"""
import base64
import hashlib
import hmac as hmac_mod
import os
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time

sys.path.insert(0, os.path.expanduser("~/.local/unicorn-pkg"))

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
MEM = 0x800000
SENTINEL = BASE + MEM - 0x1000
FAILS = []


def check(cond, msg):
    print(("OK   " if cond else "FALHA ") + msg)
    if not cond:
        FAILS.append(msg)


# ============================================================
# Cripto Python independente (stubs frente A + servidor falso)
# ============================================================
def x25519(scalar, u):
    p = 2**255 - 19
    k = bytearray(scalar)
    k[0] &= 248
    k[31] &= 127
    k[31] |= 64
    n = int.from_bytes(k, "little")
    x1 = int.from_bytes(u, "little") & ((1 << 255) - 1)
    x2, z2, x3, z3, swap = 1, 0, x1, 1, 0
    a24 = 121665
    for t in range(254, -1, -1):
        kt = (n >> t) & 1
        swap ^= kt
        if swap:
            x2, x3 = x3, x2
            z2, z3 = z3, z2
        swap = kt
        a = (x2 + z2) % p
        aa = a * a % p
        b = (x2 - z2) % p
        bb = b * b % p
        e = (aa - bb) % p
        c = (x3 + z3) % p
        d = (x3 - z3) % p
        da = d * a % p
        cb = c * b % p
        x3 = (da + cb) ** 2 % p
        z3 = x1 * (da - cb) ** 2 % p
        x2 = aa * bb % p
        z2 = e * (aa + a24 * e) % p
    if swap:
        x2, x3 = x3, x2
        z2, z3 = z3, z2
    return (x2 * pow(z2, p - 2, p) % p).to_bytes(32, "little")


class Curve:
    def __init__(self, p, a, b, gx, gy, n):
        self.p, self.a, self.b = p, a, b
        self.g = (gx, gy)
        self.n = n

    def add(self, p1, p2):
        if p1 is None:
            return p2
        if p2 is None:
            return p1
        p = self.p
        x1, y1 = p1
        x2, y2 = p2
        if x1 == x2 and (y1 + y2) % p == 0:
            return None
        if p1 == p2:
            m = (3 * x1 * x1 + self.a) * pow(2 * y1, p - 2, p) % p
        else:
            m = (y2 - y1) * pow((x2 - x1) % p, p - 2, p) % p
        x3 = (m * m - x1 - x2) % p
        return (x3, (m * (x1 - x3) - y1) % p)

    def mul(self, k, point=None):
        point = point or self.g
        r = None
        while k:
            if k & 1:
                r = self.add(r, point)
            point = self.add(point, point)
            k >>= 1
        return r

    def on_curve(self, point):
        x, y = point
        p = self.p
        return (y * y - (x * x * x + self.a * x + self.b)) % p == 0


P256 = Curve(
    0xFFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF,
    0xFFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFC,
    0x5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B,
    0x6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296,
    0x4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5,
    0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551)
P384 = Curve(
    0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFFFF0000000000000000FFFFFFFF,
    0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFFFF0000000000000000FFFFFFFC,
    0xB3312FA7E23EE7E4988E056BE3F82D19181D9C6EFE8141120314088F5013875AC656398D8A2ED19D2A85C8EDD3EC2AEF,
    0xAA87CA22BE8B05378EB1C71EF320AD746E1D3B628BA79B9859F741E082542A385502F25DBF55296C3A545E3872760AB7,
    0x3617DE4A96262C6F5D9E98BF9292DC29F8F41DBD289A147CE9DA3113B5F0B8C00A60B1CE1D7E819D7A431D7C90EA0E5F,
    0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFC7634D81F4372DDF581A0DB248B0A77AECEC196ACCC52973)


def ec_pub(curve, priv_bytes):
    d = int.from_bytes(priv_bytes, "big")
    if not 1 <= d < curve.n:
        return None
    x, y = curve.mul(d)
    size = (curve.p.bit_length() + 7) // 8
    return b"\x04" + x.to_bytes(size, "big") + y.to_bytes(size, "big")


def ec_parse_pub(curve, pub):
    size = (curve.p.bit_length() + 7) // 8
    if len(pub) != 2 * size + 1 or pub[0] != 4:
        return None
    x = int.from_bytes(pub[1:1 + size], "big")
    y = int.from_bytes(pub[1 + size:], "big")
    if x >= curve.p or y >= curve.p or not curve.on_curve((x, y)):
        return None
    return (x, y)


def ecdsa_verify(curve, pub, digest, sig_der):
    q = ec_parse_pub(curve, pub)
    if q is None:
        return False
    try:
        tag, body, _ = der_tlv(sig_der, 0)
        if tag != 0x30:
            return False
        tag, r_b, off = der_tlv(body, 0)
        if tag != 0x02:
            return False
        tag, s_b, off = der_tlv(body, off)
        if tag != 0x02 or off != len(body):
            return False
    except Exception:
        return False
    r = int.from_bytes(r_b, "big")
    s = int.from_bytes(s_b, "big")
    n = curve.n
    if not (1 <= r < n and 1 <= s < n):
        return False
    e = int.from_bytes(digest, "big")
    # truncar hash ao tamanho da ordem (FIPS 186-4)
    excess = len(digest) * 8 - n.bit_length()
    if excess > 0:
        e >>= excess
    w = pow(s, n - 2, n)
    point = curve.add(curve.mul(e * w % n), curve.mul(r * w % n, q))
    return point is not None and point[0] % n == r


def ecdsa_sign(curve, priv_bytes, digest):
    d = int.from_bytes(priv_bytes, "big")
    n = curve.n
    e = int.from_bytes(digest, "big")
    while True:
        k = int.from_bytes(os.urandom(48), "big") % (n - 1) + 1
        r = curve.mul(k)[0] % n
        if r == 0:
            continue
        s = pow(k, n - 2, n) * (e + r * d) % n
        if s == 0:
            continue
        break

    def der_int(v):
        b = v.to_bytes((v.bit_length() + 7) // 8 or 1, "big")
        if b[0] & 0x80:
            b = b"\x00" + b
        return b"\x02" + bytes([len(b)]) + b
    body = der_int(r) + der_int(s)
    return b"\x30" + bytes([len(body)]) + body


def der_tlv(data, off):
    if off + 2 > len(data):
        raise ValueError("curto")
    tag = data[off]
    ln = data[off + 1]
    pos = off + 2
    if ln & 0x80:
        n = ln & 0x7F
        if n == 0 or n > 3 or pos + n > len(data):
            raise ValueError("len")
        ln = int.from_bytes(data[pos:pos + n], "big")
        pos += n
    if pos + ln > len(data):
        raise ValueError("overflow")
    return tag, data[pos:pos + ln], pos + ln


def rsa_pss_verify(n_b, e_b, sig, hash_id, msg_hash, salt_len):
    n = int.from_bytes(n_b, "big")
    e = int.from_bytes(e_b, "big")
    k = (n.bit_length() + 7) // 8
    if not 2048 <= n.bit_length() <= 4096 or len(sig) != k:
        return False
    m = pow(int.from_bytes(sig, "big"), e, n).to_bytes(k, "big")
    hashfn = {256: hashlib.sha256, 384: hashlib.sha384,
              512: hashlib.sha512}[hash_id]
    hlen = hashfn().digest_size
    if len(msg_hash) != hlen or k < hlen + hlen + 2:
        return False
    if m[-1] != 0xBC:
        return False
    db = m[:k - hlen - 1]
    h = m[k - hlen - 1:k - 1]
    top_bits = 8 * k - (n.bit_length() - 1)  # emBits=modBits-1
    if db[0] >> (8 - top_bits):
        return False

    def mgf1(seed, length):
        out = b""
        ctr = 0
        while len(out) < length:
            out += hashfn(seed + ctr.to_bytes(4, "big")).digest()
            ctr += 1
        return out[:length]
    mask = mgf1(h, k - hlen - 1)
    db = bytes(a ^ b for a, b in zip(db, mask))
    db = bytes([db[0] & (0xFF >> top_bits)]) + db[1:]
    # DB = PS(zeros) || 01 || salt(salt_len)
    if salt_len < 0:
        salt_len = hlen
    if db[:k - hlen - salt_len - 2] != bytes(k - hlen - salt_len - 2):
        return False
    if db[k - hlen - salt_len - 2] != 1:
        return False
    salt = db[k - hlen - salt_len - 1:]
    return hashfn(bytes(8) + msg_hash + salt).digest() == h


def ed25519_verify(pub, msg, sig):
    p = 2**255 - 19
    d = -121665 * pow(121666, p - 2, p) % p
    by = 4 * pow(5, p - 2, p) % p
    bx = pow((by * by - 1) * pow(d * by * by + 1, p - 2, p) % p,
             (p + 3) // 8, p)
    if (bx * bx - (by * by - 1) * pow(d * by * by + 1, p - 2, p)) % p:
        bx = bx * pow(2, (p - 1) // 4, p) % p
    if bx & 1:
        bx = p - bx
    base = (bx, by)

    def add(p1, p2):
        x1, y1 = p1
        x2, y2 = p2
        t = d * x1 * x2 * y1 * y2 % p
        return ((x1 * y2 + x2 * y1) * pow(1 + t, p - 2, p) % p,
                (y1 * y2 + x1 * x2) * pow(1 - t, p - 2, p) % p)

    def mul(k, point):
        r = (0, 1)
        while k:
            if k & 1:
                r = add(r, point)
            point = add(point, point)
            k >>= 1
        return r

    def decode(data):
        y = int.from_bytes(data, "little") & ((1 << 255) - 1)
        sign = data[31] >> 7
        if y >= p:
            return None
        x = pow((y * y - 1) * pow(d * y * y + 1, p - 2, p) % p,
                (p + 3) // 8, p)
        if (x * x - (y * y - 1) * pow(d * y * y + 1, p - 2, p)) % p:
            x = x * pow(2, (p - 1) // 4, p) % p
        if (x * x - (y * y - 1) * pow(d * y * y + 1, p - 2, p)) % p:
            return None
        if (x & 1) != sign:
            x = p - x
        return (x, y)
    if len(pub) != 32 or len(sig) != 64:
        return False
    a_point = decode(pub)
    r_point = decode(sig[:32])
    s = int.from_bytes(sig[32:], "little")
    order = 2**252 + 27742317777372353535851937790883648493
    if a_point is None or r_point is None or s >= order:
        return False
    h = int.from_bytes(hashlib.sha512(sig[:32] + pub + msg).digest(),
                       "little")
    return mul(s, base) == add(r_point, mul(h, a_point))


# --- AES-GCM puro (stub frente A) ---
def _gf_mul(a, b):
    r = 0
    for _ in range(8):
        if b & 1:
            r ^= a
        a = ((a << 1) ^ 0x11B) & 0xFF if a & 0x80 else a << 1
        b >>= 1
    return r


def _aes_sbox():
    box = []
    for i in range(256):
        inv = 0 if i == 0 else pow(i, 254, 257) if False else None
        # inverso em GF(2^8) por forca bruta pequena
        if i:
            for j in range(1, 256):
                if _gf_mul(i, j) == 1:
                    inv = j
                    break
        s = inv
        for rot in (1, 2, 3, 4):
            s ^= ((inv << rot) | (inv >> (8 - rot))) & 0xFF
        box.append((s ^ 0x63) & 0xFF)
    return box


_SBOX = _aes_sbox()
_RCON = [1, 2, 4, 8, 16, 32, 64, 128, 27, 54, 108, 216, 171, 77]


def aes_block(key, block):
    nk = len(key) // 4
    nr = nk + 6
    w = [list(key[i:i + 4]) for i in range(0, len(key), 4)]
    for i in range(nk, 4 * (nr + 1)):
        t = list(w[i - 1])
        if i % nk == 0:
            t = [_SBOX[t[1]] ^ _RCON[i // nk - 1], _SBOX[t[2]],
                 _SBOX[t[3]], _SBOX[t[0]]]
        elif nk > 6 and i % nk == 4:
            t = [_SBOX[c] for c in t]
        w.append([a ^ b for a, b in zip(w[i - nk], t)])
    state = [[block[r + 4 * c] for c in range(4)] for r in range(4)]

    def add_rk(rnd):
        for c in range(4):
            for r in range(4):
                state[r][c] ^= w[rnd * 4 + c][r]
    add_rk(0)
    for rnd in range(1, nr + 1):
        for r in range(4):
            for c in range(4):
                state[r][c] = _SBOX[state[r][c]]
        for r in range(4):
            state[r] = state[r][r:] + state[r][:r]
        if rnd < nr:
            for c in range(4):
                col = [state[r][c] for r in range(4)]
                state[0][c] = _gf_mul(col[0], 2) ^ _gf_mul(col[1], 3) \
                    ^ col[2] ^ col[3]
                state[1][c] = col[0] ^ _gf_mul(col[1], 2) \
                    ^ _gf_mul(col[2], 3) ^ col[3]
                state[2][c] = col[0] ^ col[1] ^ _gf_mul(col[2], 2) \
                    ^ _gf_mul(col[3], 3)
                state[3][c] = _gf_mul(col[0], 3) ^ col[1] ^ col[2] \
                    ^ _gf_mul(col[3], 2)
        add_rk(rnd)
    return bytes(state[r][c] for c in range(4) for r in range(4))


def _ghash(h, data):
    hint = int.from_bytes(h, "big")
    r_poly = 0xE1000000000000000000000000000000

    def mul(x, y):
        z = 0
        v = y
        for i in range(128):
            if (x >> (127 - i)) & 1:
                z ^= v
            if v & 1:
                v = (v >> 1) ^ r_poly
            else:
                v >>= 1
        return z
    y = 0
    for i in range(0, len(data), 16):
        blk = data[i:i + 16].ljust(16, b"\x00")
        y = mul(y ^ int.from_bytes(blk, "big"), hint)
    return y.to_bytes(16, "big")


def aes_gcm_seal(key, nonce, aad, plain):
    h = aes_block(key, bytes(16))
    j0 = nonce + b"\x00\x00\x00\x01"
    out = b""
    ctr = 2
    for i in range(0, len(plain), 16):
        cb = nonce + ctr.to_bytes(4, "big")
        ks = aes_block(key, cb)
        blk = plain[i:i + 16]
        out += bytes(a ^ b for a, b in zip(blk, ks))
        ctr += 1
    lens = (len(aad) * 8).to_bytes(8, "big") \
        + (len(out) * 8).to_bytes(8, "big")
    pad = lambda d: d + bytes((-len(d)) % 16)
    s = _ghash(h, pad(aad) + pad(out) + lens)
    tag = bytes(a ^ b for a, b in zip(s, aes_block(key, j0)))
    return out, tag


def aes_gcm_open(key, nonce, aad, cipher, tag):
    # verificar tag recomputando sobre o cifrado
    h = aes_block(key, bytes(16))
    j0 = nonce + b"\x00\x00\x00\x01"
    lens = (len(aad) * 8).to_bytes(8, "big") \
        + (len(cipher) * 8).to_bytes(8, "big")
    pad = lambda d: d + bytes((-len(d)) % 16)
    s = _ghash(h, pad(aad) + pad(cipher) + lens)
    expect = bytes(a ^ b for a, b in zip(s, aes_block(key, j0)))
    if not hmac_mod.compare_digest(expect, tag):
        return None
    out = b""
    ctr = 2
    for i in range(0, len(cipher), 16):
        cb = nonce + ctr.to_bytes(4, "big")
        ks = aes_block(key, cb)
        blk = cipher[i:i + 16]
        out += bytes(a ^ b for a, b in zip(blk, ks))
        ctr += 1
    return out


# --- ChaCha20-Poly1305 (servidor falso) ---
def _chacha_block(key, nonce, counter):
    consts = [0x61707865, 0x3320646E, 0x79622D32, 0x6B206574]
    state = consts + list(struct.unpack("<8I", key)) + [counter] \
        + list(struct.unpack("<3I", nonce))
    x = state[:]

    def qr(a, b, c, d):
        x[a] = (x[a] + x[b]) & 0xFFFFFFFF
        x[d] = ((x[d] ^ x[a]) << 16 | (x[d] ^ x[a]) >> 16) & 0xFFFFFFFF
        x[c] = (x[c] + x[d]) & 0xFFFFFFFF
        x[b] = ((x[b] ^ x[c]) << 12 | (x[b] ^ x[c]) >> 20) & 0xFFFFFFFF
        x[a] = (x[a] + x[b]) & 0xFFFFFFFF
        x[d] = ((x[d] ^ x[a]) << 8 | (x[d] ^ x[a]) >> 24) & 0xFFFFFFFF
        x[c] = (x[c] + x[d]) & 0xFFFFFFFF
        x[b] = ((x[b] ^ x[c]) << 7 | (x[b] ^ x[c]) >> 25) & 0xFFFFFFFF
    for _ in range(10):
        qr(0, 4, 8, 12); qr(1, 5, 9, 13); qr(2, 6, 10, 14); qr(3, 7, 11, 15)
        qr(0, 5, 10, 15); qr(1, 6, 11, 12); qr(2, 7, 8, 13); qr(3, 4, 9, 14)
    return struct.pack("<16I", *[((x[i] + state[i]) & 0xFFFFFFFF)
                                 for i in range(16)])


def _chacha_xor(key, nonce, counter, data):
    out = b""
    for i in range(0, len(data), 64):
        ks = _chacha_block(key, nonce, counter)
        blk = data[i:i + 64]
        out += bytes(a ^ b for a, b in zip(blk, ks))
        counter += 1
    return out


def _poly1305(key, msg):
    r = int.from_bytes(key[:16], "little") \
        & 0x0FFFFFFC0FFFFFFC0FFFFFFC0FFFFFFF
    s = int.from_bytes(key[16:], "little")
    acc = 0
    for i in range(0, len(msg), 16):
        blk = msg[i:i + 16]
        acc += int.from_bytes(blk, "little") + (1 << (8 * len(blk)))
        acc = (r * acc) % ((1 << 130) - 5)
    return ((acc + s) % (1 << 128)).to_bytes(16, "little")


def chacha_seal(key, nonce, aad, plain):
    cipher = _chacha_xor(key, nonce, 1, plain)
    poly_key = _chacha_block(key, nonce, 0)[:32]
    pad = lambda d: bytes((-len(d)) % 16)
    mac_data = aad + pad(aad) + cipher + pad(cipher) \
        + len(aad).to_bytes(8, "little") \
        + len(cipher).to_bytes(8, "little")
    return cipher, _poly1305(poly_key, mac_data)


def chacha_open(key, nonce, aad, cipher, tag):
    poly_key = _chacha_block(key, nonce, 0)[:32]
    pad = lambda d: bytes((-len(d)) % 16)
    mac_data = aad + pad(aad) + cipher + pad(cipher) \
        + len(aad).to_bytes(8, "little") \
        + len(cipher).to_bytes(8, "little")
    if not hmac_mod.compare_digest(_poly1305(poly_key, mac_data), tag):
        return None
    return _chacha_xor(key, nonce, 1, cipher)


# --- HKDF TLS 1.3 (referencia Python) ---
def hkdf_extract(salt, ikm, hashfn=hashlib.sha256):
    return hmac_mod.new(salt, ikm, hashfn).digest()


def expand_label(secret, label, ctx, length, hashfn=hashlib.sha256):
    info = length.to_bytes(2, "big") + bytes([len(b"tls13 " + label)]) \
        + b"tls13 " + label + bytes([len(ctx)]) + ctx
    out, t, i = b"", b"", 1
    while len(out) < length:
        t = hmac_mod.new(secret, t + info + bytes([i]), hashfn).digest()
        out += t
        i += 1
    return out[:length]


def derive_secret(secret, label, transcript_hash, hashfn=hashlib.sha256):
    return expand_label(secret, label, transcript_hash,
                        hashfn().digest_size, hashfn)


# ============================================================
# Harness Unicorn + ponte TCP + stubs A/B
# ============================================================
STUB_NAMES = [
    "tcp_connect", "tcp_send", "tcp_recv", "tcp_close", "net_poll",
    "net_now_ms", "wall_now_unix_ms", "entropy_hook_stub",
    "sha384_hash", "aes128_gcm_seal", "aes128_gcm_open",
    "aes256_gcm_seal", "aes256_gcm_open", "p256_public", "p256_ecdh",
    "ecdsa_p256_verify_der", "ecdsa_p384_verify_der", "rsa_pss_verify",
    "ed25519_verify", "x509_verify_chain",
]
STUBS = """
.section .bss,"aw",@nobits
.align 3
tcp_state: .word 0
tcp_eof: .word 0
hal_board: .word 0
buf1: .space 20000
buf2: .space 20000
buf3: .space 20000
ip_buf: .space 4
host_buf: .space 256
.section .text,"ax",@progbits
.globl _start
_start: ret
""" + "".join("%s: ret\n" % n for n in STUB_NAMES)


def build(tmp):
    src = os.path.join(tmp, "t.S")
    with open(src, "w") as f:
        f.write(STUBS)
        for nome in ("fs4.S", "crypto.S", "tls.S"):
            with open(os.path.join(ROOT, nome)) as g:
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


class Bridge:
    """Socket real por tras de tcp_*; regista e pode adulterar."""

    def __init__(self, tamper_aead=False):
        self.sock = None
        self.c2s = bytearray()
        self.s2c = bytearray()
        self.rxbuf = bytearray()
        self.tamper_aead = tamper_aead
        self.tampered = False
        self.eof = False

    def connect(self, port):
        self.sock = socket.create_connection(("127.0.0.1", port),
                                             timeout=10)
        self.sock.settimeout(0.05)
        return 0

    def send(self, data):
        self.c2s += data
        self.sock.sendall(data)
        return len(data)

    def _fill(self):
        try:
            data = self.sock.recv(65536)
        except (socket.timeout, TimeoutError):
            return
        except OSError:
            self.eof = True
            return
        if not data:
            self.eof = True
            return
        self.s2c += data
        self.rxbuf += data
        if self.tamper_aead and not self.tampered:
            self._tamper()

    def _tamper(self):
        # trocar um byte dentro do primeiro registo cifrado
        buf = self.rxbuf
        off = 0
        while off + 5 <= len(buf):
            rtype = buf[off]
            rlen = struct.unpack(">H", buf[off + 3:off + 5])[0]
            if rtype == 23 and off + 5 + 12 < len(buf):
                buf[off + 5 + 10] ^= 0x01
                self.tampered = True
                return
            off += 5 + rlen

    def recv(self, maxlen):
        if not self.rxbuf and not self.eof:
            self._fill()
        if self.rxbuf:
            n = min(maxlen, len(self.rxbuf))
            data = bytes(self.rxbuf[:n])
            del self.rxbuf[:n]
            return data
        return b""

    def close(self):
        if self.sock:
            try:
                self.sock.close()
            except OSError:
                pass
            self.sock = None


class Asm:
    def __init__(self, code, syms):
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        from unicorn.arm64_const import UC_ARM64_REG_SP
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, code)
        self.syms = syms
        self.uc.reg_write(UC_ARM64_REG_SP, BASE + MEM - 0x10000)
        self.bridge = None
        self.wall_override = None
        self.x509_mode = 0          # 0 ok, senao codigo de erro
        self.x509_args = None
        self.entropy_calls = 0
        self.hook_error = None
        addrs = [syms[n] for n in STUB_NAMES]
        from unicorn import UC_HOOK_CODE
        self.uc.hook_add(UC_HOOK_CODE, self._hook,
                         begin=min(addrs), end=max(addrs) + 4)
        self.stub_by_addr = {syms[n]: n for n in STUB_NAMES}

    # --- memoria/registos ---
    def put(self, sym, data):
        self.uc.mem_write(self.syms[sym], data)
        return self.syms[sym]

    def get(self, sym, n):
        return bytes(self.uc.mem_read(self.syms[sym], n))

    def poke_word(self, sym, val):
        self.uc.mem_write(self.syms[sym],
                          struct.pack("<i", val))

    def poke_quad(self, sym, val):
        self.uc.mem_write(self.syms[sym],
                          struct.pack("<Q", val & 0xFFFFFFFFFFFFFFFF))

    def peek_word(self, sym):
        return struct.unpack("<i", self.get(sym, 4))[0]

    def mem(self, addr, n):
        return bytes(self.uc.mem_read(addr, n))

    def call(self, name, *args):
        from unicorn import arm64_const as C
        regs = [C.UC_ARM64_REG_X0, C.UC_ARM64_REG_X1, C.UC_ARM64_REG_X2,
                C.UC_ARM64_REG_X3, C.UC_ARM64_REG_X4, C.UC_ARM64_REG_X5,
                C.UC_ARM64_REG_X6, C.UC_ARM64_REG_X7]
        for reg, val in zip(regs, args):
            self.uc.reg_write(reg, val & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(C.UC_ARM64_REG_X30, SENTINEL)
        self.hook_error = None
        self.uc.emu_start(self.syms[name], SENTINEL,
                          timeout=60_000_000, count=900_000_000)
        if self.hook_error:
            raise RuntimeError("hook: %r" % (self.hook_error,))
        return self.uc.reg_read(C.UC_ARM64_REG_X0) & 0xFFFFFFFF

    def call_signed(self, name, *args):
        v = self.call(name, *args)
        return v - 2**32 if v >= 2**31 else v

    # --- hooks (stubs) ---
    def _hook(self, uc, address, size, _data):
        name = self.stub_by_addr.get(address)
        if name is None:
            return
        from unicorn import arm64_const as C
        regs = [C.UC_ARM64_REG_X0, C.UC_ARM64_REG_X1, C.UC_ARM64_REG_X2,
                C.UC_ARM64_REG_X3, C.UC_ARM64_REG_X4, C.UC_ARM64_REG_X5,
                C.UC_ARM64_REG_X6, C.UC_ARM64_REG_X7]
        args = [uc.reg_read(r) for r in regs]
        try:
            ret = getattr(self, "stub_" + name)(*args)
        except Exception as exc:            # nao esconder falhas
            self.hook_error = exc
            uc.emu_stop()
            return
        uc.reg_write(C.UC_ARM64_REG_X0, ret & 0xFFFFFFFFFFFFFFFF)
        uc.reg_write(C.UC_ARM64_REG_PC, uc.reg_read(C.UC_ARM64_REG_X30))

    # TCP / tempo
    def stub_tcp_connect(self, ip_ptr, port, *a):
        if self.bridge is None:
            return 3
        rc = self.bridge.connect(port & 0xFFFF)
        self.poke_word("tcp_state", 2)
        self.poke_word("tcp_eof", 0)
        return rc

    def stub_tcp_send(self, buf, length, *a):
        if self.bridge is None or self.bridge.sock is None:
            return 0
        return self.bridge.send(self.mem(buf, length & 0xFFFFFFFF))

    def stub_tcp_recv(self, buf, maxlen, *a):
        if self.bridge is None:
            return 0
        data = self.bridge.recv(maxlen & 0xFFFFFFFF)
        if data:
            self.uc.mem_write(buf, data)
            return len(data)
        if self.bridge.eof:
            self.poke_word("tcp_eof", 1)
        return 0

    def stub_tcp_close(self, *a):
        if self.bridge:
            self.bridge.close()
        self.poke_word("tcp_state", 0)
        return 0

    def stub_net_poll(self, *a):
        return 0

    def stub_net_now_ms(self, *a):
        return int(time.monotonic() * 1000)

    def stub_wall_now_unix_ms(self, *a):
        if self.wall_override is not None:
            return self.wall_override
        return int(time.time() * 1000)

    def stub_entropy_hook_stub(self, buf, length, *a):
        self.entropy_calls += 1
        self.uc.mem_write(buf, os.urandom(length & 0xFFFFFFFF))
        return 0

    # Frente A
    def stub_sha384_hash(self, buf, length, out, *a):
        data = self.mem(buf, length)
        self.uc.mem_write(out, hashlib.sha384(data).digest())
        return 0

    def _aead(self, keylen, seal, args):
        key_p, nonce_p, aad_p, aad_len, in_p, length, out_p, tag_p = args
        key = self.mem(key_p, keylen)
        nonce = self.mem(nonce_p, 12)
        aad = self.mem(aad_p, aad_len)
        data = self.mem(in_p, length)
        if seal:
            cipher, tag = aes_gcm_seal(key, nonce, aad, data)
            self.uc.mem_write(out_p, cipher)
            self.uc.mem_write(tag_p, tag)
            return 0
        plain = aes_gcm_open(key, nonce, aad, data,
                             self.mem(tag_p, 16))
        if plain is None:
            return -1
        self.uc.mem_write(out_p, plain)
        return 0

    def stub_aes128_gcm_seal(self, *a):
        return self._aead(16, True, a)

    def stub_aes128_gcm_open(self, *a):
        return self._aead(16, False, a)

    def stub_aes256_gcm_seal(self, *a):
        return self._aead(32, True, a)

    def stub_aes256_gcm_open(self, *a):
        return self._aead(32, False, a)

    def stub_p256_public(self, priv, out, *a):
        pub = ec_pub(P256, self.mem(priv, 32))
        if pub is None:
            return -1
        self.uc.mem_write(out, pub)
        return 0

    def stub_p256_ecdh(self, priv, peer, out, *a):
        d = int.from_bytes(self.mem(priv, 32), "big")
        point = ec_parse_pub(P256, self.mem(peer, 65))
        if point is None or not 1 <= d < P256.n:
            return -1
        shared = P256.mul(d, point)
        if shared is None:
            return -1
        self.uc.mem_write(out, shared[0].to_bytes(32, "big"))
        return 0

    def stub_ecdsa_p256_verify_der(self, pub, digest, dlen,
                                   sig, sig_len, *a):
        ok = ecdsa_verify(P256, self.mem(pub, 65),
                          self.mem(digest, dlen),
                          self.mem(sig, sig_len))
        return 0 if ok else -1

    def stub_ecdsa_p384_verify_der(self, pub, digest, dlen,
                                   sig, sig_len, *a):
        ok = ecdsa_verify(P384, self.mem(pub, 97),
                          self.mem(digest, dlen),
                          self.mem(sig, sig_len))
        return 0 if ok else -1

    def stub_rsa_pss_verify(self, n_p, n_len, e_p, e_len, sig_p,
                            digest_p, hash_id, salt_len, *a):
        # sig_len = n_len; digest_len deriva do hash_id
        hlen = {256: 32, 384: 48, 512: 64}[hash_id]
        if salt_len >= 2**31:
            salt_len -= 2**32
        ok = rsa_pss_verify(self.mem(n_p, n_len),
                            self.mem(e_p, e_len),
                            self.mem(sig_p, n_len), hash_id,
                            self.mem(digest_p, hlen), salt_len)
        return 0 if ok else -1

    def stub_ed25519_verify(self, pub, msg, msg_len, sig, *a):
        ok = ed25519_verify(self.mem(pub, 32), self.mem(msg, msg_len),
                            self.mem(sig, 64))
        return 0 if ok else -1

    # Frente B
    def stub_x509_verify_chain(self, certs, total, host, host_len,
                               epoch, *a):
        data = self.mem(certs, total)
        parsed = []
        off = 0
        while off < len(data):
            ln = int.from_bytes(data[off:off + 4], "little")
            parsed.append(data[off + 4:off + 4 + ln])
            off += 4 + ln
        self.x509_args = {
            "certs": parsed,
            "hostname": self.mem(host, host_len),
            "epoch": epoch,
        }
        return self.x509_mode

    # --- atalhos de ligacao ---
    def tls_connect(self, port, hostname=b"localhost"):
        self.put("ip_buf", socket.inet_aton("127.0.0.1"))
        self.put("host_buf", hostname)
        return self.call_signed("tls_connect", self.syms["ip_buf"],
                                port, self.syms["host_buf"],
                                len(hostname))

    def tls_send(self, data):
        self.put("buf1", data)
        return self.call_signed("tls_send", self.syms["buf1"], len(data))

    def tls_recv(self, maxlen=8192):
        rc = self.call_signed("tls_recv", self.syms["buf2"], maxlen)
        if rc > 0:
            return rc, self.get("buf2", rc)
        return rc, b""

    def recv_all(self, timeout=8.0):
        data = b""
        end = time.time() + timeout
        while time.time() < end:
            rc, chunk = self.tls_recv()
            if rc > 0:
                data += chunk
                continue
            if rc < 0:
                break
            time.sleep(0.02)
        return data


# ============================================================
# openssl s_server local
# ============================================================
def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def make_cert(tmp, name, key_args):
    key = os.path.join(tmp, name + ".key")
    crt = os.path.join(tmp, name + ".crt")
    subprocess.run(
        ["openssl", "req", "-x509", "-newkey"] + key_args
        + ["-keyout", key, "-out", crt, "-days", "2", "-nodes",
           "-subj", "/CN=localhost",
           "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1"],
        check=True, capture_output=True)
    return crt, key


def pem_der(path):
    text = open(path).read()
    b64 = "".join(l for l in text.splitlines()
                  if l and not l.startswith("-----"))
    return base64.b64decode(b64)


class OpensslServer:
    def __init__(self, crt, key, suite=None, groups=None, alpn="http/1.1"):
        self.port = free_port()
        args = ["openssl", "s_server", "-accept", str(self.port),
                "-cert", crt, "-key", key, "-tls1_3", "-www"]
        if suite:
            args += ["-ciphersuites", suite]
        if groups:
            args += ["-groups", groups]
        if alpn:
            args += ["-alpn", alpn]
        self.proc = subprocess.Popen(args, stdout=subprocess.DEVNULL,
                                     stderr=subprocess.DEVNULL)
        deadline = time.time() + 5
        while time.time() < deadline:
            try:
                probe = socket.create_connection(("127.0.0.1", self.port),
                                                 timeout=0.2)
                probe.close()
                return
            except OSError:
                time.sleep(0.05)
        raise RuntimeError("openssl s_server nao arrancou")

    def stop(self):
        self.proc.terminate()
        try:
            self.proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            self.proc.kill()


def openssl_scenario(asm, crt, key, suite_name, suite_id, groups,
                     label, tamper=False, expect=0):
    srv = OpensslServer(crt, key, suite=suite_name, groups=groups)
    try:
        asm.bridge = Bridge(tamper_aead=tamper)
        asm.x509_args = None
        rc = asm.tls_connect(srv.port)
        check(rc == expect, "%s: tls_connect=%d (esperado %d, erro=%d)"
              % (label, rc, expect, asm.call_signed("tls_last_error")))
        if rc != 0 or expect != 0:
            return rc
        got_suite = asm.call("tls_get_suite")
        check(got_suite == suite_id,
              "%s: suite 0x%04x" % (label, got_suite))
        n = asm.call_signed("tls_alpn", asm.syms["buf3"], 32)
        check(asm.get("buf3", n) == b"http/1.1",
              "%s: ALPN http/1.1" % label)
        check(asm.x509_args is not None
              and asm.x509_args["hostname"] == b"localhost"
              and len(asm.x509_args["certs"]) >= 1
              and asm.x509_args["certs"][0][0] == 0x30
              and abs(asm.x509_args["epoch"] - time.time()) < 120,
              "%s: x509_verify_chain chamado (folha DER, host, epoch)"
              % label)
        req = b"GET / HTTP/1.0\r\nHost: localhost\r\n\r\n"
        sent = asm.tls_send(req)
        check(sent == len(req), "%s: tls_send %d" % (label, sent))
        data = asm.recv_all()
        check(data.startswith(b"HTTP/1.0 200"),
              "%s: resposta HTTP via TLS (%d bytes)" % (label, len(data)))
        check(asm.call_signed("tls_close") == 0, "%s: tls_close" % label)
        return rc
    finally:
        if asm.bridge:
            asm.bridge.close()
        srv.stop()


# ============================================================
# Servidor TLS falso (chaves conhecidas, suite chacha/x25519)
# ============================================================
def hs_msg(mtype, body):
    return bytes([mtype]) + len(body).to_bytes(3, "big") + body


def record(rtype, payload, version=0x0303):
    return bytes([rtype]) + version.to_bytes(2, "big") \
        + len(payload).to_bytes(2, "big") + payload


class FakeServer(threading.Thread):
    """Um handshake TLS 1.3 minimo e controlavel.

    opcoes: bad_finished, bad_cv, alpn (bytes ou None),
    script: funcao(server) apos handshake do cliente.
    """

    def __init__(self, cert_der, ec_priv, **opts):
        super().__init__(daemon=True)
        self.cert_der = cert_der
        self.ec_priv = ec_priv
        self.opts = opts
        self.port = free_port()
        self.error = None
        self.seen = {}
        self.rxbuf = b""
        self.listener = socket.socket()
        self.listener.setsockopt(socket.SOL_SOCKET,
                                 socket.SO_REUSEADDR, 1)
        self.listener.bind(("127.0.0.1", self.port))
        self.listener.listen(1)
        self.listener.settimeout(15)

    # -- transporte --
    def read_record(self):
        while len(self.rxbuf) < 5:
            data = self.sock.recv(65536)
            if not data:
                raise ConnectionError("EOF a ler cabecalho")
            self.rxbuf += data
        rlen = struct.unpack(">H", self.rxbuf[3:5])[0]
        while len(self.rxbuf) < 5 + rlen:
            data = self.sock.recv(65536)
            if not data:
                raise ConnectionError("EOF a ler registo")
            self.rxbuf += data
        rec = self.rxbuf[:5 + rlen]
        self.rxbuf = self.rxbuf[5 + rlen:]
        return rec[0], rec[:5], rec[5:]

    def seal(self, key, iv, seq, inner_type, data):
        nonce = bytes(a ^ b for a, b in
                      zip(iv, bytes(4) + seq.to_bytes(8, "big")))
        plain = data + bytes([inner_type])
        header = b"\x17\x03\x03" + (len(plain) + 16).to_bytes(2, "big")
        cipher, tag = chacha_seal(key, nonce, header, plain)
        return header + cipher + tag

    def open_rec(self, key, iv, seq):
        while True:
            rtype, header, payload = self.read_record()
            if rtype == 20:
                continue
            if rtype != 23:
                raise ConnectionError("registo claro inesperado %d" % rtype)
            nonce = bytes(a ^ b for a, b in
                          zip(iv, bytes(4) + seq.to_bytes(8, "big")))
            plain = chacha_open(key, nonce, header,
                                payload[:-16], payload[-16:])
            if plain is None:
                raise ConnectionError("AEAD do cliente nao abre")
            plain = plain.rstrip(b"\x00")
            return plain[-1], plain[:-1]

    def run(self):
        try:
            self._run()
        except Exception as exc:
            self.error = exc
        finally:
            try:
                self.sock.close()
            except Exception:
                pass

    def _run(self):
        self.sock, _ = self.listener.accept()
        self.sock.settimeout(15)
        self.listener.close()
        if self.opts.get("starttls"):
            self.sock.sendall(b"220 pronto\r\n")
            line = b""
            while not line.endswith(b"\n"):
                chunk = self.sock.recv(1024)
                if not chunk:
                    raise ConnectionError("EOF no STARTTLS")
                line += chunk
            assert line.strip() == b"STARTTLS", line
            self.sock.sendall(b"220 ok\r\n")
        # ClientHello (+CCS); opcional HRR com cookie
        def read_ch():
            rtype, _h, payload = self.read_record()
            assert rtype == 22, rtype
            ch = payload
            body = ch[4:]
            sid_len = body[34]
            session_id = body[35:35 + sid_len]
            pos = 35 + sid_len
            suites_len = struct.unpack(">H", body[pos:pos + 2])[0]
            pos += 2 + suites_len
            comp_len = body[pos]
            pos += 1 + comp_len
            ext_len = struct.unpack(">H", body[pos:pos + 2])[0]
            pos += 2
            ext_end = pos + ext_len
            shares = {}
            cookie = None
            while pos < ext_end:
                etype, elen = struct.unpack(">HH", body[pos:pos + 4])
                edata = body[pos + 4:pos + 4 + elen]
                if etype == 0:
                    self.seen["sni"] = edata[5:]
                elif etype == 16:
                    self.seen["alpn"] = edata
                elif etype == 44:
                    clen = struct.unpack(">H", edata[:2])[0]
                    cookie = edata[2:2 + clen]
                elif etype == 51:
                    lst = struct.unpack(">H", edata[:2])[0]
                    p = 2
                    while p < 2 + lst:
                        group, glen = struct.unpack(">HH",
                                                    edata[p:p + 4])
                        shares[group] = edata[p + 4:p + 4 + glen]
                        p += 4 + glen
                pos += 4 + elen
            return ch, session_id, shares, cookie
        ch, session_id, shares, _cookie = read_ch()
        transcript_prefix = None
        group = 0x001D
        if self.opts.get("hrr_cookie"):
            cookie = b"cookie-de-teste-1234"
            # key_share HRR: tipo+len+grupo (sem share)
            hrr_exts = struct.pack(">HHH", 43, 2, 0x0304) \
                + struct.pack(">HHH", 51, 2, 0x0017) \
                + struct.pack(">HHH", 44, len(cookie) + 2,
                              len(cookie)) + cookie
            hrr_random = bytes.fromhex(
                "cf21ad74e59a6111be1d8c021e65b891c2a211167abb8c5e"
                "079e09e2c8a8339c")
            hrr_body = b"\x03\x03" + hrr_random \
                + bytes([len(session_id)]) + session_id \
                + b"\x13\x03\x00" \
                + len(hrr_exts).to_bytes(2, "big") + hrr_exts
            hrr = hs_msg(2, hrr_body)
            self.sock.sendall(record(22, hrr))
            # CCS do cliente apos CH1 pode vir antes do CH2
            ch2 = None
            while ch2 is None:
                rtype, _h, payload = self.read_record()
                if rtype == 20:
                    continue
                assert rtype == 22
                # repor no buffer p/ read_ch reler o registo
                self.rxbuf = record(22, payload) + self.rxbuf
                ch2, session_id, shares, cookie2 = read_ch()
            self.seen["cookie_echo"] = cookie2
            assert cookie2 == cookie, cookie2
            assert 0x0017 in shares, shares.keys()
            group = 0x0017
            ch_hash = hashlib.sha256(ch).digest()
            transcript_prefix = hs_msg(254, ch_hash) + hrr + ch2
            ch = ch2
        client_share = shares[group]
        # ServerHello
        if group == 0x0017:
            priv = os.urandom(32)
            while not 1 <= int.from_bytes(priv, "big") < P256.n:
                priv = os.urandom(32)
            pub = ec_pub(P256, priv)
            peer = ec_parse_pub(P256, client_share)
            shared = P256.mul(int.from_bytes(priv, "big"),
                              peer)[0].to_bytes(32, "big")
        else:
            priv = os.urandom(32)
            pub = x25519(priv, bytes([9]) + bytes(31))
            shared = x25519(priv, client_share)
        ks_ext = struct.pack(">HHHH", 51, len(pub) + 4, group,
                             len(pub)) + pub
        exts = struct.pack(">HHH", 43, 2, 0x0304) + ks_ext
        sh_body = b"\x03\x03" + os.urandom(32) \
            + bytes([len(session_id)]) + session_id \
            + b"\x13\x03\x00" + len(exts).to_bytes(2, "big") + exts
        sh = hs_msg(2, sh_body)
        self.sock.sendall(record(22, sh))
        self.sock.sendall(record(20, b"\x01"))
        transcript = (transcript_prefix or ch) + sh
        early = hkdf_extract(bytes(32), bytes(32))
        derived = derive_secret(early, b"derived",
                                hashlib.sha256(b"").digest())
        hs_secret = hkdf_extract(derived, shared)
        th = hashlib.sha256(transcript).digest()
        c_hs = derive_secret(hs_secret, b"c hs traffic", th)
        s_hs = derive_secret(hs_secret, b"s hs traffic", th)
        self.c_hs_key = expand_label(c_hs, b"key", b"", 32)
        self.c_hs_iv = expand_label(c_hs, b"iv", b"", 12)
        s_key = expand_label(s_hs, b"key", b"", 32)
        s_iv = expand_label(s_hs, b"iv", b"", 12)
        # EncryptedExtensions
        alpn = self.opts.get("alpn", b"http/1.1")
        ee_exts = b""
        if alpn is not None:
            proto = bytes([len(alpn)]) + alpn
            ee_exts = struct.pack(">HHH", 16, len(proto) + 2,
                                  len(proto)) + proto
        ee = hs_msg(8, len(ee_exts).to_bytes(2, "big") + ee_exts)
        cr = b""
        if self.opts.get("cert_request"):
            cr = hs_msg(13, b"\x00\x00\x00")
        cert_body = b"\x00" + (len(self.cert_der) + 5).to_bytes(3, "big") \
            + len(self.cert_der).to_bytes(3, "big") + self.cert_der \
            + b"\x00\x00"
        cert = hs_msg(11, cert_body)
        transcript += ee + cr + cert
        # CertificateVerify
        content = b" " * 64 + b"TLS 1.3, server CertificateVerify" \
            + b"\x00" + hashlib.sha256(transcript).digest()
        digest = hashlib.sha256(content).digest()
        if self.opts.get("bad_cv"):
            digest = hashlib.sha256(b"conteudo errado").digest()
        sig = ecdsa_sign(P256, self.ec_priv, digest)
        cv = hs_msg(15, b"\x04\x03" + len(sig).to_bytes(2, "big") + sig)
        transcript += cv
        # Finished
        fin_key = expand_label(s_hs, b"finished", b"", 32)
        verify = hmac_mod.new(fin_key,
                              hashlib.sha256(transcript).digest(),
                              hashlib.sha256).digest()
        if self.opts.get("bad_finished"):
            verify = bytes([verify[0] ^ 1]) + verify[1:]
        fin = hs_msg(20, verify)
        transcript += fin
        # flight em dois registos (reassembly entre registos)
        self.sock.sendall(self.seal(s_key, s_iv, 0, 22, ee + cr + cert))
        self.sock.sendall(self.seal(s_key, s_iv, 1, 22, cv + fin))
        if self.opts.get("expect_abort"):
            # cliente deve abortar com alerta cifrado (chaves hs)
            itype, data = self.open_rec(self.c_hs_key, self.c_hs_iv, 0)
            self.seen["abort_alert"] = data
            assert itype == 21, itype
            return
        # [Certificate vazio] + Finished do cliente
        seq = 0
        if self.opts.get("cert_request"):
            itype, data = self.open_rec(self.c_hs_key,
                                        self.c_hs_iv, seq)
            seq += 1
            assert itype == 22 and data == hs_msg(11, b"\x00\x00\x00\x00"), data.hex()
            self.seen["client_empty_cert"] = True
            transcript += data
        itype, data = self.open_rec(self.c_hs_key, self.c_hs_iv, seq)
        assert itype == 22 and data[0] == 20, (itype, data[:4])
        c_fin_key = expand_label(c_hs, b"finished", b"", 32)
        expect = hmac_mod.new(c_fin_key,
                              hashlib.sha256(transcript).digest(),
                              hashlib.sha256).digest()
        assert data[4:] == expect, "Finished do cliente errado"
        self.seen["client_finished_ok"] = True
        # segredos de aplicacao
        derived2 = derive_secret(hs_secret, b"derived",
                                 hashlib.sha256(b"").digest())
        master = hkdf_extract(derived2, bytes(32))
        th2 = hashlib.sha256(transcript).digest()
        self.c_ap = derive_secret(master, b"c ap traffic", th2)
        self.s_ap = derive_secret(master, b"s ap traffic", th2)
        self.c_seq = 0
        self.s_seq = 0
        script = self.opts.get("script")
        if script:
            script(self)

    # -- helpers pos-handshake p/ scripts --
    def app_send(self, data, inner=23):
        key = expand_label(self.s_ap, b"key", b"", 32)
        iv = expand_label(self.s_ap, b"iv", b"", 12)
        self.sock.sendall(self.seal(key, iv, self.s_seq, inner, data))
        self.s_seq += 1

    def app_recv(self):
        key = expand_label(self.c_ap, b"key", b"", 32)
        iv = expand_label(self.c_ap, b"iv", b"", 12)
        itype, data = self.open_rec(key, iv, self.c_seq)
        self.c_seq += 1
        if itype == 22 and data[0] == 24:
            # KeyUpdate do cliente: rodar e ler o seguinte
            self.seen["client_ku"] = data[4]
            self.c_ap = expand_label(self.c_ap, b"traffic upd", b"", 32)
            self.c_seq = 0
            return self.app_recv()
        return itype, data

    def server_key_update(self, requested):
        self.app_send(hs_msg(24, bytes([requested])), inner=22)
        self.s_ap = expand_label(self.s_ap, b"traffic upd", b"", 32)
        self.s_seq = 0


def ec_priv_from_pem(path):
    der = pem_der(path)
    _t, body, _ = der_tlv(der, 0)
    _t, _v, off = der_tlv(body, 0)
    _t, _alg, off = der_tlv(body, off)
    _t, octets, _ = der_tlv(body, off)
    _t, ec_body, _ = der_tlv(octets, 0)
    _t, _v, off = der_tlv(ec_body, 0)
    _t, priv, _ = der_tlv(ec_body, off)
    assert len(priv) == 32, len(priv)
    return priv


def fake_scenario(asm, cert_der, ec_priv, label, expect=0, **opts):
    srv = FakeServer(cert_der, ec_priv, **opts)
    srv.start()
    time.sleep(0.1)
    asm.bridge = Bridge()
    rc = asm.tls_connect(srv.port)
    check(rc == expect, "%s: tls_connect=%d (esperado %d, erro=%d)"
          % (label, rc, expect, asm.call_signed("tls_last_error")))
    return srv, rc


def main():
    tmp = tempfile.mkdtemp(prefix="pios-tls-test-")
    code, syms = build(tmp)
    asm = Asm(code, syms)
    print("build ok: %d bytes, tls_connect@0x%x"
          % (len(code), syms["tls_connect"]))

    # ---- RFC 8448 seccao 3: key schedule ----
    asm.poke_word("tls_hashlen", 32)
    asm.put("buf1", bytes(32))
    asm.call("tls_hkdf_extract", asm.syms["buf1"], 0,
             asm.syms["buf1"], 32, asm.syms["buf2"])
    early = asm.get("buf2", 32)
    check(early.hex() == "33ad0a1c607ec03b09e6cd9893680ce2"
          "10adf300aa1f2660e1b22e10f170f92a",
          "RFC8448 early secret")
    asm.put("buf3", hashlib.sha256(b"").digest())
    asm.put("host_buf", b"derived\x00")
    asm.call("tls_derive_secret", asm.syms["buf2"],
             asm.syms["host_buf"], asm.syms["buf3"],
             asm.syms["buf1"])
    derived = asm.get("buf1", 32)
    check(derived.hex() == "6f2615a108c702c5678f54fc9dbab697"
          "16c076189c48250cebeac3576c3611ba",
          "RFC8448 derived (early)")
    ecdhe = bytes.fromhex(
        "8bd4054fb55b9d63fdfbacf9f04b9f0d35e6d63f537563efd46272900f89492d")
    asm.put("buf3", ecdhe)
    asm.call("tls_hkdf_extract", asm.syms["buf1"], 32,
             asm.syms["buf3"], 32, asm.syms["buf2"])
    hs = asm.get("buf2", 32)
    check(hs.hex() == "1dc826e93606aa6fdc0aadc12f741b010"
          "46aa6b99f691ed221a9f0ca043fbeac",
          "RFC8448 handshake secret")
    th = bytes.fromhex(
        "860c06edc07858ee8e78f0e7428c58edd6b43f2ca3e6e95f02ed063cf0e1cad8")
    asm.put("buf3", th)
    for label, expect in (
            (b"c hs traffic\x00",
             "b3eddb126e067f35a780b3abf45e2d8f3b1a950738f52e9600746a0e27a55a21"),
            (b"s hs traffic\x00",
             "b67b7d690cc16c4e75e54213cb2d37b4e9c912bcded9105d42befd59d391ad38")):
        asm.put("host_buf", label)
        asm.call("tls_derive_secret", asm.syms["buf2"],
                 asm.syms["host_buf"], asm.syms["buf3"],
                 asm.syms["buf1"])
        check(asm.get("buf1", 32).hex() == expect,
              "RFC8448 %s" % label.decode().strip("\x00"))
    asm.put("buf3", hashlib.sha256(b"").digest())
    asm.put("host_buf", b"derived\x00")
    asm.call("tls_derive_secret", asm.syms["buf2"],
             asm.syms["host_buf"], asm.syms["buf3"],
             asm.syms["buf1"])
    asm.put("buf3", bytes(32))
    asm.call("tls_hkdf_extract", asm.syms["buf1"], 32,
             asm.syms["buf3"], 32, asm.syms["buf2"])
    check(asm.get("buf2", 32).hex()
          == "18df06843d13a08bf2a449844c5f8a478001bc4d4c627984d5a41da8d0402919",
          "RFC8448 master secret")
    # expand-label key/iv contra referencia Python
    secret = bytes(range(32))
    asm.put("buf1", secret)
    asm.put("host_buf", b"key\x00")
    asm.call("tls_expand_label", asm.syms["buf1"],
             asm.syms["host_buf"], asm.syms["buf3"], 0,
             asm.syms["buf2"], 16)
    check(asm.get("buf2", 16)
          == expand_label(secret, b"key", b"", 16),
          "expand-label 'key' == referencia Python")

    # ---- entropia ----
    asm.poke_quad("tls_entropy_hook", 0)
    asm.poke_word("hal_board", 0)
    asm.poke_word("tls_entropy_require_hw", 0)
    rc = asm.call_signed("tls_entropy", asm.syms["buf1"], 32)
    first = asm.get("buf1", 32)
    state = asm.call_signed("tls_entropy_state")
    rc2 = asm.call_signed("tls_entropy", asm.syms["buf2"], 32)
    check(rc == 0 and rc2 == 0 and first != asm.get("buf2", 32)
          and any(first),
          "entropia jitter/estado: duas geracoes diferentes")
    check(state & 4 and state & 2,
          "entropia sem RNG hw marcada fraca (estado=%d)" % state)
    asm.poke_word("tls_entropy_require_hw", 1)
    rc = asm.call_signed("tls_entropy", asm.syms["buf1"], 32)
    check(rc == -4, "require_hw sem RNG: TLS_E_ENTROPY (%d)" % rc)
    asm.poke_word("tls_entropy_require_hw", 0)
    asm.poke_quad("tls_entropy_hook", syms["entropy_hook_stub"])
    rc = asm.call_signed("tls_entropy", asm.syms["buf1"], 32)
    check(rc == 0 and asm.call_signed("tls_entropy_state") == 8,
          "entropia via gancho externo (estado=8)")

    # ---- erros antes de ligar ----
    asm.bridge = None
    asm.wall_override = -1
    rc = asm.tls_connect(443)
    check(rc == -5, "sem relogio NTP: TLS_E_CLOCK (%d)" % rc)
    asm.wall_override = None
    rc = asm.tls_connect(443, b"host mau!")
    check(rc == -15, "hostname invalido: TLS_E_HOSTNAME (%d)" % rc)
    check(asm.call_signed("tls_send", asm.syms["buf1"], 1) == -1,
          "tls_send sem ligacao: -1")
    check(asm.tls_recv()[0] == -1, "tls_recv sem ligacao: -1")

    # ---- certificados ----
    ec_crt, ec_key = make_cert(
        tmp, "ec256", ["ec", "-pkeyopt", "ec_paramgen_curve:P-256"])
    p384_crt, p384_key = make_cert(
        tmp, "ec384", ["ec", "-pkeyopt", "ec_paramgen_curve:P-384"])
    rsa_crt, rsa_key = make_cert(tmp, "rsa", ["rsa:2048"])
    ed_crt, ed_key = make_cert(tmp, "ed", ["ed25519"])
    asm.x509_mode = 0

    # ---- openssl: matriz suites/grupos/certificados ----
    openssl_scenario(asm, ec_crt, ec_key,
                     "TLS_CHACHA20_POLY1305_SHA256", 0x1303,
                     "X25519", "openssl ec256/chacha/x25519")
    openssl_scenario(asm, ec_crt, ec_key,
                     "TLS_AES_128_GCM_SHA256", 0x1301,
                     "prime256v1", "openssl ec256/aes128/p256")
    openssl_scenario(asm, ec_crt, ec_key,
                     "TLS_AES_256_GCM_SHA384", 0x1302,
                     "X25519", "openssl ec256/aes256-sha384/x25519")
    openssl_scenario(asm, rsa_crt, rsa_key,
                     "TLS_CHACHA20_POLY1305_SHA256", 0x1303,
                     "X25519", "openssl rsa2048/chacha (CV rsa-pss)")
    openssl_scenario(asm, p384_crt, p384_key,
                     "TLS_AES_256_GCM_SHA384", 0x1302,
                     "prime256v1", "openssl p384/aes256 (CV ecdsa-p384)")
    openssl_scenario(asm, ed_crt, ed_key,
                     "TLS_CHACHA20_POLY1305_SHA256", 0x1303,
                     "X25519", "openssl ed25519/chacha")

    # ---- HRR: cliente so x25519, servidor so p256 ----
    asm.poke_word("tls_ks_mask", 1)
    try:
        openssl_scenario(asm, ec_crt, ec_key,
                         "TLS_CHACHA20_POLY1305_SHA256", 0x1303,
                         "prime256v1", "openssl HRR x25519->p256")
        c2s = bytes(asm.bridge.c2s)
        hellos = 0
        off = 0
        while off + 5 <= len(c2s):
            rtype = c2s[off]
            rlen = struct.unpack(">H", c2s[off + 3:off + 5])[0]
            if rtype == 22 and off + 5 < len(c2s) \
                    and c2s[off + 5] == 1:
                hellos += 1
            off += 5 + rlen
        check(hellos == 2, "HRR: dois ClientHello enviados (%d)" % hellos)
    finally:
        asm.poke_word("tls_ks_mask", 3)

    # ---- negativos openssl ----
    openssl_scenario(asm, ec_crt, ec_key,
                     "TLS_CHACHA20_POLY1305_SHA256", 0x1303,
                     "X25519", "openssl AEAD adulterado",
                     tamper=True, expect=-11)
    check(asm.bridge.tampered, "AEAD: byte foi mesmo trocado")
    asm.x509_mode = -7
    try:
        openssl_scenario(asm, ec_crt, ec_key,
                         "TLS_CHACHA20_POLY1305_SHA256", 0x1303,
                         "X25519", "openssl x509 recusa", expect=-8)
        check(asm.call_signed("tls_last_x509_error") == -7,
              "tls_last_x509_error devolve o codigo da frente B")
    finally:
        asm.x509_mode = 0

    # ---- servidor falso ----
    cert_der = pem_der(ec_crt)
    ec_priv = ec_priv_from_pem(ec_key)

    def script_bom(srv):
        # NST, app data, KeyUpdate pedido, mais app data,
        # eco do que o cliente enviar, close_notify
        nst = hs_msg(4, (3600).to_bytes(4, "big")
                     + (0).to_bytes(4, "big") + b"\x00"
                     + (4).to_bytes(2, "big") + b"tick"
                     + (0).to_bytes(2, "big"))
        srv.app_send(nst, inner=22)
        srv.app_send(b"ola ")
        srv.server_key_update(requested=1)
        srv.app_send(b"mundo")
        itype, data = srv.app_recv()
        srv.seen["echo_in"] = data
        srv.app_send(b"eco:" + data)
        srv.app_send(b"\x01\x00", inner=21)   # close_notify

    srv, rc = fake_scenario(asm, cert_der, ec_priv,
                            "falso bom (NST/KU/echo/close)",
                            script=script_bom)
    if rc == 0:
        data = b""
        end = time.time() + 5
        while b"ola mundo" not in data and time.time() < end:
            rc2, chunk = asm.tls_recv()
            if rc2 > 0:
                data += chunk
            elif rc2 < 0:
                break
            else:
                time.sleep(0.02)
        check(data.startswith(b"ola mundo"),
              "falso: app data antes/depois KeyUpdate servidor (%r)"
              % data[:20])
        sent = asm.tls_send(b"ping")
        check(sent == 4, "falso: tls_send apos KU pedido")
        data2 = asm.recv_all()
        check(b"eco:ping" in data + data2,
              "falso: eco recebido (%r)" % (data + data2)[-30:])
        check(asm.call_signed("tls_get_state") == 3,
              "falso: close_notify -> estado 3")
        check(asm.tls_recv()[0] == -1,
              "falso: tls_recv apos close_notify = -1")
    srv.join(timeout=10)
    check(srv.error is None, "falso bom: servidor sem erro (%r)"
          % (srv.error,))
    check(srv.seen.get("sni") == b"localhost"
          and b"http/1.1" in srv.seen.get("alpn", b""),
          "falso: SNI e ALPN no ClientHello")
    check(srv.seen.get("client_finished_ok") is True,
          "falso: Finished do cliente verificado pelo servidor")
    check("client_ku" in srv.seen,
          "falso: KeyUpdate do cliente em resposta ao pedido")

    def script_ku_nosso(srv):
        itype, data = srv.app_recv()       # consome KU + dados
        srv.seen["apos_ku"] = data
        srv.app_send(b"\x01\x00", inner=21)

    srv, rc = fake_scenario(asm, cert_der, ec_priv,
                            "falso KeyUpdate voluntario",
                            script=script_ku_nosso)
    if rc == 0:
        check(asm.call_signed("tls_key_update") == 0,
              "tls_key_update voluntario")
        check(asm.tls_send(b"depois") == 6,
              "tls_send apos KeyUpdate nosso")
        asm.recv_all()
    srv.join(timeout=10)
    check(srv.error is None and srv.seen.get("apos_ku") == b"depois",
          "falso: servidor leu dados apos KU nosso (%r)"
          % (srv.error,))

    srv, rc = fake_scenario(asm, cert_der, ec_priv,
                            "falso Finished errado", expect=-10,
                            bad_finished=True, expect_abort=True)
    srv.join(timeout=10)
    check(srv.seen.get("abort_alert", b"")[1:] == b"\x33",
          "Finished errado: alerta decrypt_error (51) enviado")
    srv, rc = fake_scenario(asm, cert_der, ec_priv,
                            "falso CertificateVerify errado", expect=-9,
                            bad_cv=True, expect_abort=True)
    srv.join(timeout=10)
    check(srv.seen.get("abort_alert", b"")[1:] == b"\x33",
          "CV errado: alerta decrypt_error (51) enviado")
    srv, rc = fake_scenario(asm, cert_der, ec_priv,
                            "falso ALPN h2", expect=-13,
                            alpn=b"h2", expect_abort=True)
    srv.join(timeout=10)
    check(srv.seen.get("abort_alert", b"")[1:] == b"\x78",
          "ALPN errado: alerta no_application_protocol (120)")

    # CertificateRequest: respondemos Certificate vazio
    def script_cr(srv):
        srv.app_send(b"\x01\x00", inner=21)
    srv, rc = fake_scenario(asm, cert_der, ec_priv,
                            "falso CertificateRequest",
                            cert_request=True, script=script_cr)
    if rc == 0:
        asm.recv_all()
    srv.join(timeout=10)
    check(srv.error is None
          and srv.seen.get("client_empty_cert") is True,
          "CR: Certificate vazio + Finished aceites (%r)"
          % (srv.error,))

    # hostname IP literal: sem SNI
    srv = FakeServer(cert_der, ec_priv, script=script_cr)
    srv.start()
    asm.bridge = Bridge()
    rc = asm.tls_connect(srv.port, b"127.0.0.1")
    check(rc == 0, "hostname IP literal: tls_connect=%d" % rc)
    if rc == 0:
        asm.recv_all()
    srv.join(timeout=10)
    check("sni" not in srv.seen
          and asm.x509_args["hostname"] == b"127.0.0.1",
          "IP literal: SNI omitido, x509 recebe o IP")

    # dados grandes: fragmentacao send/recv parcial
    big = bytes((i * 7) & 0xFF for i in range(40000))
    def script_big(srv):
        got = b""
        while len(got) < len(big):
            _t, data = srv.app_recv()
            got += data
        srv.seen["big_ok"] = (got == big)
        for i in range(0, len(big), 8000):
            srv.app_send(big[i:i + 8000])
        srv.app_send(b"\x01\x00", inner=21)
    srv, rc = fake_scenario(asm, cert_der, ec_priv,
                            "falso 40000 bytes eco", script=script_big)
    if rc == 0:
        check(asm.tls_send(big) == len(big),
              "tls_send 40000 fragmentado")
        data = b""
        end = time.time() + 10
        while time.time() < end:
            rc2, chunk = asm.tls_recv(1000)
            if rc2 > 0:
                data += chunk
            elif rc2 < 0:
                break
            else:
                time.sleep(0.01)
        check(data == big,
              "tls_recv parcial 1000/vez: %d bytes iguais" % len(data))
    srv.join(timeout=10)
    check(srv.error is None and srv.seen.get("big_ok") is True,
          "servidor recebeu os 40000 bytes iguais")

    # HRR com cookie (servidor falso): eco obrigatorio
    asm.poke_word("tls_ks_mask", 1)
    try:
        srv, rc = fake_scenario(asm, cert_der, ec_priv,
                                "falso HRR com cookie",
                                hrr_cookie=True, script=script_cr)
        if rc == 0:
            asm.recv_all()
        srv.join(timeout=10)
        check(srv.error is None
              and srv.seen.get("cookie_echo") == b"cookie-de-teste-1234",
              "HRR: cookie ecoado no 2o ClientHello (%r)"
              % (srv.error,))
    finally:
        asm.poke_word("tls_ks_mask", 3)

    # servidor so TLS 1.2: alerta, sem downgrade silencioso
    port = free_port()
    proc = subprocess.Popen(
        ["openssl", "s_server", "-accept", str(port), "-cert", ec_crt,
         "-key", ec_key, "-tls1_2", "-www"],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(0.4)
        asm.bridge = Bridge()
        rc = asm.tls_connect(port)
        check(rc == -12 and asm.call_signed("tls_last_alert") in (40, 70),
              "servidor TLS1.2: alerta %d, sem downgrade (rc=%d)"
              % (asm.call_signed("tls_last_alert"), rc))
    finally:
        if asm.bridge:
            asm.bridge.close()
        proc.terminate()
        proc.wait(timeout=3)

    # STARTTLS: TCP em claro primeiro, tls_upgrade depois
    srv = FakeServer(cert_der, ec_priv, starttls=True,
                     script=script_cr)
    srv.start()
    asm.bridge = Bridge()
    asm.put("ip_buf", socket.inet_aton("127.0.0.1"))
    rc = asm.call_signed("tcp_connect", asm.syms["ip_buf"], srv.port)
    check(rc == 0, "STARTTLS: tcp_connect previo")
    time.sleep(0.1)
    n = asm.call_signed("tcp_recv", asm.syms["buf1"], 64)
    check(asm.get("buf1", n).startswith(b"220"),
          "STARTTLS: greeting em claro")
    asm.put("buf1", b"STARTTLS\r\n")
    asm.call_signed("tcp_send", asm.syms["buf1"], 10)
    time.sleep(0.1)
    n = asm.call_signed("tcp_recv", asm.syms["buf1"], 64)
    check(asm.get("buf1", n).startswith(b"220"),
          "STARTTLS: ok do servidor")
    asm.put("host_buf", b"localhost")
    rc = asm.call_signed("tls_upgrade", asm.syms["host_buf"], 9)
    check(rc == 0, "tls_upgrade sobre TCP ligado: %d" % rc)
    if rc == 0:
        asm.recv_all()
    srv.join(timeout=10)
    check(srv.error is None, "STARTTLS: servidor sem erro (%r)"
          % (srv.error,))

    # ALPN configuravel (correio) e sem ALPN
    asm.put("buf1", b"imaps")
    check(asm.call_signed("tls_set_alpn", asm.syms["buf1"], 5) == 0,
          "tls_set_alpn imaps")
    srv, rc = fake_scenario(asm, cert_der, ec_priv,
                            "falso ALPN imaps", alpn=b"imaps",
                            script=script_cr)
    if rc == 0:
        n = asm.call_signed("tls_alpn", asm.syms["buf3"], 32)
        check(asm.get("buf3", n) == b"imaps",
              "ALPN escolhido imaps registado")
        asm.recv_all()
    srv.join(timeout=10)
    check(asm.call_signed("tls_set_alpn", asm.syms["buf1"], 0) == 0,
          "tls_set_alpn vazio (sem extensao)")
    srv, rc = fake_scenario(asm, cert_der, ec_priv,
                            "falso sem ALPN", alpn=None,
                            script=script_cr)
    if rc == 0:
        asm.recv_all()
    srv.join(timeout=10)
    check("alpn" not in srv.seen,
          "sem ALPN oferecido no ClientHello")
    asm.put("buf1", b"http/1.1")
    asm.call_signed("tls_set_alpn", asm.syms["buf1"], 8)

    print()
    if FAILS:
        print("FALHAS (%d):" % len(FAILS))
        for f in FAILS:
            print(" -", f)
        return 1
    print("TODAS AS PROVAS PASSARAM")
    return 0


if __name__ == "__main__":
    sys.exit(main())
