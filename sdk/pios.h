/* pios.h - SDK C para aplicativos .pia do PiOS-ASM (v0.7)
 *
 * Um app .pia nao cria janela: o sistema da a janela
 * (titulo, fechar/minimizar/maximizar, sombra, arrastar,
 * redimensionar, Alt+Tab, dock) e chama os callbacks do
 * app. O app so desenha na area de conteudo, com
 * coordenadas relativas ao conteudo, usando os widgets e
 * servicos do sistema pela tabela PiosApi.
 *
 * Entrada obrigatoria (simbolo pia_entrada):
 *   int pia_entrada(const PiosApi *api, void *base,
 *                   unsigned tamanho_codigo, PiosDesc *desc);
 * Preencher desc (desenhar obrigatorio) e devolver 0.
 *
 * Compilar (freestanding, sem libc do sistema):
 *   clang --target=aarch64-none-elf -O2 -ffreestanding \
 *     -nostdlib -fno-pic -c app.c -o app.o
 *   clang --target=aarch64-none-elf -O2 -ffreestanding \
 *     -nostdlib -fno-pic -fno-builtin -c sdk/libc_min.c \
 *     -o libc_min.o
 *   ld.lld -T sdk/pia.ld app.o libc_min.o -o app.elf
 *   python3 tools/make_pia.py --elf app.elf --nome "Meu App" \
 *     --versao 1.0 --autor "Eu" --saida meu-app.pia
 * libc_min.c e a libc minima do SDK (memcpy/memset/strlen
 * e afins, prototipos no fim deste arquivo); sem ela, so
 * liga codigo que nao precise dessas funcoes - e o
 * compilador pode pedi-las por sua conta. Receita completa
 * e provada: sdk/COMPILAR.md. Textos desenhados: Latin-1
 * (a fonte do sistema nao e UTF-8); nome do pacote: UTF-8.
 * Ver docs/PIA.md.
 * Desenvolvido por tiagoclc
 */
#ifndef PIOS_H
#define PIOS_H

typedef unsigned char pios_u8;
typedef unsigned short pios_u16;
typedef unsigned int pios_u32;
typedef unsigned long pios_u64;
typedef int pios_i32;

#define PIOS_API_VERSAO 1
#define PIOS_BASE 0x08000000u
#define PIOS_AREA_TAMANHO 0x00400000u
#define PIOS_CODIGO_MAX 1048576u

/* Erros (retornos negativos) */
#define PIOS_OK 0
#define PIOS_ERRO_MAGIC (-1)
#define PIOS_ERRO_TAMANHO (-2)
#define PIOS_ERRO_API (-3)
#define PIOS_ERRO_CHECKSUM (-4)
#define PIOS_ERRO_NOME (-5)
#define PIOS_ERRO_CODIGO (-6)
#define PIOS_ERRO_ICONE (-7)
#define PIOS_ERRO_ARQUIVO (-8)
#define PIOS_ERRO_NAO_ENCONTRADO (-9)
#define PIOS_ERRO_OCUPADO_APP (-11)
#define PIOS_ERRO_RECUSOU (-12)
#define PIOS_ERRO_NAO_SUPORTADO (-20)
#define PIOS_ERRO_TLS_LEGADO (-21) /* antigo: HTTPS indisponivel;
                                      ja nao e devolvido (v0.10) */
#define PIOS_ERRO_SEM_REDE (-22)
#define PIOS_ERRO_TEMPO (-23)
#define PIOS_ERRO_PEDIDO (-24)
#define PIOS_ERRO_OCUPADO (-25)
#define PIOS_ERRO_DNS (-26)
#define PIOS_ERRO_LIGACAO (-27)
#define PIOS_ERRO_HTTP (-28)
#define PIOS_ERRO_CERT_VALIDADE (-29) /* expirado/ainda nao valido */
#define PIOS_ERRO_CERT_NOME (-30)     /* nao corresponde ao servidor */
#define PIOS_ERRO_CERT_CONFIANCA (-31)/* cadeia/assinatura nao confiavel */
#define PIOS_ERRO_CONEXAO_SEGURA (-32)/* falha TLS generica */
#define PIOS_ERRO_SEM_DATA (-33)      /* data/hora por acertar (NTP):
                                         sem verificar validade */
/* Retorno reservado dos callbacks: pedir para fechar */
#define PIOS_FECHAR 2
/* desc.flags */
#define PIOS_FLAG_TICK 1u          /* quer callback tick */
/* Teclas especiais (callback tecla / ler_tecla) */
#define PIOS_TECLA_CIMA 256
#define PIOS_TECLA_BAIXO 257
#define PIOS_TECLA_ESQUERDA 258
#define PIOS_TECLA_DIREITA 259
#define PIOS_TECLA_ESC 27
#define PIOS_TECLA_ENTER 13
/* Estilos de widget_botao */
#define PIOS_BOTAO_PRIMARIO 0
#define PIOS_BOTAO_SECUNDARIO 1
#define PIOS_BOTAO_DESTRUTIVO 2
#define PIOS_BOTAO_DESTAQUE 3
#define PIOS_BOTAO_FANTASMA_ESCURO 4
#define PIOS_BOTAO_FANTASMA_CLARO 5
/* Tamanhos de texto */
#define PIOS_TEXTO_PEQUENO 0
#define PIOS_TEXTO_CORPO 1
#define PIOS_TEXTO_TITULO 2
/* Cores do sistema (0x00RRGGBB) */
#define PIOS_COR_TINTA 0x0017323Bu
#define PIOS_COR_SUAVE 0x005F747Au
#define PIOS_COR_PAPEL 0x00F2EDE3u
#define PIOS_COR_BRANCO 0x00FFFFFFu
#define PIOS_COR_PETROLEO 0x000E4A5Au
#define PIOS_COR_AMBAR 0x00E88B3Au
#define PIOS_COR_VERDE 0x001E7A4Fu
#define PIOS_COR_CORAL 0x00D94F3Du

typedef struct PiosApi PiosApi;

/* Callbacks: desenhar obrigatorio, os outros podem ser 0.
 * Retornos: 0 ignorou, 1 consumiu/redesenhar, PIOS_FECHAR
 * pede para fechar a janela. fechar: 1 pode, 0 veta. */
typedef int (*PiosDesenhar)(const PiosApi *api, int largura, int altura);
typedef int (*PiosClique)(const PiosApi *api, int x, int y,
                          int botao, int pressionado);
typedef int (*PiosTecla)(const PiosApi *api, int tecla);
typedef int (*PiosRedimensionar)(const PiosApi *api, int largura, int altura);
typedef int (*PiosFechar)(const PiosApi *api);
typedef int (*PiosTick)(const PiosApi *api, int ms_desde_ultimo);
/* roda: x/y relativos ao conteudo, delta>0 = rodar p/ cima.
 * Sem este callback, a roda chega como setas cima/baixo. */
typedef int (*PiosRoda)(const PiosApi *api, int x, int y, int delta);

typedef struct {
    pios_u32 tamanho;              /* 128 */
    pios_u32 largura_inicial;      /* conteudo, 240..960 */
    pios_u32 altura_inicial;       /* conteudo, 160..620 */
    pios_u32 largura_minima;
    pios_u32 altura_minima;
    pios_u32 flags;                /* PIOS_FLAG_* */
    pios_u32 reservado;
    PiosDesenhar desenhar;         /* @32 obrigatorio */
    PiosClique clique;             /* @40 */
    PiosTecla tecla;               /* @48 */
    PiosRedimensionar redimensionar; /* @56 */
    PiosFechar fechar;             /* @64 */
    PiosTick tick;                 /* @72 */
    PiosRoda roda;                 /* @80 roda do mouse (v0.8) */
    pios_u64 reservado2[5];
} PiosDesc;                        /* 128 bytes */

/* Entrada de pasta (listar_pasta / arquivo_info), 288B (PiOSFS v4) */
typedef struct {
    char nome[256];                /* nome base, UTF-8 ate 255B */
    pios_u64 tamanho;              /* @256 */
    pios_u32 id;                   /* @264 */
    pios_u32 tipo;                 /* @268 0 arquivo, 1 pasta */
    pios_i32 pai;                  /* @272 */
    pios_u16 dono;                 /* @276 uid */
    pios_u16 modo;                 /* @278 dono rwx<<6 | outros rwx */
    pios_u32 flags;                /* @280 bit0 = sistema */
    pios_u32 reservado;            /* @284 */
} PiosDirent;

typedef struct {
    pios_u32 hora, minuto, segundo;
    pios_u32 tem_data;             /* sempre 0: sem relogio de data */
} PiosRelogio;

typedef struct {
    pios_u32 pronto;               /* tem IP */
    pios_u32 ligacao;              /* cabo/link */
    pios_u32 velocidade;           /* 10/100 */
    pios_u32 dhcp_estado;          /* 0 parado 1/2 a pedir 3 ok */
    pios_u8 ip[4], mascara[4], gateway[4], dns[4];
    pios_u8 mac[6];
    pios_u16 reservado;
} PiosRedeEstado;                  /* 40 bytes */

typedef struct {
    pios_u32 estado;               /* 0 fechado 1 a ligar 2 ok 3 a fechar */
    pios_u32 fim_do_par;
    pios_u32 erro;                 /* 0 ok 1 timeout 2 RST 3 ARP */
} PiosTcpEstado;

typedef struct {
    pios_u32 presente;
    pios_u32 energia;
    pios_u32 hci_versao, hci_rev, lmp_versao, fabricante;
    pios_u8 endereco[6];
    pios_u16 reservado;
    pios_u32 suporte;              /* 0 = esqueleto HCI apenas */
    pios_u32 reservado2;
} PiosBluetoothEstado;             /* 40 bytes */

/* Tabela API v1 (448 bytes na v0.8; offsets antigos intactos). Nao guardar ponteiros para
 * alem da vida da janela; a tabela e do sistema. */
struct PiosApi {
    pios_u32 api_versao;           /* @0 = 1 */
    pios_u32 tamanho_tabela;       /* @4 = 448 */
    pios_u32 tela_largura;         /* @8 = 1024 */
    pios_u32 tela_altura;          /* @12 = 768 */
    void (*sair)(int codigo);      /* @16 pede fechar; nao retorna ao app */
    void (*pedir_redesenho)(void); /* @24 */
    void (*retangulo)(int x, int y, int w, int h, pios_u32 cor); /* @32 */
    void (*pixel)(int x, int y, pios_u32 cor);                    /* @40 */
    void (*texto)(int x, int y, const char *str, pios_u32 cor,
                  int tamanho);                                   /* @48 Latin-1 */
    void (*limpar)(pios_u32 cor);                                 /* @56 conteudo */
    void (*widget_botao)(int x, int y, int w, int h,
                         const char *rotulo, int estilo);        /* @64 */
    void (*widget_alternador)(int x, int y, int ligado);          /* @72 52x30 */
    void (*widget_deslizante)(int x, int y, int largura,
                              int valor_0_100);                   /* @80 altura 30 */
    void (*widget_progresso)(int x, int y, int w, int h,
                             int porcentagem);                    /* @88 */
    void (*widget_painel)(int x, int y, int w, int h);            /* @96 */
    int (*largura_texto)(const char *str, int tamanho);           /* @104 */
    int (*ler_tecla)(void);        /* @112 tecla ou -1 (fila/serie) */
    void (*ler_rato)(int out[3]);  /* @120 x,y,botoes absolutos */
    int (*arquivo_ler)(const char *caminho, void *buf, int max);  /* @128 bytes/-1 */
    int (*arquivo_gravar)(const char *caminho, const void *buf,
                          int tamanho);                           /* @136 0 ok */
    int (*arquivo_apagar)(const char *caminho);                   /* @144 0 ok */
    int (*pasta_criar)(const char *caminho);                      /* @152 id/-1 */
    int (*listar_pasta)(const char *caminho, PiosDirent *out,
                        int max);                                 /* @160 n/-1 */
    int (*arquivo_info)(const char *caminho, PiosDirent *out);    /* @168 0/-1 */
    int (*som_tom)(int freq_hz, int duracao_ms);                  /* @176 0 ok */
    void (*som_clique)(void);                                     /* @184 */
    void (*som_volume_definir)(int volume_0_100);                 /* @192 */
    int (*som_volume_obter)(void);                                /* @200 */
    int (*som_nota_ligar)(int nota_midi, int velocidade,
                          int onda); /* @208 slot/-1; onda 0 seno 1 quad 2 tri */
    void (*som_nota_desligar)(int nota_midi);                     /* @216 */
    int (*som_amostras)(const void *buf, int frames, int taxa_hz,
                        int bits, int canais);                    /* @224 0 ok */
    void (*som_parar)(void);                                      /* @232 */
    pios_u64 (*tempo_ms)(void);                                   /* @240 */
    void (*dormir_ms)(int ms);     /* @248 bloqueia; prefira tick */
    void (*relogio)(PiosRelogio *out);                            /* @256 */
    int (*rede_estado)(PiosRedeEstado *out);                      /* @264 pronto */
    int (*rede_resolver)(const char *nome, pios_u8 ip_out[4]);    /* @272 0 ok; bloqueia ~6s */
    int (*rede_tcp_conectar)(const pios_u8 ip[4], int porta);     /* @280 0 a ligar */
    int (*rede_tcp_enviar)(const void *buf, int tamanho);         /* @288 aceites */
    int (*rede_tcp_receber)(void *buf, int max);                  /* @296 lidos */
    int (*rede_tcp_estado)(PiosTcpEstado *out);                   /* @304 estado */
    void (*rede_tcp_fechar)(void);                                /* @312 */
    int (*rede_http_get)(const char *url, void *buf, int max,
                         int timeout_ms); /* @320 corpo ou erro; https via TLS 1.3
                         com verificacao de certificado:
                         -29/-30/-31/-32/-33 (ver acima) */
    int (*bluetooth_estado)(PiosBluetoothEstado *out);            /* @328 presente */
    int (*bluetooth_sondar)(void); /* @336 0 ok, 1 sem resposta HCI */
    int (*bluetooth_procurar)(void *out, int max); /* @344 -20 (esqueleto) */
    int (*notificacao)(const char *texto); /* @352 0 enfileirada (Latin-1) */
    void (*janela_origem)(int out[2]);     /* @360 origem absoluta */
    void (*relogio_ajustar)(int segundos); /* @368 +-86400 */
    void (*data_obter)(int out[6]);        /* @376 ano,mes,dia,h,m,s */
    void (*data_definir_base)(int ano, int mes, int dia); /* @384 */
    /* itens[16B]{const char *rotulo; int id; int flags}; a
     * escolha chega ao clique com x=id, y=-2. */
    int (*menu_contextual)(const void *itens, int n);     /* @392 */
    void (*copiar_texto)(const char *str);                /* @400 */
    int (*colar_texto)(char *buf, int max);               /* @408 len */
    /* menus[24B]{const char *rotulo; const void *itens;
     * int n_itens}; desenha a barra; dropdown via menu. */
    void (*barra_menus)(int x, int y, const void *menus,
                        int n);                           /* @416 */
    int (*idioma)(void);  /* @424 0 pt-BR, 1 English */
    int (*hora12)(void);  /* @432 0 = 24h, 1 = 12h */
    int (*ler_roda)(void); /* @440 delta acumulado da roda */
};

/* libc minima do SDK (sdk/libc_min.c): ligar libc_min.o
 * junto do app. Sem malloc/printf - estado estatico e
 * servicos pela tabela acima. */
typedef unsigned long pios_size_t;
void *memcpy(void *dst, const void *src, pios_size_t n);
void *memmove(void *dst, const void *src, pios_size_t n);
void *memset(void *dst, int valor, pios_size_t n);
int memcmp(const void *a, const void *b, pios_size_t n);
pios_size_t strlen(const char *s);
char *strcpy(char *dst, const char *src);
char *strncpy(char *dst, const char *src, pios_size_t n);
char *strcat(char *dst, const char *src);
int strcmp(const char *a, const char *b);
int strncmp(const char *a, const char *b, pios_size_t n);
char *strchr(const char *s, int c);

#endif /* PIOS_H */
