#!/usr/bin/env python3
"""Prova do descodificador H.264 baseline (h264.S) contra
o ffmpeg, no padrao de test_mp3.py/test_aac.py.

Compila h264.S (+ h264_*.S das outras frentes, se existirem)
com stubs minimos para simbolos em falta, executa o assembly
real no Unicorn e compara cada frame YUV420p com o framemd5
do ffmpeg: tolerancia ZERO (a descodificacao H.264 e inteira
e deterministica; qualquer diferenca de hash e bug nosso).

ABI consumida (~/workspace/h264-abi.md):
  h264_reset()
  h264_decode_au(x0=ptr, x1=tamanho, x2=0 Annex B ou
                 1/2/4 lengthSize) -> x0=0 frame pronto,
                 1=sem frame, <0 erro claro
  h264_frame_info() -> x0=largura, x1=altura, x2=stride Y,
                 x3=ptr Y, x4=ptr U, x5=ptr V, x6=stride C
                 (planos YUV420p recortados; sem x6 valido,
                 stride chroma=strideY/2)
Se h264_frame_info nao existir, tenta os globais
h264_cur_y/u/v + h264_stride_y (+h264_mb_w/h) e diz que o
fez. Sem h264.S (ou sem os simbolos da ABI) degrada com
mensagem clara e codigo de saida 2 (pendente), sem fingir
que algum caso passou.

Matriz (docs/plano-h264.md seccao 5), por fase de construcao
(seccao 6); --fase N corre os casos das fases 1..N:
  1 IDR puro sem deblocking (176x144..640x480, recorte
    640x360, QP 18/40, AUD/SEI) + tabelas CAVLC
  2 deblocking ligado e com offsets -2/+2, QP40
  3 fatias P: GOP longo, resolucoes ate 1280x720, recortes,
    P_Skip (estatico), movimento, QP 18/40, slices=4,
    ref=4, no-deblock, IDR periodico/SPS-PPS repetidos,
    constrained intra
  4 Annex B vs MP4 do mesmo fluxo (amostras length-prefixed
    extraidas das tabelas stsz/stco/stsc + avcC), prefixos
    de comprimento 1/2, AU so SPS/PPS -> sem frame
  5 completar o subconjunto: weighted_pred explicito em
    fatias P (luma+chroma, denominadores; fade branco e
    vermelho) e scaling_list 4x4 (cqm=jvt por omissao via
    PPS, cqmfile explicito, e SPS/PPS reescritos com
    listas explicitas/ausentes/use_default) bit a bit;
    erro claro sem crash: CABAC (isolado por remendo do
    perfil do SPS para baseline), High com transformada
    8x8, B/bipred, truncados, lixo/vazio; fuzz curto com
    mutacoes deterministicas (semente fixa)
  6 teto por placa (--placa 3/4/5, omissao 3): Pi 3
    1280x720 e erro claro em 1920x1080; Pi 4/Pi 5
    1920x1080 e 3840x2160 I/P bit a bit, erro claro
    acima de 3840x2160
Nota perfis: o x264 forca Main para weightp=2 e High
para cqm; nao ha SPS baseline remendado nesses casos --
o descodificador aceita perfis 66/77/100 apenas no
subconjunto CAVLC, fatias I/P, 4:2:0 8 bits, progressivo,
sem transformada 8x8 (cqm com 8x8dct=0; com 8x8 ligado
continua erro -9, caso high-profile-erro). CABAC, B,
bipred, FMO e restantes perfis continuam erro claro.
--weighted-decodifica e aceite por compatibilidade; a
descodificacao weighted e a expectativa por omissao.

Cada AU e colocado junto ao fim da regiao mapeada de
entrada (64 bytes de canario a seguir e pagina de guarda
depois): escrita fora do AU ou leitura muito alem dele
falha o caso, em vez de passar em silencio. Contagem de
instrucoes limitada por AU; PC fora da sentinela = timeout
ou crash, nunca sucesso.

Uso: python3 tools/test_h264.py [--fase 1..6] [--placa 3|4|5] [--caso txt]
     [--fuzz N] [--rapido] [--list] [--keep]
     [--weighted-decodifica]
Requer: clang, ld.lld, unicorn, ffmpeg com libx264.
Desenvolvido por tiagoclc
"""
import glob
import hashlib
import os
import random
import re
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
INPUT_BASE = 0x40000000
INPUT_SIZE = 8 * 1024 * 1024
STACK_BASE = 0x50000000
STACK_SIZE = 1024 * 1024
SENTINEL = STACK_BASE + STACK_SIZE - 0x1000


def _import_unicorn():
    try:
        import unicorn  # noqa: F401
        return
    except ImportError:
        alt = os.path.expanduser("~/.local/unicorn-pkg")
        if os.path.isdir(os.path.join(alt, "unicorn")):
            sys.path.insert(0, alt)
            import unicorn  # noqa: F401
            return
        raise


# ---------------------------------------------------------------- casos
# nome, fase, fonte lavfi, (largura, altura), frames, args extra
# ffmpeg/x264, substrings esperadas nas opcoes SEI do x264.
def _src(kind, w, h):
    if kind == "testsrc2":
        return f"testsrc2=size={w}x{h}:rate=10:duration=10"
    if kind == "smptebars":
        return f"smptebars=size={w}x{h}:rate=10:duration=10"
    if kind == "color":
        return f"color=c=0x336699:size={w}x{h}:rate=10:duration=10"
    if kind == "fade":
        return (f"color=c=white:size={w}x{h}:rate=10:duration=10,"
                "format=yuv420p,fade=t=in:st=0:d=3")
    if kind == "fade-red":
        return (f"color=c=red:size={w}x{h}:rate=10:duration=10,"
                "format=yuv420p,fade=t=in:st=0:d=3")
    raise ValueError(kind)


BASE_X264 = "cabac=0:bframes=0:threads=1:scenecut=0"
CASES = [
    # fase 1: intra puro, sem deblocking
    ("idr-176x144", 1, "testsrc2", (176, 144), 6,
     ["-g", "1", "-qp", "28"], BASE_X264 + ":no-deblock=1:ref=1",
     ["deblock=0:0:0"]),
    ("idr-320x240", 1, "testsrc2", (320, 240), 8,
     ["-g", "1", "-qp", "28"], BASE_X264 + ":no-deblock=1:ref=1",
     ["deblock=0:0:0"]),
    ("idr-640x480", 1, "testsrc2", (640, 480), 5,
     ["-g", "1", "-qp", "28"], BASE_X264 + ":no-deblock=1:ref=1",
     ["deblock=0:0:0"]),
    ("idr-recorte-640x360", 1, "testsrc2", (640, 360), 5,
     ["-g", "1", "-qp", "28"], BASE_X264 + ":no-deblock=1:ref=1",
     ["deblock=0:0:0"]),
    ("idr-qp18", 1, "testsrc2", (320, 240), 5,
     ["-g", "1", "-qp", "18"], BASE_X264 + ":no-deblock=1:ref=1",
     ["qp=18"]),
    ("idr-qp40", 1, "testsrc2", (320, 240), 5,
     ["-g", "1", "-qp", "40"], BASE_X264 + ":no-deblock=1:ref=1",
     ["qp=40"]),
    ("idr-aud-sei", 1, "testsrc2", (320, 240), 5,
     ["-g", "1", "-qp", "28"],
     BASE_X264 + ":no-deblock=1:ref=1:aud=1", []),
    # fase 2: deblocking
    ("idr-320-deblock", 2, "testsrc2", (320, 240), 8,
     ["-g", "1", "-qp", "28"], BASE_X264 + ":ref=1",
     ["deblock=1:0:0"]),
    ("idr-deblock-offset-menos2", 2, "testsrc2", (640, 360), 5,
     ["-g", "1", "-qp", "32"],
     BASE_X264 + ":ref=1:deblock=-2,-2", ["deblock=1:-2:-2"]),
    ("idr-deblock-offset-mais2", 2, "testsrc2", (320, 240), 5,
     ["-g", "1", "-qp", "32"],
     BASE_X264 + ":ref=1:deblock=2,2", ["deblock=1:2:2"]),
    ("idr-qp40-deblock", 2, "testsrc2", (320, 240), 5,
     ["-g", "1", "-qp", "40"], BASE_X264 + ":ref=1", ["qp=40"]),
    # fase 3: fatias P
    ("gop-p-640x480", 3, "testsrc2", (640, 480), 30,
     ["-g", "30", "-qp", "28"], BASE_X264 + ":ref=2", ["ref=2"]),
    ("gop-p-176x144", 3, "testsrc2", (176, 144), 20,
     ["-g", "30", "-qp", "28"], BASE_X264 + ":ref=2", []),
    ("gop-p-320x240", 3, "testsrc2", (320, 240), 20,
     ["-g", "30", "-qp", "28"], BASE_X264 + ":ref=2", []),
    ("gop-p-854x480", 3, "testsrc2", (854, 480), 15,
     ["-g", "30", "-qp", "28"], BASE_X264 + ":ref=2", []),
    ("gop-p-1280x720", 3, "testsrc2", (1280, 720), 10,
     ["-g", "30", "-qp", "28"], BASE_X264 + ":ref=2", []),
    ("gop-p-recorte-426x240", 3, "testsrc2", (426, 240), 15,
     ["-g", "30", "-qp", "28"], BASE_X264 + ":ref=2", []),
    ("gop-p-recorte-640x360", 3, "testsrc2", (640, 360), 15,
     ["-g", "30", "-qp", "28"], BASE_X264 + ":ref=2", []),
    ("p-skip-estatico", 3, "smptebars", (320, 240), 20,
     ["-g", "30", "-qp", "28"], BASE_X264 + ":ref=2", []),
    ("p-skip-cor", 3, "color", (320, 240), 10,
     ["-g", "30", "-qp", "28"], BASE_X264 + ":ref=2", []),
    ("movimento-qp18-p", 3, "testsrc2", (320, 240), 20,
     ["-g", "30", "-qp", "18"], BASE_X264 + ":ref=2", ["qp=18"]),
    ("qp40-p", 3, "testsrc2", (320, 240), 20,
     ["-g", "30", "-qp", "40"], BASE_X264 + ":ref=2", ["qp=40"]),
    ("slices4-p", 3, "testsrc2", (640, 480), 15,
     ["-g", "30", "-qp", "28"],
     BASE_X264 + ":ref=2:slices=4", ["slices=4"]),
    ("ref4-p", 3, "testsrc2", (320, 240), 20,
     ["-g", "30", "-qp", "28"], BASE_X264 + ":ref=4", ["ref=4"]),
    ("no-deblock-p", 3, "testsrc2", (320, 240), 15,
     ["-g", "30", "-qp", "28"],
     BASE_X264 + ":ref=2:no-deblock=1", ["deblock=0:0:0"]),
    ("deblock-offset-p", 3, "testsrc2", (320, 240), 15,
     ["-g", "30", "-qp", "32"],
     BASE_X264 + ":ref=2:deblock=2,2", ["deblock=1:2:2"]),
    ("idr-periodico-sps-pps", 3, "testsrc2", (320, 240), 25,
     ["-g", "10", "-qp", "28"], BASE_X264 + ":ref=2", []),
    ("constrained-intra-p", 3, "testsrc2", (320, 240), 15,
     ["-g", "30", "-qp", "28"],
     BASE_X264 + ":ref=2:constrained-intra=1",
     ["constrained_intra=1"]),
    # fase 6: teto por placa (so correm na placa indicada;
    # no Pi 3 sao substituidos pelo caso especial de teto)
    ("gop-p-1920x1080", 6, "testsrc2", (1920, 1080), 3,
     ["-g", "30", "-qp", "28"], BASE_X264 + ":ref=4", ["ref=4"]),
    ("gop-p-3840x2160", 6, "testsrc2", (3840, 2160), 6,
     ["-g", "30", "-qp", "28"], BASE_X264 + ":ref=4", ["ref=4"]),
    ("idr-3840x2160-testsrc2", 6, "testsrc2", (3840, 2160), 2,
     ["-g", "1", "-qp", "32"], BASE_X264 + ":ref=1", []),
]
ESPECIAIS = [
    ("tabelas-cavlc", 1),
    ("annexb-vs-mp4", 4),
    ("length-prefix-1", 4),
    ("length-prefix-2", 4),
    ("sps-pps-sem-frame", 4),
    ("weighted-pred", 5),
    ("weighted-pred-chroma", 5),
    ("cabac-erro", 5),
    ("high-profile-erro", 5),
    ("bframes-erro", 5),
    ("cqm-scaling", 5),
    ("cqm-custom", 5),
    ("cqm-sps-use-default", 5),
    ("cqm-pps-use-default", 5),
    ("truncado-erro", 5),
    ("sps-truncado-erro", 5),
    ("vazio-e-lixo", 5),
    ("dimensoes-acima-do-teto", 6),
    ("length-prefix-truncado", 5),
    ("fuzz-curto", 5),
]


# ---------------------------------------------------------------- build
BOARD = 3


def build(tmp):
    """Compila h264.S (+inter/deblock se existirem). Devolve
    (dados, simbolos, fim_bss, stubs) ou levanta RuntimeError
    com a saida do compilador/ligador."""
    fontes = ["h264.S"] + sorted(
        os.path.basename(p) for p in
        glob.glob(os.path.join(ROOT, "h264_*.S")))
    linker = ("SECTIONS {\n  . = 0x100000;\n"
              "  .text : { *(.text) }\n  .rodata : { *(.rodata) }\n"
              "  .data : { *(.data) }\n  .bss : { *(.bss) }\n}\n")
    with open(os.path.join(tmp, "link.ld"), "w") as f:
        f.write(linker)
    objs = []
    for src in fontes:
        # compilar a fonte directamente: via .include o
        # pre-processador nao revisita o ficheiro e o
        # -DPIOS_BOARD nao chegava aos tetos H.264
        obj = os.path.join(tmp, src + ".o")
        r = subprocess.run(["clang", "--target=aarch64-none-elf",
                            f"-DPIOS_BOARD={BOARD}", "-c",
                            src, "-o", obj], cwd=ROOT,
                           capture_output=True, text=True)
        if r.returncode != 0:
            raise RuntimeError(f"clang {src}:\n{r.stderr.strip()}")
        objs.append(obj)
    stubs = []
    for tentativa in range(4):
        elf = os.path.join(tmp, "test.elf")
        r = subprocess.run(["ld.lld", "-T", os.path.join(tmp, "link.ld"),
                            "-o", elf] + objs,
                           capture_output=True, text=True)
        if r.returncode == 0:
            break
        falta = sorted(set(re.findall(r"undefined symbol: (\S+)",
                                      r.stderr)))
        novos = [s for s in falta if s not in stubs]
        if not novos:
            raise RuntimeError(f"ld.lld:\n{r.stderr.strip()}")
        stubs.extend(novos)
        stub_src = os.path.join(tmp, "stubs.S")
        with open(stub_src, "w") as f:
            f.write('.section .text,"ax",@progbits\n')
            for s in stubs:
                f.write(f".globl {s}\n{s}:\n    mov w0, #-1\n    ret\n")
        obj = os.path.join(tmp, "stubs.o")
        subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                        stub_src, "-o", obj], cwd=ROOT, check=True)
        objs = [o for o in objs if not o.endswith("stubs.o")] + [obj]
    else:
        raise RuntimeError("ld.lld: simbolos em falta apos stubs: "
                           + ", ".join(stubs))
    binary = os.path.join(tmp, "test.bin")
    subprocess.run(["ld.lld", "--oformat=binary", "-T",
                    os.path.join(tmp, "link.ld"), "-o", binary] + objs,
                   check=True)
    syms = {}
    fim = BASE
    out = subprocess.run(["nm", "-S", elf], capture_output=True,
                         text=True, check=True).stdout
    for line in out.splitlines():
        parts = line.split()
        try:
            if len(parts) == 4:
                addr, size = int(parts[0], 16), int(parts[1], 16)
                syms[parts[3]] = addr
                fim = max(fim, addr + size)
            elif len(parts) == 3:
                syms[parts[2]] = int(parts[0], 16)
                fim = max(fim, syms[parts[2]])
        except ValueError:
            continue
    # fim real do BSS pelas seccoes: simbolos .space podem
    # nao trazer tamanho (ex.: DPB 4K de 62 MiB) e o mapa
    # Unicorn ficava curto -> escrita fora do mapa
    out = subprocess.run(["readelf", "-S", "-W", elf],
                         capture_output=True, text=True).stdout
    for line in out.splitlines():
        m = re.search(r"\.(?:text|rodata|data|bss)\s+\w+\s+"
                      r"([0-9a-f]+)\s+[0-9a-f]+\s+([0-9a-f]+)",
                      line)
        if m:
            fim = max(fim, int(m.group(1), 16) +
                      int(m.group(2), 16))
    with open(binary, "rb") as f:
        data = f.read()
    return data, syms, fim, fontes, stubs


class VM:
    """Unicorn com regioes separadas: codigo/BSS, entrada com
    guarda e pilha. Escrita/leitura fora = UcError = crash."""

    def __init__(self, data, syms, fim):
        _import_unicorn()
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        from unicorn.arm64_const import (UC_ARM64_REG_SP,
                                         UC_ARM64_REG_LR,
                                         UC_ARM64_REG_CPACR_EL1)
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.code_size = (max(fim, BASE + len(data)) - BASE
                          + 0x10000 + 0xFFF) & ~0xFFF
        self.uc.mem_map(BASE, self.code_size)
        self.uc.mem_write(BASE, data)
        self.uc.mem_map(INPUT_BASE, INPUT_SIZE)
        self.uc.mem_map(STACK_BASE, STACK_SIZE)
        self.uc.reg_write(UC_ARM64_REG_CPACR_EL1, 3 << 20)  # FP/NEON
        self.sp_reg, self.lr_reg = UC_ARM64_REG_SP, UC_ARM64_REG_LR
        self.syms = syms

    def call(self, name, *args, count=200_000_000):
        """Devolve x0 com sinal; levanta RuntimeError se nao
        voltar a sentinela (timeout/loop). UcError propaga."""
        from unicorn.arm64_const import (UC_ARM64_REG_X0,
                                         UC_ARM64_REG_PC)
        self.uc.reg_write(self.sp_reg, STACK_BASE + STACK_SIZE - 0x10000)
        self.uc.reg_write(self.lr_reg, SENTINEL)
        for i, a in enumerate(args):
            self.uc.reg_write(UC_ARM64_REG_X0 + i,
                              a & 0xFFFFFFFFFFFFFFFF)
        self.uc.emu_start(self.syms[name], SENTINEL, count=count)
        pc = self.uc.reg_read(UC_ARM64_REG_PC)
        if pc != SENTINEL:
            raise RuntimeError(
                f"{name}: nao voltou (pc=0x{pc:x}, limite de "
                f"{count} instrucoes ou salto perdido)")
        # retorno e int32 em w0 (bits altos de x0 nao contam:
        # mov w0,#-5 zero-extende)
        v = self.uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF
        return v - (1 << 32) if v >> 31 else v

    def regs(self, n=6):
        from unicorn.arm64_const import UC_ARM64_REG_X0
        return [self.uc.reg_read(UC_ARM64_REG_X0 + i) for i in range(n)]

    def u32(self, addr):
        return struct.unpack("<I", self.uc.mem_read(addr, 4))[0]

    def u64(self, addr):
        return struct.unpack("<Q", self.uc.mem_read(addr, 8))[0]

    def decode_au(self, au, length_size=0, count=200_000_000):
        """Coloca o AU junto ao fim da entrada, com canario."""
        if len(au) > INPUT_SIZE - 64:
            raise ValueError("AU maior que o buffer de entrada do teste")
        ptr = INPUT_BASE + INPUT_SIZE - 64 - len(au)
        canario = bytes([0xA5]) * 64
        self.uc.mem_write(ptr, au)
        self.uc.mem_write(ptr + len(au), canario)
        rc = self.call("h264_decode_au", ptr, len(au), length_size,
                       count=count)
        if bytes(self.uc.mem_read(ptr + len(au), 64)) != canario:
            raise RuntimeError("h264_decode_au escreveu alem do AU "
                               "(canario alterado)")
        return rc

    def frame_hash(self, esperado=None, permitir_grande=False):
        """MD5 do YUV420p recortado, como o framemd5.
        Devolve (hash, largura, altura, via)."""
        via = "h264_frame_info"
        cstride = 0
        if "h264_frame_info" in self.syms:
            self.call("h264_frame_info", count=10_000_000)
            w, h, stride, py, pu, pv, cstride = self.regs(7)
        else:
            w = h = stride = py = pu = pv = 0
        if not self._frame_valido(w, h, stride, py, pu, pv, esperado,
                                  permitir_grande):
            alt = self._frame_globais(esperado)
            if alt is None:
                raise RuntimeError(
                    f"frame_info invalido: w={w} h={h} stride={stride} "
                    f"Y=0x{py:x} U=0x{pu:x} V=0x{pv:x}")
            w, h, stride, py, pu, pv = alt
            via = "globais h264_cur_*"
        cw, ch = (w + 1) // 2, (h + 1) // 2
        if not (cw <= cstride <= stride):
            cstride = stride // 2
        md5 = hashlib.md5()
        for ptr, linhas, largura, passo in (
                (py, h, w, stride), (pu, ch, cw, cstride),
                (pv, ch, cw, cstride)):
            for y in range(linhas):
                md5.update(self.uc.mem_read(ptr + y * passo, largura))
        return md5.hexdigest(), w, h, via

    def _frame_valido(self, w, h, stride, py, pu, pv, esperado,
                      permitir_grande=False):
        max_w, max_h = ((4096, 4096) if permitir_grande else
                        ((3840, 2160) if BOARD >= 4 else (1280, 720)))
        if not (16 <= w <= max_w and 16 <= h <= max_h):
            return False
        if esperado and (w, h) != esperado:
            return False
        if stride < w or stride % 2:
            return False
        fim = BASE + self.code_size
        for ptr, linhas, largura, passo in (
                (py, h, w, stride),
                (pu, (h + 1) // 2, (w + 1) // 2, stride // 2),
                (pv, (h + 1) // 2, (w + 1) // 2, stride // 2)):
            if not (BASE <= ptr and
                    ptr + passo * (linhas - 1) + largura <= fim):
                return False
        return len({py, pu, pv}) == 3

    def _frame_globais(self, esperado):
        s = self.syms
        if not all(k in s for k in ("h264_cur_y", "h264_cur_u",
                                    "h264_cur_v", "h264_stride_y")):
            return None
        py, pu, pv = (self.u64(s["h264_cur_y"]), self.u64(s["h264_cur_u"]),
                      self.u64(s["h264_cur_v"]))
        stride = self.u32(s["h264_stride_y"])
        w = h = 0
        for nome_w, nome_h in (("h264_width", "h264_height"),
                               ("h264_frame_w", "h264_frame_h"),
                               ("h264_w", "h264_h")):
            if nome_w in s and nome_h in s:
                w, h = self.u32(s[nome_w]), self.u32(s[nome_h])
                break
        if (not w or not h) and esperado:
            w, h = esperado
        if self._frame_valido(w, h, stride, py, pu, pv, esperado):
            return w, h, stride, py, pu, pv
        return None


# ---------------------------------------------------------------- fluxo
def split_nals(data):
    """[(inicio, fim, tipo, nal_sem_start_code)] Annex B."""
    starts = [m.start() for m in
              re.finditer(rb"\x00\x00\x00\x01|\x00\x00\x01", data)]
    out = []
    for i, s in enumerate(starts):
        sc = 4 if data[s:s + 4] == b"\x00\x00\x00\x01" else 3
        e = starts[i + 1] if i + 1 < len(starts) else len(data)
        if e > s + sc:
            out.append((s, e, data[s + sc] & 31, data[s + sc:e]))
    return out


def _rbsp(nal):
    return nal[1:].replace(b"\x00\x00\x03", b"\x00\x00")


class BitReader:
    def __init__(self, data):
        self.d, self.p = data, 0

    def u(self, n=1):
        v = 0
        for _ in range(n):
            if self.p // 8 >= len(self.d):
                raise ValueError("fim do RBSP")
            v = (v << 1) | ((self.d[self.p // 8] >> (7 - self.p % 8)) & 1)
            self.p += 1
        return v

    def ue(self):
        z = 0
        while self.u() == 0:
            z += 1
            if z > 31:
                raise ValueError("ue(v) absurdo")
        return (1 << z) - 1 + self.u(z)

    def se(self):
        v = self.ue()
        return (v + 1) // 2 if v % 2 else -(v // 2)

    def more_rbsp(self):
        # ha bits uteis alem do trailing bit?
        resto = len(self.d) * 8 - self.p
        if resto <= 0:
            return False
        if resto > 8:
            return True
        # ultimo bit a 1 e o trailing; util se houver outro
        bits = [(self.d[(self.p + i) // 8] >>
                 (7 - (self.p + i) % 8)) & 1
                for i in range(resto)]
        return sum(bits) > 1


def first_mb(nal):
    try:
        return BitReader(_rbsp(nal)).ue()
    except (ValueError, IndexError):
        return None


def split_aus(data):
    """Agrupa NALs Annex B em unidades de acesso (uma imagem
    por AU, com SPS/PPS/SEI/AUD precedentes)."""
    aus, atual, tem_fatia = [], [], False
    for s, e, tipo, nal in split_nals(data):
        fatia = tipo in (1, 5)
        if atual and tem_fatia and (
                tipo in (6, 7, 8, 9) or
                (fatia and first_mb(nal) == 0)):
            aus.append(b"".join(atual))
            atual, tem_fatia = [], False
        atual.append(data[s:e])
        tem_fatia = tem_fatia or fatia
    if atual:
        aus.append(b"".join(atual))
    return aus


def parse_pps(nal):
    """(entropy_coding_mode_flag, weighted_pred_flag) do PPS."""
    b = BitReader(_rbsp(nal))
    b.ue(); b.ue()                      # pps_id, sps_id
    entropy = b.u()
    b.u()                               # bottom_field_pic_order...
    if b.ue() != 0:                     # num_slice_groups_minus1
        raise ValueError("slice groups nao suportado no teste")
    b.ue(); b.ue()                      # ref idx L0/L1 por omissao
    return entropy, b.u()               # weighted_pred_flag


def patch_sps_baseline(data):
    """Remenda perfil/constraint do primeiro SPS para
    Constrained Baseline (isola CABAC/weighted no PPS)."""
    d = bytearray(data)
    for s, e, tipo, nal in split_nals(data):
        if tipo == 7:
            pos = e - len(nal)          # cabecalho NAL
            d[pos + 1] = 66             # profile_idc
            d[pos + 2] = 0xC0           # constraint_set0/1
            return bytes(d)
    raise ValueError("sem SPS para remendar")


# ------------------------------------------------- reescrita SPS/PPS
# Para provar scaling_list no SPS e use_default (que o x264
# nao emite: cqm=jvt sinaliza listas ausentes no PPS),
# reescrevem-se SPS/PPS mantendo frames e matrizes
# efectivas; o ffmpeg tem de dar o mesmo framemd5 no fluxo
# reescrito e o nosso descodificador tambem.
DEFAULT_SCALING4_INTRA = [6, 13, 13, 20, 20, 20, 28, 28,
                          28, 28, 32, 32, 32, 37, 37, 42]
DEFAULT_SCALING4_INTER = [10, 14, 14, 20, 20, 20, 24, 24,
                          24, 24, 27, 27, 27, 30, 30, 34]


class BitWriter:
    def __init__(self):
        self.bits = []

    def u(self, v, n=1):
        for i in range(n - 1, -1, -1):
            self.bits.append((v >> i) & 1)

    def ue(self, v):
        code = v + 1
        z = code.bit_length() - 1
        self.bits.extend([0] * z)
        self.u(code, z + 1)

    def se(self, v):
        self.ue(2 * v - 1 if v > 0 else -2 * v)

    def raw(self, bits):
        self.bits.extend(bits)

    def rbsp(self):
        bits = self.bits + [1]          # trailing bit
        while len(bits) % 8:
            bits.append(0)
        out = bytearray()
        for i in range(0, len(bits), 8):
            byte = 0
            for b in bits[i:i + 8]:
                byte = (byte << 1) | b
            out.append(byte)
        return bytes(out)


def _ebsp(rbsp):
    out, zeros = bytearray(), 0
    for byte in rbsp:
        if zeros >= 2 and byte <= 3:
            out.append(3)
            zeros = 0
        out.append(byte)
        zeros = zeros + 1 if byte == 0 else 0
    return bytes(out)


def _write_scaling_list(w, spec):
    """spec: None=ausente, "default"=use_default, ou lista
    de valores em ordem de varrimento (explicita)."""
    if spec is None:
        w.u(0)
        return
    w.u(1)
    if spec == "default":
        w.se(-8)        # nextScale=(8-8)%256=0: use_default
        return
    last = 8
    for v in spec:
        w.se(v - last)
        last = v


def _skip_scaling_list(b, size):
    last = nxt = 8
    for _ in range(size):
        if nxt != 0:
            nxt = (last + b.se() + 256) % 256
        last = nxt if nxt != 0 else last


def rewrite_sps_scaling(nal, listas):
    """Novo SPS (sem cabecalho NAL) com seq_scaling_matrix
    dado por listas[8] (None/"default"/valores); resto dos
    campos preservado (incl. VUI em bits crus)."""
    rbsp = _rbsp(nal)
    b = BitReader(rbsp)
    perfil, constraint, level = b.u(8), b.u(8), b.u(8)
    sps_id = b.ue()
    if perfil not in (100, 110, 122, 244, 44, 83, 86, 118,
                      128, 138, 139, 134):
        raise ValueError("rewrite_sps_scaling: SPS sem campos "
                         "High nao tem seq_scaling")
    chroma, bd_luma, bd_chroma = b.ue(), b.ue(), b.ue()
    qpprime = b.u()
    if b.u():                           # seq_scaling presente
        for i in range(8):
            if b.u():
                _skip_scaling_list(b, 16 if i < 6 else 64)
    resto = [b.ue()]                    # log2_max_frame_num-4
    poc_type = b.ue()
    resto.append(poc_type)
    if poc_type == 0:
        resto.append(b.ue())
    elif poc_type == 1:
        resto.append(("bit", b.u()))
        resto.append(("se", b.se()))
        resto.append(("se", b.se()))
        ciclo = b.ue()
        resto.append(ciclo)
        for _ in range(ciclo):
            resto.append(("se", b.se()))
    resto.append(b.ue())                # max_num_ref_frames
    resto.append(("bit", b.u()))        # gaps
    resto.append(b.ue())                # largura em MB-1
    resto.append(b.ue())                # altura em map units-1
    frame_mbs_only = b.u()
    resto.append(("bit", frame_mbs_only))
    if not frame_mbs_only:
        resto.append(("bit", b.u()))    # mb_adaptive_frame_field
    resto.append(("bit", b.u()))        # direct_8x8_inference
    crop = b.u()
    resto.append(("bit", crop))
    if crop:
        for _ in range(4):
            resto.append(b.ue())
    vui = b.u()
    # bits crus do VUI ate ao trailing bit (ultimo 1 do RBSP)
    ultimo_um = max(i for i in range(len(rbsp) * 8)
                    if (rbsp[i // 8] >> (7 - i % 8)) & 1)
    vui_bits = [((rbsp[i // 8] >> (7 - i % 8)) & 1)
                for i in range(b.p, ultimo_um)] if vui else []

    w = BitWriter()
    w.u(perfil, 8); w.u(constraint, 8); w.u(level, 8)
    w.ue(sps_id)
    w.ue(chroma); w.ue(bd_luma); w.ue(bd_chroma)
    w.u(qpprime)
    w.u(1)                              # seq_scaling presente
    for spec in listas:
        _write_scaling_list(w, spec)
    for item in resto:
        if isinstance(item, tuple):
            if item[0] == "bit":
                w.u(item[1])
            else:
                w.se(item[1])
        else:
            w.ue(item)
    w.u(vui)
    w.raw(vui_bits)
    return _ebsp(w.rbsp())


def rewrite_pps_scaling(nal, listas):
    """Novo PPS (sem cabecalho NAL): transform_8x8=0 e
    pic_scaling_matrix dado por listas[6] ou None para
    pic_scaling_matrix_present=0; resto preservado."""
    b = BitReader(_rbsp(nal))
    campos = [b.ue(), b.ue()]           # pps_id, sps_id
    entropy, bottom = b.u(), b.u()
    grupos = b.ue()
    if grupos != 0:
        raise ValueError("rewrite_pps_scaling: slice groups")
    ref_l0, ref_l1 = b.ue(), b.ue()
    wpred, wbipred = b.u(), b.u(2)
    init_qp, init_qs, chroma_off = b.se(), b.se(), b.se()
    deblock_ctrl, constrained, redundant = b.u(), b.u(), b.u()
    second_off = chroma_off
    if b.more_rbsp():
        t8 = b.u()
        if b.u():                       # pic_scaling presente
            for i in range(8 if t8 else 6):
                if b.u():
                    _skip_scaling_list(b, 16 if i < 6 else 64)
        second_off = b.se()
    w = BitWriter()
    w.ue(campos[0]); w.ue(campos[1])
    w.u(entropy); w.u(bottom); w.ue(grupos)
    w.ue(ref_l0); w.ue(ref_l1)
    w.u(wpred); w.u(wbipred, 2)
    w.se(init_qp); w.se(init_qs); w.se(chroma_off)
    w.u(deblock_ctrl); w.u(constrained); w.u(redundant)
    w.u(0)                              # transform_8x8_mode
    if listas is None:
        w.u(0)                          # pic_scaling ausente
    else:
        w.u(1)
        for spec in listas:
            _write_scaling_list(w, spec)
    w.se(second_off)
    return _ebsp(w.rbsp())


def replace_sps_pps(data, listas_sps=None, listas_pps="manter"):
    """Substitui TODOS os SPS/PPS do fluxo (o x264 pode
    repeti-los em IDR) pelos reescritos, mantendo os
    cabecalhos NAL e os restantes NALs byte a byte."""
    out = bytearray()
    for s, e, tipo, nal in split_nals(data):
        if tipo == 7 and listas_sps is not None:
            out += b"\x00\x00\x00\x01" + nal[:1] + \
                rewrite_sps_scaling(nal, listas_sps)
        elif tipo == 8 and listas_pps != "manter":
            out += b"\x00\x00\x00\x01" + nal[:1] + \
                rewrite_pps_scaling(nal, listas_pps)
        else:
            out += data[s:e]
    return bytes(out)


def framemd5(path):
    out = subprocess.run(["ffmpeg", "-v", "error", "-i", path,
                          "-f", "framemd5", "-"],
                         capture_output=True, text=True,
                         check=True).stdout
    hashes, dims = [], None
    for line in out.splitlines():
        if line.startswith("#dimensions"):
            dims = tuple(int(v) for v in
                         line.split()[-1].split("x"))
        elif line and not line.startswith("#"):
            hashes.append(line.rsplit(",", 1)[-1].strip())
    return hashes, dims


def encode(tmp, nome, fonte, frames, args, x264, perfil="baseline",
           ext="h264"):
    path = os.path.join(tmp, nome + "." + ext)
    cmd = ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", fonte,
           "-frames:v", str(frames), "-c:v", "libx264",
           "-profile:v", perfil, "-level",
           "5.1" if "3840x2160" in fonte or "4096" in fonte
           else "4.0"] + args + \
          ["-x264-params", x264, "-pix_fmt", "yuv420p", path]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError(f"ffmpeg {nome}: {r.stderr.strip()}")
    return path


def sei_opcoes(data):
    m = re.search(rb"options: ([^\x00]*)", data)
    return m.group(1).decode("ascii", "replace") if m else ""


def decode_aus(vm, aus, esperado, length_size=0, reset=True,
               permitir_grande=False):
    """Devolve (hashes, rcs, via). Erro do descodificador
    interrompe e fica em rcs; crash/timeout levanta."""
    w, h = esperado or (320, 240)
    count = max(80_000_000, w * h * 800)
    hashes, rcs, via = [], [], None
    if reset:
        vm.call("h264_reset", count=10_000_000)
    for au in aus:
        rc = vm.decode_au(au, length_size, count=count)
        rcs.append(rc)
        if rc == 0:
            hash_, fw, fh, via = vm.frame_hash(
                esperado, permitir_grande=permitir_grande)
            if esperado and (fw, fh) != esperado:
                raise RuntimeError(f"dimensoes {fw}x{fh}, esperado "
                                   f"{esperado[0]}x{esperado[1]}")
            hashes.append(hash_)
        elif rc < 0:
            break
    return hashes, rcs, via


def compara(nome, hashes, ref):
    if hashes == ref:
        return True, f"{len(ref)} frames bit a bit"
    for i, (a, b) in enumerate(zip(hashes, ref)):
        if a != b:
            return False, (f"frame {i} difere: nosso {a} "
                           f"ffmpeg {b} ({len(hashes)}/{len(ref)} "
                           "frames)")
    return False, f"{len(hashes)} frames, esperado {len(ref)}"


# ---------------------------------------------------------------- MP4
def mp4_amostras(path):
    """(lengthSize, [SPS], [PPS], [amostra...]) das tabelas
    stsz/stco/co64/stsc + avcC. So o preciso p/ o teste."""
    data = open(path, "rb").read()
    achados = {}

    def boxes(off, end):
        while off + 8 <= end:
            size, tipo = struct.unpack_from(">I4s", data, off)
            hdr = 8
            if size == 1:
                size = struct.unpack_from(">Q", data, off + 8)[0]
                hdr = 16
            elif size == 0:
                size = end - off
            yield tipo.decode("latin1"), off + hdr, off + size
            off += size

    def procura(off, end):
        for tipo, ini, fim in boxes(off, end):
            if tipo in ("moov", "trak", "mdia", "minf", "stbl"):
                procura(ini, fim)
            elif tipo == "stsd":
                procura(ini + 8, fim)
            elif tipo == "avc1":
                procura(ini + 78, fim)
            elif tipo in ("avcC", "stsz", "stco", "co64", "stsc"):
                achados[tipo] = data[ini:fim]

    procura(0, len(data))
    avcc = achados["avcC"]
    length_size = (avcc[4] & 3) + 1
    p, sps, pps = 5, [], []
    for lista, n in ((sps, avcc[p] & 31),):
        p += 1
        for _ in range(n):
            ln = struct.unpack_from(">H", avcc, p)[0]
            lista.append(avcc[p + 2:p + 2 + ln])
            p += 2 + ln
    n = avcc[p]
    p += 1
    for _ in range(n):
        ln = struct.unpack_from(">H", avcc, p)[0]
        pps.append(avcc[p + 2:p + 2 + ln])
        p += 2 + ln
    stsz = achados["stsz"]
    sample_size, count = struct.unpack_from(">II", stsz, 4)
    sizes = ([sample_size] * count if sample_size else
             list(struct.unpack_from(f">{count}I", stsz, 12)))
    if "co64" in achados:
        n = struct.unpack_from(">I", achados["co64"], 4)[0]
        chunks = list(struct.unpack_from(f">{n}Q", achados["co64"], 8))
    else:
        n = struct.unpack_from(">I", achados["stco"], 4)[0]
        chunks = list(struct.unpack_from(f">{n}I", achados["stco"], 8))
    stsc = achados["stsc"]
    n = struct.unpack_from(">I", stsc, 4)[0]
    entradas = [struct.unpack_from(">III", stsc, 8 + 12 * i)
                for i in range(n)]
    amostras, idx = [], 0
    for ci, chunk_off in enumerate(chunks, 1):
        por_chunk = [e[1] for e in entradas if e[0] <= ci][-1]
        off = chunk_off
        for _ in range(por_chunk):
            if idx >= len(sizes):
                break
            amostras.append(data[off:off + sizes[idx]])
            off += sizes[idx]
            idx += 1
    assert len(amostras) == len(sizes), (len(amostras), len(sizes))
    return length_size, sps, pps, amostras


def length_prefixed(nals, ls):
    out = b""
    for nal in nals:
        if len(nal) >= (1 << (8 * ls)):
            raise ValueError(f"NAL de {len(nal)} bytes nao cabe em "
                             f"prefixo de {ls} byte(s)")
        out += len(nal).to_bytes(ls, "big") + nal
    return out


# ---------------------------------------------------------------- main
def main(argv):
    global BOARD
    fase, filtro, fuzz_n = 6, "", 150
    rapido = listar = keep = False
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--fase":
            i += 1
            fase = int(argv[i])
        elif a == "--placa":
            i += 1
            BOARD = int(argv[i])
        elif a == "--caso":
            i += 1
            filtro = argv[i]
        elif a == "--fuzz":
            i += 1
            fuzz_n = int(argv[i])
        elif a == "--rapido":
            rapido = True
        elif a == "--list":
            listar = True
        elif a == "--keep":
            keep = True
        elif a == "--weighted-decodifica":
            pass    # omissao desde a fase 5; aceite por compat.
        else:
            print(f"opcao desconhecida: {a}")
            return 2
        i += 1
    if not 1 <= fase <= 6:
        print("--fase tem de ser 1..6")
        return 2
    if BOARD not in (3, 4, 5):
        print("--placa tem de ser 3, 4 ou 5")
        return 2

    casos = [c for c in CASES if c[1] <= fase and filtro in c[0]
             and (BOARD >= 4 or c[1] < 6)]
    especiais = [e for e in ESPECIAIS
                 if e[1] <= fase and filtro in e[0]]
    if listar:
        for nome, f, *_ in casos:
            print(f"fase {f}  {nome}")
        for nome, f in especiais:
            print(f"fase {f}  {nome} (especial)")
        return 0

    if not os.path.exists(os.path.join(ROOT, "h264.S")):
        print("PENDENTE: h264.S ainda nao existe (frente A); "
              "nenhum caso correu.")
        print(f"Casos que correriam com --fase {fase}: "
              + ", ".join([c[0] for c in casos] +
                          [e[0] for e in especiais]))
        return 2

    tmp = tempfile.mkdtemp(prefix="pios-h264-test-")
    if keep:
        print(f"temporarios em {tmp}")
    try:
        data, syms, fim, fontes, stubs = build(tmp)
    except RuntimeError as e:
        print(f"FALHA build: {e}")
        return 1
    print(f"binario de teste: {len(data)} bytes de "
          f"{'+'.join(fontes)}")
    if stubs:
        print("AVISO stubs minimos (ret -1) para simbolos em "
              "falta: " + ", ".join(stubs))
    falta = [s for s in ("h264_reset", "h264_decode_au")
             if s not in syms]
    if falta:
        print("PENDENTE: ABI incompleta, faltam simbolos: "
              + ", ".join(falta))
        return 2
    if "h264_frame_info" not in syms:
        print("AVISO: sem h264_frame_info; a tentar globais "
              "h264_cur_y/u/v + h264_stride_y")

    def novo_vm():
        return VM(data, syms, fim)

    failures = []

    def regista(nome, ok, detalhe):
        print(f"{'OK  ' if ok else 'FALHA'} {nome}  {detalhe}")
        if not ok:
            failures.append(nome)

    # ---- casos de video normais
    for nome, f, kind, (w, h), frames, args, x264, sei in casos:
        if rapido:
            frames = max(3, frames // 2)
        try:
            path = encode(tmp, nome, _src(kind, w, h), frames,
                          args, x264)
            fluxo = open(path, "rb").read()
            opcoes = sei_opcoes(fluxo)
            for esperado in sei:
                if esperado not in opcoes:
                    raise RuntimeError(
                        f"geracao: SEI sem {esperado!r} "
                        f"(opcoes: {opcoes[:120]})")
            if nome == "idr-aud-sei" and not any(
                    t == 9 for _, _, t, _ in split_nals(fluxo)):
                raise RuntimeError("geracao: sem NAL AUD (tipo 9)")
            ref, dims = framemd5(path)
            if dims != (w, h):
                raise RuntimeError(f"geracao: framemd5 {dims}, "
                                   f"esperado {(w, h)}")
            aus = split_aus(fluxo)
            hashes, rcs, via = decode_aus(novo_vm(), aus, (w, h))
            if any(rc < 0 for rc in rcs):
                regista(nome, False,
                        f"erro do descodificador rc={rcs} "
                        f"({len(hashes)}/{len(ref)} frames)")
                continue
            ok, detalhe = compara(nome, hashes, ref)
            regista(nome, ok, f"{w}x{h} {detalhe} via {via}")
        except Exception as e:  # crash/timeout/geracao: falha do caso
            regista(nome, False, f"{type(e).__name__}: {e}")

    # ---- casos especiais
    def fluxo_base(nome="base", w=320, h=240, frames=10, args=None,
                   x264=None, perfil="baseline", kind="testsrc2"):
        path = encode(tmp, nome, _src(kind, w, h), frames,
                      args or ["-g", "30", "-qp", "28"],
                      x264 or (BASE_X264 + ":ref=2"), perfil)
        return path, open(path, "rb").read()

    def espera_erro(nome, fluxo, length_size=0, aus=None):
        """Erro claro (<0) antes de qualquer frame, sem crash."""
        try:
            aus = aus if aus is not None else split_aus(fluxo)
            hashes, rcs, _ = decode_aus(novo_vm(), aus, None,
                                        length_size)
            ok = any(rc < 0 for rc in rcs) and not hashes
            regista(nome, ok, f"rcs={rcs} frames={len(hashes)} "
                              "(esperado erro <0, 0 frames)")
        except Exception as e:
            regista(nome, False, f"{type(e).__name__}: {e}")

    for nome, f in especiais:
        try:
            if nome == "tabelas-cavlc":
                script = os.path.join(ROOT, "tools",
                                      "make_h264_tables.py")
                inc = os.path.join(ROOT, "h264_tables.inc")
                if not os.path.exists(script):
                    regista(nome, False, "tools/make_h264_tables.py "
                                         "nao existe")
                    continue
                r = subprocess.run([sys.executable, script, "--check"],
                                   capture_output=True, text=True)
                detalhe = (r.stdout + r.stderr).strip()
                if r.returncode == 0 and os.path.exists(inc):
                    wrap = os.path.join(tmp, "wrap-tabelas.S")
                    with open(wrap, "w") as fh:
                        fh.write('.include "h264_tables.inc"\n')
                    r2 = subprocess.run(
                        ["clang", "--target=aarch64-none-elf", "-c",
                         wrap, "-o", os.path.join(tmp, "tabelas.o")],
                        cwd=ROOT, capture_output=True, text=True)
                    if r2.returncode != 0:
                        detalhe = "clang h264_tables.inc: " + \
                            r2.stderr.strip()[:200]
                        regista(nome, False, detalhe)
                        continue
                    detalhe += "; compila com clang aarch64"
                regista(nome, r.returncode == 0, detalhe)

            elif nome == "annexb-vs-mp4":
                path, fluxo = fluxo_base("mp4base", 426, 240, 15)
                mp4 = os.path.join(tmp, "mp4base.mp4")
                subprocess.run(["ffmpeg", "-y", "-v", "error", "-i",
                                path, "-c", "copy", mp4], check=True)
                ref_a, _ = framemd5(path)
                ref_m, _ = framemd5(mp4)
                hashes_a, rcs_a, _ = decode_aus(
                    novo_vm(), split_aus(fluxo), (426, 240))
                ls, sps, pps, amostras = mp4_amostras(mp4)
                cab = length_prefixed(sps + pps, ls)
                aus_m = [cab + amostras[0]] + amostras[1:]
                hashes_m, rcs_m, _ = decode_aus(
                    novo_vm(), aus_m, (426, 240), length_size=ls)
                ok = (hashes_a == ref_a == ref_m == hashes_m
                      and not any(rc < 0 for rc in rcs_a + rcs_m))
                regista(nome, ok,
                        f"annexb {len(hashes_a)} frames, mp4 "
                        f"{len(hashes_m)} (lengthSize={ls}, "
                        f"{len(amostras)} amostras), framemd5 "
                        f"{len(ref_a)}; iguais={hashes_a == hashes_m}")

            elif nome in ("length-prefix-1", "length-prefix-2"):
                ls = int(nome[-1])
                # prefixo de 1 byte exige NALs <256: fonte lisa
                path, fluxo = fluxo_base(
                    f"lp{ls}", 176, 144, 8,
                    kind="color" if ls == 1 else "testsrc2")
                ref, _ = framemd5(path)
                aus = []
                for au in split_aus(fluxo):
                    # SEI do x264 tem >255 bytes: fora no
                    # prefixo de 1 byte (nao muda os frames)
                    nals = [nal for _, _, t, nal in split_nals(au)
                            if ls > 1 or t != 6]
                    aus.append(length_prefixed(nals, ls))
                hashes, rcs, _ = decode_aus(novo_vm(), aus,
                                            (176, 144), length_size=ls)
                ok, detalhe = compara(nome, hashes, ref)
                regista(nome, ok and not any(rc < 0 for rc in rcs),
                        detalhe)

            elif nome == "sps-pps-sem-frame":
                path, fluxo = fluxo_base("spspps", 320, 240, 8)
                ref, _ = framemd5(path)
                params = b"".join(
                    fluxo[s:e] for s, e, t, _ in split_nals(fluxo)
                    if t in (7, 8))
                vm = novo_vm()
                vm.call("h264_reset", count=10_000_000)
                rc = vm.decode_au(params, 0, count=80_000_000)
                hashes, rcs, _ = decode_aus(vm, split_aus(fluxo),
                                            (320, 240), reset=False)
                ok, detalhe = compara(nome, hashes, ref)
                regista(nome, rc == 1 and ok,
                        f"AU so SPS/PPS rc={rc} (esperado 1); "
                        f"depois {detalhe}")

            elif nome in ("weighted-pred",
                          "weighted-pred-chroma"):
                # x264 forca Main com weightp=2; sem remendo
                # de perfil: subconjunto Main CAVLC I/P.
                # fade branco: pesos/offsets luma, chroma por
                # omissao; fade vermelho: pesos chroma
                # explicitos e denominador chroma != 0.
                kind = ("fade" if nome == "weighted-pred"
                        else "fade-red")
                path, fluxo = fluxo_base(
                    nome, 320, 240, 10, kind=kind,
                    x264="cabac=0:bframes=0:weightp=2:threads=1:"
                         "scenecut=0:ref=2", perfil="main")
                pps = [nal for _, _, t, nal in split_nals(fluxo)
                       if t == 8][0]
                entropy, weighted = parse_pps(pps)
                if not weighted:
                    regista(nome, False,
                            "geracao: PPS sem weighted_pred_flag")
                    continue
                ref, _ = framemd5(path)
                hashes, rcs, _ = decode_aus(
                    novo_vm(), split_aus(fluxo), (320, 240))
                ok, detalhe = compara(nome, hashes, ref)
                regista(nome, ok and not any(rc < 0 for rc in rcs),
                        "weighted explicito (Main/CAVLC): "
                        + detalhe)

            elif nome == "cabac-erro":
                path, fluxo = fluxo_base(
                    "cabac", 320, 240, 10,
                    x264="cabac=1:bframes=0:weightp=0:threads=1:"
                         "scenecut=0:ref=2", perfil="main")
                pps = [nal for _, _, t, nal in split_nals(fluxo)
                       if t == 8][0]
                entropy, weighted = parse_pps(pps)
                if not entropy:
                    regista(nome, False,
                            "geracao: PPS sem entropy_coding_mode")
                    continue
                # remendado p/ baseline: isola o CABAC no PPS
                espera_erro(nome, patch_sps_baseline(fluxo))

            elif nome == "high-profile-erro":
                # High sem 8x8dct=0: transform_8x8_mode=1 no
                # PPS continua erro claro -9 (so o subconjunto
                # High sem 8x8 e aceite, ver casos cqm)
                _, fluxo = fluxo_base(
                    "high", 320, 240, 10,
                    x264="cabac=0:bframes=0:weightp=0:threads=1:"
                         "scenecut=0:ref=2", perfil="high")
                espera_erro(nome, fluxo)

            elif nome == "bframes-erro":
                # B/bipred fora do ambito: weighted_bipred_idc
                # != 0 no PPS da erro claro -9
                _, fluxo = fluxo_base(
                    "bframes", 320, 240, 10,
                    x264="cabac=0:bframes=3:weightp=0:threads=1:"
                         "scenecut=0:ref=2", perfil="main")
                if "bframes=3" not in sei_opcoes(fluxo):
                    regista(nome, False, "geracao: SEI sem bframes=3")
                    continue
                espera_erro(nome, fluxo)

            elif nome in ("cqm-scaling", "cqm-custom",
                          "cqm-sps-use-default",
                          "cqm-pps-use-default"):
                # x264 forca High com cqm; 8x8dct=0 porque a
                # transformada 8x8 continua -9. Sem remendo de
                # perfil: subconjunto High CAVLC I/P.
                x264 = ("cabac=0:bframes=0:cqm=jvt:8x8dct=0:"
                        "weightp=0:threads=1:scenecut=0:ref=2")
                if nome == "cqm-custom":
                    # matrizes distintas intra/inter e
                    # luma/chroma; Cr ausente herda de Cb
                    cqmfile = os.path.join(tmp, "cqm-custom.txt")
                    with open(cqmfile, "w") as fh:
                        fh.write(
                            "INTRA4X4_LUMA = 8,12,16,24, 12,16,"
                            "24,32, 16,24,32,40, 24,32,40,48\n"
                            "INTRA4X4_CHROMA = 10,14,18,26, 14,"
                            "18,26,34, 18,26,34,42, 26,34,42,50\n"
                            "INTER4X4_LUMA = 9,13,17,25, 13,17,"
                            "25,33, 17,25,33,41, 25,33,41,49\n"
                            "INTER4X4_CHROMA = 11,15,19,27, 15,"
                            "19,27,35, 19,27,35,43, 27,35,43,51\n"
                            "INTRA8X8_LUMA = " + ",".join(
                                str(6 + i) for i in range(64)) +
                            "\nINTER8X8_LUMA = " + ",".join(
                                str(9 + i) for i in range(64)) +
                            "\n")
                    x264 = ("cabac=0:bframes=0:cqmfile=" + cqmfile +
                            ":8x8dct=0:weightp=0:threads=1:"
                            "scenecut=0:ref=2")
                path, fluxo = fluxo_base(
                    nome, 320, 240, 10, x264=x264, perfil="high")
                # cqm=jvt -> cqm=1 no SEI; cqmfile -> cqm=2
                esperado = "cqm=2" if nome == "cqm-custom" \
                    else "cqm=1"
                if esperado not in sei_opcoes(fluxo):
                    regista(nome, False,
                            f"geracao: SEI sem {esperado}")
                    continue
                ref, _ = framemd5(path)
                if nome == "cqm-sps-use-default":
                    # mesmas matrizes efectivas (default JVT),
                    # mas sinalizadas no SPS: explicita,
                    # ausente, use_default e listas 8x8 para
                    # ler/deitar fora; PPS sem pic_scaling
                    fluxo = replace_sps_pps(
                        fluxo,
                        listas_sps=[DEFAULT_SCALING4_INTRA, None,
                                    "default", "default", None,
                                    DEFAULT_SCALING4_INTER,
                                    None, "default"],
                        listas_pps=None)
                elif nome == "cqm-pps-use-default":
                    # idem no PPS, SPS sem seq_scaling
                    fluxo = replace_sps_pps(
                        fluxo,
                        listas_pps=["default",
                                    DEFAULT_SCALING4_INTRA, None,
                                    DEFAULT_SCALING4_INTER,
                                    "default", None])
                if nome in ("cqm-sps-use-default",
                            "cqm-pps-use-default"):
                    # a construcao tem de ser valida por si:
                    # ffmpeg da o mesmo framemd5 do original
                    construido = os.path.join(
                        tmp, nome + "-construido.h264")
                    with open(construido, "wb") as fh:
                        fh.write(fluxo)
                    ref_construido, _ = framemd5(construido)
                    if ref_construido != ref:
                        regista(nome, False,
                                "construcao: framemd5 ffmpeg do "
                                "reescrito difere do original")
                        continue
                hashes, rcs, _ = decode_aus(
                    novo_vm(), split_aus(fluxo), (320, 240))
                ok, detalhe = compara(nome, hashes, ref)
                regista(nome, ok and not any(rc < 0 for rc in rcs),
                        "scaling_list 4x4 (High/CAVLC, sem 8x8): "
                        + detalhe)

            elif nome == "truncado-erro":
                _, fluxo = fluxo_base("trunc", 320, 240, 10)
                au = split_aus(fluxo)[0]
                espera_erro(nome, None, aus=[au[:len(au) * 2 // 5]])

            elif nome == "sps-truncado-erro":
                _, fluxo = fluxo_base("spstrunc", 320, 240, 10)
                partes = []
                for s, e, t, _ in split_nals(fluxo):
                    partes.append(fluxo[s:s + 7] if t == 7
                                  else fluxo[s:e])
                    if t in (1, 5):
                        break
                espera_erro(nome, None, aus=[b"".join(partes)])

            elif nome == "vazio-e-lixo":
                rng = random.Random(42)
                lixo = bytes(rng.randrange(256) for _ in range(4096))
                ok, detalhes = True, []
                for rotulo, au in (("vazio", b""), ("lixo", lixo),
                                   ("so-start-codes",
                                    b"\x00\x00\x00\x01" * 16)):
                    vm = novo_vm()
                    vm.call("h264_reset", count=10_000_000)
                    rc = vm.decode_au(au, 0, count=80_000_000)
                    detalhes.append(f"{rotulo} rc={rc}")
                    ok = ok and rc != 0
                regista(nome, ok, "; ".join(detalhes) +
                        " (esperado !=0, sem frame/crash)")

            elif nome == "dimensoes-acima-do-teto":
                w, h = (1920, 1080) if BOARD == 3 else (4096, 2160)
                path, fluxo = fluxo_base(f"acima-teto-pi{BOARD}",
                                         w, h, 2,
                                         args=["-g", "30", "-qp", "40"],
                                         kind="smptebars")
                hashes, rcs, _ = decode_aus(
                    novo_vm(), split_aus(fluxo), (w, h),
                    permitir_grande=True)
                ok = any(rc < 0 for rc in rcs) and not hashes
                regista(nome, ok, f"Pi {BOARD} {w}x{h} rcs={rcs} "
                                  f"frames={len(hashes)} "
                                  "(esperado erro de teto)")

            elif nome == "length-prefix-truncado":
                _, fluxo = fluxo_base("lptrunc", 176, 144, 5)
                au = split_aus(fluxo)[0]
                nals = [nal for _, _, _, nal in split_nals(au)]
                lp = length_prefixed(nals, 4)
                espera_erro(nome, None, length_size=4,
                            aus=[lp[:len(lp) // 2]])

            elif nome == "fuzz-curto":
                n = 40 if rapido else fuzz_n
                _, fluxo = fluxo_base("fuzzbase", 176, 144, 10)
                aus_base = split_aus(fluxo)
                rng = random.Random(1234)
                maus = []
                for it in range(n):
                    aus = [bytearray(a) for a in aus_base]
                    alvo = rng.randrange(len(aus))
                    tipo = rng.randrange(4)
                    if tipo == 0:      # virar bytes
                        for _ in range(rng.randrange(1, 17)):
                            if aus[alvo]:
                                aus[alvo][rng.randrange(len(aus[alvo]))] \
                                    ^= 1 << rng.randrange(8)
                    elif tipo == 1:    # truncar
                        corte = rng.randrange(len(aus[alvo]) + 1)
                        aus[alvo] = aus[alvo][:corte]
                    elif tipo == 2:    # zerar um troco
                        if aus[alvo]:
                            ini = rng.randrange(len(aus[alvo]))
                            fim_ = min(len(aus[alvo]),
                                       ini + rng.randrange(1, 64))
                            aus[alvo][ini:fim_] = b"\x00" * (fim_ - ini)
                    else:              # start codes falsos
                        pos = rng.randrange(len(aus[alvo]) + 1)
                        aus[alvo][pos:pos] = b"\x00\x00\x00\x01\x67"
                    try:
                        vm = novo_vm()
                        vm.call("h264_reset", count=10_000_000)
                        for au in aus:
                            rc = vm.decode_au(bytes(au), 0,
                                              count=30_000_000)
                            if not -1000 <= rc <= 1:
                                maus.append((it, f"rc absurdo {rc}"))
                                break
                            if rc == 0:
                                # frame tem de ter geometria sane
                                vm.frame_hash(None)
                            elif rc < 0:
                                break
                    except Exception as e:
                        maus.append((it, f"{type(e).__name__}: {e}"))
                regista(nome, not maus,
                        f"{n} mutacoes (semente 1234), "
                        f"{len(maus)} crash/timeout/absurdo"
                        + (f"; primeiros: {maus[:3]}" if maus else ""))
            else:
                regista(nome, False, "caso especial nao implementado")
        except Exception as e:
            regista(nome, False, f"{type(e).__name__}: {e}")

    if failures:
        print("FALHOU:", ", ".join(failures))
        return 1
    print(f"H.264 fase {fase}: todos os casos bit a bit / "
          "erro claro como esperado.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
