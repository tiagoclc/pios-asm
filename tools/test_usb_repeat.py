#!/usr/bin/env python3
"""Teste host da repeticao de tecla USB HID (v0.7), via Unicorn.

Extrai de usb.S os helpers de repeticao + usb_poll_gui +
hid_to_ascii, monta com clang/ld.lld e corre o codigo AArch64
real com tempo falso (usb_now_ms substituido) e reports HID
forjados (usb_hid_read substituido): premir, manter premida
com NAK (o caso normal com SET_IDLE 0), reports repetidos,
soltar, trocar de tecla, Shift a meio, Alt+Tab sem repeticao,
Esc sem repeticao e erros consecutivos limpando o estado.

Isto prova a logica de repeticao, NAO o hardware: DWC2, hub,
split transactions e teclado fisico continuam por testar no Pi.

Requer: clang, ld.lld, nm, python3-unicorn (pip install unicorn)
Uso: python3 tools/test_usb_repeat.py
"""
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
RAM = 0x1000000
SENTINEL = 0xDEAD0000


def extract(path, start_marker, end_marker):
    s = open(path).read()
    a = s.index(start_marker)
    b = s.index(end_marker, a)
    return s[a:b]


def build_harness(tmp):
    usb = os.path.join(ROOT, "usb.S")
    repeat = extract(
        usb,
        "// ------------------------------------------------------------\n"
        "// Repeticao de tecla",
        "// usb_hid_read:")
    tables = extract(usb, "hid_shift_digits:", "msg_usb_start:")
    harness = f"""
.section .text,"ax",@progbits
.globl _start
_start:
    ret
// stubs do ambiente: tempo falso e leitura HID forcada
usb_now_ms:
    ldr     x0, =fake_ms
    ldr     x0, [x0]
    ret
usb_hid_read:                   // script_mode: 0=NAK 1=report 2=xacterr
    ldr     x0, =script_mode
    ldr     w0, [x0]
    cmp     w0, #1
    b.eq    1f
    ldr     x1, =usb_xfer_hcint
    cmp     w0, #2
    b.eq    2f
    mov     w0, #(1 << 4)       // NAK: vivo, sem mudanca
    str     w0, [x1]
    mov     w0, #1
    ret
2:  mov     w0, #(1 << 7)       // xacterr: erro a serio
    str     w0, [x1]
    mov     w0, #1
    ret
1:  ldr     x0, =script_report
    ldr     x1, =usb_report_buf
    mov     w2, #0
3:  cmp     w2, #8
    b.ge    4f
    ldrb    w3, [x0, x2]
    strb    w3, [x1, x2]
    add     w2, w2, #1
    b       3b
4:  mov     w0, #0
    ret
gui_key:                        // regista a tecla emitida
    ldr     x1, =key_count
    ldr     w2, [x1]
    ldr     x3, =keys_buf
    str     w0, [x3, w2, uxtw #2]
    add     w2, w2, #1
    str     w2, [x1]
    mov     w0, #0
    ret
gui_alttab_usb_tab:
    ldr     x0, =alttab_tab_count
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    ret
gui_alttab_usb_release:
    ldr     x0, =alttab_rel_count
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    ret
gui_move:
gui_mouse_wheel:
usb_mouse_decode:               // stub: sem roda neste teste
    mov     w0, #0
    mov     w1, #0
    mov     w2, #0
    mov     w3, #0
    ret
gui_mouse_down:
gui_mouse_up:
gui_click_right:
    ret
{repeat}
.section .rodata,"a",@progbits
{tables}
.section .data,"aw",@progbits
.align 3
fake_ms:        .quad 0
usb_ready:      .word 1
usb_kb_dev:     .word 2
usb_kb_ep:      .word 1
usb_kb_mps:     .word 8
usb_kb_speed:   .word 2
usb_kb_hub:     .word 1
usb_kb_port:    .word 2
usb_mouse_dev:  .word 0
.section .bss,"aw",@nobits
.align 3
script_mode:    .word 0
script_report:  .space 8
usb_xfer_hcint: .word 0
usb_mouse_ep:   .word 0
usb_mouse_mps:  .word 0
usb_mouse_speed: .word 0
usb_mouse_hub:  .word 0
usb_mouse_port: .word 0
usb_mouse_btn:  .word 0
usb_kb_last:    .word 0
usb_kb_mods:    .word 0
usb_kb_err_count: .word 0
usb_alt_prev:   .word 0
usb_last_poll_ms: .quad 0
usb_kb_repeat_at: .quad 0
usb_report_buf: .space 64
key_count:      .word 0
alttab_tab_count: .word 0
alttab_rel_count: .word 0
keys_buf:       .space 1024
"""
    src = os.path.join(tmp, "harness.S")
    obj = os.path.join(tmp, "harness.o")
    elf = os.path.join(tmp, "harness.elf")
    binf = os.path.join(tmp, "harness.bin")
    open(src, "w").write(harness)
    subprocess.run(["clang", "--target=aarch64-none-elf", "-c", src,
                    "-o", obj], check=True)
    ldscript = os.path.join(tmp, "harness.ld")
    open(ldscript, "w").write(
        "SECTIONS { . = 0x%x; .text : { *(.text) } "
        ".rodata : { *(.rodata) } .data : { *(.data) } "
        ".bss : { *(.bss) } }" % BASE)
    subprocess.run(["ld.lld", "-T", ldscript, obj, "-o", elf], check=True)
    subprocess.run(["ld.lld", "-T", ldscript, "--oformat=binary", obj,
                    "-o", binf], check=True)
    syms = {}
    out = subprocess.run(["nm", elf], capture_output=True, text=True,
                         check=True).stdout
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 3:
            syms[parts[2]] = int(parts[0], 16)
    return open(binf, "rb").read(), syms


def main():
    try:
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        from unicorn.arm64_const import (UC_ARM64_REG_SP, UC_ARM64_REG_LR)
    except ImportError:
        print("Falta unicorn: pip install unicorn")
        return 2
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build_harness(tmp)
    uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
    uc.mem_map(BASE, RAM)
    uc.mem_map(SENTINEL & ~0xFFF, 0x1000)
    uc.mem_write(BASE, code)

    def call(name):
        uc.reg_write(UC_ARM64_REG_SP, BASE + RAM - 0x1000)
        uc.reg_write(UC_ARM64_REG_LR, SENTINEL)
        uc.emu_start(syms[name], SENTINEL, count=200000)

    def wr32(name, v):
        uc.mem_write(syms[name], struct.pack("<I", v & 0xFFFFFFFF))

    def wr64(name, v):
        uc.mem_write(syms[name], struct.pack("<Q", v))

    def rd32(name):
        return struct.unpack("<I", uc.mem_read(syms[name], 4))[0]

    def keys():
        n = rd32("key_count")
        data = bytes(uc.mem_read(syms["keys_buf"], 4 * n))
        return list(struct.unpack("<%dI" % n, data)) if n else []

    t = [1000]

    def reset():
        for name in ("usb_kb_last", "usb_kb_mods", "usb_kb_err_count",
                     "usb_alt_prev", "key_count", "alttab_tab_count",
                     "alttab_rel_count"):
            wr32(name, 0)
        wr64("usb_kb_repeat_at", 0)
        wr64("usb_last_poll_ms", t[0] - 10)

    def poll(mode, mods=0, usage=0, dt=10):
        """Um poll da GUI dt ms depois; mode 0=NAK 1=report 2=erro."""
        t[0] += dt
        wr64("fake_ms", t[0])
        wr32("script_mode", mode)
        uc.mem_write(syms["script_report"],
                     bytes([mods, 0, usage, 0, 0, 0, 0, 0]))
        call("usb_poll_gui")

    def hold_nak(ms):
        for _ in range(ms // 10):
            poll(0)

    # 1) premir 'a', manter com NAK: 1 + repeticoes apos 450ms/40ms
    reset()
    poll(1, usage=4)                    # 'a' em t0
    assert keys() == [ord("a")], keys()
    hold_nak(440)
    assert keys() == [ord("a")], ("repetiu cedo demais", keys())
    hold_nak(10)                        # t0+450: primeira repeticao
    assert keys() == [ord("a")] * 2, keys()
    hold_nak(400)                       # +10 repeticoes (40ms cada)
    assert keys() == [ord("a")] * 12, keys()
    print("manter 'a' com NAK: delay 450ms + ~25/s OK", len(keys()))

    # 2) soltar para de repetir
    poll(1, usage=0)
    hold_nak(1000)
    assert keys() == [ord("a")] * 12, keys()
    print("soltar para a repeticao OK")

    # 3) reports repetidos iguais tambem repetem (sem duplicar cedo)
    reset()
    poll(1, usage=5)                    # 'b'
    for _ in range(44):
        poll(1, usage=5)
    assert keys() == [ord("b")], keys()
    poll(1, usage=5)                    # t0+450
    assert keys() == [ord("b")] * 2, keys()
    print("reports repetidos da mesma tecla OK")

    # 4) trocar de tecla a meio: emite ja e reinicia o delay
    reset()
    poll(1, usage=4)                    # 'a'
    hold_nak(400)
    poll(1, usage=6)                    # 'c' (mudanca)
    assert keys() == [ord("a"), ord("c")], keys()
    hold_nak(440)
    assert keys() == [ord("a"), ord("c")], keys()
    hold_nak(10)
    assert keys() == [ord("a"), ord("c"), ord("c")], keys()
    print("troca de tecla reinicia o delay OK")

    # 5) Shift a meio muda a repeticao ('a' -> 'A')
    reset()
    poll(1, usage=4)
    poll(1, mods=0x02, usage=4)         # Shift premido, mesma tecla
    assert keys() == [ord("a")], keys()
    hold_nak(440)                       # repeticao em t0+450 com Shift
    assert keys() == [ord("a"), ord("A")], keys()
    print("Shift a meio conta na repeticao OK")

    # 6) Alt+Tab: uma vez, sem repeticao; soltar Alt confirma
    reset()
    poll(1, mods=0x04, usage=0x2B)      # Alt+Tab
    assert rd32("alttab_tab_count") == 1 and keys() == []
    hold_nak(2000)
    assert rd32("alttab_tab_count") == 1 and keys() == [], keys()
    poll(1, usage=0)                    # solta tudo
    assert rd32("alttab_rel_count") == 1
    print("Alt+Tab nao repete e soltar confirma OK")

    # 7) Esc nao repete; Backspace e seta repetem
    reset()
    poll(1, usage=41)                   # Esc
    hold_nak(2000)
    assert keys() == [27], keys()
    reset()
    poll(1, usage=42)                   # Backspace
    hold_nak(450)
    assert keys() == [8, 8], keys()
    reset()
    poll(1, usage=82)                   # seta cima = 256
    hold_nak(490)
    assert keys() == [256, 256, 256], keys()
    print("Esc sem repeticao; Backspace/seta repetem OK")

    # 8) erros a serio nao repetem e 5 seguidos limpam o estado
    reset()
    poll(1, usage=4)                    # 'a'
    hold_nak(450)
    assert keys() == [ord("a")] * 2, keys()
    for _ in range(5):
        poll(2)                         # xacterr (desligado?)
    hold_nak(2000)
    assert keys() == [ord("a")] * 2, ("repetiu apos erro", keys())
    poll(1, usage=4)                    # premir outra vez funciona
    assert keys() == [ord("a")] * 3, keys()
    print("erro consecutivo limpa estado sem tecla presa OK")

    print("TODOS OS TESTES HOST USB REPEAT OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
