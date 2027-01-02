#!/usr/bin/env python3
"""Provas de crypto.S + ssh.S no Unicorn (vetores publicos).

crypto.S: ChaCha20, Poly1305, AEAD ChaCha20-Poly1305 (RFC 8439),
X25519 (RFC 7748), SHA-512 (FIPS 180-4, contra hashlib),
HMAC-SHA256 (RFC 4231) e HKDF-SHA256 (RFC 5869). Primitivas para
reaproveitar na fase TLS e, depois dela, no servidor SSH.

ssh.S: configuracao do servidor SSH (desligado por padrao,
porta 22, validacao 1..65535) e politica de autenticacao por
usuario e senha: guard/administradores entram, comum e recusado
mesmo com a senha certa. O servidor completo contra cliente
OpenSSH real e provado em tools/test_ssh_openssh.py.

Uso: python3 tools/test_crypto_ssh.py
Requer: clang, ld.lld, unicorn.
"""
import hashlib
import hmac as hmac_mod
import os
import struct
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import piosfs4 as p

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

.globl fs_mount, fs_stat_path, fs_read_path, fs_write_path, fs_mkdir
.globl fs_read_at, fs_delete_tree, fs_copy_path, fs_move, fs_create_file
.globl fs_space_info, fs_perm_id, tcp_listen, tcp_unlisten, tcp_accept
.globl tcp_conn_send, tcp_conn_recv, tcp_conn_close, tcp_conn_state, tcp_conn_eof
.globl net_now_ms, uptime_seconds, tls_entropy, kmalloc, kfree
fs_mount: mov w0, #-1
 ret
fs_stat_path: mov w0, #-1
 ret
fs_read_path: mov w0, #-1
 ret
fs_write_path: mov w0, #1
 ret
fs_mkdir: mov w0, #-1
 ret
fs_read_at: mov w0, #-1
 ret
fs_delete_tree: mov w0, #-1
 ret
fs_copy_path: mov w0, #-1
 ret
fs_move: mov w0, #-1
 ret
fs_create_file: mov w0, #-1
 ret
fs_space_info: mov w0, #-1
 ret
fs_perm_id: mov w0, #0
 ret
tcp_listen: mov w0, #-1
 ret
tcp_unlisten: ret
tcp_accept: mov w0, #-1
 ret
tcp_conn_send: mov w0, #0
 ret
tcp_conn_recv: mov w0, #0
 ret
tcp_conn_close: ret
tcp_conn_state: mov w0, #0
 ret
tcp_conn_eof: mov w0, #1
 ret
net_now_ms: mov x0, #0
 ret
uptime_seconds: mov x0, #0
 ret
tls_entropy: mov w0, #-1
 ret
kmalloc: mov x0, #0
 ret
kfree: ret
.section .bss,"aw",@nobits
.globl wall_year, wall_month, wall_day, wall_hour, wall_min, wall_sec
.globl fs_table, fs_slots
wall_year: .space 4
wall_month: .space 4
wall_day: .space 4
wall_hour: .space 4
wall_min: .space 4
wall_sec: .space 4
fs_table: .space 288
fs_slots: .space 4
"""


def check(cond, msg):
    print(("OK   " if cond else "FALHA ") + msg)
    if not cond:
        FAILS.append(msg)


def build(tmp):
    src = os.path.join(tmp, "t.S")
    with open(src, "w") as f:
        f.write(STUBS)
        for nome in ("fs4.S", "users.S", "crypto.S", "tls_crypto.S", "ssh.S"):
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


class Asm:
    def __init__(self, code, syms):
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        from unicorn.arm64_const import UC_ARM64_REG_SP
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, code)
        self.syms = syms
        self.uc.reg_write(UC_ARM64_REG_SP, BASE + MEM - 0x10000)

    def call(self, name, *args):
        from unicorn import arm64_const as C
        regs = [C.UC_ARM64_REG_X0, C.UC_ARM64_REG_X1, C.UC_ARM64_REG_X2,
                C.UC_ARM64_REG_X3, C.UC_ARM64_REG_X4, C.UC_ARM64_REG_X5,
                C.UC_ARM64_REG_X6, C.UC_ARM64_REG_X7]
        for reg, val in zip(regs, args):
            self.uc.reg_write(reg, val & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(C.UC_ARM64_REG_X30, SENTINEL)
        self.uc.emu_start(self.syms[name], SENTINEL, count=500000000)
        return self.uc.reg_read(C.UC_ARM64_REG_X0) & 0xFFFFFFFF

    def put(self, sym, data):
        self.uc.mem_write(self.syms[sym], data)
        return self.syms[sym]

    def get(self, sym, n):
        return bytes(self.uc.mem_read(self.syms[sym], n))

    def word(self, sym):
        return struct.unpack("<I", self.get(sym, 4))[0]


def poly1305_ref(key, msg):
    r = int.from_bytes(key[:16], "little") & \
        0x0ffffffc0ffffffc0ffffffc0fffffff
    s = int.from_bytes(key[16:], "little")
    acc = 0
    for i in range(0, len(msg), 16):
        blk = msg[i:i + 16]
        acc += int.from_bytes(blk, "little") + (1 << (8 * len(blk)))
        acc = (r * acc) % ((1 << 130) - 5)
    return ((acc + s) % (1 << 128)).to_bytes(16, "little")


def chacha20_ref(key, nonce, counter, data):
    import struct as st
    consts = [0x61707865, 0x3320646e, 0x79622d32, 0x6b206574]
    kw = list(st.unpack("<8I", key))
    nw = list(st.unpack("<3I", nonce))

    def qr(x, a, b, c, d):
        x[a] = (x[a] + x[b]) & 0xFFFFFFFF
        x[d] = ((x[d] ^ x[a]) << 16 | (x[d] ^ x[a]) >> 16) & 0xFFFFFFFF
        x[c] = (x[c] + x[d]) & 0xFFFFFFFF
        x[b] = ((x[b] ^ x[c]) << 12 | (x[b] ^ x[c]) >> 20) & 0xFFFFFFFF
        x[a] = (x[a] + x[b]) & 0xFFFFFFFF
        x[d] = ((x[d] ^ x[a]) << 8 | (x[d] ^ x[a]) >> 24) & 0xFFFFFFFF
        x[c] = (x[c] + x[d]) & 0xFFFFFFFF
        x[b] = ((x[b] ^ x[c]) << 7 | (x[b] ^ x[c]) >> 25) & 0xFFFFFFFF

    out = b""
    for off in range(0, len(data), 64):
        state = consts + kw + [counter] + nw
        x = state[:]
        for _ in range(10):
            qr(x, 0, 4, 8, 12); qr(x, 1, 5, 9, 13)
            qr(x, 2, 6, 10, 14); qr(x, 3, 7, 11, 15)
            qr(x, 0, 5, 10, 15); qr(x, 1, 6, 11, 12)
            qr(x, 2, 7, 8, 13); qr(x, 3, 4, 9, 14)
        ks = st.pack("<16I", *[((x[i] + state[i]) & 0xFFFFFFFF)
                               for i in range(16)])
        blk = data[off:off + 64]
        out += bytes(b ^ ks[i] for i, b in enumerate(blk))
        counter += 1
    return out


def x25519_ref(escalar, u_bytes):
    p_ = (1 << 255) - 19
    k = bytearray(escalar)
    k[0] &= 248
    k[31] &= 127
    k[31] |= 64
    n = int.from_bytes(k, "little")
    x1 = int.from_bytes(u_bytes, "little") & ((1 << 255) - 1)
    x2, z2, x3, z3, swap = 1, 0, x1, 1, 0
    for t in range(254, -1, -1):
        kt = (n >> t) & 1
        swap ^= kt
        if swap:
            x2, x3 = x3, x2
            z2, z3 = z3, z2
        swap = kt
        A = (x2 + z2) % p_; AA = A * A % p_
        B = (x2 - z2) % p_; BB = B * B % p_
        E = (AA - BB) % p_
        C = (x3 + z3) % p_; D = (x3 - z3) % p_
        DA = D * A % p_; CB = C * B % p_
        x3 = (DA + CB) ** 2 % p_
        z3 = x1 * (DA - CB) ** 2 % p_
        x2 = AA * BB % p_
        z2 = E * (AA + 121665 * E) % p_
    if swap:
        x2, x3 = x3, x2
        z2, z3 = z3, z2
    return (x2 * pow(z2, p_ - 2, p_) % p_).to_bytes(32, "little")


def test_crypto(a):
    S = a.syms
    # ChaCha20 RFC 8439 2.4.2
    key = bytes(range(32))
    nonce = bytes.fromhex("000000000000004a00000000")
    claro = (b"Ladies and Gentlemen of the class of '99: If I could "
             b"offer you only one tip for the future, sunscreen "
             b"would be it.")
    esperado = chacha20_ref(key, nonce, 1, claro)
    a.put("buf1", key)
    a.put("buf2", nonce)
    a.put("buf3", claro)
    a.call("crypto_chacha20_xor", S["buf1"], S["buf2"], 1,
           S["buf3"], S["out_buf"], len(claro))
    cif = a.get("out_buf", len(claro))
    check(cif == esperado,
          "ChaCha20 RFC 8439 2.4.2 = referencia")
    check(cif[:16].hex() == "6e2e359a2568f98041ba0728dd0d6981",
          "ChaCha20 prefixo oficial do vetor RFC 8439")
    a.put("buf3", cif)
    a.call("crypto_chacha20_xor", S["buf1"], S["buf2"], 1,
           S["buf3"], S["out_buf"], len(claro))
    check(a.get("out_buf", len(claro)) == claro,
          "ChaCha20 roundtrip (contador 1, 114 B)")

    # Poly1305 RFC 8439 2.5.2 + referencia big-int em varios tamanhos
    pkey = bytes.fromhex("85d6be7857556d337f4452fe42d506a8"
                         "0103808afb0db2fd4abff6af4149f51b")
    msg = b"Cryptographic Forum Research Group"
    a.put("buf1", pkey)
    a.put("buf2", msg)
    a.call("crypto_poly1305_mac", S["buf1"], S["buf2"], len(msg),
           S["tag_buf"])
    check(a.get("tag_buf", 16) ==
          bytes.fromhex("a8061dc1305136c6c22b8baf0c0127a9"),
          "Poly1305 RFC 8439")
    for n in (0, 1, 15, 16, 17, 31, 32, 33, 100, 255):
        m = bytes((i * 37 + n) & 0xFF for i in range(n))
        a.put("buf2", m)
        a.call("crypto_poly1305_mac", S["buf1"], S["buf2"], n,
               S["tag_buf"])
        check(a.get("tag_buf", 16) == poly1305_ref(pkey, m),
              f"Poly1305 len={n} = referencia")

    # AEAD RFC 8439 2.8.2
    akey = bytes.fromhex("808182838485868788898a8b8c8d8e8f"
                         "909192939495969798999a9b9c9d9e9f")
    anonce = bytes.fromhex("070000004041424344454647")
    aad = bytes.fromhex("50515253c0c1c2c3c4c5c6c7")
    a.put("buf1", akey)
    a.put("buf2", anonce)
    a.put("buf3", aad + claro)
    a.call("crypto_chacha20poly1305_seal", S["buf1"], S["buf2"],
           S["buf3"], len(aad), S["buf3"] + len(aad), len(claro),
           S["out_buf"], S["tag_buf"])
    cif = a.get("out_buf", len(claro))
    check(cif[:16] == bytes.fromhex("d31a8d34648e60db7b86afbc53ef7ec2"),
          "AEAD RFC 8439 cifrado (prefixo)")
    check(a.get("tag_buf", 16) ==
          bytes.fromhex("1ae10b594f09e26a7e902ecbd0600691"),
          "AEAD RFC 8439 tag")
    tag = a.get("tag_buf", 16)
    a.put("buf3", aad + cif)
    a.put("tag_buf", tag)
    r = a.call("crypto_chacha20poly1305_open", S["buf1"], S["buf2"],
               S["buf3"], len(aad), S["buf3"] + len(aad), len(claro),
               S["out_buf"], S["tag_buf"])
    check(r == 0 and a.get("out_buf", len(claro)) == claro,
          "AEAD abrir com tag certa")
    a.put("tag_buf", bytes([tag[0] ^ 1]) + tag[1:])
    a.put("out_buf", b"Z" * len(claro))
    r = a.call("crypto_chacha20poly1305_open", S["buf1"], S["buf2"],
               S["buf3"], len(aad), S["buf3"] + len(aad), len(claro),
               S["out_buf"], S["tag_buf"])
    check(r == 0xFFFFFFFF and
          a.get("out_buf", len(claro)) == b"Z" * len(claro),
          "AEAD tag errada: recusa sem escrever a saida")

    # X25519 RFC 7748 5.2 (entradas oficiais) vs referencia
    casos = [(bytes.fromhex("a546e36bf0527c9d3b16154b82465edd"
                            "62144c0ac1fc5a18506a2244ba449ac4"),
              bytes.fromhex("e6db6867583030db3594c1a424b15f7c"
                            "726624ec26b3353b10a903a6d0ab1c4c"))]
    casos += [(bytes((i * 29 + 3) & 0xFF for i in range(32)),
               bytes((i * 41 + 7) & 0xFF for i in range(32)))]
    for esc, u in casos:
        a.put("buf1", esc)
        a.put("buf2", u)
        r = a.call("crypto_x25519", S["out_buf"], S["buf1"], S["buf2"])
        check(r == 0 and a.get("out_buf", 32) == x25519_ref(esc, u),
              "X25519 = referencia (entrada RFC 7748 5.2 e gerada)")
    # Alice RFC 7748 6.1 (chave publica oficial) + DH simetrico
    a_priv = bytes.fromhex("77076d0a7318a57d3c16c17251b26645"
                           "df4c2f87ebc0992ab177fba51db92c2a")
    a_pub = bytes.fromhex("8520f0098930a754748b7ddcb43ef75a"
                          "0dbf3a0d26381af4eba4a98eaa9b4e6a")
    base = (9).to_bytes(32, "little")
    a.put("buf1", a_priv)
    a.put("buf2", base)
    a.call("crypto_x25519", S["out_buf"], S["buf1"], S["buf2"])
    check(a.get("out_buf", 32) == a_pub,
          "X25519 chave publica da Alice (RFC 7748 6.1)")
    b_priv = bytes(range(32, 64))
    a.put("buf1", b_priv)
    a.call("crypto_x25519", S["buf3"], S["buf1"], S["buf2"])
    b_pub = a.get("buf3", 32)
    a.put("buf1", a_priv)
    a.put("buf2", b_pub)
    a.call("crypto_x25519", S["out_buf"], S["buf1"], S["buf2"])
    seg1 = a.get("out_buf", 32)
    a.put("buf1", b_priv)
    a.put("buf2", a_pub)
    a.call("crypto_x25519", S["out_buf"], S["buf1"], S["buf2"])
    check(seg1 == a.get("out_buf", 32) and seg1 != bytes(32),
          "X25519 segredo partilhado simetrico")
    # ordem pequena: u=0 -> segredo zero recusado
    a.put("buf2", bytes(32))
    r = a.call("crypto_x25519", S["out_buf"], S["buf1"], S["buf2"])
    check(r == 0xFFFFFFFF, "X25519 u=0 (ordem pequena) recusado")

    # SHA-512 contra hashlib
    for n in (0, 3, 111, 112, 127, 128, 129, 1000):
        m = bytes((i * 13 + 7) & 0xFF for i in range(n))
        a.put("buf1", m)
        a.call("crypto_sha512", S["buf1"], n, S["out_buf"])
        check(a.get("out_buf", 64) == hashlib.sha512(m).digest(),
              f"SHA-512 len={n} = hashlib")

    # HMAC-SHA256 RFC 4231 caso 1 e 2
    a.put("buf1", b"\x0b" * 20)
    a.put("buf2", b"Hi There")
    r = a.call("crypto_hmac_sha256", S["buf1"], 20, S["buf2"], 8,
               S["out_buf"])
    check(r == 0 and a.get("out_buf", 32) == bytes.fromhex(
        "b0344c61d8db38535ca8afceaf0bf12b"
        "881dc200c9833da726e9376c2e32cff7"), "HMAC-SHA256 RFC 4231/1")
    a.put("buf1", b"Jefe")
    msg = b"what do ya want for nothing?"
    a.put("buf2", msg)
    a.call("crypto_hmac_sha256", S["buf1"], 4, S["buf2"], len(msg),
           S["out_buf"])
    check(a.get("out_buf", 32) == bytes.fromhex(
        "5bdcc146bf60754e6a042426089575c7"
        "5a003f089d2739839dec58b964ec3843"), "HMAC-SHA256 RFC 4231/2")

    # HKDF-SHA256 RFC 5869 caso 1
    ikm = b"\x0b" * 22
    salt = bytes.fromhex("000102030405060708090a0b0c")
    info = bytes.fromhex("f0f1f2f3f4f5f6f7f8f9")
    a.put("buf1", salt)
    a.put("buf2", ikm)
    a.put("buf3", info)
    r = a.call("crypto_hkdf_sha256", S["buf1"], len(salt), S["buf2"],
               len(ikm), S["buf3"], len(info), S["out_buf"], 42)
    check(r == 0 and a.get("out_buf", 42) == bytes.fromhex(
        "3cb25f25faacd57a90434f64d0362f2a"
        "2d2d0a90cf1a5a4c5db02d56ecc4c5bf"
        "34007208d5b887185865"), "HKDF-SHA256 RFC 5869/1")


def test_ssh(a):
    S = a.syms
    check(a.word("cfg_ssh_on") == 0, "SSH desligado por padrao")
    check(a.word("cfg_ssh_port") == 22, "porta SSH padrao 22")
    for porta, ok in ((0, 0), (1, 1), (22, 1), (65535, 1),
                      (65536, 0), (70000, 0)):
        check(a.call("ssh_port_valid", porta) == ok,
              f"ssh_port_valid({porta})={ok}")
    for txt, esp in (("22", 22), ("2222", 2222), ("1", 1),
                     ("65535", 65535), ("0", -1), ("65536", -1),
                     ("", -1), ("22a", -1), ("-22", -1),
                     (" 22", -1), ("123456", -1)):
        a.put("buf1", txt.encode() + b"\0")
        r = a.call("ssh_port_parse", S["buf1"])
        r = r - (1 << 32) if r >= (1 << 31) else r
        check(r == esp, f"ssh_port_parse({txt!r})={esp}")
    check(a.call("ssh_set_port", 0) == 0xFFFFFFFF and
          a.word("cfg_ssh_port") == 22,
          "ssh_set_port invalida nao muda a porta")
    check(a.call("ssh_set_port", 2222) == 0 and
          a.word("cfg_ssh_port") == 2222, "ssh_set_port 2222")
    a.call("ssh_set_port", 22)
    for papel, ok in ((0, 0), (1, 1), (2, 1), (3, 0)):
        check(a.call("ssh_role_allowed", papel) == ok,
              f"papel {papel} permitido={ok} (comum nao entra)")

    users = [
        p.new_user(0, "guard", p.ROLE_GUARD, password="guard123",
                   salt=b"g" * 16, iters=200),
        p.new_user(1, "admin1", p.ROLE_ADMIN, password="admin123",
                   salt=b"a" * 16, iters=200),
        p.new_user(2, "maria", p.ROLE_COMUM, password="maria123",
                   salt=b"m" * 16, iters=200),
    ]
    blob = p.pack_users(users)
    a.put("buf1", blob)
    check(a.call("users_load", S["buf1"], len(blob)) == 3,
          "users_load para a politica SSH")

    def auth(nome, senha):
        a.put("buf1", nome.encode() + b"\0")
        a.put("buf2", senha.encode())
        return a.call("ssh_auth_check", S["buf1"], S["buf2"],
                      len(senha.encode()))

    check(auth("guard", "guard123") == 0, "SSH: guard entra")
    check(auth("admin1", "admin123") == 0, "SSH: administrador entra")
    check(auth("maria", "maria123") == 1,
          "SSH: comum recusado mesmo com senha certa")
    check(auth("guard", "errada") == 1, "SSH: senha errada recusada")
    check(auth("ninguem", "x") == 1, "SSH: desconhecido recusado")
    sess = struct.unpack("<i", a.get("session_uid", 4))[0]
    check(sess == -1, "ssh_auth_check nao mexe na sessao da interface")


def test_settings_ssh():
    """Kernel inteiro (Unicorn + SD em memoria, harness de
    test_wallpaper): toggle/porta SSH guardam nas preferencias
    e voltam no settings_load; porta invalida nao guarda."""
    from test_wallpaper import Kernel, build_symbols, make_disk
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build_symbols(tmp)
        disk = make_disk(tmp)
    k = Kernel(code, syms, disk)
    # sessao guard: sem ela, fs_write_file nega /Sistema
    # (users_perm_path da integracao de utilizadores)
    k.set_word("session_uid", 0)
    k.set_word("session_role", 2)
    check(k.word("cfg_ssh_on") == 0 and k.word("cfg_ssh_port") == 22,
          "kernel: SSH desligado por padrao, porta 22")
    k.call("settings_action", 490, 0)          # toggle liga
    check(k.word("cfg_ssh_on") == 1, "acao 490 liga a preferencia SSH")
    cfg = k.read_cfg()
    check("ssh=1" in cfg, "settings.cfg guarda ssh=1")
    k.call("settings_action", 491, 0)          # foco no campo
    check(k.word("set_ssh_focus") == 1, "acao 491 foca o campo da porta")
    k.uc.mem_write(syms["set_ssh_port_buf"], b"0\0")
    k.call("settings_action", 492, 0)          # aplicar invalida
    check(k.word("cfg_ssh_port") == 22,
          "porta 0 recusada na interface (fica 22)")
    k.uc.mem_write(syms["set_ssh_port_buf"], b"70000\0")
    k.call("settings_action", 492, 0)
    check(k.word("cfg_ssh_port") == 22,
          "porta 70000 recusada na interface (fica 22)")
    k.uc.mem_write(syms["set_ssh_port_buf"], b"2222\0")
    k.call("settings_action", 492, 0)
    check(k.word("cfg_ssh_port") == 2222 and
          k.word("set_ssh_focus") == 0,
          "porta 2222 aplicada e foco libertado")
    cfg = k.read_cfg()
    check("ssh_porta=2222" in cfg, "settings.cfg guarda ssh_porta=2222")
    # teclado no campo: seccao SSH + foco, apagar e escrever 2200
    k.set_word("set_section", 12)
    k.call("settings_action", 491, 0)
    for tecla in (127, 127, ord("0"), ord("0"), 10):
        k.call("settings_key", tecla)
    check(k.word("cfg_ssh_port") == 2200,
          "teclado no campo: 2222 -> 2200 com Enter")
    # reiniciar: padroes, settings_load restaura
    k.set_word("cfg_ssh_on", 0)
    k.set_word("cfg_ssh_port", 22)
    k.call("settings_load")
    check(k.word("cfg_ssh_on") == 1 and k.word("cfg_ssh_port") == 2200,
          "settings_load restaura ssh=1 e ssh_porta=2200")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
    a = Asm(code, syms)
    test_crypto(a)
    test_ssh(a)
    test_settings_ssh()
    print()
    if FAILS:
        print(f"{len(FAILS)} FALHA(S)")
        return 1
    print("TUDO OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
