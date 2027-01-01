#!/usr/bin/env python3
"""Prova a compilacao de aplicativos .pia em C e em Rust.

Desenvolvido por tiagoclc

Compila examples/ola_c.c (clang freestanding + sdk/libc_min.c)
e examples/ola_rust.rs (rustc no_std, alvo
aarch64-unknown-none), empacota com tools/make_pia.py e
instala/abre/desenha/clica/fecha/desinstala cada pacote no
Unicorn, reutilizando o mecanismo de tools/test_pia.py
(fs.S + pia.S com stubs e disco PiOSFS v4 em memoria).
Tambem prova os pacotes prontos a instalar que vao no
repositorio (examples/teste-c.pia e examples/teste-rust.pia)
e um aplicativo sonda que exercita todas as funcoes de
sdk/libc_min.c (com --gc-sections).

Sem rustc, a parte Rust de compilacao e saltada com aviso
claro (o pacote examples/teste-rust.pia continua a ser
instalado/aberto); com --exigir-rust, saltar e falhar.
Receitas: sdk/COMPILAR.md. Nao prova QEMU/hardware real.
Uso: python3 tools/test_sdk.py [--exigir-rust]
Requer: clang, ld.lld, unicorn; rustc para a parte Rust.
"""
import argparse
import importlib.util
import os
import shutil
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def _carregar(nome, caminho):
    spec = importlib.util.spec_from_file_location(nome, caminho)
    modulo = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(modulo)
    return modulo


# Mecanismo do test_pia.py reutilizado tal e qual (harness
# Unicorn, stubs, disco, check); este arquivo nao o edita.
tp = _carregar("test_pia", os.path.join(ROOT, "tools/test_pia.py"))
check = tp.check

# pia.S (v0.8, trabalho concorrente) passou a referenciar o
# calendario do sistema (cal_today/clock_offset/cal_base_*),
# que os stubs de test_pia.py ainda nao fornecem. Suprir aqui,
# sem editar test_pia.py; se ele ganhar estes stubs, o guarda
# evita definicoes duplicadas.
if "cal_today" not in tp.STUBS:
    tp.STUBS += r"""
.section .text,"ax",@progbits
.globl cal_today, clock_offset
.globl cal_base_year, cal_base_month, cal_base_day
cal_today:
    mov w0, #2027
    mov w1, #1
    mov w2, #1
    ret
.section .data,"aw",@progbits
.align 3
clock_offset: .quad 0
cal_base_year: .word 2027
cal_base_month: .word 1
cal_base_day: .word 1
.section .text,"ax",@progbits
"""

# Metadados dos pacotes prontos (examples/teste-*.pia); a
# reconstrucao usa os mesmos para poder comparar bytes.
META_C = dict(nome="Teste C", versao="1.0", autor="tiagoclc",
              descricao="Exemplo em C: janela e widgets do "
                        "sistema, som e rede")
META_RUST = dict(nome="Teste Rust", versao="1.0",
                 autor="tiagoclc",
                 descricao="Exemplo em Rust: janela e widgets "
                           "do sistema e som")


def correr(cmd, env=None):
    print("  $ " + " ".join(cmd))
    subprocess.run(cmd, check=True, cwd=ROOT, env=env)


def versao(cmd, env=None):
    r = subprocess.run(cmd, capture_output=True, text=True,
                       env=env)
    return (r.stdout or r.stderr).strip().splitlines()[0]


def empacotar(elf, saida, meta):
    correr([sys.executable, "tools/make_pia.py", "--elf", elf,
            "--nome", meta["nome"], "--versao", meta["versao"],
            "--autor", meta["autor"],
            "--descricao", meta["descricao"],
            "--saida", saida])
    with open(saida, "rb") as f:
        return f.read()


def compilar_c(tmp):
    obj = os.path.join(tmp, "ola_c.o")
    libc = os.path.join(tmp, "libc_min.o")
    elf = os.path.join(tmp, "ola_c.elf")
    correr(["clang", "--target=aarch64-none-elf", "-O2",
            "-ffreestanding", "-nostdlib", "-fno-pic",
            "-Wall", "-Wextra", "-c", "examples/ola_c.c",
            "-o", obj])
    correr(["clang", "--target=aarch64-none-elf", "-O2",
            "-ffreestanding", "-nostdlib", "-fno-pic",
            "-fno-builtin", "-Wall", "-Wextra", "-c",
            "sdk/libc_min.c", "-o", libc])
    correr(["ld.lld", "-T", "sdk/pia.ld", obj, libc,
            "-o", elf])
    return empacotar(elf, os.path.join(tmp, "teste-c.pia"),
                     META_C)


SONDA_LIBC = r"""
/* Sonda gerada por tools/test_sdk.py: exercita todas as
 * funcoes de sdk/libc_min.c. Se alguma falhar, a entrada
 * devolve 1 e o sistema recusa abrir (-12). */
#include "pios.h"

struct Grande { char dados[64]; int n; };
static char frase[64];
static int tudo_ok;

static int testes(void) {
    char a[32], b[32];
    struct Grande g1, g2;
    int i;
    memset(a, 'x', sizeof(a));
    if (a[0] != 'x' || a[31] != 'x') return 0;
    memcpy(b, a, sizeof(a));
    if (memcmp(a, b, sizeof(a)) != 0) return 0;
    strcpy(a, "PiOS-ASM");
    if (strlen(a) != 8) return 0;
    strcat(a, " v0.8");
    if (strcmp(a, "PiOS-ASM v0.8") != 0) return 0;
    if (strncmp(a, "PiOS", 4) != 0) return 0;
    if (strncmp(a, "PiOX", 4) == 0) return 0;
    if (strchr(a, '-') != a + 4) return 0;
    if (strchr(a, 'z') != (char *)0) return 0;
    strncpy(b, "abc", sizeof(b));
    if (b[3] != 0 || b[31] != 0) return 0;
    strcpy(a, "0123456789");
    memmove(a + 2, a, 8);              /* sobreposto p/ frente */
    if (strcmp(a, "0101234567") != 0) return 0;
    memmove(a, a + 2, 8);              /* sobreposto p/ tras */
    /* a[8..9] ficam "67": memmove copia 8 bytes, nao termina */
    if (strcmp(a, "0123456767") != 0) return 0;
    for (i = 0; i < 64; i++) g1.dados[i] = (char)i;
    g1.n = 42;
    g2 = g1;                           /* copia: pode pedir memcpy */
    if (g2.n != 42 || g2.dados[63] != 63) return 0;
    memset(&g2, 0, sizeof(g2));        /* pode pedir memset */
    if (g2.n != 0 || g2.dados[10] != 0) return 0;
    strcpy(frase, "libc_min OK (");
    strcat(frase, "memcpy/memset/strlen/...)");
    return 1;
}

static int desenhar(const PiosApi *api, int largura, int altura) {
    (void)largura; (void)altura;
    api->limpar(PIOS_COR_PAPEL);
    api->texto(24, 20, frase, PIOS_COR_TINTA, PIOS_TEXTO_TITULO);
    api->widget_botao(44, 60, 180, 40, "Tocar som",
                      PIOS_BOTAO_DESTAQUE);
    return 1;
}

static int clique(const PiosApi *api, int x, int y, int botao,
                  int pressionado) {
    if (botao == 0 && pressionado && x >= 44 && x < 224 &&
        y >= 60 && y < 100) {
        api->som_tom(660, 120);
        return 1;
    }
    return 0;
}

int pia_entrada(const PiosApi *api, void *base,
                unsigned tamanho_codigo, PiosDesc *desc) {
    (void)api; (void)base; (void)tamanho_codigo;
    tudo_ok = testes();
    if (!tudo_ok) return 1;
    desc->largura_inicial = 520;
    desc->altura_inicial = 380;
    desc->largura_minima = 420;
    desc->altura_minima = 320;
    desc->desenhar = desenhar;
    desc->clique = clique;
    return 0;
}
"""


def compilar_sonda_libc(tmp):
    src = os.path.join(tmp, "sonda_libc.c")
    with open(src, "w") as f:
        f.write(SONDA_LIBC)
    obj = os.path.join(tmp, "sonda_libc.o")
    libc = os.path.join(tmp, "libc_min_gc.o")
    elf = os.path.join(tmp, "sonda_libc.elf")
    # -ffunction-sections + --gc-sections: a variante enxuta
    # documentada em sdk/COMPILAR.md.
    correr(["clang", "--target=aarch64-none-elf", "-O2",
            "-ffreestanding", "-nostdlib", "-fno-pic",
            "-ffunction-sections", "-fdata-sections",
            "-Wall", "-Wextra", "-I", os.path.join(ROOT, "sdk"),
            "-c", src, "-o", obj])
    correr(["clang", "--target=aarch64-none-elf", "-O2",
            "-ffreestanding", "-nostdlib", "-fno-pic",
            "-fno-builtin", "-ffunction-sections",
            "-fdata-sections", "-Wall", "-Wextra", "-c",
            "sdk/libc_min.c", "-o", libc])
    correr(["ld.lld", "--gc-sections", "-T", "sdk/pia.ld",
            obj, libc, "-o", elf])
    meta = dict(nome="Teste Libc", versao="1.0",
                autor="tiagoclc",
                descricao="Sonda da libc minima do SDK")
    return empacotar(elf, os.path.join(tmp, "teste-libc.pia"),
                     meta)


def encontrar_rustc():
    """Devolve (rustc, env) ou (None, None). Aceita o rustc
    do PATH ou o instalado em ~/workspace/.cargo (rustup
    minimal, ver sdk/COMPILAR.md)."""
    local = os.path.expanduser("~/workspace/.cargo/bin/rustc")
    if os.path.isfile(local):
        env = dict(os.environ)
        env["RUSTUP_HOME"] = os.path.expanduser(
            "~/workspace/.rustup")
        env["CARGO_HOME"] = os.path.expanduser(
            "~/workspace/.cargo")
        return local, env
    caminho = shutil.which("rustc")
    if caminho:
        return caminho, None
    return None, None


def compilar_rust(tmp, rustc, env):
    elf = os.path.join(tmp, "ola_rust.elf")
    correr([rustc, "--edition", "2021", "--target",
            "aarch64-unknown-none", "-C", "panic=abort",
            "-C", "opt-level=2", "-C", "link-arg=-T",
            "-C", "link-arg=sdk/pia.ld",
            "examples/ola_rust.rs", "-o", elf], env=env)
    return empacotar(elf, os.path.join(tmp, "teste-rust.pia"),
                     META_RUST)


def cabecalho(pacote):
    """Nome/versao/autor/descricao lidos do cabecalho .pia."""
    def campo(off, tam):
        return pacote[off:off + tam].split(b"\0")[0].decode()
    return (campo(56, 32), campo(88, 16), campo(104, 32),
            campo(136, 64))


def instalar_abrir_desinstalar(p, caminho, nome, texto,
                               clique=(100, 120)):
    """Ciclo completo como o gestor de janelas faria."""
    r = p.call("pia_install", p.put_str("arg1", caminho))
    check(r == 0, f"instalar {caminho} (r={r})")
    r = p.call("pia_launch", p.put_str("arg1", nome),
               sentinelas=True)
    check(r == 0 and p.word("pia_running") == 1,
          f"abrir {nome} (r={r})")
    desc = bytes(p.uc.mem_read(p.syms["pia_current_desc"], 128))
    tam, larg, alt = struct.unpack_from("<III", desc, 0)
    desenhar = struct.unpack_from("<Q", desc, 32)[0]
    check(tam == 128 and larg == 520 and alt == 380,
          f"desc de {nome}: janela do sistema 520x380")
    check(tp.PIA_BASE <= desenhar < tp.PIA_BASE + 1048576,
          f"callback desenhar de {nome} dentro do codigo")
    r = p.call("pia_dispatch_draw", 60, 60, 520, 380,
               sentinelas=True)
    check(r == 1, f"desenhar {nome}")
    check(texto in p.text_log(),
          f"texto desenhado por {nome}: {texto!r}")
    antes = p.word("stub_beep_n")
    r = p.call("pia_dispatch_clique", clique[0], clique[1], 0, 1)
    check(r == 1 and p.word("stub_beep_n") == antes + 1,
          f"clique em Tocar som de {nome} -> som")
    check(p.call("pia_dispatch_fechar") == 1,
          f"fechar {nome} aprovado")
    check(p.call("pia_unload") == 0
          and p.word("pia_running") == 0, f"unload {nome}")
    r = p.call("pia_uninstall", p.put_str("arg1", nome))
    check(r == 0, f"desinstalar {nome} (r={r})")


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--exigir-rust", action="store_true",
                    help="falhar se nao houver rustc")
    args = ap.parse_args()

    print("ferramentas:")
    print(" ", versao(["clang", "--version"]))
    print(" ", versao(["ld.lld", "--version"]))
    rustc, rust_env = encontrar_rustc()
    if rustc:
        print(" ", versao([rustc, "--version"], env=rust_env),
              f"({rustc})")
    else:
        print("  rustc: nao encontrado")

    with tempfile.TemporaryDirectory() as tmp:
        print("compilar C (examples/ola_c.c + sdk/libc_min.c):")
        novo_c = compilar_c(tmp)
        print("compilar sonda libc_min (--gc-sections):")
        sonda = compilar_sonda_libc(tmp)
        novo_rust = None
        if rustc:
            print("compilar Rust (examples/ola_rust.rs):")
            novo_rust = compilar_rust(tmp, rustc, rust_env)
        elif args.exigir_rust:
            raise AssertionError(
                "rustc nao encontrado e --exigir-rust pedido")
        else:
            print("Rust: SALTADO (sem rustc; receita em "
                  "sdk/COMPILAR.md)")

        with open(os.path.join(ROOT, "examples/teste-c.pia"),
                  "rb") as f:
            pronto_c = f.read()
        with open(os.path.join(ROOT, "examples/teste-rust.pia"),
                  "rb") as f:
            pronto_rust = f.read()
        for rotulo, pacote, meta in (
                ("teste-c.pia", pronto_c, META_C),
                ("teste-rust.pia", pronto_rust, META_RUST)):
            check(cabecalho(pacote) == (meta["nome"],
                                        meta["versao"],
                                        meta["autor"],
                                        meta["descricao"]),
                  f"cabecalho de examples/{rotulo}: "
                  f"{cabecalho(pacote)}")
        # Informativo: com as mesmas versoes de ferramentas a
        # reconstrucao e byte a byte igual ao pacote pronto.
        print(f"  info: C reconstruido "
              f"{'==' if novo_c == pronto_c else '!='} "
              f"examples/teste-c.pia ({len(novo_c)} bytes)")
        if novo_rust is not None:
            print(f"  info: Rust reconstruido "
                  f"{'==' if novo_rust == pronto_rust else '!='} "
                  f"examples/teste-rust.pia "
                  f"({len(novo_rust)} bytes)")

        # Disco PiOSFS v4 com os pacotes (prontos + novos).
        code, syms = tp.build(tmp)
        arvore = os.path.join(tmp, "arvore")
        os.makedirs(arvore)
        arquivos = {"teste-c.pia": pronto_c,
                    "teste-rust.pia": pronto_rust,
                    "novo-c.pia": novo_c,
                    "teste-libc.pia": sonda}
        if novo_rust is not None:
            arquivos["novo-rust.pia"] = novo_rust
        for nome_arq, dados in arquivos.items():
            with open(os.path.join(arvore, nome_arq), "wb") as f:
                f.write(dados)
        img = os.path.join(tmp, "fs.img")
        subprocess.run([sys.executable,
                        os.path.join(ROOT, "tools/mkfs.py"),
                        arvore, img, "--layout", "tree",
                        "--size-mb", "8"],
                       check=True, capture_output=True)
        with open(img, "rb") as f:
            piosfs = f.read()
        p = tp.Pia(code, syms)
        p.uc.mem_write(syms["disk_buf"], tp.make_disk(piosfs))
        check(p.call("fs_mount") == 0, "fs_mount v3")
        p.call("pia_init_hooks")

        print("pacote pronto em C (examples/teste-c.pia):")
        instalar_abrir_desinstalar(
            p, "/teste-c.pia", "Teste C", "Olá, PiOS! (C)")
        print("pacote pronto em Rust (examples/teste-rust.pia):")
        instalar_abrir_desinstalar(
            p, "/teste-rust.pia", "Teste Rust",
            "Olá, PiOS! (Rust)")
        print("C reconstruido da receita:")
        instalar_abrir_desinstalar(
            p, "/novo-c.pia", "Teste C", "Olá, PiOS! (C)")
        if novo_rust is not None:
            print("Rust reconstruido da receita:")
            instalar_abrir_desinstalar(
                p, "/novo-rust.pia", "Teste Rust",
                "Olá, PiOS! (Rust)")
        print("sonda libc_min:")
        instalar_abrir_desinstalar(
            p, "/teste-libc.pia", "Teste Libc", "libc_min OK",
            clique=(100, 80))
        # A lista pode incluir aplicativos de fabrica (v0.8);
        # o que interessa e os nossos ja nao estarem la.
        n = p.call("pia_list", syms["out_buf"], 32)
        listados = []
        for i in range(max(n, 0)):
            ent = bytes(p.uc.mem_read(
                syms["out_buf"] + i * 96, 96))
            listados.append(
                ent[:32].split(b"\0")[0].decode())
        check(not ({"Teste C", "Teste Rust", "Teste Libc"}
                   & set(listados)),
              f"desinstalados fora da lista: {listados}")
    print("test_sdk: TODOS OS TESTES PASSARAM"
          + ("" if rustc else " (Rust saltado: sem rustc)"))


if __name__ == "__main__":
    main()
