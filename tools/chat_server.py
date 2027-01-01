#!/usr/bin/env python3
"""Servidor de chat LAN para a app Mensagens (12) do PiOS-ASM.

Protocolo de linhas de texto (TCP, porta 7777 por omissao):
  cliente -> "NICK <nick>\\n" ao ligar; depois cada linha e
             uma mensagem (max. ~120 carateres uteis no Pi)
  servidor -> difunde "<nick>: <texto>\\n" a todos os ligados
             (inclui o remetente) e avisos "* ...\\n" de
             entrada/saida.

Uso no PC da mesma rede do Pi (cabo LAN):
  python3 tools/chat_server.py [porta]
Depois, no Pi: app Mensagens -> Config -> Chat IP = IP deste
PC, Chat porta = 7777, Guardar -> Ligar. Outros clientes:
qualquer telnet/nc para a mesma porta tambem entra (manda
"NICK nome" primeiro).

Sem autenticacao nem cifragem: rede local de confianca.
"""
import socket
import sys
import threading

clients = {}          # socket -> nick
lock = threading.Lock()


def broadcast(line: str) -> None:
    data = (line + "\n").encode("utf-8", "replace")
    with lock:
        targets = list(clients.keys())
    for c in targets:
        try:
            c.sendall(data)
        except OSError:
            drop(c)


def drop(conn: socket.socket) -> None:
    with lock:
        nick = clients.pop(conn, None)
    try:
        conn.close()
    except OSError:
        pass
    if nick:
        broadcast(f"* {nick} saiu")
        print(f"- {nick} saiu ({len(clients)} ligados)")


def handle(conn: socket.socket, addr) -> None:
    nick = None
    buf = b""
    try:
        while True:
            chunk = conn.recv(4096)
            if not chunk:
                break
            buf += chunk
            while b"\n" in buf:
                raw, buf = buf.split(b"\n", 1)
                line = raw.decode("utf-8", "replace").strip("\r").strip()
                if not line:
                    continue
                if nick is None:
                    if line.upper().startswith("NICK "):
                        nick = line[5:].strip()[:24] or "anon"
                    else:
                        nick = "anon"
                        # primeira linha ja e mensagem: tratar abaixo
                        with lock:
                            clients[conn] = nick
                        broadcast(f"* {nick} entrou")
                        broadcast(f"{nick}: {line}")
                        continue
                    with lock:
                        clients[conn] = nick
                    broadcast(f"* {nick} entrou")
                    print(f"+ {nick} de {addr[0]} ({len(clients)} ligados)")
                else:
                    broadcast(f"{nick}: {line}")
    except OSError:
        pass
    finally:
        drop(conn)


def main() -> None:
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 7777
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", port))
    srv.listen(16)
    print(f"Chat PiOS-ASM a escutar em 0.0.0.0:{port} (Ctrl-C para parar)")
    try:
        while True:
            conn, addr = srv.accept()
            threading.Thread(target=handle, args=(conn, addr),
                             daemon=True).start()
    except KeyboardInterrupt:
        print("\nA parar.")


if __name__ == "__main__":
    main()
