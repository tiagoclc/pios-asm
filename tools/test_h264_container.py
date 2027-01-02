#!/usr/bin/env python3
"""Verifica o contentor MP4/Annex B + app Video (frente D v0.9)
executando o assembly real (media.S+sound.S) no Unicorn.

Nao prova o descodificador H.264 (frentes A/B, teste proprio
em tools/test_h264.py): aqui ele e um stub fraco (sem ligar)
ou um descodificador falso que cumpre a ABI, p/ provar
parser de tabelas, leitura em fluxo, seek, relogio/descarte
e conversao YUV->ecra contra o ffmpeg/ffprobe.

Uso: python3 tools/test_h264_container.py
Requer: clang, ld.lld, unicorn, ffmpeg/ffprobe (libx264).
"""
import os
import random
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
MEM = 192 * 1024 * 1024
SENTINEL = BASE + MEM - 0x1000

STUBS = r"""
.section .text,"ax",@progbits
.globl app_geom, fill_rect, draw_text_t, draw_text_s
.globl fs_mount, fs_read_file, fs_write_file, strcmp
.globl fs_read_at, fs_path_of, fs_entry_id, fs_perm_id
.globl print_string, putc, print_dec, print_hex
.globl fb_ptr, fb_pitch, fs_slots, fs_table, font_data
.globl soft_shadow_rounded, gradient_rounded_rect, blend_rounded_rect
.globl text_width, fill_rounded_rect, fill_circle, fill_tri_right
.globl fill_tri_left, icon_tile, draw_app_icon_glyph, draw_text_title
.globl mouse_x, mouse_y, icon_sc256, wp_set_current_image
.globl hal_board, text_width_p, draw_text_p, draw_button2
.globl stub_file_ptr, stub_file_len, stub_reads
fs_perm_id:
    mov w0, #1
    ret
fs_entry_id:
    ldr w0, [x0, #264]
    ret
wp_set_current_image:
    mov w0, #-1
    ret
soft_shadow_rounded:
gradient_rounded_rect:
blend_rounded_rect:
fill_rounded_rect:
fill_circle:
fill_tri_right:
fill_tri_left:
icon_tile:
draw_app_icon_glyph:
draw_text_title:
draw_text_p:
draw_button2:
    ret
text_width:
text_width_p:
    mov w0, #0
    ret
app_geom:
    mov w0, #100
    mov w1, #50
    mov w2, #740
    mov w3, #560
    ret
fill_rect:
    ret
draw_text_t:
    ret
draw_text_s:
    ret
fs_mount:
    mov w0, #0
    ret
fs_read_file:
    mov w0, #-1
    ret
fs_write_file:
    mov w0, #0
    ret
// fs_read_at: x0=caminho x1=buf w2=max w3=offset -> bytes/-1
// (arquivo falso em stub_file_ptr/len, posto pelo teste)
fs_read_at:
    ldr x4, =stub_reads
    ldr w5, [x4]
    add w5, w5, #1
    str w5, [x4]
    ldr x4, =stub_file_ptr
    ldr x4, [x4]
    cbz x4, 9f
    ldr x5, =stub_file_len
    ldr w5, [x5]
    cmp w3, w5
    b.hs 8f
    sub w5, w5, w3
    cmp w2, w5
    b.le 1f
    mov w2, w5
1:  add x4, x4, w3, uxtw
    mov w3, #0
2:  cmp w3, w2
    b.ge 3f
    ldrb w5, [x4, w3, uxtw]
    strb w5, [x1, w3, uxtw]
    add w3, w3, #1
    b 2b
3:  mov w0, w2
    ret
8:  mov w0, #0
    ret
9:  mov w0, #-1
    ret
// fs_path_of: w0=id x1=buf w2=max -> bytes
fs_path_of:
    ldr x3, =stub_path
    mov w0, #0
1:  ldrb w4, [x3, w0, uxtw]
    strb w4, [x1, w0, uxtw]
    cbz w4, 2f
    add w0, w0, #1
    b 1b
2:  ret
strcmp:
1:  ldrb w2, [x0], #1
    ldrb w3, [x1], #1
    cmp w2, w3
    b.ne 2f
    cbnz w2, 1b
    mov w0, #0
    ret
2:  mov w0, #1
    ret
print_string:
    ret
putc:
    ret
print_dec:
    ret
print_hex:
    ret
.section .data,"aw",@progbits
.align 3
fb_ptr: .quad stub_fb
fb_pitch: .word 4096
fs_slots: .word 0
mouse_x: .word 0
hal_board: .word 3
mouse_y: .word 0
icon_sc256: .word 256
stub_file_ptr: .quad 0
stub_file_len: .word 0
stub_reads: .word 0
.section .bss,"aw",@nobits
.align 3
fs_table: .space 288*4
stub_fb: .space 1024*768*4
.section .rodata,"a",@progbits
stub_path: .asciz "Documentos/video.mp4"
.include "font.inc"
"""

FAKE_DECODER = r"""
// Descodificador falso que cumpre a ABI (so p/ este teste):
// regista chamadas e devolve um frame 320x240 conhecido.
.section .text,"ax",@progbits
.globl h264_reset, h264_decode_au, h264_frame_info
.globl fake_calls, fake_resets, fake_last_mode, fake_last_len
.globl fake_first_mode, fake_ret, fake_y, fake_u, fake_v
h264_reset:
    ldr x0, =fake_resets
    ldr w1, [x0]
    add w1, w1, #1
    str w1, [x0]
    ret
h264_decode_au:
    ldr x3, =fake_calls
    ldr w4, [x3]
    cbnz w4, 1f
    ldr x3, =fake_first_mode
    str w2, [x3]
1:  ldr x3, =fake_calls
    ldr w4, [x3]
    add w4, w4, #1
    str w4, [x3]
    ldr x3, =fake_last_mode
    str w2, [x3]
    ldr x3, =fake_last_len
    str w1, [x3]
    ldr x3, =fake_ret
    ldr w0, [x3]
    ret
h264_frame_info:
    mov w0, #320
    mov w1, #240
    mov w2, #320
    mov w6, #160
    ldr x3, =fake_y
    ldr x4, =fake_u
    ldr x5, =fake_v
    ret
.section .data,"aw",@progbits
fake_calls: .word 0
fake_resets: .word 0
fake_last_mode: .word -1
fake_first_mode: .word -1
fake_last_len: .word 0
fake_ret: .word 0
.section .bss,"aw",@nobits
fake_y: .space 320*240
fake_u: .space 160*120
fake_v: .space 160*120
"""

LINKER = """
SECTIONS {
  . = 0x100000;
  .text : { *(.text) }
  .rodata : { *(.rodata) }
  .data : { *(.data) }
  .bss : { *(.bss) }
}
"""


def build(tmp, fake):
    tag = "fake" if fake else "stub"
    with open(os.path.join(tmp, f"stubs-{tag}.S"), "w") as f:
        f.write(STUBS + (FAKE_DECODER if fake else ""))
    with open(os.path.join(tmp, "link.ld"), "w") as f:
        f.write(LINKER)
    objs = []
    for src in ["media.S", "sound.S"]:
        obj = os.path.join(tmp, f"{tag}-{src}.o")
        wrap = os.path.join(tmp, f"wrap-{tag}-{src}")
        with open(wrap, "w") as f:
            f.write(".equ PERIPHERAL_BASE, 0x3F000000\n")
            f.write(".equ BTN_PRIMARY, 0\n.equ BTN_SECONDARY, 1\n"
                    ".equ BTN_AUTO, 4\n")
            f.write(f'.include "{src}"\n')
        subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                        wrap, "-o", obj], cwd=ROOT, check=True)
        objs.append(obj)
    obj = os.path.join(tmp, f"stubs-{tag}.o")
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                    os.path.join(tmp, f"stubs-{tag}.S"), "-o", obj],
                   cwd=ROOT, check=True)
    objs.append(obj)
    elf = os.path.join(tmp, f"test-{tag}.elf")
    subprocess.run(["ld.lld", "-T", os.path.join(tmp, "link.ld"),
                    "-o", elf] + objs, check=True)
    binary = os.path.join(tmp, f"test-{tag}.bin")
    subprocess.run(["ld.lld", "--oformat=binary", "-T",
                    os.path.join(tmp, "link.ld"), "-o", binary] + objs,
                   check=True)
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
                                         UC_ARM64_REG_CPACR_EL1)
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, data)
        self.uc.mem_map(0x3F000000, 0x400000)
        self.uc.reg_write(UC_ARM64_REG_CPACR_EL1, 3 << 20)
        self.syms = syms
        self.sp, self.lr = UC_ARM64_REG_SP, UC_ARM64_REG_LR
        self.insns = 0

    def call(self, name, *args, count=300_000_000):
        from unicorn.arm64_const import UC_ARM64_REG_X0
        self.uc.reg_write(self.sp, BASE + MEM - 0x10000)
        self.uc.reg_write(self.lr, SENTINEL)
        for i, a in enumerate(args):
            self.uc.reg_write(UC_ARM64_REG_X0 + i,
                              a & 0xFFFFFFFFFFFFFFFF)
        self.uc.emu_start(self.syms[name], SENTINEL, count=count)
        return self.uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF

    def i32ret(self, v):
        return v - 2**32 if v >= 2**31 else v

    def u32(self, name):
        return struct.unpack("<I", self.uc.mem_read(
            self.syms[name], 4))[0]

    def i32(self, name):
        return struct.unpack("<i", self.uc.mem_read(
            self.syms[name], 4))[0]

    def set32(self, name, v):
        self.uc.mem_write(self.syms[name], struct.pack("<i", v))

    def set64(self, name, v):
        self.uc.mem_write(self.syms[name], struct.pack("<q", v))

    def status(self):
        raw = bytes(self.uc.mem_read(self.syms["md_status_buf"], 128))
        return raw.split(b"\0")[0].decode("utf-8", "replace")

    def load_mem(self, data, name):
        self.uc.mem_write(self.syms["md_file_buf"], data)
        self.set32("md_file_len", len(data))
        self.uc.mem_write(self.syms["md_file_name"],
                          name.encode() + b"\0")

    def samples(self):
        n = self.u32("vid_nframes")
        raw = bytes(self.uc.mem_read(self.syms["vid_samples"], n * 16))
        return [struct.unpack_from("<IIII", raw, i * 16)
                for i in range(n)]


def ffmpeg(args, **kw):
    subprocess.run(["ffmpeg", "-v", "error", "-y"] + args,
                   check=True, **kw)


def packets(path):
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "v:0",
         "-show_entries", "packet=pos,size,flags",
         "-of", "csv=p=0", path],
        capture_output=True, text=True, check=True).stdout
    res = []
    for line in out.strip().splitlines():
        size, pos, flags = line.split(",")  # ordem do ffprobe
        res.append((int(pos), int(size), flags.startswith("K")))
    return res


# ---- construtor MP4 minimo p/ casos que o ffmpeg nao gera ----
def box(typ, payload):
    return struct.pack(">I4s", 8 + len(payload), typ) + payload


def fullbox(typ, version, flags, payload):
    return box(typ, bytes([version]) + flags.to_bytes(3, "big") + payload)


def make_mp4(path, sps, pps, samples, length_size=4, co64=False,
             chunks=None, stsc=None, stss=None, ctts=None,
             fixed_size=0, timescale=90000, delta=6000,
             width=320, height=240):
    """samples: lista de bytes (ja length-prefixed). chunks:
    lista de listas de indices; omissao 1 chunk com tudo."""
    if chunks is None:
        chunks = [list(range(len(samples)))]
    if stsc is None:
        stsc = [(1, len(chunks[0]), 1)]
    avcc = bytes([1, 66, 0xC0, 30, 0xFC | (length_size - 1), 0xE1])
    avcc += struct.pack(">H", len(sps)) + sps
    avcc += bytes([1]) + struct.pack(">H", len(pps)) + pps
    avc1 = (b"\0" * 6 + struct.pack(">H", 1) + b"\0" * 16 +
            struct.pack(">HH", width, height) +
            struct.pack(">II", 0x480000, 0x480000) + b"\0" * 4 +
            struct.pack(">H", 1) + b"\0" * 32 +
            struct.pack(">Hh", 0x18, -1) + box(b"avcC", avcc))
    assert len(avc1) == 78 + 8 + len(avcc)  # +size/type=86
    stsd = fullbox(b"stsd", 0, 0, struct.pack(">I", 1) +
                   box(b"avc1", avc1))
    stts = fullbox(b"stts", 0, 0, struct.pack(
        ">III", 1, len(samples), delta))
    stbl_parts = [stsd, stts]
    if stss is not None:
        stbl_parts.append(fullbox(b"stss", 0, 0, struct.pack(
            ">I", len(stss)) + b"".join(
                struct.pack(">I", x) for x in stss)))
    if ctts is not None:
        stbl_parts.append(fullbox(b"ctts", 0, 0, struct.pack(
            ">I", len(ctts)) + b"".join(
                struct.pack(">II", c, o) for c, o in ctts)))
    stbl_parts.append(fullbox(b"stsc", 0, 0, struct.pack(
        ">I", len(stsc)) + b"".join(
            struct.pack(">III", *e) for e in stsc)))
    if fixed_size:
        stsz = fullbox(b"stsz", 0, 0, struct.pack(
            ">II", fixed_size, len(samples)))
    else:
        stsz = fullbox(b"stsz", 0, 0, struct.pack(
            ">II", 0, len(samples)) + b"".join(
                struct.pack(">I", len(x)) for x in samples))
    stbl_parts.append(stsz)
    # mdat com chunks separados por 13 bytes de lixo
    ftyp = box(b"ftyp", b"isom" + struct.pack(">I", 512) +
               b"isomiso2avc1")
    mdat_hdr = 8
    # offsets dependem do tamanho do moov: iterar 2x
    chunk_offsets = [0] * len(chunks)
    for _ in range(3):
        if co64:
            stco = fullbox(b"co64", 0, 0, struct.pack(
                ">I", len(chunks)) + b"".join(
                    struct.pack(">Q", o) for o in chunk_offsets))
        else:
            stco = fullbox(b"stco", 0, 0, struct.pack(
                ">I", len(chunks)) + b"".join(
                    struct.pack(">I", o) for o in chunk_offsets))
        stbl = box(b"stbl", b"".join(stbl_parts + [stco]))
        minf = box(b"minf", box(b"vmhd", b"\0" * 12) + stbl)
        mdhd = fullbox(b"mdhd", 0, 0, struct.pack(
            ">IIII", 0, 0, timescale, len(samples) * delta) +
            b"\x55\xc4\0\0")
        hdlr = fullbox(b"hdlr", 0, 0, struct.pack(">I", 0) +
                       b"vide" + b"\0" * 12 + b"Video\0")
        mdia = box(b"mdia", mdhd + hdlr + minf)
        tkhd = fullbox(b"tkhd", 0, 3, struct.pack(
            ">II", 0, 0) + struct.pack(">I", 1) + b"\0" * 4 +
            struct.pack(">I", len(samples) * delta) + b"\0" * 52 +
            struct.pack(">II", width << 16, height << 16))
        trak = box(b"trak", tkhd + mdia)
        mvhd = fullbox(b"mvhd", 0, 0, struct.pack(
            ">IIII", 0, 0, 1000, len(samples) * delta * 1000 // timescale)
            + b"\0" * 80)
        moov = box(b"moov", mvhd + trak)
        pos = len(ftyp) + len(moov) + mdat_hdr
        new_offsets = []
        for ch in chunks:
            new_offsets.append(pos)
            pos += sum(len(samples[i]) for i in ch) + 13
        if new_offsets == chunk_offsets:
            break
        chunk_offsets = new_offsets
    mdat_payload = b""
    for ch in chunks:
        for i in ch:
            mdat_payload += samples[i]
        mdat_payload += b"\xEE" * 13
    data = ftyp + moov + box(b"mdat", mdat_payload)
    with open(path, "wb") as f:
        f.write(data)
    return data


def extract_sps_pps_samples(mp4data):
    """Le SPS/PPS e amostras de um MP4 simples (1 faixa)."""
    # procura avcC
    i = mp4data.index(b"avcC") + 4
    assert mp4data[i] == 1
    ls = (mp4data[i + 4] & 3) + 1
    p = i + 6
    slen = struct.unpack_from(">H", mp4data, p)[0]
    sps = mp4data[p + 2:p + 2 + slen]
    p += 2 + slen
    assert mp4data[p] == 1
    plen = struct.unpack_from(">H", mp4data, p + 1)[0]
    pps = mp4data[p + 3:p + 3 + plen]
    return sps, pps, ls


def main():
    tmp = tempfile.mkdtemp(prefix="pios-h264d-test-")
    print("tmp:", tmp)
    data_stub, syms_stub = build(tmp, fake=False)
    data_fake, syms_fake = build(tmp, fake=True)
    failures = []

    def check(label, cond, detail=""):
        print(("OK  " if cond else "FALHA ") + label +
              (f"  {detail}" if detail else ""))
        if not cond:
            failures.append(label)

    # ---- gerar referencias com ffmpeg (baseline a serio) ----
    base = os.path.join(tmp, "base.mp4")
    ffmpeg(["-f", "lavfi", "-i",
            "testsrc2=size=320x240:rate=15:duration=3",
            "-c:v", "libx264", "-profile:v", "baseline", "-level", "3.0",
            "-x264-params", "cabac=0:bframes=0:ref=2:keyint=15",
            "-pix_fmt", "yuv420p", "-movflags", "+faststart", base])
    nofast = os.path.join(tmp, "nofast.mp4")
    ffmpeg(["-f", "lavfi", "-i",
            "testsrc2=size=320x240:rate=15:duration=3",
            "-c:v", "libx264", "-profile:v", "baseline", "-level", "3.0",
            "-x264-params", "cabac=0:bframes=0:ref=2:keyint=15",
            "-pix_fmt", "yuv420p", nofast])
    annexb = os.path.join(tmp, "base.h264")
    ffmpeg(["-i", base, "-c", "copy", "-bsf:v",
            "h264_mp4toannexb", annexb])
    av = os.path.join(tmp, "av.mp4")  # audio primeiro na ordem
    ffmpeg(["-f", "lavfi", "-i",
            "testsrc2=size=176x144:rate=10:duration=2",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=2",
            "-map", "1:a", "-map", "0:v",
            "-c:v", "libx264", "-profile:v", "baseline",
            "-x264-params", "cabac=0:bframes=0",
            "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", av])
    bfr = os.path.join(tmp, "bframes.mp4")
    ffmpeg(["-f", "lavfi", "-i",
            "testsrc2=size=176x144:rate=10:duration=2",
            "-c:v", "libx264", "-profile:v", "high",
            "-x264-params", "bframes=3", "-pix_fmt", "yuv420p", bfr])

    base_data = open(base, "rb").read()
    pk = packets(base)

    # ---- 1. parser MP4 em memoria vs ffprobe ----
    vm = VM(data_stub, syms_stub)
    vm.load_mem(base_data, "base.mp4")
    rc = vm.i32ret(vm.call("md_mp4_parse"))
    samp = vm.samples()
    ok = (rc == 0 and len(samp) == len(pk) == 45 and
          all(s[0] == p[0] and s[1] == p[1] and bool(s[3] & 1) == p[2]
              for s, p in zip(samp, pk)))
    check("mp4 faststart amostras=ffprobe", ok,
          f"rc={rc} n={len(samp)} chaves="
          f"{[i for i, s in enumerate(samp) if s[3] & 1]}")
    check("mp4 metadados", vm.u32("mp4_w") == 320 and
          vm.u32("mp4_h") == 240 and vm.u32("mp4_profile") == 66 and
          vm.u32("mp4_length_size") == 4 and
          vm.u32("mp4_fps_x100") == 1500 and
          vm.u32("mp4_dur_s") == 3 and vm.i32("mp4_err") == 0,
          f"fps_x100={vm.u32('mp4_fps_x100')} "
          f"timescale={vm.u32('mp4_timescale')}")
    sps, pps, _ = extract_sps_pps_samples(base_data)
    got = bytes(vm.uc.mem_read(vm.syms["vid_spspps"],
                               vm.u32("mp4_spspps_len")))
    check("avcC SPS/PPS em Annex B",
          got == b"\0\0\0\x01" + sps + b"\0\0\0\x01" + pps,
          f"{len(got)} bytes")
    # bytes da amostra 16 (chave) via read_at memoria
    vm.call("md_vid_read_at", vm.syms["vid_au_buf"],
            samp[15][0], samp[15][1])
    got = bytes(vm.uc.mem_read(vm.syms["vid_au_buf"], samp[15][1]))
    check("amostra lida = fatia do arquivo",
          got == base_data[samp[15][0]:samp[15][0] + samp[15][1]])

    # ---- 2. sem descodificador: erro claro, sem fingir ----
    check("stub: h264 nao disponivel",
          vm.call("md_h264_available") == 0)
    rc = vm.i32ret(vm.call("md_video_open_loaded"))
    check("stub: abrir mostra construcao",
          rc == 0 and "constru" in vm.status() and
          vm.u32("md_img_ok") == 0, vm.status())
    vm.set32("md_loaded_app", 13)
    vm.call("media_key", 13, ord(" "))
    check("stub: Tocar nao finge",
          vm.u32("vid_playing") == 0 and "constru" in vm.status(),
          vm.status())
    rc = vm.i32ret(vm.call("md_h264_show", 0))
    check("stub: decode devolve -100", rc == -100, f"rc={rc}")
    vm.call("media_draw_app", 13)
    vm.call("media_click", 13, 400, 200)
    check("stub: draw/click sem crash", True)

    # ---- 3. streaming PiOSFS (moov no fim) ----
    vm = VM(data_fake, syms_fake)
    nf_data = open(nofast, "rb").read()
    file_addr = vm.syms["md_pcm_buf"]
    vm.uc.mem_write(file_addr, nf_data)
    vm.set64("stub_file_ptr", file_addr)
    vm.set32("stub_file_len", len(nf_data))
    # fs_table: 1 entrada video.mp4
    entry = bytearray(288)
    entry[:9] = b"video.mp4"
    struct.pack_into("<Q", entry, 256, len(nf_data))
    struct.pack_into("<I", entry, 264, 7)    # id
    struct.pack_into("<I", entry, 268, 0)    # tipo arquivo
    struct.pack_into("<i", entry, 272, 0)    # pai raiz
    vm.uc.mem_write(vm.syms["fs_table"], bytes(entry))
    vm.set32("fs_slots", 1)
    name_addr = vm.syms["md_file_name"]
    vm.uc.mem_write(name_addr, b"video.mp4\0")
    rc = vm.i32ret(vm.call("md_vid_resolve_path", name_addr))
    path = bytes(vm.uc.mem_read(vm.syms["vid_path_buf"], 64))
    check("resolve_path", rc == 0 and
          path.split(b"\0")[0] == b"Documentos/video.mp4" and
          vm.u32("vid_src_file") == 1 and
          vm.u32("vid_file_size") == len(nf_data), path.split(b"\0")[0])
    rc = vm.i32ret(vm.call("md_mp4_open_stream"))
    samp = vm.samples()
    pk_nf = packets(nofast)
    check("streaming moov-no-fim amostras=ffprobe",
          rc == 0 and len(samp) == len(pk_nf) and
          all(s[0] == p[0] and s[1] == p[1] for s, p in zip(samp, pk_nf)),
          f"rc={rc} n={len(samp)} leituras={vm.u32('stub_reads')}")

    # ---- 4. integracao c/ descodificador falso (ABI) ----
    # frame falso: Y gradiente, U/V neutros
    vm.uc.mem_write(vm.syms["fake_y"],
                    bytes((i % 320) * 255 // 319
                          for i in range(320 * 240)))
    vm.uc.mem_write(vm.syms["fake_u"], bytes([128]) * (160 * 120))
    vm.uc.mem_write(vm.syms["fake_v"], bytes([128]) * (160 * 120))
    rc = vm.i32ret(vm.call("md_video_seek", 0))
    check("seek 0: SPS/PPS Annex B primeiro, depois lengthSize 4",
          rc == 0 and vm.i32("fake_first_mode") == 0 and
          vm.i32("fake_last_mode") == 4 and
          vm.u32("fake_resets") == 1 and vm.u32("vid_cur") == 0 and
          vm.u32("md_img_ok") == 1 and vm.u32("md_img_w") == 320,
          f"calls={vm.u32('fake_calls')}")
    calls0 = vm.u32("fake_calls")
    rc = vm.i32ret(vm.call("md_video_seek", 20))
    check("seek 20 via chave 15 (6 amostras + SPS/PPS)",
          rc == 0 and vm.u32("vid_cur") == 20 and
          vm.u32("fake_calls") - calls0 == 7,
          f"delta={vm.u32('fake_calls') - calls0}")
    rc = vm.i32ret(vm.call("md_h264_show", 21))
    check("sequencial 21 sem seek", rc == 0 and
          vm.u32("vid_cur") == 21)
    # relogio: prazo vencido ha 1000 ms -> orcamento 4, descarte
    vm.set32("vid_playing", 1)
    now = 1_000_000
    vm.set64("vid_deadline_ms", now - 1000)
    dropped0 = vm.u32("vid_dropped")
    vm.call("md_video_tick_h264", now)
    check("tick atrasado: max 4 descodifica, descarta mostrar",
          vm.u32("vid_next") == 26 and
          vm.u32("vid_dropped") > dropped0,
          f"next={vm.u32('vid_next')} dropped={vm.u32('vid_dropped')}")
    # atraso enorme: salta p/ perto do relogio
    vm.set64("vid_deadline_ms", now - 100000)
    vm.call("md_video_tick_h264", now)
    check("tick atraso>2s: ressincroniza p/ o fim",
          vm.u32("vid_cur") >= 40, f"cur={vm.u32('vid_cur')}")
    # fim do video
    vm.call("md_video_seek", 44)
    vm.set32("vid_playing", 1)
    vm.set64("vid_deadline_ms", now - 10)
    vm.call("md_video_tick_h264", now)
    check("fim: para de tocar", vm.u32("vid_playing") == 0)

    # ---- 5. faixa de audio primeiro: escolhe avc1 ----
    vm = VM(data_stub, syms_stub)
    vm.load_mem(open(av, "rb").read(), "av.mp4")
    rc = vm.i32ret(vm.call("md_mp4_parse"))
    check("av.mp4 escolhe faixa avc1",
          rc == 0 and vm.u32("mp4_tracks") == 2 and
          vm.u32("mp4_w") == 176 and vm.u32("vid_nframes") == 20,
          f"rc={rc} tracks={vm.u32('mp4_tracks')} "
          f"n={vm.u32('vid_nframes')}")

    # ---- 6. B-frames/ctts: parse ok, reproducao recusada ----
    vm = VM(data_fake, syms_fake)
    vm.load_mem(open(bfr, "rb").read(), "bframes.mp4")
    rc = vm.i32ret(vm.call("md_mp4_parse"))
    check("ctts!=0: mp4_err=3",
          rc == 0 and vm.i32("mp4_err") == 3 and
          vm.u32("vid_nframes") > 0, f"rc={rc} err={vm.i32('mp4_err')}")
    rc = vm.i32ret(vm.call("md_video_seek", 0))
    check("ctts!=0: seek recusado sem descodificar",
          rc == -1 and vm.u32("fake_calls") == 0 and
          "fatias B" in vm.status(), vm.status())

    # ---- 7. Annex B ----
    vm = VM(data_stub, syms_stub)
    ab_data = open(annexb, "rb").read()
    vm.load_mem(ab_data, "base.h264")
    vm.set32("vid_file_size", len(ab_data))
    rc = vm.i32ret(vm.call("md_annexb_index"))
    samp = vm.samples()
    pk_ab = packets(annexb)
    keys = [i for i, s in enumerate(samp) if s[3] & 1]
    check("annexb indice=ffprobe",
          rc == 0 and len(samp) == len(pk_ab) and
          all(s[1] == p[1] and bool(s[3] & 1) == p[2]
              for s, p in zip(samp, pk_ab)),
          f"rc={rc} n={len(samp)} chaves={keys}")
    check("annexb AU comeca em codigo de inicio",
          all(ab_data[s[0]:s[0] + 3] in (b"\0\0\x01",) or
              ab_data[s[0]:s[0] + 4] == b"\0\0\0\x01" for s in samp))

    # ---- 8. MP4 artesanais: co64/stsc/stsz fixo/lengthSize ----
    def fake_sample(nals, ls):
        out = b""
        for nal in nals:
            out += len(nal).to_bytes(ls, "big") + nal
        return out

    idr = b"\x65" + b"\x88" * 500
    psl = b"\x41" + b"\x9a" * 200
    cases = []
    # co64 + 3 chunks + stsc variavel + stss
    smp = [fake_sample([idr], 4), fake_sample([psl], 4),
           fake_sample([psl], 4), fake_sample([idr], 4),
           fake_sample([psl], 4)]
    cases.append(("co64+stsc", dict(
        samples=smp, co64=True, chunks=[[0, 1], [2], [3, 4]],
        stsc=[(1, 2, 1), (2, 1, 1), (3, 2, 1)], stss=[1, 4])))
    # lengthSize 2 e 1
    smp2 = [fake_sample([idr, psl], 2), fake_sample([psl], 2)]
    cases.append(("lengthSize2", dict(samples=smp2, length_size=2,
                                      stss=[1])))
    smp1 = [fake_sample([b"\x65" + b"\x88" * 100], 1),
            fake_sample([b"\x41" + b"\x9a" * 50], 1)]
    cases.append(("lengthSize1", dict(samples=smp1, length_size=1,
                                      stss=[1])))
    # stsz fixo, sem stss (todas chave), ctts zero
    smp3 = [fake_sample([idr], 4)] * 3
    cases.append(("stsz-fixo sem-stss ctts0", dict(
        samples=smp3, fixed_size=len(smp3[0]),
        ctts=[(3, 0)])))
    for label, kw in cases:
        path = os.path.join(tmp, label.replace(" ", "_") + ".mp4")
        data = make_mp4(path, sps, pps, **kw)
        vm = VM(data_stub, syms_stub)
        vm.load_mem(data, "x.mp4")
        rc = vm.i32ret(vm.call("md_mp4_parse"))
        samp = vm.samples()
        exp_sizes = [len(x) for x in kw["samples"]]
        ok = (rc == 0 and [s[1] for s in samp] == exp_sizes and
              all(data[s[0]:s[0] + s[1]] == kw["samples"][i]
                  for i, s in enumerate(samp)))
        if kw.get("stss"):
            ok = ok and [i + 1 for i, s in enumerate(samp)
                         if s[3] & 1] == kw["stss"]
        if "sem-stss" in label:
            ok = ok and all(s[3] & 1 for s in samp)
        check(f"artesanal {label}", ok,
              f"rc={rc} err={vm.i32('mp4_err')} n={len(samp)} "
              f"ls={vm.u32('mp4_length_size')}")
    # lengthSize 3 = erro claro
    data = make_mp4(os.path.join(tmp, "ls3.mp4"), sps, pps,
                    [fake_sample([idr], 4)], length_size=3, stss=[1])
    vm = VM(data_stub, syms_stub)
    vm.load_mem(data, "ls3.mp4")
    rc = vm.i32ret(vm.call("md_mp4_parse"))
    check("lengthSize3 recusado", rc == -1 and vm.i32("mp4_err") == 9,
          f"rc={rc} err={vm.i32('mp4_err')}")
    # truncado / lixo
    for label, data in [("truncado", base_data[:2000]),
                        ("lixo", b"\x00" * 500),
                        ("vazio", b"")]:
        vm = VM(data_stub, syms_stub)
        vm.load_mem(data, "x.mp4")
        rc = vm.i32ret(vm.call("md_mp4_parse"))
        check(f"mp4 {label} erro sem crash", rc == -1,
              f"err={vm.i32('mp4_err')}")

    # ---- 9. YUV420p -> ecra vs ffmpeg ----
    def yuv_case(label, w, h, matrix, full, vf_in, vf_out,
                 source="gradients", mad_max=1.5, err_max=8):
        # gradients: prova coeficientes/gama (testsrc2 tem
        # detalhe de croma onde o filtro do swscale difere do
        # bilinear simples: MAD ~2.9 medido, nao e erro nosso)
        src = os.path.join(tmp, f"yuv-{label}.yuv")
        ref = os.path.join(tmp, f"yuv-{label}.rgb")
        ffmpeg(["-f", "lavfi", "-i",
                f"{source}=size={w}x{h}:rate=1:duration=1",
                "-vf", vf_in, "-frames:v", "1", "-f", "rawvideo", src])
        ffmpeg(["-f", "rawvideo", "-pix_fmt",
                "yuvj420p" if full else "yuv420p",
                "-s", f"{w}x{h}", "-i", src,
                "-vf", vf_out, "-frames:v", "1",
                "-f", "rawvideo", ref])
        yuv = open(src, "rb").read()
        refb = open(ref, "rb").read()
        vm = VM(data_stub, syms_stub)
        yaddr = vm.syms["md_pcm_buf"]
        vm.uc.mem_write(yaddr, yuv)
        rc = vm.i32ret(vm.call(
            "md_yuv420_to_img", yaddr, yaddr + w * h,
            yaddr + w * h + (w // 2) * (h // 2), w, h, w,
            matrix, 1 if full else 0))
        dw, dh = vm.u32("md_img_w"), vm.u32("md_img_h")
        raw = bytes(vm.uc.mem_read(vm.syms["md_img_buf"], dw * dh * 4))
        got = bytearray()
        for i in range(dw * dh):
            v = struct.unpack_from("<I", raw, i * 4)[0]
            got += bytes([(v >> 16) & 255, (v >> 8) & 255, v & 255])
        if (dw, dh) != (w, h):
            # referencia reduzida bilinear pelo ffmpeg
            ref2 = os.path.join(tmp, f"yuv-{label}-small.rgb")
            ffmpeg(["-f", "rawvideo", "-pix_fmt",
                    "yuvj420p" if full else "yuv420p",
                    "-s", f"{w}x{h}", "-i", src,
                    "-vf", vf_out + f",scale={dw}:{dh}:flags=bilinear",
                    "-frames:v", "1", "-f", "rawvideo", ref2])
            refb = open(ref2, "rb").read()
        n = min(len(got), len(refb))
        mad = sum(abs(got[i] - refb[i]) for i in range(n)) / max(n, 1)
        mx = max((abs(got[i] - refb[i]) for i in range(n)), default=999)
        check(f"yuv {label}", rc == 0 and mad < mad_max and
              mx < err_max,
              f"{dw}x{dh} MAD={mad:.2f} max={mx}")

    yuv_case("601-limitada", 320, 240, 601, False,
             "scale=out_color_matrix=bt601:out_range=tv,format=yuv420p",
             "scale=in_color_matrix=bt601:in_range=tv:out_range=pc,"
             "format=rgb24")
    yuv_case("709-limitada", 320, 240, 709, False,
             "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p",
             "scale=in_color_matrix=bt709:in_range=tv:out_range=pc,"
             "format=rgb24")
    yuv_case("601-completa", 320, 240, 601, True,
             "scale=out_color_matrix=bt601:out_range=pc,format=yuvj420p",
             "scale=in_color_matrix=bt601:in_range=pc:out_range=pc,"
             "format=rgb24")
    yuv_case("720p-reduz-1024", 1280, 720, 709, False,
             "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p",
             "scale=in_color_matrix=bt709:in_range=tv:out_range=pc,"
             "format=rgb24", source="testsrc2", mad_max=2.0,
             err_max=200)

    # ---- 10. fuzz curto: mutacoes nao crasham ----
    rng = random.Random(42)
    vm = VM(data_stub, syms_stub)
    crashes = 0
    for trial in range(150):
        data = bytearray(base_data)
        for _ in range(rng.randint(1, 24)):
            data[rng.randrange(len(data))] = rng.randrange(256)
        if trial % 3 == 0:
            data = data[:rng.randrange(100, len(data))]
        vm.load_mem(bytes(data), "fuzz.mp4")
        try:
            vm.call("md_mp4_parse", count=50_000_000)
        except Exception as e:  # unicorn.UcError
            crashes += 1
            print("  crash mp4 trial", trial, e)
    for trial in range(60):
        data = bytearray(ab_data)
        for _ in range(rng.randint(1, 24)):
            data[rng.randrange(len(data))] = rng.randrange(256)
        vm.load_mem(bytes(data), "fuzz.h264")
        vm.set32("vid_file_size", len(data))
        try:
            vm.call("md_annexb_index", count=50_000_000)
        except Exception as e:
            crashes += 1
            print("  crash annexb trial", trial, e)
    check("fuzz 210 mutacoes sem crash", crashes == 0,
          f"crashes={crashes}")

    print()
    if failures:
        print("FALHAS:", ", ".join(failures))
        return 1
    print("TODOS OS TESTES PASSARAM")
    return 0


if __name__ == "__main__":
    sys.exit(main())
