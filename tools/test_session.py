#!/usr/bin/env python3
"""Provas da sessao ligada ao sistema (modelo exato do usuario):

- arranque pede usuario/senha; guard com senha inicial 1234
  (hash+salt, nunca texto simples) e aviso para trocar no 1o
  inicio de sessao; login certo/errado/sem usuario.
- administrador = guard (ve tudo, gere usuarios e sistema).
- comum: instala/desinstala os aplicativos dele (pasta propria
  Usuário/<login>/Aplicativos), nao desinstala os de fabrica
  nem mexe nos arquivos do sistema.
- app Configuracoes e arquivos de configuracao imutaveis:
  nem guard/admin/comum apagam, renomeiam, movem ou escrevem
  direto; so o sistema ao guardar preferencias.
- cada usuario com pasta propria (Documentos/Imagens/Músicas/
  Vídeos/Downloads/Aplicativos): a pasta de outro NAO APARECE
  (listas/busca/seletores), nao e so permissao negada. Dois
  comuns provam a ocultacao mutua; admin/guard veem tudo.

Assembly no Unicorn (users.S: users_init_guard, users_login,
users_perm_path) + modelo tools/piosfs4.py (list_dir/visible).
O ecra de inicio de sessao e a seccao Usuarios provam-se no
QEMU (tools/test_login_qemu.py). Nada provado num Pi real.
Uso: python3 tools/test_session.py
Desenvolvido por tiagoclc.
"""
import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import piosfs4 as p
from test_piosfs_v4 import Asm, build_asm, check, FAILS, fresh, GUARD


def perm(a, path, write):
    raw = path.encode() + b"\0"
    a.put("buf1", raw)
    return a.call("users_perm_path", a.syms["buf1"], write)


def test_asm():
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build_asm(tmp)
    a = Asm(code, syms)

    def s(sym, txt):
        return a.put(sym, txt.encode() + b"\0")

    # guard nasce 1234 com aviso; errado nao entra
    a.put("buf2", b"g" * 16)
    a.call("users_init_guard", a.syms["buf2"], 200)
    check(a.call("users_count") == 1, "asm guard inicial criado")
    check(a.call("users_login", s("buf1", "guard"),
                 s("buf2", "0000"), 4) == 1,
          "asm login guard senha errada negado")
    check(a.call("users_login", s("buf1", "ninguem"),
                 s("buf2", "1234"), 4) == 2,
          "asm login sem usuario negado")
    check(a.call("users_login", s("buf1", "guard"),
                 s("buf2", "1234"), 4) == 3,
          "asm guard 1234 entra com aviso de troca (3)")
    # trocar a senha: 1234 deixa de servir
    a.put("buf2", b"h" * 16)
    check(a.call("users_set_password", s("buf1", "guard"),
                 s("out_buf", "nova-senha"), 10,
                 a.syms["buf2"], 200) == 0,
          "asm guard troca a senha inicial")
    a.call("users_logout")
    check(perm(a, "Sistema/Aplicativos/x.pia", 0) == 0,
          "asm sem sessao: nada aparece nem le")
    check(a.call("users_login", s("buf1", "guard"),
                 s("buf2", "1234"), 4) == 1,
          "asm 1234 nao serve depois da troca")
    check(a.call("users_login", s("buf1", "guard"),
                 s("buf2", "nova-senha"), 10) == 0,
          "asm guard entra com a senha nova, sem aviso")
    # guard cria admin + dois comuns
    for nome, papel in (("admin1", 1), ("maria", 0), ("joao", 0)):
        a.put("buf2", nome[0].encode() * 16)
        uid = a.call("users_create", s("buf1", nome), papel,
                     s("out_buf", nome + "123"), len(nome) + 3,
                     a.syms["buf2"], 200)
        check(uid > 0, f"asm guard cria {nome} uid={uid}")
    # comum maria: matriz de permissoes/ocultacao
    check(a.call("users_login", s("buf1", "maria"),
                 s("buf2", "maria123"), 8) == 0, "asm maria entra")
    casos = [
        ("Usuário/maria/Documentos/nota.txt", 0, 1),
        ("Usuário/maria/Documentos/nota.txt", 1, 1),
        ("Usuário/maria/Aplicativos/meu.pia", 1, 1),
        ("Usuário/joao/Documentos/nota.txt", 0, 0),   # nem aparece
        ("Usuário/joao", 0, 0),
        ("Usuário/guard/Documentos/x", 0, 0),
        ("Usuário/Documentos/legado.txt", 0, 0),
        ("Usuário", 0, 1), ("Usuário", 1, 0),
        ("Sistema/Aplicativos/calculadora.pia", 0, 1),
        ("Sistema/Aplicativos/calculadora.pia", 1, 0),
        ("Sistema/Configurações/usuarios.db", 0, 0),
        ("Sistema/Configurações/settings.cfg", 1, 0),
        ("Sistema", 1, 0), ("nota.txt", 0, 0), (".lixo/x", 0, 0),
        ("/", 0, 1), ("/", 1, 0),
        ("Usuário/maria/../joao/x", 0, 0),
    ]
    ok = all(perm(a, c, w) == e for c, w, e in casos)
    check(ok, "asm comum: propria pasta sim; alheia escondida; "
              "sistema le sem escrever; fabrica nao apaga")
    # comum joao: a pasta da maria tambem nao aparece p/ ele
    a.call("users_login", s("buf1", "joao"), s("buf2", "joao123"), 7)
    check(perm(a, "Usuário/maria", 0) == 0
          and perm(a, "Usuário/joao/Vídeos/filme.avi", 1) == 1,
          "asm dois comuns: ocultacao mutua")
    # admin: mesmos poderes do guard
    a.call("users_login", s("buf1", "admin1"),
           s("buf2", "admin1123"), 9)
    ok = all(perm(a, c, w) == 1 for c, w, _ in casos)
    check(ok, "asm administrador permitido em tudo (= guard)")
    # imutaveis: app Configuracoes + dados de configuracao
    # nao apaga/renomeia/move/escreve direto, por ninguem
    imm = ["Sistema/Aplicativos/Configurações.pia",
           "Sistema/Aplicativos/Configurações.reg",
           "Sistema/Recuperação/Configurações.pia",
           "Sistema/Aplicativos/configuracoes.pia",
           "Sistema/Aplicativos/configuracoes.reg",
           "Sistema/Configurações/settings.cfg",
           "Sistema/Configurações/usuarios.db",
           "Sistema/Configurações/dock.cfg",
           "Usuário/maria/Configurações/preferencias.cfg",
           "Usuário/maria"]
    def imutavel(path):
        raw = path.encode() + b"\0"
        a.put("buf1", raw)
        return a.call("fs_immutable_path", a.syms["buf1"])
    for quem, senha in (("guard", "nova-senha"),
                        ("admin1", "admin1123"),
                        ("maria", "maria123")):
        a.call("users_login", s("buf1", quem),
               s("buf2", senha), len(senha))
        check(all(imutavel(pth) == 1 for pth in imm),
              f"asm imutaveis recusados p/ {quem}")
    check(imutavel("Sistema/Aplicativos/calculadora.pia") == 0
          and imutavel("Usuário/maria/Documentos/x.txt") == 0,
          "asm arquivos normais nao sao imutaveis")
    # so o sistema (users_internal) escreve ao guardar prefs
    import struct as _st
    a.uc.mem_write(a.syms["users_internal"], _st.pack("<I", 1))
    check(all(imutavel(pth) == 0 for pth in imm),
          "asm sistema interno guarda preferencias/provisiona")
    a.uc.mem_write(a.syms["users_internal"], _st.pack("<I", 0))
    a.call("users_login", s("buf1", "admin1"),
           s("buf2", "admin1123"), 9)
    # serialize sem texto simples
    n = a.call("users_serialize", a.syms["out_buf"])
    blob = a.get("out_buf", n)
    check(b"1234" not in blob and b"maria123" not in blob
          and b"nova-senha" not in blob,
          "asm usuarios.db sem senhas em texto simples")


def test_modelo():
    fs = fresh({"Sistema/Aplicativos/calculadora.pia": b"PIA"})
    check(fs.login("guard", "errada")[0] == "senha-errada",
          "modelo login errado negado")
    check(fs.login("guard", "1234")[0] == "trocar-senha",
          "modelo guard 1234 + aviso de troca")
    fs.create_user(GUARD, "admin1", p.ROLE_ADMIN,
                   password="admin123", salt=b"a" * 16, iters=50)
    maria = fs.create_user(GUARD, "maria", p.ROLE_COMUM,
                           password="maria123", salt=b"m" * 16,
                           iters=50)
    fs.create_user(GUARD, "joao", p.ROLE_COMUM,
                   password="joao123", salt=b"j" * 16, iters=50)
    for sub in ("Documentos", "Imagens", "Músicas", "Vídeos",
                "Downloads", "Aplicativos"):
        assert fs.resolve(f"Usuário/maria/{sub}"), sub
    check(True, "modelo pasta propria com as 6 subpastas")
    # maria: arquivo dela + aplicativo dela
    fs.login("maria", "maria123")
    fs.write_file("Usuário/maria/Documentos/segredo.txt", b"s")
    fs.write_file("Usuário/maria/Aplicativos/meu.pia", b"MEU")
    nomes = [e["name"] for e in fs.list_dir("Usuário")]
    check(nomes == ["maria"],
          f"modelo lista Usuário p/ maria so mostra ela: {nomes}")
    nomes = [e["name"] for e in fs.list_dir("/")]
    check("joao" not in nomes and "guard" not in nomes,
          f"modelo raiz p/ comum sem pastas alheias: {nomes}")
    try:
        fs.list_dir("Usuário/joao")
        check(False, "modelo listar pasta alheia devia falhar")
    except FileNotFoundError:
        check(True, "modelo pasta alheia nem lista (nao aparece)")
    # comum nao mexe no sistema nem desinstala fabrica
    for op, fn in [
            ("escrever sistema", lambda: fs.write_file(
                "Sistema/Aplicativos/calculadora.pia", b"X")),
            ("apagar fabrica", lambda: fs.delete(
                "Sistema/Aplicativos/calculadora.pia")),
            ("ler usuarios.db", lambda: fs.read_file(
                p.PiOSFS4.USERS_PATH))]:
        try:
            fn()
            check(False, f"modelo comum devia ser negado: {op}")
        except p.PermError:
            check(True, f"modelo comum negado: {op}")
    # comum desinstala o aplicativo dele
    fs.delete("Usuário/maria/Aplicativos/meu.pia")
    check(fs.resolve("Usuário/maria/Aplicativos/meu.pia") is None,
          "modelo comum desinstala o aplicativo dele")
    # joao nao ve a maria
    fs.login("joao", "joao123")
    nomes = [e["name"] for e in fs.list_dir("Usuário")]
    check(nomes == ["joao"],
          f"modelo lista Usuário p/ joao so mostra ele: {nomes}")
    # admin ve tudo e mexe no sistema
    fs.login("admin1", "admin123")
    nomes = sorted(e["name"] for e in fs.list_dir("Usuário"))
    check("maria" in nomes and "joao" in nomes,
          f"modelo administrador ve todas as pastas: {nomes}")
    check(fs.read_file("Usuário/maria/Documentos/segredo.txt")
          == b"s", "modelo administrador le pasta de comum")
    fs.delete("Sistema/Aplicativos/calculadora.pia")
    check(True, "modelo administrador apaga app de fabrica")
    # imutaveis no modelo: 3 papeis recusados, sistema guarda
    fs.write_file("Sistema/Aplicativos/configuracoes.pia", b"CFG",
                  session=dict(uid=0, role=p.ROLE_GUARD,
                               name="guard"), system=True)
    fs.write_file("Sistema/Configurações/settings.cfg", b"tema=1",
                  session=dict(uid=0, role=p.ROLE_GUARD,
                               name="guard"), system=True)
    for quem, senha in (("guard", "1234"),
                        ("admin1", "admin123"),
                        ("maria", "maria123")):
        fs.login(quem, senha)
        recusados = 0
        for fn in (lambda: fs.delete(
                       "Sistema/Aplicativos/configuracoes.pia"),
                   lambda: fs.delete(
                       "Sistema/Configurações/settings.cfg"),
                   lambda: fs.move(
                       "Sistema/Configurações/settings.cfg",
                       "Sistema/Configurações/x.cfg"),
                   lambda: fs.write_file(
                       "Sistema/Configurações/settings.cfg",
                       b"tema=2")):
            try:
                fn()
            except Exception:
                recusados += 1
        check(recusados == 4,
              f"modelo imutaveis recusados p/ {quem}")
    # excluir usuario apaga a pasta dele
    fs.login("admin1", "admin123")
    fs.delete_user(fs.session, "joao")
    check(fs.resolve("Usuário/joao") is None,
          "modelo excluir usuario apaga a pasta dele")


def main():
    test_asm()
    test_modelo()
    print(f"\n{'TODOS OK' if not FAILS else 'FALHAS: ' + str(FAILS)}")
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(main())
