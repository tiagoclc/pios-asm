#!/usr/bin/env python3
"""Capturas v0.13 no Unicorn (rotuladas no nome/relatorio).

O QEMU raspi3b nao monta o SD neste controlador; as interfaces
dependentes de disco sao capturadas com o kernel inteiro no
Unicorn, disco PiOSFS v4 esparso de 2 GiB (exemplos + fabrica,
19 aplicativos) e framebuffer em RAM. Nao e captura de Pi
real nem de QEMU. Login/troca de senha e raspi4b sao capturas
QEMU separadas (tools/test_login_qemu.py,
tools/test_raspi4b_qemu.py).

Novidades v0.13: Terminal com a shell pish e comandos reais
digitados (08: uname, aritmetica/brace, ls, zip/zip -l);
Navegador (66 pagina inicial real about:home; 67 pagina
HTTPS INJETADA no Unicorn, rotulada no ecra e no nome --
sem rede, nao prova TLS nem ligacao real; 68/69 paineis de
favoritos/historico com entradas de teste injetadas e
rotuladas; 70 localizar real (Ctrl+F) sobre a pagina
injetada; 71 painel de download com progresso injetado e
rotulado); menu contextual do Gerenciador com Compactar
(ZIP)/Extrair aqui (32 e 72); Configuracoes com a seccao
Navegador (73) e Sobre na versao 0.13 (44).

A captura 62 mostra a configuracao do e-mail com as portas
seguras (465/993, TLS 1.3). Wi-Fi (36/36b/63/65):
redes/estado INJETADOS no Unicorn, rotulados no proprio
ecra ("Unicorn: redes de teste injetadas" / "Unicorn: ...
(injetado)"); nao sao redes reais nem ligacao real. A 64 e
o estado real sem driver/firmware no Unicorn (lista vazia,
erro dito) e a 56 (barra) idem. A 63 mostra o Avancado
(IP manual). Video: video.mp4 (H.264 + AAC) e video.h264
(Annex B) sao os exemplos de files-exemplo/; o arquivo
High/CABAC da captura de erro e gerado pelo ffmpeg numa
copia temporaria dos exemplos (nao vai na imagem SD) so
para mostrar o erro claro.

Uso: python3 tools/capture_v13_unicorn.py [lote 1-4]
Sem lote corre tudo em serie; com lote corre so esse
quarto (processos paralelos, um Cap/kernel por lote).
Desenvolvido por tiagoclc.
"""
import importlib.util
import os
import struct
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "screenshots")
PART2_LBA = 4096

spec = importlib.util.spec_from_file_location(
    "test_piawm", os.path.join(ROOT, "tools/test_piawm.py"))
piawm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(piawm)


class SparseDisk:
    """Disco esparso por blocos de 512 B (2 GiB sem RAM)."""

    def __init__(self, total_bytes):
        self.total = total_bytes
        self.blocks = {}

    def __getitem__(self, sl):
        out = bytearray(sl.stop - sl.start)
        for off in range(sl.start // 512, (sl.stop + 511) // 512):
            blk = self.blocks.get(off)
            if blk is None:
                continue
            lo = max(sl.start, off * 512)
            hi = min(sl.stop, off * 512 + 512)
            out[lo - sl.start:hi - sl.start] = \
                blk[lo - off * 512:hi - off * 512]
        return bytes(out)

    def __setitem__(self, sl, data):
        assert sl.start % 512 == 0 and len(data) % 512 == 0
        for i in range(len(data) // 512):
            blk = bytes(data[i * 512:(i + 1) * 512])
            lba = sl.start // 512 + i
            if any(blk):
                self.blocks[lba] = blk
            else:
                self.blocks.pop(lba, None)


def make_disk(tmp):
    exemplos = os.path.join(tmp, "exemplos")
    shutil.copytree(os.path.join(ROOT, "files-exemplo"), exemplos)
    cabac = os.path.join(exemplos, "video2-high-cabac.mp4")
    subprocess.run(
        ["ffmpeg", "-v", "error", "-f", "lavfi", "-i",
         "testsrc2=size=320x240:rate=15:duration=2",
         "-c:v", "libx264", "-profile:v", "high",
         "-x264-params", "cabac=1:bframes=0",
         "-pix_fmt", "yuv420p", cabac],
        check=True, capture_output=True)
    img = os.path.join(tmp, "exemplos.img")
    subprocess.run(
        [sys.executable, os.path.join(ROOT, "tools/mkfs.py"),
         exemplos, img,
         "--size-gb", "2", "--com-fabrica"],
        check=True, capture_output=True)
    part2_bytes = os.path.getsize(img)
    disk = SparseDisk(PART2_LBA * 512 + part2_bytes)
    mbr = bytearray(512)
    ent = 446 + 16
    mbr[ent + 4] = 0x83
    struct.pack_into("<I", mbr, ent + 8, PART2_LBA)
    struct.pack_into("<I", mbr, ent + 12, part2_bytes // 512)
    mbr[510] = 0x55
    mbr[511] = 0xAA
    disk[0:512] = bytes(mbr)
    with open(img, "rb") as f:
        lba = PART2_LBA
        while True:
            chunk = f.read(1024 * 512)
            if not chunk:
                break
            if any(chunk):
                disk[lba * 512:lba * 512 + len(chunk)] = chunk
            lba += len(chunk) // 512
    return disk


class Cap:
    def __init__(self, tmp):
        code, syms = piawm.build_kernel(tmp)
        self.k = piawm.Kernel(code, syms, make_disk(tmp))
        self.syms = syms
        k = self.k
        # SP conhecido a cada chamada de topo: o desenho de
        # apps .pia standalone troca p/ a pilha do slot e o
        # pia_saved_sp global nao sobrevive a callbacks
        # aninhados (SP fica na area .pia e a chamada
        # seguinte rebenta). Repor aqui imita a iteracao
        # nova do loop da GUI; o defeito fica reportado.
        from unicorn.arm64_const import UC_ARM64_REG_SP
        _call = k.call

        def call_sp(name, *args):
            k.uc.reg_write(UC_ARM64_REG_SP,
                           piawm.BASE + piawm.MEM - 0x10000)
            return _call(name, *args)
        k.call = call_sp
        k.call("fs_mount")
        k.call("users_boot")
        k.set_word("session_uid", 0)
        k.set_word("session_role", 2)
        k.uc.mem_write(syms["session_name"], b"guard\0")
        k.call("pia_init_hooks")
        k.call("font_scan_installed")
        k.call("settings_load")
        k.call("apps_init_state")
        # PWM mapeado a zero no Unicorn: como test_media,
        # marcar som pronto p/ o audio do video arrancar
        # (som real no Pi continua por provar)
        k.set_word("snd_ready", 1)
        k.set_word("gui_ready", 0)
        k.set_word("mouse_x", 512)
        k.set_word("mouse_y", 384)
        self.shots = []

    def word(self, name, val):
        self.k.set_word(name, val)

    def get(self, name):
        return self.k.word(name)

    def call(self, name, *args):
        return self.k.call(name, *args)

    def draw(self):
        self.k.call("gui_redraw_all")
        self.k.call("cursor_draw")

    def shot(self, name):
        self.draw()
        raw = bytes(self.k.uc.mem_read(piawm.FB, 1024 * 768 * 4))
        from PIL import Image
        img = Image.frombytes("RGBA", (1024, 768), raw, "raw", "BGRA")
        path = os.path.join(OUT, name + ".png")
        img.convert("RGB").save(path)
        self.shots.append(path)
        print("captura (Unicorn)", path)
        return path

    def close_all(self):
        for i in range(23):
            self.k.call("app_close", i)
        self.word("launchpad_open", 0)
        self.word("alttab_active", 0)
        self.k.call("menu_ctx_close")
        self.word("gui_focus", -1)
        self.k.call("dock_rebuild")

    def open_app(self, app):
        self.close_all()
        self.k.call("app_raise", app)
        self.k.call("dock_rebuild")

    def key(self, ch):
        if isinstance(ch, str):
            for c in ch:
                self.k.call("gui_key", ord(c))
        else:
            self.k.call("gui_key", ch)

    def key_app(self, fn, ch):
        """Tecla direta na app com foco (term_key/browser_key).

        gui_key redesenha a janela (SSAA) a cada tecla e no
        Unicorn sao minutos por comando; o caminho da app e
        o mesmo que gui_key entrega com o foco nela.
        """
        if isinstance(ch, str):
            for c in ch:
                self.k.call(fn, ord(c))
        else:
            self.k.call(fn, ch)

    def click(self, x, y, right=False):
        self.word("mouse_x", x)
        self.word("mouse_y", y)
        self.k.call("gui_click_right" if right else "gui_click")

    def geom(self, app):
        return struct.unpack(
            "<4i", self.k.uc.mem_read(
                self.syms["win_cur"] + app * 16, 16))

    def status(self):
        raw = bytes(self.k.uc.mem_read(
            self.syms["md_status_buf"], 128))
        return raw.split(b"\0")[0].decode("utf-8", "replace")

    def abrir_midia(self, app_interno, nome):
        """Seleciona nome na biblioteca e abre (como o clique)."""
        self.call("md_scan", app_interno)
        n = self.get("md_list_count")
        raw = bytes(self.k.uc.mem_read(
            self.syms["md_list_names"], 256 * n))
        nomes = [raw[i * 256:raw.find(b"\0", i * 256)].decode()
                 for i in range(n)]
        assert nome in nomes, (nome, nomes)
        self.word("md_list_sel", nomes.index(nome))
        self.call("md_open_current", app_interno)
        self.word("md_loaded_app", app_interno)
        return nomes

    def hover_botao(self, app):
        """Mouse sobre o 1o botao de icone (legenda no canto)."""
        x, y, w, h = self.geom(app)
        self.word("mouse_x", x + 33)
        self.word("mouse_y", y + h - 28)

    def inject_wifi(self, nets):
        """Redes de teste injetadas (rotulado no ecra).

        nets: (nome, sinal %, auth) auth 0=aberta 2=WPA2
        3=WPA3 4=WPA2/3. Sem driver no Unicorn a lista real
        vem vazia; o estado diz "Unicorn: redes de teste
        injetadas" para a captura nao fingir redes reais.
        """
        k = self.k
        for j, (nm, sig, auth) in enumerate(nets):
            k.uc.mem_write(self.syms["wifi_scan_names"] + j * 33,
                           nm.encode() + b"\0")
            k.uc.mem_write(self.syms["wifi_scan_signal"] + j,
                           bytes([sig]))
            k.uc.mem_write(self.syms["wifi_scan_secure"] + j,
                           bytes([1 if auth else 0]))
            k.uc.mem_write(self.syms["wifi_scan_auth"] + j,
                           bytes([auth]))
            k.uc.mem_write(self.syms["wifi_scan_chan"] + j,
                           bytes([1 + j]))
        self.word("wifi_scan_n", len(nets))
        self.word("wifi_list_first", 0)
        self.word("wifi_advanced", 0)
        self.word("wifi_connected", 0)
        self.set_str("wifi_status_str",
                     "Unicorn: redes de teste injetadas")

    def limpar_wifi(self):
        """Volta ao estado real sem driver (lista vazia)."""
        self.word("wifi_scan_n", 0)
        self.word("wifi_sel", -1)
        self.word("wifi_list_first", 0)
        self.word("wifi_advanced", 0)
        self.word("wifi_connected", 0)
        self.set_str("wifi_status_str", "")
        self.set_str("wifi_conn_str", "")
        self.k.uc.mem_write(self.syms["wifi_pass_buf"], b"\0")

    def set_str(self, name, text):
        self.k.uc.mem_write(self.syms[name],
                            text.encode() + b"\0")

    def browser_inject_lists(self):
        """Favoritos/historico de teste INJETADOS (rotulado).

        Entradas titulo[96]+url[384] (BR_LIST_SIZE=480).
        O rotulo vai no estado do navegador (barra inferior
        visivel com o painel aberto) e no nome da captura.
        """
        favs = [("Exemplo (injetado)",
                 "https://exemplo.pt/pagina"),
                ("Wikipedia", "https://www.wikipedia.org/"),
                ("DuckDuckGo", "https://duckduckgo.com/")]
        hist = [("Exemplo HTTPS (injetado)",
                 "https://exemplo.pt/pagina"),
                ("Nova guia", "about:home"),
                ("Wikipedia", "https://www.wikipedia.org/")]
        for base, entradas in (("br_favs", favs),
                               ("br_hist", hist)):
            for j, (titulo, url) in enumerate(entradas):
                off = self.syms[base] + j * 480
                self.k.uc.mem_write(off, titulo.encode() + b"\0")
                self.k.uc.mem_write(off + 96,
                                    url.encode() + b"\0")
        self.word("br_fav_n", len(favs))
        self.word("br_hist_n", len(hist))

    def browser_inject_https(self):
        """Pagina HTTPS INJETADA (sem rede; rotulada no ecra).

        Escreve o HTML em br_page e o URL https no separador
        ativo, processa como o carregamento real (CSS/JS do
        br_process_page) e deixa o aviso na barra de estado.
        Nao prova TLS nem ligacao real.
        """
        html = (
            "<html><head><title>Exemplo HTTPS (injetado)"
            "</title><style>"
            "h1{color:#0e5a7a} .nota{background-color:#fff3d6;"
            "color:#5a3a00} a{color:#0e5a7a}"
            "</style></head><body>"
            "<h1>Página de exemplo</h1>"
            "<p class=nota>Unicorn: página HTTPS injetada "
            "para a captura, sem rede. Não prova TLS.</p>"
            "<p>O PiOS-ASM é um sistema operacional todo em "
            "assembly AArch64: o navegador, o motor HTML/CSS "
            "e o JavaScript são assembly.</p>"
            "<h2>O que ver aqui</h2><ul>"
            "<li>cadeado e endereço https na barra</li>"
            "<li>favoritos e histórico nos painéis</li>"
            "<li>localizar com Ctrl+F (assembly)</li>"
            "<li>downloads no painel próprio</li></ul>"
            "<p>Mais assembly: <a href=\"https://exemplo.pt/"
            "assembly\">assembly no exemplo</a>.</p>"
            "</body></html>")
        dados = html.encode()
        url = "https://exemplo.pt/pagina"
        self.k.uc.mem_write(self.syms["br_page"],
                            dados + b"\0")
        self.word("br_page_len", len(dados))
        tab = self.syms["br_tabs"]  # separador ativo (0)
        self.k.uc.mem_write(tab, url.encode() + b"\0")
        self.k.uc.mem_write(tab + 768,
                            "Exemplo HTTPS (injetado)".encode()
                            + b"\0")
        for off, val in ((904, 0), (908, 100), (912, 0),
                         (916, 0), (920, 200)):
            self.k.uc.mem_write(
                tab + off, struct.pack("<i", val))
        self.set_str("br_page_url", url)
        self.word("br_panel", 0)
        self.word("br_focus_mode", 0)
        self.word("br_dl_active", 0)
        self.call("br_process_page")
        self.call("br_capture_title")
        self.set_str(
            "br_status",
            "Unicorn: página HTTPS injetada (sem rede)")



def sec_a(c, k):
    # ambiente / dock / gaveta
    c.close_all()
    c.shot("01-unicorn-ambiente")
    c.open_app(15)
    c.call("app_minimize", 15)
    c.call("dock_rebuild")
    c.shot("02-unicorn-dock-minimizado")
    c.close_all()
    c.word("launchpad_open", 1)
    c.word("launchpad_page", 0)
    c.shot("03-unicorn-gaveta-pagina1")
    c.word("launchpad_page", 1)
    c.shot("04-unicorn-gaveta-pagina2")
    c.word("launchpad_page", 2)
    c.shot("05-unicorn-gaveta-pagina3")
    # roda na gaveta: baixo volta a pagina anterior a partir
    # da ultima nao; provar mudanca de pagina com a roda
    c.word("launchpad_page", 0)
    c.call("gui_mouse_wheel", -1)
    assert c.get("launchpad_page") == 1, c.get("launchpad_page")
    c.shot("06-unicorn-gaveta-roda")
    c.word("launchpad_open", 0)

    # Alt+Tab com tres janelas
    c.close_all()
    for app in (0, 15, 17):
        k.call("app_raise", app)
    c.call("alttab_open", 0)
    c.shot("07-unicorn-alt-tab")
    c.word("alttab_active", 0)

    # aplicativos internos e de fabrica
    apps = [
        (0, "08-unicorn-terminal"),
        (1, "09-unicorn-editor"),
        (2, "10-unicorn-calendario"),
        (14, "19-unicorn-3d"),
        (16, "21-unicorn-lixeira"),
    ]
    for app, name in apps:
        c.open_app(app)
        if app == 0:
            # Terminal pish: comandos reais digitados
            for cmd in (
                    "uname -a\r",
                    "echo $((6*7)) {a,b}{1,2}\r",
                    "ls /Sistema/Aplicativos | head -n 2\r",
                    "echo ola > nota.txt; zip nota.zip nota.txt\r",
                    "zip -l nota.zip\r"):
                c.key_app("term_key", cmd)
            sb = bytes(k.uc.mem_read(
                c.syms["term_sb"], c.get("term_sb_len")))
            assert b"42 a1 a2 b1 b2" in sb, sb
            assert b"nota.txt" in sb, sb
        if app == 1:
            c.key_app("pia_wm_dispatch_key",
                      "PiOS-ASM v0.13\nEditor de texto em assembly.\n"
                      "Roda do mouse rola o texto.")
        c.shot(name)

    # Calculadora com %: 200+10% =
    c.open_app(3)
    c.key("200+10%=")
    c.shot("11-unicorn-calculadora-porcento")

    # Campo Minado: abrir celulas do centro
    c.open_app(5)
    x, y, w, h = c.geom(5)
    for dx, dy in ((150, 150), (190, 150), (150, 190),
                   (230, 190), (190, 230)):
        c.click(x + dx, y + dy)
    c.shot("12-unicorn-campo-minado")

    # Relogio: abas (clicar nas abas do topo do conteudo)
    c.open_app(4)
    c.shot("13-unicorn-relogio-relogio")
    x, y, w, h = c.geom(4)
    # abas em fila no topo; clicar 2a/3a/4a posicao provavel
    for i, nome in enumerate(
            ("alarme", "cronometro", "timer"), start=1):
        c.click(x + 105 + i * 116, y + 49)
        c.shot(f"14-unicorn-relogio-{nome}")

    # Monitor
    c.open_app(6)
    c.shot("15-unicorn-monitor")


def sec_b(c, k):
    # MIDI / Imagens / Musica / Video / Planilha / Slides
    c.open_app(7)
    c.shot("16-unicorn-midi")
    c.open_app(8)
    c.shot("17-unicorn-imagens-galeria")
    c.key("\x1b[B\x1b[B\r")
    c.shot("18-unicorn-imagens-foto")
    c.hover_botao(8)
    c.shot("18b-unicorn-imagens-hover")
    c.open_app(11)
    c.word("mouse_x", 512)
    c.word("mouse_y", 384)
    c.call("md_scan", 13)
    c.shot("20-unicorn-video-biblioteca")
    c.abrir_midia(13, "video.avi")
    c.key("\x1b[C\x1b[C")
    c.shot("20b-unicorn-video-player")
    c.hover_botao(11)
    c.shot("20c-unicorn-video-hover")
    # H.264 MP4 com audio AAC: procurar, tocar, capturar
    c.abrir_midia(13, "video.mp4")
    c.call("md_video_seek", 30)
    x, y, w, h = c.geom(11)
    c.click(x + 33, y + h - 28)      # botao Tocar
    assert c.get("vid_playing") == 1, c.status()
    assert c.get("vid_cur") >= 29, c.get("vid_cur")
    c.word("mouse_x", 512)
    c.word("mouse_y", 384)
    c.shot("59-unicorn-video-h264-mp4-audio")
    c.click(x + 33, y + h - 28)      # pausar
    # H.264 Annex B (mudo dito)
    c.abrir_midia(13, "video.h264")
    c.call("md_video_seek", 30)
    c.click(x + 33, y + h - 28)
    assert c.get("vid_playing") == 1, c.status()
    c.word("mouse_x", 512)
    c.word("mouse_y", 384)
    c.shot("60-unicorn-video-h264-annexb")
    c.click(x + 33, y + h - 28)      # pausar
    # High/CABAC: erro claro, sem fingir que toca
    c.abrir_midia(13, "video2-high-cabac.mp4")
    if c.get("vid_playing") == 0 and \
            "CABAC" not in c.status() and \
            "perfil" not in c.status():
        c.click(x + 33, y + h - 28)  # tentar tocar
    assert c.get("vid_playing") == 0, c.status()
    assert ("CABAC" in c.status() or
            "perfil" in c.status() or
            "fatia" in c.status()), c.status()
    c.word("mouse_x", 512)
    c.word("mouse_y", 384)
    c.shot("61-unicorn-video-erro-high-cabac")
    c.open_app(12)
    c.shot("22-unicorn-planilha")
    c.open_app(13)
    c.shot("23-unicorn-apresentacoes")

    # Musica MP3/AAC/M4A: selecionar na biblioteca ordenada
    c.open_app(9)
    for nome, arquivo in (("teste.mp3", "24-unicorn-musica-mp3"),
                          ("exemplo.aac", "25-unicorn-musica-aac"),
                          ("exemplo.m4a", "26-unicorn-musica-m4a")):
        c.abrir_midia(10, nome)
        c.shot(arquivo)
        if nome == "teste.mp3":
            c.hover_botao(9)
            c.shot("24b-unicorn-musica-hover")


def sec_c(c, k):
    # E-mail: importar exemplos de Downloads e listar/ler
    c.open_app(10)
    buf = k.scratch("/Usuário/Downloads")
    c.call("mail_import_dir", buf)
    c.call("mail_db_refresh_list")
    c.shot("27-unicorn-email-lista")
    x, y, w, h = c.geom(10)
    c.click(x + 220, y + 150, right=True)
    c.shot("29-unicorn-email-menu-contextual")
    k.call("menu_ctx_close")
    c.key("\r")
    c.shot("28-unicorn-email-leitura-html")
    # compositor com anexo: Voltar, Escrever, campos, anexo
    c.click(x + 60, y + 49)
    c.click(x + 180, y + 49)
    c.set_str("mail_cmp_to", "alguem@exemplo.pt")
    c.set_str("mail_cmp_subject", "Ola do PiOS-ASM")
    c.set_str("mail_cmp_body", "Mensagem escrita no compositor.")
    c.word("mail_cmp_focus", 2)
    for ch in "Mensagem escrita no compositor.":
        c.call("mail_key", 10, ord(ch))
    c.word("mail_cmp_scroll", 0)
    c.shot("30-unicorn-email-compositor")
    buf = k.scratch("/Usuário/Documentos/nota.txt")
    c.call("mail_compose_add_attachment", buf)
    c.word("mail_cmp_scroll", 0)
    c.shot("30-unicorn-email-compositor-anexo")

    # configuracao do e-mail: portas seguras TLS (v0.11+)
    # (465 SMTPS / 993 IMAPS; sem senha na captura)
    campos = ["smtp.exemplo.com", "465", "imap.exemplo.com",
              "993", "eu@exemplo.com", "", "eu@exemplo.com"]
    for i, valor in enumerate(campos):
        k.uc.mem_write(c.syms["mail_cfg_fields"] + i * 64,
                       valor.encode() + b"\0")
    c.word("mail_mode", 3)          # MAIL_MODE_CONFIG
    c.word("mouse_x", 512)
    c.word("mouse_y", 384)
    c.shot("62-unicorn-email-configuracao-segura")
    c.word("mail_mode", 0)

    # Gerenciador: arvore, menu direito, barra de menus, roda
    c.open_app(15)
    c.shot("31-unicorn-gerenciador-arvore")
    x, y, w, h = c.geom(15)
    c.click(x + 420, y + 180, right=True)
    c.shot("32-unicorn-gerenciador-menu-direito")
    k.call("menu_ctx_close")
    c.click(x + 60, y + 48)
    c.shot("33-unicorn-gerenciador-barra-menus")
    k.call("menu_ctx_close")
    c.word("mouse_x", x + 420)
    c.word("mouse_y", y + 220)
    c.call("gui_mouse_wheel", -1)
    c.shot("34-unicorn-gerenciador-roda")
    c.shot("52-unicorn-gerenciador-piosfs-v4-2gb")

    # Configuracoes: 13 secoes (a 14a, Navegador, e a
    # captura 73 no fim, p/ nao renumerar as restantes)
    secoes = [
        "rede", "wifi", "bluetooth", "som", "aparencia",
        "data-e-hora", "armazenamento", "aplicativos",
        "fontes", "sobre", "idioma", "usuarios", "ssh",
    ]
    # contas de exemplo p/ a seccao Usuarios
    for nm, papel in (("admin1", 1), ("maria", 0)):
        c.set_str("up_name_buf", nm)
        c.set_str("up_pass_buf", "senha-teste")
        k.uc.mem_write(c.syms["wifi_pass_buf"], b"s" * 16)
        c.call("users_create", c.syms["up_name_buf"], papel,
               c.syms["up_pass_buf"], 11,
               c.syms["wifi_pass_buf"], 200)
    k.uc.mem_write(c.syms["up_name_buf"], b"\0")
    k.uc.mem_write(c.syms["up_pass_buf"], b"\0")
    c.open_app(17)
    for i, nome in enumerate(secoes):
        c.word("set_section", i)
        c.word("set_status", 0)
        if nome == "wifi":
            # dados de teste injetados (rotulado no
            # Estado): sem driver a lista real vem vazia
            c.inject_wifi([("CasaTeste", 82, 2),
                           ("CafeAberto", 45, 0),
                           ("Vizinho5G", 63, 3)])
            c.call("settings_action", 501, 0)
            k.uc.mem_write(c.syms["wifi_pass_buf"],
                           b"segredo-teste\0")
        if nome == "ssh":
            # servidor ativado na captura (sem rede no
            # Unicorn: estado "A aguardar rede")
            c.word("cfg_ssh_on", 1)
        c.shot(f"{35 + i:02d}-unicorn-configuracoes-{nome}")
        if nome == "armazenamento":
            c.shot(
                "53-unicorn-configuracoes-armazenamento-v4-2gb")
        if nome == "wifi":
            # lista longa injetada (rotulado): rolagem
            c.inject_wifi(
                [(f"RedeTeste{j:02d}", 40 + j,
                  (2, 0, 3, 4)[j % 4]) for j in range(14)])
            c.word("wifi_sel", -1)
            c.shot("36b-unicorn-configuracoes-wifi-lista-longa")
            c.limpar_wifi()

    # fonte mais larga e mais estreita aplicadas
    for nome, arquivo in (
            ("DejaVu Sans Mono", "48-unicorn-fonte-dejavu-mono"),
            ("Liberation Serif", "49-unicorn-fonte-liberation-serif")):
        c.set_str("cfg_font_name", nome)
        c.call("font_ui_set_by_name", c.syms["cfg_font_name"])
        c.call("font_ui_set_size", 15)
        c.word("set_section", 4)
        c.shot(arquivo)
    # voltar a fonte padrao e aplicar ingles
    c.set_str("cfg_font_name", "")
    c.call("font_ui_set_by_name", c.syms["cfg_font_name"])
    c.word("cfg_idioma", 1)
    c.close_all()
    c.word("launchpad_open", 1)
    c.word("launchpad_page", 0)
    c.shot("50-unicorn-ingles-gaveta")
    c.word("launchpad_open", 0)
    k.call("app_raise", 17)
    c.word("set_section", 9)
    c.shot("51-unicorn-ingles-configuracoes")
    c.word("cfg_idioma", 0)

    # barra superior: ambiente, menus sobre janela, max.
    c.close_all()
    c.word("mouse_x", 512)
    c.word("mouse_y", 384)
    c.shot("54-unicorn-ambiente-barra-superior")
    c.open_app(17)
    c.word("set_section", 0)
    for menu, arquivo in (
            (3, "55-unicorn-barra-menu-volume-sobre-janela"),
            (1, "56-unicorn-barra-menu-wifi"),
            (4, "57-unicorn-barra-menu-relogio")):
        c.call("topbar_menu_open", menu)
        c.shot(arquivo)
        c.call("topbar_menu_close")
    c.call("app_toggle_max", 17)
    c.shot("58-unicorn-janela-maximizada-sob-barra")
    c.call("app_toggle_max", 17)

    # Wi-Fi: avancado (IP manual), estado real sem
    # driver e barra com ligacao injetada rotulada
    c.open_app(17)
    c.word("set_section", 1)
    c.word("set_status", 0)
    c.inject_wifi([("CasaTeste", 82, 2),
                   ("CafeAberto", 45, 0),
                   ("Vizinho5G", 63, 3)])
    c.word("wifi_advanced", 1)
    c.word("mouse_x", 512)
    c.word("mouse_y", 384)
    c.shot("63-unicorn-configuracoes-wifi-avancado")
    c.limpar_wifi()
    c.shot("64-unicorn-configuracoes-wifi-sem-driver")
    # barra: conectado so com estado injetado e dito
    # (lista injetada tambem, p/ o fundo ser coerente)
    c.inject_wifi([("CasaTeste", 82, 2),
                   ("CafeAberto", 45, 0),
                   ("Vizinho5G", 63, 3)])
    c.word("wifi_connected", 1)
    c.set_str("wifi_conn_str",
              "Unicorn: CasaTeste (injetado)")
    c.call("topbar_menu_open", 1)
    c.shot("65-unicorn-barra-menu-wifi-conectado-injetado")
    c.call("topbar_menu_close")
    c.limpar_wifi()


def sec_d(c, k):
    # Navegador (app 18, v0.13): inicio real, HTTPS
    # injetado rotulado, paineis, localizar, download
    c.open_app(18)
    c.call("browser_on_open")
    c.word("mouse_x", 512)
    c.word("mouse_y", 384)
    c.shot("66-unicorn-navegador-inicio")
    c.browser_inject_lists()
    c.browser_inject_https()
    c.shot("67-unicorn-navegador-https-injetado")
    c.set_str("br_status",
              "Unicorn: favoritos de teste injetados")
    c.word("br_panel", 1)
    c.shot("68-unicorn-navegador-favoritos-injetado")
    c.set_str("br_status",
              "Unicorn: histórico de teste injetado")
    c.word("br_panel", 2)
    c.shot("69-unicorn-navegador-historico-injetado")
    c.word("br_panel", 0)
    c.set_str("br_status",
              "Unicorn: página HTTPS injetada (sem rede)")
    c.key_app("browser_key", 6)     # Ctrl+F real
    assert c.get("br_focus_mode") == 2
    c.key_app("browser_key", "assembly")
    c.shot("70-unicorn-navegador-localizar-injetado")
    c.word("br_focus_mode", 0)
    c.set_str("br_find_buf", "")
    c.call("html_find_set", 0)
    # download: progresso injetado, rotulado no estado
    c.set_str("br_status",
              "Unicorn: download de teste injetado")
    c.word("br_dl_active", 1)
    c.word("br_dl_bytes", 184320)
    c.word("br_panel", 4)
    c.shot("71-unicorn-navegador-download-injetado")
    c.word("br_dl_active", 0)
    c.word("br_panel", 0)

    # Gerenciador: menu contextual com ZIP (clique alto
    # p/ o menu de 10 itens caber inteiro no ecra)
    c.open_app(15)
    x, y, w, h = c.geom(15)
    c.click(x + 420, y + 170, right=True)
    c.shot("72-unicorn-gerenciador-menu-zip")
    k.call("menu_ctx_close")

    # Configuracoes: seccao Navegador (14a)
    c.open_app(17)
    c.word("set_section", 13)
    c.word("set_status", 0)
    c.word("mouse_x", 512)
    c.word("mouse_y", 384)
    c.shot("73-unicorn-configuracoes-navegador")



def main():
    # lotes paralelos: capture_v13_unicorn.py [1|2|3|4]
    # sem argumento corre os 4 lotes em serie neste processo.
    lote = int(sys.argv[1]) if len(sys.argv) > 1 else 0
    os.makedirs(OUT, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        c = Cap(tmp)
        k = c.k
        for n, fn in enumerate((sec_a, sec_b, sec_c, sec_d), 1):
            if lote in (0, n):
                fn(c, k)
    print(f"{len(c.shots)} capturas Unicorn em {OUT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
