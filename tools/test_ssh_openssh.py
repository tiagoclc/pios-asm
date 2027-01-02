#!/usr/bin/env python3
"""Teste fim-a-fim do servidor SSH v0.13 contra OpenSSH real.

Compila os modulos REAIS fs.S + fs4.S + users.S + crypto.S +
tls_crypto.S + ssh.S (ordem de boot.S) numa so unidade, corre-os
no Unicorn e liga-lhes clientes OpenSSH verdadeiros (ssh/sftp/scp
do sistema) por um socket localhost. Nada de rede externa: o
servidor emulado escuta em 127.0.0.1 numa porta configuravel e a
ponte TCP multi-ligacao (tcp_listen/tcp_accept/tcp_conn_*, como
em net.S, buffers de 1 KiB) traduz para sockets reais.

Unicos dobles (stubs minimos, gerados so para simbolos que os
modulos nao definem):
  - SD em RAM: sd_read_blocks/sd_write_blocks/sd_flush sobre um
    disco Python com MBR + imagem PiOSFS v4 gerada por
    tools/mkfs.py (utilizadores guard/admin/comum gravados no
    usuarios.db da imagem com senhas SO de teste, abaixo);
  - TCP multi-ligacao + legado, net_poll, com a semantica de
    net.S: buffers RX/TX de 1 KiB por ligacao (send parcial/0
    se TX cheio, recv <=1 KiB, janela pequena p/ nao pre-buscar
    rajadas do cliente), listen repetido recusado e fecho
    gracioso com drenagem (fechar com dados por ler gerava RST
    e 'connection closed' intermitente no cliente);
  - kmalloc/kfree com a semantica de boot.S (first-fit, split,
    coalesce, sem zeroing) + canario/veneno/registo de erros;
  - relogios net_now_ms/wall_now_unix_ms (relogio do PC);
  - entropia tls_entropy/entropy_fill (fluxo deterministico de
    teste; a chave de anfitriao vem de ssh_test_set_host_seed);
  - print_string/putc/print_dec e simbolos em falta genericos
    (registados no relatorio; devolvem 0).

Contrato esperado de ssh.S: cfg_ssh_on/cfg_ssh_port (words),
ssh_poll(), ssh_status(), ssh_last_error,
ssh_test_set_host_seed(x0=semente32), banner
SSH-2.0-PiOS-ASM_0.13, curve25519-sha256, ssh-ed25519,
aes256-gcm@openssh.com/aes128-gcm@openssh.com, senha guard/admin
(comum e senha errada recusados), shell/exec, SFTP e SCP.
Se faltar algum simbolo do contrato, o harness monta a imagem,
monta o FS, carrega os utilizadores, imprime o BLOQUEIO exato e
sai com codigo 2 -- sem fingir passagem.

Provas: banner cru + ssh-keyscan (known_hosts temporario,
StrictHostKeyChecking=yes dai em diante), exec guard
whoami/pwd/echo/ls/cat, admin entra (aes128-gcm), comum e senha
errada recusados, shell interativo com pty, sftp
put/get/ls/mkdir/rename/rm, scp moderno (SFTP) e scp -O legado
(reportado; --strict-legacy torna-o obrigatorio), ficheiros
conferidos byte a byte, mudanca de porta em cfg_ssh_port com o
servidor a correr.

Uso: python3 tools/test_ssh_openssh.py [--port N] [--timeout S]
     [--strict-legacy] [--verbose]
Requer: clang, ld.lld, nm, unicorn, ssh/sftp/scp/ssh-keyscan.
Desenvolvido por tiagoclc.
"""
import argparse
import hashlib
import os
import re
import select
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOOLS = os.path.join(ROOT, "tools")
sys.path.insert(0, TOOLS)
try:
    import unicorn  # noqa: F401
except ImportError:
    # instalacao local usada neste ambiente de desenvolvimento
    _extra = os.path.expanduser("~/.local/unicorn-pkg")
    if os.path.isdir(_extra):
        sys.path.insert(0, _extra)

BASE = 0x100000
MEM = 128 * 1024 * 1024
SENTINEL = BASE + MEM - 0x1000
PART2_LBA = 4096
MODULES = ("fs.S", "fs4.S", "users.S", "crypto.S",
           "tls_crypto.S", "ssh.S")          # ordem de boot.S
CONTRACT = ("cfg_ssh_on", "cfg_ssh_port", "ssh_poll", "ssh_status",
            "ssh_last_error", "ssh_test_set_host_seed")
# Senhas SO deste harness/imagem temporaria; nunca de producao.
SENHAS = {"guard": "guard-teste-v011",
          "admin": "admin-teste-v011",
          "comum": "comum-teste-v011"}
SENHA_ERRADA = "senha-errada-teste"
HOST_SEED = hashlib.sha256(
    b"PiOS-ASM SSH host seed de teste v0.11").digest()
OLA = "Olá do PiOS-ASM via SSH\n".encode("utf-8")

FAILS = []
REPORTS = []


def check(cond, msg):
    print(("OK    " if cond else "FALHA ") + msg, flush=True)
    if not cond:
        FAILS.append(msg)
    return bool(cond)


def report(msg):
    print("RELATO " + msg, flush=True)
    REPORTS.append(msg)


def detail(proc, limit=1600):
    """Saida do cliente truncada com cabeca+cauda (a causa costuma
    estar no inicio do verbose, o desfecho no fim) + snapshot do
    servidor capturado logo apos o cliente sair, se existir."""
    out = (proc.stdout or b"").decode("utf-8", "replace").strip()
    err = (proc.stderr or b"").decode("utf-8", "replace").strip()
    txt = (out + "\n" + err).strip()
    if len(txt) > limit:
        metade = limit // 2
        txt = (txt[:metade] + "\n[... %d chars omitidos ...]\n"
               % (len(txt) - limit) + txt[-metade:])
    diag = getattr(proc, "diag", None)
    if diag:
        txt = (txt + "\n[servidor: %s]" % diag).strip()
    return txt if txt else "(sem saida)"


def msg(ok, texto, proc=None):
    """Mensagem de check: curta se passou, com verbose truncado
    + snapshot do servidor se falhou."""
    if ok or proc is None:
        return texto
    return texto + " | " + detail(proc)


def read_back(path):
    """(existe, bytes) -- ficheiro ausente nao e ficheiro vazio."""
    if not os.path.exists(path):
        return False, b""
    with open(path, "rb") as f:
        return True, f.read()


# ------------------------------------------------------------------
# Imagem PiOSFS v4 (mkfs.py) + utilizadores de teste
# ------------------------------------------------------------------
def build_image():
    import mkfs
    import piosfs4 as p4
    tree = {"ola.txt": OLA, "Documentos/ola.txt": OLA,
            "Sistema/SSH": None}
    for nome in SENHAS:
        tree["Usuário/%s/ola.txt" % nome] = OLA
        tree["Usuário/%s/Documentos/ola.txt" % nome] = OLA
    img = mkfs.build_image(tree, size_mb=16)
    disk = p4.Disk.from_image(img)
    fs = p4.PiOSFS4(disk)
    users = [
        p4.new_user(0, "guard", p4.ROLE_GUARD, SENHAS["guard"],
                    salt=b"g" * 16, iters=200),
        p4.new_user(1, "admin", p4.ROLE_ADMIN, SENHAS["admin"],
                    salt=b"a" * 16, iters=200),
        p4.new_user(2, "comum", p4.ROLE_COMUM, SENHAS["comum"],
                    salt=b"c" * 16, iters=200),
    ]
    fs.save_users(users, dict(uid=0, role=p4.ROLE_GUARD,
                              name="guard"))
    img = disk.image()
    _info, probs = mkfs.check_image(img)
    if probs:
        raise RuntimeError("fsck da imagem de teste: %r" % (probs,))
    return img


def make_disk(piosfs):
    disk = bytearray(PART2_LBA * 512 + len(piosfs))
    ent = 446 + 16                       # segunda entrada do MBR
    disk[ent + 4] = 0x83
    struct.pack_into("<I", disk, ent + 8, PART2_LBA)
    struct.pack_into("<I", disk, ent + 12, len(piosfs) // 512)
    disk[510] = 0x55
    disk[511] = 0xAA
    disk[PART2_LBA * 512:] = piosfs
    return disk


# ------------------------------------------------------------------
# Stubs: catalogo conhecido + genericos p/ simbolos em falta.
# So se gera stub para simbolo que os modulos reais nao definem.
# ------------------------------------------------------------------
DATA_STUBS = {
    # nome: (alinhamento, linhas asm)
    "part2_lba": (2, [".word 0"]),
    "part2_sectors": (2, [".word 0"]),
    "sector_buf": (3, [".space 512"]),
    "line_buffer": (3, [".space 1024"]),
    "net_ready": (2, [".word 1"]),
    "net_link": (2, [".word 1"]),
    "net_speed": (2, [".word 100"]),
    "net_duplex": (2, [".word 1"]),
    "net_ip": (2, [".byte 127,0,0,1"]),
    "net_mask": (2, [".byte 255,0,0,0"]),
    "net_gw": (2, [".byte 127,0,0,1"]),
    "net_dns": (2, [".byte 127,0,0,1"]),
    "net_mac": (2, [".byte 0x02,0x50,0x69,0x4f,0x53,0x01"]),
    "tcp_state": (2, [".word 0"]),
    "tcp_eof": (2, [".word 0"]),
    "tcp_err": (2, [".word 0"]),
    "tcp_local_port": (2, [".word 0"]),
    "hal_board": (2, [".word 3"]),
    "tls_entropy_hook": (3, [".quad 0"]),
    "tls_entropy_require_hw": (2, [".word 0"]),
    "entropy_ctr": (3, [".quad 0"]),
    "clock_offset": (3, [".quad 0"]),
    "wall_year": (2, [".word 2027"]),
    "wall_month": (2, [".word 1"]),
    "wall_day": (2, [".word 2"]),
    "wall_hour": (2, [".word 6"]),
    "wall_min": (2, [".word 36"]),
    "wall_sec": (2, [".word 0"]),
    "cal_base_year": (2, [".word 2027"]),
    "cal_base_month": (2, [".word 1"]),
    "cal_base_day": (2, [".word 1"]),
    "fb_width": (2, [".word 1024"]),
    "fb_height": (2, [".word 768"]),
    "fb_pitch": (2, [".word 4096"]),
    "fb_ptr": (3, [".quad 0"]),
}
FUNC_STUBS = [
    "sd_read_blocks", "sd_write_blocks", "sd_flush",
    "print_string", "print_dec", "print_hex", "putc",
    "tcp_listen", "tcp_unlisten", "tcp_accept",
    "tcp_conn_connect", "tcp_conn_send", "tcp_conn_recv",
    "tcp_conn_close", "tcp_conn_abort", "tcp_conn_state",
    "tcp_conn_eof",
    "tcp_connect", "tcp_send", "tcp_recv", "tcp_close",
    "tcp_abort",
    "net_poll", "net_now_ms", "wall_now_unix_ms", "delay_ms",
    "uptime_seconds", "tls_entropy", "entropy_fill",
    "strcmp", "strlen", "memcpy", "memset", "memcmp", "memmove",
    "strcpy", "strncpy", "strcat", "uart_try_getc",
    "kmalloc", "kfree",
]


def sh(args, **kw):
    return subprocess.run(args, capture_output=True, text=True, **kw)


def nm_symbols(elf):
    nm = shutil.which("llvm-nm") or shutil.which("nm")
    out = sh([nm, elf]).stdout
    syms = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 3:
            try:
                syms[parts[2]] = int(parts[0], 16)
            except ValueError:
                pass
    return syms


def build(tmp):
    """Compila modulos reais + stubs; devolve (codigo, simbolos,
    stubs_gerados, genericos)."""
    mod_src = ""
    for nome in MODULES:
        with open(os.path.join(ROOT, nome), encoding="utf-8",
                  errors="replace") as f:
            mod_src += f.read() + "\n"
    mod_path = os.path.join(tmp, "modulos.S")
    with open(mod_path, "w") as f:
        f.write(mod_src)
    mod_obj = os.path.join(tmp, "modulos.o")
    r = sh(["clang", "--target=aarch64-none-elf", "-I", ROOT,
            "-c", mod_path, "-o", mod_obj])
    if r.returncode != 0:
        raise RuntimeError("clang modulos: " + r.stderr[-2000:])
    nm = shutil.which("llvm-nm") or shutil.which("nm")
    defined, undefined = set(), []
    for line in sh([nm, mod_obj]).stdout.splitlines():
        parts = line.split()
        if len(parts) == 3:
            defined.add(parts[2])
        elif len(parts) == 2 and parts[0] == "U":
            undefined.append(parts[1])
    funcs = [n for n in FUNC_STUBS if n not in defined]
    datas = {n: v for n, v in DATA_STUBS.items()
             if n not in defined}
    generic = []
    missing_data = []
    for nome in undefined:
        if nome in defined or nome in funcs or nome in datas:
            continue
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", nome):
            missing_data.append(nome)
            continue
        # Simbolo referenciado pelo endereco (=nome) e dado/
        # buffer interno em falta: um stub de 4 bytes seria
        # esmagado e mascarava o bloqueio. So funcoes chamadas
        # por bl/b ganham stub generico (e a chamada regista-se
        # e reprova no fim: nao e prova de nada).
        if re.search(r"=\s*%s\b" % re.escape(nome), mod_src):
            missing_data.append(nome)
        else:
            funcs.append(nome)
            generic.append(nome)
    stubs = ['.section .bss,"aw",@nobits', ".align 3",
             "h_buf1: .space 262144", "h_buf2: .space 262144",
             "h_seed: .space 64", "h_str: .space 1024",
             # arena do kmalloc do harness (SFTP/SCP ate 2 MiB)
             ".align 4", "h_heap: .space 8388608"]
    # placeholders grandes SO para ligar e provar a base do
    # harness; com dados em falta nunca se corre o servidor
    for nome in missing_data:
        if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", nome):
            stubs.append(".align 3")
            stubs.append("%s: .space 262144" % nome)
    for seccao, inicializado in ((".bss", False),
                                 (".data", True)):
        stubs.append('.section %s,"aw",@%s'
                     % (seccao, "progbits" if inicializado
                        else "nobits"))
        for nome, (align, linhas) in sorted(datas.items()):
            # .bss nao aceita bytes nao-zero: inicializados
            # vao para .data, zeros/espacos ficam em .bss
            tem_valor = any(
                not ln.startswith(".space")
                and not re.fullmatch(
                    r"\.(word|quad|byte) 0(,0)*", ln)
                for ln in linhas)
            if tem_valor != inicializado:
                continue
            stubs.append(".align %d" % align)
            stubs.append("%s:" % nome)
            stubs.extend("    " + ln for ln in linhas)
    stubs += ['.section .text,"ax",@progbits', ".globl _start",
              "_start: ret"]
    for nome in funcs:
        stubs.append("%s: ret" % nome)
    src = os.path.join(tmp, "ssh_test.S")
    with open(src, "w") as f:
        f.write("\n".join(stubs) + "\n" + mod_src)
    ld = os.path.join(tmp, "ssh_test.ld")
    with open(ld, "w") as f:
        f.write("SECTIONS { . = 0x%x; .text : { *(.text) } "
                ".rodata : { *(.rodata) } .data : { *(.data) } "
                ".bss : { *(.bss) } }" % BASE)
    obj = os.path.join(tmp, "ssh_test.o")
    elf = os.path.join(tmp, "ssh_test.elf")
    binp = os.path.join(tmp, "ssh_test.bin")
    for args in (["clang", "--target=aarch64-none-elf", "-I", ROOT,
                  "-c", src, "-o", obj],
                 ["ld.lld", "-T", ld, obj, "-o", elf],
                 ["ld.lld", "--oformat=binary", "-T", ld, obj,
                  "-o", binp]):
        r = sh(args)
        if r.returncode != 0:
            raise RuntimeError("%s: %s" % (args[0],
                                           r.stderr[-2000:]))
    with open(binp, "rb") as f:
        code = f.read()
    return (code, nm_symbols(elf), funcs, generic, missing_data,
            defined)


# ------------------------------------------------------------------
# Ponte TCP multi-ligacao (semantica de net.S: handles 0..3,
# estado 0 livre/2 estabelecido, eof quando o par fechou e o
# buffer drenou, send/recv aceitam no maximo 1 KiB de cada vez)
# ------------------------------------------------------------------
class Conn:
    __slots__ = ("sock", "rx", "tx", "eof", "err", "fin_sent",
                 "closing_since")

    def __init__(self, sock):
        self.sock = sock
        self.rx = bytearray()      # <= CHUNK, como o ring de net.S
        self.tx = bytearray()      # <= CHUNK por enviar (net.S)
        self.eof = False           # par enviou FIN/erro
        self.err = None
        self.fin_sent = False
        self.closing_since = None  # != None: a fechar com graca


class Bridge:
    MAX = 4
    CHUNK = 1024

    def __init__(self):
        self.listener = None
        self.listen_port = None
        self.conns = {}            # handle -> Conn
        self.closing = []          # Conn a drenar apos close
        self.legacy = None         # Conn da ligacao legada
        self.log = []
        self.sent = bytearray()    # tudo o que o servidor enviou
        self.accepted = 0
        self.send_calls = 0
        self.partial_sends = 0
        self.recv_calls = 0

    def _log(self, msg):
        self.log.append(msg)
        del self.log[:-200]

    def listen(self, port):
        # net.S: ja a escutar -> -1 (nao troca de porta sozinho;
        # quem muda de porta faz unlisten antes, como ssh_poll)
        if not (1 <= port <= 65535) or self.listener is not None:
            if self.listener is not None:
                self._log("tcp_listen(%d) recusado: ja escuta %d"
                          % (port, self.listen_port))
            return -1
        s = socket.socket()
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        # janela de recepcao pequena como o ring de 1 KiB de
        # net.S: sem isto o kernel pre-busca dezenas de KiB do
        # cliente e o servidor recebe rajadas que no hardware
        # nunca veria (backpressure diferente = intermitencia)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF,
                     self.CHUNK)
        try:
            s.bind(("127.0.0.1", port))
            s.listen(8)
        except OSError as exc:
            self._log("tcp_listen(%d) falhou: %s" % (port, exc))
            s.close()
            return -1
        s.setblocking(False)
        self.listener = s
        self.listen_port = port
        self._log("tcp_listen(%d) ok" % port)
        return 0

    def unlisten(self):
        if self.listener is not None:
            try:
                self.listener.close()
            except OSError:
                pass
            self.listener = None
            self.listen_port = None
        return 0

    def accept(self):
        self.service()
        if self.listener is None:
            return -1
        livre = [h for h in range(self.MAX)
                 if h not in self.conns]
        if not livre:
            return -1
        try:
            sock, _addr = self.listener.accept()
        except (BlockingIOError, InterruptedError):
            return -1
        except OSError:
            return -1
        sock.setblocking(False)
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF,
                        self.CHUNK)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF,
                        4096)
        handle = livre[0]
        self.conns[handle] = Conn(sock)
        self.accepted += 1
        self._log("tcp_accept -> handle %d (#%d)"
                  % (handle, self.accepted))
        return handle

    def connect(self, ip_bytes, port):
        livre = [h for h in range(self.MAX)
                 if h not in self.conns]
        if not livre or not (1 <= port <= 65535):
            return -1
        try:
            sock = socket.create_connection(
                (socket.inet_ntoa(ip_bytes), port), timeout=5)
        except OSError:
            return -1
        sock.setblocking(False)
        handle = livre[0]
        self.conns[handle] = Conn(sock)
        return handle

    def _fill(self, conn):
        """net_poll: recebe p/ o ring, no maximo CHUNK no total."""
        if conn.eof:
            return
        espaco = self.CHUNK - len(conn.rx)
        if espaco <= 0:
            return
        try:
            data = conn.sock.recv(espaco)
        except (BlockingIOError, InterruptedError):
            return
        except OSError as exc:
            conn.eof = True
            conn.err = repr(exc)
            return
        if data:
            conn.rx += data
        else:
            conn.eof = True

    def _flush(self, conn):
        """Empurra tx pendente p/ o kernel sem bloquear. Nunca
        usa sendall em socket nao-bloqueante: um envio parcial
        seguido de BlockingIOError devolvia 0 e o servidor
        reenviava bytes ja entregues (corrupcao intermitente)."""
        while conn.tx:
            try:
                n = conn.sock.send(bytes(conn.tx))
            except (BlockingIOError, InterruptedError):
                break
            except OSError as exc:
                conn.eof = True
                conn.err = repr(exc)
                self._log("flush falhou: %s (tx=%d descartados)"
                          % (exc, len(conn.tx)))
                del conn.tx[:]
                break
            if n <= 0:
                break
            del conn.tx[:n]
        if (conn.closing_since is not None and not conn.tx
                and not conn.fin_sent):
            try:
                conn.sock.shutdown(socket.SHUT_WR)
            except OSError:
                pass
            conn.fin_sent = True

    def service(self):
        """Equivalente a net_poll: flush/fill das ativas e fecho
        gracioso das que estao a fechar (drenar o que o cliente
        ainda enviar; fechar com dados por ler no kernel gera
        RST e o cliente perde os ultimos bytes do servidor --
        'connection closed' intermitente no fim de sftp/scp)."""
        for conn in list(self.conns.values()):
            self._flush(conn)
            self._fill(conn)
        if self.legacy is not None:
            self._flush(self.legacy)
            self._fill(self.legacy)
        agora = time.monotonic()
        restantes = []
        for conn in self.closing:
            self._flush(conn)
            if not conn.eof:
                try:
                    data = conn.sock.recv(65536)
                    if not data:
                        conn.eof = True
                except (BlockingIOError, InterruptedError):
                    pass
                except OSError:
                    conn.eof = True
            # fecha quando o par fechou o seu lado, ou ao fim
            # de 5 s com FIN ja enviado (nunca fica pendurado)
            if conn.eof or (conn.fin_sent
                            and agora - conn.closing_since > 5):
                self._close_sock(conn)
            else:
                restantes.append(conn)
        self.closing = restantes

    def send(self, handle, data):
        """net.S: aceita so o que couber no buffer TX de 1 KiB
        (parcial ou 0 se cheio); o resto fica com o servidor."""
        conn = self.conns.get(handle)
        if conn is None or not data:
            return 0
        self.send_calls += 1
        self._flush(conn)
        n = min(len(data), self.CHUNK - len(conn.tx))
        if n <= 0:
            self.partial_sends += 1
            return 0
        conn.tx += data[:n]
        self.sent += data[:n]
        if n < len(data):
            self.partial_sends += 1
        self._flush(conn)
        return n

    def recv(self, handle, maxlen):
        conn = self.conns.get(handle)
        if conn is None or maxlen <= 0:
            return b""
        self.recv_calls += 1
        self._flush(conn)
        self._fill(conn)
        n = min(maxlen, self.CHUNK, len(conn.rx))
        data = bytes(conn.rx[:n])
        del conn.rx[:n]
        self._fill(conn)       # reabrir janela ja
        return data

    def state(self, handle):
        if not (0 <= handle < self.MAX):
            return -1
        conn = self.conns.get(handle)
        if conn is None:
            return 0
        self._flush(conn)
        self._fill(conn)
        return 2               # TCPM_ESTAB, mesmo apos FIN do par

    def eof(self, handle):
        conn = self.conns.get(handle)
        if conn is None:
            return 1
        self._flush(conn)
        self._fill(conn)
        # so com o ring drenado: o servidor processa tudo o que
        # o cliente enviou antes de fechar (ver cabecalho)
        return 1 if (conn.eof and not conn.rx) else 0

    def close(self, handle, abort=False):
        conn = self.conns.pop(handle, None)
        if conn is not None:
            self._log("tcp_conn_%s h=%d rx=%d tx=%d eof=%s"
                      % ("abort" if abort else "close", handle,
                         len(conn.rx), len(conn.tx), conn.eof))
            if abort:
                self._close_sock(conn, abort=True)
            else:
                # handle livre ja; socket drena em service()
                conn.closing_since = time.monotonic()
                self.closing.append(conn)
                self._flush(conn)
        return 0

    @staticmethod
    def _close_sock(conn, abort=False):
        try:
            if abort:
                conn.sock.setsockopt(
                    socket.SOL_SOCKET, socket.SO_LINGER,
                    struct.pack("ii", 1, 0))
            conn.sock.close()
        except OSError:
            pass

    # ligacao legada (cliente, uma so): tcp_connect/send/recv/close
    def legacy_connect(self, ip_bytes, port):
        self.legacy_close()
        try:
            sock = socket.create_connection(
                (socket.inet_ntoa(ip_bytes), port), timeout=5)
        except OSError:
            return -1
        sock.setblocking(False)
        self.legacy = Conn(sock)
        return 0

    def legacy_send(self, data):
        if self.legacy is None or not data:
            return 0
        self._flush(self.legacy)
        n = min(len(data), 65536 - len(self.legacy.tx))
        if n <= 0:
            return 0
        self.legacy.tx += data[:n]
        self._flush(self.legacy)
        return n

    def legacy_recv(self, maxlen):
        if self.legacy is None or maxlen <= 0:
            return b""
        self._flush(self.legacy)
        self._fill(self.legacy)
        n = min(maxlen, len(self.legacy.rx))
        data = bytes(self.legacy.rx[:n])
        del self.legacy.rx[:n]
        return data

    def legacy_close(self, abort=False):
        if self.legacy is not None:
            conn, self.legacy = self.legacy, None
            if abort:
                self._close_sock(conn, abort=True)
            else:
                conn.closing_since = time.monotonic()
                self.closing.append(conn)
                self._flush(conn)
        return 0

    def close_all(self):
        self.unlisten()
        for handle in list(self.conns):
            self.close(handle, abort=True)
        for conn in self.closing:
            self._close_sock(conn, abort=True)
        self.closing = []
        self.legacy_close(abort=True)
        for conn in self.closing:
            self._close_sock(conn, abort=True)
        self.closing = []


# ------------------------------------------------------------------
# Maquina Unicorn + thread do ssh_poll
# ------------------------------------------------------------------
class Asm:
    def __init__(self, code, syms, stub_names, disk, verbose=False):
        from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN
        from unicorn import UC_HOOK_CODE, arm64_const as C
        self.C = C
        self.uc = Uc(UC_ARCH_ARM64, UC_MODE_LITTLE_ENDIAN)
        self.uc.mem_map(BASE, MEM)
        self.uc.mem_write(BASE, code)
        self.syms = syms
        self.disk = disk
        self.bridge = Bridge()
        self.verbose = verbose
        self.hook_error = None
        self.generic_calls = []
        self.console = bytearray()
        self._entropy_ctr = 0
        # heap do kmalloc do harness: lista de blocos first-fit
        # como boot.S (ver stub_kmalloc); [addr, tamanho, livre,
        # pedido] com cabecalho de 32 B + canario de 16 B
        self._heap_base = syms.get("h_heap", 0)
        self._heap_size = 8388608
        self._heap_blocks = [[self._heap_base, self._heap_size,
                              True, 0]] if self._heap_base else []
        self.heap_allocs = 0
        self.heap_frees = 0
        self.heap_live_bytes = 0
        self.heap_peak_bytes = 0
        self.heap_errors = []      # double-free/invalido/canario
        self.heap_failures = 0     # kmalloc devolveu 0
        self.control = []          # pedidos da thread principal
        self.control_lock = threading.Lock()
        self.control_timeouts = 0
        self.client_not_free = 0
        # estado da thread do poll (para diagnostico)
        self.poll_calls = 0
        self.poll_slices = 0
        self.poll_in_progress = False
        self.poll_last_rc = None
        self.poll_last_pc = None
        self.stub_by_addr = {syms[n]: n for n in stub_names
                             if n in syms}
        self.mem_invalid = []
        self._in_hook = False
        self.poll_error = None
        if self.stub_by_addr:
            addrs = list(self.stub_by_addr)
            self.uc.hook_add(UC_HOOK_CODE, self._hook,
                             begin=min(addrs), end=max(addrs) + 4)
        from unicorn import UC_HOOK_MEM_INVALID
        self.uc.hook_add(UC_HOOK_MEM_INVALID,
                         self._mem_invalid)

    def _mem_invalid(self, uc, access, address, size, value,
                     _data):
        self.mem_invalid.append(
            (access, address, size,
             uc.reg_read(self.C.UC_ARM64_REG_PC)))
        return False

    def diag(self):
        C = self.C
        regs = {}
        for nome in ("PC", "SP", "X30", "X0", "X1", "X2", "X3",
                     "X19", "X20", "X21", "X22"):
            regs[nome] = hex(self.uc.reg_read(
                getattr(C, "UC_ARM64_REG_" + nome)))
        # simbolo mais proximo do PC
        pc = self.uc.reg_read(C.UC_ARM64_REG_PC)
        perto = min(
            ((pc - addr, nome) for nome, addr in
             self.syms.items() if 0 <= pc - addr < 0x100000),
            default=None)
        return ("regs=%s perto=%s mem_invalid=%s ponte=%s "
                "genericos=%s consola=%r"
                % (regs, perto, self.mem_invalid[-4:],
                   self.bridge.log[-12:], self.generic_calls,
                   bytes(self.console)[-200:]))

    def _word_opt(self, nome):
        return self.word(nome) if nome in self.syms else None

    def snapshot(self):
        """Estado do servidor numa so leitura. SO chamar na
        thread do emulador (via control) ou com o poll parado:
        o Unicorn nao e thread-safe. ssh_status e reconstruido
        das variaveis que a propria funcao le (ssh.S), sem
        chamar codigo asm a meio de um ssh_poll por retomar."""
        listening = self._word_opt("ssh_listening")
        handle = self._word_opt("ssh_client_handle")
        authed = self._word_opt("ssh_authed")
        chan = self._word_opt("ssh_chan_open")
        erro = self._word_opt("ssh_last_error")
        status = None
        if None not in (listening, handle, authed, chan, erro):
            status = ((1 if listening else 0)
                      | (2 if handle >= 0 else 0)
                      | (4 if authed else 0)
                      | (8 if chan else 0)
                      | (16 if erro else 0))
        b = self.bridge
        return {
            "status": status, "last_error": erro,
            "listening": listening, "client_handle": handle,
            "authed": authed, "chan_open": chan,
            "listen_port": b.listen_port,
            "conns": {h: (len(c.rx), len(c.tx), c.eof, c.err)
                      for h, c in b.conns.items()},
            "closing": len(b.closing),
            "accepted": b.accepted,
            "partial_sends": b.partial_sends,
            "poll_calls": self.poll_calls,
            "poll_slices": self.poll_slices,
            "poll_in_progress": self.poll_in_progress,
            "poll_last_rc": self.poll_last_rc,
            "heap_live": self.heap_live_bytes,
            "heap_errors": len(self.heap_errors),
            "heap_failures": self.heap_failures,
            "poll_error": self.poll_error,
        }

    @staticmethod
    def snapshot_str(snap):
        if not isinstance(snap, dict):
            return "snapshot=%r" % (snap,)
        return ("status=%r last_error=%r handle=%r authed=%r "
                "chan=%r listen=%r conns=%r closing=%d "
                "accepted=%d partial_sends=%d poll=%d/%d%s "
                "heap_live=%d heap_err=%d heap_fail=%d%s"
                % (snap["status"], snap["last_error"],
                   snap["client_handle"], snap["authed"],
                   snap["chan_open"], snap["listen_port"],
                   snap["conns"], snap["closing"],
                   snap["accepted"], snap["partial_sends"],
                   snap["poll_calls"], snap["poll_slices"],
                   " (a meio)" if snap["poll_in_progress"]
                   else "",
                   snap["heap_live"], snap["heap_errors"],
                   snap["heap_failures"],
                   " poll_error=%r" % snap["poll_error"]
                   if snap["poll_error"] else ""))

    # -- memoria / registos --
    def mem(self, addr, n):
        return bytes(self.uc.mem_read(addr, n))

    @staticmethod
    def mem_ok(addr, n):
        return (BASE <= addr and 0 <= n
                and addr + n <= BASE + MEM)

    def put(self, sym, data):
        self.uc.mem_write(self.syms[sym], data)
        return self.syms[sym]

    def put_str(self, sym, txt):
        return self.put(sym, txt.encode("utf-8") + b"\0")

    def word(self, sym):
        return struct.unpack("<i", self.mem(self.syms[sym], 4))[0]

    def poke_word(self, sym, val):
        self.uc.mem_write(self.syms[sym],
                          struct.pack("<i", val))

    def cstr(self, addr, maxlen=4096):
        data = self.mem(addr, maxlen)
        return data.split(b"\0")[0]

    def call(self, name, *args, timeout_us=30_000_000,
             count=2_000_000_000):
        """Chamada completa; devolve w0 com sinal. Levanta se a
        funcao nao retornar dentro do limite."""
        rc, done = self.call_slice(name, args, timeout_us, count)
        if not done:
            raise RuntimeError("%s nao retornou (limite do "
                               "harness)" % name)
        return rc

    def call_slice(self, name, args=(), timeout_us=1_000_000,
                   count=25_000_000):
        # Fatia limitada sobretudo por contagem de instrucoes
        # (deterministica); o timeout de parede e so rede de
        # seguranca p/ lacos presos em hooks que dormem.
        C = self.C
        # registos de argumento a zero salvo os passados: sem
        # isto ssh_poll herdava X0..X7 da chamada anterior
        # (ssh_status/control) e a entrada variava entre corridas
        for i in range(19):
            self.uc.reg_write(getattr(C, "UC_ARM64_REG_X%d" % i),
                              0)
        regs = [C.UC_ARM64_REG_X0, C.UC_ARM64_REG_X1,
                C.UC_ARM64_REG_X2, C.UC_ARM64_REG_X3,
                C.UC_ARM64_REG_X4, C.UC_ARM64_REG_X5,
                C.UC_ARM64_REG_X6, C.UC_ARM64_REG_X7]
        for reg, val in zip(regs, args):
            self.uc.reg_write(reg, val & 0xFFFFFFFFFFFFFFFF)
        self.uc.reg_write(C.UC_ARM64_REG_SP, BASE + MEM - 0x10000)
        self.uc.reg_write(C.UC_ARM64_REG_X30, SENTINEL)
        return self._run(self.syms[name], timeout_us, count)

    def _run(self, pc, timeout_us, count):
        C = self.C
        self.hook_error = None
        self.uc.emu_start(pc, SENTINEL, timeout=timeout_us,
                          count=count)
        if self.hook_error is not None:
            raise RuntimeError("hook: %r" % (self.hook_error,))
        done = self.uc.reg_read(C.UC_ARM64_REG_PC) == SENTINEL
        v = self.uc.reg_read(C.UC_ARM64_REG_X0) & 0xFFFFFFFF
        return (v - 2**32 if v >= 2**31 else v), done

    # -- pedidos da thread principal (aplicados na thread do
    #    emulador: entre ssh_poll ou em hooks ociosos) --
    def request(self, action, timeout=5.0):
        item = {"action": action, "event": threading.Event(),
                "result": None}
        with self.control_lock:
            self.control.append(item)
        if item["event"].wait(timeout):
            return item["result"]
        # Timeout: retirar da fila. Antes o pedido ficava e
        # executava tarde (poke de cfg aplicado a meio de outro
        # teste, ssh_status obsoletos acumulados a bloquear os
        # seguintes) -- fonte directa de intermitencia.
        with self.control_lock:
            if item in self.control:
                self.control.remove(item)
                self.control_timeouts += 1
                return None
        # Ja estava a executar na thread do emulador: esperar
        # que termine para nao deixar efeito tardio por relatar.
        if item["event"].wait(10):
            return item["result"]
        self.control_timeouts += 1
        return None

    def process_control(self, allow_call=False, idle=False):
        """allow_call: entre ssh_poll completos (unico sitio
        onde chamar asm e seguro). idle: hook onde o servidor
        espera entrada (accept/recv sem dados, net_poll) --
        poke de cfg pode aplicar-se ai, como uma mudanca de
        configuracao real a meio da espera. Entre fatias de um
        poll por retomar SO leituras: um poke ai era observado
        a meio de uma operacao, em ponto nao deterministico."""
        while True:
            with self.control_lock:
                if not self.control:
                    return
                idx = None
                for i, cand in enumerate(self.control):
                    kind = cand["action"][0]
                    if kind in ("read_word", "read_mem",
                                "snapshot"):
                        idx = i
                        break
                    if kind == "poke_word" and (
                            idle or (allow_call
                                     and not self._in_hook)):
                        idx = i
                        break
                    if kind == "call" and allow_call \
                            and not self._in_hook:
                        idx = i
                        break
                if idx is None:
                    return
                item = self.control.pop(idx)
            try:
                kind = item["action"][0]
                if kind == "poke_word":
                    self.poke_word(item["action"][1],
                                   item["action"][2])
                    item["result"] = True
                elif kind == "read_word":
                    item["result"] = self.word(item["action"][1]) \
                        if item["action"][1] in self.syms else None
                elif kind == "read_mem":
                    nome, n = item["action"][1], item["action"][2]
                    item["result"] = self.mem(self.syms[nome], n) \
                        if nome in self.syms else None
                elif kind == "snapshot":
                    item["result"] = self.snapshot()
                elif kind == "call":
                    item["result"] = self.call(
                        item["action"][1],
                        *item["action"][2:])
            except Exception as exc:      # noqa: BLE001
                item["result"] = exc
            item["event"].set()

    # -- hook dos stubs --
    def _hook(self, uc, address, size, _data):
        name = self.stub_by_addr.get(address)
        if name is None:
            return
        C = self.C
        regs = [C.UC_ARM64_REG_X0, C.UC_ARM64_REG_X1,
                C.UC_ARM64_REG_X2, C.UC_ARM64_REG_X3,
                C.UC_ARM64_REG_X4, C.UC_ARM64_REG_X5]
        args = [uc.reg_read(r) for r in regs]
        self._in_hook = True
        try:
            handler = getattr(self, "stub_" + name, None)
            if handler is None:
                if name not in self.generic_calls:
                    self.generic_calls.append(name)
                ret = 0
            else:
                ret = handler(*args)
        except Exception as exc:          # noqa: BLE001
            self.hook_error = exc
            self._in_hook = False
            uc.emu_stop()
            return
        self._in_hook = False
        uc.reg_write(C.UC_ARM64_REG_X0,
                     ret & 0xFFFFFFFFFFFFFFFF)
        uc.reg_write(C.UC_ARM64_REG_PC,
                     uc.reg_read(C.UC_ARM64_REG_X30))

    # SD em RAM
    def stub_sd_read_blocks(self, lba, n, buf, *a):
        n &= 0xFFFFFFFF
        ini, fim = lba * 512, (lba + n) * 512
        if fim > len(self.disk) or not self.mem_ok(buf, n * 512):
            return -1
        self.uc.mem_write(buf, bytes(self.disk[ini:fim]))
        return 0

    def stub_sd_write_blocks(self, lba, n, buf, *a):
        n &= 0xFFFFFFFF
        ini, fim = lba * 512, (lba + n) * 512
        if fim > len(self.disk) or not self.mem_ok(buf, n * 512):
            return -1
        self.disk[ini:fim] = self.mem(buf, n * 512)
        return 0

    def stub_sd_flush(self, *a):
        return 0

    # consola (capturada, nao impressa salvo --verbose)
    def _console(self, data):
        self.console += data
        del self.console[:-8192]
        if self.verbose:
            sys.stdout.write(data.decode("utf-8", "replace"))
            sys.stdout.flush()

    def stub_print_string(self, ptr, *a):
        self._console(self.cstr(ptr))
        return 0

    def stub_putc(self, ch, *a):
        self._console(bytes([ch & 0xFF]))
        return 0

    def stub_print_dec(self, val, *a):
        self._console(str(val & 0xFFFFFFFF).encode())
        return 0

    def stub_print_hex(self, val, *a):
        self._console(("%x" % (val & 0xFFFFFFFFFFFFFFFF)).encode())
        return 0

    # relogios / entropia de teste
    def stub_net_now_ms(self, *a):
        return int(time.monotonic() * 1000)

    def stub_wall_now_unix_ms(self, *a):
        return int(time.time() * 1000)

    def stub_uptime_seconds(self, *a):
        return int(time.monotonic())

    def stub_delay_ms(self, ms, *a):
        time.sleep(min(ms & 0xFFFFFFFF, 1000) / 1000.0)
        return 0

    def _entropy(self, buf, length):
        length &= 0xFFFFFFFF
        if length > 1 << 20 or not self.mem_ok(buf, length):
            return -1
        data = b""
        while len(data) < length:
            self._entropy_ctr += 1
            data += hashlib.sha256(
                b"PiOS-ASM entropia de teste SSH"
                + struct.pack("<Q", self._entropy_ctr)).digest()
        self.uc.mem_write(buf, data[:length])
        return 0

    def stub_tls_entropy(self, buf, length, *a):
        return self._entropy(buf, length)

    def stub_entropy_fill(self, buf, length, *a):
        return self._entropy(buf, length)

    def stub_uart_try_getc(self, *a):
        return -1

    # kmalloc/kfree: mesma semantica do boot.S -- first-fit com
    # divisao e juncao de vizinhos livres, cabecalho de 32 B,
    # SEM zeroing (o stub antigo zerava e so reutilizava
    # blocos do mesmo tamanho: mascarava uso de memoria nao
    # inicializada e esgotava a arena de forma diferente da
    # real apos muitas ligacoes). Acrescentos so de
    # diagnostico: canario de 16 B no fim de cada bloco,
    # veneno 0xA5 ao libertar (use-after-free deterministico
    # em vez de ler dados velhos por sorte) e registo de
    # double-free/ponteiro invalido/canario esmagado, que
    # reprova no fim em vez de corromper em silencio.
    _HEAP_MAGIC = 0x50494F5348454150      # "PIOSHEAP"
    _HEAP_CANARY = bytes(range(0xC0, 0xD0))

    def stub_kmalloc(self, size, *a):
        if size > self._heap_size:
            self.heap_failures += 1
            return 0
        need = max(64, ((size + 15) & ~15) + 48)
        for i, bloco in enumerate(self._heap_blocks):
            addr, bsize, livre, _pedido = bloco
            if not livre or bsize < need:
                continue
            if bsize - need >= 64:        # dividir, como boot.S
                bloco[1] = need
                self._heap_blocks.insert(
                    i + 1, [addr + need, bsize - need, True, 0])
                bsize = need
            bloco[2] = False
            bloco[3] = size
            ptr = addr + 32
            self.uc.mem_write(addr, struct.pack(
                "<QQQ", bsize | 1, 0, self._HEAP_MAGIC))
            self.uc.mem_write(addr + bsize - 16,
                              self._HEAP_CANARY)
            self.heap_allocs += 1
            self.heap_live_bytes += bsize
            self.heap_peak_bytes = max(self.heap_peak_bytes,
                                       self.heap_live_bytes)
            return ptr
        self.heap_failures += 1
        return 0

    def stub_kfree(self, ptr, *a):
        if not ptr:
            return 0                      # no-op, como boot.S
        for i, bloco in enumerate(self._heap_blocks):
            addr, bsize, livre, pedido = bloco
            if addr + 32 != ptr:
                continue
            if livre:
                self.heap_errors.append(
                    "double-free ptr=%#x pedido=%d" % (ptr, pedido))
                return 0
            cab = self.mem(addr, 24)
            _tam, _ant, magic = struct.unpack("<QQQ", cab)
            if magic != self._HEAP_MAGIC:
                self.heap_errors.append(
                    "cabecalho heap esmagado ptr=%#x pedido=%d"
                    % (ptr, pedido))
            if self.mem(addr + bsize - 16, 16) != \
                    self._HEAP_CANARY:
                self.heap_errors.append(
                    "canario heap esmagado ptr=%#x pedido=%d "
                    "bloco=%d (escrita alem do pedido?)"
                    % (ptr, pedido, bsize))
            # veneno: quem ler depois do free ve 0xA5, sempre
            self.uc.mem_write(ptr, b"\xa5" * (bsize - 48))
            bloco[2] = True
            bloco[3] = 0
            self.heap_frees += 1
            self.heap_live_bytes -= bsize
            # juntar com vizinhos livres, como boot.S
            if i + 1 < len(self._heap_blocks) \
                    and self._heap_blocks[i + 1][2]:
                bloco[1] += self._heap_blocks[i + 1][1]
                del self._heap_blocks[i + 1]
            if i > 0 and self._heap_blocks[i - 1][2]:
                self._heap_blocks[i - 1][1] += bloco[1]
                del self._heap_blocks[i]
            return 0
        self.heap_errors.append("kfree de ponteiro invalido "
                                "ptr=%#x" % ptr)
        return 0

    # utilitarios de texto/memoria (so se os modulos nao os tiverem)
    def stub_strcmp(self, a, b, *rest):
        return (self.cstr(a) > self.cstr(b)) - \
               (self.cstr(a) < self.cstr(b))

    def stub_strlen(self, a, *rest):
        return len(self.cstr(a))

    def stub_memcpy(self, dst, src, n, *rest):
        n &= 0xFFFFFFFF
        if not (self.mem_ok(dst, n) and self.mem_ok(src, n)):
            raise ValueError("memcpy fora da RAM dst=%#x "
                             "src=%#x n=%d" % (dst, src, n))
        self.uc.mem_write(dst, self.mem(src, n))
        return dst

    stub_memmove = stub_memcpy

    def stub_memset(self, dst, val, n, *rest):
        n &= 0xFFFFFFFF
        if not self.mem_ok(dst, n):
            raise ValueError("memset fora da RAM dst=%#x n=%d"
                             % (dst, n))
        self.uc.mem_write(dst, bytes([val & 0xFF]) * n)
        return dst

    def stub_memcmp(self, a, b, n, *rest):
        n &= 0xFFFFFFFF
        if not (self.mem_ok(a, n) and self.mem_ok(b, n)):
            raise ValueError("memcmp fora da RAM a=%#x b=%#x "
                             "n=%d" % (a, b, n))
        return (self.mem(a, n) > self.mem(b, n)) - \
               (self.mem(a, n) < self.mem(b, n))

    def stub_strcpy(self, dst, src, *rest):
        self.uc.mem_write(dst, self.cstr(src) + b"\0")
        return dst

    def stub_strncpy(self, dst, src, n, *rest):
        n &= 0xFFFFFFFF
        data = self.cstr(src)[:n]
        self.uc.mem_write(dst, data + bytes(n - len(data)))
        return dst

    def stub_strcat(self, dst, src, *rest):
        ini = len(self.cstr(dst))
        self.uc.mem_write(dst + ini, self.cstr(src) + b"\0")
        return dst

    # TCP multi-ligacao
    def stub_tcp_listen(self, port, *a):
        return self.bridge.listen(port & 0xFFFF)

    def stub_tcp_unlisten(self, *a):
        return self.bridge.unlisten()

    def stub_tcp_accept(self, *a):
        handle = self.bridge.accept()
        if handle < 0:
            self.process_control(idle=True)
            time.sleep(0.001)
        return handle

    def stub_tcp_conn_connect(self, ip_ptr, port, *a):
        if not self.mem_ok(ip_ptr, 4):
            return -1
        return self.bridge.connect(self.mem(ip_ptr, 4),
                                   port & 0xFFFF)

    def stub_tcp_conn_send(self, handle, buf, length, *a):
        length &= 0xFFFFFFFF
        # a ponte aceita no maximo CHUNK: ler mais da RAM do
        # emulado so arriscava falhar fora do buffer real
        n = min(length, Bridge.CHUNK)
        if not self.mem_ok(buf, n):
            return 0
        return self.bridge.send(handle & 0xFFFFFFFF,
                                self.mem(buf, n))

    def stub_tcp_conn_recv(self, handle, buf, maxlen, *a):
        maxlen &= 0xFFFFFFFF
        if not self.mem_ok(buf, min(maxlen, Bridge.CHUNK)):
            return 0
        data = self.bridge.recv(handle & 0xFFFFFFFF, maxlen)
        if data:
            self.uc.mem_write(buf, data)
        else:
            self.process_control(idle=True)
            time.sleep(0.001)
        return len(data)

    def stub_tcp_conn_close(self, handle, *a):
        return self.bridge.close(handle & 0xFFFFFFFF)

    def stub_tcp_conn_abort(self, handle, *a):
        return self.bridge.close(handle & 0xFFFFFFFF, abort=True)

    def stub_tcp_conn_state(self, handle, *a):
        return self.bridge.state(handle & 0xFFFFFFFF)

    def stub_tcp_conn_eof(self, handle, *a):
        return self.bridge.eof(handle & 0xFFFFFFFF)

    # TCP legado (cliente) + variaveis tcp_state/tcp_eof/tcp_err
    def _legacy_words(self, state, eof):
        if "tcp_state" in self.syms:
            self.poke_word("tcp_state", state)
        if "tcp_eof" in self.syms:
            self.poke_word("tcp_eof", eof)

    def stub_tcp_connect(self, ip_ptr, port, *a):
        if not self.mem_ok(ip_ptr, 4):
            return -1
        rc = self.bridge.legacy_connect(self.mem(ip_ptr, 4),
                                        port & 0xFFFF)
        self._legacy_words(2 if rc == 0 else 0, 0)
        return rc

    def stub_tcp_send(self, buf, length, *a):
        n = min(length & 0xFFFFFFFF, 65536)
        if not self.mem_ok(buf, n):
            return 0
        return self.bridge.legacy_send(self.mem(buf, n))

    def stub_tcp_recv(self, buf, maxlen, *a):
        maxlen &= 0xFFFFFFFF
        if not self.mem_ok(buf, min(maxlen, Bridge.CHUNK)):
            return 0
        data = self.bridge.legacy_recv(maxlen)
        if data:
            self.uc.mem_write(buf, data)
        elif self.bridge.legacy is not None and \
                self.bridge.legacy.eof and \
                not self.bridge.legacy.rx:
            self._legacy_words(0, 1)
        else:
            self.process_control(idle=True)
            time.sleep(0.001)
        return len(data)

    def stub_tcp_close(self, *a):
        self.bridge.legacy_close()
        self._legacy_words(0, 0)
        return 0

    def stub_tcp_abort(self, *a):
        self.bridge.legacy_close(abort=True)
        self._legacy_words(0, 1)
        return 0

    def stub_net_poll(self, *a):
        self.bridge.service()
        self.process_control(idle=True)
        time.sleep(0.001)
        return 0


class PollThread(threading.Thread):
    """Corre ssh_poll() em fatias; se uma chamada bloquear (ex.:
    servir uma sessao inteira), retoma do PC onde parou em vez de
    reentrar -- o estado em RAM/pilha fica intacto."""

    def __init__(self, asm):
        super().__init__(daemon=True, name="ssh-poll")
        self.asm = asm
        self.stop_flag = threading.Event()
        self.calls = 0
        self.slices = 0
        self.last_rc = None
        self.error = None

    def run(self):
        asm = self.asm
        pc = asm.syms["ssh_poll"]
        novo = True
        while not self.stop_flag.is_set():
            # net_poll da ponte + controlo: entre polls completos
            # tudo; entre fatias de um poll por retomar so
            # leituras/snapshot (process_control trata disso)
            asm.bridge.service()
            asm.process_control(allow_call=novo)
            asm.poll_in_progress = True
            try:
                if novo:
                    rc, done = asm.call_slice("ssh_poll")
                else:
                    rc, done = asm._run(pc, 1_000_000,
                                        25_000_000)
            except Exception as exc:      # noqa: BLE001
                asm.poll_in_progress = False
                self.error = exc
                asm.poll_error = "%r (errno=%s) %s | %s" % (
                    exc, getattr(exc, "errno", "?"),
                    Asm.snapshot_str(asm.snapshot()), asm.diag())
                return
            self.last_rc = rc
            asm.poll_last_rc = rc
            asm.poll_last_pc = asm.uc.reg_read(
                asm.C.UC_ARM64_REG_PC)
            if done:
                self.calls += 1
                asm.poll_calls = self.calls
                asm.poll_in_progress = False
                novo = True
                time.sleep(0.001)
            else:
                self.slices += 1
                asm.poll_slices = self.slices
                novo = False
                pc = asm.poll_last_pc

    def stop(self):
        self.stop_flag.set()
        self.join(timeout=3)
        if self.is_alive():
            self.asm.bridge.close_all()
            self.join(timeout=2)


# ------------------------------------------------------------------
# Clientes OpenSSH reais
# ------------------------------------------------------------------
class Clients:
    def __init__(self, tmp, timeout):
        self.tmp = tmp
        self.timeout = timeout
        self.asm = None            # p/ esperar cliente livre
        self.known_hosts = os.path.join(tmp, "known_hosts")
        self.askpass = os.path.join(tmp, "askpass.sh")
        with open(self.askpass, "w") as f:
            f.write("#!/bin/sh\nprintf %s \"$PIOS_SSH_TEST_PASS\"\n")
        os.chmod(self.askpass, 0o700)

    def env(self, senha):
        env = dict(os.environ)
        env.update({
            "SSH_ASKPASS": self.askpass,
            "SSH_ASKPASS_REQUIRE": "force",
            "PIOS_SSH_TEST_PASS": senha,
            "DISPLAY": env.get("DISPLAY", ":0"),
            "TERM": "xterm",
        })
        return env

    def opts(self, cipher="aes256-gcm@openssh.com",
             strict="yes", verbose=True):
        # verbose sempre (-v; "vvv" p/ a prova de negociacao):
        # so aparece no relato quando algo falha, e sem ele um
        # rc=255/1 nao dizia se era kex, auth, canal ou fecho
        opts = [
            "-o", "StrictHostKeyChecking=" + strict,
            "-o", "UserKnownHostsFile=" + self.known_hosts,
            "-o", "GlobalKnownHostsFile=/dev/null",
            "-o", "PreferredAuthentications=password",
            "-o", "PubkeyAuthentication=no",
            "-o", "NumberOfPasswordPrompts=1",
            "-o", "ConnectTimeout=5",
            "-o", "ConnectionAttempts=1",
            "-o", "KexAlgorithms=curve25519-sha256",
            "-o", "HostKeyAlgorithms=ssh-ed25519",
            "-o", "Ciphers=" + cipher,
            "-o", "LogLevel=" + ("VERBOSE" if verbose
                                 else "ERROR"),
        ]
        if verbose == "vvv":
            opts.insert(0, "-vvv")
        elif verbose:
            opts.insert(0, "-v")
        return opts

    def run(self, args, senha, entrada=None, timeout=None):
        marca_sent = (len(self.asm.bridge.sent)
                      if self.asm is not None else 0)
        try:
            proc = subprocess.run(
                args, input=entrada, capture_output=True,
                timeout=timeout or self.timeout,
                env=self.env(senha))
        except subprocess.TimeoutExpired as exc:
            proc = subprocess.CompletedProcess(
                args, -999, exc.stdout or b"",
                (exc.stderr or b"") + b"\n[harness: timeout]")
        if self.asm is not None:
            # snapshot logo a saida do cliente (antes de esperar
            # libertar): e o estado que explica um rc != 0
            snap = self.asm.request(("snapshot",), timeout=3)
            proc.diag = Asm.snapshot_str(snap)
            if b"message authentication code incorrect" in (
                    proc.stderr or b""):
                diag_mac(self.asm,
                         bytes(self.asm.bridge.sent[marca_sent:]))
            # servidor de um cliente: esperar o poll libertar
            # antes da proxima ligacao (senao fecha a extra e o
            # rc=255 seguinte e cascata, nao causa). Prazo
            # generoso porque so se espera se ainda nao libertou
            # e o Unicorn pode estar a meio de cripto/job; nao
            # libertar dentro dele e falha registada, nao silencio.
            if not wait_client_free(self.asm, timeout=20):
                self.asm.client_not_free += 1
                check(False, "cliente nao libertado apos %s "
                             "(%s)" % (args[0], proc.diag))
        return proc

    def exec_cmd(self, port, user, senha, comando, **kw):
        args = (["ssh", "-T", "-p", str(port)] + self.opts(**kw)
                + ["%s@127.0.0.1" % user, comando])
        return self.run(args, senha)

    def sftp(self, port, user, senha, comandos):
        # sem -b: o modo batch desativa prompts de senha
        # (BatchMode) e o askpass deixava de ser usado; em troca
        # os erros tem de ser lidos da saida (sftp_errors),
        # porque sem batch o rc final pode ser 0 apos um put
        # falhado
        args = (["sftp", "-P", str(port)]
                + self.opts() + ["%s@127.0.0.1" % user])
        return self.run(args, senha,
                        entrada=("\n".join(comandos + ["bye"])
                                 + "\n").encode(),
                        # 70 KiB por buffers de 1 KiB + AES-GCM/
                        # SHA emulados: prazo largo, caminho
                        # normal nao o usa
                        timeout=max(self.timeout * 4, 45))

    def scp(self, port, user, senha, origem, destino,
            legado=False):
        args = ["scp", "-P", str(port)]
        if legado:
            args.append("-O")
        args += self.opts(verbose="vvv") + [origem, destino]
        return self.run(args, senha,
                        timeout=max(self.timeout * 4, 45))


def sftp_errors(proc):
    """Linhas de erro na saida do sftp interactivo (rc nao chega)."""
    txt = (proc.stdout + proc.stderr).decode("utf-8", "replace")
    marcas = ("couldn't", "connection closed", "no such file",
              "permission denied", "not found", "failed",
              "remote mkdir", "remote rename", "remote remove")
    return [ln.strip() for ln in txt.splitlines()
            if not ln.startswith(("debug1:", "debug2:",
                                  "debug3:"))
            and any(m in ln.lower() for m in marcas)]


def diag_mac(asm, dados):
    """MAC incorrect no cliente: decifrar offline os pacotes que
    o servidor enfileirou nesta ligacao (bridge.sent) com a chave/
    IV finais e dizer, pacote a pacote, que delta de IV bate.
    Delta esperado do pacote i: -(total-i). Desvio = IV consumido
    sem envio, pacote duplicado/perdido ou bytes corrompidos."""
    try:
        chave = asm.request(("read_mem", "ssh_send_key", 32),
                            timeout=3)
        iv_final = asm.request(("read_mem", "ssh_send_iv", 12),
                               timeout=3)
        keylen = asm.request(("read_word", "ssh_send_keylen"),
                             timeout=3) or 32
        seq_out = asm.request(("read_word", "ssh_seq_out"),
                              timeout=3)
        pend_chave = asm.request(
            ("read_mem", "ssh_pend_send_key", 32), timeout=3)
        pend_iv = asm.request(
            ("read_mem", "ssh_pend_send_iv", 12), timeout=3)
        shared = asm.request(("read_mem", "ssh_shared", 32),
                             timeout=3)
        exch_h = asm.request(("read_mem", "ssh_exchange_h", 32),
                             timeout=3)
        sessao = asm.request(("read_mem", "ssh_session_id", 32),
                             timeout=3)
    except Exception as exc:  # diagnostico nunca mata o teste
        report("diag-mac: leitura de chave/IV falhou: %r" % (exc,))
        return
    if not chave or not iv_final:
        report("diag-mac: sem chave/IV legiveis")
        return
    chave = chave[:keylen]
    # reparse simples: claros ate NEWKEYS inclusive
    pos = dados.find(b"\n") + 1
    cifrados = []
    em_claro = True
    while pos + 4 <= len(dados):
        plen = struct.unpack(">I", dados[pos:pos + 4])[0]
        if plen < 5 or plen > 40000:
            report("diag-mac: packet_length absurdo %d em %d "
                   "(claro=%s)" % (plen, pos, em_claro))
            break
        if em_claro:
            tipo = dados[pos + 5] if pos + 5 < len(dados) else -1
            pos += 4 + plen
            if tipo == 21:
                em_claro = False
            continue
        if pos + 4 + plen + 16 > len(dados):
            report("diag-mac: cifrado truncado em %d plen=%d "
                   "restam=%d" % (pos, plen, len(dados) - pos))
            break
        cifrados.append((pos, plen))
        pos += 4 + plen + 16
    report("diag-mac: %d bytes, %d pacotes cifrados, seq_out=%r "
           "keylen=%d pend_chave_igual=%s pend_iv_delta=%s"
           % (len(dados), len(cifrados), seq_out, keylen,
              bool(pend_chave and pend_chave[:keylen] == chave),
              (int.from_bytes(iv_final, "big")
               - int.from_bytes(pend_iv, "big"))
              if pend_iv else None))
    if shared and exch_h and sessao:
        chave0 = ssh_derive_recalc(shared, exch_h, sessao,
                                   b"D", keylen)
        iv0 = ssh_derive_recalc(shared, exch_h, sessao,
                                b"B", 12)
        report("diag-mac: recalc chave_igual=%s iv_delta=%d"
               % (chave0 == chave,
                  int.from_bytes(iv_final, "big")
                  - int.from_bytes(iv0, "big")))
    for i, (off, plen) in enumerate(cifrados):
        aad = dados[off:off + 4]
        corpo = dados[off + 4:off + 4 + plen]
        tag = dados[off + 4 + plen:off + 4 + plen + 16]
        esperado = -(len(cifrados) - i)
        achados = []
        for delta in range(esperado - 12, esperado + 13):
            claro = aes_gcm_decrypt(
                chave, _iv_delta(iv_final, delta), aad, corpo, tag)
            if claro is not None:
                tipo = claro[1] if len(claro) > 1 else -1
                achados.append("delta=%d tipo=%d" % (delta, tipo))
        report("diag-mac: pkt %d off=%d plen=%d esperado=%d -> %s"
               % (i, off, plen, esperado,
                  ", ".join(achados) or "NENHUM delta bate"))


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def read_banner(port, timeout=10.0):
    """Liga cru UMA vez e le o banner. So repete a ligacao se
    for recusada (listener ainda nao subiu -- nao consome o
    cliente unico do servidor). Antes, banner lento fazia
    fechar e religar: a 2a ligacao era fechada como extra e a
    1a ficava a ocupar o servidor, em cascata nao deterministica.
    Envia ja o banner do cliente, como manda o SSH (ambos os
    lados falam primeiro), sem esperar timeout p/ o fazer."""
    fim = time.time() + timeout
    while True:
        try:
            s = socket.create_connection(
                ("127.0.0.1", port),
                timeout=max(0.2, fim - time.time()))
            break
        except OSError:
            if time.time() >= fim:
                return b""
            time.sleep(0.1)
    with s:
        try:
            s.sendall(b"SSH-2.0-teste-pios\r\n")
        except OSError:
            return b""
        data = b""
        while time.time() < fim and len(data) < 4096:
            s.settimeout(max(0.1, fim - time.time()))
            try:
                chunk = s.recv(256)
            except (socket.timeout, TimeoutError, OSError):
                break
            if not chunk:
                break
            data += chunk
            for linha in data.split(b"\n")[:-1]:
                linha = linha.rstrip(b"\r")
                if linha.startswith(b"SSH-"):
                    return linha
        # parcial/sem newline: devolver o que houver p/ relatar
        linhas = [ln.rstrip(b"\r") for ln in data.split(b"\n")
                  if ln.strip()]
        return linhas[0] if linhas else data


def payload(n, rotulo):
    return hashlib.shake_256(rotulo).digest(n)


def sha(data):
    return hashlib.sha256(data).hexdigest()[:16]


def diff_report(got, esperado):
    """Primeiro offset diferente, quantos bytes diferem e se
    os diferentes sao zeros (diagnostico de corrupcao)."""
    if got == esperado:
        return "identico"
    n = min(len(got), len(esperado))
    primeiro = next((i for i in range(n)
                     if got[i] != esperado[i]), n)
    diferem = sum(1 for i in range(n) if got[i] != esperado[i])
    zeros = sum(1 for i in range(n)
                if got[i] != esperado[i] and got[i] == 0)
    return ("len %d vs %d, primeiro diff @%d (got %s vs "
            "esperado %s), %d bytes diferem (%d zeros), "
            "got[%d:%d]=%s esperado=%s"
            % (len(got), len(esperado), primeiro,
               got[primeiro:primeiro + 1].hex() or "-",
               esperado[primeiro:primeiro + 1].hex() or "-",
               diferem, zeros, primeiro, primeiro + 16,
               got[primeiro:primeiro + 16].hex(),
               esperado[primeiro:primeiro + 16].hex()))


# ------------------------------------------------------------------
def setup_asm(asm, port, skip_ssh_calls=False):
    """Monta FS, carrega utilizadores da imagem, configura SSH.
    Devolve True se a base do harness esta provada."""
    ok = True
    # como users_boot (session.S): leitura interna do
    # usuarios.db -- sem sessao, users_perm_path nega tudo
    if "users_internal" in asm.syms:
        asm.poke_word("users_internal", 1)
    rc = asm.call("fs_mount")
    ok &= check(rc == 0, "fs_mount da imagem mkfs.py (rc=%d)" % rc)
    caminho = "Sistema/Configurações/usuarios.db"
    asm.put_str("h_str", caminho)
    n = asm.call("fs_read_path", asm.syms["h_str"],
                 asm.syms["h_buf1"], 65536)
    ok &= check(n >= 512,
                "usuarios.db lido da imagem (%d bytes)" % n)
    if n >= 512:
        rc = asm.call("users_load", asm.syms["h_buf1"], n)
        ok &= check(rc == 3,
                    "users_load guard/admin/comum (n=%d)" % rc)
    if "users_internal" in asm.syms:
        asm.poke_word("users_internal", 0)
    asm.put_str("h_buf1", "guard")
    asm.put_str("h_buf2", SENHAS["guard"])
    rc = asm.call("users_login", asm.syms["h_buf1"],
                  asm.syms["h_buf2"], len(SENHAS["guard"]))
    ok &= check(rc == 0, "users_login guard com a senha de "
                          "teste (rc=%d)" % rc)
    asm.call("users_logout")
    if "session_uid" in asm.syms:
        ok &= check(asm.word("session_uid") == -1,
                    "sessao da interface limpa antes do SSH "
                    "(o servidor tem de autenticar sozinho)")
    if "cfg_ssh_on" in asm.syms:
        asm.poke_word("cfg_ssh_on", 1)
    if "cfg_ssh_port" in asm.syms:
        asm.poke_word("cfg_ssh_port", port)
    if not skip_ssh_calls and \
            "ssh_test_set_host_seed" in asm.syms:
        asm.put("h_seed", HOST_SEED)
        rc = asm.call("ssh_test_set_host_seed",
                      asm.syms["h_seed"])
        report("ssh_test_set_host_seed(semente32) rc=%d" % rc)
    if not skip_ssh_calls and "ssh_status" in asm.syms:
        report("ssh_status() inicial = %d"
               % asm.call("ssh_status"))
    if "ssh_last_error" in asm.syms:
        report("ssh_last_error inicial = %d (word)"
               % asm.word("ssh_last_error"))
    return ok


def test_pty(clients, port, timeout):
    """Shell interativo com pty: login, whoami, echo, pwd, exit."""
    import fcntl
    import pty
    import termios
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ,
                struct.pack("HHHH", 24, 80, 0, 0))
    # sem verbose: stderr vai p/ o mesmo tty e poluia o
    # transcript/padroes; o diagnostico vem do snapshot
    args = (["ssh", "-tt", "-p", str(port)]
            + clients.opts(verbose=False)
            + ["guard@127.0.0.1"])
    marca_sent = (len(clients.asm.bridge.sent)
                  if clients.asm is not None else 0)
    proc = subprocess.Popen(args, stdin=slave, stdout=slave,
                            stderr=slave, env=clients.env(
                                SENHAS["guard"]),
                            close_fds=True)
    os.close(slave)
    transcript = bytearray()
    enviados = []
    ultimo_output = [time.time()]

    def pump(ate, padrao=None, quieto=None):
        """Le ate ao padrao, ate `ate`, ou ate haver `quieto`
        segundos sem output novo (prontidao do shell sem
        depender do texto exacto do prompt)."""
        while time.time() < ate:
            if padrao and re.search(padrao, bytes(transcript)):
                return True
            if quieto and transcript and \
                    time.time() - ultimo_output[0] >= quieto:
                return True
            if proc.poll() is not None:
                # drenar o resto
                try:
                    while True:
                        chunk = os.read(master, 4096)
                        if not chunk:
                            break
                        transcript.extend(chunk)
                except OSError:
                    pass
                return bool(padrao and re.search(
                    padrao, bytes(transcript)))
            r, _w, _x = select.select([master], [], [], 0.1)
            if master in r:
                try:
                    chunk = os.read(master, 4096)
                except OSError:
                    chunk = b""
                if chunk:
                    transcript.extend(chunk)
                    ultimo_output[0] = time.time()
                    # senha pedida no tty (se askpass nao bastar)
                    if (b"password:" in bytes(transcript).lower()
                            and "senha" not in enviados):
                        enviados.append("senha")
                        os.write(master, SENHAS["guard"]
                                 .encode() + b"\n")
        return bool(padrao and re.search(padrao,
                                         bytes(transcript)))

    try:
        # Nao escrever comandos a tempo fixo: com o Unicorn lento
        # o whoami caia no prompt de senha/antes do shell e
        # perdia-se (rc=255/whoami intermitente). Esperar output
        # + silencio, com prazo por etapa = timeout do cliente.
        # prontidao pelo estado do servidor (canal aberto), nao
        # por silencio no tty: durante o KEX emulado ha silencio
        # longo antes de o shell existir
        pronto = False
        limite = time.time() + max(timeout * 2, 20)
        while time.time() < limite and proc.poll() is None:
            pump(time.time() + 0.25)
            if clients.asm is None:
                pronto = bool(transcript)
                break
            snap = clients.asm.request(("snapshot",), timeout=2)
            if isinstance(snap, dict) and snap["chan_open"]:
                pronto = True
                break
        if pronto:
            pump(time.time() + 5, quieto=0.5)
        if not pronto or proc.poll() is not None:
            report("pty: shell nao ficou pronto (rc=%r, %r)"
                   % (proc.poll(),
                      bytes(transcript)[-600:]))
        os.write(master, b"whoami\n")
        ok_who = pump(time.time() + timeout,
                      rb"(?m)^guard\r?$")
        os.write(master, b"echo marcador-pty-42\n")
        ok_echo = pump(time.time() + timeout,
                       rb"(?m)^marcador-pty-42\r?$")
        os.write(master, b"pwd\n")
        pump(time.time() + timeout, quieto=0.75)
        os.write(master, b"exit\n")
        pump(time.time() + timeout)
        try:
            rc = proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            proc.kill()
            rc = proc.wait()
        txt = bytes(transcript).decode("utf-8", "replace")
        snap = ""
        if clients.asm is not None:
            snap = Asm.snapshot_str(clients.asm.request(
                ("snapshot",), timeout=3))
        check(ok_who, "pty: whoami -> guard (%s)" % snap)
        check(ok_echo, "pty: echo marcador-pty-42")
        check("guard" in txt and rc == 0,
              "pty: exit limpo (rc=%d)" % rc)
        if not (ok_who and ok_echo and rc == 0):
            report("pty transcript: %r" % txt[-1200:])
            if clients.asm is not None:
                diag_mac(clients.asm, bytes(
                    clients.asm.bridge.sent[marca_sent:]))
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
        os.close(master)
        if clients.asm is not None and \
                not wait_client_free(clients.asm, timeout=20):
            clients.asm.client_not_free += 1
            check(False, "pty: cliente nao libertado")


def wait_client_free(asm, timeout=20.0):
    """Espera o cliente unico ser libertado: ssh_client_handle
    < 0 (bit 2 do ssh_status) E nenhuma ligacao activa na ponte.
    Le por snapshot (executado na thread do emulador entre
    fatias/hooks) em vez de chamar ssh_status(), que so podia
    correr entre polls completos -- precisamente o que nao
    acontece enquanto o servidor ainda esta a fechar o cliente
    anterior, e os pedidos acumulavam na fila. Devolve True/
    False; quem chama decide a falha, sem cascata silenciosa."""
    fim = time.time() + timeout
    ultimo = None
    while True:
        if asm.poll_error:
            report("wait_client_free: poll morreu: %s"
                   % asm.poll_error)
            return False
        restante = fim - time.time()
        if restante <= 0:
            break
        ultimo = asm.request(("snapshot",),
                             timeout=min(3.0, restante))
        if isinstance(ultimo, dict):
            handle = ultimo["client_handle"]
            if (handle is None or handle < 0) \
                    and not ultimo["conns"]:
                return True
        time.sleep(0.05)
    report("wait_client_free: nao libertou em %.0fs (%s)"
           % (timeout, Asm.snapshot_str(ultimo)))
    return False


# --- AES-GCM em Python puro (so p/ debug; sem dependencias) ---
def _aes_sbox():
    def mul(a, b):
        r = 0
        while b:
            if b & 1:
                r ^= a
            a = ((a << 1) ^ 0x1B) & 0xFF if a & 0x80 else a << 1
            b >>= 1
        return r

    sbox = []
    for i in range(256):
        inv = 0
        if i:
            inv = next(j for j in range(1, 256)
                       if mul(i, j) == 1)
        x = y = inv
        for _ in range(4):
            x = ((x << 1) | (x >> 7)) & 0xFF
            y ^= x
        sbox.append(y ^ 0x63)
    return sbox


_SBOX = _aes_sbox()
_RCON = [1, 2, 4, 8, 16, 32, 64, 128, 27, 54, 108, 216, 171, 77]


def _aes_expand(key):
    nk = len(key) // 4
    nr = nk + 6
    w = [list(key[i:i + 4]) for i in range(0, len(key), 4)]
    for i in range(nk, 4 * (nr + 1)):
        t = list(w[i - 1])
        if i % nk == 0:
            t = [_SBOX[t[1]] ^ _RCON[i // nk - 1], _SBOX[t[2]],
                 _SBOX[t[3]], _SBOX[t[0]]]
        elif nk > 6 and i % nk == 4:
            t = [_SBOX[b] for b in t]
        w.append([a ^ b for a, b in zip(w[i - nk], t)])
    return w, nr


def _xtime(a):
    return ((a << 1) ^ (0x1B if a & 0x80 else 0)) & 0xFF


def _aes_encrypt_block(key, block):
    w, nr = _aes_expand(key)
    s = [[block[r + 4 * c] for c in range(4)] for r in range(4)]

    def add_rk(rnd):
        for c in range(4):
            for r in range(4):
                s[r][c] ^= w[rnd * 4 + c][r]

    add_rk(0)
    for rnd in range(1, nr + 1):
        for r in range(4):
            for c in range(4):
                s[r][c] = _SBOX[s[r][c]]
        for r in range(4):
            s[r] = s[r][r:] + s[r][:r]
        if rnd < nr:
            for c in range(4):
                a = [s[r][c] for r in range(4)]
                s[0][c] = _xtime(a[0]) ^ _xtime(a[1]) ^ a[1] \
                    ^ a[2] ^ a[3]
                s[1][c] = a[0] ^ _xtime(a[1]) ^ _xtime(a[2]) \
                    ^ a[2] ^ a[3]
                s[2][c] = a[0] ^ a[1] ^ _xtime(a[2]) \
                    ^ _xtime(a[3]) ^ a[3]
                s[3][c] = _xtime(a[0]) ^ a[0] ^ a[1] ^ a[2] \
                    ^ _xtime(a[3])
        add_rk(rnd)
    return bytes(s[r][c] for c in range(4) for r in range(4))


def _ghash(h, aad, cipher):
    def mul(x, y):
        z = v = 0
        v = y
        for i in range(128):
            if (x >> (127 - i)) & 1:
                z ^= v
            if v & 1:
                v = (v >> 1) ^ 0xE1000000000000000000000000000000
            else:
                v >>= 1
        return z

    hint = int.from_bytes(h, "big")
    y = 0
    for data in (aad, cipher):
        for i in range(0, len(data), 16):
            bloco = data[i:i + 16].ljust(16, b"\0")
            y = mul(y ^ int.from_bytes(bloco, "big"), hint)
    lens = struct.pack(">QQ", len(aad) * 8, len(cipher) * 8)
    return mul(y ^ int.from_bytes(lens, "big"), hint)


def aes_gcm_decrypt(key, iv, aad, cipher, tag):
    """Devolve claro ou None se a tag nao bater."""
    if len(iv) != 12:
        return None
    h = _aes_encrypt_block(key, bytes(16))
    j0 = iv + b"\0\0\0\x01"
    s = _ghash(h, aad, cipher)
    esperado = bytes(a ^ b for a, b in zip(
        s.to_bytes(16, "big"), _aes_encrypt_block(key, j0)))
    if esperado != tag:
        return None
    claro = bytearray()
    ctr = int.from_bytes(j0, "big")
    for i in range(0, len(cipher), 16):
        ctr = (ctr & ~0xFFFFFFFF) | ((ctr + 1) & 0xFFFFFFFF)
        ks = _aes_encrypt_block(key, ctr.to_bytes(16, "big"))
        bloco = cipher[i:i + 16]
        claro += bytes(a ^ b for a, b in zip(bloco, ks))
    return bytes(claro)


def ssh_derive_recalc(shared, h, session, letra, n):
    """RFC 4253 7.2: SHA256(mpintK||H||letra||session_id),
    expandido com SHA256(mpintK||H||bloco anterior)."""
    k = shared.lstrip(b"\0")
    if k and k[0] & 0x80:
        k = b"\0" + k
    mpint = struct.pack(">I", len(k)) + k
    bloco = hashlib.sha256(mpint + h + letra + session).digest()
    out = bloco
    while len(out) < n:
        bloco = hashlib.sha256(mpint + h + bloco).digest()
        out += bloco
    return out[:n]


def _iv_delta(iv, delta):
    return (int.from_bytes(iv, "big") + delta).to_bytes(
        len(iv), "big")


def debug_crypto(asm, clients, port, strict, args):
    """Dump apos NEWKEYS + recalc RFC4253 + tentativas AES-GCM
    sobre o primeiro pacote cifrado do servidor."""
    # sanidade do AES-GCM python (vetor NIST, chave/iv zeros)
    claro = aes_gcm_decrypt(
        bytes(16), bytes(12), b"", b"",
        bytes.fromhex("58e2fccefa7e3061367f1d57a4e7455a"))
    report("debug: AES-GCM python vetor NIST %s"
           % ("ok" if claro == b"" else "FALHOU"))
    marca = len(asm.bridge.sent)
    p = clients.exec_cmd(port, "guard", SENHAS["guard"],
                         "whoami", strict=strict, verbose="vvv")
    print("debug: cliente rc=%d\n%s"
          % (p.returncode,
             p.stderr.decode("utf-8", "replace")[-6000:]))
    dados = bytes(asm.bridge.sent[marca:])
    dump = {}
    for nome, n in (("ssh_shared", 32), ("ssh_exchange_h", 32),
                    ("ssh_session_id", 32),
                    ("ssh_send_key", 32), ("ssh_recv_key", 32),
                    ("ssh_send_iv", 12), ("ssh_recv_iv", 12),
                    ("ssh_pend_send_key", 32),
                    ("ssh_pend_recv_key", 32),
                    ("ssh_pend_send_iv", 12),
                    ("ssh_pend_recv_iv", 12)):
        dump[nome] = asm.request(("read_mem", nome, n),
                                 timeout=3)
        print("debug: %s = %s" % (nome, dump[nome].hex()
                                  if dump[nome] else None))
    for nome in ("ssh_send_keylen", "ssh_recv_keylen",
                 "ssh_enc_on", "ssh_dec_on", "ssh_seq_out",
                 "ssh_seq_in", "ssh_last_error"):
        print("debug: %s = %r" % (nome, asm.request(
            ("read_word", nome), timeout=3)))
    # localizar pacotes: banner, planos ate NEWKEYS, 1o cifrado
    fim_banner = dados.find(b"\n") + 1
    print("debug: banner %r, %d bytes enviados nesta ligacao"
          % (dados[:fim_banner], len(dados)))
    pos = fim_banner
    cifrado = None
    while pos + 4 <= len(dados):
        plen = struct.unpack(">I", dados[pos:pos + 4])[0]
        if plen > 40000:
            print("debug: packet_length absurdo %d em %d"
                  % (plen, pos))
            break
        tipo = dados[pos + 5] if pos + 5 < len(dados) else -1
        print("debug: pacote em %d len=%d tipo~%d total=%d"
              % (pos, plen, tipo, 4 + plen))
        if tipo == 21:      # NEWKEYS: seguinte e cifrado
            ini = pos + 4 + plen
            if ini + 4 <= len(dados):
                clen = struct.unpack(
                    ">I", dados[ini:ini + 4])[0]
                cifrado = dados[ini:ini + 4 + clen + 16]
            break
        pos += 4 + plen
    if not cifrado:
        print("debug: nenhum pacote cifrado capturado; "
              "bytes=%s" % dados.hex())
        return
    print("debug: 1o cifrado (%d B) = %s"
          % (len(cifrado), cifrado.hex()))
    shared, h, session = (dump["ssh_shared"],
                          dump["ssh_exchange_h"],
                          dump["ssh_session_id"])
    keylen = asm.request(("read_word", "ssh_send_keylen"),
                         timeout=3) or 32
    recalc = {letra: ssh_derive_recalc(
        shared, h, session, letra.encode(),
        12 if letra in "AB" else keylen) for letra in "ABCD"}
    for letra, nome in (("A", "ssh_recv_iv"),
                        ("B", "ssh_send_iv"),
                        ("C", "ssh_recv_key"),
                        ("D", "ssh_send_key")):
        despejado = dump[nome][:len(recalc[letra])]
        print("debug: %s recalc=%s despejado=%s igual=%s "
              "(iv-1 igual=%s)"
              % (letra, recalc[letra].hex(), despejado.hex(),
                 recalc[letra] == despejado,
                 letra in "AB" and recalc[letra]
                 == _iv_delta(despejado, -1)))
    aad, corpo, tag = cifrado[:4], cifrado[4:-16], cifrado[-16:]
    tentativas = [
        ("despejado send_key/send_iv",
         dump["ssh_send_key"][:keylen], dump["ssh_send_iv"]),
        ("despejado send_key/send_iv-1",
         dump["ssh_send_key"][:keylen],
         _iv_delta(dump["ssh_send_iv"], -1)),
        ("despejado send_key/send_iv-2",
         dump["ssh_send_key"][:keylen],
         _iv_delta(dump["ssh_send_iv"], -2)),
        ("recalc D/B", recalc["D"], recalc["B"]),
        ("recalc D/B+1", recalc["D"], _iv_delta(recalc["B"], 1)),
        ("recalc C/A (troca sentido)", recalc["C"], recalc["A"]),
        ("despejado recv_key/recv_iv-1",
         dump["ssh_recv_key"][:keylen],
         _iv_delta(dump["ssh_recv_iv"], -1)),
        ("pend send_key/send_iv",
         dump["ssh_pend_send_key"][:keylen],
         dump["ssh_pend_send_iv"]),
    ]
    for rotulo, chave, iv in tentativas:
        for aad_nome, aad_val in (("AAD=len", aad),
                                  ("AAD=vazio", b"")):
            claro = aes_gcm_decrypt(chave, iv, aad_val,
                                    corpo, tag)
            print("debug: tentativa %-32s %s -> %s"
                  % (rotulo, aad_nome,
                     claro.hex() if claro is not None
                     else "tag nao bate"))


def run_tests(asm, clients, port, args):
    # banner + host key
    banner = read_banner(port, timeout=args.timeout)
    check(banner == b"SSH-2.0-PiOS-ASM_0.13",
          "banner cru %r" % banner)
    # ligacao do banner cru fechada em read_banner; esperar o
    # poll libertar o cliente antes do keyscan
    livre = wait_client_free(asm, timeout=20)
    check(livre and not asm.poll_error,
          "cliente do banner cru libertado (%s)"
          % Asm.snapshot_str(asm.request(("snapshot",),
                                         timeout=3)))
    ks = subprocess.run(
        # -T largo: o KEX do keyscan corre em Unicorn
        ["ssh-keyscan", "-T", str(int(max(args.timeout, 15))),
         "-t", "ed25519", "-p", str(port), "127.0.0.1"],
        capture_output=True, timeout=max(args.timeout, 15) + 10)
    if not wait_client_free(asm, timeout=20):
        asm.client_not_free += 1
        check(False, "cliente do keyscan nao libertado")
    linha = [ln for ln in ks.stdout.decode().splitlines()
             if "ssh-ed25519" in ln]
    if check(bool(linha), "ssh-keyscan obtem host key "
                          "ssh-ed25519"):
        with open(clients.known_hosts, "w") as f:
            f.write(linha[0] + "\n")
        report("known_hosts temporario: %s..."
               % linha[0][:72])
        strict = "yes"
    else:
        report("keyscan falhou (%s); primeira ligacao com "
               "accept-new" % detail(ks))
        strict = "accept-new"

    if args.debug_crypto:
        debug_crypto(asm, clients, port, strict, args)
        return port

    # guard exec (com verbose p/ provar algoritmos negociados)
    p = clients.exec_cmd(port, "guard", SENHAS["guard"],
                         "whoami", strict=strict, verbose="vvv")
    check(p.returncode == 0
          and p.stdout.decode("utf-8", "replace").strip()
          == "guard",
          "guard exec whoami (rc=%d, stdout=%r, %s)"
          % (p.returncode, p.stdout[:200],
             detail(p) if p.returncode else "ok"))
    err = p.stderr.decode("utf-8", "replace")
    for alg in ("curve25519-sha256", "ssh-ed25519",
                "aes256-gcm@openssh.com", "PiOS-ASM_0.13"):
        check(alg in err, "negociacao contem %s" % alg)
    if strict == "accept-new" and os.path.exists(
            clients.known_hosts):
        strict = "yes"      # dai em diante, chave conhecida
    if args.smoke:
        return port

    p = clients.exec_cmd(port, "guard", SENHAS["guard"], "pwd")
    pwd = p.stdout.decode("utf-8", "replace").strip()
    ok = p.returncode == 0 and "guard" in pwd
    check(ok, msg(ok, "guard exec pwd -> %r (rc=%d)"
                  % (pwd, p.returncode), p))

    p = clients.exec_cmd(port, "guard", SENHAS["guard"],
                         "echo ola-ssh-42")
    ok = (p.returncode == 0
          and p.stdout.decode("utf-8", "replace").strip()
          == "ola-ssh-42")
    check(ok, msg(ok, "guard exec echo (rc=%d)" % p.returncode,
                  p))

    p = clients.exec_cmd(port, "guard", SENHAS["guard"], "ls")
    ls = p.stdout.decode("utf-8", "replace")
    ok = (p.returncode == 0
          and ("Documentos" in ls or "ola.txt" in ls))
    check(ok, msg(ok, "guard exec ls contem Documentos/ola.txt "
                      "(rc=%d, %s)"
                  % (p.returncode, ls.strip()[:200]), p))
    p = clients.exec_cmd(port, "guard", SENHAS["guard"],
                         "ls Documentos")
    ok = (p.returncode == 0
          and "ola.txt" in p.stdout.decode("utf-8", "replace"))
    check(ok, msg(ok, "guard exec ls Documentos contem ola.txt "
                      "(rc=%d)" % p.returncode, p))

    cat_ok = False
    for caminho in ("ola.txt", "Documentos/ola.txt"):
        p = clients.exec_cmd(port, "guard", SENHAS["guard"],
                             "cat " + caminho)
        if p.returncode == 0 and p.stdout == OLA:
            cat_ok = True
            report("cat %s byte a byte ok" % caminho)
            break
        report("cat %s nao bateu (rc=%d, %s)"
               % (caminho, p.returncode,
                  diff_report(p.stdout, OLA)))
    check(cat_ok, msg(cat_ok, "guard exec cat ola.txt/"
                              "Documentos/ola.txt conteudo exato",
                      p))

    # admin entra (aes128-gcm), comum e senha errada recusados
    p = clients.exec_cmd(port, "admin", SENHAS["admin"],
                         "whoami", cipher="aes128-gcm@openssh.com")
    ok = (p.returncode == 0
          and p.stdout.decode("utf-8", "replace").strip()
          == "admin")
    check(ok, msg(ok, "admin exec whoami com aes128-gcm (rc=%d)"
                  % p.returncode, p))

    p = clients.exec_cmd(port, "comum", SENHAS["comum"], "whoami")
    ok = (p.returncode != 0
          and p.stdout.decode("utf-8", "replace").strip()
          != "comum")
    check(ok, msg(ok, "comum com senha certa recusado (rc=%d)"
                  % p.returncode, p))
    p = clients.exec_cmd(port, "guard", SENHA_ERRADA, "whoami")
    ok = (p.returncode != 0
          and p.stdout.decode("utf-8", "replace").strip()
          != "guard")
    check(ok, msg(ok, "guard com senha errada recusado (rc=%d)"
                  % p.returncode, p))

    test_pty(clients, port, args.timeout)

    # SFTP: payload pequeno primeiro (diagnostico de
    # corrupcao dependente do tamanho), depois o grande
    pequeno = payload(1000, b"sftp-pequeno-v011")
    loc_p = os.path.join(clients.tmp, "sftp-pequeno.bin")
    volta_p = os.path.join(clients.tmp, "sftp-pequeno-volta.bin")
    with open(loc_p, "wb") as f:
        f.write(pequeno)
    p = clients.sftp(port, "guard", SENHAS["guard"],
                     ["put %s pios-pequeno.bin" % loc_p,
                      "get pios-pequeno.bin %s" % volta_p,
                      "rm pios-pequeno.bin"])
    existe_p, got_p = read_back(volta_p)
    erros = sftp_errors(p)
    ok = (p.returncode == 0 and existe_p and got_p == pequeno
          and not erros)
    check(ok, msg(ok, "sftp put/get payload pequeno 1000 B "
                      "byte a byte (rc=%d, existe=%s, %d B, "
                      "sha256 %s vs %s; %s; erros=%r)"
                  % (p.returncode, existe_p, len(got_p),
                     sha(got_p), sha(pequeno),
                     diff_report(got_p, pequeno), erros), p))

    # SFTP: put/get byte a byte, ls, mkdir/rename/rm
    dados = payload(70001, b"sftp-pios-v011")
    local = os.path.join(clients.tmp, "sftp-local.bin")
    volta = os.path.join(clients.tmp, "sftp-volta.bin")
    with open(local, "wb") as f:
        f.write(dados)
    p = clients.sftp(port, "guard", SENHAS["guard"],
                     ["put %s pios-sftp.bin" % local, "ls -l"])
    erros = sftp_errors(p)
    linha = [ln for ln in p.stdout.decode("utf-8", "replace")
             .splitlines() if "pios-sftp.bin" in ln]
    ok = (p.returncode == 0 and bool(linha) and not erros
          and str(len(dados)) in " ".join(linha))
    check(ok, msg(ok, "sftp put 70001 + ls -l (rc=%d, linha=%r, "
                      "erros=%r)"
                  % (p.returncode, linha, erros), p))
    p = clients.sftp(port, "guard", SENHAS["guard"],
                     ["get pios-sftp.bin %s" % volta])
    existe, got = read_back(volta)
    erros = sftp_errors(p)
    ok = (p.returncode == 0 and existe and got == dados
          and not erros)
    check(ok, msg(ok, "sftp get byte a byte (rc=%d, existe=%s, "
                      "%d B, sha256 %s vs %s; %s; erros=%r)"
                  % (p.returncode, existe, len(got), sha(got),
                     sha(dados), diff_report(got, dados),
                     erros), p))
    p = clients.sftp(port, "guard", SENHAS["guard"],
                     ["mkdir pios-dir-ssh",
                      "rename pios-sftp.bin "
                      "pios-dir-ssh/movido.bin",
                      "ls pios-dir-ssh"])
    erros = sftp_errors(p)
    ok = (p.returncode == 0 and b"movido.bin" in p.stdout
          and not erros)
    check(ok, msg(ok, "sftp mkdir/rename/ls (rc=%d, erros=%r)"
                  % (p.returncode, erros), p))
    p = clients.sftp(port, "guard", SENHAS["guard"],
                     ["rm pios-dir-ssh/movido.bin",
                      "rmdir pios-dir-ssh", "ls"])
    # stdout inclui eco dos comandos e "Removing .../pios-
    # dir-ssh/...": so a listagem apos o ultimo "sftp> ls"
    # conta, e nela a pasta ja nao pode aparecer
    linhas = p.stdout.decode("utf-8", "replace").splitlines()
    ultimo_ls = max((i for i, ln in enumerate(linhas)
                     if ln.strip() == "sftp> ls"), default=-1)
    listagem = [ln for ln in linhas[ultimo_ls + 1:]
                if not ln.startswith("sftp>")
                and not ln.startswith("Connected")]
    erros = sftp_errors(p)
    ok = (p.returncode == 0 and not erros
          and not any("pios-dir-ssh" in ln for ln in listagem))
    check(ok, msg(ok, "sftp rm/rmdir (rc=%d, erros=%r)"
                  % (p.returncode, erros), p))

    # SCP moderno (sobre SFTP)
    dados2 = payload(40003, b"scp-pios-v011")
    local2 = os.path.join(clients.tmp, "scp-local.bin")
    volta2 = os.path.join(clients.tmp, "scp-volta.bin")
    with open(local2, "wb") as f:
        f.write(dados2)
    p = clients.scp(port, "guard", SENHAS["guard"], local2,
                    "guard@127.0.0.1:pios-scp.bin")
    ok = p.returncode == 0
    check(ok, msg(ok, "scp upload (SFTP) rc=%d" % p.returncode,
                  p))
    p = clients.scp(port, "guard", SENHAS["guard"],
                    "guard@127.0.0.1:pios-scp.bin", volta2)
    existe, got = read_back(volta2)
    ok = p.returncode == 0 and existe and got == dados2
    check(ok, msg(ok, "scp download (SFTP) byte a byte (rc=%d, "
                      "existe=%s, %d B, sha256 %s vs %s; %s)"
                  % (p.returncode, existe, len(got), sha(got),
                     sha(dados2), diff_report(got, dados2)), p))

    # SCP legado -O (exec scp -t/-f): reportar sempre
    volta3 = os.path.join(clients.tmp, "scp-legado-volta.bin")
    p_up = clients.scp(port, "guard", SENHAS["guard"], local2,
                       "guard@127.0.0.1:pios-scp-legado.bin",
                       legado=True)
    p_dn = clients.scp(port, "guard", SENHAS["guard"],
                       "guard@127.0.0.1:pios-scp-legado.bin",
                       volta3, legado=True)
    existe, got = read_back(volta3)
    legado_ok = (p_up.returncode == 0
                 and p_dn.returncode == 0 and existe
                 and got == dados2)
    if args.strict_legacy:
        check(legado_ok,
              "scp -O legado upload/download byte a byte "
              "(rc=%d/%d, existe=%s, %d B; %s) | up: %s | dn: %s"
              % (p_up.returncode, p_dn.returncode, existe,
                 len(got), diff_report(got, dados2),
                 detail(p_up) if p_up.returncode else "ok",
                 detail(p_dn) if p_dn.returncode else "ok"))
    elif legado_ok:
        check(True, "scp -O legado upload/download byte a byte")
    else:
        report("scp -O legado NAO passou (upload rc=%d, "
               "download rc=%d, existe=%s, %d B; %s): up=%s dn=%s"
               % (p_up.returncode, p_dn.returncode, existe,
                  len(got), diff_report(got, dados2),
                  detail(p_up), detail(p_dn)))

    # porta configuravel: mudar cfg_ssh_port com o servidor a
    # correr (desliga, espera o listener cair, muda, liga,
    # espera o listener novo) -- sem sleep fixo: o poll pode
    # estar a meio de cripto e 0,3 s nao provava nada
    porta2 = free_port()

    def espera_listener(alvo, timeout=20):
        fim = time.time() + timeout
        snap = None
        while time.time() < fim:
            snap = asm.request(("snapshot",), timeout=3)
            if isinstance(snap, dict) \
                    and snap["listen_port"] == alvo:
                return True, snap
            time.sleep(0.05)
        return False, snap

    pokes = [asm.request(("poke_word", "cfg_ssh_on", 0),
                         timeout=30)]
    caiu, snap = espera_listener(None)
    pokes.append(asm.request(("poke_word", "cfg_ssh_port",
                              porta2), timeout=30))
    pokes.append(asm.request(("poke_word", "cfg_ssh_on", 1),
                             timeout=30))
    subiu, snap = espera_listener(porta2)
    ok = all(pokes) and caiu and subiu
    check(ok, "porta configuravel: listener caiu e subiu na "
              "porta %d (pokes=%r caiu=%s subiu=%s, %s)"
          % (porta2, pokes, caiu, subiu,
             Asm.snapshot_str(snap)))
    banner2 = read_banner(porta2, timeout=args.timeout)
    check(banner2 == b"SSH-2.0-PiOS-ASM_0.13",
          "porta configuravel: banner na porta nova %d (%r)"
          % (porta2, banner2))
    if not wait_client_free(asm, timeout=20):
        asm.client_not_free += 1
        check(False, "porta configuravel: cliente do banner "
                     "nao libertado")
    # known_hosts e por [host]:porta; accept-new na porta nova
    p = clients.exec_cmd(porta2, "guard", SENHAS["guard"],
                         "whoami", strict="accept-new")
    ok = (p.returncode == 0
          and p.stdout.decode("utf-8", "replace").strip()
          == "guard")
    check(ok, msg(ok, "porta configuravel: guard entra na "
                      "porta %d (rc=%d)"
                  % (porta2, p.returncode), p))
    return porta2


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--port", type=int, default=0,
                    help="porta inicial (0 = livre em localhost)")
    ap.add_argument("--timeout", type=float, default=10.0,
                    help="timeout por cliente OpenSSH (s)")
    ap.add_argument("--strict-legacy", action="store_true",
                    help="scp -O legado obrigatorio")
    ap.add_argument("--verbose", action="store_true",
                    help="mostrar consola do emulado")
    ap.add_argument("--smoke", action="store_true",
                    help="so banner/keyscan/whoami (iteracao)")
    ap.add_argument("--debug-crypto", action="store_true",
                    help="dump de chaves apos NEWKEYS + recalc "
                         "RFC4253 + tentativas AES-GCM")
    args = ap.parse_args()

    for ferramenta in ("clang", "ld.lld", "ssh", "sftp", "scp",
                       "ssh-keyscan"):
        if not shutil.which(ferramenta):
            print("BLOQUEIO: falta %s no sistema" % ferramenta)
            return 2
    try:
        import unicorn  # noqa: F401
    except ImportError:
        print("BLOQUEIO: falta o modulo unicorn "
              "(pip install unicorn)")
        return 2

    port = args.port or free_port()
    with tempfile.TemporaryDirectory(
            prefix="pios-ssh-test-") as tmp:
        try:
            (code, syms, stub_names, generic, missing_data,
             defined) = build(tmp)
        except RuntimeError as exc:
            print("BLOQUEIO: compilacao/ligacao falhou: %s" % exc)
            return 2
        print("modulos reais: %s (%d bytes de codigo)"
              % (" + ".join(MODULES), len(code)))
        if generic:
            report("stubs genericos p/ simbolos em falta "
                   "(devolvem 0): %s" % ", ".join(generic))
        imagem = build_image()
        disk = make_disk(imagem)
        print("imagem mkfs.py: %d bytes PiOSFS v4, disco RAM "
              "%d bytes, porta inicial %d"
              % (len(imagem), len(disk), port))
        asm = Asm(code, syms, stub_names, disk,
                  verbose=args.verbose)
        base_ok = setup_asm(asm, port,
                            skip_ssh_calls=bool(missing_data))
        faltam = [n for n in CONTRACT if n not in defined]
        if faltam or missing_data:
            if faltam:
                print("BLOQUEIO: ssh.S ainda nao tem o contrato "
                      "v0.13; faltam simbolos: %s"
                      % ", ".join(faltam))
            if missing_data:
                print("BLOQUEIO: dados/buffers internos "
                      "referenciados mas nao definidos: %s"
                      % ", ".join(missing_data))
            print("contrato presente: %s"
                  % (", ".join(n for n in CONTRACT
                               if n in defined) or "(nenhum)"))
            print("harness pronto (imagem/FS/utilizadores %s); "
                  "nenhum teste OpenSSH corrido, nada dado "
                  "como passado."
                  % ("provados" if base_ok else "COM FALHAS"))
            return 2
        if not base_ok:
            print("RESULTADO: FAIL (base do harness)")
            return 1

        clients = Clients(tmp, args.timeout)
        clients.asm = asm
        poll = PollThread(asm)
        poll.start()
        try:
            run_tests(asm, clients, port, args)
        finally:
            snap = asm.request(("snapshot",), timeout=5)
            report("estado final: %s; ponte: accepted=%d "
                   "send_calls=%d partial_sends=%d "
                   "recv_calls=%d log=%s"
                   % (Asm.snapshot_str(snap),
                      asm.bridge.accepted,
                      asm.bridge.send_calls,
                      asm.bridge.partial_sends,
                      asm.bridge.recv_calls,
                      "; ".join(asm.bridge.log[-20:])))
            report("heap: allocs=%d frees=%d live=%d pico=%d "
                   "falhas=%d erros=%r; control_timeouts=%d "
                   "client_not_free=%d"
                   % (asm.heap_allocs, asm.heap_frees,
                      asm.heap_live_bytes, asm.heap_peak_bytes,
                      asm.heap_failures, asm.heap_errors[:8],
                      asm.control_timeouts,
                      asm.client_not_free))
            if asm.heap_errors:
                check(False, "heap: %d erros (double-free/"
                             "invalido/canario): %s"
                      % (len(asm.heap_errors),
                         "; ".join(asm.heap_errors[:8])))
            if asm.generic_calls:
                check(False, "stubs genericos chamados (sem "
                             "semantica provada): %s"
                      % ", ".join(asm.generic_calls))
            if asm.console:
                report("consola do emulado: %r"
                       % bytes(asm.console)[-400:])
            poll.stop()
            asm.bridge.close_all()
            if poll.error is not None:
                check(False, "thread ssh_poll morreu: %s"
                      % (asm.poll_error,))
    if FAILS:
        print("RESULTADO: FAIL (%d): %s"
              % (len(FAILS), "; ".join(FAILS)))
        return 1
    print("RESULTADO: PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
