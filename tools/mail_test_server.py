#!/usr/bin/env python3
"""Servidor SMTP+POP3 minimo de TESTE para a app Email (11).

Sem TLS, sem autenticacao a serio (aceita qualquer
utilizador/senha), caixa em memoria com mensagens de
exemplo (texto, HTML multipart/alternative e anexo
multipart/mixed). Desenvolvido por tiagoclc. Serve para exercitar o Pi na rede local; NAO e um
servidor de email para uso real nem deve ficar exposto.

Uso:
  python3 tools/mail_test_server.py [smtp_porta] [pop3_porta]
  (omissoes: 2525 e 8110, sem privilegios)

No Pi: app Email -> Config:
  SMTP IP = IP deste PC, SMTP porta = 2525
  POP3 IP = IP deste PC, POP3 porta = 8110
  Utilizador = eu@teste.local, Senha = qualquer
  De = eu@teste.local
Guardar -> Receber (ve as mensagens) / Escrever -> Enviar
(a mensagem enviada entra na caixa e aparece no Receber).

SMTP: HELO, MAIL FROM, RCPT TO, DATA, QUIT (respostas
220/250/354). POP3: USER, PASS, STAT, RETR, TOP, DELE, QUIT.
"""
import base64
import socket
import sys
import threading


def _b64(data):
    if isinstance(data, str):
        data = data.encode()
    return base64.encodebytes(data).decode().replace("\n", "\r\n")


_HTML = ("<html><body><h1>Boletim HTML</h1>"
         "<p>Mensagem <b>rica</b> do servidor de teste, "
         "com <a href=\"https://exemplo.pt/paglev\">link</a>.</p>"
         "<ul><li>listas</li><li>tabelas</li></ul>"
         "<table><tr><th>Produto</th><th>Preco</th></tr>"
         "<tr><td>Cafe</td><td>0,70</td></tr></table>"
         "</body></html>")
_TEXTO = "Boletim HTML (versao texto do servidor de teste).\r\n"

MAILBOX = [
    ("From: servidor@teste.local\r\n"
     "To: eu@teste.local\r\n"
     "Subject: Bem-vindo ao Email do PiOS-ASM\r\n"
     "\r\n"
     "Ola! Esta mensagem veio do servidor de teste\r\n"
     "tools/mail_test_server.py, por POP3 sem TLS,\r\n"
     "sobre o TCP em assembly do Pi.\r\n"
     ".\r\n"),
    ("From: servidor@teste.local\r\n"
     "To: eu@teste.local\r\n"
     "Subject: Segunda mensagem de teste\r\n"
     "\r\n"
     "Prime Escrever, envia uma mensagem, e depois\r\n"
     "Receber: ela aparece aqui na lista.\r\n"
     "..linha comecada por ponto (dot-stuffing)\r\n"
     ".\r\n"),
    ("From: servidor@teste.local\r\n"
     "To: eu@teste.local\r\n"
     "Subject: Boletim HTML de teste\r\n"
     "Message-ID: <html-teste@pios.local>\r\n"
     "MIME-Version: 1.0\r\n"
     "Content-Type: multipart/alternative; "
     "boundary=\"ALT-TESTE\"\r\n"
     "\r\n"
     "--ALT-TESTE\r\n"
     "Content-Type: text/plain; charset=utf-8\r\n"
     "Content-Transfer-Encoding: base64\r\n"
     "\r\n" + _b64(_TEXTO) +
     "--ALT-TESTE\r\n"
     "Content-Type: text/html; charset=utf-8\r\n"
     "Content-Transfer-Encoding: base64\r\n"
     "\r\n" + _b64(_HTML) +
     "--ALT-TESTE--\r\n"
     ".\r\n"),
    ("From: servidor@teste.local\r\n"
     "To: eu@teste.local\r\n"
     "Subject: Mensagem com anexo de teste\r\n"
     "Message-ID: <anexo-teste@pios.local>\r\n"
     "MIME-Version: 1.0\r\n"
     "Content-Type: multipart/mixed; "
     "boundary=\"MIX-TESTE\"\r\n"
     "\r\n"
     "--MIX-TESTE\r\n"
     "Content-Type: text/plain; charset=utf-8\r\n"
     "\r\n"
     "Segue o relatorio em anexo (guardar vai para "
     "Downloads).\r\n"
     "--MIX-TESTE\r\n"
     "Content-Type: text/plain; name=\"relatorio.txt\"\r\n"
     "Content-Transfer-Encoding: base64\r\n"
     "Content-Disposition: attachment; "
     "filename=\"relatorio.txt\"\r\n"
     "\r\n" + _b64("Relatorio de teste: 42 unidades.\n") +
     "--MIX-TESTE--\r\n"
     ".\r\n"),
]
lock = threading.Lock()


def send(conn, line):
    conn.sendall((line + "\r\n").encode())


def read_line(conn, buf):
    while b"\n" not in buf:
        chunk = conn.recv(4096)
        if not chunk:
            return None, buf
        buf += chunk
    raw, buf = buf.split(b"\n", 1)
    return raw.decode("utf-8", "replace").strip("\r"), buf


def handle_smtp(conn, addr):
    print(f"SMTP: ligacao de {addr[0]}")
    buf = b""
    mail_from = rcpt = None
    try:
        send(conn, "220 teste.local SMTP de teste PiOS-ASM")
        while True:
            line, buf = read_line(conn, buf)
            if line is None:
                break
            up = line.upper()
            if up.startswith(("HELO", "EHLO")):
                send(conn, "250 teste.local")
            elif up.startswith("MAIL FROM:"):
                mail_from = line[10:].strip()
                send(conn, "250 OK")
            elif up.startswith("RCPT TO:"):
                rcpt = line[8:].strip()
                send(conn, "250 OK")
            elif up == "DATA":
                if not mail_from or not rcpt:
                    send(conn, "503 MAIL/RCPT primeiro")
                    continue
                send(conn, "354 Termina com <CRLF>.<CRLF>")
                body = []
                while True:
                    line, buf = read_line(conn, buf)
                    if line is None or line == ".":
                        break
                    body.append(line)
                msg = "\r\n".join(body) + "\r\n.\r\n"
                with lock:
                    MAILBOX.append(msg)
                print(f"SMTP: mensagem guardada ({len(body)} linhas), "
                      f"caixa com {len(MAILBOX)}")
                send(conn, "250 OK mensagem aceite")
                mail_from = rcpt = None
            elif up == "QUIT":
                send(conn, "221 Adeus")
                break
            elif up in ("RSET", "NOOP"):
                send(conn, "250 OK")
            else:
                send(conn, "502 comando nao suportado")
    except OSError:
        pass
    finally:
        conn.close()


def handle_pop3(conn, addr):
    print(f"POP3: ligacao de {addr[0]}")
    buf = b""
    authed = False
    try:
        send(conn, "+OK POP3 de teste PiOS-ASM")
        while True:
            line, buf = read_line(conn, buf)
            if line is None:
                break
            parts = line.split(" ", 1)
            cmd = parts[0].upper()
            arg = parts[1] if len(parts) > 1 else ""
            if cmd == "USER":
                send(conn, "+OK utilizador aceite")
            elif cmd == "PASS":
                authed = True
                send(conn, "+OK caixa aberta")
            elif not authed:
                send(conn, "-ERR USER/PASS primeiro")
            elif cmd == "STAT":
                with lock:
                    total = sum(len(m) for m in MAILBOX)
                    send(conn, f"+OK {len(MAILBOX)} {total}")
            elif cmd in ("RETR", "TOP"):
                try:
                    idx = int(arg.split()[0]) - 1
                except (ValueError, IndexError):
                    send(conn, "-ERR numero invalido")
                    continue
                with lock:
                    if not (0 <= idx < len(MAILBOX)):
                        send(conn, "-ERR mensagem nao existe")
                        continue
                    msg = MAILBOX[idx]
                send(conn, f"+OK {len(msg)} bytes")
                # msg ja termina com ".\r\n"
                conn.sendall(msg.encode())
            elif cmd == "DELE":
                send(conn, "+OK marcada (teste: nao apaga)")
            elif cmd == "QUIT":
                send(conn, "+OK adeus")
                break
            else:
                send(conn, "-ERR comando nao suportado")
    except OSError:
        pass
    finally:
        conn.close()


def serve(port, handler, name):
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", port))
    srv.listen(8)
    print(f"{name} de teste a escutar em 0.0.0.0:{port}")
    while True:
        conn, addr = srv.accept()
        threading.Thread(target=handler, args=(conn, addr),
                         daemon=True).start()


def main():
    smtp_port = int(sys.argv[1]) if len(sys.argv) > 1 else 2525
    pop_port = int(sys.argv[2]) if len(sys.argv) > 2 else 8110
    threading.Thread(target=serve, args=(smtp_port, handle_smtp, "SMTP"),
                     daemon=True).start()
    print("Ctrl-C para parar. Caixa em memoria, sem TLS.")
    try:
        serve(pop_port, handle_pop3, "POP3")
    except KeyboardInterrupt:
        print("\nA parar.")


if __name__ == "__main__":
    main()
