# Plano TLS + Navegador do PiOS-ASM

Documento de planejamento da fase **TLS → navegador** da fila do PiOS-ASM.
Meta declarada: HTML, CSS e JavaScript completos, funcionando perfeitamente,
com motor próprio em assembly AArch64, construído por fases provadas com
testes. "Perfeito" é a meta da fila, não promessa de uma versão só: cada
lançamento diz o que já passa nos testes e o que ainda falta.

Créditos: Desenvolvido por tiagoclc.

## 1. O que os projetos abertos ensinam (e as licenças)

Estudamos os projetos para entender **como cada peça se faz** e reaproveitar
ideias e arquitetura. Código de terceiros só entra no PiOS se a licença for
compatível e com a licença incluída no repositório; a regra do projeto é
implementação própria em assembly.

| Projeto | O que é | Licença | O que aprendemos com ele |
|---|---|---|---|
| [Ladybird](https://github.com/LadybirdBrowser/ladybird/) | Navegador independente, motor LibWeb + LibJS, nascido no SerenityOS | BSD-2-Clause | É a prova de que um motor novo, guiado pelas especificações, é viável. Arquitetura em bibliotecas separadas (LibWeb, LibJS, LibTLS, LibHTTP, LibCrypto) é o modelo de divisão em fases. Estado alpha: mesmo com equipe grande, compatibilidade total leva anos — calibra a nossa expectativa por fases. |
| Servo | Motor experimental em Rust, paralelo | MPL-2.0 | Separação layout/script, Stylo (CSS) como componente próprio. MPL é copyleft por arquivo: ideias sim, copiar código obriga a manter MPL nos arquivos derivados. |
| [NetSurf](https://www.netsurf-browser.org/) | Navegador compacto em C, motor próprio, feito para máquinas fracas | GPL-2.0 (bibliotecas de apoio em MIT, ex.: parser HTML Hubbub) | O mais próximo do nosso alvo de hardware: mostra o tamanho mínimo de um navegador gráfico utilizável e a divisão em bibliotecas pequenas (HTML, CSS, DOM). GPL-2.0 é incompatível com copiar código para o PiOS sem relicenciar; serve de referência de arquitetura e de escopo. |
| [QuickJS](https://bellard.org/quickjs/) / [quickjs-ng](https://github.com/quickjs-ng/quickjs) | Motor JavaScript pequeno e embutível, ECMAScript moderno | MIT | Referência de tamanho e de desenho de um interpretador JS completo (parser, bytecode, GC) que cabe num sistema pequeno. MIT permitiria reaproveitar, mas a regra do PiOS é assembly próprio: serve de mapa do que um JS completo precisa. |
| [BearSSL](https://www.bearssl.org/) | TLS em C para sistemas embutidos, sem alocação dinâmica, tempo constante | MIT | Modelo de TLS pequeno e correto: máquina de estados, criptografia em tempo constante, validação X.509 mínima. Atenção: o BearSSL clássico cobre TLS 1.0–1.2, **não** TLS 1.3 — para o 1.3 seguimos a RFC 8446 diretamente. |
| web-platform-tests (WPT) | Suíte oficial de testes da plataforma web (HTML, CSS, DOM, fetch…) | BSD-3-Clause | É a régua de "funciona perfeitamente": subconjuntos do WPT rodando no PiOS medem o progresso fase a fase, com números públicos no README. |
| Test262 | Suíte oficial de conformidade ECMAScript | BSD-3-Clause | A régua equivalente para o JavaScript. |
| Raízes Mozilla/CCADB | Lista de autoridades certificadoras confiáveis | Dados MPL-2.0 | Fonte da loja de raízes para validar certificados de verdade; incluir com a licença e atualizar a cada lançamento. |

Lição geral: ninguém escreve um navegador "de uma vez". Ladybird, Servo e
NetSurf dividem em bibliotecas com fronteiras claras e medem progresso com
WPT/Test262. O PiOS faz o mesmo, em assembly, reaproveitando o que já tem:
rede TCP/DNS/HTTP, fontes TTF/OTF, decodificadores de imagem, widgets e
janelas do sistema, e o motor HTML que nasce no aplicativo de e-mail.

## 2. Fase TLS (antes do navegador)

**Estado: entregue na v0.10** — cliente TLS 1.3 em assembly
(`tls.S`/`tls_crypto.S`/`tls_x509.S`, 120 raízes Mozilla em
`tls_roots.inc`), e-mail seguro (465/587 STARTTLS, 993/143
STARTTLS, 995) e HTTPS na API `.pia` com erros -29 a -33.
Não entraram: PSK/retoma/0-RTT, TLS 1.2 de reserva nem
pós-quântico híbrido; sem revogação OCSP/CRL (limite dito no
README). Provas: `tools/test_tls_crypto.py`,
`tools/test_tls_x509.py`, `tools/test_tls.py`,
`tools/test_tls_integracao.py` e o fim-a-fim real
`tools/test_tls_e2e.py` contra `openssl s_server`. O texto
abaixo fica como o plano original da fase.

Sem TLS não há web moderna: quase tudo é HTTPS, e o e-mail também ganha
(SMTPS/IMAPS). Ordem dentro da fase, cada item com teste próprio:

### 2.1 Primitivas criptográficas em assembly

1. **SHA-256 e SHA-384** — base de tudo (HKDF, assinaturas, transcript).
   Teste: vetores oficiais NIST.
2. **HMAC + HKDF** (RFC 5869) — o escalonamento de chaves do TLS 1.3 é
   HKDF puro. Teste: vetores da RFC.
3. **ChaCha20-Poly1305** (RFC 8439) — AEAD rápido sem instruções AES;
   no Pi 3 tende a ganhar do AES por software. Teste: vetores da RFC.
4. **AES-128/256-GCM** — suite obrigatória do TLS 1.3
   (`TLS_AES_128_GCM_SHA256` é mandatory-to-implement). Verificar se o
   Cortex-A53 do Pi 3 expõe as extensões de criptografia ARM (AES/SHA);
   se expuser, usar; se não, implementação por software em tempo
   constante. Teste: vetores NIST GCM.
5. **X25519** (RFC 7748) — troca de chaves ECDHE padrão. Teste: vetores
   da RFC.
6. **P-256 (secp256r1)** — ECDHE obrigatório e verificação ECDSA dos
   certificados. Teste: vetores NIST.
7. **RSA verify (PKCS#1 v1.5 e PSS)** — a maioria dos certificados ainda
   é RSA; só verificação, sem chave privada. Aritmética de inteiros
   grandes (2048–4096 bits) em tempo constante. Teste: vetores oficiais.
8. **ECDSA P-256/P-384 verify** e **Ed25519 verify** — assinaturas de
   certificado e do CertificateVerify.
9. **Aleatoriedade**: fonte de entropia do hardware (RNG do SoC, se
   acessível bare-metal) misturada com jitter de temporização e estado
   guardado; nunca chaves previsíveis. Documentar a fonte com honestidade.

Regra de segurança: tudo em **tempo constante** onde há segredo, sem
ramificação dependente de segredo, e apagar chaves da memória ao fechar.

### 2.2 X.509 e confiança

- Parser ASN.1/DER próprio, defensivo (limites de tamanho e profundidade).
- Validação de cadeia até uma raiz da loja Mozilla/CCADB (dados
  MPL-2.0, licença incluída, atualização a cada lançamento).
- Nome do servidor contra SAN, validade contra a hora do sistema
  (NTP quando há rede; sem rede, a hora guardada — e aviso claro se a
  hora parecer errada, porque certificado "expirado" pode ser relógio).
- BasicConstraints, EKU serverAuth, assinaturas SHA-256+.
- Revogação: OCSP stapling primeiro; CRL/OCSP ativo depois, com estado
  honesto do que é verificado.
- Erro de certificado mostra tela própria no navegador e no e-mail,
  nunca aceita em silêncio.

### 2.3 Protocolo TLS 1.3 (RFC 8446)

- Cliente primeiro (navegador e e-mail são clientes); servidor depois,
  se fizer falta.
- ClientHello com SNI, ALPN (`http/1.1` primeiro; `h2` na fase HTTP/2),
  key_share X25519 (+ P-256), supported_versions, signature_algorithms.
- HelloRetryRequest, EncryptedExtensions, Certificate,
  CertificateVerify, Finished; transcript hash em cada passo.
- Suites: `TLS_CHACHA20_POLY1305_SHA256`, `TLS_AES_128_GCM_SHA256`,
  `TLS_AES_256_GCM_SHA384`.
- Registros AEAD, KeyUpdate, alertas, fechamento limpo.
- Retomada de sessão (PSK) e 0-RTT só depois, com o risco de replay
  documentado e desligado por padrão para pedidos não idempotentes.
- TLS 1.2 como reserva para servidores antigos, só suites AEAD+ECDHE,
  se a necessidade aparecer nos testes reais.
- Pós-quântico híbrido (X25519MLKEM768): observar; entra quando os
  servidores começarem a exigi-lo, não antes.
- A API `.pia` de internet passa a aceitar HTTPS de verdade na mesma
  chamada que antes devolvia o erro `-21` (feito na v0.10).

Testes da fase TLS:

- Vetores oficiais de cada primitiva (NIST/RFC) rodando no Unicorn/QEMU.
- Handshake completo contra servidores de teste locais (OpenSSL s_server)
  e contra sites reais a partir do ambiente de desenvolvimento.
- Casos negativos: certificado expirado, nome errado, cadeia quebrada,
  assinatura adulterada, registro AEAD adulterado — todos recusados.
- Interoperabilidade: pelo menos três pilhas diferentes do outro lado.

## 3. Fase navegador

### 3.1 Arquitetura

Motor próprio em assembly, em camadas com fronteiras claras (lição do
Ladybird/NetSurf), reaproveitando o motor HTML do e-mail:

1. **Rede**: HTTP/1.1 sobre TLS (depois HTTP/2), cache em disco na pasta
   do sistema, cookies com regras por site, downloads sempre para a
   pasta Downloads do usuário.
2. **HTML**: tokenizador e construção da árvore conforme a especificação
   WHATWG (o parser do e-mail é o embrião; aqui vira o parser completo,
   com recuperação de erros igual à dos navegadores).
3. **DOM**: árvore de nós, eventos, mutações — a ponte entre HTML, CSS
   e JavaScript.
4. **CSS**: parser, cascata, seletores, layout (bloco, inline, flex,
   grade, posicionamento), pintura com o compositor do sistema.
5. **JavaScript**: interpretador ECMAScript próprio (parser → bytecode →
   máquina virtual com coletor de lixo), crescendo por edições da
   linguagem, medido pelo Test262.
6. **APIs web**: fetch/XHR, timers, armazenamento local, canvas 2D,
   formulários, mídia usando os decodificadores do sistema
   (MP3/AAC/H.264 quando existirem).
7. **Interface do navegador**: abas, favoritos com pastas, página
   inicial selecionável, histórico, voltar/avançar/recarregar, barra de
   endereço com busca, zoom, localizar na página, downloads, modo
   privado, configurações guardadas — as funcionalidades dos navegadores
   atuais, como pedido.

Segurança: cada aba isolada o quanto o sistema permitir (processos/
proteção de memória conforme as limitações forem resolvidas), política de
mesma origem, CSP, e JavaScript sem acesso a arquivos fora do que a API
web permite.

### 3.2 Fases de compatibilidade (cada uma é um lançamento)

1. **N1 — Leitura**: HTTPS + HTML/CSS de documentos (texto, links,
   imagens, tabelas, listas), favoritos/histórico/abas desde o início.
   Régua: subconjunto WPT de HTML/CSS + páginas reais simples.
2. **N2 — Formulários e layout moderno**: formulários completos, flex e
   grade, fontes web (@font-face com o instalador TTF/OTF do sistema),
   cookies e sessões. Régua: WPT de formulários e layout.
3. **N3 — JavaScript núcleo**: ECMAScript essencial + DOM + eventos +
   timers + fetch. Sites interativos simples funcionam. Régua: Test262
   (porcentagem publicada) + WPT de DOM/fetch.
4. **N4 — JavaScript completo e APIs**: edições recentes da linguagem,
   canvas, armazenamento, mídia, HTTP/2. Régua: Test262/WPT ampliados.
5. **N5 — Polimento de compatibilidade**: o rabo longo da web real —
   correções guiadas por sites concretos que falharem, sempre com teste
   de regressão. Esta fase não "termina": encolhe a cada lançamento,
   como a lista de limitações.

Em todas as fases: estado honesto no README (porcentagens WPT/Test262 e
o que ainda não funciona), capturas reais e nada fingido.

### 3.3 Testes do navegador

- Subconjuntos crescentes do WPT rodando no QEMU/Unicorn a cada
  lançamento, com o resultado no README.
- Test262 para o JavaScript, idem.
- Páginas de regressão próprias: cada site real que quebrar vira um caso
  guardado.
- Testes de interface: abas, favoritos, histórico, downloads para a
  pasta Downloads, zoom, localizar, página inicial.
- Fuzzing dos parsers (HTML, CSS, JS, X.509, TLS): entrada hostil não
  pode travar nem corromper o sistema.

## 4. Ordem na fila e dependências

1. H.264 (já na fila) — independente.
2. **TLS** (esta fase, seção 2) — destrava HTTPS no e-mail, na API
   `.pia` e no navegador.
3. **Navegador N1→N5** (seção 3), um lançamento por fase ou mais.
4. Limitações restantes e melhoria do Editor/Planilha/Apresentações
   seguem na ordem do roadmap.

Pré-requisitos do sistema que ajudam e já estão na fila: heap/alocador,
interrupções e escalonador (rede e JavaScript agradecem), hora certa por
NTP (certificados dependem dela) e PiOSFS maior (cache e histórico).

## 5. Referências

- RFC 8446 — TLS 1.3; RFC 8439 — ChaCha20-Poly1305; RFC 7748 — X25519;
  RFC 5869 — HKDF.
- WHATWG HTML, DOM e Fetch; CSS Snapshot (W3C); ECMAScript (ECMA-262).
- Ladybird (BSD-2-Clause): https://github.com/LadybirdBrowser/ladybird/
- Servo (MPL-2.0): motor em Rust, referência de arquitetura.
- NetSurf (GPL-2.0; bibliotecas MIT): https://www.netsurf-browser.org/
- QuickJS (MIT): https://bellard.org/quickjs/
- BearSSL (MIT): https://www.bearssl.org/
- web-platform-tests (BSD-3-Clause) e Test262 (BSD-3-Clause): réguas de
  conformidade.
- Raízes Mozilla/CCADB (dados MPL-2.0): fonte da loja de confiança.

Regra de licenças: ideias e arquitetura estudam-se em qualquer projeto;
código só se reaproveita de licenças permissivas (MIT/BSD) com a licença
inclída e crédito — e a implementação do PiOS continua própria, em
assembly. GPL/MPL servem de referência, não de fonte de código.
