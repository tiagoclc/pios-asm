# PiOS-ASM v0.11

Sistema operacional bare-metal 100% assembly AArch64 para
Raspberry Pi 3, 4 e 5, com interface moderna estilo macOS.
Desenvolvido por tiagoclc.

**Nada foi testado em hardware real.** Prova: compilação
limpa das três imagens (`make placas`), Unicorn (assembly
real executado no PC), QEMU — Pi 3 em `raspi3b`, Pi 4 em
`raspi4b`, Pi 5 por provar (sem máquina QEMU conhecida e
sem hardware) — e o servidor SSH provado contra o cliente
OpenSSH real no PC, com o servidor a correr em emulação
Unicorn: 35 verificações, execuções completas repetidas,
todas aprovadas. Capturas de todas as interfaces em
`screenshots/`, com a origem no nome do arquivo (QEMU real
ou Unicorn rotulado); nenhuma é foto de hardware.

> **Aviso: gravar a imagem SD apaga todo o cartão.**
> Confirme o dispositivo antes de gravar. Na primeira
> inicialização, entre com **`guard` / `1234`** e troque a
> senha quando o sistema pedir.

## O que mudou

### Servidor SSH-2 completo em assembly

- **Servidor SSH-2 próprio** (`ssh.S`), desligado por
  padrão e ativável em Configurações > SSH, com **porta
  configurável** (padrão 22) e estado real na interface:
  desligado, a aguardar rede, a escutar ou cliente ligado.
  Desligar fecha a sessão ligada; trocar a porta muda a
  escuta de imediato. É preciso rede cabeada com IP.
- **Autenticação só com usuário e senha**, apenas `guard`
  e administradores: sem login por chave do cliente,
  usuários comuns recusados mesmo com a senha certa, senha
  inicial do `guard` por trocar recusada e máximo de 6
  tentativas por ligação. Um cliente de cada vez.
- **Shell interativo com terminal (PTY)**, execução de um
  comando com código de saída, **SFTP v3** (listar, enviar,
  baixar, renomear, apagar, criar pastas, truncar/estender,
  `df`) e **SCP moderno (sobre SFTP) e legado (`scp -O`)**,
  sempre com as permissões do PiOSFS da conta ligada —
  pastas de outros usuários comuns continuam invisíveis.
- **Criptografia**: troca de chaves `curve25519-sha256`,
  chave do anfitrião `ssh-ed25519` gerada uma vez e
  guardada protegida em `/Sistema/SSH/` (a impressão
  digital mantém-se entre reinicializações; confira-a na
  primeira ligação), cifra `aes256-gcm@openssh.com` (ou
  `aes128-gcm@openssh.com`), strict key exchange e rekey
  pedido pelo cliente. Sem compressão.
- **Provado contra o OpenSSH real** (`ssh`, `sftp` e `scp`
  do PC contra o assembly no Unicorn,
  `tools/test_ssh_openssh.py`): `guard` e administrador
  entram; usuário comum e senha errada são recusados;
  shell, execução de comando, PTY, SFTP e SCP moderno e
  legado conferem **byte a byte** nos dois sentidos.
  Assinatura Ed25519 provada contra vetores RFC 8032 em
  `tools/test_ssh_crypto.py`. Guia em `docs/SSH.md`.

### Correções

- Permissões de caminho para usuários comuns em
  `Sistema/...` (a chave do anfitrião SSH fica invisível
  sem partir o resto).
- Desenho da secção Usuários das Configurações (barra
  superior, dock e rótulos completos).
- Raízes de confiança TLS: **120 raízes Mozilla** (a
  geração deixou de misturar autoridades locais do
  sistema que gera o arquivo).

### O resto da v0.10 continua

Cliente TLS 1.3 completo com verificação X.509 contra 120
raízes Mozilla (e-mail seguro nas portas 465/587/993/143/
995 e HTTPS na API `.pia`), H.264 (Constrained Baseline e
subconjunto CAVLC I/P de Main/High, com áudio AAC/MP3
sincronizado no MP4; teto 720p no Pi 3, 4K no Pi 4/Pi 5),
18 aplicativos de fábrica em pacotes `.pia` desinstaláveis
e restauráveis (Configurações imutável, nunca desinstala),
usuários com início de sessão (`guard` e administradores
com os mesmos poderes, pasta de cada usuário invisível
para os outros), 10 fontes livres e instalação de fontes
TTF/OTF próprias, e-mail HTML com anexos e banco único,
AAC-LC completo e MP3 completo na Música, multi-placa
Pi 3/4/5 com firmware por placa, depuração por USB
CDC-ACM no Pi 4/5, Wi-Fi só interface completa com senha
criptografada, inglês opcional, barra superior
translúcida fixa e PiOSFS v4 ligado ao kernel com
journaling e expansão para o cartão inteiro na primeira
inicialização. Detalhe completo no `README.md`.

## Pacotes e hashes

Imagens SD mínimas de **42 MiB** (44.040.192 bytes: FAT32
de 33 MiB + PiOSFS de 8 MiB) que **expandem para o cartão
inteiro** na primeira inicialização, gravadas em cartão de
16/32/64/128 GB. `all` junta os três conjuntos de firmware
e os três kernels no mesmo cartão.

| Pacote | Tamanho | SHA-256 |
|---|---|---|
| `pios-asm-pi3-v0.11-sd.img.xz` | 2.842.092 bytes | `fa0da984a2a52f316ce8935aa74e7b875a512f5b23cf4a4c7a5804a0c1c952cf` |
| `pios-asm-pi4-v0.11-sd.img.xz` | 2.514.720 bytes | `1dad9ac506542e1379a2b492ccc67403e1528fbeaecb8812ca7544f298262ac1` |
| `pios-asm-pi5-v0.11-sd.img.xz` | 1.368.444 bytes | `283f7171a38633147470223d309572c1ae37c912fa47ff5018522ebb20d4a839` |
| `pios-asm-all-v0.11-sd.img.xz` | 3.087.836 bytes | `e2c27e5c39871d2645bc2916e7efcce209a302853e0ed03e16504627da8e805a` |
| `pios-asm-v0.11.zip` | 17.370.921 bytes | `daef63c31f2266b1b412139257d413cb64350c9ec69ed41c923a86acb98c0bb2` |

## Limitações (honesto)

Nada testado em hardware real e Pi 5 por provar por
inteiro. SSH: **um cliente e um canal de sessão de cada
vez**, **envios SFTP/SCP até 2 MiB por arquivo** (downloads
em fluxo, sem esse limite), **sem reencaminhamento de
portas, agente ou X11**, **datas SFTP a zero** (o PiOSFS
não guarda datas) e sem ligações simbólicas; só com rede
cabeada, porque o **Wi-Fi ainda não tem driver** (só
interface completa com senha criptografada). TLS é só
cliente e **sem revogação: sem OCSP nem CRL**, um
certificado revogado mas dentro da validade passa; sem
CT/SCT; AES por tabela S-box com fuga por cache possível
(sem instruções AES no Pi 3); **entropia do Pi 5 fraca**
(jitter e estado misturado, sem endereço de RNG de
hardware confirmado); a validade dos certificados depende
da data/hora (NTP). H.264 sem CABAC, sem fatias B e sem
transformada 8×8; fps reais e som no jack por provar em
hardware (meta: 480p fluido no Pi 3). AAC é AAC-LC
(HE-AAC/SBR/PS fora, com erro claro). Sem preempção nem
proteção de memória completa; Bluetooth por provar em
hardware; Editor/Planilha/Apresentações simples, sem
`.xlsx`/`.pptx` binários. Detalhe e roadmap no README.

## Fila depois da v0.11

**Driver Wi-Fi → navegador → limitações → office grande**,
nesta ordem: driver Wi-Fi SDIO com pilha WPA2/WPA3,
navegador sobre HTTPS, correção faseada das limitações
conhecidas (incluindo revogação OCSP/CRL) e, por fim, a
melhoria grande do Editor, da Planilha e das
Apresentações.

Desenvolvido por tiagoclc.
