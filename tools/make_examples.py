#!/usr/bin/env python3
"""Gera exemplos para as apps de media do PiOS-ASM (MIDI, imagens,
musica, video, editores, office) em tools/examples/ e versoes
pequenas embutidas no kernel em tools/examples/embed/ (media.S faz
.incbin delas, por isso tem de existir antes de compilar).

Uso:
    python3 tools/make_examples.py            # gera + valida
    python3 tools/make_examples.py --check    # so valida o que existe

Os ficheiros gerados sao para copiar para a particao PiOSFS, ex.:
    cp tools/examples/*.* files-exemplo/   (e recriar a imagem)
    python3 tools/mkfs.py files-exemplo piosfs.img --size-mb 8

Requer: Pillow (imagens) e ffmpeg (flac/mp3/aac/mjpeg/mp4).
Sem ffmpeg, os formatos que dependem dele sao saltados com aviso
(nunca fingidos). Validacao: PIL abre as imagens, wave abre o WAV,
ffprobe confirma codecs, parser proprio confirma o MIDI/PSD/SVG.
"""
import json
import math
import os
import struct
import subprocess
import sys
import wave
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "examples")
EMBED = os.path.join(OUT, "embed")

# ---------------------------------------------------------------- MIDI
def vlq(n):
    b = [n & 0x7F]
    n >>= 7
    while n:
        b.append(0x80 | (n & 0x7F))
        n >>= 7
    return bytes(reversed(b))

def midi_track(events):
    """events: lista de (delta_ticks, bytes_do_evento)"""
    data = b"".join(vlq(d) + e for d, e in events)
    data += vlq(0) + b"\xff\x2f\x00"          # end of track
    return b"MTrk" + struct.pack(">I", len(data)) + data

def note_events(notes, channel=0, velocity=96):
    """notes: lista de (nota_midi_ou_0_para_pausa, duracao_ticks)"""
    ev = []
    for note, dur in notes:
        if note:
            ev.append((0, bytes([0x90 | channel, note, velocity])))
            ev.append((dur, bytes([0x80 | channel, note, 0])))
        else:
            ev.append((dur, bytes([0x90 | channel, 0, 0])))  # pausa via nota 0 vel 0
            ev[-1] = (dur, b"") if False else ev[-1]
    # remover eventos vazios mantendo o delta acumulado
    out, acc = [], 0
    for d, e in ev:
        acc += d
        if e:
            out.append((acc, e))
            acc = 0
    if acc:
        out.append((acc, bytes([0xB0 | channel, 123, 0])))  # all notes off
    return out

def make_midi():
    # "Ode a Alegria" (Beethoven, dominio publico), formato 1:
    # pista 0 = tempo, pista 1 = melodia, pista 2 = baixo simples.
    # Divisao 480 ticks/semibreve... 480 por seminima.
    E, F, G, D, C = 64, 65, 67, 62, 60
    q, h = 480, 960
    mel = [(E,q),(E,q),(F,q),(G,q),(G,q),(F,q),(E,q),(D,q),
           (C,q),(C,q),(D,q),(E,q),(E,q+q//2),(D,q//2),(D,h),
           (E,q),(E,q),(F,q),(G,q),(G,q),(F,q),(E,q),(D,q),
           (C,q),(C,q),(D,q),(E,q),(D,q+q//2),(C,q//2),(C,h)]
    bass = [(48,h),(55,h),(48,h),(50,h),(48,h),(55,h),(50,h),(43,h),
            (48,h),(55,h),(48,h),(50,h),(43,h),(48,h)]
    tempo = 500000  # microssegundos por seminima = 120 bpm
    t0 = midi_track([(0, b"\xff\x51\x03" + tempo.to_bytes(3, "big")),
                     (0, b"\xff\x03\x04Tema")])
    t1 = midi_track(note_events(mel, channel=0, velocity=100))
    t2 = midi_track(note_events(bass, channel=1, velocity=70))
    hdr = b"MThd" + struct.pack(">IHHH", 6, 1, 3, 480)
    with open(os.path.join(OUT, "tema.mid"), "wb") as f:
        f.write(hdr + t0 + t1 + t2)
    with open(os.path.join(EMBED, "tema.mid"), "wb") as f:
        f.write(hdr + t0 + t1 + t2)
    # Escala de Do maior, formato 0 (uma pista, com running status
    # exercitado a mao: note-on seguidos sem byte de estado).
    ev = [(0, b"\xff\x51\x03" + (400000).to_bytes(3, "big"))]
    scale = [60, 62, 64, 65, 67, 69, 71, 72, 71, 69, 67, 65, 64, 62, 60]
    data = b""
    for d, e in ev:
        data += vlq(d) + e
    for i, n in enumerate(scale):
        if i == 0:
            data += vlq(0) + bytes([0x90, n, 90])
        else:
            data += vlq(0) + bytes([n, 90])          # running status
        data += vlq(240) + bytes([n, 0])  # note-off = note-on vel 0 (mantem running status)
    data += vlq(0) + b"\xff\x2f\x00"
    hdr0 = b"MThd" + struct.pack(">IHHH", 6, 0, 1, 480)
    with open(os.path.join(OUT, "escala.mid"), "wb") as f:
        f.write(hdr0 + b"MTrk" + struct.pack(">I", len(data)) + data)

# ---------------------------------------------------------------- audio
def synth_wav(path, rate=22050, seconds_notes=None, stereo=False, bits=16):
    if seconds_notes is None:
        # melodia curta: Do Mi Sol Do (seno com envelope)
        seconds_notes = [(523.25, 0.35), (659.25, 0.35), (783.99, 0.35),
                         (1046.5, 0.7), (783.99, 0.35), (1046.5, 0.9)]
    frames = []
    for freq, dur in seconds_notes:
        n = int(rate * dur)
        for i in range(n):
            env = min(1.0, i / (rate * 0.01), (n - i) / (rate * 0.05))
            v = 0.75 * env * (math.sin(2 * math.pi * freq * i / rate)
                              + 0.3 * math.sin(4 * math.pi * freq * i / rate))
            frames.append(max(-1.0, min(1.0, v)))
    with wave.open(path, "wb") as w:
        w.setnchannels(2 if stereo else 1)
        w.setsampwidth(bits // 8)
        w.setframerate(rate)
        if bits == 16:
            raw = b"".join(struct.pack("<h", int(v * 32767)) *
                           (2 if stereo else 1) for v in frames)
        else:
            raw = bytes(int((v * 0.5 + 0.5) * 255) for v in frames)
            if stereo:
                raw = b"".join(bytes([b, b]) for b in raw)
        w.writeframes(raw)
    return len(frames)

def have_ffmpeg():
    return subprocess.run(["which", "ffmpeg"], capture_output=True).returncode == 0

def run_ffmpeg(args):
    r = subprocess.run(["ffmpeg", "-y", "-v", "error"] + args,
                       capture_output=True, text=True)
    if r.returncode != 0:
        print("  ffmpeg falhou:", r.stderr.strip()[:300])
        return False
    return True

def make_audio():
    synth_wav(os.path.join(OUT, "teste.wav"))
    synth_wav(os.path.join(OUT, "teste8.wav"), rate=16000, stereo=True, bits=8,
              seconds_notes=[(440.0, 0.5), (554.37, 0.5), (659.25, 0.8)])
    synth_wav(os.path.join(EMBED, "som.wav"), rate=22050,
              seconds_notes=[(523.25, 0.3), (783.99, 0.3), (1046.5, 0.6)])
    if not have_ffmpeg():
        print("  AVISO: sem ffmpeg; flac/mp3/aac nao gerados")
        return
    src = os.path.join(OUT, "teste.wav")
    run_ffmpeg(["-i", src, "-ar", "44100", "-ac", "2",
                os.path.join(OUT, "teste.flac")])
    run_ffmpeg(["-i", os.path.join(EMBED, "som.wav"), "-ar", "22050", "-ac", "1",
                os.path.join(EMBED, "som.flac")])
    run_ffmpeg(["-i", src, "-codec:a", "libmp3lame", "-b:a", "128k",
                os.path.join(OUT, "teste.mp3")])
    run_ffmpeg(["-i", os.path.join(EMBED, "som.wav"), "-codec:a", "libmp3lame",
                "-b:a", "64k", os.path.join(EMBED, "som.mp3")])
    run_ffmpeg(["-i", src, "-codec:a", "aac", "-b:a", "96k", "-f", "adts",
                os.path.join(OUT, "teste.aac")])

# ---------------------------------------------------------------- imagens
def test_image(w, h):
    from PIL import Image, ImageDraw
    img = Image.new("RGB", (w, h))
    px = img.load()
    for y in range(h):
        for x in range(w):
            px[x, y] = (int(255 * x / max(1, w - 1)),
                        int(255 * y / max(1, h - 1)),
                        128 + int(100 * math.sin(x / 9.0)))
    d = ImageDraw.Draw(img)
    d.ellipse([w * 0.55, h * 0.15, w * 0.9, h * 0.6], fill=(255, 180, 40),
              outline=(20, 40, 60), width=3)
    d.rectangle([w * 0.08, h * 0.55, w * 0.45, h * 0.88], fill=(14, 74, 90),
                outline=(255, 255, 255), width=2)
    d.line([0, h - 1, w - 1, 0], fill=(255, 255, 255), width=2)
    d.text((10, 8), "PiOS-ASM", fill=(255, 255, 255))
    return img

def write_psd(path, img):
    """PSD minimo: RGB 8-bit, imagem composta achatada, sem compressao
    (planar: todos os R, depois G, depois B)."""
    w, h = img.size
    r, g, b = img.split()
    with open(path, "wb") as f:
        f.write(b"8BPS" + struct.pack(">H", 1) + b"\x00" * 6)
        f.write(struct.pack(">HIIHH", 3, h, w, 8, 3))  # canais, alt, larg, bits, RGB
        f.write(struct.pack(">I", 0))   # color mode data
        f.write(struct.pack(">I", 0))   # image resources
        f.write(struct.pack(">I", 0))   # layer and mask info
        f.write(struct.pack(">H", 0))   # compressao: 0 = raw
        f.write(r.tobytes() + g.tobytes() + b.tobytes())

def write_psd_rle(path, img):
    """PSD com RLE (PackBits por linha, contagens u16 BE por linha/canal)."""
    w, h = img.size
    chans = [c.tobytes() for c in img.split()]
    def packbits(row):
        out = bytearray()
        i = 0
        while i < len(row):
            run = 1
            while i + run < len(row) and row[i + run] == row[i] and run < 128:
                run += 1
            if run >= 3:
                out.append(257 - run)
                out.append(row[i])
                i += run
            else:
                start = i
                i += run
                while i < len(row) and i - start < 128:
                    r2 = 1
                    while i + r2 < len(row) and row[i + r2] == row[i] and r2 < 3:
                        r2 += 1
                    if r2 >= 3:
                        break
                    i += 1
                out.append(i - start - 1)
                out += row[start:i]
        return bytes(out)
    rows = []
    for c in chans:
        for y in range(h):
            rows.append(packbits(c[y * w:(y + 1) * w]))
    with open(path, "wb") as f:
        f.write(b"8BPS" + struct.pack(">H", 1) + b"\x00" * 6)
        f.write(struct.pack(">HIIHH", 3, h, w, 8, 3))
        f.write(struct.pack(">I", 0))
        f.write(struct.pack(">I", 0))
        f.write(struct.pack(">I", 0))
        f.write(struct.pack(">H", 1))   # RLE
        for row in rows:
            f.write(struct.pack(">H", len(row)))
        for row in rows:
            f.write(row)

SVG = """<svg xmlns="http://www.w3.org/2000/svg" width="320" height="240" viewBox="0 0 320 240">
  <rect x="0" y="0" width="320" height="240" fill="#0e4a5a"/>
  <rect x="30" y="140" width="120" height="70" fill="#e88b3a"/>
  <circle cx="230" cy="80" r="48" fill="#ffb35c"/>
  <ellipse cx="90" cy="70" rx="55" ry="32" fill="#17708a"/>
  <line x1="10" y1="230" x2="310" y2="20" stroke="#ffffff" stroke-width="3"/>
  <text x="36" y="185" font-size="28" fill="#10262f">PiOS-ASM</text>
  <text x="36" y="40" font-size="16" fill="#ffffff">SVG simples</text>
</svg>
"""

def make_images():
    img = test_image(320, 240)
    img.save(os.path.join(OUT, "teste.bmp"))
    img.save(os.path.join(OUT, "teste.ppm"))
    img.save(os.path.join(OUT, "teste.png"))
    img.convert("P", palette=1).save(os.path.join(OUT, "teste.gif"))
    img.save(os.path.join(OUT, "teste.jpg"), quality=88)
    # JPEG 4:2:0 e progressivo (progressivo NAO suportado pelo
    # descodificador baseline; fica para a app mostrar o erro certo)
    img.save(os.path.join(OUT, "foto420.jpg"), quality=85, subsampling=2)
    img.save(os.path.join(OUT, "prog.jpg"), quality=85, progressive=True)
    write_psd(os.path.join(OUT, "teste.psd"), img)
    write_psd_rle(os.path.join(OUT, "teste-rle.psd"), test_image(160, 120))
    with open(os.path.join(OUT, "teste.svg"), "w") as f:
        f.write(SVG)
    # embutidas pequenas (vao no kernel via .incbin)
    small = test_image(160, 120)
    small.save(os.path.join(EMBED, "img.png"))
    small.convert("P", palette=1).save(os.path.join(EMBED, "img.gif"))
    small.save(os.path.join(EMBED, "img.jpg"), quality=80)
    write_psd(os.path.join(EMBED, "img.psd"), test_image(64, 48))
    with open(os.path.join(EMBED, "img.svg"), "w") as f:
        f.write(SVG)

# ---------------------------------------------------------------- video
def make_video():
    from PIL import Image, ImageDraw
    if not have_ffmpeg():
        print("  AVISO: sem ffmpeg; video nao gerado")
        return
    def frames(d, w, h, n):
        os.makedirs(d, exist_ok=True)
        for i in range(n):
            img = Image.new("RGB", (w, h), (14, 74, 90))
            dr = ImageDraw.Draw(img)
            x = int((w - 40) * i / max(1, n - 1))
            dr.ellipse([x, h // 3, x + 36, h // 3 + 36], fill=(255, 179, 92))
            dr.rectangle([0, h - 18, w, h], fill=(5, 38, 51))
            dr.text((6, h - 15), f"PiOS {i+1}/{n}", fill=(255, 255, 255))
            img.save(os.path.join(d, f"f{i:03d}.png"))
    tmp = os.path.join(OUT, ".frames")
    frames(tmp, 160, 120, 30)
    run_ffmpeg(["-framerate", "10", "-i", os.path.join(tmp, "f%03d.png"),
                "-codec:v", "mjpeg", "-q:v", "6", "-pix_fmt", "yuvj420p",
                os.path.join(OUT, "video.avi")])
    run_ffmpeg(["-framerate", "10", "-i", os.path.join(tmp, "f%03d.png"),
                "-codec:v", "libx264", "-pix_fmt", "yuv420p", "-t", "3",
                os.path.join(OUT, "teste.mp4")])
    for fn in os.listdir(tmp):
        os.remove(os.path.join(tmp, fn))
    os.rmdir(tmp)
    tmp2 = os.path.join(OUT, ".frames2")
    frames(tmp2, 128, 96, 16)
    run_ffmpeg(["-framerate", "8", "-i", os.path.join(tmp2, "f%03d.png"),
                "-codec:v", "mjpeg", "-q:v", "8", "-pix_fmt", "yuvj420p",
                os.path.join(EMBED, "video.avi")])
    for fn in os.listdir(tmp2):
        os.remove(os.path.join(tmp2, fn))
    os.rmdir(tmp2)

# ---------------------------------------------------------------- office
def make_office():
    # folha/slides tambem embutidos (fallback sem SD)
    for dest in (OUT, EMBED):
        _make_office_in(dest)

def _make_office_in(dest):
    with open(os.path.join(dest, "folha.csv"), "w") as f:
        f.write("Produto,Preco,Qtd,Total\n")
        f.write("Cafe,0.70,120,=B2*C2\n")
        f.write("Snickers,1.00,45,=B3*C3\n")
        f.write("Agua,0.50,80,=B4*C4\n")
        f.write("TOTAL,,,=SUM(D2:D4)\n")
    with open(os.path.join(dest, "slides.prs"), "w") as f:
        f.write("# PiOS-ASM\n")
        f.write("Sistema operativo em assembly\n")
        f.write("Raspberry Pi 3, sem C\n")
        f.write("---\n")
        f.write("# Media\n")
        f.write("MIDI, imagens, musica e video\n")
        f.write("img:teste.jpg\n")
        f.write("---\n")
        f.write("# Office\n")
        f.write("Folha de calculo e apresentacoes\n")
        f.write("Guardado no PiOSFS\n")

# ---------------------------------------------------------------- validacao
def parse_midi(path):
    data = open(path, "rb").read()
    assert data[:4] == b"MThd", path
    fmt, ntrk, div = struct.unpack(">HHH", data[8:14])
    pos, notes = 14, 0
    for _ in range(ntrk):
        assert data[pos:pos + 4] == b"MTrk", path
        ln = struct.unpack(">I", data[pos + 4:pos + 8])[0]
        pos += 8
        end = pos + ln
        running = 0
        while pos < end:
            while data[pos] & 0x80:
                pos += 1
            pos += 1
            b = data[pos]
            if b & 0x80:
                running = b
                pos += 1
            if running == 0xFF:
                pos += 1
                ln2 = 0
                while True:
                    ln2 = (ln2 << 7) | (data[pos] & 0x7F)
                    if not data[pos] & 0x80:
                        break
                    pos += 1
                pos += 1 + ln2
            elif running in (0xF0, 0xF7):
                ln2 = 0
                while True:
                    ln2 = (ln2 << 7) | (data[pos] & 0x7F)
                    if not data[pos] & 0x80:
                        break
                    pos += 1
                pos += 1 + ln2
            else:
                hi = running & 0xF0
                if hi == 0x90 and data[pos + 1] > 0:
                    notes += 1
                pos += 1 if hi in (0xC0, 0xD0) else 2
        assert pos == end, (path, pos, end)
    return fmt, ntrk, div, notes

def ffprobe(path):
    r = subprocess.run(["ffprobe", "-v", "error", "-show_entries",
                        "stream=codec_name,width,height,sample_rate,channels",
                        "-of", "json", path], capture_output=True, text=True)
    if r.returncode != 0:
        return None
    return json.loads(r.stdout).get("streams", [])

def check():
    ok = True
    def rep(name, info):
        print(f"  {name:22s} {info}")
    for name in ("tema.mid", "escala.mid"):
        p = os.path.join(OUT, name)
        if os.path.exists(p):
            rep(name, "MIDI fmt=%d pistas=%d div=%d notas=%d" % parse_midi(p))
    for name in ("teste.wav", "teste8.wav"):
        p = os.path.join(OUT, name)
        if os.path.exists(p):
            with wave.open(p) as w:
                rep(name, f"WAV {w.getframerate()}Hz {w.getnchannels()}ch "
                          f"{w.getsampwidth()*8}bit {w.getnframes()} frames")
    try:
        from PIL import Image
        for name in ("teste.bmp", "teste.ppm", "teste.png", "teste.gif",
                     "teste.jpg", "foto420.jpg"):
            p = os.path.join(OUT, name)
            if os.path.exists(p):
                with Image.open(p) as im:
                    im.load()
                    rep(name, f"{im.format} {im.size[0]}x{im.size[1]} {im.mode}")
    except ImportError:
        print("  (sem Pillow: imagens nao validadas)")
    for name in ("teste.psd", "teste-rle.psd"):
        p = os.path.join(OUT, name)
        if os.path.exists(p):
            d = open(p, "rb").read()
            assert d[:4] == b"8BPS"
            ch, h, w, depth, mode = struct.unpack(">HIIHH", d[12:26])
            rep(name, f"PSD {w}x{h} {ch} canais {depth}bit modo={mode}")
    p = os.path.join(OUT, "teste.svg")
    if os.path.exists(p):
        root = ET.parse(p).getroot()
        rep("teste.svg", f"SVG {len(list(root))} elementos")
    if have_ffmpeg():
        for name in ("teste.flac", "teste.mp3", "teste.aac",
                     "video.avi", "teste.mp4"):
            p = os.path.join(OUT, name)
            if os.path.exists(p):
                st = ffprobe(p)
                if st:
                    s = st[0]
                    rep(name, f"{s.get('codec_name')} "
                              f"{s.get('width','')}x{s.get('height','')} "
                              f"{s.get('sample_rate','')}Hz ch={s.get('channels','')}")
                else:
                    print(f"  {name}: ffprobe falhou")
                    ok = False
    # embutidos: tem de existir todos (media.S faz .incbin)
    for name in ("tema.mid", "som.wav", "som.flac", "som.mp3",
                 "img.png", "img.gif", "img.jpg", "img.psd",
                 "img.svg", "video.avi", "folha.csv", "slides.prs"):
        p = os.path.join(EMBED, name)
        if not os.path.exists(p):
            print(f"  FALTA embed/{name} (media.S nao compila sem ele)")
            ok = False
        else:
            rep("embed/" + name, f"{os.path.getsize(p)} bytes")
    return ok

def main():
    os.makedirs(EMBED, exist_ok=True)
    if "--check" not in sys.argv:
        print("A gerar exemplos em", OUT)
        make_midi()
        make_audio()
        make_images()
        make_video()
        make_office()
    print("Validacao:")
    ok = check()
    print("OK" if ok else "COM PROBLEMAS")
    return 0 if ok else 1

if __name__ == "__main__":
    sys.exit(main())
