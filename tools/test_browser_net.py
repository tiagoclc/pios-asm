#!/usr/bin/env python3
"""Teste host da rede do navegador (browser_net.S, v0.13).

Corre o assembly AArch64 real no Unicorn. TCP/TLS/DNS/FS sao
um modelo em Python (respostas HTTP forjadas, fragmentacao
configuravel, erros TLS/certificado roteirizados, FS em
memoria); md_inflate (media.S), fs4_crc32 (fs4.S) e
net_memcpy/memset (net.S) sao extraidos e reais, por isso
gzip/deflate sao descomprimidos a serio.

Prova: URL parse/resolve, HTTP/1.1 (Content-Length, chunked
com extensoes/trailers, EOF, 1xx, HEAD), redirects (relativo,
303/307, downgrade, teto), POST, gzip/deflate/corrompido/br,
cookies (dominio/caminho/Secure/host-only/Max-Age/Expires/
serializar/guardar), cache (max-age, no-store, revalidacao
ETag/304), keep-alive + ligacao morta com retry, HTTPS e
erros distintos de certificado/relógio/alerta sem fallback
para http, DNS/TCP/timeout/truncado/grande demais, downloads
para Downloads com nome saneado e dedup.

NAO prova: TLS real (tools/test_tls*.py), TCP/DNS reais
(tools/test_dns.py, test_tcp_host.py) nem hardware.

Requer: clang, ld.lld, nm, unicorn (pip install unicorn)
Uso: python3 tools/test_browser_net.py
"""
import gzip
import os
import struct
import subprocess
import sys
import tempfile
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
RAM = 0x2000000
SENTINEL = 0xDEAD0000


def extract(path, start, end):
    s = open(path).read()
    a = s.index(start)
    b = s.index(end, a)
    return s[a:b]


def build_harness(tmp):
    browser = open(os.path.join(ROOT, "browser_net.S")).read()
    inflate = extract(os.path.join(ROOT, "media.S"), "\ninf_bits:",
                      "// BMP (8/24/32bpp")
    crc = extract(os.path.join(ROOT, "fs4.S"), "fs4_crc32_update:",
                  "fs4_ct_equal:")
    netutils = extract(os.path.join(ROOT, "net.S"), "// net_memcpy:",
                       "// net_mem_eq:")
    harness = r"""
.section .text,"ax",@progbits
.globl _start
_start:
    ret
.macro GV r, v
    ldr     x16, =\v
    ldr     \r, [x16]
.endm
.macro SV v, r
    ldr     x16, =\v
    str     \r, [x16]
.endm
.macro GP r, v
    ldr     \r, =\v
.endm
// ---- modelo de ambiente (controlado pelo Python) ----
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
wall_now_unix_ms:
    ldr     x0, =fake_wall_ms
    ldr     x0, [x0]
    ret
net_poll:
    mov     w0, #0
    ret
net_resolve:                    // x0=nome x1=saida ip
    ldr     x2, =dns_ret
    ldr     w2, [x2]
    cbnz    w2, 1f
    ldr     w2, =0x22d8b85d     // 93.184.216.34 ordem de rede
    str     w2, [x1]
    mov     w0, #0
    ret
1:  mov     w0, w2
    ret
tcp_connect:                    // x0=ip w1=porta
    ldr     x2, =connect_count
    ldr     w3, [x2]
    add     w3, w3, #1
    str     w3, [x2]
    ldr     x2, =tcp_connect_ret
    ldr     w0, [x2]
    cbnz    w0, 1f
    ldr     x2, =tcp_state
    mov     w3, #2
    str     w3, [x2]
    ldr     x2, =tcp_eof
    str     wzr, [x2]
    ldr     x2, =tcp_err
    str     wzr, [x2]
1:  ret
tcp_send:                       // x0=buf w1=len -> aceites
    ldr     x2, =send_fail
    ldr     w2, [x2]
    cbz     w2, 1f
    mov     w0, #0
    ret
1:  mov     w0, w1
    ret
tcp_recv:                       // x0=buf w1=max -> lidos
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    bl      stub_recv_common    // -> w0 n, -1 eof, -2 nunca
    cmp     w0, #0
    b.gt    2f
    cmp     w0, #-2
    b.eq    3f
    ldr     x1, =tcp_eof
    mov     w2, #1
    str     w2, [x1]
    ldr     x1, =tcp_state
    str     wzr, [x1]
3:  mov     w0, #0
2:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
tcp_close:
tcp_abort:
    ldr     x0, =tcp_state
    str     wzr, [x0]
    ret
tls_set_alpn:
    mov     w0, #0
    ret
tls_connect:                    // x0=ip w1=porta x2=host x3=len
    ldr     x4, =connect_count
    ldr     w5, [x4]
    ldr     x6, =tls_ret_script
    ldr     w0, [x6, w5, uxtw #2]
    add     w5, w5, #1
    str     w5, [x4]
    ldr     x4, =tls_last_err_val
    str     w0, [x4]
    cbnz    w0, 1f
    ldr     x4, =tls_state_val
    mov     w5, #2
    str     w5, [x4]
    ldr     x4, =tcp_state
    str     w5, [x4]
1:  ret
tls_send:
    ldr     x2, =send_fail
    ldr     w2, [x2]
    cbz     w2, 1f
    mov     w0, #-1
    ldr     x2, =tls_last_err_val
    mov     w3, #-17
    str     w3, [x2]
    ret
1:  mov     w0, w1
    ret
tls_recv:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    bl      stub_recv_common
    cmp     w0, #0
    b.gt    2f
    cmp     w0, #-2
    b.eq    3f
    // EOF: limpo (close_notify) ou nao, conforme roteiro
    ldr     x1, =resp_eof_clean
    ldr     w1, [x1]
    ldr     x2, =tls_last_err_val
    cbz     w1, 4f
    str     wzr, [x2]
    b       5f
4:  mov     w1, #-17
    str     w1, [x2]
5:  ldr     x1, =tls_state_val
    mov     w2, #3
    str     w2, [x1]
    mov     w0, #-1
    b       2f
3:  mov     w0, #0
2:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
tls_close:
    ldr     x0, =tls_state_val
    str     wzr, [x0]
    ldr     x0, =tcp_state
    str     wzr, [x0]
    mov     w0, #0
    ret
tls_get_state:
    ldr     x0, =tls_state_val
    ldr     w0, [x0]
    ret
tls_last_error:
    ldr     x0, =tls_last_err_val
    ldr     w0, [x0]
    ret
tls_last_x509_error:
    ldr     x0, =tls_x509_val
    ldr     w0, [x0]
    ret
// stub_recv_common: x19=dst w20=max -> w0 n/-1 eof/-2 nunca
stub_recv_common:
    ldr     x0, =resp_never
    ldr     w0, [x0]
    cbnz    w0, 8f
    ldr     x0, =resp_pos
    ldr     w1, [x0]
    ldr     x2, =resp_len
    ldr     w2, [x2]
    sub     w3, w2, w1          // restantes
    cmp     w3, #0
    b.le    9f
    cmp     w3, w20
    b.le    1f
    mov     w3, w20
1:  ldr     x4, =chunk_size
    ldr     w4, [x4]
    cbz     w4, 2f
    cmp     w3, w4
    b.le    2f
    mov     w3, w4
2:  ldr     x4, =resp_buf
    add     x4, x4, w1, uxtw
    mov     w5, #0
3:  cmp     w5, w3
    b.ge    4f
    ldrb    w6, [x4, x5]
    strb    w6, [x19, x5]
    add     w5, w5, #1
    b       3b
4:  add     w1, w1, w3
    str     w1, [x0]
    mov     w0, w3
    ret
8:  mov     w0, #-2
    ret
9:  mov     w0, #-1
    ret
md_memset:
    b       net_memset
// ---- FS modelo (Python via hooks + valores de retorno) ----
fs_write_path:
    ldr     x0, =fs_write_ret
    ldr     w0, [x0]
    ret
fs_read_path:
    ldr     x0, =fs_read_ret
    ldr     w0, [x0]
    ret
fs_stat_path:
    ldr     x0, =fs_stat_ret
    ldr     w0, [x0]
    ret
fs_mkdir:
    mov     w0, #0
    ret
users_home_path:                // x0=out w1=max -> len/-1
    ldr     x2, =stub_home_len
    ldr     w2, [x2]
    cmp     w2, #0
    b.lt    9f
    cmp     w2, w1
    b.ge    9f
    ldr     x3, =stub_home_buf
    mov     w4, #0
1:  cmp     w4, w2
    b.ge    2f
    ldrb    w5, [x3, x4]
    strb    w5, [x0, x4]
    add     w4, w4, #1
    b       1b
2:  strb    wzr, [x0, x4]
    mov     w0, w2
    ret
9:  mov     w0, #-1
    ret
""" + netutils + crc + inflate + r"""
.section .rodata,"a",@progbits
inf_clen_order: .byte 16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15
inf_len_base: .hword 3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258
inf_len_extra: .byte 0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0
inf_dist_base: .hword 1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577
inf_dist_extra: .byte 0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13
""" + browser + r"""
.section .data,"aw",@progbits
.align 3
fake_ms:        .quad 100000
fake_wall_ms:   .quad 1767225600000
.section .bss,"aw",@nobits
.align 3
tcp_state:      .word 0
tcp_eof:        .word 0
tcp_err:        .word 0
dns_ret:        .word 0
tcp_connect_ret:.word 0
connect_count:  .word 0
tls_state_val:  .word 0
tls_last_err_val:.word 0
tls_x509_val:   .word 0
tls_ret_script: .space 64
resp_len:       .word 0
resp_pos:       .word 0
resp_never:     .word 0
resp_eof_clean: .word 0
chunk_size:     .word 0
send_fail:      .word 0
fs_write_ret:   .word 0
fs_read_ret:    .word 0
fs_stat_ret:    .word 0
stub_home_len:  .word 0
stub_home_buf:  .space 256
resp_buf:       .space 262144
io_buf:         .space 2097152
inf_ptr:        .quad 0
inf_end:        .quad 0
inf_bitbuf:     .quad 0
inf_bitcnt:     .word 0
inf_lengths:    .space 320
inf_lit_counts: .space 64
inf_dist_counts:.space 64
inf_cl_counts:  .space 64
inf_lit_syms:   .space 576
inf_dist_syms:  .space 64
inf_cl_syms:    .space 40
"""
    src = os.path.join(tmp, "harness.S")
    obj = os.path.join(tmp, "harness.o")
    elf = os.path.join(tmp, "harness.elf")
    binf = os.path.join(tmp, "harness.bin")
    open(src, "w").write(harness)
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c", src,
                    "-o", obj], check=True)
    ldscript = os.path.join(tmp, "harness.ld")
    open(ldscript, "w").write(
        "SECTIONS { . = 0x%x; .text : { *(.text) } "
        ".rodata : { *(.rodata) } .data : { *(.data) } "
        ".bss : { *(.bss) } }" % BASE)
    subprocess.run(["ld.lld", "-T", ldscript, obj, "-o", elf], check=True)
    subprocess.run(["ld.lld", "-T", ldscript, "--oformat=binary", obj,
                    "-o", binf], check=True)
    syms = {}
    out = subprocess.run(["nm", elf], capture_output=True, text=True,
                         check=True).stdout
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 3:
            syms[parts[2]] = int(parts[0], 16)
    return open(binf, "rb").read(), syms


def resp(status=200, body=b"", headers=(), version="1.1", raw=None):
    if raw is not None:
        return raw
    lines = [f"HTTP/{version} {status} X".encode()]
    hdrs = list(headers)
    if not any(h.lower().startswith(b"content-length") or
               h.lower().startswith(b"transfer-encoding")
               for h in hdrs):
        hdrs.append(b"Content-Length: %d" % len(body))
    lines += hdrs
    return b"\r\n".join(lines) + b"\r\n\r\n" + body


def main():
    try:
        from unicorn import (Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN,
                             UC_HOOK_CODE, UC_HOOK_MEM_INVALID)
        from unicorn.arm64_const import (UC_ARM64_REG_X0, UC_ARM64_REG_X1,
                                         UC_ARM64_REG_X2, UC_ARM64_REG_X3,
                                         UC_ARM64_REG_X4, UC_ARM64_REG_X5,
                                         UC_ARM64_REG_X6, UC_ARM64_REG_X7,
                                         UC_ARM64_REG_SP, UC_ARM64_REG_LR)
    except ImportError:
        print("Falta unicorn: pip install unicorn")
        return 2
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build_harness(tmp)
    uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
    uc.mem_map(BASE, RAM)
    uc.mem_map(SENTINEL & ~0xFFF, 0x1000)
    uc.mem_write(BASE, code)

    def on_invalid(uc_, access, address, size, value, _):
        pc = uc_.reg_read(UC_ARM64_REG_X0)
        from unicorn.arm64_const import UC_ARM64_REG_PC
        pc = uc_.reg_read(UC_ARM64_REG_PC)
        near = sorted(((a, n) for n, a in syms.items() if a <= pc),
                      reverse=True)[:3]
        print(f"MEM_INVALID access={access} addr={address:#x} "
              f"size={size} pc={pc:#x} perto={near}")
        return False
    uc.hook_add(UC_HOOK_MEM_INVALID, on_invalid)
    regs = [UC_ARM64_REG_X0, UC_ARM64_REG_X1, UC_ARM64_REG_X2,
            UC_ARM64_REG_X3, UC_ARM64_REG_X4, UC_ARM64_REG_X5,
            UC_ARM64_REG_X6, UC_ARM64_REG_X7]
    io = syms["io_buf"]
    URL, OUT, STRUCT, TMP = io, io + 8192, io + 600000, io + 610000
    nchecks = [0]

    def check(cond, msg):
        nchecks[0] += 1
        if not cond:
            raise AssertionError(msg)

    # estado do modelo
    st = {}

    def reset():
        st.update(queue=[], requests=[], connects=[], cur_req=b"",
                  fs={}, mkdirs=[], dns_names=[], alpn=[])
        for name, val in [("dns_ret", 0), ("tcp_connect_ret", 0),
                          ("connect_count", 0), ("tls_state_val", 0),
                          ("tls_last_err_val", 0), ("tls_x509_val", 0),
                          ("resp_len", 0), ("resp_pos", 0),
                          ("resp_never", 0), ("resp_eof_clean", 1),
                          ("chunk_size", 0), ("send_fail", 0),
                          ("fs_write_ret", 0), ("tcp_state", 0),
                          ("tcp_eof", 0), ("tcp_err", 0)]:
            wr32(name, val)
        uc.mem_write(syms["tls_ret_script"], b"\0" * 64)
        uc.mem_write(syms["fake_ms"], struct.pack("<q", 100000))
        uc.mem_write(syms["fake_wall_ms"],
                     struct.pack("<q", 1767225600000))  # 2026-01-01Z
        home = "Usuário/teste".encode()
        uc.mem_write(syms["stub_home_buf"], home + b"\0")
        wr32("stub_home_len", len(home))
        call("bnet_close")
        call("bnet_cookies_clear")
        call("bnet_cache_clear")
        call("bnet_set_private", 0)

    def wr32(name, v):
        uc.mem_write(syms[name], struct.pack("<i", v))

    def rd32(name):
        return struct.unpack("<i", uc.mem_read(syms[name], 4))[0]

    def call(name, *args):
        for r, a in zip(regs, args):
            uc.reg_write(r, a & 0xFFFFFFFFFFFFFFFF)
        uc.reg_write(UC_ARM64_REG_SP, BASE + RAM - 0x1000)
        uc.reg_write(UC_ARM64_REG_LR, SENTINEL)
        uc.emu_start(syms[name], SENTINEL, count=20000000)
        v = uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF
        return v - 0x100000000 if v & 0x80000000 else v

    def cstr(addr):
        out = b""
        while True:
            b = bytes(uc.mem_read(addr + len(out), 64))
            i = b.find(b"\0")
            if i >= 0:
                return out + b[:i]
            out += b

    def queue(*items):
        for it in items:
            if isinstance(it, bytes):
                it = {"data": it}
            st["queue"].append(it)

    def load_next_response():
        it = st["queue"].pop(0) if st["queue"] else {"data": b""}
        data = it.get("data", b"")
        uc.mem_write(syms["resp_buf"], data)
        wr32("resp_len", len(data))
        wr32("resp_pos", 0)
        wr32("resp_never", 1 if it.get("never") else 0)
        wr32("resp_eof_clean", 1 if it.get("eof_clean", True) else 0)

    def on_send(uc_, address, size, _):
        ptr = uc_.reg_read(UC_ARM64_REG_X0)
        ln = uc_.reg_read(UC_ARM64_REG_X1) & 0xFFFFFFFF
        st["cur_req"] += bytes(uc_.mem_read(ptr, ln))
        req = st["cur_req"]
        i = req.find(b"\r\n\r\n")
        if i < 0:
            return
        clen = 0
        for line in req[:i].split(b"\r\n")[1:]:
            if line.lower().startswith(b"content-length:"):
                clen = int(line.split(b":", 1)[1])
        if len(req) - (i + 4) >= clen:
            st["requests"].append(req)
            st["cur_req"] = b""
            load_next_response()

    for fn in ("tcp_send", "tls_send"):
        uc.hook_add(UC_HOOK_CODE, on_send, begin=syms[fn], end=syms[fn])

    def on_tcp_connect(uc_, address, size, _):
        st["connects"].append(("tcp", uc_.reg_read(UC_ARM64_REG_X1)
                                & 0xFFFF))

    def on_tls_connect(uc_, address, size, _):
        host_ptr = uc_.reg_read(UC_ARM64_REG_X2)
        host_len = uc_.reg_read(UC_ARM64_REG_X3) & 0xFFFFFFFF
        host = bytes(uc_.mem_read(host_ptr, host_len)).decode()
        st["connects"].append(("tls", uc_.reg_read(UC_ARM64_REG_X1)
                                & 0xFFFF, host))

    def on_resolve(uc_, address, size, _):
        st["dns_names"].append(cstr(uc_.reg_read(UC_ARM64_REG_X0))
                                .decode())

    def on_alpn(uc_, address, size, _):
        ptr = uc_.reg_read(UC_ARM64_REG_X0)
        ln = uc_.reg_read(UC_ARM64_REG_X1) & 0xFFFFFFFF
        st["alpn"].append(bytes(uc_.mem_read(ptr, ln)))

    uc.hook_add(UC_HOOK_CODE, on_tcp_connect, begin=syms["tcp_connect"],
                end=syms["tcp_connect"])
    uc.hook_add(UC_HOOK_CODE, on_tls_connect, begin=syms["tls_connect"],
                end=syms["tls_connect"])
    uc.hook_add(UC_HOOK_CODE, on_resolve, begin=syms["net_resolve"],
                end=syms["net_resolve"])
    uc.hook_add(UC_HOOK_CODE, on_alpn, begin=syms["tls_set_alpn"],
                end=syms["tls_set_alpn"])

    def on_fs_write(uc_, address, size, _):
        path = cstr(uc_.reg_read(UC_ARM64_REG_X0)).decode()
        buf = uc_.reg_read(UC_ARM64_REG_X1)
        ln = uc_.reg_read(UC_ARM64_REG_X2) & 0xFFFFFFFF
        st["fs"][path] = bytes(uc_.mem_read(buf, ln))

    def on_fs_read(uc_, address, size, _):
        path = cstr(uc_.reg_read(UC_ARM64_REG_X0)).decode()
        buf = uc_.reg_read(UC_ARM64_REG_X1)
        mx = uc_.reg_read(UC_ARM64_REG_X2) & 0xFFFFFFFF
        data = st["fs"].get(path)
        if data is None:
            wr32("fs_read_ret", -1)
        else:
            data = data[:mx]
            uc_.mem_write(buf, data)
            wr32("fs_read_ret", len(data))

    def on_fs_stat(uc_, address, size, _):
        path = cstr(uc_.reg_read(UC_ARM64_REG_X0)).decode()
        wr32("fs_stat_ret", 0 if path in st["fs"] else -1)

    def on_mkdir(uc_, address, size, _):
        st["mkdirs"].append(cstr(uc_.reg_read(UC_ARM64_REG_X0)).decode())

    uc.hook_add(UC_HOOK_CODE, on_fs_write, begin=syms["fs_write_path"],
                end=syms["fs_write_path"])
    uc.hook_add(UC_HOOK_CODE, on_fs_read, begin=syms["fs_read_path"],
                end=syms["fs_read_path"])
    uc.hook_add(UC_HOOK_CODE, on_fs_stat, begin=syms["fs_stat_path"],
                end=syms["fs_stat_path"])
    uc.hook_add(UC_HOOK_CODE, on_mkdir, begin=syms["fs_mkdir"],
                end=syms["fs_mkdir"])

    def fetch(url, cap=65536, timeout=5000):
        uc.mem_write(URL, url.encode() + b"\0")
        uc.mem_write(OUT, b"\xee" * min(cap, 4096))
        n = call("bnet_fetch", URL, OUT, cap, timeout)
        body = bytes(uc.mem_read(OUT, n)) if n > 0 else b""
        return n, body

    def request(url, method=None, body=b"", flags=0, ctype=None,
                extra=None, referer=None, cap=65536, timeout=5000):
        uc.mem_write(URL, url.encode() + b"\0")
        p = TMP
        fields = {}
        for key, val in [("method", method), ("body", body or None),
                         ("ctype", ctype), ("extra", extra),
                         ("referer", referer)]:
            if val is None:
                fields[key] = 0
            else:
                data = val if isinstance(val, bytes) else val.encode()
                uc.mem_write(p, data + b"\0")
                fields[key] = p
                p += len(data) + 16
        struct_data = struct.pack(
            "<QQIIQQIIQQQ", URL, OUT, cap, timeout, fields["method"],
            fields["body"], len(body), flags, fields["ctype"],
            fields["extra"], fields["referer"])
        assert len(struct_data) == 72, len(struct_data)
        uc.mem_write(STRUCT, struct_data)
        n = call("bnet_request", STRUCT)
        return n, bytes(uc.mem_read(OUT, n)) if n > 0 else b""

    def getter_str(fn):
        n = call(fn, TMP, 1400)
        return cstr(TMP).decode() if n >= 0 else None

    # ---------- URL parse/resolve ----------
    reset()

    def parse(url):
        uc.mem_write(URL, url.encode() + b"\0")
        uc.mem_write(STRUCT, b"\0" * 1296)
        rc = call("bnet_url_parse", URL, STRUCT)
        if rc != 0:
            return rc, None
        scheme, port, hlen, plen = struct.unpack(
            "<IIII", uc.mem_read(STRUCT, 16))
        host = cstr(STRUCT + 16).decode()
        path = cstr(STRUCT + 272).decode()
        return 0, (scheme, port, host, path)

    rc, p = parse("https://Exemplo.COM:8443/a/b/../c?x=1#frag")
    check(rc == 0 and p == (1, 8443, "exemplo.com", "/a/c?x=1"),
          f"parse https {p}")
    rc, p = parse("http://exemplo.com")
    check(p == (0, 80, "exemplo.com", "/"), f"parse omissao {p}")
    rc, p = parse("http://exemplo.com./a b/ção?q=é")
    check(p[2] == "exemplo.com" and
          p[3] == "/a%20b/%C3%A7%C3%A3o?q=%C3%A9", f"encode {p}")
    rc, p = parse("http://exemplo.com/a/./b/../../c/")
    check(p[3] == "/c/", f"dots {p}")
    for bad in ["ftp://exemplo.com/", "http://user@exemplo.com/",
                "http://[::1]/", "http://exemplo.com:0/",
                "http://exemplo.com:99999/", "http://999.1.1.1/",
                "exemplo.com", "http:///x", "http://exa mplo.com/"]:
        rc, _ = parse(bad)
        check(rc == -2, f"URL ma devia falhar: {bad} rc={rc}")

    def resolve(base, ref):
        uc.mem_write(URL, base.encode() + b"\0")
        uc.mem_write(TMP, ref.encode() + b"\0")
        n = call("bnet_url_resolve", URL, TMP, TMP + 4096, 1280)
        return cstr(TMP + 4096).decode() if n >= 0 else n

    base = "http://a/b/c/d;p?q"
    for ref, want in [("g", "http://a/b/c/g"),
                      ("./g", "http://a/b/c/g"),
                      ("/g", "http://a/g"),
                      ("//g/x", "http://g/x"),
                      ("?y", "http://a/b/c/d;p?y"),
                      ("#s", "http://a/b/c/d;p?q"),
                      ("", "http://a/b/c/d;p?q"),
                      ("../g", "http://a/b/g"),
                      ("../../g", "http://a/g"),
                      ("g?y#s", "http://a/b/c/g?y"),
                      ("https://outro.com/z", "https://outro.com/z")]:
        got = resolve(base, ref)
        check(got == want, f"resolve {ref!r}: {got} != {want}")
    check(resolve(base, "mailto:x@y") == -2, "resolve esquema mau")

    # ---------- HTTP simples + chunked fragmentado ----------
    reset()
    wr32("chunk_size", 3)
    queue(resp(200, b"ola mundo", [b"Content-Type: text/html",
                                   b"X-Teste: sim"]))
    n, body = fetch("http://exemplo.com/pagina?x=1")
    check(n == 9 and body == b"ola mundo", f"fetch simples {n} {body}")
    check(call("bnet_status") == 200, "status 200")
    check(getter_str("bnet_content_type") == "text/html", "ctype")
    check(getter_str("bnet_final_url") ==
          "http://exemplo.com/pagina?x=1", "final url")
    uc.mem_write(TMP, b"x-teste\0")
    check(call("bnet_header", TMP, TMP + 100, 100) == 3 and
          cstr(TMP + 100) == b"sim", "bnet_header")
    req = st["requests"][0]
    check(req.startswith(b"GET /pagina?x=1 HTTP/1.1\r\n"), "request line")
    check(b"Host: exemplo.com\r\n" in req, "host header")
    check(b"Accept-Encoding: gzip, deflate" in req, "accept-encoding")
    check(b"Connection: keep-alive" in req, "keep-alive pedido")
    check(st["connects"] == [("tcp", 80)], f"connect {st['connects']}")

    reset()
    wr32("chunk_size", 5)
    queue(resp(200, b"", [b"Transfer-Encoding: chunked"],
               raw=b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n"
                   b"Content-Type: text/plain\r\n\r\n"
                   b"5;ext=1\r\nhello\r\n6\r\n world\r\n"
                   b"0\r\nX-Trailer: fim\r\n\r\n"))
    n, body = fetch("http://exemplo.com/chunked")
    check(body == b"hello world", f"chunked {body}")

    # 1xx antes da resposta real
    reset()
    queue(resp(raw=b"HTTP/1.1 103 Early Hints\r\nLink: </a.css>\r\n\r\n"
                   b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"))
    n, body = fetch("http://exemplo.com/hints")
    check(body == b"ok", f"103 {body}")

    # EOF-delimitado HTTP/1.0
    reset()
    queue(resp(raw=b"HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\n\r\n"
                   b"ate ao fim"))
    n, body = fetch("http://exemplo.com/velho")
    check(body == b"ate ao fim", f"eof body {body}")

    # 404 devolve corpo
    reset()
    queue(resp(404, b"nao existe"))
    n, body = fetch("http://exemplo.com/falta")
    check(n == 10 and call("bnet_status") == 404, "404 corpo")

    # ---------- gzip/deflate ----------
    reset()
    payload = ("conteudo repetido " * 200).encode()
    queue(resp(200, gzip.compress(payload),
               [b"Content-Encoding: gzip"]))
    n, body = fetch("http://exemplo.com/gz")
    check(body == payload, "gzip")
    queue(resp(200, zlib.compress(payload),
               [b"Content-Encoding: deflate"]))
    n, body = fetch("http://exemplo.com/deflate")
    check(body == payload, "deflate zlib")
    co = zlib.compressobj(9, zlib.DEFLATED, -15)
    raw_def = co.compress(payload) + co.flush()
    queue(resp(200, raw_def, [b"Content-Encoding: deflate"]))
    n, body = fetch("http://exemplo.com/deflate-cru")
    check(body == payload, "deflate cru")
    bad = bytearray(gzip.compress(payload))
    bad[-5] ^= 0xFF
    queue(resp(200, bytes(bad), [b"Content-Encoding: gzip"]))
    n, _ = fetch("http://exemplo.com/gz-mau")
    check(n == -18, f"gzip crc mau rc={n}")
    queue(resp(200, b"xxxx", [b"Content-Encoding: br"]))
    n, _ = fetch("http://exemplo.com/br")
    check(n == -17, f"br nao suportado rc={n}")

    # ---------- redirects + POST ----------
    reset()
    queue(resp(302, b"a ir", [b"Location: /final",
                              b"Set-Cookie: sess=abc; Path=/"]),
          resp(200, b"chegou"))
    n, body = fetch("http://exemplo.com/inicio")
    check(body == b"chegou" and call("bnet_redirect_count") == 1,
          "redirect relativo")
    check(b"Cookie: sess=abc" in st["requests"][1],
          f"cookie do redirect {st['requests'][1]}")
    check(len(st["connects"]) == 1, "redirect reutiliza ligacao")

    reset()
    queue(*[resp(302, b"", [b"Location: /loop"])] * 12)
    n, _ = fetch("http://exemplo.com/loop")
    check(n == -19, f"redirects a mais rc={n}")

    reset()
    queue(resp(303, b"", [b"Location: /feito"]), resp(200, b"ok"))
    n, body = request("http://exemplo.com/enviar", method="POST",
                      body=b"a=1&b=2")
    check(body == b"ok", "303 corpo")
    check(st["requests"][0].startswith(b"POST /enviar"), "POST inicial")
    check(b"Content-Type: application/x-www-form-urlencoded"
          in st["requests"][0], "ctype form")
    check(st["requests"][0].endswith(b"a=1&b=2"), "corpo POST")
    check(st["requests"][1].startswith(b"GET /feito"), "303 vira GET")
    check(b"Content-Length" not in st["requests"][1], "303 sem corpo")

    reset()
    queue(resp(307, b"", [b"Location: /outro"]), resp(200, b"ok"))
    n, body = request("http://exemplo.com/enviar", method="POST",
                      body=b"x=9")
    check(st["requests"][1].startswith(b"POST /outro") and
          st["requests"][1].endswith(b"x=9"), "307 mantem POST")

    # HEAD sem corpo + reutilizacao
    reset()
    queue(resp(200, b"", [b"Content-Length: 1234"]),
          resp(200, b"depois"))
    n, body = request("http://exemplo.com/cabeca", method="HEAD")
    check(n == 0 and call("bnet_status") == 200, "HEAD")
    n, body = fetch("http://exemplo.com/depois")
    check(body == b"depois" and len(st["connects"]) == 1,
          "keep-alive apos HEAD")

    # ---------- cookies ----------
    reset()
    queue(resp(200, b"ok", [
        b"Set-Cookie: a=1; Domain=exemplo.com; Path=/a; Secure; "
        b"Max-Age=3600",
        b"Set-Cookie: b=2; Path=/",
        b"Set-Cookie: mau=3; Domain=outro.com; Path=/",
        b"Set-Cookie: mau2=4; Domain=com; Path=/",
    ]))
    fetch("https://sub.exemplo.com/a/pagina")
    check(call("bnet_cookies_count") == 2,
          f"cookies guardados {call('bnet_cookies_count')}")
    queue(resp(200, b"ok"))
    fetch("https://www.exemplo.com/a/b")
    check(b"Cookie: a=1" in st["requests"][-1] and
          b"b=2" not in st["requests"][-1],
          f"cookie dominio/path/secure {st['requests'][-1]}")
    queue(resp(200, b"ok"))
    fetch("http://www.exemplo.com/a/b")
    check(b"Cookie:" not in st["requests"][-1],
          "secure nao desce para http; host-only nao sai do sub")
    queue(resp(200, b"ok"))
    fetch("https://sub.exemplo.com/outro")
    check(b"b=2" in st["requests"][-1] and
          b"a=1" not in st["requests"][-1], "path nao casa")
    # apagar com Max-Age=0 e Expires passado
    queue(resp(200, b"ok", [b"Set-Cookie: b=; Path=/; Max-Age=0",
                            b"Set-Cookie: a=; Domain=exemplo.com; "
                            b"Path=/a; Expires=Thu, 01 Jan 1970 "
                            b"00:00:01 GMT"]))
    fetch("https://sub.exemplo.com/")
    check(call("bnet_cookies_count") == 0, "cookies apagados")
    # Secure posto por http e recusado
    queue(resp(200, b"ok", [b"Set-Cookie: seg=5; Secure; Path=/"]))
    fetch("http://exemplo.com/")
    check(call("bnet_cookies_count") == 0, "secure via http recusado")

    # serializar/deserializar + ficheiro
    reset()
    queue(resp(200, b"ok", [
        b"Set-Cookie: persist=sim; Path=/; Max-Age=86400; HttpOnly",
        b"Set-Cookie: sessao=nao; Path=/",
    ]))
    fetch("https://exemplo.com/")
    n = call("bnet_cookies_serialize", TMP, 4096)
    ser = bytes(uc.mem_read(TMP, n))
    check(ser.startswith(b"PIOSCOOK1\n") and b"persist" in ser and
          b"sessao" not in ser, f"serializar {ser}")
    call("bnet_cookies_clear")
    check(call("bnet_cookies_count") == 0, "clear")
    uc.mem_write(TMP, ser)
    check(call("bnet_cookies_deserialize", TMP, len(ser)) == 1,
          "deserializar")
    uc.mem_write(TMP, "Usuário/teste/Configuracoes/cookies.txt"
                 .encode() + b"\0")
    check(call("bnet_cookies_save", TMP) == 0, "cookies save")
    call("bnet_cookies_clear")
    check(call("bnet_cookies_load", TMP) == 0 and
          call("bnet_cookies_count") == 1, "cookies load")

    # ---------- cache ----------
    reset()
    queue(resp(200, b"em cache", [b"Cache-Control: max-age=60",
                                  b"Content-Type: text/html"]))
    n, body = fetch("http://exemplo.com/cache")
    n2, body2 = fetch("http://exemplo.com/cache")
    check(body2 == b"em cache" and call("bnet_from_cache") == 1 and
          len(st["requests"]) == 1, "cache fresca sem rede")
    queue(resp(200, b"novo", [b"Cache-Control: no-store"]))
    fetch("http://exemplo.com/semcache")
    queue(resp(200, b"novo2", [b"Cache-Control: no-store"]))
    n, body = fetch("http://exemplo.com/semcache")
    check(body == b"novo2" and call("bnet_from_cache") == 0,
          "no-store nao guarda")
    reset()
    queue(resp(200, b"v1", [b"Cache-Control: max-age=0",
                            b'ETag: "abc123"']))
    fetch("http://exemplo.com/etag")
    queue(resp(304, b"", [b"Cache-Control: max-age=60",
                          b'ETag: "abc123"']))
    n, body = fetch("http://exemplo.com/etag")
    check(b'If-None-Match: "abc123"' in st["requests"][-1],
          "revalidacao envia etag")
    check(body == b"v1" and call("bnet_from_cache") == 1,
          "304 serve da cache")
    n, body = fetch("http://exemplo.com/etag")
    check(call("bnet_from_cache") == 1 and len(st["requests"]) == 2,
          "304 renova prazo")

    # ---------- keep-alive / ligacao morta ----------
    reset()
    queue(resp(200, b"um"), resp(200, b"dois"))
    fetch("http://exemplo.com/1")
    fetch("http://exemplo.com/2")
    check(len(st["connects"]) == 1, "keep-alive 1 ligacao")
    queue(resp(200, b"fecha", [b"Connection: close"]), resp(200, b"tres"))
    fetch("http://exemplo.com/3")
    fetch("http://exemplo.com/4")
    check(len(st["connects"]) == 2, "Connection close religa")
    # servidor mata a ligacao do pool: EOF sem resposta, retry
    queue({"data": b""}, resp(200, b"recuperado"))
    n, body = fetch("http://exemplo.com/5")
    check(body == b"recuperado" and len(st["connects"]) == 3,
          f"retry ligacao morta {body} {st['connects']}")

    # ---------- HTTPS e erros de certificado ----------
    reset()
    queue(resp(200, b"seguro"))
    n, body = fetch("https://exemplo.com/seguro")
    check(body == b"seguro", "https")
    check(st["connects"] == [("tls", 443, "exemplo.com")],
          f"tls connect {st['connects']}")
    check(st["alpn"] == [b"http/1.1"], "alpn http/1.1")
    for x509, want in [(-3, -7), (-4, -8), (-5, -9), (-6, -10),
                       (-7, -10), (-2, -11), (-10, -11)]:
        reset()
        uc.mem_write(syms["tls_ret_script"], struct.pack("<i", -8))
        wr32("tls_x509_val", x509)
        n, _ = fetch("https://exemplo.com/")
        check(n == want, f"cert x509 {x509} -> {n}, esperado {want}")
        check(call("bnet_x509_error") == x509, "x509 cru guardado")
        check(all(c[0] == "tls" for c in st["connects"]),
              "sem fallback para http")
    for tls_ret, want in [(-5, -12), (-12, -13), (-13, -13),
                          (-7, -13), (-3, -5), (-2, -4)]:
        reset()
        uc.mem_write(syms["tls_ret_script"], struct.pack("<i", tls_ret))
        n, _ = fetch("https://exemplo.com/")
        check(n == want, f"tls {tls_ret} -> {n}, esperado {want}")
    # downgrade https->http assinalado, cookie Secure nao desce
    reset()
    queue(resp(302, b"", [b"Location: http://exemplo.com/claro",
                          b"Set-Cookie: s=1; Secure; Path=/"]),
          resp(200, b"claro"))
    n, body = fetch("https://exemplo.com/inicio")
    check(body == b"claro" and call("bnet_redirect_downgraded") == 1,
          "downgrade assinalado")
    check(b"Cookie:" not in st["requests"][-1], "secure nao desce")

    # https EOF sem close_notify com corpo EOF = truncado
    reset()
    queue({"data": b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
                     b"\r\nparcial", "eof_clean": False})
    n, _ = fetch("https://exemplo.com/eof")
    check(n == -16, f"https sem close_notify rc={n}")
    reset()
    queue({"data": b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
                     b"\r\ninteiro", "eof_clean": True})
    n, body = fetch("https://exemplo.com/eof")
    check(body == b"inteiro", "https close_notify limpo")

    # ---------- erros de transporte/protocolo ----------
    reset()
    wr32("dns_ret", 3)
    n, _ = fetch("http://naoexiste.exemplo/")
    check(n == -3, f"dns rc={n}")
    reset()
    wr32("dns_ret", 2)
    n, _ = fetch("http://exemplo.com/")
    check(n == -21, f"sem rede rc={n}")
    reset()
    wr32("tcp_connect_ret", 1)
    n, _ = fetch("http://exemplo.com/")
    check(n == -20, f"tcp ocupado rc={n}")
    reset()
    queue({"never": True})
    n, _ = fetch("http://exemplo.com/lento", timeout=1000)
    check(n == -5, f"timeout rc={n}")
    reset()
    queue(resp(raw=b"HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n"
                   b"curto"))
    n, _ = fetch("http://exemplo.com/truncado")
    check(n == -16, f"truncado rc={n}")
    reset()
    queue(resp(raw=b"OLA ISTO NAO E HTTP\r\n\r\n"))
    n, _ = fetch("http://exemplo.com/mau")
    check(n == -14, f"protocolo mau rc={n}")
    reset()
    queue(resp(200, b"x" * 1000))
    n, _ = fetch("http://exemplo.com/grande", cap=100)
    check(n == -15, f"grande demais rc={n}")
    reset()
    queue(resp(raw=b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n"
                   b"Content-Length: 6\r\n\r\n12345"))
    n, _ = fetch("http://exemplo.com/cldup")
    check(n == -14, f"CL duplicado rc={n}")

    # ---------- modo privado ----------
    reset()
    queue(resp(200, b"ok", [b"Set-Cookie: a=1; Path=/",
                            b"Cache-Control: max-age=60"]))
    fetch("http://exemplo.com/priv")
    call("bnet_set_private", 1)
    queue(resp(200, b"ok2", [b"Cache-Control: max-age=60"]))
    n, body = fetch("http://exemplo.com/priv")
    check(body == b"ok2" and call("bnet_from_cache") == 0,
          "privado sem cache")
    check(b"Cookie:" not in st["requests"][-1], "privado sem cookies")
    call("bnet_set_private", 0)

    # ---------- downloads ----------
    reset()
    pdf = b"%PDF-falso" * 100
    queue(resp(200, pdf, [
        b"Content-Type: application/pdf",
        "Content-Disposition: attachment; "
        "filename*=UTF-8''relat%C3%B3rio.pdf".encode()]))
    uc.mem_write(URL, b"http://exemplo.com/ficheiro?id=9\0")
    n = call("bnet_download", URL, 0, 5000, TMP, 512)
    path = cstr(TMP).decode()
    check(n == len(pdf), f"download bytes {n}")
    check(path == "Usuário/teste/Downloads/relatório.pdf",
          f"download caminho {path}")
    check(st["fs"].get(path) == pdf, "download conteudo no FS")
    check("Usuário/teste/Downloads" in st["mkdirs"], "mkdir Downloads")
    # segunda vez: dedup " (2)"
    queue(resp(200, pdf, [
        "Content-Disposition: attachment; "
        "filename*=UTF-8''relat%C3%B3rio.pdf".encode()]))
    n = call("bnet_download", URL, 0, 5000, TMP, 512)
    check(cstr(TMP).decode() ==
          "Usuário/teste/Downloads/relatório (2).pdf",
          f"dedup {cstr(TMP)}")
    # nome sugerido saneado
    queue(resp(200, b"dados"))
    uc.mem_write(TMP + 1000, b"../../evil.sh\0")
    n = call("bnet_download", URL, TMP + 1000, 5000, TMP, 512)
    check(cstr(TMP).decode().endswith("/Downloads/evil.sh"),
          f"saneado {cstr(TMP)}")
    # nome do URL
    queue(resp(200, b"dados"))
    uc.mem_write(URL, b"http://exemplo.com/docs/manual%20final.txt\0")
    n = call("bnet_download", URL, 0, 5000, TMP, 512)
    check(cstr(TMP).decode().endswith("/Downloads/manual final.txt"),
          f"nome do url {cstr(TMP)}")
    # 404 nao guarda
    queue(resp(404, b"erro"))
    uc.mem_write(URL, b"http://exemplo.com/falta.bin\0")
    n = call("bnet_download", URL, 0, 5000, TMP, 512)
    check(n == -23 and not any("falta" in p for p in st["fs"]),
          f"download 404 rc={n}")
    # sem sessao
    queue(resp(200, b"dados"))
    wr32("stub_home_len", -1)
    n = call("bnet_download", URL, 0, 5000, TMP, 512)
    check(n == -24, f"sem sessao rc={n}")


    # ---------- casos extra ----------
    # HEAD/204 com Content-Encoding nao tentam descomprimir
    reset()
    queue(resp(200, b"", [b"Content-Encoding: gzip",
                          b"Content-Length: 999"]))
    n, _ = request("http://exemplo.com/cabeca-gz", method="HEAD")
    check(n == 0, f"HEAD gzip rc={n}")
    queue(resp(204, b"", [b"Content-Encoding: br"]))
    n, _ = fetch("http://exemplo.com/sem-corpo")
    check(n == 0 and call("bnet_status") == 204, "204 br")
    # nome de cabecalho com espaco antes de ':' e linhas em
    # branco antes do estado sao tolerados
    reset()
    queue(resp(raw=b"\r\nHTTP/1.1 200 OK\r\nContent-Length : 2\r\n"
                   b"\r\nok"))
    n, body = fetch("http://exemplo.com/espacos")
    check(body == b"ok", f"espacos cabecalho {body}")
    # cabecalhos extra + referer; injecao recusada
    reset()
    queue(resp(200, b"ok"))
    n, _ = request("http://exemplo.com/x",
                   extra="X-Extra: sim\r\n",
                   referer="http://exemplo.com/origem")
    check(b"X-Extra: sim" in st["requests"][0] and
          b"Referer: http://exemplo.com/origem" in st["requests"][0],
          "extra+referer")
    n, _ = request("http://exemplo.com/x",
                   extra="X-Mau: 1\r\n\r\ncorpo-injetado")
    check(n == -1, f"injecao extra rc={n}")
    # chunk mau e cabecalhos enormes
    reset()
    queue(resp(raw=b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n"
                   b"\r\nZZ\r\nabc\r\n0\r\n\r\n"))
    n, _ = fetch("http://exemplo.com/chunk-mau")
    check(n == -14, f"chunk mau rc={n}")
    reset()
    queue(resp(200, b"ok", [b"X-Enorme: " + b"a" * 20000]))
    n, _ = fetch("http://exemplo.com/cabecalhos-enormes")
    check(n == -15, f"cabecalhos enormes rc={n}")
    # cache: Set-Cookie e Vary nao guardam
    reset()
    queue(resp(200, b"v1", [b"Cache-Control: max-age=60",
                            b"Set-Cookie: a=1; Path=/"]))
    fetch("http://exemplo.com/com-cookie")
    queue(resp(200, b"v2", [b"Cache-Control: max-age=60"]))
    n, body = fetch("http://exemplo.com/com-cookie")
    check(body == b"v2", "set-cookie nao vai para cache")
    queue(resp(200, b"v1", [b"Cache-Control: max-age=60",
                            b"Vary: Accept-Language"]))
    fetch("http://exemplo.com/com-vary")
    queue(resp(200, b"v2", [b"Cache-Control: max-age=60"]))
    n, body = fetch("http://exemplo.com/com-vary")
    check(body == b"v2", "vary nao vai para cache")
    # __Host- exige Secure+Path=/+host-only
    reset()
    queue(resp(200, b"ok", [
        b"Set-Cookie: __Host-bom=1; Secure; Path=/",
        b"Set-Cookie: __Host-mau=2; Secure; Path=/a",
        b"Set-Cookie: __Secure-mau=3; Path=/",
    ]))
    fetch("https://exemplo.com/")
    check(call("bnet_cookies_count") == 1,
          f"prefixos cookie {call('bnet_cookies_count')}")
    # deserializar lixo
    uc.mem_write(TMP, b"lixo sem cabecalho\n")
    check(call("bnet_cookies_deserialize", TMP, 18) == -1,
          "deserialize mau")
    # redirect http->https (upgrade) sem flag de downgrade
    reset()
    queue(resp(301, b"", [b"Location: https://exemplo.com/seguro"]),
          resp(200, b"seguro"))
    n, body = fetch("http://exemplo.com/inicio")
    check(body == b"seguro" and call("bnet_redirect_downgraded") == 0,
          "upgrade https")
    check([c[0] for c in st["connects"]] == ["tcp", "tls"],
          "upgrade liga tls")

    print(f"OK browser_net: {nchecks[0]} verificacoes")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except AssertionError as e:
        print(f"FALHOU: {e}")
        sys.exit(1)
