#!/usr/bin/env python3
# Teste Unicorn do e-mail rico (mail.S + html.S):
# render HTML p/ framebuffer, MIME, editor, anexos ida-e-volta
# (guardar em Downloads), email.db (importar/listar/buscar/
# apagar+compactar/reabrir/integridade/exportar).
# Desenvolvido por tiagoclc
import os, struct, subprocess, sys, tempfile, zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EX = os.path.join(ROOT, "files-exemplo")

STUBS = r"""
.section .text,"ax",@progbits
.globl fill_rect, font_p_tables, draw_text_t, draw_text_p
.globl draw_button, fill_rounded_rect
.globl fs_read_path, fs_write_path, fs_write_file, fs_read_file
.globl fs_mkdir, fs_list_path, fs_stat_path, fs_move, fs_delete_tree
.globl tcp_connect, tcp_send, tcp_recv, tcp_close, tcp_abort
.globl tls_connect, tls_send, tls_recv, tls_close
.globl tls_upgrade, tls_last_error, tls_last_x509_error
.globl tls_set_alpn, net_resolve, tcp_rx_count
.globl net_parse_ip, net_parse_dec, net_now_ms, net_poll
.globl net_memcpy, net_memset, uptime_seconds, pia_api_http_get
.globl md_decode_image, md_load_name, md_open_loaded
.globl sh_load_csv, sl_load_prs, app_raise, app_on_open, editor_load
.globl bnet_close, wcss_compute, wcss_inherit
bnet_close:  // sem Navegador: pool vazio; CSS desligado
wcss_compute:
wcss_inherit:
    ret
font_p_tables:
    cmp w0,#1
    b.eq 1f
    cmp w0,#2
    b.eq 2f
    ldr x0,=font_p0_adv
    ldr x1,=font_p0_off
    ldr x2,=font_p0_bmp
    ldr x3,=font_p0_h
    ldr w3,[x3]
    ret
1:  ldr x0,=font_p1_adv
    ldr x1,=font_p1_off
    ldr x2,=font_p1_bmp
    ldr x3,=font_p1_h
    ldr w3,[x3]
    ret
2:  ldr x0,=font_p2_adv
    ldr x1,=font_p2_off
    ldr x2,=font_p2_bmp
    ldr x3,=font_p2_h
    ldr w3,[x3]
    ret
fill_rect:
    cmp w2,#0
    b.le 9f
    cmp w3,#0
    b.le 9f
    mov w5,#0
1:  cmp w5,w3
    b.ge 9f
    add w6,w1,w5
    cmp w6,#0
    b.lt 3f
    cmp w6,#768
    b.ge 3f
    mov w7,#0
2:  cmp w7,w2
    b.ge 3f
    add w8,w0,w7
    cmp w8,#0
    b.lt 4f
    cmp w8,#1024
    b.ge 4f
    ldr x9,=fb_ptr
    ldr x9,[x9]
    mov w10,#4096
    mul w10,w6,w10
    add x9,x9,x10
    str w4,[x9,w8,uxtw #2]
4:  add w7,w7,#1
    b 2b
3:  add w5,w5,#1
    b 1b
9:  ret
draw_text_t: ret
draw_text_p: ret
draw_button: ret
fill_rounded_rect: ret
fs_read_path: ret
fs_write_path: ret
fs_write_file: ret
fs_read_file: ret
fs_mkdir: ret
fs_list_path: ret
fs_stat_path: ret
fs_move: ret
fs_delete_tree: ret
tcp_connect: ret
tcp_send: ret
tcp_recv: ret
tcp_close: ret
tcp_abort: ret
// TLS doble: este teste e do motor de e-mail/HTML; o TLS
// real prova-se em test_tls*.py. Regista ALPN p/ conferir
// que o e-mail limpa a oferta antes de ligar.
tls_set_alpn:
    ldr x9,=stub_tls_alpn_len
    str w1,[x9]
    mov w0,#0
    ret
tls_connect:
    ldr x9,=stub_tls_alpn_at_connect
    ldr x10,=stub_tls_alpn_len
    ldr w10,[x10]
    str w10,[x9]
    mov w0,#-2
    ret
tls_upgrade:
    ldr x9,=stub_tls_alpn_at_connect
    ldr x10,=stub_tls_alpn_len
    ldr w10,[x10]
    str w10,[x9]
    mov w0,#-2
    ret
tls_send: mov w0,#-1
    ret
tls_recv: mov w0,#-1
    ret
tls_close: ret
tls_last_error: mov w0,#-2
    ret
tls_last_x509_error: mov w0,#0
    ret
net_resolve: mov w0,#-1
    ret
net_parse_ip: ret
net_parse_dec: ret
net_now_ms: ret
net_poll: ret
net_memcpy:
    mov w3,#0
1:  cmp w3,w2
    b.ge 2f
    ldrb w4,[x1,x3]
    strb w4,[x0,x3]
    add w3,w3,#1
    b 1b
2:  ret
net_memset:
    mov w3,#0
1:  cmp w3,w2
    b.ge 2f
    strb w1,[x0,x3]
    add w3,w3,#1
    b 1b
2:  ret
uptime_seconds: ret
pia_api_http_get: ret
md_decode_image: ret
md_load_name: ret
md_open_loaded: ret
sh_load_csv: ret
sl_load_prs: ret
app_raise: ret
menu_ctx_open: ret
app_on_open: ret
editor_load: ret
.section .data,"aw",@progbits
stub_tls_alpn_len: .word 8
stub_tls_alpn_at_connect: .word -1
tcp_rx_count: .word 0

.align 3
.globl fb_ptr, fb_pitch, clip_on, clip_x0, clip_x1, clip_y0, clip_y1
.globl draw_off_x, draw_off_y, win_content_x, win_content_y
.globl win_content_w, win_content_h, win_cur_x, win_cur_y
.globl tcp_state, tcp_eof, tcp_err, cal_base_year, cal_base_month
.globl cal_base_day, clock_offset, ed_filename
fb_ptr: .quad stub_fb
fb_pitch: .word 4096
clip_on: .word 0
clip_x0: .word 0
clip_y0: .word 0
clip_x1: .word 1024
clip_y1: .word 768
draw_off_x: .word 0
draw_off_y: .word 0
win_content_x: .word 0
win_content_y: .word 0
win_content_w: .word 900
win_content_h: .word 600
win_cur_x: .word 0
win_cur_y: .word 0
tcp_state: .word 0
tcp_eof: .word 0
tcp_err: .word 0
cal_base_year: .word 2027
cal_base_month: .word 1
cal_base_day: .word 1
clock_offset: .quad 36000
ed_filename: .space 128
.section .bss,"aw",@nobits
.align 3
.globl stub_fb, md_file_buf, md_file_len, md_img_buf, md_img_w, md_img_h
stub_fb: .space 1024*768*4
md_file_buf: .space 2097152
md_file_len: .word 0
md_img_w: .word 0
md_img_h: .word 0
.align 3
md_img_buf: .space 1024*768*4
.include "font_prop.inc"
.section .text,"ax",@progbits
"""

LINK = """SECTIONS {
  . = 0x100000;
  .text : { *(.text) }
  .rodata : { *(.rodata) }
  .data : { *(.data) }
  .bss : { *(.bss) }
}
"""

fails = []
def check(nome, cond, extra=""):
    print(("OK   " if cond else "FALHA") + f" {nome} {extra}")
    if not cond:
        fails.append(nome)

def main():
    from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN, UC_HOOK_CODE
    from unicorn.arm64_const import (UC_ARM64_REG_X0, UC_ARM64_REG_X1,
        UC_ARM64_REG_X2, UC_ARM64_REG_X3, UC_ARM64_REG_X30,
        UC_ARM64_REG_SP, UC_ARM64_REG_PC)
    tmp = tempfile.mkdtemp(prefix="pios-mail-test-")
    src = os.path.join(tmp, "test.S")
    with open(src, "w") as f:
        f.write(STUBS)
        f.write(open(os.path.join(ROOT, "mail.S")).read())
    ld = os.path.join(tmp, "link.ld"); open(ld, "w").write(LINK)
    obj = os.path.join(tmp, "test.o"); elf = os.path.join(tmp, "test.elf")
    binp = os.path.join(tmp, "test.bin")
    subprocess.run(["clang", "--target=aarch64-none-elf", "-I", ROOT,
                    "-c", src, "-o", obj], check=True)
    subprocess.run(["ld.lld", "-T", ld, obj, "-o", elf],
                   check=True, capture_output=True)
    subprocess.run(["ld.lld", "--oformat=binary", "-T", ld, obj,
                    "-o", binp], check=True)
    out = subprocess.run(["nm", elf], capture_output=True, text=True).stdout
    syms = {}
    for line in out.splitlines():
        p = line.split()
        if len(p) == 3:
            syms[p[2]] = int(p[0], 16)

    BASE, MEM = 0x100000, 128 * 1024 * 1024
    SENT = BASE + MEM - 0x1000
    BUF = BASE + MEM - 0x200000
    uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
    uc.mem_map(BASE, MEM)
    uc.mem_write(BASE, open(binp, "rb").read())
    uc.reg_write(UC_ARM64_REG_SP, BASE + MEM - 0x10000)

    # --- FS em memoria ---
    fs = {}
    for nome in sorted(os.listdir(EX)):
        if nome.endswith(".eml"):
            fs["/" + nome] = open(os.path.join(EX, nome), "rb").read()
    fs["/Usuário/relatorio.txt"] = b"Vendas do dia: 29,40 EUR\n"
    fs["/Usuário/logo.png"] = open(os.path.join(EX, "teste.png"), "rb").read()
    dirs = {"/", "/Usuário", "/Documentos"}
    raised = []

    def cstr(addr, maxlen=512):
        data = uc.mem_read(addr, maxlen)
        return data.split(b"\0")[0].decode("utf-8", "replace")

    def decode_png_stub():
        n = struct.unpack("<I", uc.mem_read(syms["md_file_len"], 4))[0]
        data = bytes(uc.mem_read(syms["md_file_buf"], n))
        if data[:8] != b"\x89PNG\r\n\x1a\n":
            return -1
        pos, idat, w, h = 8, b"", 0, 0
        while pos < len(data):
            ln = struct.unpack(">I", data[pos:pos+4])[0]
            typ = data[pos+4:pos+8]
            if typ == b"IHDR":
                w, h = struct.unpack(">II", data[pos+8:pos+16])
            elif typ == b"IDAT":
                idat += data[pos+8:pos+8+ln]
            pos += 12 + ln
        raw = zlib.decompress(idat)
        px = bytearray()
        stride = w * 3 + 1
        for y in range(h):
            row = raw[y*stride+1:(y+1)*stride]
            for x in range(w):
                r, g, b = row[x*3:x*3+3]
                px += struct.pack("<I", (r << 16) | (g << 8) | b)
        uc.mem_write(syms["md_img_buf"], bytes(px))
        uc.mem_write(syms["md_img_w"], struct.pack("<I", w))
        uc.mem_write(syms["md_img_h"], struct.pack("<I", h))
        return 0

    def hook(uc_, addr, size, _):
        name = rev.get(addr)
        if name is None:
            return
        x0 = uc_.reg_read(UC_ARM64_REG_X0)
        x1 = uc_.reg_read(UC_ARM64_REG_X1)
        x2 = uc_.reg_read(UC_ARM64_REG_X2)
        x3 = uc_.reg_read(UC_ARM64_REG_X3)
        ret = None
        if name in ("fs_read_path", "fs_read_file"):
            path = cstr(x0)
            data = fs.get(path)
            if data is None:  # fallback nome base
                base = "/" + path.rsplit("/", 1)[-1]
                data = fs.get(base)
            if data is None:
                ret = -1
            else:
                n = min(len(data), x2 & 0xFFFFFFFF)
                uc_.mem_write(x1, data[:n])
                ret = n
        elif name in ("fs_write_path", "fs_write_file"):
            path = cstr(x0)
            fs[path] = bytes(uc_.mem_read(x1, x2 & 0xFFFFFFFF))
            ret = x2 & 0xFFFFFFFF
        elif name == "fs_mkdir":
            dirs.add(cstr(x0)); ret = 0
        elif name == "fs_list_path":
            path = cstr(x0).rstrip("/") or "/"
            entries = []
            for p in sorted(fs):
                parent = p.rsplit("/", 1)[0] or "/"
                if parent == path:
                    entries.append((p.rsplit("/", 1)[-1], len(fs[p]), 0))
            for d in sorted(dirs):
                if d == path:
                    continue
                parent = d.rsplit("/", 1)[0] or "/"
                if parent == path:
                    entries.append((d.rsplit("/", 1)[-1], 0, 1))
            entries = entries[:(x2 & 0xFFFFFFFF)]
            for i, (nome, tam, tipo) in enumerate(entries):
                # dirent v4 alargado: 288B, nome[256],
                # tamanho u64@256, pai@264, tipo u8@268
                ent = bytearray(288)
                nb = nome.encode()[:255]
                ent[:len(nb)] = nb
                struct.pack_into("<Q", ent, 256, tam)
                ent[268] = tipo
                uc_.mem_write(x1 + i * 288, bytes(ent))
            ret = len(entries)
        elif name == "md_decode_image":
            ret = decode_png_stub()
        elif name == "pia_api_http_get":
            ret = -22
        elif name == "uptime_seconds":
            ret = 3600
        elif name == "net_now_ms":
            ret = 123456
        elif name == "app_raise":
            raised.append(x0 & 0xFFFFFFFF); ret = 0
        elif name in ("tcp_connect", "tcp_send", "tcp_recv"):
            ret = 0
        elif name in ("md_load_name", "md_open_loaded", "sh_load_csv",
                      "sl_load_prs", "app_on_open", "editor_load",
                      "tcp_close", "tcp_abort", "net_poll",
                      "fs_stat_path", "fs_move", "fs_delete_tree",
                      "net_parse_ip", "net_parse_dec"):
            ret = 0
        if ret is not None:
            uc_.reg_write(UC_ARM64_REG_X0, ret & 0xFFFFFFFFFFFFFFFF)
            uc_.reg_write(UC_ARM64_REG_PC, uc_.reg_read(UC_ARM64_REG_X30))

    rev = {syms[n]: n for n in syms if n.startswith(
        ("fs_", "tcp_", "net_", "md_", "app_", "pia_", "uptime",
         "sh_", "sl_", "editor_"))}
    for addr in rev:
        uc.hook_add(UC_HOOK_CODE, hook, begin=addr, end=addr)

    def call(name, *args):
        for i, a in enumerate(args):
            uc.reg_write(UC_ARM64_REG_X0 + i, a)
        uc.reg_write(UC_ARM64_REG_X30, SENT)
        try:
            uc.emu_start(syms[name], SENT, count=200_000_000)
        except Exception as e:
            pc = uc.reg_read(UC_ARM64_REG_PC)
            cand = sorted((v, k) for k, v in syms.items()
                          if BASE < v <= pc)
            print(f"CRASH {name}: {e} pc={pc:#x} "
                  f"em {cand[-1][1] if cand else '?'}")
            raise
        assert uc.reg_read(UC_ARM64_REG_PC) == SENT, f"{name} nao terminou"
        return (uc.reg_read(UC_ARM64_REG_X0) & 0xFFFFFFFF,
                uc.reg_read(UC_ARM64_REG_X1) & 0xFFFFFFFF)

    def put_str(s, addr=BUF):
        b = s.encode() if isinstance(s, str) else s
        uc.mem_write(addr, b + b"\0")
        return addr

    def get_str(sym, maxlen=512):
        return cstr(syms[sym], maxlen)

    def get_word(sym):
        return struct.unpack("<I", uc.mem_read(syms[sym], 4))[0]

    # --- 1. parse alternativa HTML ---
    eml = fs["/01-alternativa-html.eml"]
    uc.mem_write(BUF, eml)
    call("mail_parse_raw", BUF, len(eml))
    check("assunto encoded-word", "Boletim" in get_str("mail_hdr_subject"),
          get_str("mail_hdr_subject"))
    check("remetente", "loja@exemplo.pt" in get_str("mail_hdr_from"))
    html = bytes(uc.mem_read(syms["mail_html_buf"],
                             get_word("mail_html_len"))).decode()
    texto = bytes(uc.mem_read(syms["mail_text_buf"],
                              get_word("mail_text_len"))).decode()
    check("HTML escolhido", "Olá de Pombal" in html)
    check("texto alternativo", "Ansião" in texto)
    # render p/ framebuffer
    uc.mem_write(syms["stub_fb"], b"\0" * (1024 * 768 * 4))
    h, _ = call("html_draw", syms["mail_html_buf"],
                get_word("mail_html_len"), 640, 10, 10, 0)
    fb = uc.mem_read(syms["stub_fb"], 1024 * 768 * 4)
    px = struct.unpack("<" + "I" * (len(fb) // 4), fb)
    check("render altura", 150 < h < 900, str(h))
    check("render pixels", sum(1 for p in px if p) > 5000)
    check("links registados", call("html_link_count")[0] == 1)
    found = None
    for y in range(0, 500, 2):
        for x in range(0, 660, 2):
            r, _ = call("html_link_at", x, y)
            if r:
                found = cstr(r); break
        if found:
            break
    check("link clicavel devolve URL",
          found == "https://exemplo.pt/paglev", str(found))
    outb = BUF + 0x40000
    n, _ = call("html_to_text", syms["mail_html_buf"],
                get_word("mail_html_len"), outb, 8192)
    txt = bytes(uc.mem_read(outb, n)).decode()
    check("html_to_text listas/tabela",
          "- Café" in txt and "Produto\tPreço" in txt, txt[:80])

    # --- 2. mixed com anexos + guardar em Downloads + abrir ---
    eml = fs["/02-mixed-anexos.eml"]
    uc.mem_write(BUF, eml)
    call("mail_parse_raw", BUF, len(eml))
    check("anexos listados", call("mail_att_count")[0] == 2)
    nome = cstr(call("mail_att_name", 0)[0])
    check("anexo nome", nome == "relatorio.txt", nome)
    call("mail_images_prepare")
    r, _ = call("mail_attachment_save", 0)
    check("guardar anexo Downloads", r == 0 and
          "/Usuário/Downloads/relatorio.txt" in fs,
          get_str("mail_att_path"))
    check("conteudo guardado",
          b"42 unidades" in fs.get("/Usuário/Downloads/relatorio.txt", b""))
    r, _ = call("mail_attachment_open", 0)
    check("abrir anexo pelo tipo (Editor=2)", r == 2 and 2 in raised,
          f"app={r} raised={raised}")

    # --- 3. imagem cid/data/https ---
    eml = fs["/03-imagem-cid-data.eml"]
    uc.mem_write(BUF, eml)
    call("mail_parse_raw", BUF, len(eml))
    call("mail_images_prepare")
    uc.mem_write(syms["stub_fb"], b"\0" * (1024 * 768 * 4))
    h, _ = call("html_draw", syms["mail_html_buf"],
                get_word("mail_html_len"), 640, 10, 10, 0)
    check("imagens registadas", call("html_image_count")[0] == 3,
          str(call("html_image_count")[0]))
    fb = uc.mem_read(syms["stub_fb"], 1024 * 768 * 4)
    px = struct.unpack("<" + "I" * (len(fb) // 4), fb)
    laranja = sum(1 for p in px if p == 0xE88B3A)
    check("imagem cid/data desenhada", laranja > 100, str(laranja))
    cache = uc.mem_read(syms["mail_img_cache"], 4 * 320)
    estados = [struct.unpack_from("<I", cache, i * 320 + 200)[0]
               for i in range(4)]
    check("https com erro claro (slot erro)", 2 in estados, str(estados))

    # --- 4. quoted-printable latin1 ---
    eml = fs["/04-quoted-printable-latin1.eml"]
    uc.mem_write(BUF, eml)
    call("mail_parse_raw", BUF, len(eml))
    check("assunto iso-8859-1", "Ação" in get_str("mail_hdr_subject"),
          get_str("mail_hdr_subject"))
    texto = bytes(uc.mem_read(syms["mail_text_buf"],
                              get_word("mail_text_len"))).decode()
    check("corpo QP latin1 -> UTF-8", "coração" in texto, texto[:60])

    # --- 5. editor rico + compor com anexo + serializar + reler ---
    call("mail_compose_new")
    put_str("destino@exemplo.pt", syms["mail_cmp_to"])
    put_str("Proposta — café", syms["mail_cmp_subject"])
    call("hdoc_clear")
    put_str("Titulo da proposta\n", BUF); call("hdoc_insert_text", BUF)
    call("hdoc_select_all"); call("hdoc_set_block", 1)
    call("hdoc_key", 257)  # baixo
    put_str("Texto com ", BUF); call("hdoc_insert_text", BUF)
    call("hdoc_toggle", 1)
    put_str("negrito", BUF); call("hdoc_insert_text", BUF)
    call("hdoc_toggle", 1)
    put_str(" e ligacao.", BUF); call("hdoc_insert_text", BUF)
    put_str("/Usuário/relatorio.txt", BUF)
    r, _ = call("mail_compose_add_attachment", BUF)
    check("anexar pelo caminho", r == 0 and
          call("mail_compose_att_count")[0] == 1)
    put_str("/Usuário/logo.png", BUF)
    call("mail_compose_add_attachment", BUF)
    check("dois anexos", call("mail_compose_att_count")[0] == 2)
    call("mail_compose_remove_attachment", 1)
    check("remover anexo", call("mail_compose_att_count")[0] == 1)
    put_str("/Usuário/logo.png", BUF)
    call("mail_compose_add_attachment", BUF)
    n, _ = call("mail_build_message")
    built = bytes(uc.mem_read(syms["mail_build_buf"], n))
    check("MIME mixed+alternative",
          b"multipart/mixed" in built and b"multipart/alternative" in built)
    check("anexos base64 no MIME",
          b'filename="relatorio.txt"' in built and
          b'filename="logo.png"' in built)
    if os.environ.get("PIOS_MAIL_DEBUG"):
        print(built.decode("utf-8", "replace"))
    uc.mem_write(BUF, built)
    call("mail_parse_raw", BUF, len(built))
    html = bytes(uc.mem_read(syms["mail_html_buf"],
                             get_word("mail_html_len"))).decode()
    check("reler HTML composto", "<h1>" in html and "<b>negrito</b>" in html,
          html[:120])
    check("reler anexos compostos", call("mail_att_count")[0] == 2)
    r, _ = call("mail_attachment_save", 0)
    check("ida-e-volta guardar Downloads", r == 0 and
          fs.get("/Usuário/Downloads/relatorio.txt", b"").startswith(b"Vendas"))

    # --- 6. email.db ---
    call("mail_db_open")
    nimp, _ = call("mail_db_import_scan")
    check("importar .eml exemplos", nimp >= 5, str(nimp))
    check("Entrada contagem", call("mail_db_count", 0)[0] >= 5)
    check("email.db no caminho certo",
          "/Sistema/Aplicativos/dados/email.db" in fs)
    db = fs["/Sistema/Aplicativos/dados/email.db"]
    check("magic email.db", db[:8] == b"PIOSMAIL" and db[-16:-8] == b"PIOSEND1")
    # busca
    put_str("relatorio", syms["mail_search_buf"])
    call("mail_db_refresh_list")
    check("busca por assunto/corpo", get_word("mail_list_n") >= 1,
          str(get_word("mail_list_n")))
    put_str("", syms["mail_search_buf"])
    call("mail_db_refresh_list")
    # apagar + compactar diminui
    antes = len(fs["/Sistema/Aplicativos/dados/email.db"])
    # apagar primeira mensagem duas vezes (Lixeira -> tombstone)
    entry, _ = call("mail_list_entry", 0)
    mid = struct.unpack("<I", uc.mem_read(entry, 4))[0]
    if os.environ.get("PIOS_MAIL_DEBUG"):
        print("db antes", antes, "id", mid,
              "entrada", call("mail_db_count", 0)[0],
              "lixeira", call("mail_db_count", 3)[0])
    call("mail_db_delete", mid)
    if os.environ.get("PIOS_MAIL_DEBUG"):
        print("apos 1o delete entrada", call("mail_db_count", 0)[0],
              "lixeira", call("mail_db_count", 3)[0])
    call("mail_db_delete", mid)
    if os.environ.get("PIOS_MAIL_DEBUG"):
        print("apos 2o delete lixeira", call("mail_db_count", 3)[0],
              "total", call("mail_db_count", -1)[0])
    depois, _ = call("mail_db_compact")
    check("compactar diminui", depois < antes, f"{antes}->{depois}")
    check("integridade apos compactar", call("mail_db_verify")[0] == 0)
    # exportar .eml
    entry, _ = call("mail_list_entry", 0)
    mid = struct.unpack("<I", uc.mem_read(entry, 4))[0]
    put_str("/Usuário/Downloads/exportado.eml", BUF)
    r, _ = call("mail_db_export_eml", mid, BUF)
    if os.environ.get("PIOS_MAIL_DEBUG"):
        print("export id", mid, "r", r,
              "ficheiros", sorted(fs))
    check("exportar .eml", r == 0 and
          b"Subject:" in fs.get("/Usuário/Downloads/exportado.eml", b""))
    # reabrir
    uc.mem_write(syms["mail_db_opened"], struct.pack("<I", 0))
    call("mail_db_open")
    check("reabrir integridade", call("mail_db_verify")[0] == 0)
    check("reabrir contagem", call("mail_db_count", -1)[0] >= 4)
    # rascunho
    call("mail_compose_new")
    put_str("a@b.pt", syms["mail_cmp_to"])
    put_str("Rascunho teste", syms["mail_cmp_subject"])
    put_str("Corpo do rascunho", BUF); call("hdoc_insert_text", BUF)
    put_str("/Usuário/relatorio.txt", BUF)
    call("mail_compose_add_attachment", BUF)
    call("mail_draft_save")
    check("rascunho guardado", call("mail_db_count", 2)[0] >= 1)
    # reabrir rascunho restaura anexo
    call("mail_compose_new")
    check("compor novo sem anexos",
          call("mail_compose_att_count")[0] == 0)
    # id do rascunho: procurar na lista de Rascunhos
    uc.mem_write(syms["mail_folder"], struct.pack("<I", 2))
    call("mail_db_refresh_list")
    entry, _ = call("mail_list_entry", 0)
    did = struct.unpack("<I", uc.mem_read(entry, 4))[0]
    r, _ = call("mail_draft_open", did)
    check("rascunho reabre com anexo", r == 0 and
          call("mail_compose_att_count")[0] == 1)
    # responder: introducao + citacao
    eml = fs["/01-alternativa-html.eml"]
    uc.mem_write(BUF, eml)
    call("mail_parse_raw", BUF, len(eml))
    call("mail_compose_reply")
    outb = BUF + 0x40000
    n, _ = call("hdoc_serialize_text", outb, 8192)
    txt = bytes(uc.mem_read(outb, n)).decode()
    check("responder com introducao e citacao",
          "escreveu:" in txt and "Olá de Pombal" in txt, txt[:70])

    print("RESULTADO:", "PASS" if not fails else f"FALHA {fails}")
    return 1 if fails else 0

if __name__ == "__main__":
    sys.exit(main())
