#!/usr/bin/env python3
"""PiOSFS v4 -- referencia do formato (host).

O sistema continua 100% assembly: este modulo e a ferramenta de PC
(como tools/mkfs.py) e o modelo executavel do formato que o kernel
(fs4.S/users.S + integracao em fs.S) tem de implementar. Serve para
criar imagens, fsck e provar journaling/permissoes/
utilizadores com injecao de falhas (tools/test_piosfs_v4.py).

Formato v4 (blocos de 512 B, relativos ao inicio da particao 2):
  bloco 0        superbloco (backup identico no bloco 1)
  table_lba      tabela de entradas, 1 entrada de 512 B por bloco
                 (max_entries configuravel: omissao conforme o
                 tamanho, 1024..65536; v3 tinha 256)
  bitmap_lba     bitmap 1 bit/bloco (janela em RAM no kernel;
                 64 GB = 16 MB de bitmap, nao carregado inteiro)
  journal_lba    diario (journal) de transacoes de metadados
  data_start     dados, por extents (sem FAT, sem contiguidade)

Superbloco (little-endian):
  0  magic "PIOSFS04"        8  u32 versao=4
  12 u32 tamanho_bloco=512   16 u64 total_blocos
  24 u64 table_lba           32 u32 table_blocos (= max_entries)
  36 u32 max_entries         40 u64 bitmap_lba
  48 u32 bitmap_blocos       52 u32 entry_size=512
  56 u64 journal_lba         64 u32 journal_blocos
  68 u32 flags               72 u64 seq (ultima transacao confirmada)
  80 u32 n_entradas          84 u32 reservado
  88 u32 crc32 (sobre os 512 B com este campo a zero)
  92 u64 data_min (primeiro bloco que pode ser dado;
     0 = data_start, imagem nunca expandida; ver expansao)
  100..511 zero

Expansao p/ o resto do cartao (1o arranque, kernel fs.S
fs_expand_if_needed + expand_blocks abaixo): imagem pequena
gravada num cartao maior (16/32/64/128 GB) alarga a particao
2 no MBR e constroi tabela maior (entradas conforme o
tamanho, teto 65536), bitmap novo e diario zerado NA AREA
ACRESCENTADA, copiando tabela/bitmap antigos -- arquivos e
extents nao se movem, data_min guarda onde os dados antigos
comecam. Superbloco novo grava-se na reserva (bloco 1),
flush, e so depois no principal (bloco 0): corte a meio
monta o layout antigo (ou repoe o principal da reserva nova
se ele rasgar) e o arranque seguinte repete, idempotente.

Entrada (512 B, id = slot+1, raiz = id 0 sintetico):
  0   nome[256] UTF-8, ate 255 bytes + NUL (vazio = slot livre)
  256 u64 tamanho            264 u32 pai (0=raiz)
  268 u8 tipo (0 arquivo, 1 pasta)
  269 u8 flags (bit0 = sistema/protegido)
  270 u16 dono (uid)         272 u16 modo (dono rwx <<6 | outros rwx)
  274 u16 reservado          276 u32 n_extents
  280 extents[16]: {u32 inicio, u32 n_blocos} (128 B)
  408 u32 bloco_overflow (cadeia de blocos de extents, 0=nenhum;
      cada bloco: u32 seguinte, u32 n, 63 extents)
  412 u32 reservado          416 u64 seq_modificacao
  424 u32 crc32 do conteudo (deteta bloco de dados rasgado;
      nao repara -- sem copia nao ha reparacao possivel)
  428..511 reservado (zero)

Diario: transacao de metadados (max 64 blocos: o bloco de
  alvos guarda 64 LBAs u64; bitmap grande vai em varias
  transacoes, ver kernel fs.S):
  journal+0   cabecalho "PIOSJR04": u64 seq @8, u32 n_blocos @16,
              u32 estado @20 (1=preparada)
  journal+1   alvos: n x u64 LBA de destino
  journal+2.. copias dos blocos de metadados (payload)
  journal+2+n bloco de confirmacao "PIOSJC04": u64 seq @8,
              u32 crc32 @16 sobre cabecalho+alvos+payload
Protocolo de escrita (copy-on-write nos dados):
  1. escrever blocos de dados NOVOS; flush
  2. escrever payload+alvos+cabecalho do diario; flush
  3. escrever o bloco de confirmacao; flush   <- ponto atomico
  4. checkpoint: copiar payload para os LBA de destino; flush
  5. limpar confirmacao/cabecalho; flush
Recuperacao no mount: confirmacao valida e CRC certo -> reaplicar
payload (idempotente) e limpar; caso contrario descartar. Um corte
em qualquer ponto deixa o estado antigo ou o novo, nunca mistura.
Nota honesta: isto assume que um bloco de 512 B confirmado com CRC
errado deteta escrita rasgada e que o flush do SD (a ligar na
integracao, sd.S) ordena as escritas; sem flush do cartao, nenhum
journaling em software garante ordem no hardware.

Permissoes: modo dono/outros (ler=4 escrever=2 executar=1).
  - guard (uid 0, conta suprema): tudo; nao pode ser apagado.
  - administrador: os mesmos poderes do guard (ve todas as
    pastas, gere utilizadores, mexe no sistema).
  - comum: so a propria pasta Usuário/<login> (a dos outros nem
    aparece nas listas/busca); le o sistema sem escrever; os
    aplicativos dele vivem em Usuário/<login>/Aplicativos.
  - comum: dono conforme o modo; outros conforme "outros"; nunca
    escreve/apaga/renomeia arquivos do sistema nem gere utilizadores.
Apagar/renomear/criar exige escrita na pasta pai. Mudar modo/dono
exige ser dono, administrador (so sistema) ou guard.

Utilizadores: arquivo /Sistema/Configuracoes/usuarios.db (sistema,
modo dono ler/escrever, dono guard). Formato PIOSUS01, registos de
128 B: u16 uid, u8 papel (0 comum, 1 administrador, 2 guard),
u8 flags (bit0 = senha inicial por trocar), nome[32]
(login, UTF-8 <=31 B), nome_exibicao[40], sal[16], hash[32],
u32 iteracoes, reservado. Hash = SHA-256 iterado com sal:
h=SHA256(sal||senha); repetir: h=SHA256(h||sal). Nunca texto simples,
o guard nasce com senha inicial 1234 (hash+salt) e flags bit0:
aviso para trocar no 1o inicio de sessao.
Pastas: cada utilizador tem /Usuario/<login>/ (guard incluido)
com Documentos, Imagens, Musicas, Videos, Downloads, Aplicativos
e Configuracoes/preferencias.cfg.
(Acentos omitidos neste comentario ASCII; nos dados vao em UTF-8.)
"""
import hashlib
import os
import struct
import sys
import zlib

BLOCK = 512
MAGIC4 = b"PIOSFS04"
JR_MAGIC = b"PIOSJR04"
JC_MAGIC = b"PIOSJC04"
US_MAGIC = b"PIOSUS01"
ENTRY_SIZE = 512
MAX_NAME = 255
MAX_DEPTH = 32
MAX_TXN_META = 64   # alvos u64 num bloco de 512 B
FAT_END = 0xFFFFFFFF

ROLE_COMUM, ROLE_ADMIN, ROLE_GUARD = 0, 1, 2
UID_GUARD = 0
FLAG_SYSTEM = 1
R, W, X = 4, 2, 1
MODE_DIR = (7 << 6) | 5          # dono rwx, outros r-x
MODE_FILE = (6 << 6) | 4         # dono rw-, outros r--
MODE_EXEC = (7 << 6) | 5
MODE_PRIVATE = (6 << 6) | 0      # so dono
DEFAULT_ITERS = 20000

SUPER = struct.Struct("<8sIIQQIIQIIQIIQIII")
# magic,ver,bs,total,table_lba,table_blocks,max_entries,bitmap_lba,
# bitmap_blocks,entry_size,journal_lba,journal_blocks,flags,seq,
# n_entries,reservado,crc  -> offsets documentados acima


class Crash(Exception):
    """Corte de energia simulado."""


class PermError(Exception):
    pass


class Disk:
    """Disco por blocos: denso (bytearray) ou esparso (dict, p/ GB)."""

    def __init__(self, total_blocks, sparse=False):
        self.total = total_blocks
        self.sparse = sparse
        self.data = {} if sparse else bytearray(total_blocks * BLOCK)
        self.writes = 0            # contador p/ injecao de falhas
        self.crash_after = None    # Crash apos N escritas de bloco
        self.torn_at = None        # escrita N fica rasgada (metade)

    def read(self, lba):
        if self.sparse:
            return bytes(self.data.get(lba, bytes(BLOCK)))
        return bytes(self.data[lba * BLOCK:(lba + 1) * BLOCK])

    def write(self, lba, blk):
        assert len(blk) == BLOCK and 0 <= lba < self.total
        self.writes += 1
        if self.torn_at is not None and self.writes == self.torn_at:
            blk = blk[:256] + bytes(256)     # escrita rasgada
        if self.sparse:
            if any(blk):
                self.data[lba] = bytes(blk)
            else:
                self.data.pop(lba, None)
        else:
            self.data[lba * BLOCK:(lba + 1) * BLOCK] = blk
        if self.crash_after is not None and self.writes >= self.crash_after:
            raise Crash(f"corte apos {self.writes} escritas")

    def flush(self):
        pass                       # modelo: ordem = ordem das escritas

    def image(self):
        assert not self.sparse
        return bytes(self.data)

    @classmethod
    def from_image(cls, img):
        d = cls(len(img) // BLOCK)
        d.data[:] = img[:d.total * BLOCK]
        return d


def crc32(b):
    return zlib.crc32(b) & 0xFFFFFFFF


def validate_name(name):
    raw = name.encode("utf-8")
    if not (1 <= len(raw) <= MAX_NAME):
        raise ValueError(f"nome com {len(raw)} bytes (max {MAX_NAME})")
    if name in (".", "..") or "/" in name or "\0" in name:
        raise ValueError(f"nome invalido: {name!r}")
    if any(ord(c) < 0x20 or ord(c) == 0x7F for c in name):
        raise ValueError(f"nome com caracteres de controle: {name!r}")
    return raw


def default_max_entries(total_blocks):
    # ~1 entrada por 256 KB, entre 1024 e 65536 (v3: 256 fixas).
    return max(1024, min(65536, total_blocks // 512))


def layout(total_blocks, max_entries=None, journal_blocks=512):
    max_entries = max_entries or default_max_entries(total_blocks)
    table_lba = 2
    bitmap_lba = table_lba + max_entries
    bitmap_blocks = (total_blocks + 4095) // 4096
    journal_lba = bitmap_lba + bitmap_blocks
    data_start = journal_lba + journal_blocks
    if data_start >= total_blocks:
        raise ValueError("particao pequena demais para v4")
    return dict(total=total_blocks, table_lba=table_lba,
                table_blocks=max_entries, max_entries=max_entries,
                bitmap_lba=bitmap_lba, bitmap_blocks=bitmap_blocks,
                journal_lba=journal_lba, journal_blocks=journal_blocks,
                data_start=data_start, data_min=data_start)


def super_block(lay, seq=0, n_entries=0):
    blk = bytearray(BLOCK)
    SUPER.pack_into(blk, 0, MAGIC4, 4, BLOCK, lay["total"],
                    lay["table_lba"], lay["table_blocks"],
                    lay["max_entries"], lay["bitmap_lba"],
                    lay["bitmap_blocks"], ENTRY_SIZE,
                    lay["journal_lba"], lay["journal_blocks"], 0,
                    seq, n_entries, 0, 0)
    struct.pack_into("<Q", blk, 92, lay.get("data_min", 0))
    struct.pack_into("<I", blk, 88, crc32(bytes(blk)))
    return bytes(blk)


def parse_super(blk):
    (magic, ver, bs, total, table_lba, table_blocks, max_entries,
     bitmap_lba, bitmap_blocks, entry_size, journal_lba,
     journal_blocks, flags, seq, n_entries, _res, crc) = \
        SUPER.unpack_from(blk, 0)
    if magic != MAGIC4 or ver != 4 or bs != BLOCK or \
            entry_size != ENTRY_SIZE:
        raise ValueError("superbloco v4 invalido")
    chk = bytearray(blk)
    struct.pack_into("<I", chk, 88, 0)
    if crc32(bytes(chk)) != crc:
        raise ValueError("CRC do superbloco errado")
    data_start = journal_lba + journal_blocks
    data_min = struct.unpack_from("<Q", blk, 92)[0] or data_start
    if not (2 <= data_min <= data_start):
        raise ValueError("data_min invalido no superbloco")
    lay = dict(total=total, table_lba=table_lba,
               table_blocks=table_blocks, max_entries=max_entries,
               bitmap_lba=bitmap_lba, bitmap_blocks=bitmap_blocks,
               journal_lba=journal_lba, journal_blocks=journal_blocks,
               data_start=data_start, data_min=data_min)
    return lay, seq, n_entries


def pack_entry(e):
    blk = bytearray(BLOCK)
    raw = e["name"].encode("utf-8")
    blk[:len(raw)] = raw
    struct.pack_into("<QI BBHHH I", blk, 256, e["size"], e["parent"],
                     e["type"], e["flags"], e["owner"], e["mode"], 0,
                     len(e["extents"]))
    for i, (start, n) in enumerate(e["extents"][:16]):
        struct.pack_into("<II", blk, 280 + i * 8, start, n)
    struct.pack_into("<IIQI", blk, 408, e.get("overflow", 0), 0,
                     e.get("seq", 0), e.get("data_crc", 0))
    return bytes(blk)


def unpack_entry(blk, slot):
    name = blk[:256].split(b"\0")[0].decode("utf-8", "replace")
    if not name:
        return None
    size, parent = struct.unpack_from("<QI", blk, 256)
    typ, flags, owner, mode = struct.unpack_from("<BBHH", blk, 268)
    n_ext = struct.unpack_from("<I", blk, 276)[0]
    extents = [struct.unpack_from("<II", blk, 280 + i * 8)
               for i in range(min(n_ext, 16))]
    overflow, _r, seq, data_crc = struct.unpack_from("<IIQI", blk, 408)
    return dict(slot=slot, id=slot + 1, name=name, size=size,
                parent=parent, type=typ, flags=flags, owner=owner,
                mode=mode, extents=extents, n_extents=n_ext,
                overflow=overflow, seq=seq, data_crc=data_crc)


# ------------------------------------------------------------------
# Utilizadores (usuarios.db) -- mesmo formato que users.S le/escreve.
# ------------------------------------------------------------------
def hash_password(password, salt, iters=DEFAULT_ITERS):
    h = hashlib.sha256(salt + password.encode("utf-8")).digest()
    for _ in range(iters - 1):
        h = hashlib.sha256(h + salt).digest()
    return h


def pack_users(users):
    out = bytearray(BLOCK)
    out[:8] = US_MAGIC
    struct.pack_into("<II", out, 8, 1, len(users))
    for u in users:
        rec = bytearray(128)
        struct.pack_into("<HBB", rec, 0, u["uid"], u["role"],
                         u.get("flags", 0))
        rec[4:4 + len(u["name"].encode())] = u["name"].encode()
        disp = u.get("display", u["name"]).encode()
        rec[36:36 + len(disp)] = disp[:39]
        rec[76:92] = u["salt"]
        rec[92:124] = u["hash"]
        struct.pack_into("<I", rec, 124, u["iters"])
        out += rec
    return bytes(out)


def parse_users(data):
    if data[:8] != US_MAGIC:
        raise ValueError("usuarios.db invalido")
    _ver, count = struct.unpack_from("<II", data, 8)
    users = []
    for i in range(count):
        rec = data[BLOCK + i * 128:BLOCK + (i + 1) * 128]
        uid, role, flags = struct.unpack_from("<HBB", rec, 0)
        users.append(dict(
            uid=uid, role=role, flags=flags,
            name=rec[4:36].split(b"\0")[0].decode(),
            display=rec[36:76].split(b"\0")[0].decode(),
            salt=bytes(rec[76:92]), hash=bytes(rec[92:124]),
            iters=struct.unpack_from("<I", rec, 124)[0]))
    return users


def new_user(uid, name, role, password=None, salt=None,
             iters=DEFAULT_ITERS, display=None, must_change=False):
    if role == ROLE_GUARD and uid != UID_GUARD:
        raise ValueError("guard e sempre uid 0")
    if len(name.encode()) > 31:
        raise ValueError("login com mais de 31 bytes")
    salt = salt if salt is not None else os.urandom(16)
    flags = 1 if (must_change or not password) else 0
    return dict(uid=uid, name=name, role=role, flags=flags,
                display=display or name, salt=salt,
                hash=hash_password(password or "", salt, iters),
                iters=iters)


def home_of(user):
    return f"Usuário/{user['name']}"


def prefs_of(user):
    if user["uid"] == UID_GUARD:
        return "Sistema/Configurações/settings.cfg"
    return f"{home_of(user)}/Configurações/preferencias.cfg"


# ------------------------------------------------------------------
# Sistema de arquivos v4 transacional (modelo executavel).
# ------------------------------------------------------------------
class PiOSFS4:
    def __init__(self, disk):
        self.disk = disk
        self.session = None        # dict uid/role/name ou None
        self._cache = None         # slot -> entrada (RAM, como kernel)
        self._bmp = None
        self.mount()

    # ---------- mount + recuperacao do diario ----------
    def mount(self):
        try:
            self.lay, self.seq, self.n_entries = \
                parse_super(self.disk.read(0))
        except ValueError:
            self.lay, self.seq, self.n_entries = \
                parse_super(self.disk.read(1))   # backup
            self.disk.write(0, self.disk.read(1))
        self.recover()
        self.lay, self.seq, self.n_entries = \
            parse_super(self.disk.read(0))
        self._cache = {}
        for slot in range(self.lay["max_entries"]):
            e = unpack_entry(
                self.disk.read(self.lay["table_lba"] + slot), slot)
            if e:
                self._cache[slot] = e
        self._bmp = None

    def recover(self):
        j = self.lay["journal_lba"]
        hdr = self.disk.read(j)
        if hdr[:8] != JR_MAGIC:
            return False
        seq, n, state = struct.unpack_from("<QII", hdr, 8)
        if state != 1 or not (1 <= n <= MAX_TXN_META):
            return False
        targets_blk = self.disk.read(j + 1)
        payload = [self.disk.read(j + 2 + i) for i in range(n)]
        commit = self.disk.read(j + 2 + n)
        if commit[:8] != JC_MAGIC:
            return False
        cseq, ccrc = struct.unpack_from("<QI", commit, 8)
        if cseq != seq or ccrc != crc32(hdr + targets_blk +
                                        b"".join(payload)):
            return False           # rasgada/incompleta: descarta
        targets = struct.unpack_from(f"<{n}Q", targets_blk, 0)
        for lba, blk in zip(targets, payload):
            self.disk.write(lba, blk)
        self.disk.flush()
        self.disk.write(j + 2 + n, bytes(BLOCK))
        self.disk.write(j, bytes(BLOCK))
        self.disk.flush()
        return True

    def _txn(self, meta):
        """meta: dict lba->bloco de metadados. Atomico via diario."""
        items = sorted(meta.items())
        if len(items) > MAX_TXN_META:
            raise ValueError("transacao de metadados grande demais")
        self.seq += 1
        j = self.lay["journal_lba"]
        n = len(items)
        hdr = bytearray(BLOCK)
        hdr[:8] = JR_MAGIC
        struct.pack_into("<QII", hdr, 8, self.seq, n, 1)
        targets = bytearray(BLOCK)
        struct.pack_into(f"<{n}Q", targets, 0,
                         *[lba for lba, _ in items])
        payload = [blk for _lba, blk in items]
        for i, blk in enumerate(payload):
            self.disk.write(j + 2 + i, blk)
        self.disk.write(j + 1, bytes(targets))
        self.disk.write(j, bytes(hdr))
        self.disk.flush()
        commit = bytearray(BLOCK)
        commit[:8] = JC_MAGIC
        struct.pack_into("<QI", commit, 8, self.seq,
                         crc32(bytes(hdr) + bytes(targets) +
                               b"".join(payload)))
        self.disk.write(j + 2 + n, bytes(commit))   # ponto atomico
        self.disk.flush()
        for lba, blk in items:                       # checkpoint
            self.disk.write(lba, blk)
        self.disk.flush()
        self.disk.write(j + 2 + n, bytes(BLOCK))
        self.disk.write(j, bytes(BLOCK))
        self.disk.flush()
        pend = getattr(self, "_pending", None)
        if pend:
            updates, bmp = pend
            for e in updates:
                if e["name"]:
                    self._cache[e["slot"]] = dict(e)
                else:
                    self._cache.pop(e["slot"], None)
            if bmp is not None:
                self._bmp = bytearray(bmp)
            self._pending = None

    # ---------- leitura de entradas / bitmap ----------
    def entry(self, eid):
        if eid == 0:
            return dict(id=0, slot=-1, name="/", size=0, parent=-1,
                        type=1, flags=FLAG_SYSTEM, owner=UID_GUARD,
                        mode=MODE_DIR, extents=[], n_extents=0,
                        overflow=0)
        return self._cache.get(eid - 1)

    def entries(self):
        return [self._cache[s] for s in sorted(self._cache)]

    def children(self, parent_id):
        return [e for e in self.entries() if e["parent"] == parent_id]

    def visible(self, e, session=None):
        """Pasta alheia nem aparece: comum so ve Sistema, a
        contentora Usuário e a propria pasta (e dentro dela);
        admin/guard ve tudo. usuarios.db escondido do comum."""
        s = session if session is not None else self.session
        if s is None:
            return False
        if s["role"] >= ROLE_ADMIN:
            return True
        path = self.path_of(e["id"]) if e["id"] else ""
        if path == self.USERS_PATH:
            return False
        parts = path.split("/") if path else []
        if not parts:
            return True
        if parts[0] == "Sistema":
            return True
        if parts[0] == "Usuário":
            return len(parts) == 1 or parts[1] == s["name"]
        return False

    def list_dir(self, path, session=None):
        e = self.resolve(path)
        if not e or e["type"] != 1:
            raise FileNotFoundError(path)
        if not self.visible(e, session):
            raise FileNotFoundError(path)
        return [c for c in self.children(e["id"])
                if self.visible(c, session)]

    def path_of(self, eid):
        parts, cur, guard = [], self.entry(eid), 0
        while cur and cur["id"] != 0 and guard <= MAX_DEPTH:
            parts.append(cur["name"])
            cur = self.entry(cur["parent"])
            guard += 1
        return "/".join(reversed(parts))

    def resolve(self, path):
        parts = [p for p in path.split("/") if p not in ("", ".")]
        cur = 0
        for p in parts:
            if p == "..":
                cur = self.entry(cur)["parent"] if cur else 0
                continue
            nxt = [e for e in self.children(cur) if e["name"] == p]
            if not nxt:
                return None
            cur = nxt[0]["id"]
        return self.entry(cur)

    def _bitmap(self):
        if self._bmp is None:
            bmp = bytearray()
            for i in range(self.lay["bitmap_blocks"]):
                bmp += self.disk.read(self.lay["bitmap_lba"] + i)
            self._bmp = bmp
        return bytearray(self._bmp)   # copia de trabalho da txn

    def _alloc(self, n_blocks, bmp):
        """Reserva n blocos (extents) no bitmap em memoria."""
        extents, run_start, run = [], None, 0
        need = n_blocks
        # de data_min: apos expansao ha dados livres do layout
        # antigo antes dos metadados novos (bitmap marca-os)
        b = self.lay.get("data_min", self.lay["data_start"])
        while need > 0 and b < self.lay["total"]:
            used = (bmp[b // 8] >> (b % 8)) & 1
            if not used:
                if run_start is None:
                    run_start, run = b, 0
                run += 1
                if run == need or b == self.lay["total"] - 1:
                    take = min(run, need)
                    extents.append((run_start, take))
                    need -= take
                    run_start = None
            else:
                if run_start is not None and run:
                    take = min(run, need)
                    extents.append((run_start, take))
                    need -= take
                    run_start = None
            b += 1
        if need > 0:
            raise ValueError("sem espaco")
        for start, n in extents:
            for bb in range(start, start + n):
                bmp[bb // 8] |= 1 << (bb % 8)
        return extents

    @staticmethod
    def _free(bmp, extents):
        for start, n in extents:
            for bb in range(start, start + n):
                bmp[bb // 8] &= ~(1 << (bb % 8))

    def _all_extents(self, e):
        ext = list(e["extents"])
        ov = e["overflow"]
        while ov:
            blk = self.disk.read(ov)
            nxt, n = struct.unpack_from("<II", blk, 0)
            ext += [struct.unpack_from("<II", blk, 8 + i * 8)
                    for i in range(n)]
            ov = nxt
        return ext[:e["n_extents"]] if e["n_extents"] else ext

    def read_file(self, path, session=None):
        e = self.resolve(path)
        if not e or e["type"] != 0:
            raise FileNotFoundError(path)
        self.check(e, R, session)
        data = b""
        for start, n in self._all_extents(e):
            for b in range(start, start + n):
                data += self.disk.read(b)
        return data[:e["size"]]

    # ---------- permissoes ----------
    def check(self, e, op, session=None, parent=None):
        s = session if session is not None else self.session
        if s is None:
            raise PermError("sem sessao iniciada")
        if s["role"] >= ROLE_ADMIN:
            return True
        if e["flags"] & FLAG_SYSTEM:
            if op == W:
                if s["role"] != ROLE_ADMIN:
                    raise PermError(
                        "arquivo do sistema: so administrador ou guard")
                return True
            # ler/executar sistema: modo outros (ou dono)
            bits = (e["mode"] >> 6) & 7 if e["owner"] == s["uid"] \
                else e["mode"] & 7
            if bits & op:
                return True
            raise PermError("sem permissao no arquivo do sistema")
        bits = (e["mode"] >> 6) & 7 if e["owner"] == s["uid"] \
            else e["mode"] & 7
        if bits & op:
            return True
        raise PermError("sem permissao")

    IMMUTABLE = {
        "Sistema/Aplicativos/configuracoes.pia",
        "Sistema/Aplicativos/configuracoes.reg",
        "Sistema/Recuperação/configuracoes.pia",
        "Sistema/Aplicativos/Configurações.pia",
        "Sistema/Aplicativos/Configurações.reg",
        "Sistema/Recuperação/Configurações.pia",
        "Sistema/Configurações/settings.cfg",
        "Sistema/Configurações/usuarios.db",
        "Sistema/Configurações/dock.cfg",
    }

    @classmethod
    def _immutable(cls, path):
        p = path.strip("/")
        if p in cls.IMMUTABLE:
            return True
        parts = p.split("/")
        # casa do usuario e as preferencias dele
        if len(parts) == 2 and parts[0] == "Usuário" and parts[1]:
            return True
        return (len(parts) == 4 and parts[0] == "Usuário"
                and parts[2] == "Configurações"
                and parts[3] == "preferencias.cfg")

    def _check_immutable(self, path, system=False):
        # nem guard/admin/comum apaga, renomeia, move ou
        # escreve direto; so o sistema (system=True) ao
        # guardar preferencias/provisionar/excluir usuario.
        if not system and self._immutable(path):
            raise PermError(
                "arquivo protegido do sistema: imutavel")

    def _check_parent_write(self, parent_e, session):
        s = session if session is not None else self.session
        if s is None:
            raise PermError("sem sessao iniciada")
        if s["role"] >= ROLE_ADMIN:
            return
        if parent_e["flags"] & FLAG_SYSTEM and \
                s["role"] != ROLE_ADMIN:
            raise PermError("pasta do sistema: so administrador ou guard")
        self.check(parent_e, W, s)

    # ---------- escrita transacional ----------
    def _meta_for(self, entry_updates, bmp=None, n_entries=None):
        self._pending = (entry_updates, bmp)
        meta = {}
        for e in entry_updates:
            meta[self.lay["table_lba"] + e["slot"]] = \
                pack_entry(e) if e["name"] else bytes(BLOCK)
        if bmp is not None:
            old = self._bmp
            for i in range(self.lay["bitmap_blocks"]):
                blk = bytes(bmp[i * BLOCK:(i + 1) * BLOCK])
                prev = bytes(old[i * BLOCK:(i + 1) * BLOCK]) \
                    if old is not None else \
                    self.disk.read(self.lay["bitmap_lba"] + i)
                if blk != prev:
                    meta[self.lay["bitmap_lba"] + i] = blk
        if n_entries is not None:
            self.n_entries = n_entries
        sb = super_block(self.lay, self.seq + 1, self.n_entries)
        meta[0] = sb
        meta[1] = sb
        return meta


    def _bitmap_txns(self, target_bmp):
        """Leva o bitmap em disco ate target_bmp em transacoes
        de <=62 blocos de bitmap (+super x2). Usado quando a
        operacao nao cabe numa so transacao (arquivo grande ou
        muito fragmentado): marcar novos -> entrada -> libertar
        antigos; corte entre fases vaza blocos, nunca corrompe
        (o fsck acusa o vazamento)."""
        while True:
            cur = self._bmp
            changed = [i for i in range(self.lay["bitmap_blocks"])
                       if bytes(target_bmp[i * BLOCK:(i + 1) * BLOCK])
                       != bytes(cur[i * BLOCK:(i + 1) * BLOCK])]
            if not changed:
                return
            inter = bytearray(cur)
            for i in changed[:MAX_TXN_META - 2]:
                inter[i * BLOCK:(i + 1) * BLOCK] = \
                    target_bmp[i * BLOCK:(i + 1) * BLOCK]
            self._txn(self._meta_for([], bmp=inter))

    def _free_slot(self):
        for slot in range(self.lay["max_entries"]):
            if slot not in self._cache:
                return slot
        raise ValueError("tabela de entradas cheia")

    def _split(self, path):
        parts = [p for p in path.split("/") if p not in ("", ".")]
        if not parts or len(parts) > MAX_DEPTH:
            raise ValueError("caminho invalido")
        validate_name(parts[-1])
        parent = self.resolve("/".join(parts[:-1])) if len(parts) > 1 \
            else self.entry(0)
        if not parent or parent["type"] != 1:
            raise FileNotFoundError("pasta pai nao existe")
        return parent, parts[-1]

    def mkdir(self, path, session=None, system=False, owner=None,
              mode=MODE_DIR):
        parent, name = self._split(path)
        s = session if session is not None else self.session
        self._check_parent_write(parent, s)
        if self.resolve(path):
            raise FileExistsError(path)
        slot = self._free_slot()
        e = dict(slot=slot, id=slot + 1, name=name, size=0,
                 parent=parent["id"], type=1,
                 flags=FLAG_SYSTEM if system else 0,
                 owner=owner if owner is not None else s["uid"],
                 mode=mode, extents=[], n_extents=0, overflow=0,
                 seq=self.seq + 1)
        self._txn(self._meta_for([e], n_entries=self.n_entries + 1))
        return e

    def write_file(self, path, data, session=None, system=False,
                   owner=None, mode=None):
        self._check_immutable(path, system)
        parent, name = self._split(path)
        s = session if session is not None else self.session
        old = self.resolve(path)
        if old and old["type"] != 0:
            raise IsADirectoryError(path)
        if system:
            pass                    # sistema guarda prefs
        elif old:
            self.check(old, W, s)
        else:
            self._check_parent_write(parent, s)
        bmp = self._bitmap()
        n_blocks = (len(data) + BLOCK - 1) // BLOCK
        extents = self._alloc(n_blocks, bmp) if n_blocks else []
        # 1. dados novos primeiro (copy-on-write), fora do diario
        off = 0
        for start, n in extents:
            for b in range(start, start + n):
                chunk = data[off:off + BLOCK]
                self.disk.write(b, chunk + bytes(BLOCK - len(chunk)))
                off += BLOCK
        self.disk.flush()
        # overflow de extents (>16): blocos proprios, tambem COW
        overflow = 0
        if len(extents) > 16:
            rest = extents[16:]
            ov_ext = self._alloc((len(rest) + 62) // 63, bmp)
            ov_blocks = [b for st, n in ov_ext
                         for b in range(st, st + n)]
            for i, ob in enumerate(ov_blocks):
                chunk = rest[i * 63:(i + 1) * 63]
                blk = bytearray(BLOCK)
                struct.pack_into("<II", blk, 0,
                                 ov_blocks[i + 1]
                                 if i + 1 < len(ov_blocks) else 0,
                                 len(chunk))
                for k, (st, n) in enumerate(chunk):
                    struct.pack_into("<II", blk, 8 + k * 8, st, n)
                self.disk.write(ob, bytes(blk))
            self.disk.flush()
            overflow = ov_blocks[0]
        old_ext = self._all_extents(old) if old else []
        old_ov = []
        if old and old["overflow"]:
            ov = old["overflow"]
            while ov:
                old_ov.append((ov, 1))
                ov = struct.unpack_from(
                    "<I", self.disk.read(ov), 0)[0]
        self._free(bmp, old_ext + old_ov)
        slot = old["slot"] if old else self._free_slot()
        e = dict(slot=slot, id=slot + 1, name=name, size=len(data),
                 parent=parent["id"], type=0,
                 flags=old["flags"] if old else
                 (FLAG_SYSTEM if system and
                  path.strip("/").startswith("Sistema/") else 0),
                 owner=old["owner"] if old else
                 (owner if owner is not None else s["uid"]),
                 mode=old["mode"] if old else
                 (mode if mode is not None else MODE_FILE),
                 extents=extents, n_extents=len(extents),
                 overflow=overflow, seq=self.seq + 1,
                 data_crc=crc32(data))
        meta = self._meta_for(
            [e], bmp=bmp,
            n_entries=self.n_entries + (0 if old else 1))
        if len(meta) <= MAX_TXN_META:
            self._txn(meta)          # atomico numa so transacao
        else:
            # bitmap grande/fragmentado: marcar novos, entrada,
            # libertar antigos (corte entre fases vaza, nao corrompe)
            mark = bytearray(self._bmp)
            for start, n in extents:
                for bb in range(start, start + n):
                    mark[bb // 8] |= 1 << (bb % 8)
            if overflow:
                ov = overflow
                while ov:
                    mark[ov // 8] |= 1 << (ov % 8)
                    ov = struct.unpack_from(
                        "<I", self.disk.read(ov), 0)[0]
            self._bitmap_txns(mark)
            self._txn(self._meta_for(
                [e], n_entries=self.n_entries + (0 if old else 1)))
            self._bitmap_txns(bmp)
        return e

    def delete(self, path, session=None, system=False):
        self._check_immutable(path, system)
        e = self.resolve(path)
        if not e or e["id"] == 0:
            raise FileNotFoundError(path)
        s = session if session is not None else self.session
        parent = self.entry(e["parent"])
        self._check_parent_write(parent, s)
        if e["flags"] & FLAG_SYSTEM and s["role"] not in \
                (ROLE_ADMIN, ROLE_GUARD):
            raise PermError("arquivo do sistema protegido")
        # arvore inteira; em lotes de transacao se for enorme
        stack, order = [e], []
        while stack:
            cur = stack.pop()
            order.append(cur)
            if cur["type"] == 1:
                stack += self.children(cur["id"])
        bmp = self._bitmap()
        for cur in order:
            if cur["flags"] & FLAG_SYSTEM and s["role"] not in \
                    (ROLE_ADMIN, ROLE_GUARD):
                raise PermError("arquivo do sistema protegido")
            self._free(bmp, self._all_extents(cur))
            if cur["overflow"]:
                ov = cur["overflow"]
                while ov:
                    nxt = struct.unpack_from(
                        "<I", self.disk.read(ov), 0)[0]
                    self._free(bmp, [(ov, 1)])
                    ov = nxt
        updates = [dict(cur, name="") for cur in order]
        # lotes: cada lote e atomico; arvore > limite nao e atomica
        # como um todo (documentado), mas nunca corrompe o resto.
        batch = MAX_TXN_META - 8   # +super x2 no _meta_for
        for i in range(0, len(updates), batch):
            part = updates[i:i + batch]
            last = i + batch >= len(updates)
            meta = self._meta_for(
                part, bmp=bmp if last else None,
                n_entries=self.n_entries - len(order) if last
                else self.n_entries - (i + len(part)))
            if len(meta) <= MAX_TXN_META:
                self._txn(meta)
            else:
                # entradas primeiro, bitmap depois em lotes
                self._txn(self._meta_for(
                    part,
                    n_entries=self.n_entries - len(order)))
                self._bitmap_txns(bmp)

    def move(self, src, dst, session=None, system=False):
        self._check_immutable(src, system)
        e = self.resolve(src)
        if not e or e["id"] == 0:
            raise FileNotFoundError(src)
        s = session if session is not None else self.session
        parent, name = self._split(dst)
        self._check_parent_write(self.entry(e["parent"]), s)
        self._check_parent_write(parent, s)
        if e["flags"] & FLAG_SYSTEM and s["role"] not in \
                (ROLE_ADMIN, ROLE_GUARD):
            raise PermError("arquivo do sistema protegido")
        if self.resolve(dst):
            raise FileExistsError(dst)
        if e["type"] == 1:
            cur = parent
            while cur["id"]:
                if cur["id"] == e["id"]:
                    raise ValueError("pasta dentro de si mesma")
                cur = self.entry(cur["parent"])
        e = dict(e, name=name, parent=parent["id"],
                 extents=self._all_extents(e))
        self._txn(self._meta_for([e]))

    def chmod(self, path, mode, session=None):
        e = self.resolve(path)
        s = session if session is not None else self.session
        if s is None or (s["uid"] != e["owner"] and
                         s["role"] != ROLE_GUARD and
                         not (e["flags"] & FLAG_SYSTEM and
                              s["role"] == ROLE_ADMIN)):
            raise PermError("so o dono, administrador (sistema) ou guard")
        e = dict(e, mode=mode, extents=self._all_extents(e))
        self._txn(self._meta_for([e]))

    # ---------- fsck ----------
    def check_image(self):
        problems = []
        ents = self.entries()
        if len(ents) != self.n_entries:
            problems.append(f"n_entradas {self.n_entries} != {len(ents)}")
        by_id = {e["id"]: e for e in ents}
        owner = {}
        for e in ents:
            try:
                validate_name(e["name"])
            except ValueError as exc:
                problems.append(str(exc))
            if e["parent"] and e["parent"] not in by_id:
                problems.append(f"pai inexistente: {e['name']}")
            blocks = sum(n for _s, n in self._all_extents(e))
            need = (e["size"] + BLOCK - 1) // BLOCK if e["type"] == 0 \
                else 0
            if blocks != need:
                problems.append(f"{e['name']}: extents {blocks} "
                                f"blocos, tamanho pede {need}")
            if e["type"] == 0:
                data = b"".join(
                    self.disk.read(b)
                    for st, n in self._all_extents(e)
                    for b in range(st, st + n))[:e["size"]]
                if crc32(data) != e.get("data_crc", 0):
                    problems.append(
                        f"{e['name']}: CRC de dados errado "
                        f"(escrita rasgada?)")
            for start, n in self._all_extents(e):
                for b in range(start, start + n):
                    if not (self.lay.get("data_min",
                                         self.lay["data_start"])
                            <= b < self.lay["total"]):
                        problems.append(f"bloco {b} fora dos dados")
                    if b in owner:
                        problems.append(f"bloco {b} partilhado")
                    owner[b] = e["name"]
            if e["overflow"]:
                ov, seen = e["overflow"], set()
                while ov and ov not in seen:
                    seen.add(ov)
                    if ov in owner:
                        problems.append(f"overflow {ov} partilhado")
                    owner[ov] = e["name"]
                    ov = struct.unpack_from(
                        "<I", self.disk.read(ov), 0)[0]
        bmp = self._bitmap()
        expected = bytearray(len(bmp))
        # metadados: [0, data_min) do layout original mais o
        # bloco tabela/bitmap/diario atual (apos expansao ele
        # vive na area acrescentada, table_lba > data_min)
        for ini, fim in ((0, self.lay.get(
                              "data_min", self.lay["data_start"])),
                         (self.lay["table_lba"],
                          self.lay["data_start"])):
            for b in range(ini, fim):
                expected[b // 8] |= 1 << (b % 8)
        for b in owner:
            if 0 <= b < self.lay["total"]:
                expected[b // 8] |= 1 << (b % 8)
        # bits alem do total nao contam
        tail = self.lay["total"] % 8
        if tail:
            mask = (1 << tail) - 1
            bmp[self.lay["total"] // 8] &= mask
            expected[self.lay["total"] // 8] &= mask
        if bytes(bmp) != bytes(expected):
            diff = [b for b in range(self.lay["total"])
                    if ((bmp[b // 8] >> (b % 8)) & 1)
                    != ((expected[b // 8] >> (b % 8)) & 1)][:11]
            for b in diff:
                problems.append(
                    f"bloco {b} bitmap="
                    f"{(bmp[b // 8] >> (b % 8)) & 1} esperado="
                    f"{(expected[b // 8] >> (b % 8)) & 1}")
        return problems

    def space_info(self):
        """(total, usado, livre) em blocos, pelo bitmap."""
        bmp = self._bitmap()
        total = self.lay["total"]
        used = int.from_bytes(bytes(bmp), "little").bit_count()
        # descontar bits alem do total, se marcados
        excess = len(bmp) * 8 - total
        if excess > 0:
            used -= (int.from_bytes(bytes(bmp), "little")
                     >> total).bit_count()
        return total, used, total - used

    # ---------- utilizadores / sessao ----------
    USERS_PATH = "Sistema/Configurações/usuarios.db"

    def load_users(self):
        return parse_users(self.read_file(
            self.USERS_PATH,
            session=dict(uid=UID_GUARD, role=ROLE_GUARD, name="guard")))

    def save_users(self, users, session):
        if session["role"] not in (ROLE_ADMIN, ROLE_GUARD):
            raise PermError("so administrador ou guard gere utilizadores")
        self.write_file(self.USERS_PATH, pack_users(users),
                        session=dict(uid=UID_GUARD, role=ROLE_GUARD,
                                     name="guard"),
                        system=True, owner=UID_GUARD,
                        mode=MODE_PRIVATE)

    def login(self, name, password):
        for u in self.load_users():
            if u["name"] == name:
                h = hash_password(password, u["salt"], u["iters"])
                if h == u["hash"]:
                    self.session = dict(uid=u["uid"], role=u["role"],
                                        name=u["name"])
                    if u["flags"] & 1:
                        return ("trocar-senha", u)
                    return ("ok", u)
                return ("senha-errada", None)
        return ("sem-usuario", None)

    def create_user(self, session, name, role, password=None,
                    salt=None, iters=DEFAULT_ITERS):
        if session["role"] not in (ROLE_ADMIN, ROLE_GUARD):
            raise PermError("so administrador ou guard cria utilizadores")
        if role == ROLE_GUARD:
            raise PermError("guard e unico e ja existe")
        users = self.load_users()
        if any(u["name"] == name for u in users):
            raise FileExistsError(name)
        uid = max(u["uid"] for u in users) + 1
        u = new_user(uid, name, role, password, salt, iters)
        users.append(u)
        self.save_users(users, session)
        # pastas proprias do utilizador (dono = ele)
        guard = dict(uid=UID_GUARD, role=ROLE_GUARD, name="guard")
        home = home_of(u)
        for sub in ("", "/Documentos", "/Imagens", "/Músicas",
                    "/Vídeos", "/Downloads", "/Aplicativos",
                    "/Configurações"):
            if not self.resolve(home + sub):
                self.mkdir(home + sub, session=guard, owner=uid)
        if not self.resolve(prefs_of(u)):
            self.write_file(prefs_of(u), b"# preferencias de " +
                            name.encode() + b"\n", session=guard,
                            system=True, owner=uid)
        return u

    def delete_user(self, session, name):
        if session["role"] not in (ROLE_ADMIN, ROLE_GUARD):
            raise PermError("so administrador ou guard gere utilizadores")
        users = self.load_users()
        alvo = [u for u in users if u["name"] == name]
        if not alvo:
            raise FileNotFoundError(name)
        if alvo[0]["role"] == ROLE_GUARD:
            raise PermError("guard nao pode ser excluido")
        self.save_users([u for u in users if u["name"] != name],
                        session)
        home = home_of(alvo[0])
        if self.resolve(home):
            guard = dict(uid=UID_GUARD, role=ROLE_GUARD,
                         name="guard")
            self.delete(home, session=guard, system=True)


def expand_blocks(read, write, flush, lay, seq, n_entries,
                  new_total):
    """Expande o FS p/ new_total blocos (modelo do protocolo
    do kernel, fs_expand_if_needed em fs.S; o MBR trata-se
    fora, antes). read/write(lba[,bloco]), flush().
    Metadados novos na area acrescentada, tabela/bitmap
    copiados, arquivos/extents intactos, superbloco novo na
    reserva e so depois no principal: corte a meio deixa o
    layout antigo montavel e repetir e idempotente.
    Devolve o layout novo (ou o atual, se nao houver ganho
    que chegue p/ os metadados novos)."""
    if new_total <= lay["total"]:
        return lay
    max_entries = max(lay["max_entries"],
                      min(65536, new_total // 512))
    bitmap_blocks = (new_total + 4095) // 4096
    table_lba = lay["total"]
    bitmap_lba = table_lba + max_entries
    journal_lba = bitmap_lba + bitmap_blocks
    data_start = journal_lba + lay["journal_blocks"]
    if data_start >= new_total:
        return lay
    data_min = lay.get("data_min", lay["data_start"])
    # tabela: copiar a antiga, zerar as entradas novas
    for slot in range(lay["max_entries"]):
        write(table_lba + slot, read(lay["table_lba"] + slot))
    for slot in range(lay["max_entries"], max_entries):
        write(table_lba + slot, bytes(BLOCK))
    # bitmap: copia do antigo, metadados novos marcados,
    # metadados antigos reutilizaveis libertados, cauda marcada
    bmp = bytearray(bitmap_blocks * BLOCK)
    for i in range(lay["bitmap_blocks"]):
        bmp[i * BLOCK:(i + 1) * BLOCK] = read(lay["bitmap_lba"] + i)

    def marca(ini, fim, valor):
        for b in range(ini, fim):
            if valor:
                bmp[b // 8] |= 1 << (b % 8)
            else:
                bmp[b // 8] &= ~(1 << (b % 8))

    marca(max(lay["table_lba"], data_min), lay["data_start"], 0)
    marca(table_lba, data_start, 1)
    marca(new_total, bitmap_blocks * 4096, 1)
    for i in range(bitmap_blocks):
        write(bitmap_lba + i, bytes(bmp[i * BLOCK:(i + 1) * BLOCK]))
    # diario novo zerado
    for i in range(lay["journal_blocks"]):
        write(journal_lba + i, bytes(BLOCK))
    flush()
    novo = dict(total=new_total, table_lba=table_lba,
                table_blocks=max_entries, max_entries=max_entries,
                bitmap_lba=bitmap_lba, bitmap_blocks=bitmap_blocks,
                journal_lba=journal_lba,
                journal_blocks=lay["journal_blocks"],
                data_start=data_start, data_min=data_min)
    sb = super_block(novo, seq=seq + 1, n_entries=n_entries)
    write(1, sb)                    # reserva primeiro
    flush()
    write(0, sb)                    # principal: viragem
    flush()
    return novo


def format_disk(total_blocks, sparse=False, max_entries=None):
    lay = layout(total_blocks, max_entries)
    disk = Disk(total_blocks, sparse=sparse)
    sb = super_block(lay)
    disk.write(0, sb)
    disk.write(1, sb)
    bmp = bytearray(lay["bitmap_blocks"] * BLOCK)
    for b in range(lay["data_start"]):
        bmp[b // 8] |= 1 << (b % 8)
    for i in range(lay["bitmap_blocks"]):
        blk = bytes(bmp[i * BLOCK:(i + 1) * BLOCK])
        if any(blk):
            disk.write(lay["bitmap_lba"] + i, blk)
    disk.writes = 0
    return disk


SYSTEM_DIRS = ["Sistema", "Sistema/Configurações", "Sistema/Fontes",
               "Sistema/Aplicativos", "Sistema/Dados",
               "Sistema/Recuperação", "Sistema/Lixeira",
               "Sistema/Sons", "Usuário", "Usuário/Documentos",
               "Usuário/Imagens", "Usuário/Músicas", "Usuário/Vídeos",
               "Usuário/Downloads"]


def build_v4(tree, total_blocks, sparse=False, max_entries=None,
             guard_salt=None, guard_iters=DEFAULT_ITERS):
    """tree: caminho -> bytes|None. Cria estrutura + guard inicial."""
    disk = format_disk(total_blocks, sparse, max_entries)
    fs = PiOSFS4(disk)
    guard = dict(uid=UID_GUARD, role=ROLE_GUARD, name="guard")
    fs.session = guard
    entries = {}
    for path, data in tree.items():
        parts = [p for p in path.split("/") if p]
        for i in range(1, len(parts)):
            entries.setdefault("/".join(parts[:i]), None)
        entries["/".join(parts)] = data
    for d in SYSTEM_DIRS:
        entries.setdefault(d, None)
    for path in sorted(entries, key=lambda p: (p.count("/"), p)):
        data = entries[path]
        system = path == "Sistema" or path.startswith("Sistema/")
        if data is None:
            fs.mkdir(path, session=guard, system=system,
                     owner=UID_GUARD)
        else:
            mode = MODE_EXEC if path.endswith(".pia") else MODE_FILE
            fs.write_file(path, data, session=guard, system=system,
                          owner=UID_GUARD, mode=mode)
    users = [new_user(UID_GUARD, "guard", ROLE_GUARD,
                      password="1234", must_change=True,
                      salt=guard_salt, iters=guard_iters,
                      display="guard")]
    fs.save_users(users, guard)
    return fs



if __name__ == "__main__":
    print(__doc__)
