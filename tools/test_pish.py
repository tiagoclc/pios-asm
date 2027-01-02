#!/usr/bin/env python3
"""Verifica a pish (pish.S) no Unicorn com PiOSFS real.

Compila stubs + fs4.S + fs.S + zip.S + pish.S, mete imagem real do
tools/mkfs.py num disco em memória e executa comandos reais
pela API pública (pish_exec_line, pish_feed_key, pish_repl,
pish_jobs_poll): prompt/cwd, variáveis, aritmética,
substituição, curingas, pipes, redireções, listas, if/for/
while/case, funções, scripts .pish, test/[[ ]], arquivos
(mkdir/cat/ls/cp/mv/rm), filtros (grep/wc/head/sort/...),
jobs cooperativos, zip/unzip contra zipfile da
biblioteca padrão (incl. traversal e CRC), edição de linha (Tab, setas, Ctrl+A/E/K/
U/W/L/C/D/R), date/uptime/free/df/ps/ifconfig/ping/open/apps.

Stubs honestos: rede é simulada (net_send_ipv4 regista o
pedido ICMP e chama pish_icmp_notify, como net.S terá de
fazer); relógio falso avança 10 ms por leitura; aplicativos
são registados, não abertos. Não prova hardware/QEMU/GUI:
prova a lógica da shell sobre o PiOSFS real.

Uso: python3 tools/test_pish.py
Requer: clang, ld.lld, unicorn.
"""
import io
import os
import struct
import zipfile
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x100000
MEM = 192 * 1024 * 1024
SENTINEL = BASE + MEM - 0x1000
PART2_LBA = 4096
DISK_BYTES = 16 * 1024 * 1024

STUBS = r"""
.section .text,"ax",@progbits
.globl sd_read_blocks, sd_write_blocks, sd_flush, print_string, print_dec
.globl putc, strcmp, disk_buf, sector_buf, part2_lba
.globl part2_sectors, line_buffer, arg1, arg2, data_buf, out_buf
.globl out_len, in_buf, in_pos, in_len, test_line, test_buf
.globl pish_clock_ms, uart_try_getc, usb_hotplug_poll, sched_yield
.globl net_poll, net_resolve, net_send_ipv4, net_csum16
.globl app_raise, app_close, app_is_open, pia_wm_open_by_name
.globl heap_stats, app_opened, ping_sent, net_poll_count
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
sd_flush:
    mov w0, #0
    ret
print_string:
1:  ldrb w1, [x0], #1
    cbz w1, 2f
    stp x0, x30, [sp, #-16]!
    mov w0, w1
    bl putc
    ldp x0, x30, [sp], #16
    b 1b
2:  ret
print_dec:
    ret
putc:
    ldr x1, =out_len
    ldr x2, [x1]
    ldr x3, =out_buf
    strb w0, [x3, x2]
    add x2, x2, #1
    str x2, [x1]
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
uart_try_getc:
    ldr x1, =in_pos
    ldr x2, [x1]
    ldr x3, =in_len
    ldr x3, [x3]
    cmp x2, x3
    b.ge 1f
    ldr x3, =in_buf
    ldrb w0, [x3, x2]
    add x2, x2, #1
    str x2, [x1]
    ret
1:  mov w0, #-1
    ret
usb_hotplug_poll:
sched_yield:
    ret
net_poll:
    ldr x0, =net_poll_count
    ldr x1, [x0]
    add x1, x1, #1
    str x1, [x0]
    ret
pish_clock_ms:
    ldr x0, =fake_ms
    ldr x1, [x0]
    add x1, x1, #10
    str x1, [x0]
    mov x0, x1
    ret
// net_resolve: nome -> 192.168.1.1; "invalido" falha
net_resolve:
    stp x19, x20, [sp, #-32]!
    str x30, [sp, #16]
    mov x19, x0
    mov x20, x1
    adr x1, 1f
    bl strcmp
    cbz w0, 2f
    mov w0, #192
    strb w0, [x20]
    mov w0, #168
    strb w0, [x20, #1]
    mov w0, #1
    strb w0, [x20, #2]
    strb w0, [x20, #3]
    mov w0, #0
    b 9f
2:  mov w0, #5
9:  ldr x30, [sp, #16]
    ldp x19, x20, [sp], #32
    ret
1:  .asciz "invalido"
    .balign 4
// net_send_ipv4: regista e simula echo reply via gancho
net_send_ipv4:
    stp x19, x20, [sp, #-32]!
    str x30, [sp, #16]
    ldr x3, =ping_sent
    ldr w4, [x3]
    add w4, w4, #1
    str w4, [x3]
    cmp w1, #1
    b.ne 9f
    ldrb w0, [x2, #4]
    lsl w0, w0, #8
    ldrb w1, [x2, #5]
    orr w0, w0, w1
    ldrb w1, [x2, #6]
    lsl w1, w1, #8
    ldrb w3, [x2, #7]
    orr w1, w1, w3
    adr x2, 1f
    bl pish_icmp_notify
9:  mov w0, #0
    ldr x30, [sp, #16]
    ldp x19, x20, [sp], #32
    ret
1:  .byte 192, 168, 1, 1
    .balign 4
net_csum16:
    mov w2, #0
    mov w3, #0
1:  add w4, w3, #1
    cmp w4, w1
    b.ge 2f
    ldrb w5, [x0, x3]
    ldrb w6, [x0, x4]
    orr w5, w6, w5, lsl #8
    add w2, w2, w5
    add w3, w3, #2
    b 1b
2:  lsr w3, w2, #16
    and w2, w2, #0xffff
    add w2, w2, w3
    lsr w3, w2, #16
    add w2, w2, w3
    mvn w0, w2
    and w0, w0, #0xffff
    ret
app_raise:
    ldr x1, =app_opened
    mov w2, #1
    strb w2, [x1, x0]
    ret
app_close:
    ldr x1, =app_opened
    strb wzr, [x1, x0]
    ret
app_is_open:
    ldr x1, =app_opened
    ldrb w0, [x1, x0]
    ret
pia_wm_open_by_name:
    stp x19, x30, [sp, #-16]!
    adr x1, 1f
    bl strcmp
    cbz w0, 2f
    mov w0, #1
    b 9f
2:  mov w0, #0
9:  ldp x19, x30, [sp], #16
    ret
1:  .asciz "jogo"
    .balign 4
heap_stats:
    ldr x1, =4194304
    str x1, [x0]
    ldr x1, =1048576
    str x1, [x0, #8]
    ldr x1, =3145728
    str x1, [x0, #16]
    ldr x1, =2097152
    str x1, [x0, #24]
    mov x1, #42
    str x1, [x0, #32]
    str xzr, [x0, #40]
    ret
.section .text,"ax",@progbits
.globl users_perm_path, users_home_path, users_is_admin
.globl session_uid, session_role, session_name, fs_immutable_path
users_perm_path:
    mov w0, #1
    ret
fs_immutable_path:
    mov w0, #0
    ret
users_is_admin:
    mov w0, #1
    ret
users_home_path:
    adr x1, 1f
    mov x2, #0
2:  ldrb w3, [x1, x2]
    strb w3, [x0, x2]
    add x2, x2, #1
    cbnz w3, 2b
    sub x0, x2, #1
    ret
1:  .asciz "Usu\303\241rio/guard"
    .balign 4
.globl net_ready, net_link, net_speed, net_duplex, net_mac
.globl net_ip, net_mask, net_gw, net_dns, net_dns2
.globl net_rx_count, net_tx_count, net_dhcp_state
.globl net_iface_active, wifi_connected
.globl wall_year, wall_month, wall_day, wall_hour, wall_min
.globl wall_sec, ntp_synced, wall_now_unix_ms, sched_tasks
.globl sched_current, kernel_ticks
wall_now_unix_ms:
    ldr x0, =1798767045000
    ret
.section .data,"aw",@progbits
.align 3
session_uid: .word 0
session_role: .word 2
session_name: .asciz "guard"
    .space 24
net_ready: .word 1
net_link: .word 1
net_speed: .word 1000
net_duplex: .word 1
net_mac: .byte 0x52,0x54,0x00,0x12,0x34,0x56
net_ip: .byte 192,168,1,50
net_mask: .byte 255,255,255,0
net_gw: .byte 192,168,1,1
net_dns: .byte 192,168,1,1
net_dns2: .byte 8,8,8,8
.align 3
net_rx_count: .quad 123
net_tx_count: .quad 45
net_dhcp_state: .word 3
net_iface_active: .word 1
wifi_connected: .word 0
wall_year: .word 2027
wall_month: .word 1
wall_day: .word 2
wall_hour: .word 12
wall_min: .word 30
wall_sec: .word 45
ntp_synced: .word 1
.align 3
sched_current: .quad 0
kernel_ticks: .quad 1000
sched_tasks:
    .quad 2,0,0,0,0,100,0,0
    .quad 3,0,0,0,0,50,0,0
    .space 6*64
.section .bss,"aw",@nobits
.align 3
sector_buf: .space 512
line_buffer: .space 512
part2_lba: .word 0
part2_sectors: .word 0
arg1: .space 1024
arg2: .space 1024
data_buf: .space 1048576
out_buf: .space 1048576
out_len: .space 8
in_buf: .space 65536
in_pos: .space 8
in_len: .space 8
test_line: .space 4096
test_buf: .space 4096
fake_ms: .space 8
app_opened: .space 32
ping_sent: .space 4
net_poll_count: .space 8
path_buf: .space 1024
disk_buf: .space 16777216
.section .text,"ax",@progbits
"""

LINKER = """
ENTRY(pish_init)
SECTIONS { . = 0x100000;
  .text : { *(.text) } .rodata : { *(.rodata) }
  .data : { *(.data) } .bss : { *(.bss) } }
"""


def build(tmp):
    src = os.path.join(tmp, "test.S")
    with open(src, "w", encoding="utf-8") as f:
        f.write(STUBS)
        for nome in ("fs4.S", "fs.S", "zip.S", "pish.S"):
            with open(os.path.join(ROOT, nome), encoding="utf-8") as g:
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


def mkfs_image(tmp):
    img = os.path.join(tmp, "fs.img")
    subprocess.run([sys.executable, os.path.join(ROOT, "tools/mkfs.py"),
                    os.path.join(ROOT, "files-exemplo"), img,
                    "--size-mb", "8"],
                   check=True, capture_output=True)
    with open(img, "rb") as f:
        return f.read()


def make_disk(piosfs):
    disk = bytearray(DISK_BYTES)
    ent = 446 + 16
    disk[ent + 4] = 0x83
    struct.pack_into("<I", disk, ent + 8, PART2_LBA)
    struct.pack_into("<I", disk, ent + 12, len(piosfs) // 512)
    disk[510] = 0x55
    disk[511] = 0xAA
    disk[PART2_LBA * 512:PART2_LBA * 512 + len(piosfs)] = piosfs
    return bytes(disk)


class Pish:
    def __init__(self, code, syms):
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, code)
        self.syms = syms
        from unicorn.arm64_const import UC_ARM64_REG_SP
        self.uc.reg_write(UC_ARM64_REG_SP, BASE + MEM - 0x10000)

    def call(self, name, x0=0, x1=0, x2=0, x3=0):
        from unicorn.arm64_const import (
            UC_ARM64_REG_X0, UC_ARM64_REG_X1, UC_ARM64_REG_X2,
            UC_ARM64_REG_X3, UC_ARM64_REG_X30)
        for reg, val in ((UC_ARM64_REG_X0, x0), (UC_ARM64_REG_X1, x1),
                         (UC_ARM64_REG_X2, x2), (UC_ARM64_REG_X3, x3)):
            self.uc.reg_write(reg, val & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(UC_ARM64_REG_X30, SENTINEL)
        self.uc.emu_start(self.syms[name], SENTINEL,
                          count=200000000)
        v = self.uc.reg_read(UC_ARM64_REG_X0)
        return struct.unpack("<q", struct.pack("<Q", v))[0]

    def out(self):
        n = struct.unpack("<Q", self.uc.mem_read(
            self.syms["out_len"], 8))[0]
        return bytes(self.uc.mem_read(self.syms["out_buf"], n))

    def run(self, line):
        data = line.encode("utf-8") + b"\0"
        self.uc.mem_write(self.syms["test_line"], data)
        before = len(self.out())
        code = self.call("pish_exec_line", self.syms["test_line"])
        return code, self.out()[before:].decode("utf-8", "replace")

    def feed(self, key):
        return self.call("pish_feed_key", key)

    def type_keys(self, text):
        flags = 0
        for b in text.encode("utf-8"):
            flags = self.feed(b)
        return flags

    def line(self):
        raw = bytes(self.uc.mem_read(self.syms["pish_line"], 512))
        return raw.split(b"\0")[0].decode("utf-8", "replace")

    def queue_input(self, data):
        if isinstance(data, str):
            data = data.encode("utf-8")
        self.uc.mem_write(self.syms["in_buf"], data)
        self.uc.mem_write(self.syms["in_pos"], struct.pack("<Q", 0))
        self.uc.mem_write(self.syms["in_len"],
                          struct.pack("<Q", len(data)))


def main():
    falhas = []

    def check(nome, cond, detalhe=""):
        print(("ok  " if cond else "FALHA ") + nome +
              ("" if cond else " :: " + str(detalhe)[:300]))
        if not cond:
            falhas.append(nome)

    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build(tmp)
        img = mkfs_image(tmp)
    p = Pish(code, syms)
    p.uc.mem_write(syms["disk_buf"], make_disk(img))
    p.call("pish_init")

    c, o = p.run("mkdir -p /Usuário/guard/Documentos && cd ~ && pwd")
    check("mkdir -p + cd ~ + pwd", c == 0 and "Usuário/guard" in o, o)
    c, o = p.run("echo olá mundo")
    check("echo", o == "olá mundo\n", repr(o))
    c, o = p.run("echo 'a  b' \"c $HOME\" \\$x")
    check("aspas/escape", o.startswith("a  b c /Usuário/guard"), repr(o))
    p.run("NOME=PiOS; export NOME")
    c, o = p.run("echo $NOME ${NOME} ${#NOME} ${FALTA:-defeito}")
    check("variáveis", o == "PiOS PiOS 4 defeito\n", repr(o))
    c, o = p.run("false; echo $?; true && echo sim || echo não")
    check("$? && ||", o == "1\nsim\n", repr(o))
    c, o = p.run("echo $((2+3*4)) $(( (2+3)*4 ))")
    check("aritmética", o == "14 20\n", repr(o))
    c, o = p.run("X=$(echo dentro); echo $X $(echo a; echo b)")
    check("substituição $()", o == "dentro a b\n", repr(o))
    c, o = p.run("echo {a,b}{1,2} {1..3}")
    check("brace expansion", o == "a1 a2 b1 b2 1 2 3\n", repr(o))

    p.run("mkdir -p teste/sub && echo linha1 > teste/a.txt && "
          "echo linha2 >> teste/a.txt && echo outra > teste/b.txt")
    c, o = p.run("cat teste/a.txt")
    check("redireção > >> + cat", o == "linha1\nlinha2\n", repr(o))
    c, o = p.run("ls teste")
    check("ls", "a.txt" in o and "b.txt" in o and "sub" in o, o)
    c, o = p.run("ls -l teste/a.txt")
    check("ls -l", "a.txt" in o and "14" in o, o)
    c, o = p.run("echo teste/*.txt")
    check("curinga *", o == "teste/a.txt teste/b.txt\n", repr(o))
    c, o = p.run("cat < teste/b.txt")
    check("redireção <", o == "outra\n", repr(o))
    c, o = p.run("cat teste/a.txt | grep linha | wc -l")
    check("pipes + grep + wc", o.strip() == "2", repr(o))
    c, o = p.run("printf 'b\\na\\nb\\n' | sort | uniq -c")
    check("sort/uniq", "1 a" in o and "2 b" in o, repr(o))
    c, o = p.run("echo um dois três | cut -d' ' -f2")
    check("cut", o == "dois\n", repr(o))
    c, o = p.run("echo abc | tr a-z A-Z")
    check("tr", o == "ABC\n", repr(o))
    c, o = p.run("head -n 1 teste/a.txt; tail -n 1 teste/a.txt")
    check("head/tail", o == "linha1\nlinha2\n", repr(o))
    c, o = p.run("cp teste/a.txt teste/c.txt && mv teste/c.txt teste/d.txt "
                 "&& ls teste")
    check("cp/mv", "d.txt" in o and "c.txt" not in o, o)
    c, o = p.run("touch teste/novo.txt && test -f teste/novo.txt && echo existe")
    check("touch/test -f", o == "existe\n", repr(o))
    c, o = p.run("rm teste/novo.txt teste/d.txt && ls teste")
    check("rm", "novo" not in o and "d.txt" not in o, o)
    c, o = p.run("comandoquenaoexiste; echo código=$?")
    check("127 não encontrado", "código=127" in o, o)
    c, o = p.run("echo erro >&2")
    check("2>&1 destino", o == "erro\n", repr(o))
    c, o = p.run("cat <<< 'via herestring'")
    check("<<<", o == "via herestring\n", repr(o))

    c, o = p.run("if test 1 -eq 1; then echo sim; else echo não; fi")
    check("if", o == "sim\n", repr(o))
    c, o = p.run("for i in 1 2 3; do echo -n $i; done; echo")
    check("for", o == "123\n", repr(o))
    c, o = p.run("i=0; while test $i -lt 3; do i=$((i+1)); done; echo $i")
    check("while", o == "3\n", repr(o))
    c, o = p.run("case abc in a*) echo começa-a;; *) echo outro;; esac")
    check("case", o == "começa-a\n", repr(o))
    c, o = p.run("soma() { local r=$(($1+$2)); echo $r; return 0; }; soma 3 4")
    check("função/local/return", o == "7\n", repr(o))
    c, o = p.run("[[ abc == a* ]] && echo casa; [[ abc =~ ^a.c$ ]] && echo regex")
    check("[[ == =~ ]]", o == "casa\nregex\n", repr(o))
    c, o = p.run("(cd /; pwd); pwd")
    check("subshell não muda cwd",
          o.splitlines()[0] == "/" and "guard" in o.splitlines()[1], o)
    p.run("printf '#!/pish\\necho script $1 $# $@\\n' > ola.pish")
    c, o = p.run("./ola.pish mundo")
    check("script .pish com args", o == "script mundo 1 mundo\n", repr(o))
    c, o = p.run("source ola.pish fonte")
    check("source", o == "script fonte 1 fonte\n", repr(o))
    c, o = p.run("alias ll='ls -l'; ll teste/a.txt")
    check("alias", "a.txt" in o, o)
    c, o = p.run("echo a | tee teste/tee.txt")
    c2, o2 = p.run("cat teste/tee.txt")
    check("tee", o == "a\n" and o2 == "a\n", repr((o, o2)))
    c, o = p.run("find teste -name '*.txt'")
    check("find -name", "a.txt" in o and "b.txt" in o, o)
    c, o = p.run("seq 3 | xargs echo nums:")
    check("seq/xargs", o == "nums: 1 2 3\n", repr(o))
    c, o = p.run("printf '%s-%03d\\n' x 7")
    check("printf", o == "x-007\n", repr(o))
    c, o = p.run("read -p 'Nome: ' QUEM <<< 'Tiago'; echo \"olá $QUEM\"")
    check("read <<<", "olá Tiago" in o, o)

    c, o = p.run("sleep 0 & wait %1; echo fim=$?")
    check("job sleep & + wait", "fim=0" in o, o)
    c, o = p.run("echo fundo &")
    before = len(p.out())
    p.call("pish_jobs_poll")
    o2 = p.out()[before:].decode("utf-8", "replace")
    check("job cooperativo no poll", "fundo" in o2, o2)
    c, o = p.run("jobs")
    check("jobs lista", c == 0, o)
    p.queue_input(b"\x03")
    c, o = p.run("sleep 5; echo nao")
    check("Ctrl+C para sleep (130)", c == 130 and "nao" not in o, (c, o))
    p.queue_input(b"")
    c, o = p.run("sleep 0.01; echo acordou")
    check("sleep curto", o == "acordou\n", repr(o))

    c, o = p.run("date '+%Y-%m-%d %H:%M:%S'")
    check("date", o == "2027-01-02 12:30:45\n", repr(o))
    c, o = p.run("uptime")
    check("uptime", "ativo" in o, o)
    c, o = p.run("free")
    check("free heap", "4096" in o and "Heap" in o, o)
    c, o = p.run("df")
    check("df", "PiOSFS" in o, o)
    c, o = p.run("ps")
    check("ps", "pish" in o and "tarefa do núcleo" in o, o)
    c, o = p.run("whoami; hostname; uname -m")
    check("whoami/hostname/uname", o == "guard\nPiOS\naarch64\n", repr(o))
    c, o = p.run("ifconfig")
    check("ifconfig", "192.168.1.50" in o and "eth0" in o, o)
    c, o = p.run("ping -c 2 192.168.1.1")
    check("ping com gancho simulado",
          o.count("icmp_seq=") == 2 and "0% de perda" in o, o)
    check("ping enviou ICMP real (stub)", 
          struct.unpack("<I", p.uc.mem_read(syms["ping_sent"], 4))[0] >= 2)
    c, o = p.run("ping -c 1 invalido; echo código=$?")
    check("ping nome inválido", "código=2" in o, o)
    c, o = p.run("open editor && apps | grep editor")
    check("open/apps", "aberto" in o, o)
    c, o = p.run("kill 201; apps | grep editor")
    check("kill fecha aplicativo", "fechado" in o, o)
    c, o = p.run("help echo")
    check("help comando", "echo" in o, o)
    c, o = p.run("help")
    check("help geral", "pish" in o and "Tab" in o, o[:200])
    c, o = p.run("history | tail -n 1")
    check("history", c == 0 and len(o) > 0, o)
    c, o = p.run("cd teste && cd - && pwd")
    check("cd -", "guard" in o, o)
    c, o = p.run("chmod 755 teste/a.txt; echo código=$?")
    check("chmod honesto", "não imposto" in o and "código=1" in o, o)


    # --- zip/unzip contra zipfile (referência) ---
    def fs_read(path):
        p.uc.mem_write(syms["test_line"], path.encode("utf-8") + b"\0")
        n = p.call("fs_read_path", syms["test_line"],
                   syms["zip_in_buf"], 1024 * 1024)
        if n < 0:
            return None
        return bytes(p.uc.mem_read(syms["zip_in_buf"], n))

    def fs_write(path, data):
        p.uc.mem_write(syms["test_line"], path.encode("utf-8") + b"\0")
        p.uc.mem_write(syms["zip_in_buf"], data)
        return p.call("fs_write_path", syms["test_line"],
                      syms["zip_in_buf"], len(data))

    c, o = p.run("cd ~ && mkdir -p zipdir/sub && "
                 "printf 'ola zip ola zip ola zip\\n' > zipdir/a.txt && "
                 "printf 'sub\\n' > zipdir/sub/b.txt && "
                 "zip -r pacote.zip zipdir")
    check("zip -r cria", c == 0 and "adicionando: zipdir/a.txt" in o
          and "arquivo criado: pacote.zip" in o, o)
    raw = fs_read("/Usuário/guard/pacote.zip")
    zf = zipfile.ZipFile(io.BytesIO(raw)) if raw else None
    check("zip lido por zipfile",
          zf is not None and zf.testzip() is None
          and "zipdir/" in zf.namelist()
          and zf.read("zipdir/a.txt") == b"ola zip ola zip ola zip\n"
          and zf.read("zipdir/sub/b.txt") == b"sub\n",
          zf.namelist() if zf else raw)
    c, o = p.run("zip -l pacote.zip")
    check("zip -l", c == 0 and "zipdir/a.txt" in o and "entradas" in o, o)
    c, o = p.run("unzip -l pacote.zip")
    check("unzip -l", c == 0 and "zipdir/sub/b.txt" in o, o)
    c, o = p.run("unzip -t pacote.zip")
    check("unzip -t", c == 0 and "OK" in o, o)
    c, o = p.run("unzip -d extraido pacote.zip && "
                 "cat extraido/zipdir/a.txt extraido/zipdir/sub/b.txt")
    check("unzip -d extrai", c == 0 and "ola zip" in o and "sub" in o, o)
    c, o = p.run("unzip -d extraido pacote.zip")
    check("unzip sem -o salta existente", c == 1 and "já existe" in o, (c, o))
    c, o = p.run("unzip -o -q -d extraido pacote.zip && echo sobrescreveu")
    check("unzip -o sobrescreve", c == 0 and o == "sobrescreveu\n", o)
    c, o = p.run("unzip -o -d so_a pacote.zip '*/a.txt' && "
                 "cat so_a/zipdir/a.txt && "
                 "test ! -e so_a/zipdir/sub/b.txt && echo so-a")
    check("unzip padrão glob", c == 0 and "so-a" in o, o)
    # ZIP de referência (DEFLATE) feito pelo zipfile
    bio = io.BytesIO()
    with zipfile.ZipFile(bio, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("ref/ola.txt", "referência deflate " * 20)
    fs_write("/Usuário/guard/ref.zip", bio.getvalue())
    c, o = p.run("unzip -o -d refout ref.zip && cat refout/ref/ola.txt")
    check("unzip ZIP de referência", c == 0
          and o.count("referência deflate") == 20, o[:120])
    # traversal: nomes hostis recusados, bom extrai
    bio = io.BytesIO()
    with zipfile.ZipFile(bio, "w") as z:
        z.writestr("../evil.txt", "mau")
        z.writestr("/abs.txt", "mau")
        z.writestr("a/../../evil2.txt", "mau")
        z.writestr("bom.txt", "bom\n")
    fs_write("/Usuário/guard/mau.zip", bio.getvalue())
    c, o = p.run("unzip -o -d seguro mau.zip; echo codigo=$?; "
                 "cat seguro/bom.txt; "
                 "test ! -e evil.txt && test ! -e ../evil.txt && "
                 "test ! -e /abs.txt && echo sem-traversal")
    check("unzip recusa traversal", "codigo=1" in o
          and "nome inseguro recusado" in o and "bom" in o
          and "sem-traversal" in o, o)
    # CRC corrompido
    bio = io.BytesIO()
    with zipfile.ZipFile(bio, "w", zipfile.ZIP_STORED) as z:
        z.writestr("c.txt", "conteudo integro")
    dados = bytearray(bio.getvalue())
    i = dados.find(b"conteudo integro")
    dados[i] ^= 0xFF
    fs_write("/Usuário/guard/crc.zip", bytes(dados))
    c, o = p.run("unzip -t crc.zip; echo codigo=$?")
    check("unzip -t CRC mau", "codigo=0" not in o and "CRC" in o, o)
    # -0 store e pasta sem -r
    c, o = p.run("zip -0 -q guardado.zip zipdir/a.txt && echo feito")
    raw = fs_read("/Usuário/guard/guardado.zip")
    zf = zipfile.ZipFile(io.BytesIO(raw)) if raw else None
    check("zip -0 store", c == 0 and zf is not None
          and zf.infolist()[0].compress_type == zipfile.ZIP_STORED, o)
    c, o = p.run("zip so_pasta.zip zipdir")
    raw = fs_read("/Usuário/guard/so_pasta.zip")
    zf = zipfile.ZipFile(io.BytesIO(raw)) if raw else None
    check("zip pasta sem -r", "sem -r" in o and zf is not None
          and zf.namelist() == ["zipdir/"],
          (o, zf.namelist() if zf else None))
    c, o = p.run("set -x; echo traco; set +x")
    check("set -x", "+ echo traco" in o and "traco" in o, o)
    c, o = p.run("set -u; echo $NAO_DEFINIDA_X; echo nao-chega")
    check("set -u", c == 1 and "não definida" in o
          and "nao-chega" not in o, (c, o))
    c, o = p.run("set +u; set -e; false; echo nao-chega")
    check("set -e", c == 1 and "nao-chega" not in o, (c, o))
    c, o = p.run("set +e; echo {01..03}; "
                 "printf '%.2f\\n' 3.14159")
    check("brace zero-pad + printf %f", o == "01 02 03\n3.14\n", repr(o))

    # --- editor de linha via pish_feed_key ---
    p.call("pish_reset")
    p.type_keys("ec")
    flags = p.feed(9)
    check("Tab completa comando", p.line() == "echo ", repr(p.line()))
    p.type_keys("ola")
    flags = p.feed(10)
    check("Enter devolve EXEC", flags == 2, flags)
    c, o = p.run(p.line())
    check("linha do editor executa", o == "ola\n", repr(o))
    p.uc.mem_write(syms["pish_line"], b"\0")
    p.uc.mem_write(syms["pish_line_len"], struct.pack("<I", 0))
    p.uc.mem_write(syms["pish_cursor"], struct.pack("<I", 0))
    p.type_keys("cat /Usuário/guard/Doc")
    p.feed(9)
    check("Tab completa caminho", "Documentos/" in p.line(), repr(p.line()))
    p.feed(21)  # Ctrl+U
    check("Ctrl+U limpa", p.line() == "", repr(p.line()))
    p.type_keys("echo um dois")
    p.feed(23)  # Ctrl+W
    check("Ctrl+W apaga palavra", p.line() == "echo um ", repr(p.line()))
    p.feed(1)   # Ctrl+A
    p.type_keys("X")
    check("Ctrl+A início", p.line() == "Xecho um ", repr(p.line()))
    p.feed(5)   # Ctrl+E
    p.type_keys("fim")
    check("Ctrl+E fim", p.line().endswith("fim"), repr(p.line()))
    p.feed(11)  # Ctrl+K (no fim: nada)
    flags = p.feed(12)  # Ctrl+L
    check("Ctrl+L flag limpar", flags & 4 != 0, flags)
    p.feed(21)
    p.feed(256)  # cima: histórico
    check("seta cima histórico", p.line() == "echo ola", repr(p.line()))
    p.feed(257)  # baixo
    check("seta baixo volta", p.line() == "", repr(p.line()))
    p.type_keys("xyz")
    flags = p.feed(3)  # Ctrl+C
    check("Ctrl+C na edição", flags & 32 != 0 and p.line() == "", flags)
    p.feed(18)  # Ctrl+R
    p.type_keys("echo ola")
    check("Ctrl+R encontra", p.line() == "echo ola", repr(p.line()))
    p.feed(10)  # aceita busca
    p.feed(21)
    flags = p.feed(4)  # Ctrl+D vazio
    check("Ctrl+D sai", flags & 8 != 0, flags)

    # --- REPL série simulado ---
    p.call("pish_reset")
    p.queue_input("echo repl-ok\n\x04")
    before = len(p.out())
    c = p.call("pish_repl")
    o = p.out()[before:].decode("utf-8", "replace")
    check("REPL prompt+executa+Ctrl+D",
          "guard@PiOS:" in o and "repl-ok" in o, o[-300:])

    print()
    if falhas:
        print("FALHAS:", ", ".join(falhas))
        return 1
    print("test_pish: tudo passou")
    return 0


if __name__ == "__main__":
    sys.exit(main())
