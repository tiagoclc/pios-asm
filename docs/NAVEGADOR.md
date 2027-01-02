# Navegador no PiOS-ASM

Navegador web em assembly AArch64, um dos 19 aplicativos de
fábrica da v0.13. É um motor próprio e pequeno — HTML, CSS,
JavaScript e HTTP/HTTPS escritos para o PiOS-ASM — pensado
para páginas simples e leitura, **não** para a web moderna
inteira. O que ele não faz é dito abaixo, sem fingir.

Precisa de rede com IP (cabo ou Wi-Fi, um meio de cada vez).
Para HTTPS, a data/hora tem de estar certa (NTP): sem
relógio acertado, a verificação do certificado falha fechada,
como no e-mail seguro.

## O que funciona

- **Guias** (até 8), voltar/avançar/recarregar, barra de
  endereço com cadeado em HTTPS, página inicial, favoritos
  (até 64), histórico (até 128 entradas), localizar na
  página, zoom de texto (3 tamanhos de fonte) e menu com
  nova guia, baixar esta página, limpar histórico e limpar
  cookies/cache.
- **Endereços**: `http://` e `https://`, texto sem esquema
  vira pesquisa no motor escolhido (DuckDuckGo, Bing ou
  Google), `about:home`, `about:blank` e `file://` para
  arquivos locais. Arquivos `.html`/`.htm` abertos no
  Gerenciador de arquivos abrem no Navegador. Ligações
  `mailto:`, `tel:`, `javascript:` e `data:` não navegam e
  dizem isso.
- **Rede**: HTTP/1.1 e HTTPS (TLS 1.3 com verificação X.509
  contra as raízes Mozilla embutidas, como no resto do
  sistema), redirecionamentos (com aviso se um deles descer
  de HTTPS para HTTP), respostas em partes (*chunked*),
  compressão gzip/deflate, *keep-alive* de uma ligação,
  cookies (domínio/caminho, `Secure`, `Max-Age`/`Expires`;
  os persistentes ficam guardados na pasta do usuário) e
  cache simples em memória com revalidação. Certificado
  inválido, expirado ou com nome errado é recusado com erro
  claro — nunca aceite em silêncio nem refeito em HTTP.
- **Downloads** para a pasta Downloads do usuário, com nome
  saneado e sem sobrescrever (ganha « (2)», « (3)»…), até
  1 MiB por arquivo.
- **HTML**: estrutura, títulos, texto formatado, listas,
  tabelas simples, imagens (caixa no fluxo; até 6 em cache),
  ligações clicáveis, âncoras por `id` e formulários básicos
  GET/POST (texto, senha, caixa de seleção, rádio, botão,
  lista, área de texto e campos ocultos).
- **CSS** de `<style>`, folhas externas ligadas e atributo
  `style=""`, com cascata real: seletores de etiqueta,
  classe, `id`, compostos, listas, descendente e filho,
  especificidade, ordem, `!important` e herança. Propriedades
  de cor, fundo, fonte (tamanho/peso/estilo), alinhamento,
  `display`, visibilidade, margens, preenchimento, largura,
  altura, bordas, decoração de texto e altura de linha.
- **JavaScript** inline e externo, num interpretador próprio:
  variáveis, funções e *closures*, setas (`=>`), arrays e
  objetos, ciclos, `switch`, `try/catch`, JSON, `Math`,
  `Date.now()`, `setTimeout`, `console.log` (visível no
  Console JavaScript do menu), `alert` e um DOM mínimo —
  `document.title` e `document.getElementById(...)` com
  `textContent`/`innerHTML`. Um orçamento de passos impede
  que um ciclo infinito trave o sistema.
- **Preferências** em Configurações > Navegador: página
  inicial, motor de pesquisa, modo privado (histórico e
  cookies não são guardados), ligar/desligar JavaScript e
  ligar/desligar imagens. Favoritos, histórico, cookies e
  preferências vivem na pasta do usuário; outro usuário não
  os vê.

## Limites (honesto)

- **CSS é um subconjunto**: sem **flex** nem **grid** (caem
  para bloco, com aviso na barra de estado), sem `float`,
  `position`, transformações, animações, `@media` e outras
  regras `@` (saltadas inteiras — regras dentro de `@media`
  não se aplicam), sem pseudo-classes (`:hover`, `::before`),
  seletores de atributo, `var()`/`calc()`, `font-family`,
  `border-radius`, `opacity` nem `z-index`. Páginas modernas
  muito estilizadas vão aparecer simplificadas ou
  desalinhadas. Tetos: 128 regras e 32 declarações por regra;
  o excesso é descartado e contado.
- **JavaScript é um subconjunto**: sem classes,
  `async`/`await`, Promises, `fetch`, expressões regulares,
  *destructuring*, *spread/rest*, módulos, `eval`, `?.`,
  `in`/`instanceof` e DOM além do mínimo acima (sem
  `querySelector`, `addEventListener`, `createElement`).
  Aplicações web modernas, em geral, não vão funcionar.
  Tetos: fonte até 128 KiB por execução, arena de 1 MiB,
  8 parâmetros e 12 argumentos por função.
- **HTML**: sem `rowspan`, tabelas aninhadas são achatadas,
  imagens viram bloco (não ficam no meio da linha), sem
  vídeo/áudio/`iframe`/`canvas`/SVG dentro da página (caixa
  com marcador), sem fontes web e texto fora do Latin-1 é
  mapeado ou vira «?». Formulários `multipart` e envio de
  arquivos são recusados com aviso.
- **Rede bloqueante**: carregar página ou imagens congela a
  interface até ao prazo (30 s); não há «parar» a meio do
  pedido. Só a guia ativa tem documento vivo — as outras
  guardam endereço, título, rolagem e zoom e recarregam ao
  ativar. Página até 512 KiB; sem HTTP/2, sem proxy, sem
  autenticação Basic/Digest, sem IPv6 literal e sem nomes de
  domínio internacionais (use a forma `xn--`).
- **Cookies**: sem lista de sufixos públicos (um
  `Domain=co.uk` não é detetado), `HttpOnly` e `SameSite`
  guardados mas não impostos. A cache é só em memória e não
  persiste em disco.
- TLS continua sem revogação (sem OCSP nem CRL), como no
  resto do sistema: um certificado revogado mas dentro da
  validade passa.
- **Nada foi testado num Raspberry Pi real**, nem contra
  sites reais: a prova é no PC, com o assembly a correr em
  emulação contra respostas de rede forjadas e páginas de
  teste (`tools/test_browser_net.py`, `tools/test_web_css.py`,
  `tools/test_js.py`).

Desenvolvido por tiagoclc.
