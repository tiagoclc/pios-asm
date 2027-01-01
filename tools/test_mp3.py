#!/usr/bin/env python3
"""Prova do descodificador MP3 (mp3.S) contra o ffmpeg.

Compila media.S+sound.S com stubs minimos, executa
md_mp3_decode no Unicorn sobre MP3 gerados pelo ffmpeg
(MPEG-1/2/2.5, mono/estereo, MS/intensidade, VBR, blocos
curtos, ID3, varias taxas/bitrates) e compara o PCM16 com a
referencia do ffmpeg, alinhando o atraso do codificador.
Tolerancia: RMS <= 1,0 LSB e diferenca maxima <= 6 LSB nas
amostras nao saturadas (o MP3 pode passar de 0 dBFS e a
referencia satura em +-32767; nos dois lados saturados a
amostra conta como certa).

Uso: python3 tools/test_mp3.py
Requer: clang, ld.lld, unicorn, ffmpeg.
"""
import math
import os
import struct
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_media import build, VM  # noqa: E402  (harness partilhado)

CASES = [
    # nome, fonte lavfi, args ffmpeg
    ("estereo128", "aevalsrc=0.6*sin(2*PI*440*t)+0.3*sin(2*PI*1230*t):s=44100:d=2",
     ["-ac", "2", "-b:a", "128k"]),
    ("mono64", "aevalsrc=0.6*sin(2*PI*440*t)+0.3*sin(2*PI*1230*t):s=44100:d=2",
     ["-ac", "1", "-b:a", "64k"]),
    ("estereo320", "aevalsrc=0.6*sin(2*PI*440*t)+0.3*sin(2*PI*1230*t):s=44100:d=2",
     ["-ac", "2", "-b:a", "320k"]),
    ("vbr", "aevalsrc=0.6*sin(2*PI*440*t)+0.3*sin(2*PI*1230*t):s=44100:d=2",
     ["-ac", "2", "-q:a", "2"]),
    ("mpeg2-22050", "aevalsrc=0.6*sin(2*PI*440*t)+0.3*sin(2*PI*1230*t):s=44100:d=2",
     ["-ac", "2", "-ar", "22050", "-b:a", "64k"]),
    ("mpeg25-11025", "aevalsrc=0.6*sin(2*PI*440*t)+0.3*sin(2*PI*1230*t):s=44100:d=2",
     ["-ac", "1", "-ar", "11025", "-b:a", "24k"]),
    ("baixo32k", "aevalsrc=0.6*sin(2*PI*440*t)+0.3*sin(2*PI*1230*t):s=44100:d=2",
     ["-ac", "2", "-b:a", "32k"]),
    ("intensidade64k", "aevalsrc=0.6*sin(2*PI*440*t)+0.3*sin(2*PI*1230*t):s=44100:d=2",
     ["-ac", "2", "-b:a", "64k", "-joint_stereo", "1"]),
    ("transientes", "aevalsrc='0.7*(random(0)*2-1)*exp(-mod(t,0.25)*30)|"
     "0.7*(random(1)*2-1)*exp(-mod(t+0.13,0.25)*30)':s=44100:d=2:c=stereo",
     ["-ac", "2", "-b:a", "128k"]),
    ("ruido", "aevalsrc='0.5*(random(0)*2-1)|0.5*(random(1)*2-1)':s=44100:d=2:c=stereo",
     ["-ac", "2", "-b:a", "192k"]),
    ("sweep48k", "aevalsrc=0.7*sin(2*PI*(200+3000*t)*t):s=48000:d=2",
     ["-ac", "2", "-ar", "48000", "-b:a", "192k"]),
    ("id3", "aevalsrc=0.6*sin(2*PI*440*t):s=44100:d=2",
     ["-ac", "2", "-b:a", "128k", "-id3v2_version", "3",
      "-metadata", "title=Teste", "-metadata", "artist=PiOS-ASM"]),
    ("multitom", "aevalsrc='0.3*sin(2*PI*220*t)+0.2*sin(2*PI*1750*t)+"
     "0.15*sin(2*PI*6300*t)+0.1*sin(2*PI*12000*t)|0.3*sin(2*PI*330*t)+"
     "0.2*sin(2*PI*2400*t)+0.15*sin(2*PI*8100*t)':s=44100:d=2:c=stereo",
     ["-ac", "2", "-b:a", "128k"]),
]


def compare(got, ref):
    """Alinha por correlacao grosseira e devolve (rms, maxdiff, shift)."""
    best = None
    mid = len(ref) // 2
    for shift in range(-9000, 9000):
        err = n = 0
        for i in range(mid, mid + 4000, 7):
            j = i + shift
            if 0 <= j < len(got):
                err += (ref[i] - got[j]) ** 2
                n += 1
        if n > 100 and (best is None or err / n < best[0]):
            best = (err / n, shift)
    shift = best[1]
    errs = []
    for i in range(len(ref)):
        j = i + shift
        if 0 <= j < len(got):
            if abs(ref[i]) >= 32760 and abs(got[j]) >= 32760:
                continue  # saturado dos dois lados
            errs.append(ref[i] - got[j])
    rms = math.sqrt(sum(e * e for e in errs) / len(errs))
    return rms, max(abs(e) for e in errs), shift


def main():
    tmp = tempfile.mkdtemp(prefix="pios-mp3-test-")
    data, syms = build(tmp)
    print(f"binario de teste: {len(data)} bytes")
    failures = []
    for name, src, args in CASES:
        path = os.path.join(tmp, name + ".mp3")
        subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "lavfi",
                        "-i", src, "-codec:a", "libmp3lame"] + args + [path],
                       check=True)
        ref_raw = subprocess.run(
            ["ffmpeg", "-v", "error", "-i", path, "-f", "s16le", "-"],
            capture_output=True, check=True).stdout
        ref = struct.unpack(f"<{len(ref_raw)//2}h", ref_raw)
        vm = VM(data, syms)
        vm.load_file(path)
        rc = vm.call("md_mp3_decode", count=2_000_000_000)
        frames = vm.u32("md_aud_frames")
        ch = vm.u32("md_aud_ch")
        rate = vm.u32("md_aud_rate")
        fmt = vm.u32("md_aud_fmt")
        got_raw = vm.uc.mem_read(syms["md_pcm_buf"], frames * ch * 2)
        got = struct.unpack(f"<{len(got_raw)//2}h", got_raw)
        if rc != 0 or frames == 0:
            print(f"FALHA {name}  rc={rc} frames={frames}")
            failures.append(name)
            continue
        rms, maxdiff, shift = compare(got, ref)
        ok = fmt == 3 and rms <= 1.0 and maxdiff <= 6
        print(f"{'OK  ' if ok else 'FALHA'} {name}  {rate}Hz ch={ch} "
              f"frames={frames} rms={rms:.3f} LSB max={maxdiff} shift={shift}")
        if not ok:
            failures.append(name)
    if failures:
        print("FALHOU:", ", ".join(failures))
        return 1
    print("MP3: todos os casos dentro da tolerancia.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
