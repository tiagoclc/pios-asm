#!/usr/bin/env python3
"""Gera h264_tables.inc: constantes padrao do H.264/AVC
(ITU-T H.264) para o descodificador baseline em assembly
(h264.S / h264_inter.S / h264_deblock.S). Sao tabelas da
norma; o codigo do descodificador e nosso. Valores
conferidos contra as tabelas da norma (9-4, 9-5, 9-7 a
9-10, 8-13 a 8-17, 7-3) e auditados abaixo (prefixo livre,
Kraft, contagens e permutacoes) antes de emitir.

Formato emitido (mesmo padrao de mp3_tables.inc):
  Arvores VLC em pares .hword (filho0, filho1). Filho 0 =
  codigo invalido (erro claro, nunca seguir). Folha =
  0x8000|simbolo. Filho interno = indice do no na mesma
  tabela de nos (nao byte offset: multiplicar por 4 para
  o offset em bytes do par). Os *_off sao indices de no
  da raiz de cada sub-tabela.

  h264_cavlc_ct_off[5]     classe nC: 0:0<=nC<2 1:2<=nC<4
                           2:4<=nC<8 3:nC>=8 4:nC=-1 (DC
                           de chroma 4:2:0)
  h264_cavlc_ct_nodes      simbolo=(TotalCoeff<<2)|
                           TrailingOnes. Na classe 3 o
                           codigo e fixo de 6 bits:
                           TotalCoeff=0 -> 000011, senao
                           (TotalCoeff-1)*4+TrailingOnes
                           (a arvore emitida e a mesma
                           coisa; 000010 e 000111 sao
                           invalidos e dao filho 0).
  h264_cavlc_tz_off[16]    indice=TotalCoeff (1..15;
                           0 nao usado, vale 0)
  h264_cavlc_tz_nodes      simbolo=total_zeros
  h264_cavlc_tz_cdc_off[4] indice=TotalCoeff (1..3)
  h264_cavlc_tz_cdc_nodes  simbolo=total_zeros (DC chroma)
  h264_cavlc_rb_off[8]     indice=zerosLeft (1..6; 7 quer
                           dizer zerosLeft>6; 0 nao usado)
  h264_cavlc_rb_nodes      simbolo=run_before
  h264_cbp_intra[48]       .byte codeNum me(v) -> CBP
                           (fatias I/SI, Tabela 9-4)
  h264_cbp_inter[48]       .byte codeNum me(v) -> CBP
                           (fatias P/SP/B)
  h264_chroma_qp[52]       .byte QPc por qPI 0..51 (8-15)
  h264_norm_adjust[6][3]   .byte v de LevelScale (8.5.9):
                           linha QP%6; coluna 0 se i,j
                           pares, 1 se i,j impares, 2 nos
                           outros casos. LevelScale =
                           weightScale * v (flat=16).
  h264_zigzag4[16]         .byte indice de varrimento ->
                           indice raster y*4+x (8-13,
                           quadro progressivo)
  h264_zigzag2[4]          .byte DC de chroma 2x2, idem
  h264_default_scaling4_intra[16] / _inter[16]
                           .byte listas Default_4x4 (7-3)
                           na ordem de varrimento (a ordem
                           em que sao codificadas)
  h264_deblock_alpha[52]   .byte alpha por indexA (8-16)
  h264_deblock_beta[52]    .byte beta por indexB (8-16)
  h264_deblock_tc0[3][52]  .byte t'C0: linha bS-1 (bS
                           1..3), coluna indexA (8-17)
  h264_level_threshold[6]  .byte limiares de suffixLength
                           do nivel CAVLC (9.2.2):
                           0,3,6,12,24,48

Uso: python3 tools/make_h264_tables.py [--check|--stdout]
  (sem opcoes escreve h264_tables.inc na raiz do projeto;
  --check so compara com o ficheiro existente e sai !=0
  se divergir; --stdout imprime sem escrever)
Desenvolvido por tiagoclc
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# --- coeff_token (Tabela 9-5): (codigo, comprimento,
#     TotalCoeff, TrailingOnes) por classe de nC.
COEFF_TOKEN = [
    [  # 0 <= nC < 2
        (1, 1, 0, 0), (5, 6, 1, 0), (1, 2, 1, 1), (7, 8, 2, 0),
        (4, 6, 2, 1), (1, 3, 2, 2), (7, 9, 3, 0), (6, 8, 3, 1),
        (5, 7, 3, 2), (3, 5, 3, 3), (7, 10, 4, 0), (6, 9, 4, 1),
        (5, 8, 4, 2), (3, 6, 4, 3), (7, 11, 5, 0), (6, 10, 5, 1),
        (5, 9, 5, 2), (4, 7, 5, 3), (15, 13, 6, 0), (6, 11, 6, 1),
        (5, 10, 6, 2), (4, 8, 6, 3), (11, 13, 7, 0), (14, 13, 7, 1),
        (5, 11, 7, 2), (4, 9, 7, 3), (8, 13, 8, 0), (10, 13, 8, 1),
        (13, 13, 8, 2), (4, 10, 8, 3), (15, 14, 9, 0), (14, 14, 9, 1),
        (9, 13, 9, 2), (4, 11, 9, 3), (11, 14, 10, 0), (10, 14, 10, 1),
        (13, 14, 10, 2), (12, 13, 10, 3), (15, 15, 11, 0),
        (14, 15, 11, 1), (9, 14, 11, 2), (12, 14, 11, 3),
        (11, 15, 12, 0), (10, 15, 12, 1), (13, 15, 12, 2),
        (8, 14, 12, 3), (15, 16, 13, 0), (1, 15, 13, 1),
        (9, 15, 13, 2), (12, 15, 13, 3), (11, 16, 14, 0),
        (14, 16, 14, 1), (13, 16, 14, 2), (8, 15, 14, 3),
        (7, 16, 15, 0), (10, 16, 15, 1), (9, 16, 15, 2),
        (12, 16, 15, 3), (4, 16, 16, 0), (6, 16, 16, 1),
        (5, 16, 16, 2), (8, 16, 16, 3),
    ],
    [  # 2 <= nC < 4
        (3, 2, 0, 0), (11, 6, 1, 0), (2, 2, 1, 1), (7, 6, 2, 0),
        (7, 5, 2, 1), (3, 3, 2, 2), (7, 7, 3, 0), (10, 6, 3, 1),
        (9, 6, 3, 2), (5, 4, 3, 3), (7, 8, 4, 0), (6, 6, 4, 1),
        (5, 6, 4, 2), (4, 4, 4, 3), (4, 8, 5, 0), (6, 7, 5, 1),
        (5, 7, 5, 2), (6, 5, 5, 3), (7, 9, 6, 0), (6, 8, 6, 1),
        (5, 8, 6, 2), (8, 6, 6, 3), (15, 11, 7, 0), (6, 9, 7, 1),
        (5, 9, 7, 2), (4, 6, 7, 3), (11, 11, 8, 0), (14, 11, 8, 1),
        (13, 11, 8, 2), (4, 7, 8, 3), (15, 12, 9, 0), (10, 11, 9, 1),
        (9, 11, 9, 2), (4, 9, 9, 3), (11, 12, 10, 0), (14, 12, 10, 1),
        (13, 12, 10, 2), (12, 11, 10, 3), (8, 12, 11, 0),
        (10, 12, 11, 1), (9, 12, 11, 2), (8, 11, 11, 3),
        (15, 13, 12, 0), (14, 13, 12, 1), (13, 13, 12, 2),
        (12, 12, 12, 3), (11, 13, 13, 0), (10, 13, 13, 1),
        (9, 13, 13, 2), (12, 13, 13, 3), (7, 13, 14, 0),
        (11, 14, 14, 1), (6, 13, 14, 2), (8, 13, 14, 3),
        (9, 14, 15, 0), (8, 14, 15, 1), (10, 14, 15, 2),
        (1, 13, 15, 3), (7, 14, 16, 0), (6, 14, 16, 1),
        (5, 14, 16, 2), (4, 14, 16, 3),
    ],
    [  # 4 <= nC < 8
        (15, 4, 0, 0), (15, 6, 1, 0), (14, 4, 1, 1), (11, 6, 2, 0),
        (15, 5, 2, 1), (13, 4, 2, 2), (8, 6, 3, 0), (12, 5, 3, 1),
        (14, 5, 3, 2), (12, 4, 3, 3), (15, 7, 4, 0), (10, 5, 4, 1),
        (11, 5, 4, 2), (11, 4, 4, 3), (11, 7, 5, 0), (8, 5, 5, 1),
        (9, 5, 5, 2), (10, 4, 5, 3), (9, 7, 6, 0), (14, 6, 6, 1),
        (13, 6, 6, 2), (9, 4, 6, 3), (8, 7, 7, 0), (10, 6, 7, 1),
        (9, 6, 7, 2), (8, 4, 7, 3), (15, 8, 8, 0), (14, 7, 8, 1),
        (13, 7, 8, 2), (13, 5, 8, 3), (11, 8, 9, 0), (14, 8, 9, 1),
        (10, 7, 9, 2), (12, 6, 9, 3), (15, 9, 10, 0), (10, 8, 10, 1),
        (13, 8, 10, 2), (12, 7, 10, 3), (11, 9, 11, 0), (14, 9, 11, 1),
        (9, 8, 11, 2), (12, 8, 11, 3), (8, 9, 12, 0), (10, 9, 12, 1),
        (13, 9, 12, 2), (8, 8, 12, 3), (13, 10, 13, 0), (7, 9, 13, 1),
        (9, 9, 13, 2), (12, 9, 13, 3), (9, 10, 14, 0), (12, 10, 14, 1),
        (11, 10, 14, 2), (10, 10, 14, 3), (5, 10, 15, 0),
        (8, 10, 15, 1), (7, 10, 15, 2), (6, 10, 15, 3),
        (1, 10, 16, 0), (4, 10, 16, 1), (3, 10, 16, 2),
        (2, 10, 16, 3),
    ],
    # 8 <= nC: codigo fixo de 6 bits (gerado em baixo)
    None,
    [  # nC = -1 (DC de chroma 4:2:0)
        (1, 2, 0, 0), (7, 6, 1, 0), (1, 1, 1, 1), (4, 6, 2, 0),
        (6, 6, 2, 1), (1, 3, 2, 2), (3, 6, 3, 0), (3, 7, 3, 1),
        (2, 7, 3, 2), (5, 6, 3, 3), (2, 6, 4, 0), (3, 8, 4, 1),
        (2, 8, 4, 2), (0, 7, 4, 3),
    ],
]
COEFF_TOKEN[3] = [(3, 6, 0, 0)] + [
    ((tc - 1) * 4 + t1, 6, tc, t1)
    for tc in range(1, 17) for t1 in range(min(4, tc + 1))]

# --- total_zeros (Tabelas 9-7/9-8): por TotalCoeff, lista
#     de (codigo, comprimento) para total_zeros=0..max.
TOTAL_ZEROS = {
    1: [(1, 1), (3, 3), (2, 3), (3, 4), (2, 4), (3, 5), (2, 5),
        (3, 6), (2, 6), (3, 7), (2, 7), (3, 8), (2, 8), (3, 9),
        (2, 9), (1, 9)],
    2: [(7, 3), (6, 3), (5, 3), (4, 3), (3, 3), (5, 4), (4, 4),
        (3, 4), (2, 4), (3, 5), (2, 5), (3, 6), (2, 6), (1, 6),
        (0, 6)],
    3: [(5, 4), (7, 3), (6, 3), (5, 3), (4, 4), (3, 4), (4, 3),
        (3, 3), (2, 4), (3, 5), (2, 5), (1, 6), (1, 5), (0, 6)],
    4: [(3, 5), (7, 3), (5, 4), (4, 4), (6, 3), (5, 3), (4, 3),
        (3, 4), (3, 3), (2, 4), (2, 5), (1, 5), (0, 5)],
    5: [(5, 4), (4, 4), (3, 4), (7, 3), (6, 3), (5, 3), (4, 3),
        (3, 3), (2, 4), (1, 5), (1, 4), (0, 5)],
    6: [(1, 6), (1, 5), (7, 3), (6, 3), (5, 3), (4, 3), (3, 3),
        (2, 3), (1, 4), (1, 3), (0, 6)],
    7: [(1, 6), (1, 5), (5, 3), (4, 3), (3, 3), (3, 2), (2, 3),
        (1, 4), (1, 3), (0, 6)],
    8: [(1, 6), (1, 4), (1, 5), (3, 3), (3, 2), (2, 2), (2, 3),
        (1, 3), (0, 6)],
    9: [(1, 6), (0, 6), (1, 4), (3, 2), (2, 2), (1, 3), (1, 2),
        (1, 5)],
    10: [(1, 5), (0, 5), (1, 3), (3, 2), (2, 2), (1, 2), (1, 4)],
    11: [(0, 4), (1, 4), (1, 3), (2, 3), (1, 1), (3, 3)],
    12: [(0, 4), (1, 4), (1, 2), (1, 1), (1, 3)],
    13: [(0, 3), (1, 3), (1, 1), (1, 2)],
    14: [(0, 2), (1, 2), (1, 1)],
    15: [(0, 1), (1, 1)],
}
TOTAL_ZEROS_CDC = {  # Tabela 9-9 (DC de chroma 4:2:0)
    1: [(1, 1), (1, 2), (1, 3), (0, 3)],
    2: [(1, 1), (1, 2), (0, 2)],
    3: [(1, 1), (0, 1)],
}

# --- run_before (Tabela 9-10): por zerosLeft (7 = >6),
#     lista de (codigo, comprimento) para run_before=0..max.
RUN_BEFORE = {
    1: [(1, 1), (0, 1)],
    2: [(1, 1), (1, 2), (0, 2)],
    3: [(3, 2), (2, 2), (1, 2), (0, 2)],
    4: [(3, 2), (2, 2), (1, 2), (1, 3), (0, 3)],
    5: [(3, 2), (2, 2), (3, 3), (2, 3), (1, 3), (0, 3)],
    6: [(3, 2), (0, 3), (1, 3), (3, 3), (2, 3), (5, 3), (4, 3)],
    7: [(7, 3), (6, 3), (5, 3), (4, 3), (3, 3), (2, 3), (1, 3),
        (1, 4), (1, 5), (1, 6), (1, 7), (1, 8), (1, 9), (1, 10),
        (1, 11)],
}

CBP_INTRA = [47, 31, 15, 0, 23, 27, 29, 30, 7, 11, 13, 14, 39, 43,
             45, 46, 16, 3, 5, 10, 12, 19, 21, 26, 28, 35, 37, 42,
             44, 1, 2, 4, 8, 17, 18, 20, 24, 6, 9, 22, 25, 32, 33,
             34, 36, 40, 38, 41]
CBP_INTER = [0, 16, 1, 2, 4, 8, 32, 3, 5, 10, 12, 15, 47, 7, 11, 13,
             14, 6, 9, 31, 35, 37, 42, 44, 33, 34, 36, 40, 39, 43,
             45, 46, 17, 18, 20, 24, 19, 21, 26, 28, 23, 27, 29, 30,
             22, 25, 38, 41]

CHROMA_QP = (list(range(30)) +
             [29, 30, 31, 32, 32, 33, 34, 34, 35, 35, 36, 36, 37,
              37, 37, 38, 38, 38, 39, 39, 39, 39])

NORM_ADJUST = [[10, 16, 13], [11, 18, 14], [13, 20, 16],
               [14, 23, 18], [16, 25, 20], [18, 29, 23]]

ZIGZAG4 = [0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15]
ZIGZAG2 = [0, 1, 2, 3]

DEFAULT_SCALING4_INTRA = [6, 13, 13, 20, 20, 20, 28, 28, 28, 28,
                          32, 32, 32, 37, 37, 42]
DEFAULT_SCALING4_INTER = [10, 14, 14, 20, 20, 20, 24, 24, 24, 24,
                          27, 27, 27, 30, 30, 34]

DEBLOCK_ALPHA = ([0] * 16 +
                 [4, 4, 5, 6, 7, 8, 9, 10, 12, 13, 15, 17, 20, 22,
                  25, 28, 32, 36, 40, 45, 50, 56, 63, 71, 80, 90,
                  101, 113, 127, 144, 162, 182, 203, 226, 255, 255])
DEBLOCK_BETA = ([0] * 16 +
                [2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 6, 6, 7, 7, 8, 8,
                 9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 14, 14, 15,
                 15, 16, 16, 17, 17, 18, 18])
DEBLOCK_TC0 = [  # linhas bS=1,2,3
    [0] * 23 + [1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3,
                3, 4, 4, 4, 5, 6, 6, 7, 8, 9, 10, 11, 13],
    [0] * 21 + [1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3,
                4, 4, 5, 5, 6, 7, 8, 8, 10, 11, 12, 13, 15, 17],
    [0] * 17 + [1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3,
                4, 4, 4, 5, 6, 6, 7, 8, 9, 10, 11, 13, 14, 16, 18,
                20, 23, 25],
]

LEVEL_THRESHOLD = [0, 3, 6, 12, 24, 48]


def audit():
    """Confere as tabelas antes de emitir; levanta
    AssertionError com a tabela e o problema."""
    def check_vlc(nome, entries, simbolos):
        # entries: (codigo, comprimento); simbolos unicos
        assert len(entries) == len(simbolos), nome
        assert len(set(simbolos)) == len(simbolos), nome + " simbolo dup"
        kraft = 0.0
        for code, ln in entries:
            assert 1 <= ln <= 16 and 0 <= code < (1 << ln), (nome, code, ln)
            kraft += 2.0 ** -ln
        assert kraft <= 1.0 + 1e-9, (nome, "Kraft", kraft)
        for i, (c1, l1) in enumerate(entries):
            for c2, l2 in entries[i + 1:]:
                n = min(l1, l2)
                assert (c1 >> (l1 - n)) != (c2 >> (l2 - n)), \
                    (nome, "prefixo", (c1, l1), (c2, l2))
        return kraft

    for cls, tab in enumerate(COEFF_TOKEN):
        max_tc = 4 if cls == 4 else 16
        esperado = {(tc, t1) for tc in range(max_tc + 1)
                    for t1 in range(min(4, tc + 1))}
        assert {(tc, t1) for _, _, tc, t1 in tab} == esperado, \
            ("coeff_token", cls, "combinacoes")
        check_vlc(f"coeff_token[{cls}]",
                  [(c, l) for c, l, _, _ in tab],
                  [(tc << 2) | t1 for _, _, tc, t1 in tab])
    for tc, tab in TOTAL_ZEROS.items():
        assert len(tab) == 17 - tc, ("total_zeros", tc, len(tab))
        check_vlc(f"total_zeros[{tc}]", tab, list(range(len(tab))))
    assert sorted(TOTAL_ZEROS) == list(range(1, 16))
    for tc, tab in TOTAL_ZEROS_CDC.items():
        assert len(tab) == 5 - tc, ("total_zeros_cdc", tc)
        check_vlc(f"total_zeros_cdc[{tc}]", tab, list(range(len(tab))))
    for zl, tab in RUN_BEFORE.items():
        esperado = 15 if zl == 7 else zl + 1
        assert len(tab) == esperado, ("run_before", zl, len(tab))
        check_vlc(f"run_before[{zl}]", tab, list(range(len(tab))))
    assert sorted(CBP_INTRA) == list(range(48))
    assert sorted(CBP_INTER) == list(range(48))
    assert len(CHROMA_QP) == 52 and CHROMA_QP[29] == 29
    assert CHROMA_QP[30:] == [29, 30, 31, 32, 32, 33, 34, 34, 35,
                              35, 36, 36, 37, 37, 37, 38, 38, 38,
                              39, 39, 39, 39]
    assert sorted(ZIGZAG4) == list(range(16))
    assert sorted(ZIGZAG2) == list(range(4))
    for nome, tab in [("alpha", DEBLOCK_ALPHA), ("beta", DEBLOCK_BETA)]:
        assert len(tab) == 52, nome
        assert all(a <= b for a, b in zip(tab, tab[1:])), nome
    for bS, linha in enumerate(DEBLOCK_TC0, 1):
        assert len(linha) == 52, ("tc0", bS)
        assert all(a <= b for a, b in zip(linha, linha[1:])), ("tc0", bS)
    for i in range(52):
        assert DEBLOCK_TC0[0][i] <= DEBLOCK_TC0[1][i] <= \
            DEBLOCK_TC0[2][i], ("tc0 ordem bS", i)


def build_tree(codes):
    """codes: lista (codigo, comprimento, simbolo) -> nos
    [filho0, filho1]; folha=0x8000|simbolo, 0=invalido.
    Mesmo padrao de make_mp3_tables.py."""
    nodes = [[0, 0]]
    for code, length, sym in codes:
        node = 0
        for i in range(length):
            bit = (code >> (length - 1 - i)) & 1
            if i == length - 1:
                assert nodes[node][bit] == 0, (code, length, sym)
                nodes[node][bit] = 0x8000 | sym
            else:
                nxt = nodes[node][bit]
                if nxt == 0:
                    nxt = len(nodes)
                    nodes.append([0, 0])
                    nodes[node][bit] = nxt
                assert not nxt & 0x8000, (code, length, sym)
                node = nxt
    return nodes


def emit_bytes(out, name, vals, per=16):
    out.append(f"{name}:")
    for i in range(0, len(vals), per):
        out.append("    .byte " + ",".join(str(v) for v in vals[i:i + per]))


def emit_hwords(out, name, vals, per=12):
    out.append(f"{name}:")
    for i in range(0, len(vals), per):
        out.append("    .hword " + ",".join(str(v) for v in vals[i:i + per]))


def emit_trees(out, off_name, nodes_name, tables):
    """tables: lista de listas (codigo, comprimento,
    simbolo) ou None (raiz 0). Emite offsets e nos."""
    all_nodes = []
    offs = []
    for tab in tables:
        if tab is None:
            offs.append(0)
            continue
        base = len(all_nodes) // 2  # indice de no, nao de hword
        offs.append(base)
        for left, right in build_tree(tab):
            all_nodes.append(
                left if left & 0x8000 or left == 0 else base + left)
            all_nodes.append(
                right if right & 0x8000 or right == 0 else base + right)
    emit_hwords(out, off_name, offs)
    # nos como pares .hword: achatar [l0,r0,l1,r1,...]
    flat = []
    for i in range(0, len(all_nodes), 2):
        flat.extend(all_nodes[i:i + 2])
    out.append(f"{nodes_name}:  // {len(flat) // 2} nos")
    for i in range(0, len(flat), 12):
        out.append("    .hword " + ",".join(str(v) for v in flat[i:i + 12]))
    return len(flat) // 2


def render():
    audit()
    out = []
    out.append("// h264_tables.inc - GERADO por "
               "tools/make_h264_tables.py")
    out.append("// Constantes padrao ITU-T H.264; nao editar a mao.")
    out.append("// Formato das arvores VLC e dos simbolos: ver o")
    out.append("// cabecalho de tools/make_h264_tables.py.")
    out.append('.section .rodata,"a",@progbits')
    out.append(".align 2")
    emit_trees(out, "h264_cavlc_ct_off", "h264_cavlc_ct_nodes",
               [[(c, l, (tc << 2) | t1) for c, l, tc, t1 in tab]
                for tab in COEFF_TOKEN])
    emit_trees(out, "h264_cavlc_tz_off", "h264_cavlc_tz_nodes",
               [None] + [[(c, l, tz) for tz, (c, l) in
                          enumerate(TOTAL_ZEROS[tc])]
                         for tc in range(1, 16)])
    emit_trees(out, "h264_cavlc_tz_cdc_off", "h264_cavlc_tz_cdc_nodes",
               [None] + [[(c, l, tz) for tz, (c, l) in
                          enumerate(TOTAL_ZEROS_CDC[tc])]
                         for tc in range(1, 4)])
    emit_trees(out, "h264_cavlc_rb_off", "h264_cavlc_rb_nodes",
               [None] + [[(c, l, rb) for rb, (c, l) in
                          enumerate(RUN_BEFORE[zl])]
                         for zl in range(1, 8)])
    emit_bytes(out, "h264_cbp_intra", CBP_INTRA)
    emit_bytes(out, "h264_cbp_inter", CBP_INTER)
    emit_bytes(out, "h264_chroma_qp", CHROMA_QP)
    emit_bytes(out, "h264_norm_adjust",
               [v for linha in NORM_ADJUST for v in linha])
    emit_bytes(out, "h264_zigzag4", ZIGZAG4)
    emit_bytes(out, "h264_zigzag2", ZIGZAG2)
    emit_bytes(out, "h264_default_scaling4_intra",
               DEFAULT_SCALING4_INTRA)
    emit_bytes(out, "h264_default_scaling4_inter",
               DEFAULT_SCALING4_INTER)
    emit_bytes(out, "h264_deblock_alpha", DEBLOCK_ALPHA)
    emit_bytes(out, "h264_deblock_beta", DEBLOCK_BETA)
    emit_bytes(out, "h264_deblock_tc0",
               [v for linha in DEBLOCK_TC0 for v in linha])
    emit_bytes(out, "h264_level_threshold", LEVEL_THRESHOLD)
    return "\n".join(out) + "\n"


def main(argv):
    texto = render()
    destino = os.path.join(ROOT, "h264_tables.inc")
    if "--stdout" in argv:
        sys.stdout.write(texto)
        return 0
    if "--check" in argv:
        try:
            atual = open(destino).read()
        except OSError:
            print(f"FALHA: {destino} nao existe; gerar com "
                  "python3 tools/make_h264_tables.py")
            return 1
        if atual != texto:
            print(f"FALHA: {destino} diverge do gerado "
                  f"({len(atual)} vs {len(texto)} bytes); "
                  "regenerar ou auditar a diferenca")
            return 1
        print(f"OK h264_tables.inc confere com o gerado "
              f"({len(texto)} bytes)")
        return 0
    with open(destino, "w") as f:
        f.write(texto)
    print(f"h264_tables.inc escrito: {len(texto)} bytes "
          "(auditoria interna passou)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
