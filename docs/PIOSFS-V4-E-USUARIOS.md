# PiOSFS v4, journaling, permissões e usuários

Desenvolvido por tiagoclc

Estado honesto: **o PiOSFS v4 é o sistema de arquivos
principal do kernel** (`fs.S` sobre o núcleo `fs4.S`, atrás da
API pública de sempre, dirent de 288 bytes) e **usuários estão
ligados ao sistema** sobre ele, com o modelo exato pedido: arranque no ecrã
de início de sessão (ecrã inteiro, sem sobreposições), conta
`guard` com senha inicial `1234` (hash+salt, nunca texto
simples) e aviso para trocar no primeiro início de sessão,
criar/excluir/trocar senha em Configurações > Usuários,
administrador com os mesmos poderes do `guard`, comum que
instala/desinstala os aplicativos dele (em
`Usuário/<login>/Aplicativos`) mas não desinstala os de
fábrica nem mexe nos arquivos do sistema, e pasta própria por
usuário (`Usuário/<login>/` com Documentos, Imagens, Músicas,
Vídeos, Downloads, Aplicativos, Configurações) que **nem
aparece** para outro comum — listas do Gerenciador, busca das
apps de mídia e seletores filtram no `fs.S`
(`users_perm_path`/`fs_perm_id`); administrador/`guard` veem
tudo. Módulo da ligação: `session.S` (arranque, ecrã de
sessão, painel Usuários); permissões em `users.S` aplicadas
nos wrappers públicos do `fs.S` e no `pia.S` (apps próprias).
Provas: `tools/test_session.py` (Unicorn + modelo: login
certo/errado, guard 1234 + troca, comum negado/escondido com
dois comuns, admin permitido), `tools/test_users.py`,
`tools/test_piosfs_v4.py` e o fluxo no QEMU com cartão SD
(`tools/test_login_qemu.py`, capturas em `screens/`).

O `mkfs.py`/`make_sd_image.py` geram só v4, com a área em GB
conforme o cartão/imagem (padrão: imagem de 2 GiB, partição 2
com o resto do cartão). Gerenciador e Configurações >
Armazenamento mostram espaço real em MB/GB e contagens reais
(`fs_space_info`/`fs_stats`). Provas desta ligação:
`tools/test_piosfs_v4.py`, `tools/test_fs.py`,
`tools/test_files.py`, `tools/test_session.py`,
`tools/test_factory_pia.py`, imagem SD de 2 GiB gerada e
relida com fsck limpo e capturas Unicorn do Gerenciador/
Armazenamento com 1,9 GB livres. Nada foi testado num Pi
real; os limites honestos estão no fim.

## A conta suprema: `guard`

A conta suprema chama-se só **`guard`** (uid 0). Pode tudo e
não pode ser excluída. Nasce com senha inicial **`1234`**
(hash SHA-256 iterado com sal) e flag de aviso: no primeiro
início de sessão o sistema pede para trocar (pode trocar
depois em Configurações > Usuários; o aviso volta enquanto
não trocar). **Administrador tem os mesmos poderes do
guard** — vê todas as pastas, gere usuários (incluindo
redefinir a senha do `guard`) e mexe nos arquivos do sistema;
só não exclui o `guard` nem a própria conta. Comum só vê a
própria pasta, lê o sistema sem escrever e gere só os
aplicativos dele e a própria senha.

## Limites: antes (v3) e depois (v4)

| | v3 | v4 |
|---|---|---|
| Área gerida | 32 MB (bitmap fixo em RAM) | partição inteira; testado esparso até 8 GiB, endereçamento além de 7 GB provado; teto do formato: blocos u32 de 512 B = 2 TiB |
| Entradas | 256 fixas | configurável no mkfs: ~1 por 256 KB, 1024..65536 (2 GB → 8192); 2000 arquivos criados no teste |
| Nome | 31 bytes | **255 bytes UTF-8** validados (sem overlong, sem surrogates) |
| Arquivo | espaço livre, tamanho u32 | tamanho u64, extents (sem contiguidade, sem FAT) |
| Profundidade | 16 | 32 |
| Permissões | — | dono + modo ler/escrever/executar (dono/outros) + flag de sistema |
| Corte de energia | podia vazar blocos | journaling: estado antigo ou novo, nunca mistura |

Trade-off assumido: 1 entrada = 1 bloco de 512 B (nome de 256 B
+ 16 extents inline + overflow). A tabela de 8192 entradas ocupa
4 MB numa partição de 2 GB (0,2%) e cada atualização de entrada
é exatamente 1 bloco — o que torna a transação do diário simples
e atômica. No kernel, a tabela fica em cache de RAM com dirents
de 288 bytes (capacidade estática de 65536 entradas, ~18,9 MB de
BSS); os extents leem-se do bloco de entrada sob demanda e o
bitmap é varrido em janelas de 128 blocos. Trocar fisicamente o
cartão sem reiniciar por outro com superbloco idêntico em
seq/layout poderia manter a cache obsoleta (limite dito).

## Formato v4 (blocos de 512 B, relativos à partição 2)

- Bloco 0: superbloco; bloco 1: cópia de reserva idêntica.
  `magic "PIOSFS04"`, versão, `total_blocos` u64, `table_lba`
  u64, `max_entries`, `bitmap_lba` u64, `journal_lba` u64,
  `seq` da última transação, `n_entradas`, CRC32 do bloco e
  `data_min` u64 @92 (primeiro bloco que pode ser dado;
  0 = `data_start`, imagem nunca expandida — ver Expansão).
  Offsets exatos no cabeçalho de `tools/piosfs4.py`.
- Tabela: `max_entries` blocos, 1 entrada/bloco, id = slot+1,
  raiz = id 0 sintético. Entrada: `nome[256]`, tamanho u64,
  pai u32, tipo, flags (bit0 = sistema), dono u16, modo u16
  (dono rwx ≪6 | outros rwx), extents[16] {início u32, n u32},
  bloco de overflow de extents, seq de modificação, CRC32 do
  conteúdo (deteta bloco de dados rasgado; não repara).
- Bitmap: 1 bit/bloco.
- Diário: 512 blocos por omissão (ver abaixo).
- Dados: extents copy-on-write.

Sem leitura nem conversão de formatos antigos (v1/v2/v3):
decisão do usuário — só o formato atual. Imagem antiga não
monta (`fs_mount` devolve 2, sem magic v4); é preciso imagem
nova gerada pelo `mkfs.py`/`make_sd_image.py`.

## Journaling (diário de transações)

Cada operação de escrita é uma transação de metadados
(≤ 64 blocos: entradas, blocos do bitmap, superbloco — o
bloco de alvos guarda 64 LBA u64):

1. Escrever os blocos de dados **novos** (copy-on-write: o
   arquivo antigo fica intacto até ao fim); flush.
2. Escrever payload + alvos + cabeçalho no diário; flush.
3. Escrever o bloco de confirmação (`PIOSJC04`, seq, CRC32 de
   cabeçalho+alvos+payload); flush. **Ponto atômico.**
4. Checkpoint: copiar o payload para os LBA de destino; flush.
5. Limpar confirmação e cabeçalho; flush.

Recuperação no mount: confirmação válida e CRC certo →
reaplicar o payload (idempotente) e limpar; caso contrário,
descartar. Superbloco primário inválido com cópia de reserva
válida é restaurado dela. Operações cujos metadados excedem
64 blocos (bitmap muito fragmentado, apagar árvore grande)
fazem-se em fases/lotes: cada transação é atômica; a
operação inteira pode deixar blocos vazados num corte entre
fases, nunca dupla alocação nem corrupção estrutural (dito,
não escondido). Sobrescrever marca os blocos novos, troca a
entrada e só depois liberta os antigos.

Prova (`test_piosfs_v4.py`): corte de energia simulado **após
cada escrita de bloco** de sobrescrever (16 pontos), criar
(23), apagar (13), mover (11) e mkdir (11) — em todos, após
recuperação o estado é exatamente o antigo ou o novo e o fsck
fica limpo. Escrita rasgada (metade do bloco + corte) nos 16
pontos: metadados rasgados são detetados por CRC e descartados
ou repostos pelo diário; dados rasgados são acusados pelo CRC
de conteúdo no fsck.

Limite honesto: entre fases chama-se `sd_flush`, que espera
o cartão ficar pronto (CMD13) após CMD24/CMD25 — é uma
barreira de "cartão pronto", **não** um flush comprovado da
cache interna do cartão. Sem barreira de cache confirmada e
teste em Pi real, o protocolo está certo e provado no
modelo/Unicorn, mas o cartão pode reordenar por dentro.

## Expansão para o resto do cartão inteiro

A imagem padrão tem 2 GiB, mas o cartão pode ter
16/32/64/128 GB: **no primeiro arranque o PiOSFS expande
para o resto do cartão inteiro**, sem reinstalar e sem mover
arquivos. Também dá para gerar a imagem já no tamanho do
cartão (`tools/make_sd_image.py --size-gb 64`, confirmado a
gerar esparsa, com fsck limpo na partição gerada).

Como funciona (`fs_expand_if_needed` em `fs.S`, chamado no
`fs_mount` depois de recuperar o diário; modelo em
`expand_blocks` de `tools/piosfs4.py`):

1. O driver SD lê o tamanho real do cartão no CSD (CMD9
   `SEND_CSD` no `sd.S`, antes do CMD7; CSD v2 SDHC/SDXC e
   v1 SDSC) para `sd_card_sectors`. Sem CSD legível, não
   expande e monta como antes. `sdinfo` mostra os setores.
2. Se o cartão for maior que a partição/FS (sem passar por
   cima de outra partição a seguir à 2, teto de 2 TiB),
   alarga primeiro o campo de setores da partição 2 no MBR
   e faz flush. Corte aqui: MBR maior + FS antigo monta
   normalmente e o arranque seguinte repete.
3. Constrói os metadados novos **na área acrescentada**,
   logo depois do FS antigo: tabela maior (entradas
   conforme o tamanho, ~1 por 256 KB, teto 65536 — 2 GiB →
   8192, 16 GiB ou mais → 65536), bitmap do tamanho novo
   (cópia do antigo, metadados novos marcados, metadados
   antigos reutilizáveis libertados) e diário zerado. A
   tabela antiga copia-se entrada a entrada; **arquivos e
   extents não se movem** — `data_min` no superbloco guarda
   onde os dados do layout original começam, o alocador
   varre a partir daí e o bitmap marca os metadados onde
   quer que estejam. Flush.
4. Superbloco novo grava-se primeiro na reserva (bloco 1),
   flush, e só depois no principal (bloco 0), flush — é o
   ponto de viragem. Corte antes: monta o layout antigo e
   repete no arranque seguinte (a área nova sobrescreve-se;
   idempotente). Bloco 0 rasgado na viragem: CRC inválido,
   a montagem repõe o principal a partir da reserva nova.
   Erro de IO a meio não impede montar o layout antigo.
5. Nos arranques seguintes é só uma comparação de tamanhos.
   Expandir outra vez (cartão ainda maior) repete o mesmo
   protocolo a partir do layout atual.

Limites honestos: (a) teto do formato de **2 TiB** — MBR,
LBA do SD e extents são u32; cartões de 64/128 GB estão
muito abaixo disso, mas acima de 2 TiB seria preciso um
formato v5 com GPT e extents u64 (plano dito, não feito);
(b) entradas param em 65536 (cache da tabela em RAM,
~18,9 MB) mesmo em cartões de 64/128 GB — espaço cresce,
número máximo de arquivos/pastas não; (c) a expansão em
cartão real ainda não foi provada em hardware (sem Pi real,
como o resto; a pedido do utilizador não se fez teste
dedicado de expansão nesta frente — só compilação e
verificações normais, incluindo gerar imagem de 64 GiB).

## Permissões

No sistema ligado a regra imposta é por caminho
(`users_perm_path` em `users.S`, aplicada no
`fs.S`/`pia.S`/`media.S`). Dono/modo/flags são gravados em
cada entrada v4 (novo arquivo: dono = sessão, modo conforme o
tipo; sobrescrita/move preservam), mas ainda **não** são uma
segunda camada imposta no kernel: quem manda é a regra por
caminho abaixo.

- Sem sessão: nada (a shell só aceita `gui`/`help`).
- `guard` e administrador: tudo, veem todas as pastas.
- Comum: lê `/Sistema` (exceto `usuarios.db`, que nem lê nem
  aparece) sem escrever; lê/escreve só em
  `/Usuário/<login>/...`; a pasta de outro usuário, as pastas
  legadas `/Usuário/Documentos` etc., a raiz fora de
  `Sistema`/`Usuário` e a lixeira partilhada **não aparecem**
  nas listas/busca/seletores (leitura negada = "não
  encontrado"). Aplicativos dele em
  `/Usuário/<login>/Aplicativos` (instalar/desinstalar);
  fábrica em `/Sistema/Aplicativos` não desinstala nem se
  sobrescreve. Mover para a lixeira é permitido a quem pode
  escrever a origem; restaurar/esvaziar é do admin/`guard`
  (limite dito: lixeira ainda partilhada e escondida do comum).

**Imutáveis para todos** (nem `guard`, nem administrador,
nem comum): o aplicativo Configurações
(`Sistema/Aplicativos/Configurações.pia` e `.reg` — e os nomes
slug `configuracoes.*` —, cópia em `Sistema/Recuperação/`) e os arquivos de configuração
(`Sistema/Configurações/settings.cfg`, `usuarios.db`,
`dock.cfg`, `Usuário/<login>/Configurações/preferencias.cfg`
e a própria pasta `Usuário/<login>`). Não apaga, não
renomeia, não move (nem para a lixeira) e não escreve direto
— `fs_immutable_path` (`users.S`) aplicado nos wrappers do
`fs.S` e no Gerenciador (menu contextual desativa
renomear/excluir). Configurações também não desinstala em
Configurações > Aplicativos (botão "Protegido", sem ação;
`pia_uninstall` recusa `-13` mesmo com o pacote substituído).
Só o sistema escreve neles, com `users_internal=1`, ao
guardar preferências (`settings_save`, `dock_save_config`,
`users_save_db`), provisionar a fábrica
(`pia_factory_install_one`) ou excluir um usuário pelo
painel. Prova nos três papéis em `tools/test_session.py`
(assembly + modelo).

No modelo v4 (`fs4_perm_check`, matriz de 144 combinações
contra o modelo): admin/`guard` tudo; arquivo do sistema o
comum não escreve; resto pelo modo dono/outros. Omisões v4:
pasta 755, arquivo 644, `.pia` 755, `usuarios.db` 600.

## Usuários e sessão

Arquivo `/Sistema/Configurações/usuarios.db`, formato
`PIOSUS01`, registos de 128 B: uid, papel (0 comum, 1
administrador, 2 guard), flags (bit0 = senha inicial por
trocar), login ≤ 31 bytes, nome de exibição, sal de 16 B,
hash de 32 B, iterações. Hash = SHA-256 iterado com sal
(20000 iterações), comparação em tempo constante. Nunca
texto simples. O sal vem de `entropy_fill` (`session.S`:
contador de tempo + MIDR, xorshift — sais únicos, **não** é
gerador criptográfico; RNG de hardware fica para a fase
seguinte). Sem cartão SD a sessão é temporária em RAM
(`guard`/`1234`) e o ecrã diz isso; nada fica gravado.

Sessão por usuário: `session_uid/role/name`. Cada usuário
tem `/Usuário/<login>/` (o `guard` também:
`/Usuário/guard/`; os arquivos legados em `/Usuário/...`
continuam visíveis só para admin/`guard`). Preferências:
`guard` usa o `settings.cfg` do sistema; os outros têm
`Configurações/preferencias.cfg` na pasta deles (a ligação
das preferências por sessão no `settings.S` ainda lê o
arquivo do sistema no arranque — limite dito). Terminar
sessão em Configurações > Usuários fecha as janelas da
sessão anterior e volta ao ecrã de início de sessão.

## O que ficou ligado e o que falta

Ligado: caminho v4 no `fs.S` atrás da API atual com dirent de
288 bytes (nomes de 255 bytes UTF-8, profundidade 32,
extents com overflow, CRC de conteúdo), journaling ativo nas
escritas com recuperação no mount, `mkfs.py`/`make_sd_image.py`
v4 com área em GB conforme cartão/imagem, permissões/
ocultação/imutáveis preservados sobre o v4, Gerenciador e
Configurações > Armazenamento com espaço real em MB/GB e
contagens reais, build (`session.S` no `boot.S`/`Makefile`),
arranque com ecrã de sessão, `usuarios.db` com pastas de cada
usuário, secção Usuários nas Configurações, apps próprias do
comum no `pia.S` (fábrica protegida), Gerenciador a abrir na
pasta do usuário da sessão.

Limites honestos que ficam: (1) sem teste em Pi real e sem
flush de cache do cartão comprovado (ver Journaling);
(2) dono/modo gravados mas permissão imposta por caminho;
(3) escrita/cópia/apagar de arquivo ultra-fragmentado têm teto
de 8192 extents por operação no kernel (leitura é streaming,
sem esse teto); (4) cache da tabela em RAM pode ficar obsoleta
se o cartão for trocado sem reiniciar por outro com superbloco
idêntico em seq/layout; (5) preferências por sessão no
`settings.S` e dock.cfg por usuário; (6) entropia do RNG de
hardware; (7) lixeira por usuário; (8) expansão para o cartão
inteiro implementada (CSD + MBR + metadados novos na área
acrescentada) mas sem prova em cartão/Pi real nem teste
dedicado nesta frente, a pedido do utilizador — ver
Expansão; teto de 2 TiB e de 65536 entradas dito lá.
