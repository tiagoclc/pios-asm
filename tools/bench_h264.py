#!/usr/bin/env python3
"""Medicao relativa de desempenho do H.264 (fase 6 do plano,
docs/plano-h264.md seccao 4/6): contagem de instrucoes AArch64
executadas no Unicorn, nos mesmos fluxos 640x480/854x480 da
matriz de correcao (tools/test_h264.py) e em microbenchmarks
por peca (compensacao de movimento, IDCT/residuo, deblocking,
conversao YUV->ecra de media.S).

Isto NAO mede fps nem tempo de placa: o Unicorn nao modela
pipeline, caches nem relogio do Cortex-A53. Serve apenas de
comparacao relativa antes/depois de cada otimizacao, sobre
codigo ja provado bit a bit contra o ffmpeg. Fps reais so se
provam num Pi real.

Metodo: emu_start em blocos de N instrucoes ate a sentinela;
o total e o numero de blocos vezes N (resolucao +-N por
chamada medida). A atribuicao por peca amostra o PC no inicio
de cada bloco (bloco primo, 4093) e credita o bloco inteiro a
funcao desse PC: e uma estimativa estatistica da reparticao,
nao contagem exata por funcao.

Uso: python3 tools/bench_h264.py [--fluxo] [--micro] [--yuv]
     [--sem-amostra]
Sem opcoes corre tudo. Requer clang, ld.lld, unicorn, ffmpeg
com libx264 (os mesmos de tools/test_h264.py).
Desenvolvido por tiagoclc
"""
import hashlib
import os
import struct
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_h264 as th  # noqa: E402

CHUNK_FLUXO = 4093          # primo: evita aliasing com lacos
CHUNK_MICRO = 16


def counted_call(uc, syms, sentinel, sp, name, args=(),
                 stack_args=(), chunk=CHUNK_FLUXO, buckets=None):
    """Chama name contando instrucoes em blocos de `chunk`.
    Devolve (x0 com sinal, instrucoes, amostras_por_bucket).
    buckets: lista ordenada (addr_inicio, nome) p/ amostragem."""
    from unicorn.arm64_const import (UC_ARM64_REG_LR,
                                     UC_ARM64_REG_PC,
                                     UC_ARM64_REG_SP,
                                     UC_ARM64_REG_X0)
    uc.reg_write(UC_ARM64_REG_SP, sp)
    uc.reg_write(UC_ARM64_REG_LR, sentinel)
    for i, a in enumerate(args):
        uc.reg_write(UC_ARM64_REG_X0 + i,
                     a & 0xFFFFFFFFFFFFFFFF)
    for i, a in enumerate(stack_args):
        uc.mem_write(sp + 8 * i, struct.pack("<q", a))
    pc = syms[name]
    total = 0
    amostras = {}
    while pc != sentinel:
        if buckets:
            nome = "outro"
            for addr, rotulo in buckets:
                if pc >= addr:
                    nome = rotulo
                else:
                    break
            amostras[nome] = amostras.get(nome, 0) + chunk
        uc.emu_start(pc, sentinel, count=chunk)
        total += chunk
        pc = uc.reg_read(UC_ARM64_REG_PC)
        if total > 4_000_000_000:
            raise RuntimeError(f"{name}: nao voltou (limite)")
    v = uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF
    return (v - (1 << 32) if v >> 31 else v), total, amostras


def buckets_de(syms):
    """Reparte os simbolos de texto por peca do descodificador."""
    regras = [
        ("MC", ("fetch_int", "half_", "h264_mc_", "mc_common")),
        ("inter MV/particoes",
         ("in_neighbor", "median3", "h264_mv_pred",
          "h264_skip_mv", "in_do_part", "h264_inter_")),
        ("deblocking", ("h264_deblock_", "db_")),
        ("residuo/IDCT",
         ("h264_idct", "h264_hadamard", "h264_luma_dc_dequant",
          "h264_chroma_dc_dequant", "h264_block_raster_coeff",
          "h264_add_residual", "h264_parse_residual",
          "h264_store_nnz", "h264_build_coeff_masks",
          "h264_set_mb_qp", "h264_finish_mb_info")),
        ("CAVLC/nC", ("h264_cavlc_block", "h264_vlc_read",
                      "h264_nC_", "h264_mb_avail",
                      "h264_blk_scan", "h264_nC_combine")),
        ("intra", ("h264_pred", "h264_fetch_sample",
                   "h264_gather_neigh", "h264_intra4",
                   "h264_decode_intra_mb")),
        ("fatia P sintaxe", ("h264_decode_p_slice", "ps_",
                             "h264_ps_")),
    ]
    pares = []
    for nome, addr in syms.items():
        rotulo = "nucleo (bits/cabecalhos)"
        for bucket, prefixos in regras:
            if any(nome.startswith(p) for p in prefixos):
                rotulo = bucket
                break
        pares.append((addr, rotulo))
    pares.sort()
    # colapsa intervalos consecutivos com o mesmo rotulo
    out = []
    for addr, rotulo in pares:
        if not out or out[-1][1] != rotulo:
            out.append((addr, rotulo))
    return out


def padrao(n, semente=12345):
    """Bytes deterministicos pseudo-aleatorios (LCG)."""
    x = semente
    out = bytearray(n)
    for i in range(n):
        x = (x * 1103515245 + 12345) & 0x7FFFFFFF
        out[i] = (x >> 8) & 0xFF
    return bytes(out)


def fluxo(vm, syms, tmp, nome, w, h, frames, amostrar):
    fonte = th._src("testsrc2", w, h)
    path = th.encode(tmp, nome, fonte, frames,
                     ["-g", "30", "-qp", "28"],
                     th.BASE_X264 + ":ref=2")
    with open(path, "rb") as f:
        aus = th.split_aus(f.read())
    ref, _ = th.framemd5(path)
    buckets = buckets_de(syms) if amostrar else None
    sp = th.STACK_BASE + th.STACK_SIZE - 0x10000
    counted_call(vm.uc, syms, th.SENTINEL, sp, "h264_reset",
                 chunk=4096)
    total = 0
    por_frame = []
    amostras = {}
    hashes = []
    for au in aus:
        ptr = th.INPUT_BASE + th.INPUT_SIZE - 64 - len(au)
        vm.uc.mem_write(ptr, au)
        rc, n, am = counted_call(
            vm.uc, syms, th.SENTINEL, sp, "h264_decode_au",
            (ptr, len(au), 0), chunk=CHUNK_FLUXO,
            buckets=buckets)
        if rc < 0:
            raise RuntimeError(f"{nome}: decode_au rc={rc}")
        if rc == 0:
            total += n
            por_frame.append(n)
            for k, v in am.items():
                amostras[k] = amostras.get(k, 0) + v
            hashes.append(vm.frame_hash((w, h))[0])
    ok = hashes == ref
    print(f"fluxo {nome} {w}x{h} {len(por_frame)} frames: "
          f"{total/1e6:.1f} Minstr total, "
          f"{total/len(por_frame)/1e6:.2f} Minstr/frame, "
          f"P medio {sum(por_frame[1:])/(len(por_frame)-1)/1e6:.2f} "
          f"Minstr/frame, bit a bit vs ffmpeg: "
          f"{'OK' if ok else 'FALHA'}")
    if amostras:
        soma = sum(amostras.values())
        for k, v in sorted(amostras.items(),
                           key=lambda kv: -kv[1]):
            print(f"    {k:22s} {100.0*v/soma:5.1f}%  "
                  f"({v/1e6:.1f} Minstr amostradas)")
    if not ok:
        raise RuntimeError(f"{nome}: hash difere do ffmpeg")
    return total


def micro_mc(vm, syms):
    sp = th.STACK_BASE + th.STACK_SIZE - 0x10000
    ref = th.INPUT_BASE
    dst = th.INPUT_BASE + 0x100000
    vm.uc.mem_write(ref, padrao(128 * 128))
    # luma 16x16, todas as fracoes (fx,fy) em quartos
    soma = 0
    detalhe = {}
    for fy in range(4):
        for fx in range(4):
            reps = 5
            n = 0
            for _ in range(reps):
                rc, c, _ = counted_call(
                    vm.uc, syms, th.SENTINEL, sp, "h264_mc_luma",
                    (dst, 16, ref, 128, 128, 128, 32, 32),
                    stack_args=(fx, fy, 16, 16),
                    chunk=CHUNK_MICRO)
                assert rc == 0, rc
                n += c
            detalhe[(fx, fy)] = n // reps
            soma += n // reps
    print(f"micro MC luma 16x16: media das 16 fracoes "
          f"{soma/16:.0f} instr/bloco "
          f"({soma/16/256:.1f}/pixel); "
          + ", ".join(f"({fx},{fy})={detalhe[(fx, fy)]}"
                      for fx, fy in ((0, 0), (2, 0), (0, 2),
                                     (2, 2), (1, 1), (3, 3))))
    # chroma 8x8, fracoes em oitavos (grade 4x4 representativa)
    soma = 0
    conta = 0
    for fy in (0, 2, 4, 6):
        for fx in (0, 2, 4, 6):
            reps = 5
            n = 0
            for _ in range(reps):
                rc, c, _ = counted_call(
                    vm.uc, syms, th.SENTINEL, sp,
                    "h264_mc_chroma",
                    (dst, 8, ref, 128, 128, 128, 32, 32),
                    stack_args=(fx, fy, 8, 8),
                    chunk=CHUNK_MICRO)
                assert rc == 0, rc
                n += c
            soma += n // reps
            conta += 1
    print(f"micro MC chroma 8x8: media de {conta} fracoes "
          f"{soma/conta:.0f} instr/bloco "
          f"({soma/conta/64:.1f}/pixel)")
    # hash do resultado de uma fracao diagonal (conferir
    # antes/depois sem mudar um bit)
    counted_call(vm.uc, syms, th.SENTINEL, sp, "h264_mc_luma",
                 (dst, 16, ref, 128, 128, 128, 32, 32),
                 stack_args=(3, 1, 16, 16), chunk=4096)
    h = hashlib.md5(vm.uc.mem_read(dst, 16 * 16)).hexdigest()
    print(f"    MC luma (3,1) md5={h}")
    if "in_apply_weight" in syms:
        reps = 50
        n = 0
        for _ in range(reps):
            vm.uc.mem_write(dst, padrao(64 * 16, 777))
            _, c, _ = counted_call(
                vm.uc, syms, th.SENTINEL, sp, "in_apply_weight",
                (dst, 64, 16, 16, 37, -5, 5), chunk=CHUNK_MICRO)
            n += c
        print(f"micro ponderacao 16x16: {n//reps} instr/bloco")


def micro_idct(vm, syms):
    if "h264_idct_add" not in syms:
        print("micro IDCT: simbolo interno ausente, saltado")
        return
    sp = th.STACK_BASE + th.STACK_SIZE - 0x10000
    if "h264_cur_scaling" in syms:
        # listas planas weightScale=16 (sem scaling_list)
        vm.uc.mem_write(syms["h264_cur_scaling"], bytes([16]) * 96)
    coef = th.INPUT_BASE + 0x200000
    dst = th.INPUT_BASE + 0x201000
    # bloco tipico QP28: DC + poucos AC; e bloco cheio
    tipico = [14, -3, 0, 1, 2, 0, -1, 0,
              0, 1, 0, 0, -1, 0, 0, 0]
    cheio = [14, -3, 2, 1, 2, -2, -1, 1,
             1, 1, -1, 0, -1, 1, 0, -1]
    for nome, bloco in (("tipico", tipico), ("cheio", cheio),
                        ("zero", [0] * 16)):
        vm.uc.mem_write(coef, struct.pack("<16i", *bloco))
        reps = 200
        n = 0
        for _ in range(reps):
            vm.uc.mem_write(dst, padrao(64 * 4, 777))
            _, c, _ = counted_call(
                vm.uc, syms, th.SENTINEL, sp, "h264_idct_add",
                (coef, 28, 0, dst, 64, 0), chunk=1)
            n += c
        print(f"micro IDCT+requant+soma 4x4 ({nome}): "
              f"{n/reps:.0f} instr/bloco")
    if "h264_block_raster_coeff" in syms:
        vm.uc.mem_write(coef, struct.pack("<16i", *cheio))
        reps = 200
        n = 0
        for _ in range(reps):
            _, c, _ = counted_call(
                vm.uc, syms, th.SENTINEL, sp,
                "h264_block_raster_coeff", (coef,), chunk=1)
            n += c
        print(f"micro desvarrer zigzag 4x4: {n/reps:.0f} "
              f"instr/bloco")
    vm.uc.mem_write(coef, struct.pack("<16i", *cheio))
    vm.uc.mem_write(dst, padrao(64 * 4, 777))
    counted_call(vm.uc, syms, th.SENTINEL, sp, "h264_idct_add",
                 (coef, 28, 0, dst, 64, 0), chunk=4096)
    linhas = b"".join(bytes(vm.uc.mem_read(dst + 64 * y, 4))
                      for y in range(4))
    print(f"    IDCT cheio md5={hashlib.md5(linhas).hexdigest()}")


def micro_deblock(vm, syms):
    sp = th.STACK_BASE + th.STACK_SIZE - 0x10000
    mb_w, mb_h = 40, 30                     # 640x480
    sy, sc = mb_w * 16, mb_w * 8
    py = th.INPUT_BASE + 0x300000
    pu = py + sy * mb_h * 16
    pv = pu + sc * mb_h * 8
    for nome, valor in (("h264_mb_w", mb_w), ("h264_mb_h", mb_h),
                        ("h264_stride_y", sy),
                        ("h264_stride_c", sc)):
        vm.uc.mem_write(syms[nome], struct.pack("<I", valor))
    for nome, valor in (("h264_cur_y", py), ("h264_cur_u", pu),
                        ("h264_cur_v", pv)):
        vm.uc.mem_write(syms[nome], struct.pack("<Q", valor))
    plano_y = padrao(sy * mb_h * 16, 999)
    plano_c = padrao(sc * mb_h * 8, 555)
    for rotulo, tipo, mascara in (("inter BS2", 1, 0xFFFF),
                                  ("intra BS4/3", 0, 0xFFFF),
                                  ("skip BS0", 2, 0)):
        info = bytearray()
        for _ in range(mb_w * mb_h):
            info += struct.pack("<BBBBHHBBBBBBBB",
                                tipo, 28, 28, 28, 0, mascara,
                                0xFF, 0, 0, 0, 0, 0, 0, 0)
        assert len(info) == mb_w * mb_h * 16, len(info)
        vm.uc.mem_write(syms["h264_mb_info"], bytes(info))
        vm.uc.mem_write(syms["h264_mv"],
                        bytes(mb_w * mb_h * 16 * 4))
        vm.uc.mem_write(syms["h264_ref_pic"],
                        bytes(mb_w * mb_h * 16))
        vm.uc.mem_write(py, plano_y)
        vm.uc.mem_write(pu, plano_c)
        vm.uc.mem_write(pv, plano_c)
        rc, n, _ = counted_call(vm.uc, syms, th.SENTINEL, sp,
                                "h264_deblock_frame",
                                chunk=CHUNK_FLUXO)
        assert rc == 0, rc
        h = hashlib.md5(vm.uc.mem_read(py, sy * mb_h * 16))
        print(f"micro deblock 640x480 ({rotulo}): "
              f"{n/1e6:.2f} Minstr/frame md5Y={h.hexdigest()}")


def bench_yuv():
    import test_media as tm
    tmp = tempfile.mkdtemp(prefix="pios-bench-yuv-")
    data, syms = tm.build(tmp)
    vm = tm.VM(data, syms)
    sp = tm.BASE + tm.MEM - 0x10000
    base = syms["md_file_buf"]       # 8 MB livres p/ os planos
    for w, h in ((640, 480), (854, 480)):
        sy = (w + 15) & ~15
        sc = sy // 2
        py, pu, pv = base, base + sy * h, base + sy * h + sc * h // 2
        vm.uc.mem_write(py, padrao(sy * h, 4242))
        vm.uc.mem_write(pu, padrao(sc * h // 2, 111))
        vm.uc.mem_write(pv, padrao(sc * h // 2, 222))
        rc, n, _ = counted_call(
            vm.uc, syms, tm.SENTINEL, sp, "md_yuv420_to_img",
            (py, pu, pv, w, h, sy, 601, 0, sc),
            chunk=CHUNK_FLUXO)
        assert rc == 0, rc
        dw = struct.unpack("<I", vm.uc.mem_read(
            syms["md_img_w"], 4))[0]
        dh = struct.unpack("<I", vm.uc.mem_read(
            syms["md_img_h"], 4))[0]
        img = vm.uc.mem_read(syms["md_img_buf"], dw * dh * 4)
        print(f"YUV->ecra {w}x{h} -> {dw}x{dh}: "
              f"{n/1e6:.2f} Minstr/frame "
              f"({n/(dw*dh):.1f}/pixel) "
              f"md5={hashlib.md5(img).hexdigest()}")


def main(argv):
    quer_fluxo = "--fluxo" in argv or not argv
    quer_micro = "--micro" in argv or not argv
    quer_yuv = "--yuv" in argv or not argv
    amostrar = "--sem-amostra" not in argv
    tmp = tempfile.mkdtemp(prefix="pios-bench-h264-")
    data, syms, fim, fontes, stubs = th.build(tmp)
    print(f"fontes: {' '.join(fontes)}; stubs: "
          f"{', '.join(stubs) or 'nenhum'}")
    vm = th.VM(data, syms, fim)
    if quer_micro:
        micro_mc(vm, syms)
        micro_idct(vm, syms)
        micro_deblock(vm, syms)
    if quer_fluxo:
        fluxo(vm, syms, tmp, "gop-p-640x480", 640, 480, 30,
              amostrar)
        fluxo(vm, syms, tmp, "gop-p-854x480", 854, 480, 15,
              amostrar)
    if quer_yuv:
        bench_yuv()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
