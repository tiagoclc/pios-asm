#!/usr/bin/env python3
"""Renderiza PNGs 1024x768 da GUI do PiOS-ASM v0.5 (gui.S + apps.S).

LEGADO: nao atualizado para a v0.6 (18 apps, gestor de janelas,
gaveta de 3 paginas). As imagens v0.6 em screens/ sao capturas
reais do QEMU, nao saidas desta ferramenta.

Ambiente limpo sem ícones, dock inferior estilo macOS com
magnificação e gaveta de apps estilo Launchpad.

Ferramenta de PC, só biblioteca padrão. Não é uma captura do Pi:
reimplementa em Python as mesmas primitivas de desenho do assembly
(fill_rect, fill_circle por scanlines, fill_rounded_rect,
gradient_rect com interpolação por canal truncada como o sdiv,
draw_line com blocos 3x3, texto 8x16 transparente/com fundo e
escala 2), com as mesmas constantes de cor, geometria, textos e
glifos extraídos de font.inc. Serve para mostrar a interface sem
hardware; se gui.S/apps.S mudarem, atualizar aqui as constantes.

Uso:  python3 tools/render_screens.py [pasta_saida]
Saída predefinida: screens/ na raiz do projeto.
"""
import re
import struct
import sys
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
W, H = 1024, 768

# --- paleta (gui.S / apps.S) ---
DESK_TOP, DESK_BOT = 0x0E4A5A, 0x052633
DESK_RING, DESK_DISC = 0x146173, 0x0B3D4C
DOCK_BODY, DOCK_GLOSS = 0x0A2E3A, 0x14424F
WIN_BODY, WIN_BORDER, WIN_SHADOW = 0xF2EDE3, 0x0B2E3A, 0x04202B
TITLE2, TITLE2L = 0x5A6B70, 0x7E9296
CLOSE, CLOSE_DARK, CLOSE_GLOSS = 0xD94F3D, 0xA93424, 0xE87A64
WHITE, BLACK = 0xFFFFFF, 0x101E24
AMBER, AMBER_L = 0xE88B3A, 0xFFB35C
MUTED, TEAL_L = 0x9FB8BE, 0x17708A
INK, COL_MUTED, PAPER = 0x17323B, 0x5F747A, 0xFFFFFF
BTN, BTN_GLOSS, BTN_EDGE, BTN_SHADOW = 0xE9E2D2, 0xF7F2E6, 0xB4A888, 0xCFC6B4
RED, GREEN, BLUE, GREY, LIGHT = 0xD94F3D, 0x1E7A4F, 0x20508A, 0x9FB0B4, 0xEFE9DA
PANEL, PANEL_TX = 0x10262F, 0xBFE3C8
TEAL, AMBER_C, AMBER_LC = 0x0E4A5A, 0xE88B3A, 0xFFC65C
GLOSS_TEAL, GLOSS_RED = 0x35A4BC, 0xE87A64

# id: (título, curto, (x, y, w, h), cor escura, cor clara)
APPS = [
    ("Terminal", "Terminal", (60, 60, 460, 300), 0x0E4A5A, 0x1B7A8C),
    ("Sobre", "Sobre", (560, 140, 380, 260), 0x6B5A7A, 0x8E7AA3),
    ("Editor de Texto", "Editor", (90, 50, 700, 520), 0x1E7A4F, 0x35A468),
    ("Calendario", "Calend.", (180, 60, 560, 480), 0x7A3E6E, 0xA35C93),
    ("Calculadora", "Calc.", (620, 80, 320, 460), 0xC05A1E, 0xE88B3A),
    ("Relogio", "Relogio", (120, 90, 420, 480), 0x20508A, 0x3A74B8),
    ("Minesweeper", "Minas", (260, 40, 460, 560), 0xA93424, 0xD94F3D),
]
TERM, ABOUT, EDITOR, CAL, CALC, CLOCK, MINES = range(7)


def load_font():
    text = (ROOT / "font.inc").read_text()
    data = []
    for line in text.splitlines():
        m = re.match(r"\s*\.byte\s+([0-9,]+)", line)
        if m:
            data.extend(int(v) for v in m.group(1).split(","))
    assert len(data) == 95 * 16, f"font.inc: {len(data)} bytes, esperado {95*16}"
    return data


FONT = load_font()


def trunc_div(a, b):
    """Divisão inteira truncada para zero, como o sdiv do AArch64."""
    q = abs(a) // abs(b)
    return q if (a < 0) == (b < 0) else -q


class Canvas:
    def __init__(self):
        self.px = bytearray(W * H * 3)

    def fill_rect(self, x, y, w, h, color):
        # Como o fill_rect do assembly: origem fora do ecrã (incl.
        # negativa, que lá é um unsigned enorme) não desenha nada.
        if x < 0 or y < 0 or x >= W or y >= H or w == 0 or h == 0:
            return
        w = min(w, W - x)
        h = min(h, H - y)
        r, g, b = (color >> 16) & 255, (color >> 8) & 255, color & 255
        row = bytes((r, g, b)) * w
        for yy in range(y, y + h):
            off = (yy * W + x) * 3
            self.px[off:off + w * 3] = row

    def fill_circle(self, cx, cy, rad, color):
        for dy in range(-rad, rad + 1):
            rem = rad * rad - dy * dy
            dx = 0
            while (dx + 1) * (dx + 1) <= rem:
                dx += 1
            x, w = cx - dx, 2 * dx + 1
            if x < 0:
                w += x
                x = 0
            if w > 0 and cy + dy >= 0:
                self.fill_rect(x, cy + dy, w, 1, color)

    def fill_rounded_rect(self, x, y, w, h, rad, color):
        rad = min(rad, w // 2, h // 2)
        self.fill_rect(x + rad, y, w - 2 * rad, h, color)
        self.fill_rect(x, y + rad, rad, h - 2 * rad, color)
        self.fill_rect(x + w - rad, y + rad, rad, h - 2 * rad, color)
        for cx, cy in ((x + rad, y + rad), (x + w - rad - 1, y + rad),
                       (x + rad, y + h - rad - 1),
                       (x + w - rad - 1, y + h - rad - 1)):
            self.fill_circle(cx, cy, rad, color)

    def gradient_rect(self, x, y, w, h, top, bottom):
        den = max(h - 1, 1)
        for i in range(h):
            color = 0
            for shift in (16, 8, 0):
                ct = (top >> shift) & 255
                cb = (bottom >> shift) & 255
                color |= (ct + trunc_div((cb - ct) * i, den)) << shift
            self.fill_rect(x, y + i, w, 1, color)

    def draw_line(self, x0, y0, x1, y1, color):
        steps = max(abs(x1 - x0), abs(y1 - y0))
        if steps == 0:
            return
        for i in range(steps + 1):
            x = x0 + trunc_div((x1 - x0) * i, steps)
            y = y0 + trunc_div((y1 - y0) * i, steps)
            self.fill_rect(x, y, 3, 3, color)

    def text(self, x, y, s, color, scale=1, bg=None):
        """draw_text_xy (bg dado) / draw_text_t / draw_text_s."""
        cx = x
        for ch in s:
            code = ord(ch)
            if not 32 <= code <= 126:
                continue
            glyph = FONT[(code - 32) * 16:(code - 32) * 16 + 16]
            for gy, bits in enumerate(glyph):
                for gx in range(8):
                    on = bits >> (7 - gx) & 1
                    if on:
                        self.fill_rect(cx + gx * scale, y + gy * scale,
                                       scale, scale, color)
                    elif bg is not None:
                        self.fill_rect(cx + gx * scale, y + gy * scale,
                                       scale, scale, bg)
            cx += 8 * scale

    def char(self, x, y, ch, color, scale=1):
        self.text(x, y, ch, color, scale=scale)

    def save_png(self, path):
        raw = b"".join(b"\x00" + bytes(self.px[y * W * 3:(y + 1) * W * 3])
                       for y in range(H))

        def chunk(tag, data):
            return (struct.pack(">I", len(data)) + tag + data
                    + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF))

        png = (b"\x89PNG\r\n\x1a\n"
               + chunk(b"IHDR", struct.pack(">IIBBBBB", W, H, 8, 2, 0, 0, 0))
               + chunk(b"IDAT", zlib.compress(raw, 9))
               + chunk(b"IEND", b""))
        path.write_bytes(png)


# --- peças da interface (espelho de gui.S/apps.S) ---

def draw_button(c, x, y, w, h, label, face=BTN, gloss=BTN_GLOSS,
                ink=INK, scale=1):
    c.fill_rounded_rect(x + 2, y + 3, w, h, 8, BTN_SHADOW)
    c.fill_rounded_rect(x, y, w, h, 8, BTN_EDGE)
    c.fill_rounded_rect(x + 1, y + 1, w - 2, h - 2, 7, face)
    c.fill_rounded_rect(x + 3, y + 3, w - 6, h // 2 - 2, 6, gloss)
    c.fill_rect(x + 8, y + h - 4, w - 16, 2, BTN_EDGE)
    tx = x + (w - len(label) * 8 * scale) // 2
    ty = y + (h - 16 * scale) // 2
    c.text(tx, ty, label, ink, scale=scale)


def draw_window(c, app_id, focused):
    title, _, (x, y, w, h), dark, light = APPS[app_id]
    if not focused:
        dark, light = TITLE2, TITLE2L
    c.fill_rounded_rect(x + 6, y + 8, w, h, 12, WIN_SHADOW)
    c.fill_rounded_rect(x, y, w, h, 12, WIN_BORDER)
    c.fill_rounded_rect(x + 2, y + 2, w - 4, h - 4, 10, WIN_BODY)
    c.fill_rounded_rect(x + 2, y + 2, w - 4, 36, 10, dark)
    c.fill_rect(x + 2, y + 28, w - 4, 10, WIN_BODY)
    c.gradient_rect(x + 12, y + 4, w - 24, 22, light, dark)
    c.fill_rect(x + 2, y + 26, w - 4, 2, AMBER)
    c.text(x + 15, y + 7, title, WIN_BORDER)
    c.text(x + 14, y + 6, title, WHITE)
    cx, cy = x + w - 14, y + 14
    c.fill_circle(cx, cy + 1, 11, CLOSE_DARK)
    c.fill_circle(cx, cy, 11, CLOSE)
    c.fill_circle(cx, cy - 5, 5, CLOSE_GLOSS)
    c.text(cx - 4, cy - 8, "X", WHITE)


def draw_icon_glyph(c, app_id, x, y):
    cx, cy = x + 28, y + 28
    if app_id == TERM:
        c.fill_rounded_rect(x + 8, y + 12, 40, 32, 6, PANEL)
        c.text(x + 14, y + 20, ">_", PANEL_TX)
        c.fill_rect(x + 30, y + 34, 8, 3, AMBER_C)
    elif app_id == ABOUT:
        c.fill_circle(cx, cy, 17, WHITE)
        c.fill_circle(cx, cy, 14, APPS[app_id][4])
        c.char(cx - 4, cy - 8, "i", WHITE)
    elif app_id == EDITOR:
        c.fill_rounded_rect(x + 14, y + 8, 28, 40, 4, PAPER)
        c.fill_rect(x + 19, y + 16, 18, 2, GREY)
        c.fill_rect(x + 19, y + 24, 18, 2, GREY)
        c.fill_rect(x + 19, y + 32, 12, 2, GREY)
        c.draw_line(x + 18, y + 44, x + 38, y + 26, AMBER_C)
        c.fill_circle(x + 18, y + 44, 2, INK)
    elif app_id == CAL:
        c.fill_rounded_rect(x + 8, y + 12, 40, 36, 5, PAPER)
        c.fill_rounded_rect(x + 8, y + 12, 40, 12, 5, RED)
        c.fill_rect(x + 8, y + 19, 40, 5, RED)
        for i in range(6):
            col, row = i % 3, i // 3
            c.fill_rect(x + 15 + col * 10, y + 29 + row * 9, 5, 5,
                        AMBER_C if i == 4 else TEAL_L)
    elif app_id == CALC:
        c.fill_rounded_rect(x + 12, y + 8, 32, 40, 6, PANEL)
        c.fill_rect(x + 17, y + 13, 22, 8, PANEL_TX)
        for i in range(9):
            col, row = i % 3, i // 3
            c.fill_rect(x + 17 + col * 8, y + 26 + row * 8, 5, 5,
                        AMBER_C if i == 8 else WHITE)
    elif app_id == CLOCK:
        c.fill_circle(cx, cy, 19, TEAL)
        c.fill_circle(cx, cy, 16, PAPER)
        c.draw_line(cx, cy, cx - 8, cy + 7, INK)
        c.draw_line(cx, cy, cx - 11, cy - 6, TEAL_L)
        c.fill_circle(cx, cy, 3, AMBER_C)
    else:  # MINES: bomba com espigões e rastilho
        c.draw_line(cx - 18, cy + 3, cx + 14, cy + 3, BLACK)
        c.draw_line(cx - 2, cy - 13, cx - 2, cy + 19, BLACK)
        c.draw_line(cx - 14, cy - 9, cx + 10, cy + 15, BLACK)
        c.fill_circle(cx - 2, cy + 3, 14, BLACK)
        c.fill_circle(cx - 7, cy - 2, 3, WHITE)
        c.draw_line(cx - 2, cy - 11, cx + 8, cy - 18, AMBER_C)
        c.fill_circle(cx + 10, cy - 19, 3, AMBER_L)


# Dock estilo macOS (constantes de apps.S): itens 0=gaveta,
# 1..7=apps; centros x gaveta 220, apps 300+id*62, cy=722.
DOCK_X, DOCK_Y, DOCK_W, DOCK_H, DOCK_CY = 178, 684, 668, 80, 722


def dock_center(item):
    return 220 if item == 0 else 300 + (item - 1) * 62


def draw_dock_tile(c, item, size):
    cx = dock_center(item)
    x, y = cx - size // 2, DOCK_CY - size // 2
    if item == 0:
        dark, light = TEAL, TEAL_L
    else:
        dark, light = APPS[item - 1][3], APPS[item - 1][4]
    c.fill_rounded_rect(x + 2, y + 3, size, size, 14, WIN_SHADOW)
    c.fill_rounded_rect(x, y, size, size, 14, dark)
    c.fill_rounded_rect(x + 2, y + 2, size - 4, size - 4, 12, light)
    c.fill_rounded_rect(x + 2, y + size - 16, size - 4, 14, 10, dark)
    if item == 0:
        for i in range(9):
            col, row = i % 3, i // 3
            c.fill_rounded_rect(cx - 18 + col * 14,
                                DOCK_CY - 18 + row * 14, 10, 10, 3,
                                AMBER_LC if i == 4 else WHITE)
    else:
        draw_icon_glyph(c, item - 1, cx - 28, DOCK_CY - 28)


def draw_dock(c, open_ids, hover=-1, uptime="UP 02:31"):
    c.fill_rounded_rect(DOCK_X + 3, DOCK_Y + 5, DOCK_W, DOCK_H, 24,
                        WIN_SHADOW)
    c.fill_rounded_rect(DOCK_X, DOCK_Y, DOCK_W, DOCK_H, 24, TEAL_L)
    c.fill_rounded_rect(DOCK_X + 2, DOCK_Y + 2, DOCK_W - 4,
                        DOCK_H - 4, 22, DOCK_BODY)
    c.fill_rounded_rect(DOCK_X + 14, DOCK_Y + 5, DOCK_W - 28, 16, 8,
                        DOCK_GLOSS)
    c.fill_rect(252, DOCK_Y + 18, 2, 44, TEAL_L)
    c.fill_rect(706, DOCK_Y + 18, 2, 44, TEAL_L)
    for item in range(8):
        if item == hover:
            continue
        size = 62 if hover >= 0 and abs(item - hover) == 1 else 56
        draw_dock_tile(c, item, size)
    if hover >= 0:
        draw_dock_tile(c, hover, 72)
    for app_id in open_ids:
        c.fill_circle(dock_center(app_id + 1), DOCK_Y + DOCK_H - 8,
                      3, AMBER_L)
    # relógio em cápsula à direita dentro do dock
    c.fill_rounded_rect(718, 700, 120, 44, 22, TEAL_L)
    c.fill_rounded_rect(720, 702, 116, 40, 20, 0x0B3542)
    c.text(746, 714, uptime, WHITE)
    if hover >= 0:
        label = "Apps" if hover == 0 else APPS[hover - 1][1]
        w = len(label) * 8 + 20
        x = dock_center(hover) - w // 2
        c.fill_rounded_rect(x + 2, DOCK_Y - 35, w, 24, 12, WIN_SHADOW)
        c.fill_rounded_rect(x, DOCK_Y - 38, w, 24, 12, TEAL_L)
        c.fill_rounded_rect(x + 1, DOCK_Y - 37, w - 2, 22, 11, DOCK_BODY)
        c.text(x + 10, DOCK_Y - 34, label, WHITE)


def draw_launchpad(c, open_ids):
    """Gaveta de apps estilo Launchpad (draw_launchpad)."""
    c.gradient_rect(0, 0, W, H, 0x0A3542, 0x041C26)
    for cx, cy, r, color in ((900, 110, 190, 0x0E3D4C),
                             (900, 110, 184, 0x08303E),
                             (60, 700, 150, 0x0E3D4C),
                             (60, 700, 144, 0x08303E)):
        c.fill_circle(cx, cy, r, color)
    c.text(480, 54, "Apps", WHITE, scale=2)
    c.text(412, 96, "Clique abre - Esc/q fecha", MUTED)
    for app_id, (title, _, _, dark, light) in enumerate(APPS):
        row, col = divmod(app_id, 4)
        cx, cy = 212 + col * 200, 250 + row * 220
        c.fill_rounded_rect(cx - 50, cy - 58, 104, 104, 24, WIN_SHADOW)
        c.fill_rounded_rect(cx - 52, cy - 62, 104, 104, 24, dark)
        c.fill_rounded_rect(cx - 50, cy - 60, 100, 100, 22, light)
        c.fill_rounded_rect(cx - 50, cy + 14, 100, 26, 16, dark)
        draw_icon_glyph(c, app_id, cx - 28, cy - 38)
        tx = cx - len(title) * 4
        c.text(tx, cy + 55, title, WIN_SHADOW)
        c.text(tx, cy + 54, title, WHITE)
        if app_id in open_ids:
            c.fill_circle(cx, cy + 80, 3, AMBER_L)
    c.fill_circle(512, 690, 4, AMBER_L)


CURSOR = [
    0b100000000000, 0b110000000000, 0b111000000000, 0b111100000000,
    0b111110000000, 0b111111000000, 0b111111100000, 0b111111110000,
    0b111111111000, 0b111111111100, 0b111111000000, 0b111011100000,
    0b110001110000, 0b100000111000, 0b000000111000, 0b000000011100,
    0b000000011100, 0b000000001100, 0b000000000000,
]


def draw_cursor(c, x, y):
    for row, mask in enumerate(CURSOR):
        for col in range(12):
            if mask >> (11 - col) & 1:
                color = BLACK if col == 0 or row == 0 else WHITE
                c.fill_rect(x + col, y + row, 1, 1, color)


def draw_desktop(c):
    c.gradient_rect(0, 0, W, H, DESK_TOP, DESK_BOT)
    for cx, cy, r, color in ((900, 110, 190, DESK_RING),
                             (900, 110, 184, DESK_DISC),
                             (900, 110, 120, DESK_RING),
                             (900, 110, 115, DESK_DISC),
                             (60, 700, 150, DESK_RING),
                             (60, 700, 144, DESK_DISC)):
        c.fill_circle(cx, cy, r, color)
    c.fill_circle(760, 250, 5, AMBER)
    c.fill_circle(820, 330, 3, AMBER_L)
    c.fill_circle(180, 640, 4, AMBER)
    c.text(838, 34, "PiOS-ASM", WHITE, scale=2)
    c.text(838, 70, "100% assembly AArch64", MUTED)


# --- conteúdo de cada app (estados plausíveis, desenho igual) ---

TERM_LINES = [
    "PiOS-ASM v0.5 - GUI em assembly",
    "Dock em baixo abre apps. l: gaveta.",
    "Move: w/a/s/d ou setas (maiusc. rapido)",
    "Espaco/Enter: clique   Esc: largar foco",
    "q ou Ctrl-Q: sair p/ shell",
]
ABOUT_LINES = [
    "Raspberry Pi 3, AArch64, sem C.",
    "Apps: Editor, Calendario, Calc,",
    "Relogio e Minesweeper.",
    "SD/PiOSFS e USB: ver shell (help).",
]


def draw_term(c):
    c.fill_rounded_rect(78, 104, 424, 220, 10, BTN_SHADOW)
    c.fill_rounded_rect(76, 102, 428, 220, 10, PANEL)
    c.fill_rounded_rect(76, 102, 428, 6, 3, TEAL_L)
    for i, line in enumerate(TERM_LINES):
        c.text(92, 122 + i * 26, line, PANEL_TX)
    c.text(92, 282, "pios> _", AMBER_LC)


def draw_about(c):
    c.fill_circle(603, 203, 27, BTN_SHADOW)
    c.fill_circle(600, 200, 27, AMBER_C)
    c.fill_circle(600, 192, 20, AMBER_LC)
    c.text(584, 184, "Pi", INK, scale=2)
    c.text(644, 182, "PiOS-ASM", INK, scale=2)
    c.text(644, 216, "v0.5 - 100% assembly", COL_MUTED)
    c.fill_rect(580, 242, 340, 2, BTN_EDGE)
    for i, line in enumerate(ABOUT_LINES):
        c.text(580, 256 + i * 26, line, INK)


EDITOR_TEXT = (
    "Notas da loja\n"
    "\n"
    "Cafe a 0,70 euros, aberto 24 horas.\n"
    "Em frente ao LIDL, em Pombal.\n"
    "\n"
    "- Repor stock de snacks\n"
    "- Verificar a maquina de cafe\n"
    "- Publicar no Instagram\n"
    "\n"
    "Escrito no editor do PiOS-ASM."
)
ED_X, ED_Y, ED_TX, ED_TY, ED_ROWS, ED_LINE_H = 90, 50, 140, 118, 22, 18


def draw_editor(c):
    draw_button(c, ED_X + 16, ED_Y + 36, 110, 26, "Abrir",
                face=TEAL_L, gloss=GLOSS_TEAL, ink=WHITE)
    draw_button(c, ED_X + 136, ED_Y + 36, 110, 26, "Guardar",
                face=AMBER_C, gloss=AMBER_LC, ink=INK)
    c.text(ED_X + 260, ED_Y + 41, "Ficheiro: nota.txt", COL_MUTED)
    paper_h = ED_ROWS * ED_LINE_H + 8
    c.fill_rounded_rect(ED_X + 14, ED_Y + 67, 656, paper_h, 10, BTN_SHADOW)
    c.fill_rounded_rect(ED_X + 12, ED_Y + 64, 656, paper_h, 10, BTN_EDGE)
    c.fill_rounded_rect(ED_X + 14, ED_Y + 66, 652, paper_h - 4, 9, PAPER)
    c.fill_rounded_rect(ED_X + 14, ED_Y + 66, 30, paper_h - 4, 9, LIGHT)
    c.fill_rect(ED_X + 30, ED_Y + 66, 14, paper_h - 4, LIGHT)
    c.fill_rect(ED_X + 44, ED_Y + 66, 1, paper_h - 4, BTN_EDGE)
    lines = EDITOR_TEXT.split("\n")
    for row in range(min(ED_ROWS, len(lines))):
        num = str(row + 1)
        c.text(ED_X + 36 - len(num) * 8, ED_TY + row * ED_LINE_H,
               num, COL_MUTED)
        c.text(ED_TX, ED_TY + row * ED_LINE_H, lines[row][:76], INK)
    # cursor âmbar no fim do texto, com o caráter por cima
    cur_line, cur_col = len(lines) - 1, len(lines[-1])
    cx = ED_TX + cur_col * 8
    cy = ED_TY + cur_line * ED_LINE_H
    c.fill_rounded_rect(cx, cy, 8, 16, 3, AMBER_LC)
    c.fill_rect(ED_X + 16, ED_Y + 478, 668, 2, BTN_EDGE)
    c.text(ED_X + 16, ED_Y + 486, "Bytes:", COL_MUTED)
    c.text(ED_X + 72, ED_Y + 486, str(len(EDITOR_TEXT)), COL_MUTED)
    c.text(ED_X + 536, ED_Y + 486, "Esc larga o foco", COL_MUTED)


CAL_X, CAL_Y = 180, 60
MONTHS = ["Janeiro", "Fevereiro", "Marco", "Abril", "Maio", "Junho",
          "Julho", "Agosto", "Setembro", "Outubro", "Novembro", "Dezembro"]
WEEKDAYS = ["Dom", "Seg", "Ter", "Qua", "Qui", "Sex", "Sab"]
MONTH_DAYS = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]


def is_leap(y):
    return y % 4 == 0 and (y % 100 != 0 or y % 400 == 0)


def days_in_month(y, m):
    return 29 if m == 2 and is_leap(y) else MONTH_DAYS[m - 1]


def weekday_first(y, m):
    """0=domingo; dias desde 2000-01-01 (sábado=6), como no assembly."""
    acc = 6
    for yy in range(2000, y):
        acc += 365 + (1 if is_leap(yy) else 0)
    for mm in range(1, m):
        acc += days_in_month(y, mm)
    return acc % 7


def draw_calendar(c, year=2026, month=12, today=31):
    draw_button(c, CAL_X + 16, CAL_Y + 36, 48, 26, "<<")
    draw_button(c, CAL_X + 70, CAL_Y + 36, 40, 26, "<")
    draw_button(c, CAL_X + 450, CAL_Y + 36, 40, 26, ">")
    draw_button(c, CAL_X + 496, CAL_Y + 36, 48, 26, ">>")
    name = MONTHS[month - 1]
    tx = CAL_X + 280 - (len(name) * 8 + 40) // 2
    c.text(tx, CAL_Y + 41, name, INK)
    c.text(tx + 1, CAL_Y + 41, name, INK)
    c.text(tx + len(name) * 8 + 8, CAL_Y + 41, str(year), INK)
    c.fill_rect(CAL_X + 240, CAL_Y + 60, 80, 3, AMBER_C)
    c.fill_rounded_rect(CAL_X + 16, CAL_Y + 70, 512, 24, 12, LIGHT)
    for col, wd in enumerate(WEEKDAYS):
        c.text(CAL_X + 40 + col * 72, CAL_Y + 74, wd,
               RED if col in (0, 6) else COL_MUTED)
    first = weekday_first(year, month)
    for day in range(1, days_in_month(year, month) + 1):
        cell = first + day - 1
        row, col = divmod(cell, 7)
        x = CAL_X + 16 + col * 72
        y = CAL_Y + 100 + row * 44
        c.fill_rounded_rect(x, y, 68, 40, 8, BTN_EDGE)
        c.fill_rounded_rect(x + 1, y + 1, 66, 38, 7,
                            AMBER_LC if day == today else PAPER)
        num = str(day)
        nx = x + (30 if day < 10 else 26)
        c.text(nx, y + 12, num, RED if col in (0, 6) else INK)
        if day == today:
            c.text(nx + 1, y + 12, num, INK)
            c.fill_circle(x + 34, y + 33, 3, RED)
    draw_button(c, CAL_X + 16, CAL_Y + 392, 90, 26, "Hoje",
                face=AMBER_C, gloss=AMBER_LC, ink=INK)
    for i, label in enumerate(("Base +1d", "Base +1m", "Base +1a")):
        draw_button(c, CAL_X + 116 + i * 100, CAL_Y + 392, 90, 26, label)
    c.text(CAL_X + 16, CAL_Y + 430,
           "Sem RTC: base 2026-12-31 + uptime. ,/. muda mes.", COL_MUTED)


CALC_X, CALC_Y = 620, 80
CALC_LABELS = ["7", "8", "9", "/", "4", "5", "6", "*",
               "1", "2", "3", "-", "C", "0", "=", "+"]


def draw_calc(c, acc=1234, op="+", entry=567):
    c.fill_rounded_rect(CALC_X + 18, CALC_Y + 47, 288, 56, 10, BTN_SHADOW)
    c.fill_rounded_rect(CALC_X + 16, CALC_Y + 44, 288, 56, 10, PANEL)
    c.fill_rounded_rect(CALC_X + 16, CALC_Y + 44, 288, 6, 3, TEAL_L)
    expr = str(acc)
    c.text(CALC_X + 28, CALC_Y + 52, expr, GREY)
    c.char(CALC_X + 36 + len(expr) * 8, CALC_Y + 52, op, AMBER_LC)
    val = str(entry)
    c.text(CALC_X + 292 - len(val) * 16, CALC_Y + 62, val, WHITE, scale=2)
    for i, label in enumerate(CALC_LABELS):
        col, row = i % 4, i // 4
        x = CALC_X + 16 + col * 72
        y = CALC_Y + 116 + row * 72
        if col == 3:
            face, gloss, ink = TEAL_L, GLOSS_TEAL, WHITE
        elif label == "C":
            face, gloss, ink = RED, GLOSS_RED, WHITE
        elif label == "=":
            face, gloss, ink = AMBER_C, AMBER_LC, INK
        else:
            face, gloss, ink = BTN, BTN_GLOSS, INK
        draw_button(c, x, y, 64, 64, label, face=face, gloss=gloss,
                    ink=ink, scale=2)


CLK_X, CLK_Y, CLK_CX, CLK_CY = 120, 90, 330, 290
TRIG60 = [(0, 256), (27, 255), (53, 250), (79, 243), (104, 234),
          (128, 222), (150, 207), (171, 190), (190, 171), (207, 150),
          (222, 128), (234, 104), (243, 79), (250, 53), (255, 27),
          (256, 0), (255, -27), (250, -53), (243, -79), (234, -104),
          (222, -128), (207, -150), (190, -171), (171, -190),
          (150, -207), (128, -222), (104, -234), (79, -243),
          (53, -250), (27, -255), (0, -256), (-27, -255), (-53, -250),
          (-79, -243), (-104, -234), (-128, -222), (-150, -207),
          (-171, -190), (-190, -171), (-207, -150), (-222, -128),
          (-234, -104), (-243, -79), (-250, -53), (-255, -27),
          (-256, 0), (-255, 27), (-250, 53), (-243, 79), (-234, 104),
          (-222, 128), (-207, 150), (-190, 171), (-171, 190),
          (-150, 207), (-128, 222), (-104, 234), (-79, 243),
          (-53, 250), (-27, 255)]


def hand_endpoint(step, length):
    sin, cos = TRIG60[step]
    return (CLK_CX + (sin * length >> 8), CLK_CY - (cos * length >> 8))


def draw_clock(c, hh=20, mm=47, ss=12):
    c.fill_circle(CLK_CX + 4, CLK_CY + 6, 152, BTN_SHADOW)
    c.fill_circle(CLK_CX, CLK_CY, 152, TEAL)
    c.fill_circle(CLK_CX, CLK_CY, 144, PAPER)
    c.fill_circle(CLK_CX, CLK_CY, 138, LIGHT)
    c.fill_circle(CLK_CX, CLK_CY, 134, PAPER)
    for step in range(60):
        x, y = hand_endpoint(step, 128)
        if step % 5 == 0:
            c.fill_rect(x - 2, y - 2, 8, 8, INK)
        else:
            c.fill_rect(x, y, 3, 3, GREY)
    c.text(CLK_CX - 8, CLK_CY - 124, "12", COL_MUTED)
    c.char(CLK_CX + 112, CLK_CY - 8, "3", COL_MUTED)
    c.char(CLK_CX - 4, CLK_CY + 108, "6", COL_MUTED)
    c.char(CLK_CX - 120, CLK_CY - 8, "9", COL_MUTED)
    hx, hy = hand_endpoint((hh % 12) * 5 + mm // 12, 82)
    c.draw_line(CLK_CX, CLK_CY, hx, hy, INK)
    mx, my = hand_endpoint(mm, 118)
    c.draw_line(CLK_CX, CLK_CY, mx, my, TEAL_L)
    tx, ty = hand_endpoint((ss + 30) % 60, 26)
    c.draw_line(CLK_CX, CLK_CY, tx, ty, RED)
    sx, sy = hand_endpoint(ss, 130)
    c.draw_line(CLK_CX, CLK_CY, sx, sy, RED)
    c.fill_circle(CLK_CX, CLK_CY, 8, AMBER_C)
    c.fill_circle(CLK_CX, CLK_CY, 3, INK)
    c.fill_rounded_rect(CLK_X + 142, CLK_Y + 361, 140, 32, 16, BTN_SHADOW)
    c.fill_rounded_rect(CLK_X + 140, CLK_Y + 358, 140, 32, 16, PANEL)
    c.text(CLK_X + 146, CLK_Y + 358, f"{hh:02d}:{mm:02d}:{ss:02d}",
           WHITE, scale=2)
    draw_button(c, CLK_X + 90, CLK_Y + 400, 100, 30, "+1 hora",
                face=TEAL_L, gloss=GLOSS_TEAL, ink=WHITE)
    draw_button(c, CLK_X + 230, CLK_Y + 400, 100, 30, "+1 min",
                face=AMBER_C, gloss=AMBER_LC, ink=INK)


MN_X, MN_Y, MN_GX, MN_GY, MN_CELL = 260, 40, 50, 84, 40
MINE_NUM_COLORS = [0x20508A, 0x1E7A4F, 0xD94F3D, 0x6B5A7A,
                   0xC05A1E, 0x17708A, 0x17323B, 0x5F747A]
# Tabuleiro a meio do jogo: 10 minas, 3 bandeiras, flood-fill a
# partir de dois cliques (como mines_reveal) + casas soltas.
MN_MINES = {(0, 4), (1, 1), (1, 7), (2, 5), (3, 3),
            (4, 8), (5, 2), (6, 6), (7, 0), (8, 4)}
MN_FLAGS = {(1, 1), (2, 5), (6, 6)}


def mn_count(r, col):
    return sum((r + dr, col + dc) in MN_MINES
               for dr in (-1, 0, 1) for dc in (-1, 0, 1)
               if (dr, dc) != (0, 0))


def mn_revealed():
    revealed = set()
    stack = [(8, 8), (0, 0), (4, 4), (4, 0), (0, 8), (2, 8)]
    while stack:
        r, col = stack.pop()
        if (r, col) in revealed or (r, col) in MN_FLAGS:
            continue
        revealed.add((r, col))
        if mn_count(r, col) == 0:
            for dr in (-1, 0, 1):
                for dc in (-1, 0, 1):
                    nr, nc = r + dr, col + dc
                    if 0 <= nr < 9 and 0 <= nc < 9:
                        stack.append((nr, nc))
    return revealed


def draw_flag(c, x, y):
    c.fill_rect(x + 17, y + 8, 3, 22, INK)
    c.fill_rect(x + 20, y + 8, 12, 4, RED)
    c.fill_rect(x + 20, y + 12, 9, 4, RED)
    c.fill_rect(x + 20, y + 16, 6, 3, RED)
    c.fill_rect(x + 12, y + 30, 14, 3, INK)


def draw_mine(c, x, y):
    cx, cy = x + 19, y + 19
    c.draw_line(cx - 12, cy, cx + 12, cy, BLACK)
    c.draw_line(cx, cy - 12, cx, cy + 12, BLACK)
    c.draw_line(cx - 9, cy - 9, cx + 9, cy + 9, BLACK)
    c.draw_line(cx - 9, cy + 9, cx + 9, cy - 9, BLACK)
    c.fill_circle(cx, cy, 10, BLACK)
    c.fill_circle(cx - 4, cy - 4, 2, WHITE)


def draw_mines(c):
    draw_button(c, MN_X + 50, MN_Y + 36, 140, 28, "Novo jogo",
                face=AMBER_C, gloss=AMBER_LC, ink=INK)
    c.text(MN_X + 210, MN_Y + 42, "A jogar", TEAL_L)
    c.text(MN_X + 211, MN_Y + 42, "A jogar", TEAL_L)
    c.fill_rounded_rect(MN_X + 338, MN_Y + 36, 80, 28, 14, PANEL)
    c.text(MN_X + 346, MN_Y + 42, "Minas:", WHITE)
    c.text(MN_X + 402, MN_Y + 42, str(10 - len(MN_FLAGS)), AMBER_LC)
    c.fill_rounded_rect(MN_X + 46, MN_Y + 81, 372, 372, 12, BTN_SHADOW)
    c.fill_rounded_rect(MN_X + 44, MN_Y + 78, 372, 372, 12, 0xDCD2BC)
    revealed = mn_revealed()
    for r in range(9):
        for col in range(9):
            x = MN_X + MN_GX + col * MN_CELL
            y = MN_Y + MN_GY + r * MN_CELL
            if (r, col) in revealed:
                c.fill_rounded_rect(x, y, 38, 38, 7, BTN_EDGE)
                c.fill_rounded_rect(x + 1, y + 1, 36, 36, 6, BTN_GLOSS)
                n = mn_count(r, col)
                if n:
                    c.char(x + 11, y + 3, str(n),
                           MINE_NUM_COLORS[n - 1], scale=2)
            else:
                c.fill_rounded_rect(x, y, 38, 38, 7, TEAL)
                c.fill_rounded_rect(x + 1, y + 1, 36, 36, 6, TEAL_L)
                c.fill_rounded_rect(x + 3, y + 3, 32, 14, 6, GLOSS_TEAL)
                if (r, col) in MN_FLAGS:
                    draw_flag(c, x, y)
    c.text(MN_X + 50, MN_Y + 464,
           "Clique revela. Botao direito ou f: bandeira.", COL_MUTED)
    c.text(MN_X + 50, MN_Y + 488,
           "n: novo jogo. Primeira casa e segura.", COL_MUTED)


CONTENT = {TERM: draw_term, ABOUT: draw_about, EDITOR: draw_editor,
           CAL: draw_calendar, CALC: draw_calc, CLOCK: draw_clock,
           MINES: draw_mines}


def scene(open_order, focus, cursor, hover=-1):
    """Ambiente limpo + janelas (fundo->topo) + dock + cursor."""
    c = Canvas()
    draw_desktop(c)
    for app_id in open_order:
        draw_window(c, app_id, app_id == focus)
        CONTENT[app_id](c)
    draw_dock(c, set(open_order), hover=hover)
    draw_cursor(c, *cursor)
    return c


def scene_launchpad(open_order, cursor):
    """Gaveta de apps aberta em ecrã inteiro."""
    c = Canvas()
    draw_launchpad(c, set(open_order))
    draw_cursor(c, *cursor)
    return c


SCENES = [
    # arranque: Terminal e Sobre abertas, cursor sobre o
    # ícone do Editor no dock (magnificação + etiqueta)
    ("01-ambiente.png", scene, ([ABOUT, TERM], TERM, (424, 722), 3)),
    ("02-editor.png", scene, ([EDITOR], EDITOR, (850, 620))),
    ("03-calendario.png", scene, ([CAL], CAL, (800, 600))),
    ("04-calculadora.png", scene, ([CALC], CALC, (560, 300))),
    ("05-relogio.png", scene, ([CLOCK], CLOCK, (600, 520))),
    ("06-minesweeper.png", scene, ([MINES], MINES, (760, 560))),
    ("07-terminal.png", scene, ([TERM], TERM, (560, 420))),
    ("08-gaveta-apps.png", scene_launchpad, ([TERM, ABOUT], (512, 600))),
]


def main():
    out = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "screens"
    out.mkdir(parents=True, exist_ok=True)
    for name, fn, args in SCENES:
        fn(*args).save_png(out / name)
        print(f"{out / name}  {W}x{H}")


if __name__ == "__main__":
    main()
