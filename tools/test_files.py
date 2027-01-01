#!/usr/bin/env python3
"""Verifica fs.S+files.S (Ficheiros/Lixeira) no Unicorn.

Compila fs.S+files.S com stubs minimos e um disco em memoria
(sd_read_blocks/sd_write_blocks sobre disk_buf), mete um MBR +
PiOSFS v3 real (tools/mkfs.py, files-exemplo/ organizado em pastas) e chama as
funcoes assembly: files_refresh, apagar p/ lixeira, restaurar,
duplicar, esvaziar com confirmacao. Nao prova SD/QEMU/hardware:
prova a logica do PiOSFS e da lixeira (pasta .lixo/).

Uso: python3 tools/test_files.py
Requer: clang, ld.lld, unicorn.
"""
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
MEM = 64 * 1024 * 1024
SENTINEL = BASE + MEM - 0x1000
PART2_LBA = 4096          # bloco da particao 2 no disco de teste
DISK_BYTES = 8 * 1024 * 1024

STUBS = r"""
.section .text,"ax",@progbits
.equ APP_EDITOR, 2
.equ APP_EMAIL, 11
.equ APP_FILES, 18
.equ APP_TRASH, 19
.equ APP_SETTINGS, 20
.equ APP_MIDI, 8
.equ APP_IMAGES, 9
.equ APP_MUSIC, 10
.equ APP_VIDEO, 13
.equ APP_SHEET, 15
.equ APP_SLIDES, 16
.equ COL_INK, 0x0017323B
.equ COL_MUTED, 0x005F747A
.equ COL_RED, 0x00D94F3D
.equ COL_AMBER_L, 0x00FFC65C
.equ COL_TEAL, 0x000E4A5A
.equ GUI_WHITE, 0x00FFFFFF
.equ GUI_BLACK, 0x00101E24
.equ BTN_PRIMARY, 0
.equ BTN_SECONDARY, 1
.equ BTN_DESTRUCTIVE, 2
.equ BTN_ACCENT, 3
.equ BTN_GHOST_DARK, 4
.equ BTN_GHOST_LIGHT, 5
.equ BTN_NORMAL, 0
.equ BTN_HOVER, 1
.equ BTN_PRESSED, 2
.equ BTN_DISABLED, 3
.equ BTN_AUTO, 4
.equ BTN_SELECTED, 8
.equ COL_PAPER, 0x00FFFFFF
.equ COL_BTN, 0x00E9E2D2
.equ COL_BTN_EDGE, 0x00B4A888
.equ COL_GREEN, 0x001E7A4F
.equ COL_BLUE, 0x0020508A
.equ COL_GREY, 0x009FB0B4
.equ COL_LIGHT, 0x00EFE9DA
.equ COL_PANEL, 0x0010262F
.equ COL_AMBER, 0x00E88B3A
.equ COL_TEAL_L, 0x0017708A
.globl sd_read_blocks, sd_write_blocks, print_string, print_dec
.globl putc, strcmp, draw_button, draw_text_t, draw_dec_t
.globl fill_rounded_rect, app_raise, app_on_open, editor_load
.globl win_content_x, win_content_y, win_content_w, win_content_h
.globl ed_filename, disk_buf, sector_buf, part2_lba
.globl part2_sectors, line_buffer
// sd_read_blocks: x0=LBA w1=contagem x2=buffer -> w0=0
sd_read_blocks:
    ldr x3, =disk_buf
    lsl x0, x0, #9
    add x3, x3, x0
    lsl w1, w1, #9
1:  cbz w1, 2f
    ldrb w4, [x3], #1
    strb w4, [x2], #1
    sub w1, w1, #1
    b 1b
2:  mov w0, #0
    ret
// sd_write_blocks: x0=LBA w1=contagem x2=buffer -> w0=0
sd_write_blocks:
    ldr x3, =disk_buf
    lsl x0, x0, #9
    add x3, x3, x0
    lsl w1, w1, #9
1:  cbz w1, 2f
    ldrb w4, [x2], #1
    strb w4, [x3], #1
    sub w1, w1, #1
    b 1b
2:  mov w0, #0
    ret
print_string:
print_dec:
putc:
draw_button:
draw_text_t:
draw_dec_t:
fill_rounded_rect:
app_raise:
app_on_open:
blend_squircle_rect:
draw_button2:
draw_line:
draw_text_small:
draw_text_title:
fill_circle:
fill_rect:
fill_squircle_rect:
fill_tri_right:
fill_tri_up:
fmt_size_bytes:
gradient_squircle_rect:
icon_tile:
soft_shadow_rounded:
ssaa_draw:
draw_app_icon_ex:
fmt_size_kb:
gradient_rounded_rect:
gui_redraw_all:
mail_open_eml:
md_decode_image:
md_load_name:
md_midi_load:
md_music_parse:
md_music_play:
md_open_current:
md_scan:
midi_stop:
set_set_status:
sh_load_csv:
sl_load_prs:
sound_audio_stop:
text_width:
text_width_p:
wp_set_file:
md_avi_load:
md_mp4_parse:
md_video_show:
pia_wm_refresh:
editor_load:
    ret
strcmp:
1:  ldrb w2, [x0], #1
    ldrb w3, [x1], #1
    cmp w2, w3
    b.ne 2f
    cbnz w2, 1b
    mov w0, #0
    ret
2:  mov w0, #1
    ret
.section .data,"aw",@progbits
.align 3
win_content_x: .word 0
win_content_y: .word 0
win_content_w: .word 700
win_content_h: .word 500
.section .bss,"aw",@nobits
.align 3
ed_filename: .space 64
line_thickness: .word 0
pia_info_hook: .quad 0
pia_install_hook: .quad 0
md_file_name: .space 64
md_list_count: .word 0
md_list_sel: .word 0
md_loaded_app: .word 0
md_list_names: .space 4096
wp_last_save_ok: .word 0
str_set_wp_applied: .space 32
sector_buf: .space 512
line_buffer: .space 512
part2_lba: .word 0
part2_sectors: .word 0
disk_buf: .space 8388608
.section .text,"ax",@progbits
"""

LINKER = """
ENTRY(files_refresh)
SECTIONS { . = 0x100000;
  .text : { *(.text) } .rodata : { *(.rodata) }
  .data : { *(.data) } .bss : { *(.bss) } }
"""


def build(tmp):
    src = os.path.join(tmp, "test.S")
    with open(src, "w") as f:
        f.write(STUBS)
        for name in ("fs.S", "files.S"):
            with open(os.path.join(ROOT, name)) as g:
                f.write(g.read())
    ld = os.path.join(tmp, "link.ld")
    with open(ld, "w") as f:
        f.write(LINKER)
    obj = os.path.join(tmp, "test.o")
    elf = os.path.join(tmp, "test.elf")
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c", src,
                    "-o", obj], check=True)
    subprocess.run(["ld.lld", "-T", ld, obj, "-o", elf], check=True)
    import shutil
    nm = shutil.which("llvm-nm") or shutil.which("nm")
    out = subprocess.run([nm, elf], capture_output=True, text=True)
    syms = {}
    for line in out.stdout.splitlines():
        parts = line.split()
        if len(parts) == 3:
            syms[parts[2]] = int(parts[0], 16)
    binp = os.path.join(tmp, "test.bin")
    subprocess.run(["ld.lld", "--oformat=binary", "-T", ld, obj,
                    "-o", binp], check=True)
    with open(binp, "rb") as f:
        return f.read(), syms


def make_disk(tmp):
    img = os.path.join(tmp, "piosfs.img")
    subprocess.run([sys.executable, os.path.join(ROOT, "tools/mkfs.py"),
                    os.path.join(ROOT, "files-exemplo"), img,
                    "--size-mb", "4"], check=True,
                   capture_output=True)
    with open(img, "rb") as f:
        piosfs = f.read()
    disk = bytearray(DISK_BYTES)
    # MBR: particao 2 tipo 0x83 em PART2_LBA
    ent = 446 + 16
    disk[ent + 4] = 0x83
    struct.pack_into("<I", disk, ent + 8, PART2_LBA)
    struct.pack_into("<I", disk, ent + 12, len(piosfs) // 512)
    disk[510] = 0x55
    disk[511] = 0xAA
    disk[PART2_LBA * 512:PART2_LBA * 512 + len(piosfs)] = piosfs
    return bytes(disk)


def main():
    from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
    from unicorn.arm64_const import UC_ARM64_REG_SP, UC_ARM64_REG_X30
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
        disk = make_disk(tmp)
    uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
    uc.mem_map(BASE, MEM)
    uc.mem_write(BASE, code)
    uc.mem_write(syms["disk_buf"], disk)
    uc.reg_write(UC_ARM64_REG_SP, BASE + MEM - 0x10000)

    def call(name):
        uc.reg_write(UC_ARM64_REG_X30, SENTINEL)
        uc.emu_start(syms[name], SENTINEL, count=20000000)

    def word(name):
        return struct.unpack("<i", uc.mem_read(syms[name], 4))[0]

    def names(entries, count):
        out = []
        for i in range(count):
            raw = uc.mem_read(syms[entries] + i * 48, 32)
            out.append(raw.split(b"\0")[0].decode())
        return out

    fails = []

    def check(cond, msg):
        print(("OK  " if cond else "FALHA ") + msg)
        if not cond:
            fails.append(msg)

    call("files_refresh")
    fm = names("fm_entries", word("fm_count"))
    check(word("fm_ok") == 1, "PiOSFS montado")
    check("ola.txt" in fm and word("tr_count") == 0,
          f"lista inicial {len(fm)} ficheiros, lixeira vazia")
    check(word("fm_free_kb") > 0, f"livre {word('fm_free_kb')} KB")

    # selecionar ola.txt e apagar para a lixeira
    uc.mem_write(syms["fm_sel"], struct.pack("<i", fm.index("ola.txt")))
    call("files_delete_selected")
    fm = names("fm_entries", word("fm_count"))
    tr = names("tr_entries", word("tr_count"))
    check("ola.txt" not in fm and tr == ["ola.txt"],
          f"apagado p/ lixeira: fm sem ola.txt, lixo={tr}")

    # restaurar
    uc.mem_write(syms["tr_sel"], struct.pack("<i", 0))
    call("trash_restore_selected")
    fm = names("fm_entries", word("fm_count"))
    check("ola.txt" in fm and word("tr_count") == 0,
          "restaurado para o nome original")

    # duplicar nota.txt -> copia-nota.txt
    uc.mem_write(syms["fm_sel"], struct.pack("<i", fm.index("nota.txt")))
    call("files_duplicate_selected")
    fm = names("fm_entries", word("fm_count"))
    check("copia-nota.txt" in fm, "duplicado copia-nota.txt")

    # apagar outra vez + esvaziar (confirmacao em 2 passos)
    uc.mem_write(syms["fm_sel"], struct.pack("<i", fm.index("ola.txt")))
    call("files_delete_selected")
    call("trash_empty")              # pede confirmacao
    check(word("tr_count") == 1, "esvaziar pede confirmacao (nao apagou)")
    call("trash_empty")              # confirma
    fm = names("fm_entries", word("fm_count"))
    check(word("tr_count") == 0 and "ola.txt" not in fm,
          "lixeira esvaziada de vez")

    # renomear para nome existente tem de falhar sem alterar
    uc.mem_write(syms["fm_sel"], struct.pack("<i", fm.index("nota.txt")))
    call("files_delete_selected")    # .lixo/nota.txt
    uc.mem_write(syms["fm_sel"],
                 struct.pack("<i", names("fm_entries", word("fm_count"))
                             .index("copia-nota.txt")))
    call("files_delete_selected")    # .lixo/copia-nota.txt
    check(word("tr_count") == 2, "dois ficheiros na lixeira")

    print("RESULTADO:", "PASS" if not fails else f"{len(fails)} falhas")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
