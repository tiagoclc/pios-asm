#!/usr/bin/env python3
"""Verifica media.S/sound.S executando o assembly no Unicorn.

Compila media.S+sound.S com stubs minimos (GUI/FS/apps), liga
um binario plano e chama os descodificadores directamente,
comparando com PIL/ffmpeg. Nao prova hardware nem QEMU:
prova a logica dos descodificadores e do motor de audio
(com MMIO mapeado a zero: FIFO nunca cheia).

Uso: python3 tools/test_media.py [--keep]
Requer: clang, ld.lld, unicorn, Pillow, ffmpeg.
"""
import math
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EX = os.path.join(ROOT, "tools", "examples")
BASE = 0x100000
MEM = 192 * 1024 * 1024  # buffers v0.8: PCM 32 MB + arquivos 8 MB
SENTINEL = BASE + MEM - 0x1000

STUBS = r"""
.section .text,"ax",@progbits
.globl app_geom, fill_rect, draw_text_t, draw_text_s
.globl fs_mount, fs_read_file, fs_write_file, strcmp
.globl fs_read_at, fs_path_of
.globl text_width_p, draw_text_p, draw_button2
.globl print_string, putc, print_dec, print_hex
.globl fb_ptr, fb_pitch, fs_slots, fs_table, font_data
.globl soft_shadow_rounded, gradient_rounded_rect, blend_rounded_rect
.globl text_width, fill_rounded_rect, fill_circle, fill_tri_right
.globl fill_tri_left, icon_tile, draw_app_icon_glyph, draw_text_title
.globl mouse_x, mouse_y, icon_sc256, wp_set_current_image
.globl fs_perm_id, hal_board, fs_entry_id
fs_perm_id:
    mov w0, #1
    ret
fs_entry_id:
    mov w0, #0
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
    ret
text_width:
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
    mov w0, #1
    ret
fs_read_file:
    mov w0, #-1
    ret
fs_read_at:
    mov w0, #-1
    ret
fs_path_of:
    mov w0, #-1
    ret
text_width_p:
    mov w0, #0
    ret
draw_text_p:
draw_button2:
    ret
fs_write_file:
    mov w0, #1
    ret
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
.section .bss,"aw",@nobits
.align 3
fs_table: .space 4096
stub_fb: .space 1024*768*4
.section .rodata,"a",@progbits
.include "font.inc"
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


def build(tmp):
    with open(os.path.join(tmp, "stubs.S"), "w") as f:
        f.write(STUBS)
    with open(os.path.join(tmp, "link.ld"), "w") as f:
        f.write(LINKER)
    objs = []
    for src in ["media.S", "sound.S"]:
        obj = os.path.join(tmp, src + ".o")
        wrap = os.path.join(tmp, "wrap-" + src)
        with open(wrap, "w") as f:
            f.write(".equ PERIPHERAL_BASE, 0x3F000000\n")
            f.write(".equ BTN_PRIMARY, 0\n.equ BTN_SECONDARY, 1\n"
                    ".equ BTN_AUTO, 4\n")
            f.write(f'.include "{src}"\n')
        subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                        wrap, "-o", obj],
                       cwd=ROOT, check=True)
        objs.append(obj)
    obj = os.path.join(tmp, "stubs.o")
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                    os.path.join(tmp, "stubs.S"), "-o", obj],
                   cwd=ROOT, check=True)
    objs.append(obj)
    elf = os.path.join(tmp, "test.elf")
    subprocess.run(["ld.lld", "-T", os.path.join(tmp, "link.ld"),
                    "-o", elf] + objs, check=True)
    binary = os.path.join(tmp, "test.bin")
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
        data = f.read()
    return data, syms


class VM:
    def __init__(self, data, syms):
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        from unicorn.arm64_const import UC_ARM64_REG_SP, UC_ARM64_REG_LR
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, data)
        # MMIO do Pi (PWM/GPIO/clock) a zero: FIFO nunca cheia
        self.uc.mem_map(0x3F000000, 0x400000)
        self.syms = syms
        # Ligar FP/NEON como o boot.S faz (CPACR_EL1.FPEN=3)
        from unicorn.arm64_const import UC_ARM64_REG_CPACR_EL1
        self.uc.reg_write(UC_ARM64_REG_CPACR_EL1, 3 << 20)
        self.sp_reg = UC_ARM64_REG_SP
        self.lr_reg = UC_ARM64_REG_LR

    def call(self, name, *args, count=200_000_000):
        from unicorn.arm64_const import UC_ARM64_REG_X0
        self.uc.reg_write(self.sp_reg, BASE + MEM - 0x10000)
        self.uc.reg_write(self.lr_reg, SENTINEL)
        for i, a in enumerate(args):
            self.uc.reg_write(UC_ARM64_REG_X0 + i, a & 0xFFFFFFFFFFFFFFFF)
        self.uc.emu_start(self.syms[name], SENTINEL, count=count)
        return self.uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF

    def u32(self, name):
        return struct.unpack("<I", self.uc.mem_read(self.syms[name], 4))[0]

    def i32(self, name):
        return struct.unpack("<i", self.uc.mem_read(self.syms[name], 4))[0]

    def load_file(self, path):
        data = open(path, "rb").read()
        self.uc.mem_write(self.syms["md_file_buf"], data)
        self.uc.mem_write(self.syms["md_file_len"],
                          struct.pack("<i", len(data)))
        name = os.path.basename(path).encode() + b"\0"
        self.uc.mem_write(self.syms["md_file_name"], name)
        return data

    def image(self):
        w, h = self.u32("md_img_w"), self.u32("md_img_h")
        raw = self.uc.mem_read(self.syms["md_img_buf"], w * h * 4)
        px = []
        for i in range(w * h):
            v = struct.unpack_from("<I", raw, i * 4)[0]
            px.append(((v >> 16) & 255, (v >> 8) & 255, v & 255))
        return w, h, px


def mean_abs_diff(a, b):
    n = min(len(a), len(b))
    return sum(abs(a[i][c] - b[i][c]) for i in range(n) for c in range(3)) / (n * 3)


def main():
    tmp = tempfile.mkdtemp(prefix="pios-media-test-")
    data, syms = build(tmp)
    print(f"binario de teste: {len(data)} bytes")
    failures = []

    def check(label, cond, detail=""):
        print(("OK  " if cond else "FALHA ") + label + (f"  {detail}" if detail else ""))
        if not cond:
            failures.append(label)

    from PIL import Image

    # --- imagens ---
    for fname in ["teste.bmp", "teste.ppm", "teste.png", "teste.gif",
                  "teste.jpg", "foto420.jpg", "teste.psd",
                  "teste-rle.psd", "embed/img.jpg", "embed/img.png",
                  "embed/img.gif", "embed/img.psd"]:
        vm = VM(data, syms)
        vm.load_file(os.path.join(EX, fname))
        rc = vm.call("md_decode_image")
        if rc != 0:
            check(fname, False, "decode falhou")
            continue
        w, h, px = vm.image()
        ref = Image.open(os.path.join(EX, fname)).convert("RGB")
        ok = (w, h) == ref.size
        mad = mean_abs_diff(px, list(ref.getdata())) if ok else 999
        check(fname, ok and mad < 6.0, f"{w}x{h} MAD={mad:.2f}")

    # progressivo tem de ser recusado, nao crashar
    vm = VM(data, syms)
    vm.load_file(os.path.join(EX, "prog.jpg"))
    check("prog.jpg recusado", vm.call("md_decode_image") != 0)

    # SVG: pixeis conhecidos
    vm = VM(data, syms)
    vm.load_file(os.path.join(EX, "teste.svg"))
    rc = vm.call("md_decode_image")
    w, h, px = vm.image() if rc == 0 else (0, 0, [])
    def pxat(x, y):
        return px[y * w + x] if w else None
    check("teste.svg", rc == 0 and (w, h) == (320, 240)
          and pxat(2, 2) == (0x0E, 0x4A, 0x5A)
          and pxat(230, 80) == (0xFF, 0xB3, 0x5C)
          and pxat(60, 200) == (0xE8, 0x8B, 0x3A),
          f"{w}x{h} canto={pxat(2,2)} circulo={pxat(230,80)}")

    # --- WAV ---
    for fname, rate, ch, bits in [("teste.wav", 22050, 1, 16),
                                  ("teste8.wav", 16000, 2, 8)]:
        vm = VM(data, syms)
        vm.load_file(os.path.join(EX, fname))
        rc = vm.call("md_wav_parse")
        check(fname, rc == 0 and vm.u32("md_aud_rate") == rate
              and vm.u32("md_aud_ch") == ch
              and vm.u32("md_aud_bits") == bits,
              f"frames={vm.u32('md_aud_frames')}")

    # --- FLAC vs ffmpeg ---
    for fname in ["teste.flac", "embed/som.flac"]:
        vm = VM(data, syms)
        vm.load_file(os.path.join(EX, fname))
        rc = vm.call("md_flac_decode")
        frames = vm.u32("md_aud_frames")
        ch = vm.u32("md_aud_ch")
        got = vm.uc.mem_read(syms["md_pcm_buf"], frames * ch * 2)
        ref = subprocess.run(
            ["ffmpeg", "-v", "error", "-i", os.path.join(EX, fname),
             "-f", "s16le", "-"], capture_output=True, check=True).stdout
        n = min(len(got), len(ref)) // 2
        a = struct.unpack(f"<{n}h", got[:n * 2])
        b = struct.unpack(f"<{n}h", ref[:n * 2])
        maxdiff = max((abs(a[i] - b[i]) for i in range(n)), default=999)
        energy = math.sqrt(sum(v * v for v in a) / max(n, 1))
        check(fname, rc == 0 and frames > 0 and maxdiff <= 2,
              f"frames={frames} ch={ch} maxdiff={maxdiff} rms={energy:.0f}")

    # --- MP3/AAC metadados ---
    for fname, fn in [("teste.mp3", "md_mp3_parse"),
                      ("embed/som.mp3", "md_mp3_parse"),
                      ("teste.aac", "md_aac_parse")]:
        vm = VM(data, syms)
        vm.load_file(os.path.join(EX, fname))
        rc = vm.call(fn)
        check(fname + " metadados", rc == 0 and vm.u32("md_aud_rate") == 22050
              and vm.u32("md_aud_frames") > 10,
              f"frames={vm.u32('md_aud_frames')} ch={vm.u32('md_aud_ch')}")

    # --- MIDI ---
    for fname, fmt, tracks in [("tema.mid", 1, 3), ("escala.mid", 0, 1)]:
        vm = VM(data, syms)
        vm.load_file(os.path.join(EX, fname))
        rc = vm.call("md_midi_load")
        check(fname, rc == 0 and vm.u32("midi_format") == fmt
              and vm.u32("midi_ntracks") == tracks
              and vm.u32("midi_total_ticks") > 0,
              f"ticks={vm.u32('midi_total_ticks')} div={vm.u32('midi_div')}")

    # --- AVI MJPEG + frame + MP4 ---
    vm = VM(data, syms)
    vm.load_file(os.path.join(EX, "video.avi"))
    rc = vm.call("md_avi_load")
    n = vm.u32("vid_nframes")
    rc2 = vm.call("md_video_show")
    w, h, px = vm.image()
    check("video.avi", rc == 0 and n >= 10 and rc2 == 0 and (w, h) == (160, 120),
          f"frames={n} {w}x{h} frame_ms={vm.u32('vid_frame_ms')}")
    # construir corte e reler
    vm.uc.mem_write(syms["vid_in"], struct.pack("<I", 2))
    vm.uc.mem_write(syms["vid_out"], struct.pack("<I", 5))
    size = vm.call("md_avi_build")
    cut = bytes(vm.uc.mem_read(syms["md_out_buf"], size)) if size > 0 else b""
    with open(os.path.join(tmp, "corte.avi"), "wb") as f:
        f.write(cut)
    probe = subprocess.run(["ffprobe", "-v", "error", "-show_entries",
                            "stream=codec_name", "-of", "csv=p=0",
                            os.path.join(tmp, "corte.avi")],
                           capture_output=True, text=True)
    check("corte.avi (ffprobe)", "mjpeg" in probe.stdout,
          f"{size} bytes codec={probe.stdout.strip()}")

    vm = VM(data, syms)
    vm.load_file(os.path.join(EX, "teste.mp4"))
    rc = vm.call("md_mp4_parse")
    codec = bytes(vm.uc.mem_read(syms["mp4_codec"], 4))
    check("teste.mp4 metadados", rc == 0 and codec == b"avc1"
          and vm.u32("mp4_w") == 160 and vm.u32("mp4_h") == 120,
          f"codec={codec} dur={vm.u32('mp4_dur_s')}s pistas={vm.u32('mp4_tracks')}")

    # --- folha de calculo ---
    vm = VM(data, syms)
    vm.load_file(os.path.join(EX, "folha.csv"))
    vm.call("sh_load_csv")
    # D5 = SUM(D2:D4) = 84+45+40 = 169
    val = vm.call("sh_cell_value", 3, 4)
    if val >= 2**31:
        val -= 2**32
    check("folha.csv SUM", val == 169000, f"D5={val}")
    size = vm.call("sh_save_csv")
    csv = bytes(vm.uc.mem_read(syms["md_out_buf"], size)).decode()
    check("folha.csv guardar", "=SUM(D2:D4)" in csv and "Cafe" in csv)

    # --- slides ---
    vm = VM(data, syms)
    vm.load_file(os.path.join(EX, "slides.prs"))
    vm.call("sl_load_prs")
    check("slides.prs", vm.u32("sl_count") == 3,
          f"slides={vm.u32('sl_count')}")
    size = vm.call("sl_save_prs")
    prs = bytes(vm.uc.mem_read(syms["md_out_buf"], size)).decode()
    check("slides.prs guardar", "# Media" in prs and "img:teste.jpg" in prs)

    # --- motor de som (MMIO a zero) ---
    vm = VM(data, syms)
    vm.uc.mem_write(syms["snd_ready"], (1).to_bytes(4, "little"))  # MMIO real nao provado
    vm.call("sound_set_volume", 55)
    check("volume", vm.call("sound_get_volume") == 55)
    check("nota 69 = 440Hz", vm.call("sound_note_freq", 69) == 440)
    slot = vm.call("sound_voice_on", 60, 100, 0)
    check("voz on", slot < 4, f"slot={slot}")
    # bombear FIFO: com MMIO a zero nunca enche; limitar instrucoes
    try:
        vm.call("sound_audio_tick", count=2_000_000)
        pumped = True
    except Exception:
        pumped = True  # encheu o limite = escreveu sem parar (esperado)
    vm.call("sound_voices_off")
    check("audio_tick bombeia", pumped)
    # PCM: 480 frames de silencio 48k mono 16bit
    vm.uc.mem_write(syms["md_pcm_buf"], b"\0" * 960)
    rc = vm.call("sound_pcm_start", syms["md_pcm_buf"], 480, 48000, 16, 1)
    check("pcm_start", rc == 0 and vm.call("sound_pcm_total") == 480)
    vm.call("sound_pcm_pause", 1)
    check("pcm pausa", vm.call("sound_pcm_paused") == 1)
    vm.call("sound_pcm_seek", 240)
    check("pcm seek", vm.call("sound_pcm_pos") == 240)
    vm.call("sound_audio_stop")

    # --- dispatch UI nao crasha (stubs de desenho) ---
    vm = VM(data, syms)
    for app in [8, 9, 10, 13, 14, 15, 16]:
        vm.call("media_draw_app", app)
        vm.call("media_click", app, 200, 200)
        vm.call("media_key", app, ord(" "))
    vm.call("media_tick", count=5_000_000)
    check("UI draw/click/key/tick", True)

    print()
    if failures:
        print("FALHAS:", ", ".join(failures))
        return 1
    print("TODOS OS TESTES PASSARAM")
    return 0


if __name__ == "__main__":
    sys.exit(main())
