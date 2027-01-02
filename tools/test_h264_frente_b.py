#!/usr/bin/env python3
"""Prova isolada da Frente B do H.264 (h264_inter.S +
h264_deblock.S) contra um modelo Python da norma (ITU-T
H.264 seccoes 8.4.1, 8.4.2.2 e 8.7).

Compila os dois ficheiros assembly com stubs dos globais do
nucleo (h264.S, frente A), executa no Unicorn e compara byte
a byte: deblocking sobre frames sinteticos (BS 0..4, forte/
normal, V+H, luma/chroma, offsets, disable idc 0/1/2, varias
fatias), compensacao de movimento luma (16 posicoes de quarto
de pixel, clamp de bordas) e chroma (64 posicoes de oitavo),
predicao de MV (mediana, referencia igual, direccionais
16x8/8x16, C->D, B/C indisponiveis), P_Skip e os tipos de MB
P completos (16x16/16x8/8x16/8x8+sub/P_8x8ref0/skip).

Isto prova as pecas isoladas; a prova bit a bit contra o
ffmpeg (framemd5) precisa do nucleo da frente A e fica para
tools/test_h264.py (frente C).

Uso: python3 tools/test_h264_frente_b.py
Requer: clang, ld.lld, unicorn.
Desenvolvido por tiagoclc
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
MEM = 16 * 1024 * 1024
SENTINEL = BASE + MEM - 0x1000
SCRATCH = BASE + 8 * 1024 * 1024

STUBS = r"""
.section .data,"aw",@progbits
.align 3
.globl h264_cur_y,h264_cur_u,h264_cur_v
.globl h264_ref_y,h264_ref_u,h264_ref_v
.globl h264_ref_pic_id,h264_mb_w,h264_mb_h
.globl h264_stride_y,h264_stride_c
h264_cur_y: .quad 0
h264_cur_u: .quad 0
h264_cur_v: .quad 0
h264_ref_y: .quad 0,0,0,0
h264_ref_u: .quad 0,0,0,0
h264_ref_v: .quad 0,0,0,0
h264_ref_pic_id: .word 0,1,2,3
h264_mb_w: .word 0
h264_mb_h: .word 0
h264_stride_y: .word 0
h264_stride_c: .word 0
.globl h264_weighted_pred,h264_wpred_denom_luma
.globl h264_wpred_denom_chroma,h264_wpred_luma_w
.globl h264_wpred_luma_o,h264_wpred_chroma_w
.globl h264_wpred_chroma_o
h264_weighted_pred: .word 0
h264_wpred_denom_luma: .word 0
h264_wpred_denom_chroma: .word 0
h264_wpred_luma_w: .space 4*4
h264_wpred_luma_o: .space 4*4
h264_wpred_chroma_w: .space 4*2*4
h264_wpred_chroma_o: .space 4*2*4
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

# ---------------- modelo Python da norma ----------------
ALPHA = [0]*16 + [4, 4, 5, 6, 7, 8, 9, 10, 12, 13, 15, 17, 20, 22,
                  25, 28, 32, 36, 40, 45, 50, 56, 63, 71, 80, 90,
                  101, 113, 127, 144, 162, 182, 203, 226, 255, 255]
BETA = [0]*16 + [2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 6, 6, 7, 7, 8, 8,
                 9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 14, 14, 15,
                 15, 16, 16, 17, 17, 18, 18]
TC0 = [
    [0]*16 + [0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1,
              1, 2, 2, 2, 2, 3, 3, 3, 4, 4, 4, 5, 6, 6, 7, 8,
              9, 10, 11, 13],
    [0]*16 + [0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2,
              2, 2, 2, 3, 3, 3, 4, 4, 5, 5, 6, 7, 8, 8, 10, 11,
              12, 13, 15, 17],
    [0]*16 + [0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 3,
              3, 3, 4, 4, 4, 5, 6, 6, 7, 8, 9, 10, 11, 13, 14, 16,
              18, 20, 23, 25],
]
assert len(ALPHA) == len(BETA) == 52
assert all(len(t) == 52 for t in TC0)


def clip1(v):
    return 0 if v < 0 else 255 if v > 255 else v


def clip3(lo, hi, v):
    return lo if v < lo else hi if v > hi else v


class State:
    """mb_info/mv/ref_idx/ref_pic como na ABI da frente B."""

    def __init__(self, mb_w, mb_h):
        self.mb_w, self.mb_h = mb_w, mb_h
        n = mb_w * mb_h
        self.info = [dict(kind=3, qp=28, qpcb=28, qpcr=28, slice=0,
                          coded_y=0, coded_c=0, disable=0, aoff=0,
                          boff=0, flags=0) for _ in range(n)]
        self.mv = [[(0, 0)] * 16 for _ in range(n)]
        self.ref_idx = [[-1] * 16 for _ in range(n)]
        self.ref_pic = [[-1] * 16 for _ in range(n)]

    def pack_info(self):
        out = bytearray()
        for i in self.info:
            out += struct.pack("<BBBBHHBBbbB3x", i["kind"], i["qp"],
                               i["qpcb"], i["qpcr"], i["slice"],
                               i["coded_y"], i["coded_c"],
                               i["disable"], i["aoff"], i["boff"],
                               i["flags"])
        return bytes(out)

    def pack_mv(self):
        out = bytearray()
        for mb in self.mv:
            for (x, y) in mb:
                out += struct.pack("<hh", x, y)
        return bytes(out)

    def pack_ref(self, which):
        src = self.ref_idx if which == "idx" else self.ref_pic
        return bytes(v & 0xFF for mb in src for v in mb)


def bs_model(st, mb_p, blk_p, mb_q, blk_q, mb_edge, chroma):
    ip, iq = st.info[mb_p], st.info[mb_q]
    if ip["kind"] == 3 or iq["kind"] == 3:
        return 0
    if ip["kind"] == 0 or iq["kind"] == 0:
        return 4 if mb_edge else 3
    # coded_block_flag do bloco 4x4 luma correspondente,
    # tambem nas arestas chroma (o BS chroma e o BS do
    # segmento luma de 4 amostras, que cobre 2 amostras
    # chroma; nao e o coeficiente chroma).
    if (ip["coded_y"] >> blk_p) & 1 or (iq["coded_y"] >> blk_q) & 1:
        return 2
    if st.ref_pic[mb_p][blk_p] != st.ref_pic[mb_q][blk_q]:
        return 1
    dx = abs(st.mv[mb_p][blk_p][0] - st.mv[mb_q][blk_q][0])
    dy = abs(st.mv[mb_p][blk_p][1] - st.mv[mb_q][blk_q][1])
    return 1 if dx >= 4 or dy >= 4 else 0


def params_model(st, mb_p, mb_q, chroma, bs):
    ip, iq = st.info[mb_p], st.info[mb_q]
    key = ("qp", "qpcb", "qpcr")[chroma]
    qpav = (ip[key] + iq[key] + 1) >> 1
    ia = clip3(0, 51, qpav + 2 * iq["aoff"])
    ib = clip3(0, 51, qpav + 2 * iq["boff"])
    tc0 = TC0[bs - 1][ia] if bs < 4 else 0
    return ALPHA[ia], BETA[ib], tc0


def edge_model(plane, stride, q0pos, along, across, bs, alpha, beta,
               tc0, chroma_style, count=4):
    for s in range(count):
        c = q0pos + s * along
        p = [plane[c - (k + 1) * across] for k in range(4)]
        q = [plane[c + k * across] for k in range(4)]
        p0, p1, p2, p3 = p
        q0, q1, q2, q3 = q
        if not (abs(p0 - q0) < alpha and abs(p1 - p0) < beta
                and abs(q1 - q0) < beta):
            continue
        if bs == 4:
            if chroma_style or abs(p0 - q0) >= (alpha >> 2) + 2:
                plane[c - across] = (2 * p1 + p0 + q1 + 2) >> 2
                plane[c] = (2 * q1 + q0 + p1 + 2) >> 2
            else:
                # 8.7.2.4: forte por lado so se ap/aq < beta;
                # senao so o p0/q0 fraco desse lado.
                if abs(p2 - p0) < beta:
                    plane[c - across] = (p2 + 2 * p1 + 2 * p0
                                         + 2 * q0 + q1 + 4) >> 3
                    plane[c - 2 * across] = (p2 + p1 + p0 + q0
                                             + 2) >> 2
                    plane[c - 3 * across] = (2 * p3 + 3 * p2 + p1
                                             + p0 + q0 + 4) >> 3
                else:
                    plane[c - across] = (2 * p1 + p0 + q1 + 2) >> 2
                if abs(q2 - q0) < beta:
                    plane[c] = (q2 + 2 * q1 + 2 * q0 + 2 * p0 + p1
                                + 4) >> 3
                    plane[c + across] = (q2 + q1 + q0 + p0 + 2) >> 2
                    plane[c + 2 * across] = (2 * q3 + 3 * q2 + q1
                                             + q0 + p0 + 4) >> 3
                else:
                    plane[c] = (2 * q1 + q0 + p1 + 2) >> 2
            continue
        ap, aq = abs(p2 - p0), abs(q2 - q0)
        if chroma_style:
            tc = tc0 + 1
        else:
            tc = tc0 + (1 if ap < beta else 0) + (1 if aq < beta else 0)
            if ap < beta:
                d = clip3(-tc0, tc0,
                          (p2 + ((p0 + q0 + 1) >> 1) - 2 * p1) >> 1)
                plane[c - 2 * across] = p1 + d
            if aq < beta:
                d = clip3(-tc0, tc0,
                          (q2 + ((p0 + q0 + 1) >> 1) - 2 * q1) >> 1)
                plane[c + across] = q1 + d
        delta = clip3(-tc, tc, (((q0 - p0) << 2) + (p1 - q1) + 4) >> 3)
        plane[c - across] = clip1(p0 + delta)
        plane[c] = clip1(q0 - delta)


def deblock_model(planes, strides, st):
    """planes: [bytearray Y, U, V] modificados no sitio."""
    mb_w, mb_h = st.mb_w, st.mb_h
    for mb_y in range(mb_h):
        for mb_x in range(mb_w):
            mb = mb_y * mb_w + mb_x
            iq = st.info[mb]
            if iq["kind"] == 3 or iq["disable"] == 1:
                continue
            for orient in (0, 1):       # 0 vertical, 1 horizontal
                for epos in (0, 4, 8, 12):
                    if epos == 0:
                        if orient == 0:
                            if mb_x == 0:
                                continue
                            mb_p = mb - 1
                        else:
                            if mb_y == 0:
                                continue
                            mb_p = mb - mb_w
                        p_cr, q_cr = 3, 0
                    else:
                        mb_p = mb
                        q_cr = epos // 4
                        p_cr = q_cr - 1
                    if st.info[mb_p]["kind"] == 3:
                        continue
                    if (epos == 0 and iq["disable"] == 2
                            and st.info[mb_p]["slice"] != iq["slice"]):
                        continue
                    todo = []
                    if not (iq["flags"] & 1 and epos in (4, 12)):
                        todo.append(0)
                    if epos in (0, 8):
                        todo += [1, 2]
                    for plane_i in todo:
                        plane = planes[plane_i]
                        stride = strides[0] if plane_i == 0 else strides[1]
                        nseg = 4  # chroma: 4 pares de 2 amostras
                        for seg in range(nseg):
                            if plane_i == 0:
                                if orient == 0:
                                    blk_p = seg * 4 + p_cr
                                    blk_q = seg * 4 + q_cr
                                else:
                                    blk_p = p_cr * 4 + seg
                                    blk_q = q_cr * 4 + seg
                            else:
                                # segmento luma seg cobre as
                                # amostras chroma 2*seg, 2*seg+1
                                if orient == 0:
                                    blk_p = seg * 4 + p_cr
                                    blk_q = seg * 4 + q_cr
                                else:
                                    blk_p = p_cr * 4 + seg
                                    blk_q = q_cr * 4 + seg
                            bs = bs_model(st, mb_p, blk_p, mb, blk_q,
                                          1 if epos == 0 else 0, plane_i)
                            if bs == 0:
                                continue
                            alpha, beta, tc0 = params_model(
                                st, mb_p, mb, plane_i, bs)
                            if plane_i == 0:
                                if orient == 0:
                                    pos = ((mb_y * 16 + seg * 4) * stride
                                           + mb_x * 16 + epos)
                                    along, across = stride, 1
                                else:
                                    pos = ((mb_y * 16 + epos) * stride
                                           + mb_x * 16 + seg * 4)
                                    along, across = 1, stride
                            else:
                                if orient == 0:
                                    pos = ((mb_y * 8 + seg * 2) * stride
                                           + mb_x * 8 + epos // 2)
                                    along, across = stride, 1
                                else:
                                    pos = ((mb_y * 8 + epos // 2) * stride
                                           + mb_x * 8 + seg * 2)
                                    along, across = 1, stride
                            edge_model(plane, stride, pos, along, across,
                                       bs, alpha, beta, tc0,
                                       1 if plane_i else 0,
                                       4 if plane_i == 0 else 2)


def fetch(ref, stride, w, h, x, y):
    x = min(max(x, 0), w - 1)
    y = min(max(y, 0), h - 1)
    return ref[y * stride + x]


TAPS = (1, -5, 20, 20, -5, 1)


def half_h(ref, stride, w, h, x, y):
    s = sum(c * fetch(ref, stride, w, h, x - 2 + k, y)
            for k, c in enumerate(TAPS))
    return clip1((s + 16) >> 5)


def half_v(ref, stride, w, h, x, y):
    s = sum(c * fetch(ref, stride, w, h, x, y - 2 + k)
            for k, c in enumerate(TAPS))
    return clip1((s + 16) >> 5)


def half_h_raw(ref, stride, w, h, x, y):
    return sum(c * fetch(ref, stride, w, h, x - 2 + k, y)
               for k, c in enumerate(TAPS))


def half_j(ref, stride, w, h, x, y):
    # somas horizontais cruas (sem clip/round), +512>>10
    s = sum(c * half_h_raw(ref, stride, w, h, x, y - 2 + k)
            for k, c in enumerate(TAPS))
    return clip1((s + 512) >> 10)


def mc_luma_model(ref, stride, w, h, blk_x, blk_y, mv, bw, bh):
    out = bytearray()
    xq, yq = blk_x * 4 + mv[0], blk_y * 4 + mv[1]
    xi0, fx = xq >> 2, xq & 3
    yi0, fy = yq >> 2, yq & 3
    for j in range(bh):
        for i in range(bw):
            xi, yi = xi0 + i, yi0 + j
            g = fetch(ref, stride, w, h, xi, yi)
            hh = fetch(ref, stride, w, h, xi + 1, yi)
            mm_ = fetch(ref, stride, w, h, xi, yi + 1)
            b = half_h(ref, stride, w, h, xi, yi)
            hv = half_v(ref, stride, w, h, xi, yi)
            jj = half_j(ref, stride, w, h, xi, yi)
            m = half_v(ref, stride, w, h, xi + 1, yi)
            s = half_h(ref, stride, w, h, xi, yi + 1)
            avg = lambda a, c: (a + c + 1) >> 1
            table = {
                (0, 0): g, (1, 0): avg(g, b), (2, 0): b,
                (3, 0): avg(b, hh),
                (0, 1): avg(g, hv), (1, 1): avg(b, hv),
                (2, 1): avg(b, jj), (3, 1): avg(b, m),
                (0, 2): hv, (1, 2): avg(hv, jj), (2, 2): jj,
                (3, 2): avg(jj, m),
                (0, 3): avg(hv, mm_), (1, 3): avg(hv, s),
                (2, 3): avg(jj, s), (3, 3): avg(m, s),
            }
            out.append(table[(fx, fy)])
    return bytes(out)


def mc_chroma_model(ref, stride, w, h, blk_x, blk_y, mv, bw, bh):
    out = bytearray()
    x8, y8 = blk_x * 8 + mv[0], blk_y * 8 + mv[1]
    xi0, fx = x8 >> 3, x8 & 7
    yi0, fy = y8 >> 3, y8 & 7
    for j in range(bh):
        for i in range(bw):
            xi, yi = xi0 + i, yi0 + j
            a = fetch(ref, stride, w, h, xi, yi)
            b = fetch(ref, stride, w, h, xi + 1, yi)
            c = fetch(ref, stride, w, h, xi, yi + 1)
            d = fetch(ref, stride, w, h, xi + 1, yi + 1)
            out.append(((8 - fx) * (8 - fy) * a + fx * (8 - fy) * b
                        + (8 - fx) * fy * c + fx * fy * d + 32) >> 6)
    return bytes(out)


def neighbor_model(st, cur_mb, cur_slice, gx, gy):
    if gx < 0 or gy < 0 or gx >= st.mb_w * 4 or gy >= st.mb_h * 4:
        return (0, 0), -1, False
    nmb = (gy // 4) * st.mb_w + gx // 4
    if nmb > cur_mb:
        return (0, 0), -1, False
    info = st.info[nmb]
    if info["kind"] == 3 or info["slice"] != cur_slice:
        return (0, 0), -1, False
    if info["kind"] == 0:
        return (0, 0), -1, True
    blk = (gy & 3) * 4 + (gx & 3)
    return st.mv[nmb][blk], st.ref_idx[nmb][blk], True


def median3(a, b, c):
    return sorted((a, b, c))[1]


def mv_pred_model(st, mb_x, mb_y, px, py, pw, ph, ref):
    cur = mb_y * st.mb_w + mb_x
    cur_slice = st.info[cur]["slice"]
    gx0, gy0 = mb_x * 4 + px, mb_y * 4 + py
    a = neighbor_model(st, cur, cur_slice, gx0 - 1, gy0)
    b = neighbor_model(st, cur, cur_slice, gx0, gy0 - 1)
    c = neighbor_model(st, cur, cur_slice, gx0 + pw, gy0 - 1)
    if not c[2]:
        c = neighbor_model(st, cur, cur_slice, gx0 - 1, gy0 - 1)
    if not b[2] and not c[2]:
        b = c = a
    # 8.4.1.3.1: direcional so se esse vizinho estiver
    # disponivel e tiver o mesmo ref_idx; senao single/mediana.
    if pw == 4 and ph == 2:            # 16x8
        n = b if py == 0 else a
        if n[2] and n[1] == ref:
            return n[0]
    if pw == 2 and ph == 4:            # 8x16
        n = a if px == 0 else c
        if n[2] and n[1] == ref:
            return n[0]
    match = [n for n in (a, b, c) if n[2] and n[1] == ref]
    if len(match) == 1:
        return match[0][0]
    return (median3(a[0][0], b[0][0], c[0][0]),
            median3(a[0][1], b[0][1], c[0][1]))


def skip_mv_model(st, mb_x, mb_y):
    cur = mb_y * st.mb_w + mb_x
    cur_slice = st.info[cur]["slice"]
    a = neighbor_model(st, cur, cur_slice, mb_x * 4 - 1, mb_y * 4)
    b = neighbor_model(st, cur, cur_slice, mb_x * 4, mb_y * 4 - 1)
    if not a[2] or not b[2]:
        return (0, 0)
    if a[1] == 0 and a[0] == (0, 0):
        return (0, 0)
    if b[1] == 0 and b[0] == (0, 0):
        return (0, 0)
    return mv_pred_model(st, mb_x, mb_y, 0, 0, 4, 4, 0)


PARTS = {0: [(0, 0, 16, 16)],
         1: [(0, 0, 16, 8), (0, 8, 16, 8)],
         2: [(0, 0, 8, 16), (8, 0, 8, 16)]}
SUBS = {0: [(0, 0, 8, 8)],
        1: [(0, 0, 8, 4), (0, 4, 8, 4)],
        2: [(0, 0, 4, 8), (4, 0, 4, 8)],
        3: [(0, 0, 4, 4), (4, 0, 4, 4), (0, 4, 4, 4), (4, 4, 4, 4)]}


def inter_mb_model(cur, strides, refs, st, mb_x, mb_y, mb_type, descs,
                   ref_pic_id):
    """cur: [bytearray]*3; refs: lista de [bytes]*3 por ref.
    descs: lista de dicts mvd/ref/pic/sub. Devolve None."""
    mb = mb_y * st.mb_w + mb_x
    mb_w, mb_h = st.mb_w, st.mb_h

    def do_part(px, py, pw, ph, ref, pic, mv):
        for by in range(py // 4, (py + ph) // 4):
            for bx in range(px // 4, (px + pw) // 4):
                blk = by * 4 + bx
                st.mv[mb][blk] = mv
                st.ref_idx[mb][blk] = ref
                st.ref_pic[mb][blk] = pic
        blk = mc_luma_model(refs[ref][0], strides[0], mb_w * 16,
                            mb_h * 16, mb_x * 16 + px, mb_y * 16 + py,
                            mv, pw, ph)
        for j in range(ph):
            pos = (mb_y * 16 + py + j) * strides[0] + mb_x * 16 + px
            cur[0][pos:pos + pw] = blk[j * pw:(j + 1) * pw]
        for ci in (1, 2):
            blk = mc_chroma_model(refs[ref][ci], strides[1], mb_w * 8,
                                  mb_h * 8, mb_x * 8 + px // 2,
                                  mb_y * 8 + py // 2, mv, pw // 2, ph // 2)
            for j in range(ph // 2):
                pos = ((mb_y * 8 + py // 2 + j) * strides[1]
                       + mb_x * 8 + px // 2)
                cur[ci][pos:pos + pw // 2] = blk[j * pw // 2:
                                                 (j + 1) * pw // 2]

    if mb_type == 5:
        mv = skip_mv_model(st, mb_x, mb_y)
        st.info[mb]["kind"] = 2
        st.info[mb]["coded_y"] = 0
        st.info[mb]["coded_c"] = 0
        do_part(0, 0, 16, 16, 0, ref_pic_id[0], mv)
        return
    st.info[mb]["kind"] = 1
    di = 0
    if mb_type in PARTS:
        for (px, py, pw, ph) in PARTS[mb_type]:
            d = descs[di]
            di += 1
            pred = mv_pred_model(st, mb_x, mb_y, px // 4, py // 4,
                                 pw // 4, ph // 4, d["ref"])
            mv = (pred[0] + d["mvd"][0], pred[1] + d["mvd"][1])
            do_part(px, py, pw, ph, d["ref"], d["pic"], mv)
    else:
        for qi in range(4):
            qx, qy = (qi & 1) * 8, (qi >> 1) * 8
            d0 = descs[di]
            ref = 0 if mb_type == 4 else d0["ref"]
            for (sx, sy, sw, sh) in SUBS[d0["sub"]]:
                d = descs[di]
                di += 1
                pred = mv_pred_model(st, mb_x, mb_y, (qx + sx) // 4,
                                     (qy + sy) // 4, sw // 4, sh // 4, ref)
                mv = (pred[0] + d["mvd"][0], pred[1] + d["mvd"][1])
                do_part(qx + sx, qy + sy, sw, sh, ref, d0["pic"], mv)


# ---------------- harness Unicorn ----------------
def build(tmp):
    with open(os.path.join(tmp, "stubs.S"), "w") as f:
        f.write(STUBS)
    with open(os.path.join(tmp, "link.ld"), "w") as f:
        f.write(LINKER)
    objs = []
    for src in ("h264_deblock.S", "h264_inter.S"):
        obj = os.path.join(tmp, src + ".o")
        subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                        os.path.join(ROOT, src), "-o", obj], check=True)
        objs.append(obj)
    obj = os.path.join(tmp, "stubs.o")
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                    os.path.join(tmp, "stubs.S"), "-o", obj], check=True)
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
        from unicorn.arm64_const import (UC_ARM64_REG_SP,
                                         UC_ARM64_REG_LR,
                                         UC_ARM64_REG_X0)
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, data)
        self.syms = syms
        self.sp = UC_ARM64_REG_SP
        self.lr = UC_ARM64_REG_LR
        self.x0 = UC_ARM64_REG_X0
        self.next_alloc = SCRATCH

    def alloc(self, data):
        addr = self.next_alloc
        self.uc.mem_write(addr, bytes(data))
        self.next_alloc += (len(data) + 15) & ~15
        return addr

    def set_word(self, name, val):
        self.uc.mem_write(self.syms[name], struct.pack("<i", val))

    def set_quad(self, name, val, idx=0):
        self.uc.mem_write(self.syms[name] + idx * 8,
                          struct.pack("<Q", val))

    def call(self, name, *args, stack=()):
        sp = BASE + MEM - 0x10000
        for i, v in enumerate(stack):
            self.uc.mem_write(sp + i * 8, struct.pack("<q", v))
        self.uc.reg_write(self.sp, sp)
        self.uc.reg_write(self.lr, SENTINEL)
        for i, a in enumerate(args):
            self.uc.reg_write(self.x0 + i, a & 0xFFFFFFFFFFFFFFFF)
        self.uc.emu_start(self.syms[name], SENTINEL, count=50_000_000)
        r0 = self.uc.reg_read(self.x0) & 0xFFFFFFFF
        r1 = self.uc.reg_read(self.x0 + 1) & 0xFFFFFFFF
        sgn = lambda v: v - 2**32 if v >= 2**31 else v
        return sgn(r0), sgn(r1)

    def write_state(self, st):
        self.uc.mem_write(self.syms["h264_mb_info"], st.pack_info())
        self.uc.mem_write(self.syms["h264_mv"], st.pack_mv())
        self.uc.mem_write(self.syms["h264_ref_idx"], st.pack_ref("idx"))
        self.uc.mem_write(self.syms["h264_ref_pic"], st.pack_ref("pic"))
        self.set_word("h264_mb_w", st.mb_w)
        self.set_word("h264_mb_h", st.mb_h)

    def read_state(self, st):
        n = st.mb_w * st.mb_h
        raw = self.uc.mem_read(self.syms["h264_mv"], n * 16 * 4)
        mv = [struct.unpack_from("<hh", raw, i * 4)
              for i in range(n * 16)]
        ri = self.uc.mem_read(self.syms["h264_ref_idx"], n * 16)
        rp = self.uc.mem_read(self.syms["h264_ref_pic"], n * 16)
        info = self.uc.mem_read(self.syms["h264_mb_info"], n * 16)
        s8 = lambda v: v - 256 if v >= 128 else v
        return {
            "mv": [mv[i * 16:(i + 1) * 16] for i in range(n)],
            "ref_idx": [[s8(v) for v in ri[i * 16:(i + 1) * 16]]
                        for i in range(n)],
            "ref_pic": [[s8(v) for v in rp[i * 16:(i + 1) * 16]]
                        for i in range(n)],
            "kind": [info[i * 16] for i in range(n)],
        }


FAILURES = []


def check(label, cond, detail=""):
    print(("OK   " if cond else "FALHA") + " " + label
          + (f"  {detail}" if detail else ""))
    if not cond:
        FAILURES.append(label)


def rand_plane(rng, stride, h):
    return bytearray(rng.randrange(256) for _ in range(stride * h))


def test_deblock(vm, rng):
    scenarios = []
    # 1: intra QP28
    st = State(3, 2)
    for i in st.info:
        i.update(kind=0, qp=28, qpcb=28, qpcr=30,
                 coded_y=rng.randrange(65536), coded_c=rng.randrange(256))
    scenarios.append(("intra-qp28", st))
    # 2: intra QP51 offsets extremos + QP baixo
    st = State(2, 2)
    for k, i in enumerate(st.info):
        i.update(kind=0, qp=(51, 12, 40, 16)[k], qpcb=39, qpcr=20,
                 aoff=(6, -6, 3, 0)[k], boff=(-6, 6, 0, 2)[k])
    scenarios.append(("intra-qp51-offsets", st))
    # 3: inter misto BS0..2
    st = State(4, 3)
    for mb, i in enumerate(st.info):
        i.update(kind=rng.choice((1, 1, 2, 0)), qp=rng.choice((24, 32, 40)),
                 qpcb=rng.choice((24, 33, 39)), qpcr=rng.choice((26, 35)),
                 coded_y=rng.randrange(65536),
                 coded_c=rng.randrange(256),
                 aoff=rng.choice((-2, 0, 1)), boff=rng.choice((-1, 0, 2)))
        for blk in range(16):
            st.mv[mb][blk] = (rng.randrange(-16, 17),
                              rng.randrange(-16, 17))
            st.ref_pic[mb][blk] = rng.choice((0, 0, 1, 2))
            st.ref_idx[mb][blk] = st.ref_pic[mb][blk]
    scenarios.append(("inter-misto", st))
    # 4: disable=1
    st = State(2, 2)
    for i in st.info:
        i.update(kind=0, qp=40, disable=1)
    scenarios.append(("disable1", st))
    # 5: disable=2, duas fatias (corte vertical e horizontal)
    st = State(3, 3)
    for mb, i in enumerate(st.info):
        x, y = mb % 3, mb // 3
        i.update(kind=0, qp=36, qpcb=36, qpcr=36, disable=2,
                 slice=0 if (x < 2 and y < 2) else 1,
                 aoff=1 if x < 2 else -3, boff=0)
    scenarios.append(("disable2-fatias", st))
    # 6: 1x1, t8, PCM, indisponivel no meio
    st = State(1, 1)
    st.info[0].update(kind=0, qp=44, qpcb=40, qpcr=40, flags=3)
    scenarios.append(("1x1-t8-pcm", st))
    st = State(3, 2)
    for mb, i in enumerate(st.info):
        i.update(kind=0, qp=38, qpcb=36, qpcr=36)
    st.info[4].update(kind=3, slice=0xFFFF)
    scenarios.append(("indisponivel", st))
    # 7: aleatorio total
    for trial in range(6):
        mb_w, mb_h = rng.choice(((2, 2), (5, 3), (4, 4), (7, 2)))
        st = State(mb_w, mb_h)
        for mb, i in enumerate(st.info):
            i.update(kind=rng.choice((0, 1, 2)),
                     qp=rng.randrange(0, 52), qpcb=rng.randrange(0, 52),
                     qpcr=rng.randrange(0, 52),
                     slice=rng.choice((0, 0, 1)),
                     coded_y=rng.randrange(65536),
                     coded_c=rng.randrange(256),
                     disable=rng.choice((0, 0, 0, 2)),
                     aoff=rng.randrange(-6, 7),
                     boff=rng.randrange(-6, 7))
            for blk in range(16):
                st.mv[mb][blk] = (rng.randrange(-32, 33),
                                  rng.randrange(-32, 33))
                st.ref_pic[mb][blk] = rng.choice((0, 1, 2))
        scenarios.append((f"aleatorio{trial}-{mb_w}x{mb_h}", st))

    # 8: gradiente suave + degraus (filtro forte a serio)
    st = State(3, 2)
    for i in st.info:
        i.update(kind=0, qp=40, qpcb=38, qpcr=38)
    scenarios.append(("gradiente-forte", st))

    for label, st in scenarios:
        stride_y = st.mb_w * 16 + 8       # stride com folga
        stride_c = st.mb_w * 8 + 4
        if label == "gradiente-forte":
            planes = []
            for stride, hh, ww in ((stride_y, st.mb_h * 16, st.mb_w * 16),
                                   (stride_c, st.mb_h * 8, st.mb_w * 8),
                                   (stride_c, st.mb_h * 8, st.mb_w * 8)):
                p = bytearray(stride * hh)
                for yy in range(hh):
                    for xx in range(ww):
                        p[yy * stride + xx] = (
                            60 + xx * 2 + yy + (30 if xx >= 16 else 0)
                            + (20 if yy >= 16 else 0)) & 0xFF
                planes.append(p)
        else:
            planes = [rand_plane(rng, stride_y, st.mb_h * 16),
                      rand_plane(rng, stride_c, st.mb_h * 8),
                      rand_plane(rng, stride_c, st.mb_h * 8)]
        expected = [bytearray(p) for p in planes]
        deblock_model(expected, (stride_y, stride_c), st)
        vm.next_alloc = SCRATCH
        addrs = [vm.alloc(p) for p in planes]
        vm.set_quad("h264_cur_y", addrs[0])
        vm.set_quad("h264_cur_u", addrs[1])
        vm.set_quad("h264_cur_v", addrs[2])
        vm.set_word("h264_stride_y", stride_y)
        vm.set_word("h264_stride_c", stride_c)
        vm.write_state(st)
        r, _ = vm.call("h264_deblock_frame")
        got = [bytes(vm.uc.mem_read(a, len(p)))
               for a, p in zip(addrs, planes)]
        check(f"deblock {label}", r == 0
              and got == [bytes(e) for e in expected],
              f"r={r}")
    # dimensoes invalidas
    vm.set_word("h264_mb_w", 0)
    r, _ = vm.call("h264_deblock_frame")
    check("deblock dimensao invalida", r == -1, f"r={r}")
    # BS unitario aleatorio
    st = State(3, 3)
    for mb, i in enumerate(st.info):
        i.update(kind=rng.choice((0, 1, 2)), coded_y=rng.randrange(65536),
                 coded_c=rng.randrange(256))
        for blk in range(16):
            st.mv[mb][blk] = (rng.randrange(-20, 21),
                              rng.randrange(-20, 21))
            st.ref_pic[mb][blk] = rng.choice((0, 1))
    vm.write_state(st)
    ok = True
    for _ in range(400):
        mb_p, mb_q = rng.randrange(9), rng.randrange(9)
        blk_p, blk_q = rng.randrange(16), rng.randrange(16)
        edge, chroma = rng.randrange(2), rng.randrange(3)
        r, _ = vm.call("h264_deblock_bs", mb_p, blk_p, mb_q, blk_q,
                       edge, chroma)
        if r != bs_model(st, mb_p, blk_p, mb_q, blk_q, edge, chroma):
            ok = False
            break
    check("deblock BS unitario x400", ok)


def test_mc(vm, rng):
    w, h, stride = 64, 48, 72
    ref = rand_plane(rng, stride, h)
    vm.next_alloc = SCRATCH
    ref_addr = vm.alloc(ref)
    dst_addr = vm.alloc(bytearray(16 * 24))
    ok = True
    for fy in range(4):
        for fx in range(4):
            mv = (fx + 12, fy - 8)
            r, _ = vm.call("h264_mc_luma", dst_addr, 24, ref_addr,
                           stride, w, h, 16, 16, stack=(*mv, 16, 16))
            got = bytes(vm.uc.mem_read(dst_addr, 16 * 24))
            exp = mc_luma_model(ref, stride, w, h, 16, 16, mv, 16, 16)
            rows = b"".join(got[j * 24:j * 24 + 16] for j in range(16))
            if r != 0 or rows != exp:
                ok = False
    check("mc luma 16 posicoes quarto-pixel", ok)
    ok = True
    for mv, blk, size in [((-200, -160), (0, 0), (16, 16)),
                          ((400, 300), (48, 32), (16, 16)),
                          ((-1, -1), (0, 0), (4, 4)),
                          ((3, 2), (60, 44), (4, 4)),
                          ((-37, 51), (8, 8), (8, 4)),
                          ((19, -23), (8, 8), (4, 8)),
                          ((0, 0), (0, 0), (16, 8))]:
        r, _ = vm.call("h264_mc_luma", dst_addr, 24, ref_addr, stride,
                       w, h, blk[0], blk[1], stack=(*mv, *size))
        got = bytes(vm.uc.mem_read(dst_addr, 16 * 24))
        exp = mc_luma_model(ref, stride, w, h, blk[0], blk[1], mv, *size)
        rows = b"".join(got[j * 24:j * 24 + size[0]]
                        for j in range(size[1]))
        if r != 0 or rows != exp:
            ok = False
    check("mc luma clamp/tamanhos", ok)
    # chroma: 64 posicoes
    cw, ch, cstride = 32, 24, 40
    cref = rand_plane(rng, cstride, ch)
    vm.next_alloc = SCRATCH
    cref_addr = vm.alloc(cref)
    dst_addr = vm.alloc(bytearray(8 * 16))
    ok = True
    for fy in range(8):
        for fx in range(8):
            mv = (fx - 16, fy + 8)
            r, _ = vm.call("h264_mc_chroma", dst_addr, 16, cref_addr,
                           cstride, cw, ch, 8, 8, stack=(*mv, 8, 8))
            got = bytes(vm.uc.mem_read(dst_addr, 8 * 16))
            exp = mc_chroma_model(cref, cstride, cw, ch, 8, 8, mv, 8, 8)
            rows = b"".join(got[j * 16:j * 16 + 8] for j in range(8))
            if r != 0 or rows != exp:
                ok = False
    check("mc chroma 64 posicoes oitavo-pixel", ok)
    ok = True
    for mv, blk, size in [((-100, -90), (0, 0), (8, 8)),
                          ((200, 150), (24, 16), (8, 8)),
                          ((-3, 5), (4, 4), (2, 2))]:
        r, _ = vm.call("h264_mc_chroma", dst_addr, 16, cref_addr,
                       cstride, cw, ch, blk[0], blk[1],
                       stack=(*mv, *size))
        got = bytes(vm.uc.mem_read(dst_addr, 8 * 16))
        exp = mc_chroma_model(cref, cstride, cw, ch, blk[0], blk[1],
                              mv, *size)
        rows = b"".join(got[j * 16:j * 16 + size[0]]
                        for j in range(size[1]))
        if r != 0 or rows != exp:
            ok = False
    check("mc chroma clamp", ok)
    r, _ = vm.call("h264_mc_luma", 0, 24, ref_addr, stride, w, h, 0, 0,
                   stack=(0, 0, 16, 16))
    check("mc luma dst nulo", r == -1, f"r={r}")


def setup_neighbors(st):
    """MB (1,1) atual; vizinhos com MV/ref conhecidos."""
    for i in st.info:
        i.update(kind=1, slice=0)
    st.info[1 * st.mb_w + 1].update(kind=1, slice=0)
    # A: MB (0,1) bloco (3,0); B: MB (1,0) bloco (0,3);
    # C: MB (2,0) bloco (0,3); D: MB (0,0) bloco (3,3)
    def set_mb(x, y, blk, mv, ref):
        mb = y * st.mb_w + x
        st.mv[mb][blk] = mv
        st.ref_idx[mb][blk] = ref
        st.ref_pic[mb][blk] = ref
    set_mb(0, 1, 3, (4, 0), 1)
    set_mb(1, 0, 12, (0, 8), 1)
    set_mb(2, 0, 12, (8, 4), 1)
    set_mb(0, 0, 15, (-4, -4), 1)
    return set_mb


def test_mv_pred(vm, rng):
    st = State(4, 3)
    set_mb = setup_neighbors(st)
    vm.write_state(st)
    r = vm.call("h264_mv_pred", 1, 1, 0, 0, 4, 4, 0)
    check("mv_pred mediana (ancora 4,4)", r == (4, 4), f"{r}")
    set_mb(1, 0, 12, (7, -3), 0)       # so B com ref 0
    vm.write_state(st)
    r = vm.call("h264_mv_pred", 1, 1, 0, 0, 4, 4, 0)
    check("mv_pred ref igual unica (ancora 7,-3)", r == (7, -3), f"{r}")
    set_mb(1, 0, 12, (0, 8), 1)
    vm.write_state(st)
    r = vm.call("h264_mv_pred", 1, 1, 0, 0, 4, 2, 1)
    check("mv_pred 16x8 cima=B", r == (0, 8), f"{r}")
    # 16x8 baixo: A e o bloco (3,2) do MB esquerdo
    set_mb(0, 1, 11, (12, 2), 1)
    vm.write_state(st)
    r = vm.call("h264_mv_pred", 1, 1, 0, 2, 4, 2, 1)
    check("mv_pred 16x8 baixo=A", r == (12, 2), f"{r}")
    r = vm.call("h264_mv_pred", 1, 1, 0, 0, 2, 4, 1)
    check("mv_pred 8x16 esquerda=A", r == (4, 0), f"{r}")
    # 8x16 direita: C=(gx0+pw, gy0-1) = MB (2,0) bloco (0,3)
    set_mb(2, 0, 12, (-6, 10), 1)
    vm.write_state(st)
    r = vm.call("h264_mv_pred", 1, 1, 2, 0, 2, 4, 1)
    check("mv_pred 8x16 direita=C", r == (-6, 10), f"{r}")
    # Direcional com ref diferente do da particao NAO se
    # aplica: cai para single-ref/mediana. Vizinhos ref=1,
    # particao ref=0, B=(20,8): mediana de A(4,0) B(20,8)
    # C(-6,10) = (4,8), nao B.
    set_mb(1, 0, 12, (20, 8), 1)
    vm.write_state(st)
    r = vm.call("h264_mv_pred", 1, 1, 0, 0, 4, 2, 0)
    check("mv_pred 16x8 cima ref dif -> mediana (4,8)",
          r == (4, 8), f"{r}")
    set_mb(1, 0, 12, (0, 8), 1)
    vm.write_state(st)
    # vizinho direcional intra (ref -1): 16x8 baixo com A
    # intra e so B com a ref da particao -> predicao = B.
    st.info[1 * 4 + 0].update(kind=0)
    set_mb(1, 1, 4, (9, -7), 0)        # B da particao de baixo
    vm.write_state(st)
    r = vm.call("h264_mv_pred", 1, 1, 0, 2, 4, 2, 0)
    check("mv_pred 16x8 baixo A intra -> B (single)",
          r == (9, -7), f"{r}")
    st.info[1 * 4 + 0].update(kind=1)
    # C indisponivel (outra fatia) -> D
    st.info[2].update(slice=1)
    vm.write_state(st)
    r = vm.call("h264_mv_pred", 1, 1, 0, 0, 4, 4, 0)
    exp = mv_pred_model(st, 1, 1, 0, 0, 4, 4, 0)
    check("mv_pred C indisponivel usa D", r == exp, f"{r} vs {exp}")
    st.info[2].update(slice=0)
    # vizinho intra: A intra conta MV0/ref-1
    st.info[1 * 4 + 0].update(kind=0)
    vm.write_state(st)
    r = vm.call("h264_mv_pred", 1, 1, 0, 0, 4, 4, 0)
    exp = mv_pred_model(st, 1, 1, 0, 0, 4, 4, 0)
    check("mv_pred vizinho intra", r == exp, f"{r} vs {exp}")
    st.info[1 * 4 + 0].update(kind=1)
    # canto superior esquerdo: B/C indisponiveis -> B=C=A(indisp)
    vm.write_state(st)
    r = vm.call("h264_mv_pred", 0, 0, 0, 0, 4, 4, 0)
    check("mv_pred canto (0,0)", r == (0, 0), f"{r}")
    # primeira linha, MB (1,0): B/C indisponiveis -> pred=A
    set_mb(0, 0, 3, (9, -5), 1)
    vm.write_state(st)
    r = vm.call("h264_mv_pred", 1, 0, 0, 0, 4, 4, 0)
    check("mv_pred B/C indisp -> A (ancora 9,-5)", r == (9, -5), f"{r}")
    # aleatorio contra modelo
    ok = True
    for _ in range(200):
        st = State(4, 3)
        for mb, i in enumerate(st.info):
            i.update(kind=rng.choice((0, 1, 2)),
                     slice=rng.choice((0, 0, 1)))
            for blk in range(16):
                st.mv[mb][blk] = (rng.randrange(-40, 41),
                                  rng.randrange(-40, 41))
                st.ref_idx[mb][blk] = rng.choice((0, 1, 2))
        mb_x, mb_y = rng.randrange(4), rng.randrange(3)
        st.info[mb_y * 4 + mb_x].update(slice=0)
        px, py = rng.choice(((0, 0), (2, 0), (0, 2), (2, 2), (1, 1)))
        pw, ph = rng.choice(((4, 4), (4, 2), (2, 4), (2, 2), (1, 1),
                             (2, 1), (1, 2)))
        if px + pw > 4 or py + ph > 4:
            continue
        ref = rng.choice((0, 1))
        vm.write_state(st)
        r = vm.call("h264_mv_pred", mb_x, mb_y, px, py, pw, ph, ref)
        if r != mv_pred_model(st, mb_x, mb_y, px, py, pw, ph, ref):
            ok = False
            break
    check("mv_pred aleatorio x200", ok)
    # P_Skip
    st = State(4, 3)
    set_mb = setup_neighbors(st)
    vm.write_state(st)
    r = vm.call("h264_skip_mv", 1, 1)
    exp = skip_mv_model(st, 1, 1)
    check("skip_mv mediana", r == exp, f"{r} vs {exp}")
    set_mb(0, 1, 3, (0, 0), 0)         # A ref0 MV0 -> zero
    vm.write_state(st)
    r = vm.call("h264_skip_mv", 1, 1)
    check("skip_mv A ref0/mv0 -> 0", r == (0, 0), f"{r}")
    set_mb(0, 1, 3, (4, 0), 1)
    set_mb(1, 0, 12, (0, 0), 0)        # B ref0 MV0 -> zero
    vm.write_state(st)
    r = vm.call("h264_skip_mv", 1, 1)
    check("skip_mv B ref0/mv0 -> 0", r == (0, 0), f"{r}")
    r = vm.call("h264_skip_mv", 0, 1)
    check("skip_mv sem vizinho esquerdo -> 0", r == (0, 0), f"{r}")


def test_inter_mb(vm, rng):
    mb_w, mb_h = 3, 2
    stride_y, stride_c = mb_w * 16, mb_w * 8
    refs = []
    for _ in range(2):
        refs.append([rand_plane(rng, stride_y, mb_h * 16),
                     rand_plane(rng, stride_c, mb_h * 8),
                     rand_plane(rng, stride_c, mb_h * 8)])
    ref_pic_id = [10, 11]

    def run(label, mb_type, descs):
        st = State(mb_w, mb_h)
        set_mb = setup_neighbors(st)
        # vizinhos extra para sub-particoes
        for mb in range(mb_w * mb_h):
            for blk in range(16):
                if st.mv[mb][blk] == (0, 0):
                    st.mv[mb][blk] = (rng.randrange(-8, 9),
                                      rng.randrange(-8, 9))
                    st.ref_idx[mb][blk] = rng.choice((0, 1))
                    st.ref_pic[mb][blk] = ref_pic_id[st.ref_idx[mb][blk]]
        cur = [bytearray(stride_y * mb_h * 16),
               bytearray(stride_c * mb_h * 8),
               bytearray(stride_c * mb_h * 8)]
        exp_cur = [bytearray(c) for c in cur]
        exp_st = State(mb_w, mb_h)
        exp_st.info = [dict(i) for i in st.info]
        exp_st.mv = [list(m) for m in st.mv]
        exp_st.ref_idx = [list(m) for m in st.ref_idx]
        exp_st.ref_pic = [list(m) for m in st.ref_pic]
        inter_mb_model(exp_cur, (stride_y, stride_c), refs, exp_st,
                       1, 1, mb_type, descs, ref_pic_id)
        vm.next_alloc = SCRATCH
        cur_addr = [vm.alloc(c) for c in cur]
        ref_addr = [[vm.alloc(p) for p in r] for r in refs]
        desc_bytes = b"".join(
            struct.pack("<hhbbBx", d["mvd"][0], d["mvd"][1], d["ref"],
                        d["pic"], d.get("sub", 0)) for d in descs)
        desc_addr = vm.alloc(desc_bytes)
        for i, name in enumerate(("h264_cur_y", "h264_cur_u",
                                  "h264_cur_v")):
            vm.set_quad(name, cur_addr[i])
        for ri in range(2):
            for i, name in enumerate(("h264_ref_y", "h264_ref_u",
                                      "h264_ref_v")):
                vm.set_quad(name, ref_addr[ri][i], ri)
            vm.uc.mem_write(vm.syms["h264_ref_pic_id"] + ri * 4,
                            struct.pack("<i", ref_pic_id[ri]))
        vm.set_word("h264_stride_y", stride_y)
        vm.set_word("h264_stride_c", stride_c)
        vm.write_state(st)
        if mb_type == 5:
            r, _ = vm.call("h264_inter_skip", 1, 1)
        else:
            r, _ = vm.call("h264_inter_mb", 1, 1, mb_type, desc_addr)
        got = [bytes(vm.uc.mem_read(a, len(c)))
               for a, c in zip(cur_addr, cur)]
        state = vm.read_state(st)
        mb = 1 * mb_w + 1
        ok = (r == 0 and got == [bytes(e) for e in exp_cur]
              and state["mv"][mb] == exp_st.mv[mb]
              and state["ref_idx"][mb] == exp_st.ref_idx[mb]
              and state["ref_pic"][mb] == exp_st.ref_pic[mb]
              and state["kind"][mb] == exp_st.info[mb]["kind"])
        check(f"inter_mb {label}", ok, f"r={r}")

    def d(mvd, ref=0, sub=0):
        return dict(mvd=mvd, ref=ref, pic=ref_pic_id[ref], sub=sub)

    run("16x16", 0, [d((3, -5), 1)])
    run("16x8", 1, [d((2, 2), 0), d((-7, 1), 1)])
    run("8x16", 2, [d((0, 9), 1), d((5, -3), 0)])
    run("8x8 sub 8x8", 3, [d((1, 1), 0, 0), d((2, -2), 1, 0),
                            d((-3, 4), 1, 0), d((6, 6), 0, 0)])
    run("8x8 sub misto 4x4/4x8/8x4/8x8", 3,
        [d((1, 0), 0, 3), d((0, 1), 0), d((-1, 0), 0), d((0, -1), 0),
         d((3, 3), 1, 2), d((-2, 2), 1),
         d((4, -4), 0, 1), d((-4, 4), 0),
         d((7, -7), 1, 0)])
    run("P_8x8ref0", 4, [d((2, 2), 1, 3), d((1, 1), 1), d((0, 0), 1),
                         d((-1, -1), 1), d((3, 0), 1, 0),
                         d((0, 3), 1, 0), d((-3, 0), 1, 0)])
    run("P_Skip", 5, [])
    # erros
    r, _ = vm.call("h264_inter_mb", 1, 1, 9, SCRATCH)
    check("inter_mb tipo invalido", r == -1, f"r={r}")
    bad = vm.alloc(struct.pack("<hhbbBx", 0, 0, 9, 0, 0))
    r, _ = vm.call("h264_inter_mb", 1, 1, 0, bad)
    check("inter_mb ref invalida", r == -2, f"r={r}")
    r, _ = vm.call("h264_inter_mb", 9, 1, 0, bad)
    check("inter_mb mb fora", r == -1, f"r={r}")


def main():
    rng = random.Random(20270101)
    tmp = tempfile.mkdtemp(prefix="pios-h264b-")
    data, syms = build(tmp)
    print(f"binario de teste: {len(data)} bytes")
    vm = VM(data, syms)
    test_deblock(vm, rng)
    test_mc(vm, rng)
    test_mv_pred(vm, rng)
    test_inter_mb(vm, rng)
    if FAILURES:
        print(f"\n{len(FAILURES)} FALHA(S): {FAILURES}")
        return 1
    print("\nTUDO OK (frente B isolada, byte a byte vs modelo)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
