#!/usr/bin/env python3
"""Teste fim-a-fim TLS v0.10: tls.S + tls_x509.S + tls_crypto.S
+ crypto.S + fs4.S REAIS (sem dobles de cripto nem de X.509)
contra `openssl s_server` local, no Unicorn.

Unicos dobles: a ponte TCP (tcp_*/net_poll para socket real),
net_now_ms/wall_now_unix_ms (relogio do PC, com override para
provar expirado/ainda-nao-valido) e o gancho de entropia
(tls_entropy_hook alimentado por os.urandom, como documentado
em tls.S para testes).

Cadeia real gerada com openssl: raiz EC P-256 -> intermedio
EC P-256 (CA, pathlen:0) -> folha (EC P-256 e RSA-2048,
SAN DNS:localhost, EKU serverAuth). O servidor apresenta
folha+intermedio. Duas variantes da mesma TU:
  1. CA propria injetada: tls_roots.inc substituido, na
     compilacao do teste, por uma loja com so a raiz de
     teste (mesmo formato [u32 LE][DER]) -- o codigo X.509
     e o mesmo do kernel;
  2. raizes Mozilla reais (tls_roots.inc do repositorio):
     a mesma cadeia tem de ser recusada (nao confiavel).

Prova: handshake TLS 1.3 completo (ChaCha20-Poly1305 e
AES-256-GCM-SHA384 forcados no servidor), ALPN http/1.1 e
ALPN vazio (estilo e-mail), pedido/resposta HTTP sobre o
registo cifrado, close_notify limpo e negativos reais:
nome errado (-8/-5), expirado (-8/-3), ainda nao valido
(-8/-4) e cadeia fora das raizes Mozilla (-8/-6). Sem
revogacao (OCSP/CRL) -- limite conhecido da v0.10.

Uso: python3 tools/test_tls_e2e.py
Requer: clang, ld.lld, unicorn, openssl.
Desenvolvido por tiagoclc.
"""
import os
import socket
import struct
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
MEM = 16 * 1024 * 1024
SENTINEL = BASE + MEM - 0x1000
FAILS = []

STUB_NAMES = ["tcp_connect", "tcp_send", "tcp_recv", "tcp_close",
              "net_poll", "net_now_ms", "wall_now_unix_ms",
              "entropy_hook_stub"]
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


def check(cond, msg):
    print(("OK   " if cond else "FALHA ") + msg)
    if not cond:
        FAILS.append(msg)


def sh(*args):
    subprocess.run(args, check=True, capture_output=True, text=True)


def roots_asm(ders):
    """Loja de raizes no formato de tls_roots.inc."""
    data = b"".join(struct.pack("<I", len(d)) + d for d in ders)
    linhas = [".section .rodata,\"a\",@progbits", ".balign 8",
              "tls_roots_data:"]
    for i in range(0, len(data), 16):
        linhas.append("    .byte " + ",".join(
            str(b) for b in data[i:i + 16]))
    linhas += ["tls_roots_data_end:", ".balign 4",
               "tls_roots_count:", "    .word %d" % len(ders),
               ".section .text,\"ax\",@progbits", ""]
    return "\n".join(linhas)


def build(tmp, nome, raizes_der):
    """raizes_der=None -> tls_roots.inc Mozilla real."""
    src = os.path.join(tmp, nome + ".S")
    with open(src, "w") as f:
        f.write(STUBS)
        for mod in ("fs4.S", "crypto.S", "tls_crypto.S"):
            with open(os.path.join(ROOT, mod)) as g:
                f.write(g.read())
        with open(os.path.join(ROOT, "tls_x509.S")) as g:
            x509 = g.read()
        if raizes_der is not None:
            assert '.include "tls_roots.inc"' in x509
            x509 = x509.replace('.include "tls_roots.inc"',
                                roots_asm(raizes_der))
        f.write(x509)
        with open(os.path.join(ROOT, "tls.S")) as g:
            f.write(g.read())
    ld = os.path.join(tmp, nome + ".ld")
    with open(ld, "w") as f:
        f.write("SECTIONS { . = 0x100000; .text : { *(.text) } "
                ".rodata : { *(.rodata) } .data : { *(.data) } "
                ".bss : { *(.bss) } }")
    obj, elf, binp = (os.path.join(tmp, nome + x)
                      for x in (".o", ".elf", ".bin"))
    sh("clang", "--target=aarch64-none-elf", "-I", ROOT,
       "-c", src, "-o", obj)
    sh("ld.lld", "-T", ld, obj, "-o", elf)
    sh("ld.lld", "--oformat=binary", "-T", ld, obj, "-o", binp)
    out = subprocess.run(["nm", elf], capture_output=True, text=True)
    syms = {}
    for line in out.stdout.splitlines():
        parts = line.split()
        if len(parts) == 3:
            syms[parts[2]] = int(parts[0], 16)
    with open(binp, "rb") as f:
        return f.read(), syms


class Bridge:
    def __init__(self):
        self.sock = None
        self.rxbuf = bytearray()
        self.eof = False

    def connect(self, port):
        self.sock = socket.create_connection(("127.0.0.1", port),
                                             timeout=10)
        self.sock.settimeout(0.05)
        return 0

    def send(self, data):
        self.sock.sendall(data)
        return len(data)

    def recv(self, maxlen):
        if not self.rxbuf and not self.eof:
            try:
                data = self.sock.recv(65536)
            except (socket.timeout, TimeoutError):
                data = None
            except OSError:
                data = b""
            if data:
                self.rxbuf += data
            elif data == b"":
                self.eof = True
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
        self.hook_error = None
        from unicorn import UC_HOOK_CODE
        addrs = [syms[n] for n in STUB_NAMES]
        self.uc.hook_add(UC_HOOK_CODE, self._hook,
                         begin=min(addrs), end=max(addrs) + 4)
        self.stub_by_addr = {syms[n]: n for n in STUB_NAMES}
        # entropia de teste documentada (os.urandom)
        self.uc.mem_write(syms["tls_entropy_hook"],
                          struct.pack("<Q", syms["entropy_hook_stub"]))

    def _hook(self, uc, address, size, _data):
        name = self.stub_by_addr.get(address)
        if name is None:
            return
        from unicorn import arm64_const as C
        regs = [C.UC_ARM64_REG_X0, C.UC_ARM64_REG_X1, C.UC_ARM64_REG_X2]
        args = [uc.reg_read(r) for r in regs]
        try:
            ret = getattr(self, "stub_" + name)(*args)
        except Exception as exc:
            self.hook_error = exc
            uc.emu_stop()
            return
        uc.reg_write(C.UC_ARM64_REG_X0, ret & 0xFFFFFFFFFFFFFFFF)
        uc.reg_write(C.UC_ARM64_REG_PC, uc.reg_read(C.UC_ARM64_REG_X30))

    def mem(self, addr, n):
        return bytes(self.uc.mem_read(addr, n))

    def put(self, sym, data):
        self.uc.mem_write(self.syms[sym], data)
        return self.syms[sym]

    def poke_word(self, sym, val):
        self.uc.mem_write(self.syms[sym], struct.pack("<i", val))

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
                          timeout=120_000_000, count=2_000_000_000)
        if self.hook_error:
            raise RuntimeError("hook: %r" % (self.hook_error,))
        v = self.uc.reg_read(C.UC_ARM64_REG_X0) & 0xFFFFFFFF
        return v - 2**32 if v >= 2**31 else v

    # dobles de transporte/relogio/entropia (nada de cripto/X.509)
    def stub_tcp_connect(self, ip_ptr, port, *a):
        rc = self.bridge.connect(port & 0xFFFF)
        self.poke_word("tcp_state", 2)
        self.poke_word("tcp_eof", 0)
        return rc

    def stub_tcp_send(self, buf, length, *a):
        return self.bridge.send(self.mem(buf, length & 0xFFFFFFFF))

    def stub_tcp_recv(self, buf, maxlen, *a):
        data = self.bridge.recv(maxlen & 0xFFFFFFFF)
        if data:
            self.uc.mem_write(buf, data)
            return len(data)
        if self.bridge.eof:
            self.poke_word("tcp_eof", 1)
        return 0

    def stub_tcp_close(self, *a):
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
        self.uc.mem_write(buf, os.urandom(length & 0xFFFFFFFF))
        return 0

    def tls_connect(self, port, hostname=b"localhost"):
        self.bridge = Bridge()
        self.put("ip_buf", socket.inet_aton("127.0.0.1"))
        self.put("host_buf", hostname)
        return self.call("tls_connect", self.syms["ip_buf"], port,
                         self.syms["host_buf"], len(hostname))

    def http_get(self):
        req = b"GET / HTTP/1.0\r\nHost: localhost\r\n\r\n"
        self.put("buf1", req)
        rc = self.call("tls_send", self.syms["buf1"], len(req))
        if rc != len(req):
            return rc, b""
        data = b""
        end = time.time() + 8
        while time.time() < end:
            rc = self.call("tls_recv", self.syms["buf2"], 8192)
            if rc > 0:
                data += self.mem(self.syms["buf2"], rc)
                continue
            if rc < 0:
                break
            time.sleep(0.02)
        return 0, data


class Server:
    def __init__(self, tmp, cert, key, chain, extra=()):
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        self.port = s.getsockname()[1]
        s.close()
        args = ["openssl", "s_server", "-accept", str(self.port),
                "-cert", cert, "-key", key, "-cert_chain", chain,
                "-tls1_3", "-www", "-naccept", "1"] + list(extra)
        self.proc = subprocess.Popen(
            args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(100):
            try:
                c = socket.create_connection(("127.0.0.1", self.port),
                                             timeout=0.2)
                c.close()
                # a sondagem consome o -naccept 1; relancar
                self.proc.wait(timeout=5)
                self.proc = subprocess.Popen(
                    args, stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL)
                time.sleep(0.3)
                return
            except OSError:
                time.sleep(0.05)
        raise RuntimeError("openssl s_server nao arrancou")

    def stop(self):
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait()


def make_chain(tmp):
    def p(n):
        return os.path.join(tmp, n)
    # raiz EC P-256
    sh("openssl", "genpkey", "-algorithm", "EC", "-pkeyopt",
       "ec_paramgen_curve:prime256v1", "-out", p("root.key"))
    sh("openssl", "req", "-x509", "-new", "-key", p("root.key"),
       "-subj", "/CN=PiOS-ASM Raiz de Teste E2E", "-days", "3650",
       "-sha256", "-addext", "basicConstraints=critical,CA:TRUE",
       "-addext", "keyUsage=critical,keyCertSign,cRLSign",
       "-addext", "subjectKeyIdentifier=hash", "-out", p("root.pem"))
    sh("openssl", "x509", "-in", p("root.pem"), "-outform", "DER",
       "-out", p("root.der"))
    # intermedio EC P-256
    sh("openssl", "genpkey", "-algorithm", "EC", "-pkeyopt",
       "ec_paramgen_curve:prime256v1", "-out", p("inter.key"))
    sh("openssl", "req", "-new", "-key", p("inter.key"),
       "-subj", "/CN=PiOS-ASM Intermedio E2E", "-out", p("inter.csr"))
    with open(p("inter.ext"), "w") as f:
        f.write("[ext]\nbasicConstraints=critical,CA:TRUE,pathlen:0\n"
                "keyUsage=critical,keyCertSign,cRLSign\n"
                "subjectKeyIdentifier=hash\n")
    sh("openssl", "x509", "-req", "-in", p("inter.csr"),
       "-CA", p("root.pem"), "-CAkey", p("root.key"),
       "-CAcreateserial", "-days", "1825", "-sha256",
       "-extfile", p("inter.ext"), "-extensions", "ext",
       "-out", p("inter.pem"))
    with open(p("leaf.ext"), "w") as f:
        f.write("[ext]\nbasicConstraints=critical,CA:FALSE\n"
                "keyUsage=critical,digitalSignature\n"
                "extendedKeyUsage=serverAuth\n"
                "subjectAltName=DNS:localhost\n"
                "subjectKeyIdentifier=hash\n")
    folhas = {}
    for nome, keyargs in (("ec", ["-algorithm", "EC", "-pkeyopt",
                                  "ec_paramgen_curve:prime256v1"]),
                          ("rsa", ["-algorithm", "RSA", "-pkeyopt",
                                   "rsa_keygen_bits:2048"])):
        sh("openssl", "genpkey", *(keyargs + ["-out", p(nome + ".key")]))
        sh("openssl", "req", "-new", "-key", p(nome + ".key"),
           "-subj", "/CN=localhost", "-out", p(nome + ".csr"))
        sh("openssl", "x509", "-req", "-in", p(nome + ".csr"),
           "-CA", p("inter.pem"), "-CAkey", p("inter.key"),
           "-CAcreateserial", "-days", "365", "-sha256",
           "-extfile", p("leaf.ext"), "-extensions", "ext",
           "-out", p(nome + ".pem"))
        folhas[nome] = (p(nome + ".pem"), p(nome + ".key"))
    with open(p("root.der"), "rb") as f:
        root_der = f.read()
    # openssl confirma a cadeia (referencia independente)
    sh("openssl", "verify", "-CAfile", p("root.pem"),
       "-untrusted", p("inter.pem"), p("ec.pem"), p("rsa.pem"))
    return root_der, p("inter.pem"), folhas


def scenario(asm, tmp, cert, key, chain, rotulo, expect=0,
             expect_x509=None, hostname=b"localhost", extra=(),
             alpn=None, http=False):
    srv = Server(tmp, cert, key, chain, extra)
    try:
        if alpn is not None:
            asm.put("buf3", alpn)
            rc = asm.call("tls_set_alpn", asm.syms["buf3"], len(alpn))
            assert rc == 0, rc
        rc = asm.tls_connect(srv.port, hostname)
        x509_err = asm.call("tls_last_x509_error")
        ok = rc == expect
        if expect_x509 is not None:
            ok = ok and x509_err == expect_x509
        check(ok, "%s (rc=%d x509=%d)" % (rotulo, rc, x509_err))
        if rc == 0:
            suite = asm.call("tls_get_suite")
            n = asm.call("tls_alpn", asm.syms["buf3"], 32)
            escolhido = asm.mem(asm.syms["buf3"], max(n, 0))
            print("     suite=0x%04x alpn=%r" % (suite, escolhido))
            if alpn:
                check(escolhido == alpn,
                      "%s ALPN escolhido %r" % (rotulo, escolhido))
            if alpn == b"":
                check(n == 0, "%s sem ALPN" % rotulo)
            if http:
                rc2, data = asm.http_get()
                check(rc2 == 0 and b"200" in data.split(b"\r\n")[0],
                      "%s HTTP sobre TLS: %r"
                      % (rotulo, data.split(b"\r\n")[0][:60]))
            rc3 = asm.call("tls_close")
            check(rc3 == 0 and asm.call("tls_last_error") == 0,
                  "%s close_notify limpo" % rotulo)
        return rc
    finally:
        if asm.bridge:
            asm.bridge.close()
        srv.stop()


def main():
    with tempfile.TemporaryDirectory() as tmp:
        root_der, inter_pem, folhas = make_chain(tmp)
        check(True, "openssl verify confirma raiz->intermedio->folhas")
        code, syms = build(tmp, "e2e-ca", [root_der])
        asm = Asm(code, syms)
        ec_crt, ec_key = folhas["ec"]
        rsa_crt, rsa_key = folhas["rsa"]

        # positivos: cadeia real, cripto real, openssl real
        scenario(asm, tmp, ec_crt, ec_key, inter_pem,
                 "e2e EC folha/intermedio/raiz injetada chacha+ALPN",
                 extra=["-ciphersuites",
                        "TLS_CHACHA20_POLY1305_SHA256",
                        "-alpn", "http/1.1"],
                 alpn=b"http/1.1", http=True)
        scenario(asm, tmp, ec_crt, ec_key, inter_pem,
                 "e2e AES-256-GCM-SHA384 forcado",
                 extra=["-ciphersuites", "TLS_AES_256_GCM_SHA384",
                        "-alpn", "http/1.1"],
                 alpn=b"http/1.1", http=True)
        scenario(asm, tmp, rsa_crt, rsa_key, inter_pem,
                 "e2e folha RSA-2048 (CV rsa-pss) AES-128-GCM",
                 extra=["-ciphersuites", "TLS_AES_128_GCM_SHA256",
                        "-alpn", "http/1.1"],
                 alpn=b"http/1.1", http=True)
        # ALPN vazio estilo e-mail, depois repor http/1.1
        scenario(asm, tmp, ec_crt, ec_key, inter_pem,
                 "e2e ALPN vazio (e-mail)", alpn=b"", http=True)
        scenario(asm, tmp, ec_crt, ec_key, inter_pem,
                 "e2e ALPN http/1.1 reposto apos vazio",
                 extra=["-alpn", "http/1.1"],
                 alpn=b"http/1.1", http=True)

        # negativos com a CA injetada
        scenario(asm, tmp, ec_crt, ec_key, inter_pem,
                 "e2e nome errado recusado", expect=-8,
                 expect_x509=-5, hostname=b"outro.exemplo",
                 alpn=b"http/1.1")
        asm.wall_override = int((time.time() + 400 * 86400) * 1000)
        scenario(asm, tmp, ec_crt, ec_key, inter_pem,
                 "e2e certificado expirado recusado", expect=-8,
                 expect_x509=-3, alpn=b"http/1.1")
        asm.wall_override = int((time.time() - 2 * 86400) * 1000)
        scenario(asm, tmp, ec_crt, ec_key, inter_pem,
                 "e2e ainda nao valido recusado", expect=-8,
                 expect_x509=-4, alpn=b"http/1.1")
        asm.wall_override = None

        # raizes Mozilla reais: cadeia de teste nao e confiavel
        code2, syms2 = build(tmp, "e2e-mozilla", None)
        asm2 = Asm(code2, syms2)
        n_raizes = struct.unpack(
            "<I", asm2.mem(syms2["tls_roots_count"], 4))[0]
        check(n_raizes >= 100,
              "loja Mozilla real ligada (%d raizes)" % n_raizes)
        scenario(asm2, tmp, ec_crt, ec_key, inter_pem,
                 "e2e cadeia fora das raizes Mozilla recusada",
                 expect=-8, expect_x509=-6, alpn=b"http/1.1")

    if FAILS:
        print("RESULTADO: FAIL (%d)" % len(FAILS))
        return 1
    print("RESULTADO: PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
