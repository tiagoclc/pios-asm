#!/usr/bin/env python3
"""Prova do descodificador AAC-LC (aac.S) contra o ffmpeg.

Compila media.S (que inclui mp3.S) + aac.S + sound.S com
stubs minimos, executa md_aac_decode no Unicorn sobre AAC
gerados pelo ffmpeg (ADTS e M4A, mono/estereo/multicanal,
taxas 8k..96k, bitrates varios, VBR, PNS/TNS/MS/intensidade,
janelas curtas, PCE) e compara o PCM16 com a referencia do
ffmpeg. O descodificador AAC nao tem atraso proprio alem do
priming do codificador, por isso a comparacao e amostra a
amostra sem alinhamento (shift tem de ser 0); amostras
saturadas dos dois lados contam como certas.

Tolerancia: RMS <= 0,5 LSB e diferenca maxima <= 4 LSB nas
amostras nao saturadas (o esperado e ~0,29 LSB de RMS, so o
arredondamento para s16 da referencia). No downmix 5.1 a
referencia e calculada a partir do PCM de 6 canais do
ffmpeg com os mesmos pesos documentados em aac.S.

Tambem prova os erros claros: perfil nao LC no ADTS
(erro 2) e AOT SBR no esds do M4A (erro 3, HE-AAC).

Uso: python3 tools/test_aac.py
Requer: clang, ld.lld, unicorn, ffmpeg.
Desenvolvido por tiagoclc
"""
import math
import os
import struct
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_media import STUBS, LINKER, VM, ROOT  # noqa: E402

TOM = "aevalsrc='0.6*sin(2*PI*440*t)|0.6*sin(2*PI*660*t)':s=44100:d=2:c=stereo"
TOM_MONO = "aevalsrc='0.6*sin(2*PI*440*t)+0.3*sin(2*PI*1230*t)':s=44100:d=2"
RUIDO = ("aevalsrc='0.5*(random(0)*2-1)|0.5*(random(1)*2-1)'"
         ":s=44100:d=2:c=stereo")
TRANS = ("aevalsrc='0.7*(random(0)*2-1)*exp(-mod(t,0.25)*30)|"
         "0.7*(random(1)*2-1)*exp(-mod(t+0.13,0.25)*30)'"
         ":s=44100:d=2:c=stereo")
MULTI = ("aevalsrc='0.3*sin(2*PI*220*t)+0.2*sin(2*PI*1750*t)+"
         "0.15*sin(2*PI*6300*t)|0.3*sin(2*PI*330*t)+"
         "0.2*sin(2*PI*2400*t)+0.15*sin(2*PI*8100*t)'"
         ":s=44100:d=2:c=stereo")

# nome, fonte lavfi, args ffmpeg, extensao
CASES = [
    ("estereo128", TOM, ["-ac", "2", "-b:a", "128k"], "aac"),
    ("mono64", TOM_MONO, ["-ac", "1", "-b:a", "64k"], "aac"),
    ("estereo320", TOM, ["-ac", "2", "-b:a", "320k"], "aac"),
    ("baixo32k", TOM, ["-ac", "2", "-b:a", "32k"], "aac"),
    ("vbr", TOM, ["-ac", "2", "-q:a", "2"], "aac"),
    ("m4a128", TOM, ["-ac", "2", "-b:a", "128k"], "m4a"),
    ("m4a-mono", TOM_MONO, ["-ac", "1", "-b:a", "64k"], "m4a"),
    ("ruido64k", RUIDO, ["-ac", "2", "-b:a", "64k"], "aac"),
    ("transientes", TRANS, ["-ac", "2", "-b:a", "128k"], "aac"),
    ("multitom", MULTI, ["-ac", "2", "-b:a", "128k"], "aac"),
    ("pns-mono12k",
     "aevalsrc='0.5*(random(0)*2-1)':s=22050:d=2:c=mono",
     ["-ac", "1", "-b:a", "12k"], "aac"),
    ("pce", TOM, ["-ac", "2", "-b:a", "96k", "-aac_pce", "1"], "aac"),
    ("taxa8000", TOM_MONO, ["-ac", "1", "-ar", "8000", "-b:a", "16k"], "aac"),
    ("taxa11025", TOM, ["-ac", "2", "-ar", "11025", "-b:a", "32k"], "aac"),
    ("taxa16000", TOM, ["-ac", "2", "-ar", "16000", "-b:a", "48k"], "aac"),
    ("taxa22050", TOM, ["-ac", "2", "-ar", "22050", "-b:a", "64k"], "aac"),
    ("taxa32000", TOM, ["-ac", "2", "-ar", "32000", "-b:a", "96k"], "aac"),
    ("taxa48000", TOM, ["-ac", "2", "-ar", "48000", "-b:a", "128k"], "aac"),
    ("taxa96000", TOM, ["-ac", "2", "-ar", "96000", "-b:a", "192k"], "aac"),
    ("sem-ferramentas", TOM,
     ["-ac", "2", "-b:a", "128k", "-aac_pns", "0", "-aac_tns", "0",
      "-aac_is", "0", "-aac_ms", "0"], "aac"),
]


def build(tmp):
    """media.S (inclui mp3.S e aac.S) + sound.S + stubs."""
    with open(os.path.join(tmp, "wrap.S"), "w") as f:
        f.write(".equ BTN_PRIMARY, 0\n.equ BTN_SECONDARY, 1\n"
                ".equ BTN_AUTO, 4\n")
        f.write('.include "media.S"\n')
    with open(os.path.join(tmp, "stubs.S"), "w") as f:
        f.write(STUBS)
    with open(os.path.join(tmp, "sound_wrap.S"), "w") as f:
        f.write(".equ PERIPHERAL_BASE, 0x3F000000\n"
                '.include "sound.S"\n')
    with open(os.path.join(tmp, "link.ld"), "w") as f:
        f.write(LINKER)
    objs = []
    for src in [os.path.join(tmp, "wrap.S"),
                os.path.join(tmp, "sound_wrap.S"),
                os.path.join(tmp, "stubs.S")]:
        obj = os.path.join(tmp, os.path.basename(src) + ".o")
        subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                        src, "-o", obj], cwd=ROOT, check=True)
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


def compare(got, ref):
    """RMS/max em LSB sem alinhamento; saturado dos dois
    lados conta como certo. Devolve (rms, maxdiff, n)."""
    n = min(len(got), len(ref))
    errs = []
    for i in range(n):
        if abs(ref[i]) >= 32760 and abs(got[i]) >= 32760:
            continue
        errs.append(ref[i] - got[i])
    if not errs:
        return 999.0, 999, 0
    rms = math.sqrt(sum(e * e for e in errs) / len(errs))
    return rms, max(abs(e) for e in errs), n


def decode(vm, syms, path):
    vm.load_file(path)
    rc = vm.call("md_aac_decode", count=2_000_000_000)
    frames = vm.u32("md_aud_frames")
    ch = vm.u32("md_aud_ch")
    rate = vm.u32("md_aud_rate")
    fmt = vm.u32("md_aud_fmt")
    err = vm.u32("md_aac_error")
    br = vm.u32("md_aac_bitrate")
    got = []
    if rc == 0 and frames:
        raw = vm.uc.mem_read(syms["md_pcm_buf"], frames * ch * 2)
        got = struct.unpack(f"<{len(raw)//2}h", raw)
    return rc, frames, ch, rate, fmt, err, br, got


def main():
    tmp = tempfile.mkdtemp(prefix="pios-aac-test-")
    data, syms = build(tmp)
    print(f"binario de teste: {len(data)} bytes")
    failures = []

    for name, src, args, ext in CASES:
        path = os.path.join(tmp, name + "." + ext)
        subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "lavfi",
                        "-i", src, "-codec:a", "aac"] + args + [path],
                       check=True)
        ref_raw = subprocess.run(
            ["ffmpeg", "-v", "error", "-i", path, "-f", "s16le", "-"],
            capture_output=True, check=True).stdout
        ref = struct.unpack(f"<{len(ref_raw)//2}h", ref_raw)
        vm = VM(data, syms)
        rc, frames, ch, rate, fmt, err, br, got = decode(vm, syms, path)
        if rc != 0 or frames == 0:
            print(f"FALHA {name}  rc={rc} frames={frames} erro={err}")
            failures.append(name)
            continue
        rms, maxdiff, n = compare(got, ref)
        ok = fmt == 4 and rms <= 0.5 and maxdiff <= 4
        print(f"{'OK  ' if ok else 'FALHA'} {name}  {rate}Hz ch={ch} "
              f"frames={frames} br={br}kbps rms={rms:.3f} LSB "
              f"max={maxdiff} n={n}")
        if not ok:
            failures.append(name)

    # --- downmix 5.1: referencia calculada com os pesos de aac.S
    name = "downmix51"
    src = ("aevalsrc='0.3*sin(2*PI*440*t)|0.3*sin(2*PI*550*t)|"
           "0.3*sin(2*PI*660*t)|0.2*sin(2*PI*55*t)|"
           "0.3*sin(2*PI*770*t)|0.3*sin(2*PI*880*t)'"
           ":s=48000:d=1:c=5.1")
    path = os.path.join(tmp, name + ".aac")
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "lavfi",
                    "-i", src, "-codec:a", "aac", "-ac", "6",
                    "-b:a", "192k", path], check=True)
    # referencia em float32 para nao somar o arredondamento
    # s16 de cada canal ao erro do downmix
    ref_raw = subprocess.run(
        ["ffmpeg", "-v", "error", "-i", path, "-f", "f32le",
         "-ac", "6", "-"], capture_output=True, check=True).stdout
    ref6 = struct.unpack(f"<{len(ref_raw)//4}f", ref_raw)
    # ordem ffmpeg: FL FR C LFE BL BR; pesos aac.S
    w = 0.70710678
    ref = []
    for i in range(0, len(ref6) - 5, 6):
        fl, fr, c, lfe, bl, br_ = ref6[i:i + 6]
        ref.append(round(32768 * (fl + w * c + w * bl + 0.5 * lfe)))
        ref.append(round(32768 * (fr + w * c + w * br_ + 0.5 * lfe)))
    ref = [max(-32768, min(32767, v)) for v in ref]
    vm = VM(data, syms)
    rc, frames, ch, rate, fmt, err, br, got = decode(vm, syms, path)
    if rc != 0:
        print(f"FALHA {name}  rc={rc} erro={err}")
        failures.append(name)
    else:
        rms, maxdiff, n = compare(got, ref)
        ok = ch == 2 and rms <= 0.5 and maxdiff <= 4
        print(f"{'OK  ' if ok else 'FALHA'} {name}  {rate}Hz ch={ch} "
              f"frames={frames} rms={rms:.3f} LSB max={maxdiff}")
        if not ok:
            failures.append(name)

    # --- erros claros
    # perfil Main (0) no cabecalho ADTS -> erro 2
    path = os.path.join(tmp, "perfil-main.aac")
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "lavfi",
                    "-i", TOM, "-codec:a", "aac", "-ac", "2",
                    "-b:a", "96k", path], check=True)
    raw = bytearray(open(path, "rb").read())
    raw[2] &= 0x3F                 # profile = 0 (Main)
    open(path, "wb").write(raw)
    vm = VM(data, syms)
    rc, frames, ch, rate, fmt, err, br, got = decode(vm, syms, path)
    ok = rc != 0 and err == 2
    print(f"{'OK  ' if ok else 'FALHA'} perfil-main recusado  "
          f"rc={rc} erro={err} (esperado 2)")
    if not ok:
        failures.append("perfil-main")

    # AOT=5 (SBR/HE-AAC) no AudioSpecificConfig do esds -> erro 3
    path = os.path.join(tmp, "he-aac.m4a")
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "lavfi",
                    "-i", TOM, "-codec:a", "aac", "-ac", "2",
                    "-b:a", "96k", path], check=True)
    raw = bytearray(open(path, "rb").read())
    pos = raw.find(b"esds")
    assert pos > 0
    # ASC do ffmpeg estereo 44100 LC: 0x12 0x10; AOT 2 -> 5
    asc = raw.find(b"\x12\x10", pos)
    assert asc > 0
    raw[asc] = 0x2A                # 00101 0100... AOT=5, sf=4
    open(path, "wb").write(raw)
    vm = VM(data, syms)
    rc, frames, ch, rate, fmt, err, br, got = decode(vm, syms, path)
    ok = rc != 0 and err == 3
    print(f"{'OK  ' if ok else 'FALHA'} he-aac recusado  "
          f"rc={rc} erro={err} (esperado 3)")
    if not ok:
        failures.append("he-aac")

    # --- interface por frame (seek): reset + raw block
    name = "por-frame"
    path = os.path.join(tmp, "estereo128.aac")
    raw = open(path, "rb").read()
    # primeiro frame ADTS
    flen = ((raw[3] & 3) << 11) | (raw[4] << 3) | (raw[5] >> 5)
    sf_index = (raw[2] >> 2) & 15
    chan = ((raw[2] & 1) << 2) | (raw[3] >> 6)
    vm = VM(data, syms)
    rc = vm.call("md_aac_reset", sf_index, chan)
    # payload do frame em md_file_buf
    vm.uc.mem_write(syms["md_file_buf"], raw[7:flen])
    n = vm.call("md_aac_decode_raw", syms["md_file_buf"], flen - 7)
    fch = vm.u32("md_aac_frame_ch")
    ok = rc == 0 and n == 1024 and fch == 2
    print(f"{'OK  ' if ok else 'FALHA'} {name}  reset rc={rc} "
          f"frames={n} ch={fch}")
    if not ok:
        failures.append(name)

    if failures:
        print("FALHOU:", ", ".join(failures))
        return 1
    print("AAC: todos os casos dentro da tolerancia.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
