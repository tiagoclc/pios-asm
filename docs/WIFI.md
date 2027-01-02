# Wi-Fi no PiOS-ASM v0.12 — guia do usuário

Desenvolvido por tiagoclc. O firmware do chip Wi-Fi é o
firmware oficial redistribuível de cada placa (Broadcom/
Cypress/Synaptics), não é código nosso nem MIT — ver
[`firmware/WIFI.md`](../firmware/WIFI.md).

**Estado honesto, antes de tudo: nada foi testado em
hardware real.** O driver está escrito e integrado
(SDIO/FullMAC, scan, associação, DHCP), provado no PC
contra um modelo do chip e vetores criptográficos, mas
nenhum Raspberry Pi físico ligou ainda a uma rede real
com ele. Se a primeira ligação falhar, a interface diz o
estado e o erro — não finge que ligou. O que cada placa
pode e não pode está na tabela «Limites por placa» abaixo;
leia-a antes de contar com o Wi-Fi, sobretudo no Pi 5.

## Ligar a uma rede

1. Entre com a sua conta (a rede conhecida só liga
   automaticamente **depois** do início de sessão — ver
   «Senha guardada» abaixo).
2. Abra **Configurações > Wi-Fi** e toque em **Atualizar**.
   A procura demora alguns segundos e a lista aparece de
   uma vez: nome da rede, sinal em percentagem e segurança
   (Aberta, WPA2, WPA2/3 ou WPA3). Redes com o mesmo nome
   aparecem separadas por ponto de acesso; a ligação usa o
   ponto de acesso escolhido, não só o nome.
3. Selecione a rede. Em rede aberta não é pedida senha.
   Em rede protegida, escreva a senha (8 a 63 caracteres;
   **Mostrar/Ocultar** confere o que escreveu) e toque em
   **Ligar**.
4. O estado no topo da seção acompanha a ligação:
   a carregar firmware, a procurar, a ligar, handshake
   WPA, e no fim o nome da rede com o IP obtido (ou
   «a obter IP...» enquanto o DHCP não responde). O ícone
   Wi-Fi da barra superior mostra o mesmo estado.
5. Com IP, o Wi-Fi passa a ser a rede do sistema: e-mail,
   NTP (hora certa, necessária para o TLS), SSH e os
   aplicativos `.pia` usam a mesma pilha IP do cabo.

Na shell série, `wifi` mostra chip, firmware, scan e
estado, e `wifi off` desliga.

## Senha guardada, auto-ligar e esquecer

- Ao ligar, a rede e a senha ficam guardadas para a
  próxima vez. A senha fica **cifrada**
  (ChaCha20-Poly1305, chave derivada da conta da sessão
  com HKDF), nunca em texto simples no cartão. Cópias da
  senha e das chaves derivadas (PMK/PTK) na memória são
  apagadas depois de ligar, desligar ou falhar.
- Como a chave vem da conta, **antes do início de sessão
  a senha não pode ser decifrada**: a rede conhecida liga
  automaticamente logo após entrar, não durante o
  arranque. Se entrar com outra conta, a senha guardada
  por outra conta não decifra e é preciso escrevê-la de
  novo.
- **Esquecer rede** apaga a rede e a senha guardadas e
  desliga o Wi-Fi se for essa a rede ativa.
- Só uma rede conhecida fica guardada de cada vez: ligar
  a outra substitui a anterior.

## DHCP ou IP manual

Por padrão o IP vem por **DHCP** (com gateway e DNS do
roteador). Em **Avançado (IP manual)** dá para fixar IP,
máscara, gateway e DNS só para o Wi-Fi, separados da
configuração do cabo; a configuração manual é aplicada
ao ligar. Se o DHCP não responder, o estado fica em
«a obter IP...» e a rede não é dada como pronta.

## Um meio de cada vez

Cabo Ethernet e Wi-Fi **não funcionam ao mesmo tempo**:
o último meio a ligar ganha. Ligar o Wi-Fi com o cabo
ativo (ou o contrário) troca o endereço MAC e o IP do
sistema, limpa as caches de ARP/DNS, recomeça o DHCP ou
aplica o IP manual desse meio — e ligações abertas
(SSH, TCP) caem. Não é multihoming; é uma rede de cada
vez, dito na interface.

## País: Portugal (PT), fixo nesta versão

O país regulatório aplicado ao chip é **PT** (canais e
potências de Portugal, com a matriz regulatória
`.clm_blob` do firmware). Ainda não há seletor de país:
fora de Portugal, alguns canais podem não aparecer ou a
potência pode não ser a permitida localmente. Não use
fora de Portugal contando com conformidade regulatória
local até haver seletor.

## Redes suportadas — e as que não são

| Rede | Estado |
|---|---|
| Aberta (sem senha) | Liga sem senha |
| WPA2-Personal (PSK) | Escrito: no Pi 3B o handshake é do firmware; nos chips 43455/43456 é do sistema (PMK/PTK/MIC/GTK próprios). Por provar em hardware |
| WPA2/WPA3 mista | Liga como WPA2 |
| WPA3-Personal (SAE) só | Reconhecida no scan; a ligação **tenta** o SAE no firmware e pode falhar com erro dito. A matemática SAE (H2E e hunting-and-pecking, grupo P-256) está escrita e provada contra vetores, mas o transporte de quadros de autenticação do anfitrião que estes firmwares pedem (`extsae`) ainda não está implementado — **não conte com WPA3-only nesta versão** |
| WEP, WPA-Enterprise (802.1X), OWE/Enhanced Open | Não suportadas; a interface diz «segurança não suportada» em vez de tentar |
| Nome oculto (SSID escondido) | Sem entrada manual de nome nesta versão; só redes que aparecem no scan |

Senha de 64 caracteres hexadecimais (a PMK em bruto) não
é aceite no campo: escreva a passphrase normal de 8 a 63
caracteres.

## Limites por placa

| Placa | Chip e rádio | O que esperar |
|---|---|---|
| Pi 3 Model B | CYW43438, só 2,4 GHz (802.11b/g/n) | Firmware específico da placa (build 43436s) com WPA3 no firmware; redes de 5 GHz não aparecem. O cartão microSD passou para o controlador SDHOST e o Wi-Fi ficou com o Arasan — os dois coexistem por desenho, por provar em hardware |
| Pi 3 Model B+ | CYW43455, 2,4 + 5 GHz (802.11ac) | Mesmo caminho do Pi 3 (SDHOST + Arasan); handshake WPA2 feito pelo sistema |
| Pi 4 Model B | CYW43455, 2,4 + 5 GHz | Wi-Fi no Arasan próprio, cartão no EMMC2, sem conflito. Continua sem driver para Ethernet GENET e para as portas USB-A (xHCI): nesta placa, o Wi-Fi escrito é o único caminho de rede — por provar em hardware |
| Pi 400 | CYW43456, 2,4 + 5 GHz | Firmware 43456 próprio; resto como o Pi 4 |
| Compute Module 4 | CYW43455 ou CYW43456, conforme a revisão | Só variantes **com módulo wireless** têm Wi-Fi (e precisam de antena); um CM4 sem wireless não ganha Wi-Fi por software. O sistema escolhe o firmware pelo chip que responde, não pelo nome da placa |
| Pi 5 Model B | CYW43455, 2,4 + 5 GHz | **Ainda não utilizável**: o código do controlador SDIO do Wi-Fi (SDHCI do BCM2712, não é o RP1) e do WL_ON está escrito, mas o Pi 5 continua sem driver de cartão SD para ler o firmware de `/Sistema/Firmware` e sem driver de vídeo para mostrar as Configurações. Não conte com Wi-Fi no Pi 5 nesta versão |

Em todas: sem modo ponto de acesso (AP), sem Wi-Fi
Direct, sem roaming prometido entre pontos de acesso, e
sem garantia de velocidade — o transporte SDIO é por
polling, sem DMA, e nenhum débito foi medido em placa
real.

## Firmware: onde está e o que não fazer

A imagem SD já traz, em `/Sistema/Firmware/`, o trio
oficial da placa (`.bin` + `.clm_blob` + `.txt` de NVRAM,
com o nome específico do modelo) e as licenças Cypress/
Synaptics correspondentes. Não é preciso descarregar
nada. Não apague, renomeie nem misture arquivos de chips
diferentes: sem o trio certo, a seção Wi-Fi diz
«Firmware em falta em /Sistema/Firmware» e não tenta
ligar. O endereço MAC usado é o único da placa (derivado
do MAC/serial do Pi), nunca o placeholder igual em todas
as placas que vem no `.txt` oficial.

## Quando não liga: ler o estado

- **«Firmware em falta em /Sistema/Firmware»** — o trio
  da placa não está no cartão (imagem antiga ou arquivos
  apagados). Grave a imagem v0.12 da placa certa.
- **«Chip Wi-Fi não respondeu (WL_ON/pinos?)»** — o chip
  não respondeu à enumeração SDIO. No Pi 5 é o esperado
  nesta versão (ver tabela). Num CM4, confirme que é a
  variante com wireless.
- **«Placa diferente da imagem: Wi-Fi recusado»** — o
  kernel gravado não é o da placa detetada; grave a
  imagem da placa (ou a `all`).
- **«Ligação recusada (senha/rede?)» / «Handshake WPA
  falhou»** — senha errada, rede fora de alcance ou
  ponto de acesso a recusar. Confira a senha com
  **Mostrar** e aproxime-se do roteador.
- **«WPA3: SAE externo do firmware não suportado
  ainda»** — rede WPA3-only; ligue a uma rede WPA2 ou
  mista, ou ponha o roteador em modo misto WPA2/WPA3.
- **«Segurança não suportada (WEP/enterprise)»** — rede
  fora do âmbito acima.
- **Associado mas «a obter IP...» sem fim** — DHCP sem
  resposta; confirme o DHCP do roteador ou use
  **Avançado (IP manual)**.
- **Nenhuma rede na lista** — toque em **Atualizar**;
  no Pi 3B lembre que só há 2,4 GHz; com o país fixo em
  PT, canais fora da matriz portuguesa não aparecem.

## O que foi provado (e o que não foi)

Provado no PC, sem placa real:

- o driver FullMAC (`wifi.S`) contra um **modelo Python
  do chip** no Unicorn: enumeração, upload de firmware/
  NVRAM/CLM, SDPCM/BCDC, scan com parse de segurança,
  associação aberta/WPA2/WPA3/mista no modelo, TX/RX e
  erros (`tools/test_wifi_driver.py`);
- a criptografia WPA2/WPA3 (`wifi_wpa.S`) contra
  **vetores oficiais** (SHA-1/HMAC/PBKDF2, PMK do exemplo
  IEEE, AES-CMAC, keywrap) e referências independentes
  para PTK/MIC/SAE (`tools/test_wifi_wpa.py`);
- o conteúdo das imagens SD: trio de firmware certo por
  placa em `/Sistema/Firmware`, licenças e hashes
  (`tools/test_wifi_firmware_imagem.py`), e o SDHOST do
  Pi 3 contra modelo de registos (`tools/test_sdhost.py`)
  e no arranque QEMU `raspi3b`.

Não provado: rádio, antena, tempos elétricos do SDIO,
o firmware real a responder, associação a um roteador
real, DHCP real por Wi-Fi, débito e estabilidade. O QEMU
não modela o chip Wi-Fi. Só o primeiro teste em placa
real — com o registro do estado/erro que a interface
mostrar — transforma «escrito» em «provado».

Desenvolvido por tiagoclc.
