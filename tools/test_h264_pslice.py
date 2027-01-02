#!/usr/bin/env python3
"""Prova isolada da Frente B2 do H.264 (h264_pslice.S:
sintaxe de fatia P) com h264_inter.S/h264_deblock.S reais
(frente B) e stubs do nucleo (frente A) que reproduzem o
contrato de h264-abi.md seccao B2: leitor de bits, QP,
finish_mb_info, parse/add residual (regista cbp/chamadas,
mascaras predefinidas, soma constante opcional) e
decode_intra_mb (regista o tipo, nao consome bits - a
sintaxe intra e da frente A).

Casos: P_Skip (todos, mediana com vizinhos), 16x16 com
ref_idx te(v) num_ref=2 e ue(v) num_ref=3, 16x8/8x16,
P_8x8 com sub-tipos mistos, P_8x8ref0, cbp me(v) tabela
inter, mb_qp_delta (incl. wrap mod 52), intra em fatia P
(desvio +5), lista de referencias a partir do DPB
(ref_slots/frames_base) com ref_pic_list_modification
curto prazo (incl. wrap de frame_num), fatia com
first_mb>0, e erros claros (mb_type/sub/cbp/qp_delta/
ref_idx/mvd fora da norma, num_ref>4, sem referencias,
MMCO, longo prazo, truncado). Pixels/MV/ref comparados
contra o modelo Python da frente B
(tools/test_h264_frente_b.py) onde aplicavel.

A prova GOP bit a bit contra o ffmpeg precisa do nucleo
completo ligado (h264.S + inter + deblock + pslice); ver
tools/test_h264.py (frente C) e a seccao B2 da ABI.

Uso: python3 tools/test_h264_pslice.py
Requer: clang, ld.lld, unicorn.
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

sys.path.insert(0, os.path.join(ROOT, "tools"))
import test_h264_frente_b as fb  # modelo da norma (frente B)

BASE = 0x100000
MEM = 24 * 1024 * 1024
SCRATCH = BASE + 12 * 1024 * 1024
FRAME_SLOT = 1382400

STUBS = r"""
.section .text,"ax",@progbits
.globl h264_bs_bit,h264_bs_ue,h264_bs_se,h264_bs_more_rbsp
.globl h264_set_mb_qp,h264_finish_mb_info
.globl h264_parse_residual,h264_add_residual_luma
.globl h264_add_residual_chroma,h264_decode_intra_mb
.macro SGV r, v
    adrp x16, \v
    add x16, x16, :lo12:\v
    ldr \r, [x16]
.endm
.macro SSV v, r
    adrp x16, \v
    add x16, x16, :lo12:\v
    str \r, [x16]
.endm
.macro SGP r, v
    adrp \r, \v
    add \r, \r, :lo12:\v
.endm
h264_bs_bit:
    SGV w0, h264_bs_pos
    SGV x1, h264_bs_len
    lsl x1, x1, #3
    cmp x0, x1
    b.ge 9f
    SGV x2, h264_bs_ptr
    lsr w3, w0, #3
    ldrb w3, [x2, w3, uxtw]
    and w4, w0, #7
    mov w5, #7
    sub w4, w5, w4
    lsr w3, w3, w4
    and w3, w3, #1
    add w0, w0, #1
    SSV h264_bs_pos, w0
    mov w0, w3
    ret
9:  mov w0, #1
    SSV h264_bs_err, w0
    mov w0, #0
    ret
h264_bs_u:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov w19, w0
    mov w20, #0
1:  cbz w19, 2f
    bl h264_bs_bit
    lsl w20, w20, #1
    orr w20, w20, w0
    sub w19, w19, #1
    b 1b
2:  mov w0, w20
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
h264_bs_ue:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov w19, #0
1:  bl h264_bs_bit
    cbnz w0, 2f
    add w19, w19, #1
    cmp w19, #31
    b.le 1b
    mov w0, #1
    SSV h264_bs_err, w0
    mov w0, #0
    b 3f
2:  mov w0, w19
    bl h264_bs_u
    mov w1, #1
    lsl w1, w1, w19
    sub w1, w1, #1
    add w0, w0, w1
3:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
h264_bs_se:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl h264_bs_ue
    tst w0, #1
    b.eq 1f
    add w0, w0, #1
    lsr w0, w0, #1
    b 2f
1:  lsr w0, w0, #1
    neg w0, w0
2:  ldp x29, x30, [sp], #16
    ret
h264_bs_more_rbsp:
    SGV w0, h264_bs_pos
    SGV w1, h264_bs_trailing
    cmp w0, w1
    cset w0, lt
    ret
h264_set_mb_qp:
    SSV h264_mb_qp_cur, w0
    SSV h264_qp_cb_cur, w0
    SSV h264_qp_cr_cur, w0
    ret
h264_finish_mb_info:
    SGV w1, h264_cur_mb
    SGP x2, h264_mb_info
    add x2, x2, x1, lsl #4
    strb w0, [x2]
    SGV w3, h264_mb_qp_cur
    strb w3, [x2, #1]
    SGV w3, h264_qp_cb_cur
    strb w3, [x2, #2]
    SGV w3, h264_qp_cr_cur
    strb w3, [x2, #3]
    SGV w3, h264_cur_slice_id
    strh w3, [x2, #4]
    SGV w3, h264_cur_luma_coeff_mask
    strh w3, [x2, #6]
    SGV w3, h264_cur_chroma_coeff_mask
    strb w3, [x2, #8]
    SGV w3, h264_disable_deblock
    strb w3, [x2, #9]
    SGV w3, h264_alpha_off
    strb w3, [x2, #10]
    SGV w3, h264_beta_off
    strb w3, [x2, #11]
    SGV w3, h264_cur_mb_flags
    strb w3, [x2, #12]
    strb wzr, [x2, #13]
    strh wzr, [x2, #14]
    SGP x2, h264_mb_decoded
    mov w3, #1
    strb w3, [x2, w1, uxtw]
    ret
// parse_residual stub: regista cbp, zera nnz do MB, poe
// mascaras predefinidas (stub_mask_*), devolve 0.
h264_parse_residual:
    SSV stub_res_cbp, w0
    SSV stub_res_intra16, w1
    SGV w0, stub_res_calls
    add w0, w0, #1
    SSV stub_res_calls, w0
    SGV w0, h264_cur_mb
    mov w1, #24
    mul w0, w0, w1
    SGP x1, h264_nnz
    add x1, x1, x0
    mov w2, #24
1:  strb wzr, [x1], #1
    subs w2, w2, #1
    b.ne 1b
    SGV w0, stub_mask_luma
    SSV h264_cur_luma_coeff_mask, w0
    SGV w0, stub_mask_chroma
    SSV h264_cur_chroma_coeff_mask, w0
    mov w0, #0
    ret
// add_residual stubs: registam; somam stub_add_const ao
// bloco luma do MB atual (prova ordem MC -> residuo).
h264_add_residual_luma:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    SGV w0, stub_add_luma_calls
    add w0, w0, #1
    SSV stub_add_luma_calls, w0
    SGV w9, stub_add_const
    cbz w9, 9f
    SGV x0, h264_cur_y
    SGV w1, h264_cur_mb_y
    lsl w1, w1, #4
    SGV w2, h264_stride_y
    madd x0, x1, x2, x0
    SGV w1, h264_cur_mb_x
    add x0, x0, x1, lsl #4
    mov w3, #0
1:  cmp w3, #16
    b.ge 9f
    mov w4, #0
2:  cmp w4, #16
    b.ge 3f
    madd x5, x3, x2, x4
    ldrb w6, [x0, x5]
    add w6, w6, w9
    cmp w6, #255
    mov w7, #255
    csel w6, w7, w6, gt
    strb w6, [x0, x5]
    add w4, w4, #1
    b 2b
3:  add w3, w3, #1
    b 1b
9:  ldp x29, x30, [sp], #16
    ret
h264_add_residual_chroma:
    SGV w0, stub_add_chroma_calls
    add w0, w0, #1
    SSV stub_add_chroma_calls, w0
    ret
// decode_intra_mb stub: regista tipo, preenche luma do MB
// com 0xA0+tipo, QP=QPprev, finish tipo 0. Sem bits.
h264_decode_intra_mb:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov w19, w0
    SSV stub_intra_type, w0
    SGV w0, stub_intra_calls
    add w0, w0, #1
    SSV stub_intra_calls, w0
    SGV w0, h264_qp_prev
    bl h264_set_mb_qp
    mov w0, #0
    SSV h264_cur_mb_flags, w0
    SSV h264_cur_luma_coeff_mask, w0
    SSV h264_cur_chroma_coeff_mask, w0
    SGV x0, h264_cur_y
    SGV w1, h264_cur_mb_y
    lsl w1, w1, #4
    SGV w2, h264_stride_y
    madd x0, x1, x2, x0
    SGV w1, h264_cur_mb_x
    add x0, x0, x1, lsl #4
    add w20, w19, #0xA0
    mov w3, #0
1:  cmp w3, #16
    b.ge 4f
    mov w4, #0
2:  cmp w4, #16
    b.ge 3f
    madd x5, x3, x2, x4
    strb w20, [x0, x5]
    add w4, w4, #1
    b 2b
3:  add w3, w3, #1
    b 1b
4:  SGP x9, h264_mb_intra_kind
    SGV w1, h264_cur_mb
    strb wzr, [x9, w1, uxtw]
    mov w0, #0
    bl h264_finish_mb_info
    mov w0, #0
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

.section .bss,"aw",@nobits
.align 3
.globl h264_cur_y,h264_cur_u,h264_cur_v
.globl h264_mb_w,h264_mb_h,h264_stride_y,h264_stride_c
.globl h264_total_mbs,h264_first_mb,h264_cur_mb
.globl h264_cur_mb_x,h264_cur_mb_y,h264_qp_prev
.globl h264_mb_qp_cur,h264_qp_cb_cur,h264_qp_cr_cur
.globl h264_cur_slice_id,h264_disable_deblock
.globl h264_alpha_off,h264_beta_off,h264_cur_mb_flags,h264_mb_type_cur
.globl h264_cur_luma_coeff_mask,h264_cur_chroma_coeff_mask
.globl h264_mb_intra_kind,h264_mb_decoded,h264_nnz
.globl h264_bs_ptr,h264_bs_len,h264_bs_pos,h264_bs_err
.globl h264_bs_trailing,h264_num_ref_l0_active
.globl h264_ref_count,h264_ref_slots,h264_slot_frame_num
.globl h264_frames_base,h264_frame_num,h264_max_frame_num
.globl h264_refmod_count,h264_refmod_ops,h264_mmco_count
.globl stub_intra_type,stub_intra_calls,stub_res_cbp
.globl stub_res_intra16,stub_res_calls
.globl stub_add_luma_calls,stub_add_chroma_calls
.globl stub_mask_luma,stub_mask_chroma,stub_add_const
.globl h264_weighted_pred,h264_wpred_denom_luma
.globl h264_wpred_denom_chroma,h264_wpred_luma_w
.globl h264_wpred_luma_o,h264_wpred_chroma_w
.globl h264_wpred_chroma_o,h264_mb_is_inter
h264_cur_y: .space 8
h264_cur_u: .space 8
h264_cur_v: .space 8
h264_bs_ptr: .space 8
h264_bs_len: .space 8
h264_mb_w: .space 4
h264_mb_h: .space 4
h264_stride_y: .space 4
h264_stride_c: .space 4
h264_total_mbs: .space 4
h264_first_mb: .space 4
h264_cur_mb: .space 4
h264_cur_mb_x: .space 4
h264_cur_mb_y: .space 4
h264_qp_prev: .space 4
h264_mb_qp_cur: .space 4
h264_qp_cb_cur: .space 4
h264_qp_cr_cur: .space 4
h264_cur_slice_id: .space 4
h264_disable_deblock: .space 4
h264_alpha_off: .space 4
h264_beta_off: .space 4
h264_cur_mb_flags: .space 4
h264_mb_type_cur: .space 4
h264_cur_luma_coeff_mask: .space 4
h264_cur_chroma_coeff_mask: .space 4
h264_bs_pos: .space 4
h264_bs_err: .space 4
h264_bs_trailing: .space 4
h264_num_ref_l0_active: .space 4
h264_ref_count: .space 4
h264_frame_num: .space 4
h264_max_frame_num: .space 4
h264_refmod_count: .space 4
h264_mmco_count: .space 4
h264_ref_slots: .space 16
h264_slot_frame_num: .space 20
h264_refmod_ops: .space 32*8
h264_weighted_pred: .space 4
h264_wpred_denom_luma: .space 4
h264_wpred_denom_chroma: .space 4
h264_mb_is_inter: .space 4
h264_wpred_luma_w: .space 4*4
h264_wpred_luma_o: .space 4*4
h264_wpred_chroma_w: .space 4*2*4
h264_wpred_chroma_o: .space 4*2*4
stub_intra_type: .space 4
stub_intra_calls: .space 4
stub_res_cbp: .space 4
stub_res_intra16: .space 4
stub_res_calls: .space 4
stub_add_luma_calls: .space 4
stub_add_chroma_calls: .space 4
stub_mask_luma: .space 4
stub_mask_chroma: .space 4
stub_add_const: .space 4
h264_mb_intra_kind: .space 3600
h264_mb_decoded: .space 3600
h264_nnz: .space 3600*24
.align 4
h264_frames_base: .space 5*1382400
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

CBP_INTER = [0, 16, 1, 2, 4, 8, 32, 3, 5, 10, 12, 15, 47, 7, 11,
             13, 14, 6, 9, 31, 35, 37, 42, 44, 33, 34, 36, 40,
             39, 43, 45, 46, 17, 18, 20, 24, 19, 21, 26, 28,
             23, 27, 29, 30, 22, 25, 38, 41]
FAILURES = []
PASSES = [0]


def check(cond, msg):
    if cond:
        PASSES[0] += 1
    else:
        FAILURES.append(msg)
        print("FALHA:", msg)


class BW:
    """Escritor de bits CAVLC (ue/se/te/me) + trailing."""

    def __init__(self):
        self.bits = []

    def u(self, v, n):
        for i in range(n - 1, -1, -1):
            self.bits.append((v >> i) & 1)
        return self

    def ue(self, v):
        n = (v + 1).bit_length() - 1
        self.bits += [0] * n
        return self.u(v + 1, n + 1)

    def se(self, v):
        return self.ue(2 * v - 1 if v > 0 else -2 * v)

    def ref(self, r, num_ref):
        if num_ref == 1:
            return self
        if num_ref == 2:
            self.bits.append(1 - r)
            return self
        return self.ue(r)

    def cbp(self, cbp):
        return self.ue(CBP_INTER.index(cbp))

    def bytes(self, trailing=True):
        bits = list(self.bits)
        if trailing:
            bits.append(1)
        while len(bits) % 8:
            bits.append(0)
        out = bytearray()
        for i in range(0, len(bits), 8):
            b = 0
            for bit in bits[i:i + 8]:
                b = (b << 1) | bit
            out.append(b)
        return bytes(out)


def pattern(w, h, seed):
    return bytes(((x * 3 + y * 5 + seed * 37) & 0xFF)
                 for y in range(h) for x in range(w))


def build(tmp):
    with open(os.path.join(tmp, "stubs.S"), "w") as f:
        f.write(STUBS)
    with open(os.path.join(tmp, "link.ld"), "w") as f:
        f.write(LINKER)
    objs = []
    for src in ("h264_pslice.S", "h264_inter.S", "h264_deblock.S"):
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


class Case:
    """Uma fatia P isolada: VM fresca, DPB e bitstream."""

    def __init__(self, data, syms, mb_w, mb_h, ref_slots,
                 num_ref=1, qp=28, first_mb=0, slice_id=7,
                 frame_num=5, slot_fn=None, max_fn=16,
                 refmod=(), mmco=0, disable=0, aoff=0, boff=0,
                 mask_luma=0, mask_chroma=0, add_const=0):
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        from unicorn.arm64_const import (UC_ARM64_REG_SP,
                                         UC_ARM64_REG_LR,
                                         UC_ARM64_REG_X0)
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, data)
        self.syms = syms
        self.sp_reg, self.lr_reg = UC_ARM64_REG_SP, UC_ARM64_REG_LR
        self.x0_reg = UC_ARM64_REG_X0
        self.mb_w, self.mb_h = mb_w, mb_h
        self.sy, self.sc = mb_w * 16, mb_w * 8
        self.next_alloc = SCRATCH
        # planos atuais (sentinela 0xEE)
        self.cur = [self.alloc(bytes([0xEE]) * (self.sy * mb_h * 16)),
                    self.alloc(bytes([0xEE]) * (self.sc * mb_h * 8)),
                    self.alloc(bytes([0xEE]) * (self.sc * mb_h * 8))]
        for name, addr in zip(("h264_cur_y", "h264_cur_u",
                               "h264_cur_v"), self.cur):
            self.set_quad(name, addr)
        # referencias nos slots do DPB (padrao por slot)
        self.ref_planes = {}
        for slot in ref_slots:
            planes = [pattern(self.sy, mb_h * 16, slot + 1),
                      pattern(self.sc, mb_h * 8, slot + 11),
                      pattern(self.sc, mb_h * 8, slot + 21)]
            self.ref_planes[slot] = planes
            base = syms["h264_frames_base"] + slot * FRAME_SLOT
            self.uc.mem_write(base, planes[0])
            self.uc.mem_write(base + self.sy * mb_h * 16, planes[1])
            self.uc.mem_write(base + self.sy * mb_h * 16
                              + self.sc * mb_h * 8, planes[2])
        for name, val in (
                ("h264_mb_w", mb_w), ("h264_mb_h", mb_h),
                ("h264_stride_y", self.sy), ("h264_stride_c", self.sc),
                ("h264_total_mbs", mb_w * mb_h),
                ("h264_first_mb", first_mb), ("h264_qp_prev", qp),
                ("h264_cur_slice_id", slice_id),
                ("h264_disable_deblock", disable),
                ("h264_alpha_off", aoff), ("h264_beta_off", boff),
                ("h264_num_ref_l0_active", num_ref),
                ("h264_ref_count", len(ref_slots)),
                ("h264_frame_num", frame_num),
                ("h264_max_frame_num", max_fn),
                ("h264_refmod_count", len(refmod)),
                ("h264_mmco_count", mmco),
                ("stub_intra_type", -1), ("stub_intra_calls", 0),
                ("stub_res_cbp", -1), ("stub_res_calls", 0),
                ("stub_add_luma_calls", 0),
                ("stub_add_chroma_calls", 0),
                ("stub_mask_luma", mask_luma),
                ("stub_mask_chroma", mask_chroma),
                ("stub_add_const", add_const)):
            self.set_word(name, val)
        for i, slot in enumerate(ref_slots):
            self.set_word("h264_ref_slots", slot, i)
            fn = (slot_fn or {}).get(slot, frame_num - 1 - i)
            self.set_word("h264_slot_frame_num", fn, slot)
        for i, (idc, v) in enumerate(refmod):
            self.set_word("h264_refmod_ops", idc, 2 * i)
            self.set_word("h264_refmod_ops", v, 2 * i + 1)
        # mb_info indisponivel, mv/ref sentinela
        n = mb_w * mb_h
        info = bytearray()
        for _ in range(n):
            info += struct.pack("<BBBBHHBBbbB3x", 3, 0, 0, 0,
                                0xFFFF, 0, 0, 0, 0, 0, 0)
        self.uc.mem_write(syms["h264_mb_info"], bytes(info))
        self.uc.mem_write(syms["h264_mv"],
                          b"\x11\x11" * (n * 32))
        self.uc.mem_write(syms["h264_ref_idx"], b"\x7f" * (n * 16))
        self.uc.mem_write(syms["h264_ref_pic"], b"\x7f" * (n * 16))
        self.uc.mem_write(syms["h264_mb_intra_kind"], b"\x7f" * n)

    def alloc(self, data):
        addr = self.next_alloc
        self.uc.mem_write(addr, bytes(data))
        self.next_alloc += (len(data) + 15) & ~15
        return addr

    def set_word(self, name, val, idx=0):
        self.uc.mem_write(self.syms[name] + idx * 4,
                          struct.pack("<i", val))

    def set_quad(self, name, val, idx=0):
        self.uc.mem_write(self.syms[name] + idx * 8,
                          struct.pack("<Q", val))

    def get_word(self, name, idx=0):
        return struct.unpack(
            "<i", self.uc.mem_read(self.syms[name] + idx * 4, 4))[0]

    def get_quad(self, name, idx=0):
        return struct.unpack(
            "<Q", self.uc.mem_read(self.syms[name] + idx * 8, 8))[0]

    def run(self, bs_bytes):
        addr = self.alloc(bs_bytes)
        # posicao do bit de paragem (ultimo bit a 1)
        trailing = 0
        for i in range(len(bs_bytes) * 8 - 1, -1, -1):
            if (bs_bytes[i // 8] >> (7 - i % 8)) & 1:
                trailing = i
                break
        self.set_quad("h264_bs_ptr", addr)
        self.set_quad("h264_bs_len", len(bs_bytes))
        self.set_word("h264_bs_pos", 0)
        self.set_word("h264_bs_err", 0)
        self.set_word("h264_bs_trailing", trailing)
        sp = BASE + MEM - 0x10000
        self.uc.reg_write(self.sp_reg, sp)
        self.uc.reg_write(self.lr_reg, BASE + MEM - 0x1000)
        self.uc.emu_start(self.syms["h264_decode_p_slice"],
                          BASE + MEM - 0x1000, count=2000000)
        return struct.unpack(
            "<i", struct.pack("<I",
                              self.uc.reg_read(self.x0_reg)
                              & 0xFFFFFFFF))[0]

    def info(self, mb):
        raw = self.uc.mem_read(self.syms["h264_mb_info"] + mb * 16, 16)
        t, qp, qpcb, qpcr, sl, my, mc, dis, ao, bo, fl = \
            struct.unpack("<BBBBHHBBbbB", raw[:13])
        return dict(tipo=t, qp=qp, qpcb=qpcb, qpcr=qpcr, slice=sl,
                    mask_y=my, mask_c=mc, disable=dis, aoff=ao,
                    boff=bo, flags=fl)

    def mv(self, mb, blk):
        raw = self.uc.mem_read(
            self.syms["h264_mv"] + (mb * 16 + blk) * 4, 4)
        return struct.unpack("<hh", raw)

    def ref_idx(self, mb, blk):
        v = self.uc.mem_read(
            self.syms["h264_ref_idx"] + mb * 16 + blk, 1)[0]
        return v - 256 if v > 127 else v

    def ref_pic(self, mb, blk):
        v = self.uc.mem_read(
            self.syms["h264_ref_pic"] + mb * 16 + blk, 1)[0]
        return v - 256 if v > 127 else v

    def kind(self, mb):
        return self.uc.mem_read(
            self.syms["h264_mb_intra_kind"] + mb, 1)[0]

    def cur_plane(self, i):
        size = (self.sy * self.mb_h * 16 if i == 0
                else self.sc * self.mb_h * 8)
        return bytes(self.uc.mem_read(self.cur[i], size))


def model_cur(case, ref_slots_ordered, mb_specs):
    """Cur esperado via modelo frente B. mb_specs: lista de
    (mb_x, mb_y, tipo_inter, descs) em ordem de descodificacao;
    descs dicts mvd/ref/pic/sub. Devolve (planos, state)."""
    st = fb.State(case.mb_w, case.mb_h)
    for i in range(case.mb_w * case.mb_h):
        st.info[i]["slice"] = 7
    cur = [bytearray([0xEE]) * (case.sy * case.mb_h * 16),
           bytearray([0xEE]) * (case.sc * case.mb_h * 8),
           bytearray([0xEE]) * (case.sc * case.mb_h * 8)]
    refs = [case.ref_planes[s] for s in ref_slots_ordered]
    pic_ids = list(ref_slots_ordered)
    for (mb_x, mb_y, tipo, descs) in mb_specs:
        d = [dict(mvd=x["mvd"], ref=x["ref"], pic=x["pic"],
                  sub=x.get("sub", 0)) for x in descs]
        fb.inter_mb_model(cur, (case.sy, case.sc), refs, st,
                          mb_x, mb_y, tipo, d, pic_ids)
    return [bytes(c) for c in cur], st


def check_cur(case, expected, msg):
    for i in range(3):
        check(case.cur_plane(i) == expected[i],
              f"{msg}: plano {i} difere do modelo")


# ---------------- prova GOP contra ffmpeg ----------------
def build_full(tmp):
    """Nucleo completo; devolve (dados, simbolos, stub_max_fn)."""
    with open(os.path.join(tmp, "link.ld"), "w") as f:
        f.write(LINKER)
    objs = []
    for src in ("h264.S", "h264_pslice.S", "h264_inter.S",
                "h264_deblock.S"):
        obj = os.path.join(tmp, "full-" + src + ".o")
        subprocess.run(["clang", "--target=aarch64-none-elf", "-c",
                        os.path.join(ROOT, src), "-o", obj],
                       cwd=ROOT, check=True)
        objs.append(obj)
    stub_max = False
    for _ in range(2):
        elf = os.path.join(tmp, "full.elf")
        r = subprocess.run(
            ["ld.lld", "--allow-multiple-definition", "-T",
             os.path.join(tmp, "link.ld"), "-o", elf] + objs,
            capture_output=True, text=True)
        if r.returncode == 0:
            break
        if "h264_max_frame_num" in r.stderr and not stub_max:
            stub_max = True
            src = os.path.join(tmp, "stubmax.S")
            with open(src, "w") as f:
                f.write('.section .bss,"aw",@nobits\n'
                        ".globl h264_max_frame_num\n"
                        "h264_max_frame_num: .space 4\n")
            obj = os.path.join(tmp, "stubmax.o")
            subprocess.run(["clang", "--target=aarch64-none-elf",
                            "-c", src, "-o", obj], check=True)
            objs.append(obj)
            continue
        raise RuntimeError("ld.lld nucleo completo:\n" + r.stderr)
    binary = os.path.join(tmp, "full.bin")
    subprocess.run(["ld.lld", "--allow-multiple-definition",
                    "--oformat=binary", "-T",
                    os.path.join(tmp, "link.ld"), "-o", binary]
                   + objs, check=True)
    syms = {}
    out = subprocess.run(["nm", elf], capture_output=True, text=True,
                         check=True).stdout
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 3:
            syms[parts[2]] = int(parts[0], 16)
    with open(binary, "rb") as f:
        return f.read(), syms, stub_max


def sps_max_frame_num(data):
    import test_h264 as th
    for _s, _e, tipo, nal in th.split_nals(data):
        if tipo == 7:
            b = th.BitReader(th._rbsp(nal))
            b.u(24)                 # profile/compat/level
            b.ue()                  # sps_id
            return 1 << (b.ue() + 4)
    return 16


def test_gop(tmp):
    import test_h264 as th
    from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
    from unicorn.arm64_const import (UC_ARM64_REG_SP,
                                     UC_ARM64_REG_LR,
                                     UC_ARM64_REG_X0,
                                     UC_ARM64_REG_X1,
                                     UC_ARM64_REG_X2,
                                     UC_ARM64_REG_X3,
                                     UC_ARM64_REG_X4,
                                     UC_ARM64_REG_X5,
                                     UC_ARM64_REG_X6)
    data, syms, stub_max = build_full(tmp)
    print(f"nucleo completo: {len(data)} bytes, "
          f"stub h264_max_frame_num={stub_max}")
    # GOPs cujo IDR a frente A ja descodifica bit a bit;
    # testsrc2/movimento fica para a matriz da frente C
    # (IDR intra incompleto/divergente fora da B2, ver ABI).
    cases = [
        ("p-skip-320x240", "color", (320, 240), 15,
         ["-g", "25", "-qp", "28"], th.BASE_X264 + ":ref=1"),
        ("fade-320x240", "fade", (320, 240), 30,
         ["-g", "25", "-qp", "28"], th.BASE_X264 + ":ref=2"),
        ("fade-ref4-qp18", "fade", (320, 240), 30,
         ["-g", "25", "-qp", "18"], th.BASE_X264 + ":ref=4"),
        ("fade-intra-refresh", "fade", (320, 240), 30,
         ["-g", "250", "-qp", "28"],
         th.BASE_X264 + ":ref=2:intra-refresh=1"),
    ]
    mem = 64 * 1024 * 1024
    inp = BASE + 40 * 1024 * 1024
    for nome, fonte, (w, h), frames, args, x264 in cases:
        path = th.encode(tmp, nome, th._src(fonte, w, h), frames,
                         args, x264)
        with open(path, "rb") as f:
            fluxo = f.read()
        ref, dims = th.framemd5(path)
        uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        uc.mem_map(BASE, mem)
        uc.mem_write(BASE, data)
        if stub_max:
            uc.mem_write(syms["h264_max_frame_num"],
                         struct.pack("<i",
                                     sps_max_frame_num(fluxo)))

        def call(name, a0=0, a1=0, a2=0):
            uc.reg_write(UC_ARM64_REG_SP, BASE + mem - 0x10000)
            uc.reg_write(UC_ARM64_REG_LR, BASE + mem - 0x1000)
            uc.reg_write(UC_ARM64_REG_X0, a0)
            uc.reg_write(UC_ARM64_REG_X1, a1)
            uc.reg_write(UC_ARM64_REG_X2, a2)
            uc.emu_start(syms[name], BASE + mem - 0x1000,
                         count=400_000_000)
            v = uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF
            return v - (1 << 32) if v >> 31 else v

        call("h264_reset")
        hashes, rcs = [], []
        for au in th.split_aus(fluxo):
            uc.mem_write(inp, au)
            rc = call("h264_decode_au", inp, len(au), 0)
            rcs.append(rc)
            if rc == 0:
                call("h264_frame_info")
                fw = uc.reg_read(UC_ARM64_REG_X0)
                fh = uc.reg_read(UC_ARM64_REG_X1)
                sy = uc.reg_read(UC_ARM64_REG_X2)
                py = uc.reg_read(UC_ARM64_REG_X3)
                pu = uc.reg_read(UC_ARM64_REG_X4)
                pv = uc.reg_read(UC_ARM64_REG_X5)
                sc = uc.reg_read(UC_ARM64_REG_X6)
                m = hashlib.md5()
                for r in range(fh):
                    m.update(uc.mem_read(py + r * sy, fw))
                for r in range(fh // 2):
                    m.update(uc.mem_read(pu + r * sc, fw // 2))
                for r in range(fh // 2):
                    m.update(uc.mem_read(pv + r * sc, fw // 2))
                hashes.append(m.hexdigest())
            elif rc < 0:
                break
        ok, detalhe = th.compara(nome, hashes, ref)
        check(ok and dims == (w, h),
              f"gop {nome}: {detalhe} rcs={rcs}")
        print(f"gop {nome}: {detalhe}")


def main():
    tmp = tempfile.mkdtemp(prefix="pios-h264b2-")
    data, syms = build(tmp)
    print(f"binario de teste: {len(data)} bytes")

    # 1) P_Skip em toda a imagem 2x2
    c = Case(data, syms, 2, 2, [2])
    ret = c.run(BW().ue(4).bytes())
    check(ret == 4, f"skip_all ret={ret}")
    exp, _ = model_cur(c, [2], [(x, y, 5, [])
                                for y in range(2) for x in range(2)])
    check_cur(c, exp, "skip_all")
    for mb in range(4):
        i = c.info(mb)
        check(i["tipo"] == 2 and i["qp"] == 28 and i["slice"] == 7
              and i["mask_y"] == 0 and i["mask_c"] == 0,
              f"skip_all info mb{mb} {i}")
        check(c.mv(mb, 0) == (0, 0) and c.ref_idx(mb, 0) == 0
              and c.ref_pic(mb, 0) == 2 and c.kind(mb) == 3,
              f"skip_all mv/ref mb{mb}")
    check(c.get_word("h264_ref_pic_id", 0) == 2
          and c.get_word("h264_ps_ref_slot", 0) == 2
          and c.get_quad("h264_ref_y", 0)
          == syms["h264_frames_base"] + 2 * FRAME_SLOT,
          "skip_all lista de refs")
    check(c.get_word("stub_res_calls") == 4
          and c.get_word("stub_add_luma_calls") == 0,
          "skip_all residuo")

    # 2) P_Skip com mediana dos vizinhos (MV 8,4)
    c = Case(data, syms, 2, 2, [0])
    bw = BW()
    for mvd in ((8, 4), (0, 0), (0, 0)):
        bw.ue(0).ue(0).se(mvd[0]).se(mvd[1]).cbp(0)
    bw.ue(1)
    ret = c.run(bw.bytes())
    check(ret == 4, f"skip_mediana ret={ret}")
    check(c.mv(3, 0) == (8, 4), f"skip_mediana mv={c.mv(3, 0)}")
    exp, _ = model_cur(c, [0], [
        (0, 0, 0, [dict(mvd=(8, 4), ref=0, pic=0)]),
        (1, 0, 0, [dict(mvd=(0, 0), ref=0, pic=0)]),
        (0, 1, 0, [dict(mvd=(0, 0), ref=0, pic=0)]),
        (1, 1, 5, [])])
    check_cur(c, exp, "skip_mediana")

    # 3) 16x16 ref_idx te(v) num_ref=2 + skip ref0
    c = Case(data, syms, 2, 1, [3, 1], num_ref=2)
    bw = BW().ue(0).ue(0).ref(1, 2).se(-4).se(8).cbp(0).ue(1)
    ret = c.run(bw.bytes())
    check(ret == 2, f"te2 ret={ret}")
    check([c.get_word("h264_ref_pic_id", i) for i in range(2)]
          == [3, 1], "te2 ordem da lista")
    check(c.mv(0, 0) == (-4, 8) and c.ref_idx(0, 0) == 1
          and c.ref_pic(0, 0) == 1, "te2 mv/ref mb0")
    exp, _ = model_cur(c, [3, 1], [
        (0, 0, 0, [dict(mvd=(-4, 8), ref=1, pic=1)]),
        (1, 0, 5, [])])
    check_cur(c, exp, "te2")

    # 4) 16x16 ref ue num_ref=3, cbp=47, qp_delta, residuo
    c = Case(data, syms, 1, 1, [0, 2, 4], num_ref=3,
             mask_luma=0x1234, mask_chroma=0x56, add_const=3)
    bw = BW().ue(0).ue(0).ref(2, 3).se(0).se(0).cbp(47).se(-26)
    ret = c.run(bw.bytes())
    check(ret == 1, f"ue3 ret={ret}")
    i = c.info(0)
    check(i["tipo"] == 1 and i["qp"] == 2
          and i["mask_y"] == 0x1234 and i["mask_c"] == 0x56,
          f"ue3 info {i}")
    check(c.get_word("stub_res_cbp") == 47
          and c.get_word("stub_add_luma_calls") == 1
          and c.get_word("stub_add_chroma_calls") == 1
          and c.get_word("h264_qp_prev") == 2, "ue3 residuo/qp")
    exp, _ = model_cur(c, [0, 2, 4],
                       [(0, 0, 0, [dict(mvd=(0, 0), ref=2, pic=4)])])
    exp[0] = bytes(min(255, b + 3) for b in exp[0])
    check_cur(c, exp, "ue3")

    # 4b) tabela cbp inter (codeNum -> cbp)
    for code in (0, 1, 2, 6, 11, 12, 47):
        c = Case(data, syms, 1, 1, [0])
        bw = BW().ue(0).ue(0).se(0).se(0).ue(code)
        if CBP_INTER[code]:
            bw.se(0)
        ret = c.run(bw.bytes())
        check(ret == 1 and c.get_word("stub_res_cbp")
              == CBP_INTER[code],
              f"cbp code {code} -> {c.get_word('stub_res_cbp')}")

    # 5) 16x8 + 8x16 (refs todos antes dos mvd)
    c = Case(data, syms, 2, 1, [3, 1], num_ref=2)
    bw = BW()
    bw.ue(0).ue(1).ref(0, 2).ref(1, 2)
    bw.se(4).se(0).se(0).se(4).cbp(0)
    bw.ue(0).ue(2).ref(1, 2).ref(0, 2)
    bw.se(8).se(0).se(0).se(8).cbp(0)
    ret = c.run(bw.bytes())
    check(ret == 2, f"part ret={ret}")
    exp, st = model_cur(c, [3, 1], [
        (0, 0, 1, [dict(mvd=(4, 0), ref=0, pic=3),
                   dict(mvd=(0, 4), ref=1, pic=1)]),
        (1, 0, 2, [dict(mvd=(8, 0), ref=1, pic=1),
                   dict(mvd=(0, 8), ref=0, pic=3)])])
    check_cur(c, exp, "part")
    for mb in range(2):
        for blk in range(16):
            check(c.mv(mb, blk) == st.mv[mb][blk]
                  and c.ref_idx(mb, blk) == st.ref_idx[mb][blk]
                  and c.ref_pic(mb, blk) == st.ref_pic[mb][blk],
                  f"part mv/ref mb{mb} blk{blk}")

    # 6) P_8x8 sub-tipos mistos
    c = Case(data, syms, 1, 1, [2, 0], num_ref=2)
    subs = [0, 1, 2, 3]
    refs = [0, 1, 1, 0]
    mvds = [[(4, 0)], [(0, 4), (8, 4)], [(-4, 0), (0, -4)],
            [(0, 0), (4, 4), (-4, 4), (8, -4)]]
    bw = BW().ue(0).ue(3)
    for s in subs:
        bw.ue(s)
    for r in refs:
        bw.ref(r, 2)
    descs = []
    for q in range(4):
        for mvd in mvds[q]:
            bw.se(mvd[0]).se(mvd[1])
            descs.append(dict(mvd=mvd, ref=refs[q],
                              pic=[2, 0][refs[q]], sub=subs[q]))
    bw.cbp(0)
    ret = c.run(bw.bytes())
    check(ret == 1, f"p8x8 ret={ret}")
    exp, st = model_cur(c, [2, 0], [(0, 0, 3, descs)])
    check_cur(c, exp, "p8x8")
    for blk in range(16):
        check(c.mv(0, blk) == st.mv[0][blk]
              and c.ref_idx(0, blk) == st.ref_idx[0][blk],
              f"p8x8 mv/ref blk{blk} {c.mv(0, blk)} "
              f"vs {st.mv[0][blk]}")

    # 7) P_8x8ref0: sem ref_idx mesmo com num_ref=3
    c = Case(data, syms, 1, 1, [1, 2, 3], num_ref=3)
    bw = BW().ue(0).ue(4)
    for _ in range(4):
        bw.ue(3)
    descs = []
    for q in range(4):
        for s in range(4):
            mvd = (q * 4 - 4, s * 4 - 4)
            bw.se(mvd[0]).se(mvd[1])
            descs.append(dict(mvd=mvd, ref=0, pic=1, sub=3))
    bw.cbp(0)
    ret = c.run(bw.bytes())
    check(ret == 1, f"ref0 ret={ret}")
    exp, st = model_cur(c, [1, 2, 3], [(0, 0, 4, descs)])
    check_cur(c, exp, "ref0")
    check(all(c.ref_idx(0, b) == 0 for b in range(16)), "ref0 refs")

    # 8) intra em fatia P (desvio +5), mv/ref limpos
    for mb_type, intra in ((5, 0), (17, 12), (30, 25)):
        c = Case(data, syms, 1, 1, [0])
        ret = c.run(BW().ue(0).ue(mb_type).bytes())
        check(ret == 1
              and c.get_word("stub_intra_type") == intra
              and c.info(0)["tipo"] == 0
              and c.mv(0, 0) == (0, 0) and c.ref_idx(0, 0) == -1
              and c.ref_pic(0, 15) == -1
              and c.cur_plane(0)[0] == 0xA0 + intra,
              f"intra mb_type {mb_type} ret={ret}")

    # 9) refmod curto prazo + truncagem a num_ref
    c = Case(data, syms, 1, 1, [4, 2, 0], num_ref=2,
             frame_num=11, slot_fn={4: 10, 2: 9, 0: 8},
             refmod=[(0, 1), (0, 0)])
    bw = BW().ue(0).ue(0).ref(1, 2).se(0).se(0).cbp(0)
    ret = c.run(bw.bytes())
    check(ret == 1
          and [c.get_word("h264_ref_pic_id", i) for i in range(3)]
          == [2, 0, -1],
          f"refmod lista {[c.get_word('h264_ref_pic_id', i) for i in range(3)]}")
    exp, _ = model_cur(c, [2, 0],
                       [(0, 0, 0, [dict(mvd=(0, 0), ref=1, pic=0)])])
    check_cur(c, exp, "refmod")

    # 9b) refmod com wrap de frame_num, skip usa ref0 nova
    c = Case(data, syms, 1, 1, [1, 3, 0], num_ref=1,
             frame_num=1, slot_fn={1: 0, 3: 15, 0: 14},
             refmod=[(0, 1)])
    ret = c.run(BW().ue(1).bytes())
    check(ret == 1 and c.get_word("h264_ref_pic_id", 0) == 3
          and c.ref_pic(0, 0) == 3, "refmod wrap")
    exp, _ = model_cur(c, [3], [(0, 0, 5, [])])
    check_cur(c, exp, "refmod wrap")

    # 10) fatia com first_mb>0 e QP da fatia
    c = Case(data, syms, 2, 2, [0], qp=40, first_mb=2)
    bw = BW().ue(1).ue(0).se(0).se(0).cbp(16).se(5)
    ret = c.run(bw.bytes())
    check(ret == 2 and c.info(0)["tipo"] == 3
          and c.info(2)["tipo"] == 2 and c.info(2)["qp"] == 40
          and c.info(3)["tipo"] == 1 and c.info(3)["qp"] == 45,
          f"first_mb ret={ret} {c.info(2)} {c.info(3)}")

    # 11) QP wrap mod 52
    for qp0, delta, qpw in ((1, -26, 27), (50, 25, 23)):
        c = Case(data, syms, 1, 1, [0], qp=qp0)
        bw = BW().ue(0).ue(0).se(0).se(0).cbp(1).se(delta)
        ret = c.run(bw.bytes())
        check(ret == 1 and c.info(0)["qp"] == qpw
              and c.get_word("h264_qp_prev") == qpw,
              f"qp wrap {qp0}{delta:+d} -> {c.info(0)['qp']}")

    # 12) erros claros
    def err_case(msg, want, bw_bytes, **kw):
        c = Case(data, syms, kw.pop("mb_w", 1), kw.pop("mb_h", 1),
                 kw.pop("refs", [0]), **kw)
        ret = c.run(bw_bytes)
        check(ret == want, f"erro {msg}: ret={ret} esperado {want}")

    err_case("mb_type31", -10, BW().ue(0).ue(31).bytes())
    err_case("sub4", -10,
             BW().ue(0).ue(3).ue(4).ue(0).ue(0).ue(0).bytes())
    err_case("cbp48", -10,
             BW().ue(0).ue(0).se(0).se(0).ue(48).bytes())
    err_case("qp_delta26", -10,
             BW().ue(0).ue(0).se(0).se(0).cbp(1).se(26).bytes())
    err_case("qp_delta-27", -10,
             BW().ue(0).ue(0).se(0).se(0).cbp(1).se(-27).bytes())
    err_case("num_ref5", -7, BW().ue(1).bytes(), num_ref=5,
             refs=[0, 1, 2, 3])
    err_case("sem_refs", -8, BW().ue(1).bytes(), refs=[])
    err_case("mmco", -9, BW().ue(1).bytes(), mmco=1)
    err_case("refmod_lt", -9, BW().ue(1).bytes(),
             refmod=[(2, 0)])
    err_case("refmod_sem_pic", -8, BW().ue(1).bytes(),
             frame_num=11, slot_fn={0: 10}, refmod=[(0, 3)])
    err_case("skip_alem", -10, BW().ue(2).bytes())
    err_case("ref_idx_fora", -10,
             BW().ue(0).ue(0).ue(3).bytes(), num_ref=3,
             refs=[0, 1, 2])
    err_case("mvd_grande", -10,
             BW().ue(0).ue(0).se(20000).se(0).cbp(0).bytes())
    err_case("first_mb_fora", -10, BW().ue(0).bytes(), first_mb=1)
    err_case("ref_plano_nulo", -8,
             BW().ue(0).ue(0).ref(1, 2).se(0).se(0).cbp(0).bytes(),
             num_ref=2, refs=[0])
    # truncado: falta mvd_y/cbp, leitor bate no fim
    err_case("truncado", -1, BW().ue(0).ue(0).se(4).bytes())

    if "--isolado" not in sys.argv:
        test_gop(tmp)
    if FAILURES:
        print(f"\n{len(FAILURES)} FALHA(S) em "
              f"{PASSES[0] + len(FAILURES)} verificacoes")
        return 1
    print(f"\nTUDO OK (frente B2, {PASSES[0]} verificacoes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
