#!/usr/bin/env python3
"""Verifica a Fase 7 (audio sincronizado H.264 v0.9) executando
o assembly real (media.S+sound.S, descodificador H.264 falso
pela ABI) no Unicorn, contra MP4 gerados pelo ffmpeg
(baseline + AAC, baseline + MP3, AC-3 nao suportado, mudo).

Prova: parser da faixa de audio (mp4a/esds, tabelas proprias
stsz/stco/stsc/stts, elst/priming) contra o ffprobe; PCM AAC
e MP3 contra a referencia do ffmpeg; relogio comum (posicao
PCM manda no PTS do video, frames atrasados descartados sem
perder audio); pausa/seek coerentes; volume/mudo; sem faixa
= mudo dito; streaming com moov no fim e audio primeiro;
fuzz curto sem crash.

Nao prova som no jack: MMIO do PWM esta mapeado a zero (FIFO
nunca cheia, ou cheia forcada pelo teste p/ controlar a
posicao PCM). Ouvir em hardware real continua por provar.

Uso: python3 tools/test_h264_audio.py
Requer: clang, ld.lld, unicorn, ffmpeg/ffprobe (libx264).
Desenvolvido por tiagoclc
"""
import math
import os
import random
import struct
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_h264_container import BASE, MEM, VM, build, ffmpeg  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def packets(path, stream):
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", stream,
         "-show_entries", "packet=pos,size,flags",
         "-of", "csv=p=0", path],
        capture_output=True, text=True, check=True).stdout
    res = []
    for line in out.strip().splitlines():
        size, pos, flags = line.split(",")
        res.append((int(pos), int(size), flags.startswith("K")))
    return res


def aud_samples(vm):
    n = vm.u32("aud_nsamp")
    raw = bytes(vm.uc.mem_read(vm.syms["aud_samples"], n * 16))
    return [struct.unpack_from("<IIII", raw, i * 16)
            for i in range(n)]


def pcm(vm, frames, ch, start_frame=0):
    raw = bytes(vm.uc.mem_read(
        vm.syms["md_pcm_buf"] + start_frame * ch * 2,
        frames * ch * 2))
    return list(struct.unpack("<%dh" % (frames * ch), raw))


def ref_pcm(path):
    out = subprocess.run(
        ["ffmpeg", "-v", "error", "-i", path, "-map", "0:a",
         "-f", "s16le", "-"], capture_output=True, check=True).stdout
    return list(struct.unpack("<%dh" % (len(out) // 2), out))


def rms_max(got, ref):
    n = min(len(got), len(ref))
    errs = [ref[i] - got[i] for i in range(n)
            if not (abs(ref[i]) >= 32760 and abs(got[i]) >= 32760)]
    if not errs:
        return 999.0, 999
    return (math.sqrt(sum(e * e for e in errs) / len(errs)),
            max(abs(e) for e in errs))


def set_pos(vm, frame):
    vm.set64("snd_pcm_pos", frame << 16)


def get_pos(vm):
    return vm.call("sound_pcm_pos")


def mkvm(data, syms):
    vm = VM(data, syms)
    # MMIO real nao provado: sound_init espera o clock manager;
    # como em test_media.py, marca-se o PWM como inicializado.
    vm.set32("snd_ready", 1)
    return vm


def main():
    tmp = tempfile.mkdtemp(prefix="pios-h264aud-test-")
    print("tmp:", tmp)
    data_fake, syms = build(tmp, fake=True)
    failures = []

    def check(label, cond, detail=""):
        print(("OK  " if cond else "FALHA ") + label +
              (f"  {detail}" if detail else ""))
        if not cond:
            failures.append(label)

    vid = ["-f", "lavfi", "-i",
           "testsrc2=size=176x144:rate=10:duration=3"]
    enc = ["-c:v", "libx264", "-profile:v", "baseline",
           "-x264-params", "cabac=0:bframes=0:keyint=10",
           "-pix_fmt", "yuv420p"]
    aac = os.path.join(tmp, "aac.mp4")
    ffmpeg(vid + ["-f", "lavfi", "-i",
                  "sine=frequency=440:sample_rate=48000:duration=3",
                  "-map", "0:v", "-map", "1:a"] + enc +
           ["-c:a", "aac", "-b:a", "96k", "-ac", "2",
            "-movflags", "+faststart", aac])
    aac_nf = os.path.join(tmp, "aac-nofast.mp4")  # audio 1o, moov fim
    ffmpeg(vid + ["-f", "lavfi", "-i",
                  "sine=frequency=440:sample_rate=48000:duration=3",
                  "-map", "1:a", "-map", "0:v"] + enc +
           ["-c:a", "aac", "-b:a", "96k", "-ac", "2", aac_nf])
    mp3 = os.path.join(tmp, "mp3.mp4")
    ffmpeg(vid + ["-f", "lavfi", "-i",
                  "sine=frequency=440:sample_rate=44100:duration=3",
                  "-map", "0:v", "-map", "1:a"] + enc +
           ["-c:a", "libmp3lame", "-b:a", "96k", "-ac", "2", mp3])
    ac3 = os.path.join(tmp, "ac3.mp4")
    ffmpeg(vid + ["-f", "lavfi", "-i",
                  "sine=frequency=440:duration=3",
                  "-map", "0:v", "-map", "1:a"] + enc +
           ["-c:a", "ac3", "-ac", "2", ac3])
    mute = os.path.join(tmp, "mute.mp4")
    ffmpeg(vid + enc + ["-movflags", "+faststart", mute])
    mono = os.path.join(tmp, "mono.mp4")
    ffmpeg(vid + ["-f", "lavfi", "-i",
                  "sine=frequency=330:sample_rate=22050:duration=3",
                  "-map", "0:v", "-map", "1:a"] + enc +
           ["-c:a", "aac", "-b:a", "48k", "-ac", "1", mono])

    # ---- 1. parser AAC vs ffprobe + priming/elst ----
    vm = mkvm(data_fake, syms)
    aac_data = open(aac, "rb").read()
    vm.load_mem(aac_data, "aac.mp4")
    rc = vm.i32ret(vm.call("md_mp4_parse"))
    samp = aud_samples(vm)
    pk = packets(aac, "a:0")
    check("aac: faixa parseada (mp4a/esds, tabelas proprias)",
          rc == 0 and vm.u32("aud_present") == 1 and
          vm.u32("aud_codec") == 1 and vm.u32("aud_rate") == 48000 and
          vm.u32("aud_out_ch") == 2 and vm.u32("aud_err") == 0,
          f"rc={rc} nsamp={vm.u32('aud_nsamp')} "
          f"timescale={vm.u32('aud_timescale')}")
    check("aac: amostras audio = ffprobe (off/size)",
          len(samp) == len(pk) and
          all(s[0] == p[0] and s[1] == p[1]
              for s, p in zip(samp, pk)) and
          all(s[2] == 1024 for s in samp),
          f"n={len(samp)} ffprobe={len(pk)}")
    check("aac: elst priming 1024, total 3s de apresentacao",
          vm.u32("aud_skip_frames") == 1024 and
          vm.u32("aud_total_frames") == 144000 and
          vm.u32("aud_delay_ms") == 0,
          f"skip={vm.u32('aud_skip_frames')} "
          f"total={vm.u32('aud_total_frames')}")
    check("aac: video continua o mesmo (30 frames)",
          vm.u32("vid_nframes") == 30 and vm.u32("mp4_tracks") == 2)

    # ---- 2. abrir + tocar: PCM AAC vs ffmpeg ----
    rc = vm.i32ret(vm.call("md_video_open_loaded"))
    check("aac: abrir diz audio AAC no estado",
          rc == 0 and "audio AAC" in vm.status(), vm.status())
    vm.set32("md_loaded_app", 13)
    vm.uc.mem_write(vm.syms["fake_y"], bytes([128]) * (320 * 240))
    vm.uc.mem_write(vm.syms["fake_u"], bytes([128]) * (160 * 120))
    vm.uc.mem_write(vm.syms["fake_v"], bytes([128]) * (160 * 120))
    vm.call("media_key", 13, ord(" "))   # Tocar
    check("aac: tocar arranca audio+video",
          vm.u32("vid_playing") == 1 and vm.u32("aud_started") == 1 and
          vm.call("sound_pcm_active") == 1 and
          vm.u32("aud_write_frame") >= 48000,
          f"write={vm.u32('aud_write_frame')} "
          f"dec={vm.u32('aud_decoded_samps')}")
    # descodificar o resto e comparar PCM inteiro
    vm.call("aud_prime_until", vm.u32("aud_total_frames"), 10000)
    got = pcm(vm, vm.u32("aud_total_frames"), 2)
    ref = ref_pcm(aac)
    rms, mx = rms_max(got, ref)
    check("aac: PCM sincronizado = ffmpeg (priming fora)",
          vm.u32("aud_write_frame") == 144000 and rms <= 0.5 and mx <= 4,
          f"rms={rms:.3f} max={mx} ref_frames={len(ref) // 2}")

    # ---- 3. relogio comum: posicao PCM manda no video ----
    # FIFO "cheia" forcada: media_tick nao drena o PCM no
    # Unicorn (MMIO a zero nunca enche), a posicao e a do teste.
    sta = 0x3F000000 + 0x20C004
    vm.uc.mem_write(sta, struct.pack("<I", 1))     # FULL1
    set_pos(vm, 48000)                             # t = 1,0 s
    dropped0 = vm.u32("vid_dropped")
    for _ in range(4):
        vm.call("media_tick")
    check("sync t=1s: frame 10 no ecra, 1..9 descartados",
          vm.u32("vid_cur") == 10 and
          vm.u32("vid_dropped") - dropped0 == 9,
          f"cur={vm.u32('vid_cur')} dropped={vm.u32('vid_dropped')}")
    check("sync: audio nao perdido no descarte de video",
          get_pos(vm) == 48000 and
          vm.u32("aud_write_frame") >= 48000 and
          vm.i32("aud_err") == 0,
          f"pos={get_pos(vm)} write={vm.u32('aud_write_frame')}")
    clock = vm.call("md_vid_aud_clock_ms")
    check("sync: relogio audio = 1000 ms", clock == 1000,
          f"clock={clock}")

    # ---- 4. pausa coerente ----
    vm.call("media_key", 13, ord(" "))   # pausar
    check("pausa: video e audio param juntos",
          vm.u32("vid_playing") == 0 and
          vm.call("sound_pcm_paused") == 1)
    set_pos(vm, 96000)                   # mesmo que o relogio ande
    vm.call("media_tick")
    check("pausa: tick nao avanca video", vm.u32("vid_cur") == 10)
    vm.call("media_key", 13, ord(" "))   # retomar
    check("retoma: audio despausa",
          vm.u32("vid_playing") == 1 and
          vm.call("sound_pcm_paused") == 0)
    for _ in range(4):
        vm.call("media_tick")
    check("sync t=2s: frame 20", vm.u32("vid_cur") == 20,
          f"cur={vm.u32('vid_cur')}")

    # ---- 5. seek coerente (tras e frente) ----
    dec0 = vm.u32("aud_decoded_samps")
    rc = vm.i32ret(vm.call("md_video_seek", 5))
    check("seek 5: video e audio em 0,5 s",
          rc == 0 and vm.u32("vid_cur") == 5 and get_pos(vm) == 24000,
          f"cur={vm.u32('vid_cur')} pos={get_pos(vm)}")
    vm.call("media_tick")
    check("seek 5: frame 6 ainda nao venceu (600>500 ms)",
          vm.u32("vid_cur") == 5)
    rc = vm.i32ret(vm.call("md_video_seek", 28))
    check("seek 28: audio em 2,8 s sem descodificar o meio",
          rc == 0 and vm.u32("vid_cur") == 28 and
          get_pos(vm) == 134400 and
          vm.u32("aud_decoded_samps") - dec0 < 40,
          f"pos={get_pos(vm)} dec_delta="
          f"{vm.u32('aud_decoded_samps') - dec0}")

    # ---- 6. volume e mudo no Video ----
    vm.call("sound_set_volume", 80)
    vm.call("media_key", 13, ord("+"))
    v1 = vm.call("sound_get_volume")
    vm.call("media_key", 13, ord("-"))
    v2 = vm.call("sound_get_volume")
    check("volume +/- no Video", v1 == 90 and v2 == 80,
          f"{v1}->{v2}")
    vm.call("media_key", 13, ord("m"))
    vm0 = vm.call("sound_get_volume")
    muted = vm.u32("aud_muted")
    vm.call("media_key", 13, ord("m"))
    check("mudo m on/off com volume guardado",
          vm0 == 0 and muted == 1 and
          vm.call("sound_get_volume") == 80 and
          vm.u32("aud_muted") == 0)
    # botoes Vol-/Vol+ (slots 3/4, geometria do stub 740x560)
    vm.call("media_click", 13, 12 + 3 * 60 + 10, 560 - 44 + 10)
    v3 = vm.call("sound_get_volume")
    vm.call("media_click", 13, 12 + 4 * 60 + 10, 560 - 44 + 10)
    check("botoes Vol-/Vol+ no Video",
          v3 == 70 and vm.call("sound_get_volume") == 80,
          f"{v3}->{vm.call('sound_get_volume')}")
    vm.call("media_draw_app", 13)        # painel c/ linha audio
    line = bytes(vm.uc.mem_read(syms["aud_line_buf"], 160))
    line = line.split(b"\0")[0].decode()
    check("painel: linha de audio honesta",
          "AAC" in line and "48000" in line and "Vol 80" in line,
          line)

    # ---- 7. fim do audio -> video continua e acaba ----
    set_pos(vm, 144000)
    vm.call("md_video_tick_h264", 1000000)
    check("audio acabou: dito, video continua mudo",
          vm.u32("aud_ended") == 1 and "continua mudo" in vm.status(),
          vm.status())
    for now in (1000200, 1000400, 1000600):
        vm.call("md_video_tick_h264", now)
    check("fim do video para os dois",
          vm.u32("vid_playing") == 0 and vm.u32("vid_cur") == 29,
          f"cur={vm.u32('vid_cur')}")

    # ---- 8. sem faixa: mudo dito, relogio de parede ----
    vm = mkvm(data_fake, syms)
    vm.load_mem(open(mute, "rb").read(), "mute.mp4")
    rc = vm.i32ret(vm.call("md_video_open_loaded"))
    check("sem audio: mudo dito no estado",
          rc == 0 and vm.u32("aud_present") == 0 and
          "mudo" in vm.status(), vm.status())
    vm.set32("md_loaded_app", 13)
    vm.call("media_key", 13, ord(" "))
    check("sem audio: toca mudo sem arrancar PCM",
          vm.u32("vid_playing") == 1 and vm.u32("aud_started") == 0)
    vm.call("media_draw_app", 13)
    line = bytes(vm.uc.mem_read(syms["aud_line_buf"], 160))
    check("sem audio: painel diz mudo",
          b"sem faixa" in line and b"mudo" in line,
          line.split(b"\0")[0].decode())

    # ---- 9. codec nao suportado (AC-3): mudo dito ----
    vm = mkvm(data_fake, syms)
    vm.load_mem(open(ac3, "rb").read(), "ac3.mp4")
    rc = vm.i32ret(vm.call("md_video_open_loaded"))
    cc = bytes(vm.uc.mem_read(syms["aud_codec_cc"], 5)).split(b"\0")[0]
    check("ac-3: faixa presente, codec fora, mudo dito",
          rc == 0 and vm.u32("aud_present") == 1 and
          vm.u32("aud_codec") == 3 and cc == b"ac-3" and
          "mudo" in vm.status(),
          f"cc={cc} status={vm.status()}")
    vm.set32("md_loaded_app", 13)
    vm.call("media_key", 13, ord(" "))
    check("ac-3: video toca mudo, sem PCM fingido",
          vm.u32("vid_playing") == 1 and vm.u32("aud_started") == 0 and
          vm.call("sound_pcm_active") == 0)

    # ---- 9b. Annex B depois de MP4 com audio: sem herdar ----
    vm = mkvm(data_fake, syms)
    vm.load_mem(aac_data, "aac.mp4")
    vm.call("md_video_open_loaded")
    vm.set32("md_loaded_app", 13)
    vm.call("media_key", 13, ord(" "))
    annexb = open(os.path.join(ROOT, "files-exemplo",
                               "video.h264"), "rb").read()
    vm.load_mem(annexb, "video.h264")
    rc = vm.i32ret(vm.call("md_video_open_loaded"))
    check("annexb: mudo dito, PCM do MP4 parado, sem herdar",
          rc == 0 and vm.u32("aud_present") == 0 and
          vm.u32("aud_started") == 0 and
          vm.call("sound_pcm_active") == 0 and "mudo" in vm.status(),
          vm.status())

    # ---- 10. MP3 no MP4 ----
    vm = mkvm(data_fake, syms)
    vm.load_mem(open(mp3, "rb").read(), "mp3.mp4")
    rc = vm.i32ret(vm.call("md_mp4_parse"))
    samp = aud_samples(vm)
    pk = packets(mp3, "a:0")
    check("mp3: mp4a/esds OTI 0x6b reconhecido, amostras=ffprobe",
          rc == 0 and vm.u32("aud_codec") == 2 and
          len(samp) == len(pk) and
          all(s[0] == p[0] and s[1] == p[1]
              for s, p in zip(samp, pk)),
          f"codec={vm.u32('aud_codec')} n={len(samp)}/{len(pk)} "
          f"skip={vm.u32('aud_skip_frames')}")
    vm.call("md_video_open_loaded")
    check("mp3: abrir diz audio MP3", "audio MP3" in vm.status(),
          vm.status())
    vm.set32("md_loaded_app", 13)
    # MP3 descodifica inteiro ao tocar: muitas instrucoes
    vm.call("media_key", 13, ord(" "), count=2_000_000_000)
    check("mp3: tocar descodifica e arranca PCM",
          vm.u32("aud_started") == 1 and vm.u32("aud_rate") == 44100 and
          vm.u32("aud_total_frames") == 133405,
          f"total={vm.u32('aud_total_frames')}")
    skip = vm.u32("aud_skip_frames")
    got = pcm(vm, vm.u32("aud_total_frames") - skip, 2,
              start_frame=skip)
    ref = ref_pcm(mp3)
    rms, mx = rms_max(got, ref)
    check("mp3: PCM apos priming = ffmpeg",
          rms <= 1.0 and mx <= 8,
          f"rms={rms:.3f} max={mx} skip={skip} "
          f"ref_frames={len(ref) // 2}")
    vm.uc.mem_write(sta, struct.pack("<I", 1))
    set_pos(vm, skip + 44100)            # t = 1,0 s
    for _ in range(4):
        vm.call("media_tick")
    check("mp3 sync t=1s: frame 10",
          vm.u32("vid_cur") == 10 and
          vm.call("md_vid_aud_clock_ms") == 1000,
          f"cur={vm.u32('vid_cur')} "
          f"clock={vm.call('md_vid_aud_clock_ms')}")
    rc = vm.i32ret(vm.call("md_video_seek", 20))
    check("mp3 seek 20: audio em 2,0 s",
          rc == 0 and get_pos(vm) == skip + 88200,
          f"pos={get_pos(vm)}")

    # ---- 11. AAC mono 22050 ----
    vm = mkvm(data_fake, syms)
    vm.load_mem(open(mono, "rb").read(), "mono.mp4")
    rc = vm.i32ret(vm.call("md_mp4_parse"))
    check("aac mono: taxa/canais do ASC",
          rc == 0 and vm.u32("aud_codec") == 1 and
          vm.u32("aud_rate") == 22050 and vm.u32("aud_out_ch") == 1,
          f"rate={vm.u32('aud_rate')} ch={vm.u32('aud_out_ch')}")

    # ---- 12. streaming: audio primeiro, moov no fim ----
    vm = mkvm(data_fake, syms)
    nf = open(aac_nf, "rb").read()
    file_addr = BASE + MEM - 2 * 1024 * 1024
    vm.uc.mem_write(file_addr, nf)
    vm.set64("stub_file_ptr", file_addr)
    vm.set32("stub_file_len", len(nf))
    entry = bytearray(288)
    entry[:9] = b"video.mp4"
    struct.pack_into("<Q", entry, 256, len(nf))
    struct.pack_into("<I", entry, 264, 7)
    vm.uc.mem_write(syms["fs_table"], bytes(entry))
    vm.set32("fs_slots", 1)
    vm.uc.mem_write(syms["md_file_name"], b"video.mp4\0")
    vm.call("md_vid_resolve_path", syms["md_file_name"])
    rc = vm.i32ret(vm.call("md_mp4_open_stream"))
    samp = aud_samples(vm)
    pk = packets(aac_nf, "a:0")
    check("streaming audio-1o moov-fim: amostras audio=ffprobe",
          rc == 0 and vm.u32("aud_codec") == 1 and
          len(samp) == len(pk) and
          all(s[0] == p[0] and s[1] == p[1]
              for s, p in zip(samp, pk)) and
          vm.u32("vid_nframes") == 30,
          f"rc={rc} n={len(samp)}/{len(pk)}")
    vm.call("md_video_after_open", 0)
    vm.set32("md_loaded_app", 13)
    vm.call("media_key", 13, ord(" "))
    check("streaming: tocar descodifica AAC do PiOSFS",
          vm.u32("aud_started") == 1 and
          vm.u32("aud_write_frame") >= 48000,
          f"write={vm.u32('aud_write_frame')} "
          f"leituras={vm.u32('stub_reads')}")

    # ---- 13. fuzz curto nas tabelas de audio ----
    rng = random.Random(7)
    vm = mkvm(data_fake, syms)
    crashes = 0
    for trial in range(120):
        data = bytearray(aac_data)
        for _ in range(rng.randint(1, 24)):
            data[rng.randrange(len(data))] = rng.randrange(256)
        if trial % 3 == 0:
            data = data[:rng.randrange(100, len(data))]
        vm.load_mem(bytes(data), "fuzz.mp4")
        try:
            vm.call("md_mp4_parse", count=50_000_000)
            vm.call("md_vid_aud_start", count=50_000_000)
        except Exception as e:
            crashes += 1
            print("  crash trial", trial, e)
    check("fuzz 120 mutacoes sem crash", crashes == 0,
          f"crashes={crashes}")

    print()
    if failures:
        print("FALHAS:", ", ".join(failures))
        return 1
    print("TODOS OS TESTES PASSARAM")
    return 0


if __name__ == "__main__":
    sys.exit(main())
