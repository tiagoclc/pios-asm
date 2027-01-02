# SSH no PiOS-ASM

Servidor SSH-2 em assembly AArch64, desligado por padrão.
Ative em **Configurações > SSH** e, se quiser, troque a porta
(padrão 22). A alteração aplica-se de imediato: desligar fecha
a sessão ligada; trocar a porta muda a escuta.

## Quem entra

- Só `guard` e administradores, com **usuário e senha**.
- Não há login por chave do cliente (nem RSA nem outra).
- Usuários comuns são recusados, mesmo com a senha certa.
- A senha inicial do `guard` tem de ser trocada na interface
  antes de servir para SSH.
- Máximo de 6 tentativas por ligação; um cliente de cada vez.

Na primeira ligação o cliente mostra a impressão digital da
chave do anfitrião (Ed25519, gerada uma vez e guardada em
`/Sistema/SSH/ssh_host_ed25519_key`, protegida de leitura por
usuários comuns e de apagar/renomear/mover). Confira-a antes
de aceitar; se mudar sem motivo, não entre.

## O que funciona

```sh
ssh guard@<ip-do-pi>
ssh guard@<ip-do-pi> ls
sftp guard@<ip-do-pi>
scp arquivo guard@<ip-do-pi>:
scp guard@<ip-do-pi>:arquivo .
```

- Shell interativo com terminal (pty) e comandos: `help`,
  `whoami`, `hostname`, `pwd`, `cd`, `ls [-l]`, `cat`, `echo`,
  `mkdir`, `rm`, `rmdir`, `cp`, `mv`, `touch`, `write`, `df`,
  `stat`, `id`, `env`, `date`, `uptime`, `uname`, `clear`,
  `true`, `false`, `exit`. Caminhos relativos à pasta atual;
  `~` é a pasta do usuário. Aspas simples/duplas funcionam.
- Execução de um comando (`ssh guard@<ip> ls`) com código de
  saída.
- SFTP v3: listar, enviar, baixar, renomear, apagar, criar
  pastas, truncar/estender e `df` (statvfs).
- SCP moderno (sobre SFTP) e SCP legado (`scp -O`), um arquivo
  de cada vez; pastas recursivas legadas são limitadas.
- As permissões são as do PiOSFS para a conta ligada: pastas
  de outros usuários comuns continuam invisíveis.

## Criptografia

- Troca de chaves `curve25519-sha256`, chave do anfitrião
  `ssh-ed25519`, cifra `aes256-gcm@openssh.com` (ou
  `aes128-gcm@openssh.com`), sem compressão.
- Strict key exchange quando o cliente o anuncia; nova troca
  de chaves (rekey) pedida pelo cliente é aceite.
- Sem reencaminhamento de portas, agente ou X11.

## Limites

- Um cliente e um canal de sessão de cada vez.
- Envios SFTP/SCP até 2 MiB por arquivo (o PiOSFS grava o
  arquivo inteiro); downloads em fluxo, sem esse limite.
- O PiOSFS não guarda datas: o SFTP mostra datas a zero.
- Sem ligações simbólicas no PiOSFS: `ln -s` por SFTP falha.
- É preciso rede cabeada com IP; o driver Wi-Fi ainda não
  existe. Nas placas sem Ethernet provada, o SSH só é
  alcançável quando a rede dessa placa funcionar.
- Nada foi testado num Raspberry Pi real: a prova é contra o
  cliente OpenSSH no PC, com o servidor a correr em emulação.

Desenvolvido por tiagoclc.
