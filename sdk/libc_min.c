/* libc_min.c - libc minima freestanding do SDK PiOS-ASM.
 *
 * Desenvolvido por tiagoclc
 *
 * O PiOS-ASM nao tem libc: um app .pia em C compila com
 * -ffreestanding -nostdlib e so pode usar a tabela PiosApi
 * (sdk/pios.h). Mas o compilador pode emitir chamadas a
 * memcpy/memset/memmove/memcmp por sua conta (copia de
 * estruturas, inicializacao de arrays, etc.), e codigo C
 * normal espera strlen/strcpy/... Este arquivo implementa
 * esse minimo, sem dependencias, para ligar junto do app:
 *
 *   clang --target=aarch64-none-elf -O2 -ffreestanding \
 *     -nostdlib -fno-pic -fno-builtin -c sdk/libc_min.c \
 *     -o libc_min.o
 *   ld.lld -T sdk/pia.ld app.o libc_min.o -o app.elf
 *
 * -fno-builtin e recomendado ao compilar ESTE arquivo
 * (impede o compilador de transformar os lacos em chamadas
 * a si proprios); as implementacoes usam acessos volatile
 * byte a byte, por isso tambem nao recursam sem a flag -
 * so ficam mais lentas. Nao ha malloc/printf/arquivos:
 * estado em variaveis estaticas e servicos pela PiosApi.
 * Ver sdk/COMPILAR.md.
 */

typedef unsigned long pios_size_t;

void *memcpy(void *dst, const void *src, pios_size_t n) {
    volatile unsigned char *d = (volatile unsigned char *)dst;
    const volatile unsigned char *s =
        (const volatile unsigned char *)src;
    while (n--) *d++ = *s++;
    return dst;
}

void *memmove(void *dst, const void *src, pios_size_t n) {
    volatile unsigned char *d = (volatile unsigned char *)dst;
    const volatile unsigned char *s =
        (const volatile unsigned char *)src;
    if (d < s) {
        while (n--) *d++ = *s++;
    } else if (d > s) {
        d += n;
        s += n;
        while (n--) *--d = *--s;
    }
    return dst;
}

void *memset(void *dst, int valor, pios_size_t n) {
    volatile unsigned char *d = (volatile unsigned char *)dst;
    unsigned char v = (unsigned char)valor;
    while (n--) *d++ = v;
    return dst;
}

int memcmp(const void *a, const void *b, pios_size_t n) {
    const volatile unsigned char *x =
        (const volatile unsigned char *)a;
    const volatile unsigned char *y =
        (const volatile unsigned char *)b;
    while (n--) {
        if (*x != *y) return (int)*x - (int)*y;
        x++;
        y++;
    }
    return 0;
}

pios_size_t strlen(const char *s) {
    const volatile char *p = (const volatile char *)s;
    pios_size_t n = 0;
    while (*p++) n++;
    return n;
}

char *strcpy(char *dst, const char *src) {
    volatile char *d = (volatile char *)dst;
    const volatile char *s = (const volatile char *)src;
    while ((*d++ = *s++) != 0) {
    }
    return dst;
}

char *strncpy(char *dst, const char *src, pios_size_t n) {
    volatile char *d = (volatile char *)dst;
    const volatile char *s = (const volatile char *)src;
    pios_size_t i = 0;
    while (i < n && s[i]) {
        d[i] = s[i];
        i++;
    }
    while (i < n) d[i++] = 0;
    return dst;
}

char *strcat(char *dst, const char *src) {
    volatile char *d = (volatile char *)dst;
    const volatile char *s = (const volatile char *)src;
    while (*d) d++;
    while ((*d++ = *s++) != 0) {
    }
    return dst;
}

int strcmp(const char *a, const char *b) {
    const volatile unsigned char *x =
        (const volatile unsigned char *)a;
    const volatile unsigned char *y =
        (const volatile unsigned char *)b;
    while (*x && *x == *y) {
        x++;
        y++;
    }
    return (int)*x - (int)*y;
}

int strncmp(const char *a, const char *b, pios_size_t n) {
    const volatile unsigned char *x =
        (const volatile unsigned char *)a;
    const volatile unsigned char *y =
        (const volatile unsigned char *)b;
    while (n--) {
        if (*x != *y) return (int)*x - (int)*y;
        if (!*x) return 0;
        x++;
        y++;
    }
    return 0;
}

char *strchr(const char *s, int c) {
    const volatile char *p = (const volatile char *)s;
    for (;;) {
        if (*p == (char)c) return (char *)p;
        if (!*p) return (char *)0;
        p++;
    }
}
