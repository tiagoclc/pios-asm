/* ola_c.c - exemplo .pia em C (SDK sdk/pios.h).
 * Janela e widgets do sistema; zero codigo de janela.
 * Textos em Latin-1 (\341 = a com acento, \343 = a com til).
 * Compilar e empacotar: ver docs/PIA.md (seccao C). */
#include "../sdk/pios.h"

static int ligado = 1;
static int volume = 80;
static int cliques = 0;
static char estado[64] = "Rede: n\343o testada";
static char rede_buf[2048];

static char *copia(char *dst, const char *src) {
    while (*src) *dst++ = *src++;
    return dst;
}
static char *numero(char *dst, int valor) {
    char tmp[12];
    int n = 0;
    if (valor == 0) tmp[n++] = '0';
    while (valor > 0) {
        tmp[n++] = (char)('0' + valor % 10);
        valor /= 10;
    }
    while (n > 0) *dst++ = tmp[--n];
    return dst;
}

static int desenhar(const PiosApi *api, int largura, int altura) {
    char buf[64];
    char *fim;
    (void)largura; (void)altura;
    api->limpar(PIOS_COR_PAPEL);
    api->texto(24, 20, "Ol\341, PiOS! (C)", PIOS_COR_TINTA, PIOS_TEXTO_TITULO);
    api->texto(24, 54, "Janela e widgets do sistema, sem c\363digo de janela.",
               PIOS_COR_SUAVE, PIOS_TEXTO_CORPO);
    api->widget_painel(24, 84, 472, 120);
    api->widget_botao(44, 104, 180, 40, "Tocar som", PIOS_BOTAO_DESTAQUE);
    api->widget_alternador(44, 160, ligado);
    api->texto(108, 166, "Som ligado", PIOS_COR_TINTA, PIOS_TEXTO_CORPO);
    fim = numero(copia(buf, "Cliques: "), cliques);
    *fim = 0;
    api->texto(320, 166, buf, PIOS_COR_SUAVE, PIOS_TEXTO_CORPO);
    api->widget_deslizante(44, 224, 300, volume);
    fim = numero(copia(buf, "Volume "), volume);
    *fim = 0;
    api->texto(364, 230, buf, PIOS_COR_TINTA, PIOS_TEXTO_CORPO);
    api->widget_botao(44, 288, 180, 40, "Testar rede", PIOS_BOTAO_PRIMARIO);
    api->texto(240, 298, estado, PIOS_COR_SUAVE, PIOS_TEXTO_CORPO);
    api->texto(24, 344, "Teclas: q sai, + e - ajustam o volume.",
               PIOS_COR_SUAVE, PIOS_TEXTO_PEQUENO);
    return 1;
}

static int dentro(int x, int y, int rx, int ry, int rw, int rh) {
    return x >= rx && x < rx + rw && y >= ry && y < ry + rh;
}

static int clique(const PiosApi *api, int x, int y, int botao, int pressionado) {
    char *fim;
    int r;
    if (botao != 0 || !pressionado) return 0;
    if (dentro(x, y, 44, 104, 180, 40)) {
        cliques++;
        if (ligado) api->som_tom(880, 150);
        return 1;
    }
    if (dentro(x, y, 44, 160, 52, 30)) {
        ligado = !ligado;
        return 1;
    }
    if (dentro(x, y, 44, 224, 300, 30)) {
        volume = (x - 44) * 100 / 300;
        if (volume > 100) volume = 100;
        api->som_volume_definir(volume);
        return 1;
    }
    if (dentro(x, y, 44, 288, 180, 40)) {
        r = api->rede_http_get("http://example.com/", rede_buf,
                               (int)sizeof(rede_buf), 8000);
        if (r >= 0) {
            fim = copia(estado, "Rede: OK, ");
            fim = numero(fim, r);
            fim = copia(fim, " bytes");
        } else {
            fim = copia(estado, "Rede: erro -");
            fim = numero(fim, -r);
        }
        *fim = 0;
        return 1;
    }
    return 0;
}

static int tecla(const PiosApi *api, int t) {
    if (t == 'q' || t == PIOS_TECLA_ESC) api->sair(0);
    if (t == '+') {
        volume += 10;
        if (volume > 100) volume = 100;
        api->som_volume_definir(volume);
        return 1;
    }
    if (t == '-') {
        volume -= 10;
        if (volume < 0) volume = 0;
        api->som_volume_definir(volume);
        return 1;
    }
    return 0;
}

static int fechar(const PiosApi *api) {
    api->som_parar();
    return 1;
}

int pia_entrada(const PiosApi *api, void *base,
                unsigned tamanho_codigo, PiosDesc *desc) {
    (void)api; (void)base; (void)tamanho_codigo;
    desc->largura_inicial = 520;
    desc->altura_inicial = 380;
    desc->largura_minima = 420;
    desc->altura_minima = 320;
    desc->desenhar = desenhar;
    desc->clique = clique;
    desc->tecla = tecla;
    desc->fechar = fechar;
    return 0;
}
