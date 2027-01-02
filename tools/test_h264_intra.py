#!/usr/bin/env python3
"""Prova do nucleo intra H.264 (h264.S, frente A) contra o ffmpeg.

Compila h264.S isolado, executa no Unicorn sobre fluxos
Annex B gerados com ffmpeg/libx264 (Constrained Baseline,
CAVLC, sem deblocking para isolar a fase 1, so frames IDR)
e compara cada frame YUV420p bit a bit com o framemd5 do
ffmpeg (tolerancia zero: a descodificacao H.264 e inteira
e deterministica). Casos de erro: perfil High/CABAC e
fluxo truncado tem de dar erro claro, sem crash.

Uso: python3 tools/test_h264_intra.py
Requer: clang, ld.lld, unicorn, ffmpeg (libx264).
Desenvolvido por tiagoclc
"""
import hashlib
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
try:
    import unicorn  # noqa: F401
except ImportError:  # instalacao local sem sudo (ver test_h264.py)
    sys.path.insert(0, os.path.expanduser("~/.local/unicorn-pkg"))

BASE = 0x100000
MEM = 128 * 1024 * 1024
SCRATCH = BASE + 64 * 1024 * 1024
STACK = BASE + MEM - 0x10000
SENTINEL = BASE + MEM - 0x1000

LINKER = """
SECTIONS {
  . = 0x100000;
  .text : { *(.text) }
  .rodata : { *(.rodata) }
  .data : { *(.data) }
  .bss : { *(.bss) }
}
"""


def build(tmp):
    with open(os.path.join(tmp, "link.ld"), "w") as f:
        f.write(LINKER)
    obj = os.path.join(tmp, "h264.o")
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                    os.path.join(ROOT, "h264.S"), "-o", obj],
                   cwd=ROOT, check=True)
    # h264_mb_info e definido em h264_deblock.S (frente B);
    # neste teste isolado do nucleo entra um stub com o
    # mesmo tamanho (3600 MB * 16 bytes).
    stub = os.path.join(tmp, "stub.S")
    with open(stub, "w") as f:
        f.write('.section .bss,"aw",@nobits\n'
                '.globl h264_mb_info\n'
                'h264_mb_info: .space 3600*16\n')
    stub_obj = os.path.join(tmp, "stub.o")
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                    stub, "-o", stub_obj], check=True)
    elf = os.path.join(tmp, "test.elf")
    subprocess.run(["ld.lld", "-T", os.path.join(tmp, "link.ld"),
                    "-o", elf, obj, stub_obj], check=True)
    binary = os.path.join(tmp, "test.bin")
    subprocess.run(["ld.lld", "--oformat=binary", "-T",
                    os.path.join(tmp, "link.ld"), "-o", binary,
                    obj, stub_obj], check=True)
    syms = {}
    out = subprocess.run(["nm", elf], capture_output=True, text=True,
                         check=True).stdout
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 3:
            syms[parts[2]] = int(parts[0], 16)
    with open(binary, "rb") as f:
        return f.read(), syms


class VM:
    def __init__(self, data, syms):
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        from unicorn.arm64_const import (UC_ARM64_REG_SP,
                                         UC_ARM64_REG_LR,
                                         UC_ARM64_REG_X0)
        self.syms = syms
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, data)
        self.uc.reg_write(UC_ARM64_REG_SP, STACK)
        self.uc.reg_write(UC_ARM64_REG_LR, SENTINEL)
        self._x0 = UC_ARM64_REG_X0

    def call(self, name, args=(), count=2_000_000_000):
        from unicorn.arm64_const import UC_ARM64_REG_LR
        for i, a in enumerate(args):
            self.uc.reg_write(self._x0 + i, a & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(UC_ARM64_REG_LR, SENTINEL)
        self.uc.emu_start(self.syms[name], SENTINEL, count=count)
        return self.uc.reg_read(self._x0)

    def reg(self, i):
        return self.uc.reg_read(self._x0 + i)

    def u32(self, name):
        return struct.unpack("<I", self.uc.mem_read(self.syms[name], 4))[0]

    def frame_yuv(self):
        """Frame atual recortado (largura x altura) YUV420p."""
        self.call("h264_frame_info")
        w, h, stride_y = self.reg(0), self.reg(1), self.reg(2)
        py, pu, pv, stride_c = (self.reg(3), self.reg(4),
                                self.reg(5), self.reg(6))
        out = bytearray()
        for y in range(h):
            out += self.uc.mem_read(py + y * stride_y, w)
        for plane in (pu, pv):
            for y in range(h // 2):
                out += self.uc.mem_read(plane + y * stride_c, w // 2)
        return bytes(out), w, h


def split_annexb(data):
    """Divide em NALs (sem codigo de inicio)."""
    starts = []
    i = 0
    while i + 2 < len(data):
        if data[i] == 0 and data[i + 1] == 0 and data[i + 2] == 1:
            starts.append((i, i + 3))
            i += 3
        else:
            i += 1
    nals = []
    for j, (sc, begin) in enumerate(starts):
        end = starts[j + 1][0] if j + 1 < len(starts) else len(data)
        nal = data[begin:end].rstrip(b"\x00")
        if nal:
            nals.append(nal)
    return nals


def group_aus(nals):
    """Agrupa NALs em unidades de acesso: SPS/PPS/SEI/AUD
    juntam-se a fatia seguinte; fatias seguintes da mesma
    imagem (sem AUD/SPS entre elas) ficam no mesmo AU."""
    aus = []
    cur = []
    have_slice = False
    for nal in nals:
        t = nal[0] & 31
        if t == 9 and cur:            # AUD: novo AU
            aus.append(cur)
            cur = []
            have_slice = False
        if t in (7, 8) and have_slice:
            aus.append(cur)
            cur = []
            have_slice = False
        cur.append(nal)
        if t in (1, 5):
            have_slice = True
    if cur:
        aus.append(cur)
    # juntar AUs sem fatia ao seguinte
    merged = []
    pending = []
    for au in aus:
        if any((n[0] & 31) in (1, 5) for n in au):
            merged.append(pending + au)
            pending = []
        else:
            pending += au
    if pending:
        merged.append(pending)
    return merged


def annexb(aus_nals):
    return b"".join(b"\x00\x00\x00\x01" + n for n in aus_nals)


def encode(tmp, name, size, frames, extra, qp=None, source="testsrc2"):
    path = os.path.join(tmp, name + ".h264")
    args = ["ffmpeg", "-y", "-v", "error", "-f", "lavfi",
            "-i", f"{source}=size={size}:rate=30",
            "-frames:v", str(frames),
            "-c:v", "libx264", "-profile:v", "baseline",
            "-pix_fmt", "yuv420p", "-g", "1",
            "-x264-params",
            "cabac=0:bframes=0:ref=1:no-deblock=1:aud=1" + extra]
    if qp is not None:
        args += ["-qp", str(qp)]
    args += ["-f", "h264", path]
    subprocess.run(args, check=True)
    with open(path, "rb") as f:
        return path, f.read()


def framemd5(path):
    out = subprocess.run(["ffmpeg", "-v", "error", "-i", path,
                          "-f", "framemd5", "-"],
                         capture_output=True, text=True,
                         check=True).stdout
    hashes = []
    for line in out.splitlines():
        if line.startswith("#"):
            continue
        parts = [p.strip() for p in line.split(",")]
        hashes.append(parts[-1])
    return hashes


CASES = [
    # nome, tamanho, frames, params extra, qp
    ("qcif176x144", "176x144", 5, "", None),
    ("vga640x480", "640x480", 3, "", None),
    ("qvga320x240-qp18", "320x240", 3, "", 18),
    ("qvga320x240-qp40", "320x240", 3, "", 40),
    ("vga-slices4", "640x480", 2, ":slices=4", None),
    ("recorte640x360", "640x360", 3, "", None),
    ("recorte426x240", "426x240", 3, "", None),
    ("qcif-qp4", "176x144", 2, "", 4),
    ("qcif-qp51", "176x144", 2, "", 51),
]


def main():
    tmp = tempfile.mkdtemp(prefix="pios-h264-intra-")
    data, syms = build(tmp)
    print(f"binario de teste: {len(data)} bytes")
    failures = []
    for name, size, frames, extra, qp in CASES:
        path, stream = encode(tmp, name, size, frames, extra, qp)
        ref = framemd5(path)
        aus = group_aus(split_annexb(stream))
        vm = VM(data, syms)
        vm.call("h264_reset")
        got = []
        rc = None
        for au in aus:
            blob = annexb(au)
            vm.uc.mem_write(SCRATCH, blob)
            rc = vm.call("h264_decode_au", (SCRATCH, len(blob), 0))
            if rc != 0:
                break
            yuv, w, h = vm.frame_yuv()
            got.append(hashlib.md5(yuv).hexdigest())
        ok = rc == 0 and got == ref
        print(f"{'OK  ' if ok else 'FALHA'} {name} frames={len(got)}/"
              f"{len(ref)} rc={rc}")
        if not ok:
            failures.append(name)
            for i, (g, r) in enumerate(zip(got, ref)):
                if g != r:
                    print(f"  frame {i}: nosso {g} ffmpeg {r}")
                    break
    # length-prefixed (formato MP4/AVCC): 4, 2 e 1 bytes
    for ls in (4, 2, 1):
        name = f"length-prefixed-{ls}"
        path, stream = encode(tmp, name, "176x144", 2, "", 40,
                              source="rgbtestsrc")
        ref = framemd5(path)
        # sem SEI (561 bytes nao cabem num prefixo de 1 byte;
        # o descodificador ignora-o de qualquer forma)
        aus = [[n for n in au if (n[0] & 31) != 6]
               for au in group_aus(split_annexb(stream))]
        if any(len(n) >= (1 << (8 * ls)) for au in aus for n in au):
            print(f"SKIP {name} (NAL maior que o prefixo)")
            continue
        vm = VM(data, syms)
        vm.call("h264_reset")
        got = []
        rc = None
        for au in aus:
            blob = b"".join(len(n).to_bytes(ls, "big") + n
                            for n in au)
            vm.uc.mem_write(SCRATCH, blob)
            rc = vm.call("h264_decode_au", (SCRATCH, len(blob), ls))
            if rc != 0:
                break
            yuv, w, h = vm.frame_yuv()
            got.append(hashlib.md5(yuv).hexdigest())
        ok = rc == 0 and got == ref
        print(f"{'OK  ' if ok else 'FALHA'} {name} "
              f"frames={len(got)}/{len(ref)} rc={rc}")
        if not ok:
            failures.append(name)
    # casos de erro claro
    for name, profile, params in [
            ("high-profile", "high", "cabac=1:bframes=0"),
            ("main-cabac", "main", "cabac=1:bframes=0")]:
        path = os.path.join(tmp, name + ".h264")
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "lavfi",
             "-i", "testsrc2=size=176x144:rate=30", "-frames:v", "1",
             "-c:v", "libx264", "-profile:v", profile,
             "-pix_fmt", "yuv420p", "-x264-params", params,
             "-f", "h264", path], check=True)
        with open(path, "rb") as f:
            stream = f.read()
        vm = VM(data, syms)
        vm.call("h264_reset")
        vm.uc.mem_write(SCRATCH, stream)
        rc = vm.call("h264_decode_au", (SCRATCH, len(stream), 0))
        if rc >= 1 << 31:
            rc -= 1 << 32
        ok = rc < 0
        print(f"{'OK  ' if ok else 'FALHA'} {name} rc={rc} (erro claro)")
        if not ok:
            failures.append(name)
    # truncado: nao crashar, erro claro
    path, stream = encode(tmp, "trunc", "176x144", 1, "")
    vm = VM(data, syms)
    vm.call("h264_reset")
    blob = stream[:len(stream) // 2]
    vm.uc.mem_write(SCRATCH, blob)
    rc = vm.call("h264_decode_au", (SCRATCH, len(blob), 0))
    if rc >= 1 << 31:
        rc -= 1 << 32
    ok = rc < 0
    print(f"{'OK  ' if ok else 'FALHA'} truncado rc={rc} (erro claro)")
    if not ok:
        failures.append("truncado")
    if failures:
        print("FALHOU:", ", ".join(failures))
        return 1
    print("H.264 intra: todos os frames IDR bit a bit com o ffmpeg.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
