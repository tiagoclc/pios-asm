# PiOSFS v4, journaling, permissões e usuários

Desenvolvido por tiagoclc

Estado honesto: **usuários estão ligados ao sistema** sobre o
PiOSFS atual (v3), com o modelo exato pedido: arranque no ecrã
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

**O PiOSFS v4 em si continua por ligar ao kernel**: formato,
journaling e núcleo de segurança estão provados como modelo
executável de PC (`tools/piosfs4.py`) e em assembly
(`fs4.S`), mas o caminho de escrita do `fs.S` ainda é o v3
(256 entradas, nomes de 31 bytes, sem journaling). Nada foi
testado num Pi real. O que falta para a v4 está no fim.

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
e atômica. Bitmap e tabela **não** são carregados inteiros para
RAM no desenho do kernel (janela/cache de blocos); o modelo de
PC mantém cache em RAM por simplicidade.

## Formato v4 (blocos de 512 B, relativos à partição 2)

- Bloco 0: superbloco; bloco 1: cópia de reserva idêntica.
  `magic "PIOSFS04"`, versão, `total_blocos` u64, `table_lba`
  u64, `max_entries`, `bitmap_lba` u64, `journal_lba` u64,
  `seq` da última transação, `n_entradas`, CRC32 do bloco.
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

Leitura/conversão das imagens antigas: o kernel continua a ler
v1/v2/v3 como hoje; a conversão para v4 faz-se no PC
(`piosfs4.convert_image`, a ligar no `mkfs.py --convert` da
integração) ou, na fase seguinte, no próprio sistema.
Conversão provada v1, v2 e v3 → v4 sem perder arquivos,
preferências (`settings.cfg` mantém caminho e conteúdo) nem
apps (`.pia`/`.reg` mantêm caminho; `.pia` ganha executável).
Tudo o que existia fica do `guard` (dono único anterior);
`/Sistema/...` ganha a flag de sistema; a lixeira literal
`.lixo/<nome>` de v1/v2 vira pasta real, como já fazia o v3.

## Journaling (diário de transações)

Cada operação de escrita é uma transação de metadados
(≤ 256 blocos: entradas, blocos do bitmap, superbloco):

1. Escrever os blocos de dados **novos** (copy-on-write: o
   arquivo antigo fica intacto até ao fim); flush.
2. Escrever payload + alvos + cabeçalho no diário; flush.
3. Escrever o bloco de confirmação (`PIOSJC04`, seq, CRC32 de
   cabeçalho+alvos+payload); flush. **Ponto atômico.**
4. Checkpoint: copiar o payload para os LBA de destino; flush.
5. Limpar confirmação e cabeçalho; flush.

Recuperação no mount: confirmação válida e CRC certo →
reaplicar o payload (idempotente) e limpar; caso contrário,
descartar. Apagar uma árvore maior que o limite da transação
faz-se em lotes: cada lote é atômico; a árvore inteira não é
(dito, não escondido), mas nunca corrompe o resto.

Prova (`test_piosfs_v4.py`): corte de energia simulado **após
cada escrita de bloco** de sobrescrever (16 pontos), criar
(23), apagar (13), mover (11) e mkdir (11) — em todos, após
recuperação o estado é exatamente o antigo ou o novo e o fsck
fica limpo. Escrita rasgada (metade do bloco + corte) nos 16
pontos: metadados rasgados são detetados por CRC e descartados
ou repostos pelo diário; dados rasgados são acusados pelo CRC
de conteúdo no fsck.

Limite honesto: isto assume que o flush ordena as escritas no
cartão. O `sd.S` atual escreve com CMD24/CMD25 e espera o fim
da transferência, mas **não há flush de cache do cartão**
ligado; a integração tem de confirmar/adicionar a barreira
adequada (e testá-la no Pi real) antes de prometer a garantia
em hardware. Sem isso, o protocolo está certo e provado no
modelo, mas o cartão pode reordenar por dentro.

## Permissões

No sistema ligado (sobre o v3, sem dono/modo por arquivo) a
regra é por caminho (`users_perm_path` em `users.S`, aplicada
no `fs.S`/`pia.S`/`media.S`):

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
(`Sistema/Aplicativos/configuracoes.pia` e `.reg`, cópia em
`Sistema/Recuperação/`) e os arquivos de configuração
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

## O que ficou ligado e o que falta (fase seguinte)

Ligado nesta frente: build (`session.S` no `boot.S`/
`Makefile`), arranque com ecrã de sessão antes do ambiente
(`gui_main` + gate na shell), `usuarios.db` criado/lido no
arranque com pastas de cada usuário, secção Usuários nas
Configurações (12.ª secção, ações 600+), permissões e
ocultação no `fs.S` (todos os wrappers públicos, listas
filtradas, busca de mídia filtrada, `ls`/`cat` da shell),
apps próprias do comum no `pia.S` (instalar/listar/abrir/
desinstalar na pasta dele; fábrica protegida), Gerenciador a
abrir na pasta do usuário da sessão.

Falta para a fase seguinte, por ordem: (1) caminho v4 no
`fs.S` atrás da API atual com dirent alargado (nomes de 255
bytes) e journaling nas escritas; (2) flush/barreira do SD
entre fases do diário e teste em Pi real; (3) mkfs/make_sd
v4 (partição pelo tamanho do cartão) e conversão no sistema;
(4) preferências por sessão ligadas no `settings.S` e
dock.cfg por usuário; (5) entropia do RNG de hardware;
(6) lixeira por usuário. Sem isso, os limites do v3 valem:
256 entradas (cada usuário consome 8 pastas), nomes de 31
bytes, área gerida de 32 MB, sem journaling.
