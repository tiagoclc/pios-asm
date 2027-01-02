# PiOS-ASM v0.10

Sistema operacional bare-metal 100% assembly AArch64 para
Raspberry Pi 3, 4 e 5, com interface moderna estilo macOS.
Desenvolvido por tiagoclc.

**Nada foi testado em hardware real.** Prova: compilação
limpa das três imagens (`make placas`), Unicorn (assembly
real executado no PC), QEMU — Pi 3 em `raspi3b`, Pi 4 em
`raspi4b`, Pi 5 por provar (sem máquina QEMU conhecida e
sem hardware) — e handshakes TLS reais contra
`openssl s_server` local a partir do assembly no Unicorn.
Capturas de todas as interfaces em `screenshots/`, com a
origem no nome do arquivo (QEMU real ou Unicorn rotulado);
nenhuma é foto de hardware.

> **Aviso: gravar a imagem SD apaga todo o cartão.**
> Confirme o dispositivo antes de gravar. Na primeira
> inicialização, entre com **`guard` / `1234`** e troque a
> senha quando o sistema pedir.

## O que mudou

### TLS 1.3 completo em assembly

- **Cliente TLS 1.3 próprio** (`tls.S`): as três suites
  (ChaCha20-Poly1305-SHA256, AES-128-GCM-SHA256,
  AES-256-GCM-SHA384), grupos X25519 e secp256r1 com
  HelloRetryRequest, SNI, ALPN, registos AEAD, KeyUpdate,
  alertas e `close_notify` limpo. Sem PSK, sem 0-RTT, sem
  retoma de sessão e sem certificado de cliente.
- **Primitivas próprias** (`tls_crypto.S`, ao lado de
  `crypto.S`): SHA-256/384/512, HMAC/HKDF, AES-128/256-GCM,
  P-256/P-384 (ECDH e verificação ECDSA), RSA PKCS#1 v1.5 e
  PSS só para verificação (2048–4096 bits) e Ed25519 —
  provadas contra vetores NIST/RFC e referências
  independentes (`tools/test_tls_crypto.py`).
- **Verificação X.509 a sério** (`tls_x509.S`): parser DER
  defensivo e cadeia até uma das **121 raízes Mozilla**
  embutidas em `tls_roots.inc` (geradas do pacote
  `ca-certificates` por `tools/make_tls_roots.py`; a
  seleção da Mozilla é MPL-2.0 e os certificados são dados
  públicos das autoridades). Validade com a data/hora do
  sistema, nome do servidor no SAN (wildcard só de um
  rótulo), basicConstraints/pathLen, EKU/KU e assinaturas
  RSA/ECDSA/Ed25519 com SHA-256/384/512. Certificado
  expirado, ainda não válido, com nome errado ou fora da
  loja de raízes é **recusado com erro claro** — nunca
  aceite em silêncio, nunca refeito em texto simples. Sem
  data/hora acertada (NTP) a ligação segura falha fechada,
  porque sem relógio não há verificação de validade.
  Cadeias boas e más geradas com openssl em
  `tools/test_tls_x509.py`; handshakes contra
  `openssl s_server` em `tools/test_tls.py` e um teste
  fim-a-fim com TLS, X.509 e criptografia reais — cadeia
  raiz→intermédio→folha EC e RSA, as três suites, ALPN
  `http/1.1` e vazio, e negativos de nome, validade e
  confiança — em `tools/test_tls_e2e.py`.
- **E-mail seguro**: 465 SMTPS e 993 IMAPS com TLS desde o
  início, 587 e 143 com STARTTLS obrigatório antes de
  autenticação/dados/login, 995 POP3S. Se o TLS ou o
  certificado falharem, a sessão termina com erro claro e
  a senha nunca sai em texto simples; o e-mail não oferece
  ALPN (nada de `http/1.1` para servidores de correio).
  Portas simples (25/110/…) ficam para servidor
  local/de teste. Sem OAuth2 — provedores que o exigem
  precisam de senha de aplicativo quando a oferecem.
- **HTTPS na API `.pia`**: `rede_http_get` aceita
  `https://` (443 por padrão, ALPN `http/1.1` reposto,
  verificação contra o nome do servidor) com erros
  próprios -29 validade, -30 nome, -31 confiança, -32
  falha TLS e -33 data/hora por acertar, no SDK em
  assembly, C (`sdk/pios.h`) e Rust (`sdk/pios.rs`); o
  antigo -21 já não é devolvido. Imagens `https:` no HTML
  do e-mail usam o mesmo caminho. Integração provada em
  `tools/test_tls_integracao.py`.
- O teto H.264 por placa fica como na v0.9: Pi 3 até
  1280×720, Pi 4/Pi 5 até 3840×2160, com erro claro acima
  do teto.

### O resto da v0.9 continua

H.264 (Constrained Baseline e subconjunto CAVLC I/P de
Main/High, com áudio AAC/MP3 sincronizado no MP4), 18
aplicativos de fábrica em pacotes `.pia` desinstaláveis e
restauráveis (Configurações imutável, nunca desinstala),
usuários com início de sessão (`guard` e administradores
com os mesmos poderes, pasta de cada usuário invisível
para os outros), 10 fontes livres e instalação de fontes
TTF/OTF próprias, e-mail HTML com anexos e banco único,
AAC-LC completo e MP3 completo na Música, multi-placa
Pi 3/4/5 com firmware por placa, depuração por USB
CDC-ACM no Pi 4/5, SSH só preferências (nenhum servidor
escuta), Wi-Fi só interface completa com senha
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
| `pios-asm-pi3-v0.10-sd.img.xz` | 2.783.456 bytes | `5532a10aca4fe06f4047749893bb968556478708725d7ed3e92dca1a4c101290` |
| `pios-asm-pi4-v0.10-sd.img.xz` | 2.456.344 bytes | `4d9b3e39bd43f6199a0569ee5a70cecd7249a3bfe92122f8f434936b6235f4f0` |
| `pios-asm-pi5-v0.10-sd.img.xz` | 1.312.472 bytes | `f4ea4a9588cab7c5f0a1db49612ec805563788d973878c4017dc560568acc5e4` |
| `pios-asm-all-v0.10-sd.img.xz` | 3.031.260 bytes | `3af4502bf4c5861e61031fd097dcfb7c3d9d63be360e626dbb354c2042ce5888` |
| `pios-asm-v0.10.zip` | 17.245.900 bytes | `823bdb73147016eb296e8d0f488ef24ec5d50deeeeb711136dcc7012e1f13e07` |

## Limitações (honesto)

Nada testado em hardware real e Pi 5 por provar por
inteiro. TLS é só cliente e **sem revogação: sem OCSP nem
CRL**, um certificado revogado mas dentro da validade
passa; sem CT/SCT; AES por tabela S-box com fuga por
cache possível (sem instruções AES no Pi 3); **entropia
do Pi 5 fraca** (jitter e estado misturado, sem endereço
de RNG de hardware confirmado); a validade dos
certificados depende da data/hora (NTP). SSH é só
seção/preferências sem servidor, Wi-Fi só interface
completa sem driver. H.264 sem CABAC, sem fatias B e sem
transformada 8×8; fps reais e som no jack por provar em
hardware (meta: 480p fluido no Pi 3). AAC é AAC-LC
(HE-AAC/SBR/PS fora, com erro claro). Sem preempção nem
proteção de memória completa; Bluetooth por provar em
hardware; Editor/Planilha/Apresentações simples, sem
`.xlsx`/`.pptx` binários. Detalhe e roadmap no README.

## Fila depois da v0.10

**SSH com senha → driver Wi-Fi → navegador → limitações →
office grande**, nesta ordem: servidor SSH com
autenticação por usuário e senha do `guard` e dos
administradores, driver Wi-Fi SDIO, navegador sobre
HTTPS, correção faseada das limitações conhecidas
(incluindo revogação OCSP/CRL) e, por fim, a melhoria
grande do Editor, da Planilha e das Apresentações.

Desenvolvido por tiagoclc.
