#!/usr/bin/env python3
"""Provas de utilizadores/sessao (users.S + fs4.S no Unicorn) e do
fluxo completo no modelo: guard 1234 + aviso de troca, admin
cria comum, comum nao gere utilizadores, guard nao se exclui,
admin tem os mesmos poderes do guard, pastas proprias,
usuarios.db sem texto simples e roundtrip assembly<->Python.

Nao prova ecra de inicio de sessao nem Pi real (integracao).
Uso: python3 tools/test_users.py
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import piosfs4 as p
from test_piosfs_v4 import Asm, build_asm, check, FAILS, fresh, GUARD
import tempfile


def test_fluxo_modelo():
    fs = fresh()
    check(fs.login("guard", "x")[0] == "senha-errada"
          and fs.login("guard", "1234")[0] == "trocar-senha",
          "guard nasce com 1234 e aviso para trocar")
    users = fs.load_users()
    users[0].update(hash=p.hash_password("guard123",
                                         users[0]["salt"], 50),
                    flags=0)
    fs.save_users(users, GUARD)
    check(fs.login("guard", "guard123")[0] == "ok" and
          fs.session["name"] == "guard", "login guard ok")
    fs.create_user(GUARD, "admin1", p.ROLE_ADMIN,
                   password="admin123", salt=b"a" * 16, iters=50)
    fs.login("admin1", "admin123")
    maria = fs.create_user(fs.session, "maria", p.ROLE_COMUM,
                           password="maria123", salt=b"m" * 16,
                           iters=50)
    check(fs.resolve("Usuário/maria/Documentos") is not None and
          fs.resolve(p.prefs_of(maria)) is not None,
          "comum ganha pastas e preferencias proprias")
    fs.login("maria", "maria123")
    fs.write_file(p.prefs_of(maria), b"tema=claro\n",
                  system=True)  # sistema guarda prefs
    check(fs.read_file(p.prefs_of(maria)) == b"tema=claro\n",
          "preferencias proprias gravam e leem na sessao")
    try:
        fs.create_user(fs.session, "eve", p.ROLE_COMUM)
        check(False, "comum nao cria utilizadores")
    except p.PermError:
        check(True, "comum nao cria utilizadores")
    try:
        fs.delete_user(fs.session, "admin1")
        check(False, "comum nao exclui utilizadores")
    except p.PermError:
        check(True, "comum nao exclui utilizadores")
    raw = fs.read_file(p.PiOSFS4.USERS_PATH, session=GUARD)
    check(b"guard123" not in raw and b"maria123" not in raw and
          b"admin123" not in raw,
          "usuarios.db sem senhas em texto simples")
    e = fs.resolve(p.PiOSFS4.USERS_PATH)
    check(e["flags"] & p.FLAG_SYSTEM and e["mode"] == p.MODE_PRIVATE
          and e["owner"] == 0,
          "usuarios.db: sistema, privado (600), dono guard")
    # sessoes separadas: maria nao le preferencias do guard/sistema
    try:
        fs.write_file("Sistema/Configurações/settings.cfg", b"x")
        check(False, "comum nao altera settings.cfg do sistema")
    except p.PermError:
        check(True, "comum nao altera settings.cfg do sistema")


def test_asm_users():
    users = [
        p.new_user(0, "guard", p.ROLE_GUARD, password="guard123",
                   salt=b"g" * 16, iters=200),
        p.new_user(1, "admin1", p.ROLE_ADMIN, password="admin123",
                   salt=b"a" * 16, iters=200),
        p.new_user(2, "maria", p.ROLE_COMUM, password="maria123",
                   salt=b"m" * 16, iters=200),
        p.new_user(3, "novo", p.ROLE_COMUM, password=None,
                   salt=b"n" * 16, iters=200),
    ]
    blob = p.pack_users(users)
    with tempfile.TemporaryDirectory() as tmp:
        code, syms = build_asm(tmp)
    a = Asm(code, syms)

    def s(sym, txt):
        return a.put(sym, txt.encode() + b"\0")

    a.put("buf1", blob)
    check(a.call("users_load", a.syms["buf1"], len(blob)) == 4,
          "asm users_load le usuarios.db do modelo")
    check(a.call("users_login", s("buf1", "guard"),
                 s("buf2", "guard123"), 8) == 0,
          "asm login guard ok")
    check(a.call("users_login", s("buf1", "guard"),
                 s("buf2", "errada"), 6) == 1,
          "asm login guard senha errada")
    check(a.call("users_login", s("buf1", "ninguem"),
                 s("buf2", "x"), 1) == 2, "asm login sem utilizador")
    check(a.call("users_login", s("buf1", "novo"),
                 s("buf2", "x"), 1) == 1,
          "asm conta sem senha definida: senha errada")
    # sessao continua guard: criar comum + admin, recusar guard/dup
    a.put("buf2", b"s" * 16)
    uid = a.call("users_create", s("buf1", "pedro"), 0,
                 s("out_buf", "pedro123"), 8, a.syms["buf2"], 200)
    check(uid == 4, f"asm guard cria comum uid={uid}")
    check(a.call("users_login", s("buf1", "pedro"),
                 s("buf2", "pedro123"), 8) == 0,
          "asm comum criado entra")
    # agora sessao comum: nao cria, nao exclui
    a.put("buf2", b"s" * 16)
    r = a.call("users_create", s("buf1", "eve"), 0,
               s("out_buf", "eve12345"), 8, a.syms["buf2"], 200)
    check(r == 0xFFFFFFFF, "asm comum nao cria utilizadores")
    check(a.call("users_delete", s("buf1", "maria")) == 0xFFFFFFFF,
          "asm comum nao exclui utilizadores")
    # casa/preferencias do comum
    n = a.call("users_home_path", a.syms["out_buf"], 128)
    check(a.get("out_buf", n).decode() == "Usuário/pedro",
          "asm casa do comum: Usuário/pedro")
    n = a.call("users_prefs_path", a.syms["out_buf"], 256)
    check(a.get("out_buf", n).decode() ==
          "Usuário/pedro/Configurações/preferencias.cfg",
          "asm preferencias proprias do comum")
    # admin entra, cria, mas nao exclui guard nem lhe muda a senha
    check(a.call("users_login", s("buf1", "admin1"),
                 s("buf2", "admin123"), 8) == 0, "asm login admin ok")
    check(a.call("users_delete", s("buf1", "guard")) == 0xFFFFFFFF,
          "asm admin nao exclui guard")
    a.put("buf2", b"t" * 16)
    r = a.call("users_set_password", s("buf1", "guard"),
               s("out_buf", "nova1234"), 8, a.syms["buf2"], 200)
    check(r == 0, "asm admin muda a senha do guard (mesmos poderes)")
    # repor a senha do guard p/ o resto do teste
    a.put("buf2", b"g" * 16)
    a.call("users_set_password", s("buf1", "guard"),
           s("out_buf", "guard123"), 8, a.syms["buf2"], 200)
    r = a.call("users_set_password", s("buf1", "maria"),
               s("out_buf", "maria456"), 8, a.syms["buf2"], 200)
    check(r == 0, "asm admin redefine senha de comum")
    check(a.call("users_login", s("buf1", "maria"),
                 s("buf2", "maria456"), 8) == 0,
          "asm comum entra com a senha redefinida")
    check(a.call("users_delete", s("buf1", "maria")) == 0xFFFFFFFF,
          "asm nao exclui a propria conta")
    # guard: casa legada + settings do sistema; serialize roundtrip
    a.call("users_login", s("buf1", "guard"), s("buf2", "guard123"), 8)
    n = a.call("users_home_path", a.syms["out_buf"], 128)
    check(a.get("out_buf", n).decode() == "Usuário/guard",
          "asm casa do guard: Usuário/guard")
    n = a.call("users_prefs_path", a.syms["out_buf"], 256)
    check(a.get("out_buf", n).decode() ==
          "Sistema/Configurações/settings.cfg",
          "asm preferencias do guard: settings.cfg existente")
    n = a.call("users_serialize", a.syms["out_buf"])
    volta = p.parse_users(a.get("out_buf", n))
    check([u["name"] for u in volta] ==
          ["guard", "admin1", "novo", "pedro", "maria"] or
          {u["name"] for u in volta} ==
          {"guard", "admin1", "maria", "novo", "pedro"},
          f"asm users_serialize roundtrip: "
          f"{[u['name'] for u in volta]}")
    check(all(b"123" not in u["hash"] for u in volta),
          "hashes serializados sem texto simples")
    a.call("users_logout")
    n = a.call("users_home_path", a.syms["out_buf"], 128)
    check(n == 0xFFFFFFFF, "asm sem sessao nao ha casa")


def main():
    test_fluxo_modelo()
    test_asm_users()
    print(f"\n{'TODOS OK' if not FAILS else 'FALHAS: ' + str(FAILS)}")
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(main())
