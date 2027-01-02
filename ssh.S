.section .text,"ax",@progbits
// ============================================================
// ssh.S - Servidor SSH-2 em assembly AArch64 (v0.11).
//
// Autenticacao decidida pelo utilizador: usuario e senha, so
// guard (papel 2) e administradores (papel 1). Usuario comum
// nao entra, mesmo com a senha certa. Nao ha autenticacao por
// chave do cliente (nada de chave RSA de login). A chave de
// anfitriao Ed25519 e a identidade do servidor: gera-se uma
// vez com a entropia do sistema, guarda-se a semente em
// Sistema/SSH/ssh_host_ed25519_key (formato proprio com CRC
// SHA-256 truncado; caminho protegido/ imutavel para uso
// normal) e reutiliza-se nos arranques seguintes.
//
// Transporte: curve25519-sha256 (+ alias libssh), host key
// ssh-ed25519, cifra aes256-gcm@openssh.com ou
// aes128-gcm@openssh.com, compressao none, strict-kex quando
// o cliente tambem o anuncia. Um cliente de cada vez e um
// canal de sessao: shell interativo com pty, exec, SFTP v3 e
// SCP legado de um arquivo (scp moderno usa SFTP). Sem
// forwarding, sem agente, sem X11, sem chave de cliente.
//
// Ligacao as Configuracoes: cfg_ssh_on/cfg_ssh_port (desligado
// por padrao, porta 22). ssh_poll() e chamado de net_poll();
// ligar/desligar ou mudar a porta reconcilia o listen e fecha
// a sessao atual. Estado para a interface: ssh_status() bits
// 1=escuta 2=cliente 4=autenticado 8=canal 16=erro recente;
// ssh_last_error guarda o ultimo codigo interno.
//
// Limites honestos: nada testado em Pi real; Pi 5 com entropia
// fraca assinalada pela camada TLS; uploads SFTP/SCP ate
// 2 MiB por arquivo (buffer dinamico; escrita PiOSFS e de
// arquivo inteiro), downloads em streaming; sem timestamps
// no PiOSFS (SFTP devolve 0); AES por tabela S-box com fuga
// por cache possivel, como no TLS.
// Creditos do sistema: Desenvolvido por tiagoclc
// ============================================================

.equ SSH_RX_SIZE,      24576
.equ SSH_TX_SIZE,      65536
.equ SSH_PKT_MAX,      16384
.equ SSH_PAYLOAD_MAX,  16384
.equ SSH_CHAN_WINDOW,  16384
.equ SSH_CHAN_MAXPKT,  4096
.equ SSH_FILE_MAX,     2097152
.equ SSH_PATH_MAX,     1024
.equ SSH_AUTH_MAX,     6

// ---------- configuracao / politica (API antiga) ----------
ssh_port_valid:
    cmp     w0, #1
    b.lt    9f
    mov     w1, #65535
    cmp     w0, w1
    b.gt    9f
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

ssh_port_parse:
    mov     w1, #0
    mov     w2, #0
1:  ldrb    w3, [x0, x2]
    cbz     w3, 2f
    cmp     w3, #'0'
    b.lt    9f
    cmp     w3, #'9'
    b.gt    9f
    cmp     w2, #5
    b.ge    9f
    sub     w3, w3, #'0'
    mov     w4, #10
    mul     w1, w1, w4
    add     w1, w1, w3
    add     w2, w2, #1
    b       1b
2:  cbz     w2, 9f
    stp     x19, x30, [sp, #-16]!
    mov     w19, w1
    mov     w0, w1
    bl      ssh_port_valid
    cbz     w0, 8f
    mov     w0, w19
    b       7f
8:  mov     w0, #-1
7:  ldp     x19, x30, [sp], #16
    ret
9:  mov     w0, #-1
    ret

ssh_set_port:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      ssh_port_valid
    cbz     w0, 9f
    adrp    x0, cfg_ssh_port
    add     x0, x0, :lo12:cfg_ssh_port
    str     w19, [x0]
    mov     w0, #0
    b       8f
9:  mov     w0, #-1
8:  ldp     x19, x30, [sp], #16
    ret

ssh_set_enabled:
    cmp     w0, #0
    cset    w0, ne
    adrp    x1, cfg_ssh_on
    add     x1, x1, :lo12:cfg_ssh_on
    str     w0, [x1]
    ret

ssh_role_allowed:
    cmp     w0, #1
    b.lt    9f
    cmp     w0, #2
    b.gt    9f
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// ssh_auth_check: x0=nome x1=senha w2=len -> w0=0 aceita,
// 1 recusa sem distinguir causa. Em sucesso guarda identidade
// em ssh_auth_uid/role/name. Nao mexe na sessao da interface.
ssh_auth_check:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x22, x0                 // nome
    mov     x19, x1                 // senha
    mov     w20, w2                 // len
    cmp     w20, #128
    b.hi    auth_recusa
    bl      users_find
    cmp     w0, #0
    b.lt    auth_dummy
    bl      us_rec
    mov     x21, x0
    ldrb    w0, [x21, #2]
    bl      ssh_role_allowed
    cbz     w0, auth_dummy
    ldrb    w0, [x21, #3]
    tbz     w0, #0, 1f
    b       auth_dummy               // senha inicial por trocar
1:  mov     x0, x19
    mov     w1, w20
    add     x2, x21, #76
    ldr     w3, [x21, #124]
    add     x4, sp, #48
    bl      fs4_pass_hash
    add     x0, sp, #48
    add     x1, x21, #92
    mov     w2, #32
    bl      fs4_ct_equal
    cbz     w0, auth_recusa
    ldrh    w0, [x21]
    adrp    x1, ssh_auth_uid
    add     x1, x1, :lo12:ssh_auth_uid
    str     w0, [x1]
    ldrb    w0, [x21, #2]
    adrp    x1, ssh_auth_role
    add     x1, x1, :lo12:ssh_auth_role
    str     w0, [x1]
    add     x0, x21, #4
    adrp    x1, ssh_auth_name
    add     x1, x1, :lo12:ssh_auth_name
    mov     w2, #32
2:  ldrb    w3, [x0], #1
    strb    w3, [x1], #1
    subs    w2, w2, #1
    b.ne    2b
    mov     w0, #0
    b       auth_ret
auth_dummy:
    mov     x0, x19
    mov     w1, w20
    adrp    x2, ssh_dummy_salt
    add     x2, x2, :lo12:ssh_dummy_salt
    mov     w3, #1000
    add     x4, sp, #48
    bl      fs4_pass_hash
auth_recusa:
    mov     w0, #1
auth_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ---------- utilitarios ----------
ssh_memcpy:                         // x0=dst x1=src x2=len
    mov     x3, #0
1:  cmp     x3, x2
    b.ge    2f
    ldrb    w4, [x1, x3]
    strb    w4, [x0, x3]
    add     x3, x3, #1
    b       1b
2:  ret

ssh_memset:                         // x0=dst w1=val x2=len
    mov     x3, #0
1:  cmp     x3, x2
    b.ge    2f
    strb    w1, [x0, x3]
    add     x3, x3, #1
    b       1b
2:  ret

ssh_strlen:                         // x0=str -> w0
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     w1, w1, #1
    b       1b
2:  mov     w0, w1
    ret

ssh_streq:                          // x0,x1 -> w0=1/0
1:  ldrb    w2, [x0], #1
    ldrb    w3, [x1], #1
    cmp     w2, w3
    b.ne    9f
    cbnz    w2, 1b
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// ssh_eq_n: x0=ptr w1=len x2=cstr -> w0=1/0
ssh_eq_n:
    mov     w3, #0
1:  cmp     w3, w1
    b.ge    2f
    ldrb    w4, [x0, x3]
    ldrb    w5, [x2, x3]
    cmp     w4, w5
    b.ne    9f
    add     w3, w3, #1
    b       1b
2:  ldrb    w4, [x2, x3]
    cbnz    w4, 9f
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// ssh_copy_n: x0=dst w1=max(incl NUL) x2=src w3=len -> w0=len/-1
ssh_copy_n:
    cmp     w3, w1
    b.ge    9f
    mov     w4, #0
1:  cmp     w4, w3
    b.ge    2f
    ldrb    w5, [x2, x4]
    cbz     w5, 9f
    strb    w5, [x0, x4]
    add     w4, w4, #1
    b       1b
2:  strb    wzr, [x0, x4]
    mov     w0, w3
    ret
9:  mov     w0, #-1
    ret

ssh_append_str:                     // x0=dst(end) x1=src -> x0=end
1:  ldrb    w2, [x1], #1
    cbz     w2, 2f
    strb    w2, [x0], #1
    b       1b
2:  ret

ssh_append_mem:                     // x0=dst x1=src w2=len -> x0=end
    mov     w3, #0
1:  cmp     w3, w2
    b.ge    2f
    ldrb    w4, [x1, x3]
    strb    w4, [x0], #1
    add     w3, w3, #1
    b       1b
2:  ret

// ssh_append_u64: x0=dst x1=valor -> x0=end (decimal)
ssh_append_u64:
    sub     sp, sp, #64
    mov     x2, sp
    add     x2, x2, #40
    strb    wzr, [x2]
    cbnz    x1, 1f
    mov     w3, #'0'
    sub     x2, x2, #1
    strb    w3, [x2]
    b       3f
1:  cbz     x1, 3f
    mov     x3, #10
    udiv    x4, x1, x3
    msub    x5, x4, x3, x1
    add     w5, w5, #'0'
    sub     x2, x2, #1
    strb    w5, [x2]
    mov     x1, x4
    b       1b
3:  mov     x1, x2
    str     x30, [sp, #48]
    bl      ssh_append_str
    ldr     x30, [sp, #48]
    add     sp, sp, #64
    ret

ssh_append_dec:                     // x0=dst w1=valor -> x0=end
    mov     x1, x1
    b       ssh_append_u64

// ---------- parser de pacotes ----------
ssh_parse_init:                     // x0=ptr w1=len
    adrp    x2, ssh_p_ptr
    add     x2, x2, :lo12:ssh_p_ptr
    str     x0, [x2]
    add     x0, x0, w1, uxtw
    adrp    x2, ssh_p_end
    add     x2, x2, :lo12:ssh_p_end
    str     x0, [x2]
    adrp    x2, ssh_p_err
    add     x2, x2, :lo12:ssh_p_err
    str     wzr, [x2]
    ret

ssh_p_need:                         // w0=n -> w0=1 ok/0 erro
    adrp    x1, ssh_p_ptr
    add     x1, x1, :lo12:ssh_p_ptr
    ldr     x1, [x1]
    adrp    x2, ssh_p_end
    add     x2, x2, :lo12:ssh_p_end
    ldr     x2, [x2]
    add     x1, x1, w0, uxtw
    cmp     x1, x2
    b.hi    9f
    mov     w0, #1
    ret
9:  adrp    x1, ssh_p_err
    add     x1, x1, :lo12:ssh_p_err
    mov     w0, #1
    str     w0, [x1]
    mov     w0, #0
    ret

ssh_get_u8:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #1
    bl      ssh_p_need
    cbz     w0, 9f
    adrp    x2, ssh_p_ptr
    add     x2, x2, :lo12:ssh_p_ptr
    ldr     x1, [x2]
    ldrb    w0, [x1], #1
    str     x1, [x2]
    b       8f
9:  mov     w0, #-1
8:  ldp     x19, x30, [sp], #16
    ret

ssh_get_u32:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #4
    bl      ssh_p_need
    cbz     w0, 9f
    adrp    x3, ssh_p_ptr
    add     x3, x3, :lo12:ssh_p_ptr
    ldr     x1, [x3]
    ldrb    w0, [x1]
    lsl     w0, w0, #8
    ldrb    w2, [x1, #1]
    orr     w0, w0, w2
    lsl     w0, w0, #8
    ldrb    w2, [x1, #2]
    orr     w0, w0, w2
    lsl     w0, w0, #8
    ldrb    w2, [x1, #3]
    orr     w0, w0, w2
    add     x1, x1, #4
    str     x1, [x3]
    b       8f
9:  mov     w0, #0
8:  ldp     x19, x30, [sp], #16
    ret

ssh_get_u64:                        // -> x0
    stp     x19, x30, [sp, #-16]!
    bl      ssh_get_u32
    mov     x19, x0
    bl      ssh_get_u32
    orr     x0, x0, x19, lsl #32
    ldp     x19, x30, [sp], #16
    ret

// ssh_get_string -> x0=ptr w1=len (erro: ssh_p_err=1)
ssh_get_string:
    stp     x19, x30, [sp, #-16]!
    bl      ssh_get_u32
    mov     w19, w0
    adrp    x0, ssh_p_err
    add     x0, x0, :lo12:ssh_p_err
    ldr     w0, [x0]
    cbnz    w0, 9f
    mov     w0, w19
    bl      ssh_p_need
    cbz     w0, 9f
    adrp    x0, ssh_p_ptr
    add     x0, x0, :lo12:ssh_p_ptr
    ldr     x1, [x0]
    add     x2, x1, w19, uxtw
    str     x2, [x0]
    mov     x0, x1
    mov     w1, w19
    b       8f
9:  mov     x0, #0
    mov     w1, #0
8:  ldp     x19, x30, [sp], #16
    ret

// ssh_get_copy: x0=dst w1=max -> w0=len/-1
ssh_get_copy:
    stp     x19, x20, [sp, #-32]!
    str     x21, [sp, #16]
    str     x30, [sp, #24]
    mov     x19, x0
    mov     w20, w1
    bl      ssh_get_string
    mov     x21, x0
    adrp    x0, ssh_p_err
    add     x0, x0, :lo12:ssh_p_err
    ldr     w0, [x0]
    cbnz    w0, 9f
    mov     x0, x19
    mov     w3, w1
    mov     w1, w20
    mov     x2, x21
    bl      ssh_copy_n
    b       8f
9:  mov     w0, #-1
8:  ldr     x30, [sp, #24]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

ssh_parse_ok:
    adrp    x0, ssh_p_err
    add     x0, x0, :lo12:ssh_p_err
    ldr     w0, [x0]
    cmp     w0, #0
    cset    w0, eq
    ret

// ---------- construtor de pacotes ----------
ssh_build_init:                     // x0=buf w1=cap
    adrp    x2, ssh_b_start
    add     x2, x2, :lo12:ssh_b_start
    str     x0, [x2]
    adrp    x2, ssh_b_ptr
    add     x2, x2, :lo12:ssh_b_ptr
    str     x0, [x2]
    add     x0, x0, w1, uxtw
    adrp    x2, ssh_b_end
    add     x2, x2, :lo12:ssh_b_end
    str     x0, [x2]
    adrp    x2, ssh_b_err
    add     x2, x2, :lo12:ssh_b_err
    str     wzr, [x2]
    ret

ssh_put_bytes:                      // x0=ptr w1=len
    adrp    x2, ssh_b_ptr
    add     x2, x2, :lo12:ssh_b_ptr
    ldr     x3, [x2]
    adrp    x4, ssh_b_end
    add     x4, x4, :lo12:ssh_b_end
    ldr     x4, [x4]
    add     x5, x3, w1, uxtw
    cmp     x5, x4
    b.hi    9f
    mov     w4, #0
1:  cmp     w4, w1
    b.ge    2f
    ldrb    w5, [x0, x4]
    strb    w5, [x3], #1
    add     w4, w4, #1
    b       1b
2:  str     x3, [x2]
    ret
9:  adrp    x2, ssh_b_err
    add     x2, x2, :lo12:ssh_b_err
    mov     w0, #1
    str     w0, [x2]
    ret

ssh_put_u8:                         // w0=byte
    sub     sp, sp, #16
    strb    w0, [sp]
    str     x30, [sp, #8]
    mov     x0, sp
    mov     w1, #1
    bl      ssh_put_bytes
    ldr     x30, [sp, #8]
    add     sp, sp, #16
    ret

ssh_put_u32:                        // w0=valor BE
    sub     sp, sp, #16
    str     x30, [sp, #8]
    lsr     w1, w0, #24
    strb    w1, [sp]
    lsr     w1, w0, #16
    strb    w1, [sp, #1]
    lsr     w1, w0, #8
    strb    w1, [sp, #2]
    strb    w0, [sp, #3]
    mov     x0, sp
    mov     w1, #4
    bl      ssh_put_bytes
    ldr     x30, [sp, #8]
    add     sp, sp, #16
    ret

ssh_put_u64:                        // x0=valor BE
    sub     sp, sp, #32
    str     x30, [sp, #16]
    str     x19, [sp, #24]
    mov     x19, x0
    lsr     x0, x19, #32
    bl      ssh_put_u32
    mov     w0, w19
    bl      ssh_put_u32
    ldr     x19, [sp, #24]
    ldr     x30, [sp, #16]
    add     sp, sp, #32
    ret

ssh_put_string:                     // x0=ptr w1=len
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    mov     w0, w1
    bl      ssh_put_u32
    mov     x0, x19
    mov     w1, w20
    bl      ssh_put_bytes
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

ssh_put_cstr:                       // x0=cstr (como string SSH)
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      ssh_strlen
    mov     w1, w0
    mov     x0, x19
    bl      ssh_put_string
    ldp     x19, x30, [sp], #16
    ret

ssh_build_len:                      // -> w0=len ou -1
    adrp    x0, ssh_b_err
    add     x0, x0, :lo12:ssh_b_err
    ldr     w0, [x0]
    cbnz    w0, 9f
    adrp    x0, ssh_b_ptr
    add     x0, x0, :lo12:ssh_b_ptr
    ldr     x0, [x0]
    adrp    x1, ssh_b_start
    add     x1, x1, :lo12:ssh_b_start
    ldr     x1, [x1]
    sub     x0, x0, x1
    ret
9:  mov     w0, #-1
    ret

// ---------- estado / fila de saida ----------
ssh_set_error:                      // w0=codigo
    adrp    x1, ssh_last_error
    add     x1, x1, :lo12:ssh_last_error
    str     w0, [x1]
    ret

ssh_status:
    mov     w0, #0
    adrp    x1, ssh_listening
    add     x1, x1, :lo12:ssh_listening
    ldr     w1, [x1]
    cbz     w1, 1f
    orr     w0, w0, #1
1:  adrp    x1, ssh_client_handle
    add     x1, x1, :lo12:ssh_client_handle
    ldr     w1, [x1]
    cmp     w1, #0
    b.lt    2f
    orr     w0, w0, #2
2:  adrp    x1, ssh_authed
    add     x1, x1, :lo12:ssh_authed
    ldr     w1, [x1]
    cbz     w1, 3f
    orr     w0, w0, #4
3:  adrp    x1, ssh_chan_open
    add     x1, x1, :lo12:ssh_chan_open
    ldr     w1, [x1]
    cbz     w1, 4f
    orr     w0, w0, #8
4:  adrp    x1, ssh_last_error
    add     x1, x1, :lo12:ssh_last_error
    ldr     w1, [x1]
    cbz     w1, 5f
    orr     w0, w0, #16
5:  ret

ssh_tx_free:                        // -> w0 bytes livres
    adrp    x0, ssh_tx_len
    add     x0, x0, :lo12:ssh_tx_len
    ldr     w0, [x0]
    mov     w1, #SSH_TX_SIZE
    sub     w0, w1, w0
    ret

ssh_tx_compact:
    adrp    x0, ssh_tx_head
    add     x0, x0, :lo12:ssh_tx_head
    ldr     w1, [x0]
    cbz     w1, 9f
    adrp    x2, ssh_tx_len
    add     x2, x2, :lo12:ssh_tx_len
    ldr     w3, [x2]
    sub     w3, w3, w1              // restantes
    adrp    x4, ssh_tx_buf
    add     x4, x4, :lo12:ssh_tx_buf
    add     x5, x4, w1, uxtw
    mov     w6, #0
1:  cmp     w6, w3
    b.ge    2f
    ldrb    w7, [x5, x6]
    strb    w7, [x4, x6]
    add     w6, w6, #1
    b       1b
2:  str     wzr, [x0]
    str     w3, [x2]
9:  ret

// ssh_queue_raw: x0=ptr w1=len -> w0=0/-1
ssh_queue_raw:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    bl      ssh_tx_compact
    bl      ssh_tx_free
    cmp     w20, w0
    b.hi    9f
    adrp    x0, ssh_tx_buf
    add     x0, x0, :lo12:ssh_tx_buf
    adrp    x1, ssh_tx_len
    add     x1, x1, :lo12:ssh_tx_len
    ldr     w2, [x1]
    add     x0, x0, w2, uxtw
    mov     x1, x19
    mov     w2, w20
    bl      ssh_memcpy
    adrp    x0, ssh_tx_len
    add     x0, x0, :lo12:ssh_tx_len
    ldr     w1, [x0]
    add     w1, w1, w20
    str     w1, [x0]
    mov     w0, #0
    b       8f
9:  mov     w0, #-1
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

ssh_flush_tx:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
1:  adrp    x0, ssh_client_handle
    add     x0, x0, :lo12:ssh_client_handle
    ldr     w19, [x0]
    cmp     w19, #0
    b.lt    9f
    adrp    x0, ssh_tx_head
    add     x0, x0, :lo12:ssh_tx_head
    ldr     w20, [x0]
    adrp    x0, ssh_tx_len
    add     x0, x0, :lo12:ssh_tx_len
    ldr     w0, [x0]
    sub     w0, w0, w20
    cbz     w0, 8f
    mov     w2, w0
    mov     w0, w19
    adrp    x1, ssh_tx_buf
    add     x1, x1, :lo12:ssh_tx_buf
    add     x1, x1, w20, uxtw
    bl      tcp_conn_send
    cbz     w0, 8f
    add     w20, w20, w0
    adrp    x0, ssh_tx_head
    add     x0, x0, :lo12:ssh_tx_head
    str     w20, [x0]
    b       1b
8:  bl      ssh_tx_compact
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

ssh_iv_inc:                         // x0=iv12 (BE 96 bits)
    mov     w1, #11
1:  ldrb    w2, [x0, x1]
    add     w2, w2, #1
    strb    w2, [x0, x1]
    and     w2, w2, #255            // 255+1=256: carry p/ byte anterior
    cbnz    w2, 2f
    sub     w1, w1, #1
    cmp     w1, #0
    b.ge    1b
2:  ret

// ssh_send_packet: x0=payload w1=len -> w0=0/-1
// Enquadra (plano ou AES-GCM) e poe na fila TX.
ssh_send_packet:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     w20, w1
    cmp     w20, #SSH_PAYLOAD_MAX
    b.hi    90f
    // padlen: packet_length (1+payload+pad) multiplo de 16
    // quando cifrado AEAD (o campo de comprimento nao conta);
    // em claro, total com comprimento multiplo de 16.
    adrp    x0, ssh_enc_on
    add     x0, x0, :lo12:ssh_enc_on
    ldr     w0, [x0]
    cbz     w0, 10f
    add     w21, w20, #1
    b       11f
10: add     w21, w20, #5
11:
    and     w22, w21, #15
    mov     w23, #16
    sub     w23, w23, w22
    and     w23, w23, #15
    cmp     w23, #4
    b.ge    1f
    add     w23, w23, #16
1:  add     w24, w20, w23
    add     w24, w24, #1            // packet_length
    // cabecalho+payload+padding em ssh_frame_buf
    adrp    x0, ssh_frame_buf
    add     x0, x0, :lo12:ssh_frame_buf
    lsr     w1, w24, #24
    strb    w1, [x0]
    lsr     w1, w24, #16
    strb    w1, [x0, #1]
    lsr     w1, w24, #8
    strb    w1, [x0, #2]
    strb    w24, [x0, #3]
    strb    w23, [x0, #4]
    add     x0, x0, #5
    mov     x1, x19
    mov     w2, w20
    bl      ssh_memcpy
    adrp    x0, ssh_frame_buf
    add     x0, x0, :lo12:ssh_frame_buf
    add     x0, x0, #5
    add     x0, x0, w20, uxtw
    mov     w1, #0
    mov     w2, w23
    bl      ssh_memset              // padding zero (aceite)
    add     w21, w24, #4            // total sem tag
    // garantir espaco na fila antes de cifrar (nao consumir
    // IV/sequencia se o pacote nao puder ser enfileirado)
    adrp    x0, ssh_enc_on
    add     x0, x0, :lo12:ssh_enc_on
    ldr     w0, [x0]
    mov     w9, w21
    cbz     w0, 12f
    add     w9, w9, #16
12: str     w9, [sp, #56]
    bl      ssh_tx_free
    ldr     w9, [sp, #56]
    cmp     w0, w9
    b.ge    13f
    bl      ssh_flush_tx
    bl      ssh_tx_free
    ldr     w9, [sp, #56]
    cmp     w0, w9
    b.lt    90f
13: adrp    x0, ssh_enc_on
    add     x0, x0, :lo12:ssh_enc_on
    ldr     w0, [x0]
    cbz     w0, 5f
    // AES-GCM: AAD=cabecalho, claro=frame+4, tag no fim
    adrp    x0, ssh_send_key
    add     x0, x0, :lo12:ssh_send_key
    adrp    x1, ssh_send_iv
    add     x1, x1, :lo12:ssh_send_iv
    adrp    x2, ssh_frame_buf
    add     x2, x2, :lo12:ssh_frame_buf
    mov     w3, #4
    add     x4, x2, #4
    sub     w5, w21, #4
    adrp    x6, ssh_frame_enc
    add     x6, x6, :lo12:ssh_frame_enc
    add     x6, x6, #4
    add     x7, x6, w5, uxtw
    adrp    x9, ssh_send_keylen
    add     x9, x9, :lo12:ssh_send_keylen
    ldr     w9, [x9]
    cmp     w9, #16
    b.eq    2f
    bl      aes256_gcm_seal
    b       3f
2:  bl      aes128_gcm_seal
3:  adrp    x0, ssh_frame_enc
    add     x0, x0, :lo12:ssh_frame_enc
    adrp    x1, ssh_frame_buf
    add     x1, x1, :lo12:ssh_frame_buf
    mov     x2, #4
    bl      ssh_memcpy
    adrp    x0, ssh_send_iv
    add     x0, x0, :lo12:ssh_send_iv
    bl      ssh_iv_inc
    adrp    x0, ssh_frame_enc
    add     x0, x0, :lo12:ssh_frame_enc
    add     w1, w21, #16
    bl      ssh_queue_raw
    b       6f
5:  adrp    x0, ssh_frame_buf
    add     x0, x0, :lo12:ssh_frame_buf
    mov     w1, w21
    bl      ssh_queue_raw
6:  cbz     w0, 7f
    bl      ssh_flush_tx
    adrp    x0, ssh_enc_on
    add     x0, x0, :lo12:ssh_enc_on
    ldr     w0, [x0]
    cbz     w0, 61f
    adrp    x0, ssh_frame_enc
    add     x0, x0, :lo12:ssh_frame_enc
    add     w1, w21, #16
    bl      ssh_queue_raw
    b       62f
61: adrp    x0, ssh_frame_buf
    add     x0, x0, :lo12:ssh_frame_buf
    mov     w1, w21
    bl      ssh_queue_raw
62: cbnz    w0, 90f
7:  adrp    x0, ssh_seq_out
    add     x0, x0, :lo12:ssh_seq_out
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ssh_send_built: payload construido em ssh_pkt_buf
ssh_send_built:
    stp     x19, x30, [sp, #-16]!
    bl      ssh_build_len
    cmp     w0, #0
    b.lt    9f
    mov     w1, w0
    adrp    x0, ssh_pkt_buf
    add     x0, x0, :lo12:ssh_pkt_buf
    bl      ssh_send_packet
    b       8f
9:  mov     w0, #-1
8:  ldp     x19, x30, [sp], #16
    ret

ssh_build_packet:                   // w0=tipo -> builder pronto
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    adrp    x0, ssh_pkt_buf
    add     x0, x0, :lo12:ssh_pkt_buf
    mov     w1, #SSH_PKT_MAX
    bl      ssh_build_init
    mov     w0, w19
    bl      ssh_put_u8
    ldp     x19, x30, [sp], #16
    ret

// ---------- chave de anfitriao ----------
// ssh_test_set_host_seed: x0=seed32 (so testes; nao grava)
ssh_test_set_host_seed:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    adrp    x0, ssh_host_seed
    add     x0, x0, :lo12:ssh_host_seed
    mov     x1, x19
    mov     x2, #32
    bl      ssh_memcpy
    adrp    x0, ssh_host_seed
    add     x0, x0, :lo12:ssh_host_seed
    adrp    x1, ssh_host_pub
    add     x1, x1, :lo12:ssh_host_pub
    bl      ed25519_public
    adrp    x0, ssh_host_ready
    add     x0, x0, :lo12:ssh_host_ready
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, ssh_host_test
    add     x0, x0, :lo12:ssh_host_test
    str     w1, [x0]
    ldp     x19, x30, [sp], #16
    ret

// ssh_hostkey_load -> w0=0 ok/-1. Le ou gera e grava a semente.
ssh_hostkey_load:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, ssh_host_ready
    add     x0, x0, :lo12:ssh_host_ready
    ldr     w0, [x0]
    cbnz    w0, 80f
    // operacao interna: sem sessao da interface
    adrp    x0, users_internal
    add     x0, x0, :lo12:users_internal
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, ssh_str_hostkey
    add     x0, x0, :lo12:ssh_str_hostkey
    adrp    x1, ssh_host_file
    add     x1, x1, :lo12:ssh_host_file
    mov     w2, #64
    bl      fs_read_path
    mov     w19, w0
    cmp     w19, #56
    b.ne    2f
    adrp    x0, ssh_host_file
    add     x0, x0, :lo12:ssh_host_file
    adrp    x1, ssh_str_hostmagic
    add     x1, x1, :lo12:ssh_str_hostmagic
    mov     w2, #8
    // comparar magic
    mov     w3, #0
1:  cmp     w3, #8
    b.ge    11f
    ldrb    w4, [x0, x3]
    ldrb    w5, [x1, x3]
    cmp     w4, w5
    b.ne    90f
    add     w3, w3, #1
    b       1b
11: // conferir SHA256(magic||seed)[0..15]
    adrp    x0, ssh_host_file
    add     x0, x0, :lo12:ssh_host_file
    mov     x1, #40
    adrp    x2, ssh_tmp_hash
    add     x2, x2, :lo12:ssh_tmp_hash
    bl      fs4_sha256
    adrp    x0, ssh_tmp_hash
    add     x0, x0, :lo12:ssh_tmp_hash
    adrp    x1, ssh_host_file
    add     x1, x1, :lo12:ssh_host_file
    add     x1, x1, #40
    mov     w2, #16
    bl      fs4_ct_equal
    cbz     w0, 90f
    adrp    x0, ssh_host_seed
    add     x0, x0, :lo12:ssh_host_seed
    adrp    x1, ssh_host_file
    add     x1, x1, :lo12:ssh_host_file
    add     x1, x1, #8
    mov     x2, #32
    bl      ssh_memcpy
    b       5f
2:  cmp     w19, #0
    b.ge    90f                     // existe mas invalido: nao regenerar
    // gerar nova
    adrp    x0, ssh_host_seed
    add     x0, x0, :lo12:ssh_host_seed
    mov     w1, #32
    bl      tls_entropy
    cbnz    w0, 90f
    adrp    x0, ssh_str_system
    add     x0, x0, :lo12:ssh_str_system
    bl      fs_mkdir
    adrp    x0, ssh_str_sshdir
    add     x0, x0, :lo12:ssh_str_sshdir
    bl      fs_mkdir
    adrp    x0, ssh_host_file
    add     x0, x0, :lo12:ssh_host_file
    adrp    x1, ssh_str_hostmagic
    add     x1, x1, :lo12:ssh_str_hostmagic
    mov     x2, #8
    bl      ssh_memcpy
    adrp    x0, ssh_host_file
    add     x0, x0, :lo12:ssh_host_file
    add     x0, x0, #8
    adrp    x1, ssh_host_seed
    add     x1, x1, :lo12:ssh_host_seed
    mov     x2, #32
    bl      ssh_memcpy
    adrp    x0, ssh_host_file
    add     x0, x0, :lo12:ssh_host_file
    mov     x1, #40
    adrp    x2, ssh_tmp_hash
    add     x2, x2, :lo12:ssh_tmp_hash
    bl      fs4_sha256
    adrp    x0, ssh_host_file
    add     x0, x0, :lo12:ssh_host_file
    add     x0, x0, #40
    adrp    x1, ssh_tmp_hash
    add     x1, x1, :lo12:ssh_tmp_hash
    mov     x2, #16
    bl      ssh_memcpy
    adrp    x0, ssh_str_hostkey
    add     x0, x0, :lo12:ssh_str_hostkey
    adrp    x1, ssh_host_file
    add     x1, x1, :lo12:ssh_host_file
    mov     w2, #56
    bl      fs_write_path
    cbnz    w0, 90f
5:  adrp    x0, users_internal
    add     x0, x0, :lo12:users_internal
    str     wzr, [x0]
    adrp    x0, ssh_host_seed
    add     x0, x0, :lo12:ssh_host_seed
    adrp    x1, ssh_host_pub
    add     x1, x1, :lo12:ssh_host_pub
    bl      ed25519_public
    adrp    x0, ssh_host_ready
    add     x0, x0, :lo12:ssh_host_ready
    mov     w1, #1
    str     w1, [x0]
80: mov     w0, #0
    b       99f
90: adrp    x0, users_internal
    add     x0, x0, :lo12:users_internal
    str     wzr, [x0]
    mov     w0, #10
    bl      ssh_set_error
    mov     w0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ssh_host_blob: constroi em ssh_host_blob_buf -> w0=len
// Preserva o construtor corrente (pode ser chamado a meio).
ssh_host_blob:
    sub     sp, sp, #64
    stp     x19, x30, [sp]
    adrp    x0, ssh_b_start
    add     x0, x0, :lo12:ssh_b_start
    ldr     x0, [x0]
    str     x0, [sp, #16]
    adrp    x0, ssh_b_ptr
    add     x0, x0, :lo12:ssh_b_ptr
    ldr     x0, [x0]
    str     x0, [sp, #24]
    adrp    x0, ssh_b_end
    add     x0, x0, :lo12:ssh_b_end
    ldr     x0, [x0]
    str     x0, [sp, #32]
    adrp    x0, ssh_b_err
    add     x0, x0, :lo12:ssh_b_err
    ldr     w0, [x0]
    str     w0, [sp, #40]
    adrp    x0, ssh_host_blob_buf
    add     x0, x0, :lo12:ssh_host_blob_buf
    mov     w1, #128
    bl      ssh_build_init
    adrp    x0, ssh_str_ed25519
    add     x0, x0, :lo12:ssh_str_ed25519
    bl      ssh_put_cstr
    adrp    x0, ssh_host_pub
    add     x0, x0, :lo12:ssh_host_pub
    mov     w1, #32
    bl      ssh_put_string
    bl      ssh_build_len
    mov     w19, w0
    ldr     x0, [sp, #16]
    adrp    x1, ssh_b_start
    add     x1, x1, :lo12:ssh_b_start
    str     x0, [x1]
    ldr     x0, [sp, #24]
    adrp    x1, ssh_b_ptr
    add     x1, x1, :lo12:ssh_b_ptr
    str     x0, [x1]
    ldr     x0, [sp, #32]
    adrp    x1, ssh_b_end
    add     x1, x1, :lo12:ssh_b_end
    str     x0, [x1]
    ldr     w0, [sp, #40]
    adrp    x1, ssh_b_err
    add     x1, x1, :lo12:ssh_b_err
    str     w0, [x1]
    mov     w0, w19
    ldp     x19, x30, [sp]
    add     sp, sp, #64
    ret

// ---------- negociacao / troca de chaves ----------
// ssh_list_has: x0=lista w1=len x2=token cstr -> w0=1/0
ssh_list_has:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    mov     w22, #0                 // inicio token
1:  cmp     w22, w20
    b.ge    9f
    mov     w3, w22
2:  cmp     w3, w20
    b.ge    3f
    ldrb    w4, [x19, x3]
    cmp     w4, #','
    b.eq    3f
    add     w3, w3, #1
    b       2b
3:  add     x0, x19, w22, uxtw
    sub     w1, w3, w22
    mov     x2, x21
    str     w3, [sp, #40]
    bl      ssh_eq_n
    cbnz    w0, 8f
    ldr     w3, [sp, #40]
    add     w22, w3, #1
    b       1b
8:  mov     w0, #1
    b       7f
9:  mov     w0, #0
7:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ssh_list_first_eq: x0=lista w1=len x2=token -> w0=1 se 1o token
ssh_list_first_eq:
    mov     w3, #0
1:  cmp     w3, w1
    b.ge    2f
    ldrb    w4, [x0, x3]
    cmp     w4, #','
    b.eq    2f
    add     w3, w3, #1
    b       1b
2:  mov     w1, w3
    b       ssh_eq_n

ssh_send_kexinit:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w0, #20
    bl      ssh_build_packet
    adrp    x0, ssh_cookie
    add     x0, x0, :lo12:ssh_cookie
    mov     w1, #16
    bl      tls_entropy
    cbnz    w0, 9f
    adrp    x0, ssh_cookie
    add     x0, x0, :lo12:ssh_cookie
    mov     w1, #16
    bl      ssh_put_bytes
    adrp    x0, ssh_str_kex_list
    add     x0, x0, :lo12:ssh_str_kex_list
    bl      ssh_put_cstr
    adrp    x0, ssh_str_ed25519
    add     x0, x0, :lo12:ssh_str_ed25519
    bl      ssh_put_cstr
    adrp    x0, ssh_str_cipher_list
    add     x0, x0, :lo12:ssh_str_cipher_list
    bl      ssh_put_cstr
    adrp    x0, ssh_str_cipher_list
    add     x0, x0, :lo12:ssh_str_cipher_list
    bl      ssh_put_cstr
    adrp    x0, ssh_str_mac_list
    add     x0, x0, :lo12:ssh_str_mac_list
    bl      ssh_put_cstr
    adrp    x0, ssh_str_mac_list
    add     x0, x0, :lo12:ssh_str_mac_list
    bl      ssh_put_cstr
    adrp    x0, ssh_str_none
    add     x0, x0, :lo12:ssh_str_none
    bl      ssh_put_cstr
    adrp    x0, ssh_str_none
    add     x0, x0, :lo12:ssh_str_none
    bl      ssh_put_cstr
    adrp    x0, ssh_str_empty
    add     x0, x0, :lo12:ssh_str_empty
    bl      ssh_put_cstr
    adrp    x0, ssh_str_empty
    add     x0, x0, :lo12:ssh_str_empty
    bl      ssh_put_cstr
    mov     w0, #0
    bl      ssh_put_u8               // first_kex_packet_follows
    mov     w0, #0
    bl      ssh_put_u32
    bl      ssh_build_len
    cmp     w0, #0
    b.lt    9f
    mov     w19, w0
    adrp    x0, ssh_i_s
    add     x0, x0, :lo12:ssh_i_s
    adrp    x1, ssh_pkt_buf
    add     x1, x1, :lo12:ssh_pkt_buf
    mov     w2, w19
    bl      ssh_memcpy
    adrp    x0, ssh_i_s_len
    add     x0, x0, :lo12:ssh_i_s_len
    str     w19, [x0]
    bl      ssh_send_built
    b       8f
9:  mov     w0, #-1
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret


// ssh_choose_cipher: x0=lista w1=len -> w0=16/32/0
// Negociacao SSH: primeiro algoritmo da lista do cliente
// que o servidor suporta.
ssh_choose_cipher:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     w21, #0
1:  cmp     w21, w20
    b.ge    90f
    mov     w22, w21
2:  cmp     w22, w20
    b.ge    3f
    ldrb    w0, [x19, x22]
    cmp     w0, #','
    b.eq    3f
    add     w22, w22, #1
    b       2b
3:  add     x0, x19, w21, uxtw
    sub     w1, w22, w21
    adrp    x2, ssh_str_aes256gcm
    add     x2, x2, :lo12:ssh_str_aes256gcm
    str     w22, [sp, #40]
    bl      ssh_eq_n
    ldr     w22, [sp, #40]
    cbnz    w0, 81f
    add     x0, x19, w21, uxtw
    sub     w1, w22, w21
    adrp    x2, ssh_str_aes128gcm
    add     x2, x2, :lo12:ssh_str_aes128gcm
    str     w22, [sp, #40]
    bl      ssh_eq_n
    ldr     w22, [sp, #40]
    cbnz    w0, 82f
    add     w21, w22, #1
    b       1b
81: mov     w0, #32
    b       99f
82: mov     w0, #16
    b       99f
90: mov     w0, #0
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ssh_handle_kexinit: x0=payload w1=len -> w0=0/-1
ssh_handle_kexinit:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    cmp     w1, #4096
    b.hi    90f
    mov     x19, x0
    mov     w20, w1
    adrp    x0, ssh_i_c
    add     x0, x0, :lo12:ssh_i_c
    mov     x1, x19
    mov     w2, w20
    bl      ssh_memcpy
    adrp    x0, ssh_i_c_len
    add     x0, x0, :lo12:ssh_i_c_len
    str     w20, [x0]
    mov     x0, x19
    mov     w1, w20
    bl      ssh_parse_init
    bl      ssh_get_u8
    cmp     w0, #20
    b.ne    90f
    mov     w0, #16
    bl      ssh_p_need
    cbz     w0, 90f
    adrp    x0, ssh_p_ptr
    add     x0, x0, :lo12:ssh_p_ptr
    ldr     x1, [x0]
    add     x1, x1, #16
    str     x1, [x0]
    // listas: kex, hostkey, enc c2s, enc s2c, mac x2, comp x2,
    // lang x2; guardar ponteiros/tamanhos das 4 primeiras + comp
    mov     w21, #0
1:  cmp     w21, #10
    b.ge    2f
    bl      ssh_get_string
    mov     x22, x0
    mov     w23, w1
    bl      ssh_parse_ok
    cbz     w0, 90f
    cmp     w21, #4
    b.ge    11f
    adrp    x0, ssh_nl_ptr
    add     x0, x0, :lo12:ssh_nl_ptr
    str     x22, [x0, w21, uxtw #3]
    adrp    x0, ssh_nl_len
    add     x0, x0, :lo12:ssh_nl_len
    str     w23, [x0, w21, uxtw #2]
    b       12f
11: cmp     w21, #6
    b.lt    12f
    cmp     w21, #8
    b.ge    12f
    sub     w0, w21, #2             // comp c2s->4, s2c->5
    adrp    x1, ssh_nl_ptr
    add     x1, x1, :lo12:ssh_nl_ptr
    str     x22, [x1, w0, uxtw #3]
    adrp    x1, ssh_nl_len
    add     x1, x1, :lo12:ssh_nl_len
    str     w23, [x1, w0, uxtw #2]
12: add     w21, w21, #1
    b       1b
2:  bl      ssh_get_u8
    mov     w24, w0                 // follows
    bl      ssh_get_u32
    bl      ssh_parse_ok
    cbz     w0, 90f
    // kex
    adrp    x0, ssh_nl_ptr
    add     x0, x0, :lo12:ssh_nl_ptr
    ldr     x0, [x0]
    adrp    x1, ssh_nl_len
    add     x1, x1, :lo12:ssh_nl_len
    ldr     w1, [x1]
    adrp    x2, ssh_str_curve
    add     x2, x2, :lo12:ssh_str_curve
    bl      ssh_list_has
    cbnz    w0, 21f
    adrp    x0, ssh_nl_ptr
    add     x0, x0, :lo12:ssh_nl_ptr
    ldr     x0, [x0]
    adrp    x1, ssh_nl_len
    add     x1, x1, :lo12:ssh_nl_len
    ldr     w1, [x1]
    adrp    x2, ssh_str_curve_libssh
    add     x2, x2, :lo12:ssh_str_curve_libssh
    bl      ssh_list_has
    cbz     w0, 90f
21: // host key
    adrp    x0, ssh_nl_ptr
    add     x0, x0, :lo12:ssh_nl_ptr
    ldr     x0, [x0, #8]
    adrp    x1, ssh_nl_len
    add     x1, x1, :lo12:ssh_nl_len
    ldr     w1, [x1, #4]
    adrp    x2, ssh_str_ed25519
    add     x2, x2, :lo12:ssh_str_ed25519
    bl      ssh_list_has
    cbz     w0, 90f
    // cifras: escolher por direcao (recv=c2s idx2, send=s2c idx3)
    mov     w21, #2
22: cmp     w21, #4
    b.ge    23f
    adrp    x0, ssh_nl_ptr
    add     x0, x0, :lo12:ssh_nl_ptr
    ldr     x0, [x0, w21, uxtw #3]
    adrp    x1, ssh_nl_len
    add     x1, x1, :lo12:ssh_nl_len
    ldr     w1, [x1, w21, uxtw #2]
    str     w21, [sp, #72]
    bl      ssh_choose_cipher
    ldr     w21, [sp, #72]
    cbz     w0, 90f
    cmp     w21, #2
    b.ne    223f
    adrp    x1, ssh_pend_recv_keylen
    add     x1, x1, :lo12:ssh_pend_recv_keylen
    str     w0, [x1]
    b       224f
223:adrp    x1, ssh_pend_send_keylen
    add     x1, x1, :lo12:ssh_pend_send_keylen
    str     w0, [x1]
224:add     w21, w21, #1
    b       22b
23: // compressao none nas duas direcoes
    mov     w21, #4
24: cmp     w21, #6
    b.ge    25f
    adrp    x0, ssh_nl_ptr
    add     x0, x0, :lo12:ssh_nl_ptr
    ldr     x0, [x0, w21, uxtw #3]
    adrp    x1, ssh_nl_len
    add     x1, x1, :lo12:ssh_nl_len
    ldr     w1, [x1, w21, uxtw #2]
    adrp    x2, ssh_str_none
    add     x2, x2, :lo12:ssh_str_none
    str     w21, [sp, #72]
    bl      ssh_list_has
    ldr     w21, [sp, #72]
    cbz     w0, 90f
    add     w21, w21, #1
    b       24b
25: // strict-kex?
    adrp    x0, ssh_nl_ptr
    add     x0, x0, :lo12:ssh_nl_ptr
    ldr     x0, [x0]
    adrp    x1, ssh_nl_len
    add     x1, x1, :lo12:ssh_nl_len
    ldr     w1, [x1]
    adrp    x2, ssh_str_strict_c
    add     x2, x2, :lo12:ssh_str_strict_c
    bl      ssh_list_has
    adrp    x1, ssh_strict
    add     x1, x1, :lo12:ssh_strict
    str     w0, [x1]
    // palpite errado a descartar?
    adrp    x0, ssh_discard_guess
    add     x0, x0, :lo12:ssh_discard_guess
    str     wzr, [x0]
    cbz     w24, 26f
    adrp    x0, ssh_nl_ptr
    add     x0, x0, :lo12:ssh_nl_ptr
    ldr     x0, [x0]
    adrp    x1, ssh_nl_len
    add     x1, x1, :lo12:ssh_nl_len
    ldr     w1, [x1]
    adrp    x2, ssh_str_curve
    add     x2, x2, :lo12:ssh_str_curve
    bl      ssh_list_first_eq
    cbnz    w0, 251f
    adrp    x0, ssh_nl_ptr
    add     x0, x0, :lo12:ssh_nl_ptr
    ldr     x0, [x0]
    adrp    x1, ssh_nl_len
    add     x1, x1, :lo12:ssh_nl_len
    ldr     w1, [x1]
    adrp    x2, ssh_str_curve_libssh
    add     x2, x2, :lo12:ssh_str_curve_libssh
    bl      ssh_list_first_eq
    cbz     w0, 252f
251:adrp    x0, ssh_nl_ptr
    add     x0, x0, :lo12:ssh_nl_ptr
    ldr     x0, [x0, #8]
    adrp    x1, ssh_nl_len
    add     x1, x1, :lo12:ssh_nl_len
    ldr     w1, [x1, #4]
    adrp    x2, ssh_str_ed25519
    add     x2, x2, :lo12:ssh_str_ed25519
    bl      ssh_list_first_eq
    cbnz    w0, 26f
252:adrp    x0, ssh_discard_guess
    add     x0, x0, :lo12:ssh_discard_guess
    mov     w1, #1
    str     w1, [x0]
26: mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ssh_hash_string: ctx em ssh_hash_ctx; x0=ptr w1=len
ssh_hash_string:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, ssh_tmp_be32
    add     x0, x0, :lo12:ssh_tmp_be32
    lsr     w1, w20, #24
    strb    w1, [x0]
    lsr     w1, w20, #16
    strb    w1, [x0, #1]
    lsr     w1, w20, #8
    strb    w1, [x0, #2]
    strb    w20, [x0, #3]
    adrp    x0, ssh_hash_ctx
    add     x0, x0, :lo12:ssh_hash_ctx
    adrp    x1, ssh_tmp_be32
    add     x1, x1, :lo12:ssh_tmp_be32
    mov     x2, #4
    bl      tls_sha256_update
    adrp    x0, ssh_hash_ctx
    add     x0, x0, :lo12:ssh_hash_ctx
    mov     x1, x19
    mov     w2, w20
    bl      tls_sha256_update
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ssh_mpint_len: x0=32B BE -> w0=len codificado (sem prefixo)
ssh_mpint_len:
    mov     w1, #0
1:  cmp     w1, #32
    b.ge    2f
    ldrb    w2, [x0, x1]
    cbnz    w2, 3f
    add     w1, w1, #1
    b       1b
2:  mov     w0, #0
    ret
3:  mov     w3, #32
    sub     w3, w3, w1
    ldrb    w2, [x0, x1]
    tbz     w2, #7, 4f
    add     w3, w3, #1
4:  mov     w0, w3
    ret

// ssh_hash_mpint_k: hash do mpint K (ssh_shared)
ssh_hash_mpint_k:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, ssh_shared
    add     x0, x0, :lo12:ssh_shared
    bl      ssh_mpint_len
    mov     w19, w0
    adrp    x0, ssh_tmp_be32
    add     x0, x0, :lo12:ssh_tmp_be32
    lsr     w1, w19, #24
    strb    w1, [x0]
    lsr     w1, w19, #16
    strb    w1, [x0, #1]
    lsr     w1, w19, #8
    strb    w1, [x0, #2]
    strb    w19, [x0, #3]
    adrp    x0, ssh_hash_ctx
    add     x0, x0, :lo12:ssh_hash_ctx
    adrp    x1, ssh_tmp_be32
    add     x1, x1, :lo12:ssh_tmp_be32
    mov     x2, #4
    bl      tls_sha256_update
    cbz     w19, 9f
    // zeros iniciais / byte extra
    mov     w20, #0
1:  cmp     w20, #32
    b.ge    2f
    adrp    x0, ssh_shared
    add     x0, x0, :lo12:ssh_shared
    ldrb    w0, [x0, x20]
    cbnz    w0, 2f
    add     w20, w20, #1
    b       1b
2:  mov     w0, #32
    sub     w0, w0, w20
    cmp     w19, w0
    b.le    3f
    adrp    x0, ssh_hash_ctx
    add     x0, x0, :lo12:ssh_hash_ctx
    adrp    x1, ssh_zero_byte
    add     x1, x1, :lo12:ssh_zero_byte
    mov     x2, #1
    bl      tls_sha256_update
3:  adrp    x0, ssh_hash_ctx
    add     x0, x0, :lo12:ssh_hash_ctx
    adrp    x1, ssh_shared
    add     x1, x1, :lo12:ssh_shared
    add     x1, x1, w20, uxtw
    mov     w2, #32
    sub     w2, w2, w20
    bl      tls_sha256_update
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ssh_derive: w0=letra x1=out w2=len
ssh_derive:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    mov     w22, #0                 // escritos
    // material inicial em ssh_derive_buf: mpintK||H||letra||session
    adrp    x0, ssh_shared
    add     x0, x0, :lo12:ssh_shared
    bl      ssh_mpint_len
    mov     w9, w0
    adrp    x10, ssh_derive_buf
    add     x10, x10, :lo12:ssh_derive_buf
    lsr     w11, w9, #24
    strb    w11, [x10]
    lsr     w11, w9, #16
    strb    w11, [x10, #1]
    lsr     w11, w9, #8
    strb    w11, [x10, #2]
    strb    w9, [x10, #3]
    add     x10, x10, #4
    // copiar mpint sem zeros iniciais (+0 se bit alto)
    mov     w11, #0
1:  cmp     w11, #32
    b.ge    2f
    adrp    x12, ssh_shared
    add     x12, x12, :lo12:ssh_shared
    ldrb    w12, [x12, x11]
    cbnz    w12, 2f
    add     w11, w11, #1
    b       1b
2:  mov     w12, #32
    sub     w12, w12, w11
    cmp     w9, w12
    b.le    3f
    strb    wzr, [x10], #1
3:  cmp     w11, #32
    b.ge    4f
    adrp    x12, ssh_shared
    add     x12, x12, :lo12:ssh_shared
    ldrb    w12, [x12, x11]
    strb    w12, [x10], #1
    add     w11, w11, #1
    b       3b
4:  adrp    x0, ssh_exchange_h
    add     x0, x0, :lo12:ssh_exchange_h
    mov     w1, #32
    mov     x2, x10
    // append manual: dst em x10
    mov     x0, x10
    adrp    x1, ssh_exchange_h
    add     x1, x1, :lo12:ssh_exchange_h
    mov     x2, #32
    bl      ssh_memcpy
    add     x10, x10, #32
    strb    w19, [x10], #1
    mov     x0, x10
    adrp    x1, ssh_session_id
    add     x1, x1, :lo12:ssh_session_id
    mov     x2, #32
    bl      ssh_memcpy
    add     x10, x10, #32
    adrp    x11, ssh_derive_buf
    add     x11, x11, :lo12:ssh_derive_buf
    sub     x10, x10, x11
    str     w10, [sp, #40]          // len inicial
    // primeiro bloco
    adrp    x0, ssh_derive_buf
    add     x0, x0, :lo12:ssh_derive_buf
    mov     w1, w10
    adrp    x2, ssh_derive_block
    add     x2, x2, :lo12:ssh_derive_block
    bl      fs4_sha256
5:  cmp     w22, w21
    b.ge    9f
    sub     w9, w21, w22
    cmp     w9, #32
    b.le    6f
    mov     w9, #32
6:  add     x0, x20, w22, uxtw
    adrp    x1, ssh_derive_block
    add     x1, x1, :lo12:ssh_derive_block
    mov     w2, w9
    str     w9, [sp, #44]
    bl      ssh_memcpy
    ldr     w9, [sp, #44]
    add     w22, w22, w9
    cmp     w22, w21
    b.ge    9f
    // bloco seguinte: SHA256(mpintK||H||bloco anterior)
    ldr     w10, [sp, #40]
    sub     w10, w10, #33           // ate ao fim de H
    adrp    x0, ssh_derive_buf
    add     x0, x0, :lo12:ssh_derive_buf
    add     x0, x0, w10, uxtw
    adrp    x1, ssh_derive_block
    add     x1, x1, :lo12:ssh_derive_block
    mov     x2, #32
    bl      ssh_memcpy
    ldr     w10, [sp, #40]
    sub     w10, w10, #33
    add     w10, w10, #32
    adrp    x0, ssh_derive_buf
    add     x0, x0, :lo12:ssh_derive_buf
    mov     w1, w10
    adrp    x2, ssh_derive_block
    add     x2, x2, :lo12:ssh_derive_block
    bl      fs4_sha256
    b       5b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

ssh_derive_keys:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #'A'
    adrp    x1, ssh_pend_recv_iv
    add     x1, x1, :lo12:ssh_pend_recv_iv
    mov     w2, #12
    bl      ssh_derive
    mov     w0, #'B'
    adrp    x1, ssh_pend_send_iv
    add     x1, x1, :lo12:ssh_pend_send_iv
    mov     w2, #12
    bl      ssh_derive
    mov     w0, #'C'
    adrp    x1, ssh_pend_recv_key
    add     x1, x1, :lo12:ssh_pend_recv_key
    adrp    x2, ssh_pend_recv_keylen
    add     x2, x2, :lo12:ssh_pend_recv_keylen
    ldr     w2, [x2]
    bl      ssh_derive
    mov     w0, #'D'
    adrp    x1, ssh_pend_send_key
    add     x1, x1, :lo12:ssh_pend_send_key
    adrp    x2, ssh_pend_send_keylen
    add     x2, x2, :lo12:ssh_pend_send_keylen
    ldr     w2, [x2]
    bl      ssh_derive
    ldp     x19, x30, [sp], #16
    ret

// ssh_handle_kexdh: x0=payload w1=len -> w0=0/-1
ssh_handle_kexdh:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    bl      ssh_parse_init
    bl      ssh_get_u8
    cmp     w0, #30
    b.ne    90f
    bl      ssh_get_string
    cmp     w1, #32
    b.ne    90f
    mov     x21, x0
    bl      ssh_parse_ok
    cbz     w0, 90f
    adrp    x0, ssh_q_c
    add     x0, x0, :lo12:ssh_q_c
    mov     x1, x21
    mov     x2, #32
    bl      ssh_memcpy
    adrp    x0, ssh_eph_priv
    add     x0, x0, :lo12:ssh_eph_priv
    mov     w1, #32
    bl      tls_entropy
    cbnz     w0, 90f
    adrp    x0, ssh_q_s
    add     x0, x0, :lo12:ssh_q_s
    adrp    x1, ssh_eph_priv
    add     x1, x1, :lo12:ssh_eph_priv
    adrp    x2, ssh_x25519_base
    add     x2, x2, :lo12:ssh_x25519_base
    bl      crypto_x25519
    cbnz     w0, 90f
    adrp    x0, ssh_shared
    add     x0, x0, :lo12:ssh_shared
    adrp    x1, ssh_eph_priv
    add     x1, x1, :lo12:ssh_eph_priv
    adrp    x2, ssh_q_c
    add     x2, x2, :lo12:ssh_q_c
    bl      crypto_x25519
    cbnz     w0, 90f
    // H
    adrp    x0, ssh_hash_ctx
    add     x0, x0, :lo12:ssh_hash_ctx
    bl      tls_sha256_init
    adrp    x0, ssh_v_c
    add     x0, x0, :lo12:ssh_v_c
    bl      ssh_strlen
    mov     w1, w0
    adrp    x0, ssh_v_c
    add     x0, x0, :lo12:ssh_v_c
    bl      ssh_hash_string
    adrp    x0, ssh_str_banner
    add     x0, x0, :lo12:ssh_str_banner
    bl      ssh_strlen
    mov     w1, w0
    adrp    x0, ssh_str_banner
    add     x0, x0, :lo12:ssh_str_banner
    bl      ssh_hash_string
    adrp    x0, ssh_i_c
    add     x0, x0, :lo12:ssh_i_c
    adrp    x1, ssh_i_c_len
    add     x1, x1, :lo12:ssh_i_c_len
    ldr     w1, [x1]
    bl      ssh_hash_string
    adrp    x0, ssh_i_s
    add     x0, x0, :lo12:ssh_i_s
    adrp    x1, ssh_i_s_len
    add     x1, x1, :lo12:ssh_i_s_len
    ldr     w1, [x1]
    bl      ssh_hash_string
    bl      ssh_host_blob
    mov     w1, w0
    adrp    x0, ssh_host_blob_buf
    add     x0, x0, :lo12:ssh_host_blob_buf
    bl      ssh_hash_string
    adrp    x0, ssh_q_c
    add     x0, x0, :lo12:ssh_q_c
    mov     w1, #32
    bl      ssh_hash_string
    adrp    x0, ssh_q_s
    add     x0, x0, :lo12:ssh_q_s
    mov     w1, #32
    bl      ssh_hash_string
    bl      ssh_hash_mpint_k
    adrp    x0, ssh_hash_ctx
    add     x0, x0, :lo12:ssh_hash_ctx
    adrp    x1, ssh_exchange_h
    add     x1, x1, :lo12:ssh_exchange_h
    bl      tls_sha256_final
    adrp    x0, ssh_session_valid
    add     x0, x0, :lo12:ssh_session_valid
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, ssh_session_id
    add     x0, x0, :lo12:ssh_session_id
    adrp    x1, ssh_exchange_h
    add     x1, x1, :lo12:ssh_exchange_h
    mov     x2, #32
    bl      ssh_memcpy
    adrp    x0, ssh_session_valid
    add     x0, x0, :lo12:ssh_session_valid
    mov     w1, #1
    str     w1, [x0]
1:  bl      ssh_derive_keys
    // assinar H
    adrp    x0, ssh_host_seed
    add     x0, x0, :lo12:ssh_host_seed
    adrp    x1, ssh_exchange_h
    add     x1, x1, :lo12:ssh_exchange_h
    mov     x2, #32
    adrp    x3, ssh_sig
    add     x3, x3, :lo12:ssh_sig
    bl      ed25519_sign
    cbnz     w0, 90f
    // resposta 31
    mov     w0, #31
    bl      ssh_build_packet
    bl      ssh_host_blob
    mov     w1, w0
    adrp    x0, ssh_host_blob_buf
    add     x0, x0, :lo12:ssh_host_blob_buf
    bl      ssh_put_string
    adrp    x0, ssh_q_s
    add     x0, x0, :lo12:ssh_q_s
    mov     w1, #32
    bl      ssh_put_string
    // blob da assinatura construido em ssh_sig_blob
    adrp    x0, ssh_sig_blob
    add     x0, x0, :lo12:ssh_sig_blob
    mov     w1, #128
    bl      ssh_build_init
    adrp    x0, ssh_str_ed25519
    add     x0, x0, :lo12:ssh_str_ed25519
    bl      ssh_put_cstr
    adrp    x0, ssh_sig
    add     x0, x0, :lo12:ssh_sig
    mov     w1, #64
    bl      ssh_put_string
    bl      ssh_build_len
    cmp     w0, #0
    b.lt    90f
    mov     w21, w0
    // retomar builder do pacote: reconstruir 31 inteiro
    mov     w0, #31
    bl      ssh_build_packet
    bl      ssh_host_blob
    mov     w1, w0
    adrp    x0, ssh_host_blob_buf
    add     x0, x0, :lo12:ssh_host_blob_buf
    bl      ssh_put_string
    adrp    x0, ssh_q_s
    add     x0, x0, :lo12:ssh_q_s
    mov     w1, #32
    bl      ssh_put_string
    adrp    x0, ssh_sig_blob
    add     x0, x0, :lo12:ssh_sig_blob
    mov     w1, w21
    bl      ssh_put_string
    bl      ssh_send_built
    cbnz     w0, 90f
    // NEWKEYS (ainda com cifra antiga/sem cifra)
    mov     w0, #21
    bl      ssh_build_packet
    bl      ssh_send_built
    cbnz     w0, 90f
    // ligar cifra de envio com chaves pendentes
    adrp    x0, ssh_send_key
    add     x0, x0, :lo12:ssh_send_key
    adrp    x1, ssh_pend_send_key
    add     x1, x1, :lo12:ssh_pend_send_key
    mov     x2, #32
    bl      ssh_memcpy
    adrp    x0, ssh_send_iv
    add     x0, x0, :lo12:ssh_send_iv
    adrp    x1, ssh_pend_send_iv
    add     x1, x1, :lo12:ssh_pend_send_iv
    mov     x2, #12
    bl      ssh_memcpy
    adrp    x0, ssh_pend_send_keylen
    add     x0, x0, :lo12:ssh_pend_send_keylen
    ldr     w0, [x0]
    adrp    x1, ssh_send_keylen
    add     x1, x1, :lo12:ssh_send_keylen
    str     w0, [x1]
    adrp    x0, ssh_enc_on
    add     x0, x0, :lo12:ssh_enc_on
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, ssh_strict
    add     x0, x0, :lo12:ssh_strict
    ldr     w0, [x0]
    cbz     w0, 2f
    adrp    x0, ssh_first_kex
    add     x0, x0, :lo12:ssh_first_kex
    ldr     w0, [x0]
    cbz     w0, 2f
    adrp    x0, ssh_seq_out
    add     x0, x0, :lo12:ssh_seq_out
    str     wzr, [x0]
2:  mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

ssh_handle_newkeys:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, ssh_recv_key
    add     x0, x0, :lo12:ssh_recv_key
    adrp    x1, ssh_pend_recv_key
    add     x1, x1, :lo12:ssh_pend_recv_key
    mov     x2, #32
    bl      ssh_memcpy
    adrp    x0, ssh_recv_iv
    add     x0, x0, :lo12:ssh_recv_iv
    adrp    x1, ssh_pend_recv_iv
    add     x1, x1, :lo12:ssh_pend_recv_iv
    mov     x2, #12
    bl      ssh_memcpy
    adrp    x0, ssh_pend_recv_keylen
    add     x0, x0, :lo12:ssh_pend_recv_keylen
    ldr     w0, [x0]
    adrp    x1, ssh_recv_keylen
    add     x1, x1, :lo12:ssh_recv_keylen
    str     w0, [x1]
    adrp    x0, ssh_dec_on
    add     x0, x0, :lo12:ssh_dec_on
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, ssh_strict
    add     x0, x0, :lo12:ssh_strict
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, ssh_first_kex
    add     x0, x0, :lo12:ssh_first_kex
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, ssh_seq_in
    add     x0, x0, :lo12:ssh_seq_in
    str     wzr, [x0]
1:  adrp    x0, ssh_first_kex
    add     x0, x0, :lo12:ssh_first_kex
    str     wzr, [x0]
    ldp     x19, x30, [sp], #16
    ret

// ---------- identidade / permissoes / caminhos ----------
// As regras do PiOSFS leem a sessao global da interface. Para
// operacoes remotas, trocar temporariamente para a identidade
// SSH autenticada e repor no fim (poll e sincrono, sem reentrada).
ssh_session_enter:
    adrp    x0, session_uid
    add     x0, x0, :lo12:session_uid
    ldr     w1, [x0]
    adrp    x2, ssh_saved_uid
    add     x2, x2, :lo12:ssh_saved_uid
    str     w1, [x2]
    adrp    x0, session_role
    add     x0, x0, :lo12:session_role
    ldr     w1, [x0]
    adrp    x2, ssh_saved_role
    add     x2, x2, :lo12:ssh_saved_role
    str     w1, [x2]
    adrp    x0, ssh_saved_name
    add     x0, x0, :lo12:ssh_saved_name
    adrp    x1, session_name
    add     x1, x1, :lo12:session_name
    mov     x2, #32
    b       ssh_memcpy

ssh_session_apply:
    stp     x19, x30, [sp, #-16]!
    bl      ssh_session_enter
    adrp    x0, ssh_auth_uid
    add     x0, x0, :lo12:ssh_auth_uid
    ldr     w0, [x0]
    adrp    x1, session_uid
    add     x1, x1, :lo12:session_uid
    str     w0, [x1]
    adrp    x0, ssh_auth_role
    add     x0, x0, :lo12:ssh_auth_role
    ldr     w0, [x0]
    adrp    x1, session_role
    add     x1, x1, :lo12:session_role
    str     w0, [x1]
    adrp    x0, session_name
    add     x0, x0, :lo12:session_name
    adrp    x1, ssh_auth_name
    add     x1, x1, :lo12:ssh_auth_name
    mov     x2, #32
    bl      ssh_memcpy
    adrp    x0, users_internal
    add     x0, x0, :lo12:users_internal
    str     wzr, [x0]
    ldp     x19, x30, [sp], #16
    ret

ssh_session_leave:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, ssh_saved_uid
    add     x0, x0, :lo12:ssh_saved_uid
    ldr     w0, [x0]
    adrp    x1, session_uid
    add     x1, x1, :lo12:session_uid
    str     w0, [x1]
    adrp    x0, ssh_saved_role
    add     x0, x0, :lo12:ssh_saved_role
    ldr     w0, [x0]
    adrp    x1, session_role
    add     x1, x1, :lo12:session_role
    str     w0, [x1]
    adrp    x0, session_name
    add     x0, x0, :lo12:session_name
    adrp    x1, ssh_saved_name
    add     x1, x1, :lo12:ssh_saved_name
    mov     x2, #32
    bl      ssh_memcpy
    ldp     x19, x30, [sp], #16
    ret

// ssh_home_init: cwd/home = /Usuario/<nome> (UTF-8)
ssh_home_init:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, ssh_home
    add     x0, x0, :lo12:ssh_home
    adrp    x1, ssh_str_home_prefix
    add     x1, x1, :lo12:ssh_str_home_prefix
    bl      ssh_append_str
    adrp    x1, ssh_auth_name
    add     x1, x1, :lo12:ssh_auth_name
    bl      ssh_append_str
    strb    wzr, [x0]
    adrp    x0, ssh_cwd
    add     x0, x0, :lo12:ssh_cwd
    adrp    x1, ssh_home
    add     x1, x1, :lo12:ssh_home
    mov     x2, #SSH_PATH_MAX
    bl      ssh_memcpy
    ldp     x19, x30, [sp], #16
    ret

// ssh_normalize_path: x0=entrada cstr x1=saida(1024) -> w0=0/-1
// Relativo a ssh_cwd; "~" e "~/..." = home; "." e ".." resolvidos
// lexicalmente; resultado absoluto sem barra final (raiz "/").
ssh_normalize_path:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // entrada
    mov     x20, x1                 // saida
    mov     x0, x19
    bl      ssh_strlen
    cmp     w0, #1000
    b.hi    90f
    str     w0, [sp, #40]
    adrp    x0, ssh_cwd
    add     x0, x0, :lo12:ssh_cwd
    bl      ssh_strlen
    ldr     w1, [sp, #40]
    add     w0, w0, w1
    add     w0, w0, #1
    cmp     w0, #1000
    b.hi    90f
    adrp    x0, ssh_home
    add     x0, x0, :lo12:ssh_home
    bl      ssh_strlen
    ldr     w1, [sp, #40]
    add     w0, w0, w1
    cmp     w0, #1000
    b.hi    90f
    // montar caminho bruto em ssh_path_raw
    adrp    x21, ssh_path_raw
    add     x21, x21, :lo12:ssh_path_raw
    ldrb    w0, [x19]
    cbz     w0, 1f
    cmp     w0, #'/'
    b.eq    2f
    cmp     w0, #'~'
    b.ne    1f
    ldrb    w0, [x19, #1]
    cbz     w0, 3f
    cmp     w0, #'/'
    b.ne    1f
3:  mov     x0, x21
    adrp    x1, ssh_home
    add     x1, x1, :lo12:ssh_home
    bl      ssh_append_str
    add     x1, x19, #1
    bl      ssh_append_str
    b       4f
1:  mov     x0, x21
    adrp    x1, ssh_cwd
    add     x1, x1, :lo12:ssh_cwd
    bl      ssh_append_str
    mov     w1, #'/'
    strb    w1, [x0], #1
    mov     x1, x19
    bl      ssh_append_str
    b       4f
2:  mov     x0, x21
    mov     x1, x19
    bl      ssh_append_str
4:  strb    wzr, [x0]
    mov     x0, x21
    bl      ssh_strlen
    cmp     w0, #1000
    b.hi    90f
    // normalizar componentes para a saida
    mov     w0, #'/'
    strb    w0, [x20]
    strb    wzr, [x20, #1]
    mov     x22, x21
5:  ldrb    w0, [x22]
    cbz     w0, 80f
    cmp     w0, #'/'
    b.ne    6f
    add     x22, x22, #1
    b       5b
6:  mov     x19, x22                // inicio componente
61: ldrb    w0, [x22]
    cbz     w0, 62f
    cmp     w0, #'/'
    b.eq    62f
    add     x22, x22, #1
    b       61b
62: sub     x21, x22, x19           // len componente
    cmp     x21, #1
    b.ne    63f
    ldrb    w0, [x19]
    cmp     w0, #'.'
    b.eq    5b
63: cmp     x21, #2
    b.ne    64f
    ldrb    w0, [x19]
    cmp     w0, #'.'
    b.ne    64f
    ldrb    w0, [x19, #1]
    cmp     w0, #'.'
    b.ne    64f
    // subir: cortar ultimo componente da saida
    mov     x0, x20
    bl      ssh_strlen
    cmp     w0, #1
    b.le    5b
    sub     w1, w0, #1
65: cmp     w1, #0
    b.le    66f
    ldrb    w2, [x20, x1]
    cmp     w2, #'/'
    b.eq    66f
    sub     w1, w1, #1
    b       65b
66: cbz     w1, 67f
    strb    wzr, [x20, x1]
    b       5b
67: mov     w0, #'/'
    strb    w0, [x20]
    strb    wzr, [x20, #1]
    b       5b
64: // acrescentar componente
    mov     x0, x20
    bl      ssh_strlen
    mov     w1, w0
    add     x0, x20, w1, uxtw
    cmp     w1, #1
    b.le    68f
    mov     w2, #'/'
    strb    w2, [x0], #1
68: mov     x1, x19
    mov     w2, w21
    bl      ssh_append_mem
    strb    wzr, [x0]
    sub     x0, x0, x20
    cmp     x0, #1000
    b.hi    90f
    b       5b
80: mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- canal: saida ----------
ssh_chan_send_raw:                  // w0=tipo(94/95) x1=dados w2=len -> w0=enviados/-1
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    mov     w22, #0
1:  cmp     w22, w21
    b.ge    8f
    adrp    x0, ssh_chan_window
    add     x0, x0, :lo12:ssh_chan_window
    ldr     w0, [x0]
    cbz     w0, 8f
    sub     w9, w21, w22
    cmp     w9, w0
    b.le    2f
    mov     w9, w0
2:  adrp    x0, ssh_chan_maxpkt
    add     x0, x0, :lo12:ssh_chan_maxpkt
    ldr     w0, [x0]
    cmp     w0, #4096
    b.le    3f
    mov     w0, #4096
3:  cmp     w9, w0
    b.le    4f
    mov     w9, w0
4:  cbz     w9, 8f
    str     w9, [sp, #40]
    mov     w0, w19
    bl      ssh_build_packet
    adrp    x0, ssh_chan_remote
    add     x0, x0, :lo12:ssh_chan_remote
    ldr     w0, [x0]
    bl      ssh_put_u32
    cmp     w19, #95
    b.ne    5f
    mov     w0, #1                  // stderr
    bl      ssh_put_u32
5:  add     x0, x20, w22, uxtw
    ldr     w1, [sp, #40]
    bl      ssh_put_string
    bl      ssh_send_built
    cbnz    w0, 8f
    ldr     w9, [sp, #40]
    adrp    x0, ssh_chan_window
    add     x0, x0, :lo12:ssh_chan_window
    ldr     w1, [x0]
    sub     w1, w1, w9
    str     w1, [x0]
    add     w22, w22, w9
    bl      ssh_flush_tx
    b       1b
8:  mov     w0, w22
    cmp     w22, w21
    b.ge    9f
    cmp     w22, #0
    b.gt    9f
    mov     w0, #-1
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// Fila de saida do canal (tipo 94): dados nunca se perdem por
// janela/TX cheios; ssh_out_flush envia quando houver janela e
// espaco TX, chamado do poll e de cada envio.
ssh_out_compact:
    adrp    x0, ssh_out_head
    add     x0, x0, :lo12:ssh_out_head
    ldr     w1, [x0]
    cbz     w1, 9f
    adrp    x2, ssh_out_len
    add     x2, x2, :lo12:ssh_out_len
    ldr     w3, [x2]
    sub     w3, w3, w1
    adrp    x4, ssh_out_buf
    add     x4, x4, :lo12:ssh_out_buf
    add     x5, x4, w1, uxtw
    mov     w6, #0
1:  cmp     w6, w3
    b.ge    2f
    ldrb    w7, [x5, x6]
    strb    w7, [x4, x6]
    add     w6, w6, #1
    b       1b
2:  str     wzr, [x0]
    str     w3, [x2]
9:  ret

ssh_out_flush:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
1:  adrp    x0, ssh_out_len
    add     x0, x0, :lo12:ssh_out_len
    ldr     w19, [x0]
    adrp    x0, ssh_out_head
    add     x0, x0, :lo12:ssh_out_head
    ldr     w20, [x0]
    sub     w19, w19, w20           // restantes
    cbz     w19, 8f
    adrp    x0, ssh_chan_window
    add     x0, x0, :lo12:ssh_chan_window
    ldr     w0, [x0]
    cbz     w0, 9f
    cmp     w19, w0
    b.le    2f
    mov     w19, w0
2:  adrp    x0, ssh_chan_maxpkt
    add     x0, x0, :lo12:ssh_chan_maxpkt
    ldr     w0, [x0]
    cmp     w0, #4096
    b.le    3f
    mov     w0, #4096
3:  cmp     w19, w0
    b.le    4f
    mov     w19, w0
4:  cbz     w19, 9f
    bl      ssh_tx_free
    cmp     w0, #8192
    b.lt    9f
    mov     w0, #94
    bl      ssh_build_packet
    adrp    x0, ssh_chan_remote
    add     x0, x0, :lo12:ssh_chan_remote
    ldr     w0, [x0]
    bl      ssh_put_u32
    adrp    x0, ssh_out_buf
    add     x0, x0, :lo12:ssh_out_buf
    add     x0, x0, w20, uxtw
    mov     w1, w19
    bl      ssh_put_string
    bl      ssh_send_built
    cbnz    w0, 9f
    adrp    x0, ssh_chan_window
    add     x0, x0, :lo12:ssh_chan_window
    ldr     w1, [x0]
    sub     w1, w1, w19
    str     w1, [x0]
    adrp    x0, ssh_out_head
    add     x0, x0, :lo12:ssh_out_head
    ldr     w1, [x0]
    add     w1, w1, w19
    str     w1, [x0]
    bl      ssh_flush_tx
    b       1b
8:  adrp    x0, ssh_out_head
    add     x0, x0, :lo12:ssh_out_head
    str     wzr, [x0]
    adrp    x0, ssh_out_len
    add     x0, x0, :lo12:ssh_out_len
    str     wzr, [x0]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

ssh_win_flush:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, ssh_win_pending
    add     x0, x0, :lo12:ssh_win_pending
    ldr     w19, [x0]
    cbz     w19, 9f
    // SFTP: nao repor janela enquanto houver muito por processar
    // em ssh_sftp_rx, senao o cliente enche o buffer e mata a ligacao.
    adrp    x0, ssh_chan_mode
    add     x0, x0, :lo12:ssh_chan_mode
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    1f
    adrp    x0, ssh_sftp_rx_len
    add     x0, x0, :lo12:ssh_sftp_rx_len
    ldr     w0, [x0]
    cmp     w0, #32768
    b.hi    9f
1:
    bl      ssh_tx_free
    cmp     w0, #4096
    b.lt    9f
    mov     w0, #93
    bl      ssh_build_packet
    adrp    x0, ssh_chan_remote
    add     x0, x0, :lo12:ssh_chan_remote
    ldr     w0, [x0]
    bl      ssh_put_u32
    mov     w0, w19
    bl      ssh_put_u32
    bl      ssh_send_built
    cbnz    w0, 9f
    adrp    x0, ssh_win_pending
    add     x0, x0, :lo12:ssh_win_pending
    str     wzr, [x0]
9:  ldp     x19, x30, [sp], #16
    ret

ssh_chan_send:                      // x0=dados w1=len -> w0=len/-1
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    bl      ssh_out_compact
    adrp    x0, ssh_out_len
    add     x0, x0, :lo12:ssh_out_len
    ldr     w0, [x0]
    add     w0, w0, w20
    mov     w1, #131072
    cmp     w0, w1
    b.hi    90f
    adrp    x0, ssh_out_buf
    add     x0, x0, :lo12:ssh_out_buf
    adrp    x1, ssh_out_len
    add     x1, x1, :lo12:ssh_out_len
    ldr     w1, [x1]
    add     x0, x0, w1, uxtw
    mov     x1, x19
    mov     w2, w20
    bl      ssh_memcpy
    adrp    x0, ssh_out_len
    add     x0, x0, :lo12:ssh_out_len
    ldr     w1, [x0]
    add     w1, w1, w20
    str     w1, [x0]
    bl      ssh_out_flush
    mov     w0, w20
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

ssh_chan_send_err:                  // x0=dados w1=len -> w0
    mov     x2, x1
    mov     x1, x0
    mov     w0, #95
    mov     w2, w2
    b       ssh_chan_send_raw

ssh_chan_text:                      // x0=cstr
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      ssh_strlen
    mov     w1, w0
    mov     x0, x19
    bl      ssh_chan_send
    ldp     x19, x30, [sp], #16
    ret

ssh_chan_text_err:                  // x0=cstr
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      ssh_strlen
    mov     w1, w0
    mov     x0, x19
    bl      ssh_chan_send_err
    ldp     x19, x30, [sp], #16
    ret

// ssh_out_buf_text: texto montado em ssh_text_buf (NUL)
ssh_out_text_buf:
    adrp    x0, ssh_text_buf
    add     x0, x0, :lo12:ssh_text_buf
    b       ssh_chan_text

ssh_chan_reply:                     // w0=1 sucesso / 0 falha
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cbz     w19, 1f
    mov     w0, #99
    b       2f
1:  mov     w0, #100
2:  bl      ssh_build_packet
    adrp    x0, ssh_chan_remote
    add     x0, x0, :lo12:ssh_chan_remote
    ldr     w0, [x0]
    bl      ssh_put_u32
    bl      ssh_send_built
    ldp     x19, x30, [sp], #16
    ret

ssh_chan_exit_status:               // w0=codigo
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    adrp    x0, ssh_exit_sent
    add     x0, x0, :lo12:ssh_exit_sent
    ldr     w0, [x0]
    cbnz    w0, 9f
    bl      ssh_out_flush
    adrp    x0, ssh_out_len
    add     x0, x0, :lo12:ssh_out_len
    ldr     w0, [x0]
    adrp    x1, ssh_out_head
    add     x1, x1, :lo12:ssh_out_head
    ldr     w1, [x1]
    cmp     w0, w1
    b.eq    1f
    adrp    x0, ssh_exit_code
    add     x0, x0, :lo12:ssh_exit_code
    str     w19, [x0]
    adrp    x0, ssh_exit_pending
    add     x0, x0, :lo12:ssh_exit_pending
    mov     w1, #1
    str     w1, [x0]
    b       9f
1:
    mov     w0, #98
    bl      ssh_build_packet
    adrp    x0, ssh_chan_remote
    add     x0, x0, :lo12:ssh_chan_remote
    ldr     w0, [x0]
    bl      ssh_put_u32
    adrp    x0, ssh_str_exit_status
    add     x0, x0, :lo12:ssh_str_exit_status
    bl      ssh_put_cstr
    mov     w0, #0
    bl      ssh_put_u8
    mov     w0, w19
    bl      ssh_put_u32
    bl      ssh_send_built
    cbnz    w0, 2f
    adrp    x0, ssh_exit_sent
    add     x0, x0, :lo12:ssh_exit_sent
    mov     w1, #1
    str     w1, [x0]
    b       9f
2:  // TX cheio: nao perder o exit-status, tentar no proximo poll
    adrp    x0, ssh_exit_code
    add     x0, x0, :lo12:ssh_exit_code
    str     w19, [x0]
    adrp    x0, ssh_exit_pending
    add     x0, x0, :lo12:ssh_exit_pending
    mov     w1, #1
    str     w1, [x0]
9:  ldp     x19, x30, [sp], #16
    ret

ssh_chan_close_send:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, ssh_chan_open
    add     x0, x0, :lo12:ssh_chan_open
    ldr     w0, [x0]
    cbz     w0, 9f
    adrp    x0, ssh_chan_close_sent
    add     x0, x0, :lo12:ssh_chan_close_sent
    ldr     w0, [x0]
    cbnz    w0, 9f
    // exit-status pendente vai antes de EOF/close
    adrp    x0, ssh_exit_pending
    add     x0, x0, :lo12:ssh_exit_pending
    ldr     w0, [x0]
    cbz     w0, 4f
    adrp    x0, ssh_close_pending
    add     x0, x0, :lo12:ssh_close_pending
    mov     w1, #1
    str     w1, [x0]
    b       9f
4:  bl      ssh_out_flush
    adrp    x0, ssh_out_len
    add     x0, x0, :lo12:ssh_out_len
    ldr     w0, [x0]
    adrp    x1, ssh_out_head
    add     x1, x1, :lo12:ssh_out_head
    ldr     w1, [x1]
    cmp     w0, w1
    b.eq    1f
    adrp    x0, ssh_close_pending
    add     x0, x0, :lo12:ssh_close_pending
    mov     w1, #1
    str     w1, [x0]
    b       9f
1:  adrp    x0, ssh_chan_eof_sent
    add     x0, x0, :lo12:ssh_chan_eof_sent
    ldr     w0, [x0]
    cbnz    w0, 2f
    mov     w0, #96
    bl      ssh_build_packet
    adrp    x0, ssh_chan_remote
    add     x0, x0, :lo12:ssh_chan_remote
    ldr     w0, [x0]
    bl      ssh_put_u32
    bl      ssh_send_built
    cbnz    w0, 3f
    adrp    x0, ssh_chan_eof_sent
    add     x0, x0, :lo12:ssh_chan_eof_sent
    mov     w1, #1
    str     w1, [x0]
2:  mov     w0, #97
    bl      ssh_build_packet
    adrp    x0, ssh_chan_remote
    add     x0, x0, :lo12:ssh_chan_remote
    ldr     w0, [x0]
    bl      ssh_put_u32
    bl      ssh_send_built
    cbnz    w0, 3f
    adrp    x0, ssh_chan_close_sent
    add     x0, x0, :lo12:ssh_chan_close_sent
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, ssh_close_after_flush
    add     x0, x0, :lo12:ssh_close_after_flush
    mov     w1, #1
    str     w1, [x0]
    b       9f
3:  // TX cheio: nao perder EOF/close, tentar no proximo poll
    adrp    x0, ssh_close_pending
    add     x0, x0, :lo12:ssh_close_pending
    mov     w1, #1
    str     w1, [x0]
9:  ldp     x19, x30, [sp], #16
    ret

// ---------- texto de saida (shell) ----------
ssh_text_reset:
    adrp    x0, ssh_text_buf
    add     x0, x0, :lo12:ssh_text_buf
    strb    wzr, [x0]
    adrp    x0, ssh_text_len
    add     x0, x0, :lo12:ssh_text_len
    str     wzr, [x0]
    ret

ssh_text_add_mem:                   // x0=ptr w1=len
    adrp    x2, ssh_text_len
    add     x2, x2, :lo12:ssh_text_len
    ldr     w3, [x2]
    mov     w4, #4095
    sub     w4, w4, w3
    cmp     w1, w4
    b.le    1f
    mov     w1, w4
1:  adrp    x4, ssh_text_buf
    add     x4, x4, :lo12:ssh_text_buf
    add     x4, x4, w3, uxtw
    mov     w5, #0
2:  cmp     w5, w1
    b.ge    3f
    ldrb    w6, [x0, x5]
    strb    w6, [x4, x5]
    add     w5, w5, #1
    b       2b
3:  add     w3, w3, w1
    str     w3, [x2]
    adrp    x4, ssh_text_buf
    add     x4, x4, :lo12:ssh_text_buf
    strb    wzr, [x4, x3]
    ret

ssh_text_add:                       // x0=cstr
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      ssh_strlen
    mov     w1, w0
    mov     x0, x19
    bl      ssh_text_add_mem
    ldp     x19, x30, [sp], #16
    ret

ssh_text_add_u64:                   // x0=valor
    sub     sp, sp, #64
    str     x30, [sp, #48]
    mov     x1, x0
    mov     x0, sp
    bl      ssh_append_u64
    strb    wzr, [x0]
    mov     x0, sp
    bl      ssh_text_add
    ldr     x30, [sp, #48]
    add     sp, sp, #64
    ret

ssh_text_add_dec:                   // w0=valor
    mov     x0, x0
    b       ssh_text_add_u64

ssh_text_add_pad2:                  // w0=0..99
    sub     sp, sp, #32
    str     x30, [sp, #16]
    mov     w1, #10
    udiv    w2, w0, w1
    msub    w3, w2, w1, w0
    add     w2, w2, #'0'
    strb    w2, [sp]
    add     w3, w3, #'0'
    strb    w3, [sp, #1]
    strb    wzr, [sp, #2]
    mov     x0, sp
    bl      ssh_text_add
    ldr     x30, [sp, #16]
    add     sp, sp, #32
    ret

ssh_text_flush:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, ssh_text_len
    add     x0, x0, :lo12:ssh_text_len
    ldr     w1, [x0]
    cbz     w1, 1f
    adrp    x0, ssh_text_buf
    add     x0, x0, :lo12:ssh_text_buf
    bl      ssh_chan_send
1:  bl      ssh_text_reset
    ldp     x19, x30, [sp], #16
    ret

ssh_text_flush_err:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, ssh_text_len
    add     x0, x0, :lo12:ssh_text_len
    ldr     w1, [x0]
    cbz     w1, 1f
    adrp    x0, ssh_text_buf
    add     x0, x0, :lo12:ssh_text_buf
    bl      ssh_chan_send_err
1:  bl      ssh_text_reset
    ldp     x19, x30, [sp], #16
    ret

// ssh_cmd_error: x0=msg cstr -> w0=1 (stderr, prefixo shell)
ssh_cmd_error:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      ssh_text_reset
    adrp    x0, ssh_str_shell_prefix
    add     x0, x0, :lo12:ssh_str_shell_prefix
    bl      ssh_text_add
    mov     x0, x19
    bl      ssh_text_add
    adrp    x0, ssh_str_nl
    add     x0, x0, :lo12:ssh_str_nl
    bl      ssh_text_add
    bl      ssh_text_flush_err
    mov     w0, #1
    ldp     x19, x30, [sp], #16
    ret

// ---------- shell remoto ----------
// ssh_tokenize: ssh_cmd_buf -> ssh_argc/ssh_argv (aspas simples/
// duplas e barra invertida fora de aspas simples)
ssh_tokenize:
    adrp    x0, ssh_argc
    add     x0, x0, :lo12:ssh_argc
    str     wzr, [x0]
    adrp    x1, ssh_cmd_buf
    add     x1, x1, :lo12:ssh_cmd_buf
    mov     x2, x1                  // leitura
    mov     x3, x1                  // escrita
1:  ldrb    w0, [x2]
    cbz     w0, 90f
    cmp     w0, #' '
    b.eq    11f
    cmp     w0, #9
    b.ne    2f
11: add     x2, x2, #1
    b       1b
2:  adrp    x0, ssh_argc
    add     x0, x0, :lo12:ssh_argc
    ldr     w4, [x0]
    cmp     w4, #16
    b.ge    90f
    adrp    x5, ssh_argv
    add     x5, x5, :lo12:ssh_argv
    str     x3, [x5, w4, uxtw #3]
    add     w4, w4, #1
    str     w4, [x0]
    mov     w6, #0                  // aspas 0/'/"
3:  ldrb    w0, [x2]
    cbz     w0, 8f
    cbnz    w6, 4f
    cmp     w0, #' '
    b.eq    8f
    cmp     w0, #9
    b.eq    8f
    cmp     w0, #'\''
    b.eq    31f
    cmp     w0, #'"'
    b.eq    31f
    cmp     w0, #'\\'
    b.ne    5f
    add     x2, x2, #1
    ldrb    w0, [x2]
    cbz     w0, 8f
    b       5f
31: mov     w6, w0
    add     x2, x2, #1
    b       3b
4:  cmp     w0, w6
    b.ne    41f
    mov     w6, #0
    add     x2, x2, #1
    b       3b
41: cmp     w6, #'"'
    b.ne    5f
    cmp     w0, #'\\'
    b.ne    5f
    ldrb    w7, [x2, #1]
    cmp     w7, #'"'
    b.eq    42f
    cmp     w7, #'\\'
    b.ne    5f
42: add     x2, x2, #1
    ldrb    w0, [x2]
5:  strb    w0, [x3], #1
    add     x2, x2, #1
    b       3b
8:  strb    wzr, [x3], #1
    cbz     w0, 90f
    add     x2, x2, #1
    b       1b
90: adrp    x0, ssh_argc
    add     x0, x0, :lo12:ssh_argc
    ldr     w0, [x0]
    ret

ssh_arg:                            // w0=i -> x0=ptr ou 0
    adrp    x1, ssh_argc
    add     x1, x1, :lo12:ssh_argc
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    9f
    cmp     w0, #0
    b.lt    9f
    adrp    x1, ssh_argv
    add     x1, x1, :lo12:ssh_argv
    ldr     x0, [x1, w0, uxtw #3]
    ret
9:  mov     x0, #0
    ret

// ssh_path_arg: w0=i x1=saida -> w0=0/-1 (normaliza)
ssh_path_arg:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x20, x1
    bl      ssh_arg
    cbz     x0, 9f
    mov     x1, x20
    bl      ssh_normalize_path
    b       8f
9:  mov     w0, #-1
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

ssh_prompt:
    stp     x19, x30, [sp, #-16]!
    bl      ssh_text_reset
    adrp    x0, ssh_auth_name
    add     x0, x0, :lo12:ssh_auth_name
    bl      ssh_text_add
    adrp    x0, ssh_str_prompt_mid
    add     x0, x0, :lo12:ssh_str_prompt_mid
    bl      ssh_text_add
    adrp    x0, ssh_cwd
    add     x0, x0, :lo12:ssh_cwd
    adrp    x1, ssh_home
    add     x1, x1, :lo12:ssh_home
    bl      ssh_streq
    cbz     w0, 1f
    adrp    x0, ssh_str_tilde
    add     x0, x0, :lo12:ssh_str_tilde
    bl      ssh_text_add
    b       2f
1:  adrp    x0, ssh_cwd
    add     x0, x0, :lo12:ssh_cwd
    bl      ssh_text_add
2:  adrp    x0, ssh_str_prompt_end
    add     x0, x0, :lo12:ssh_str_prompt_end
    bl      ssh_text_add
    bl      ssh_text_flush
    ldp     x19, x30, [sp], #16
    ret

// ssh_job_poll: cat/scp-source em streaming -> w0=1 terminou
ssh_job_poll:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, ssh_job_kind
    add     x0, x0, :lo12:ssh_job_kind
    ldr     w0, [x0]
    cbz     w0, 80f
    bl      ssh_tx_free
    cmp     w0, #4096
    b.lt    90f
    adrp    x0, ssh_chan_window
    add     x0, x0, :lo12:ssh_chan_window
    ldr     w0, [x0]
    cmp     w0, #1024
    b.lt    90f
    // nao encher a fila out sem drenar: pausar o job
    adrp    x0, ssh_out_len
    add     x0, x0, :lo12:ssh_out_len
    ldr     w0, [x0]
    adrp    x1, ssh_out_head
    add     x1, x1, :lo12:ssh_out_head
    ldr     w1, [x1]
    sub     w0, w0, w1
    cmp     w0, #65536
    b.hi    90f
    bl      ssh_session_apply
    adrp    x0, ssh_job_path
    add     x0, x0, :lo12:ssh_job_path
    adrp    x1, ssh_io_buf
    add     x1, x1, :lo12:ssh_io_buf
    mov     w2, #1024
    adrp    x3, ssh_job_offset
    add     x3, x3, :lo12:ssh_job_offset
    ldr     w3, [x3]
    bl      fs_read_at
    mov     w19, w0
    bl      ssh_session_leave
    cmp     w19, #0
    b.le    70f
    adrp    x0, ssh_io_buf
    add     x0, x0, :lo12:ssh_io_buf
    mov     w1, w19
    bl      ssh_chan_send
    cmp     w0, w19
    b.ne    90f                 // fila cheia: pausar sem avancar
    adrp    x0, ssh_job_offset
    add     x0, x0, :lo12:ssh_job_offset
    ldr     w1, [x0]
    add     w1, w1, w19
    str     w1, [x0]
    cmp     w19, #1024
    b.eq    90f
70: adrp    x0, ssh_job_kind
    add     x0, x0, :lo12:ssh_job_kind
    ldr     w20, [x0]
    str     wzr, [x0]
    cmp     w20, #2                 // scp source: NUL final
    b.ne    71f
    adrp    x0, ssh_zero_byte
    add     x0, x0, :lo12:ssh_zero_byte
    mov     w1, #1
    bl      ssh_chan_send
    cmp     w0, #1
    b.eq    72f
    adrp    x0, ssh_job_kind
    add     x0, x0, :lo12:ssh_job_kind       // tentar outra vez no proximo poll
    str     w20, [x0]
    b       90f
72: adrp    x0, ssh_scp_state
    add     x0, x0, :lo12:ssh_scp_state
    mov     w1, #3                  // espera ack final
    str     w1, [x0]
    b       90f
71: adrp    x0, ssh_job_exit
    add     x0, x0, :lo12:ssh_job_exit
    ldr     w0, [x0]
    bl      ssh_exec_finish
80: mov     w0, #1
    b       99f
90: mov     w0, #0
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ssh_exec_finish: w0=codigo; shell->prompt, exec->status+fechar
ssh_exec_finish:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    adrp    x0, ssh_last_exit
    add     x0, x0, :lo12:ssh_last_exit
    str     w19, [x0]
    adrp    x0, ssh_chan_mode
    add     x0, x0, :lo12:ssh_chan_mode
    ldr     w0, [x0]
    cmp     w0, #1
    b.ne    1f
    bl      ssh_prompt
    b       9f
1:  cmp     w0, #2
    b.ne    9f
    mov     w0, w19
    bl      ssh_chan_exit_status
    bl      ssh_chan_close_send
9:  ldp     x19, x30, [sp], #16
    ret

// ssh_run_command: ssh_cmd_buf -> w0=codigo (ou 256=job a correr,
// 257=exit pedido). Quem chama trata prompt/status.
ssh_run_command:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    bl      ssh_tokenize
    cbz     w0, 80f
    mov     w0, #0
    bl      ssh_arg
    mov     x19, x0                 // comando
    // comandos sem FS
    mov     x0, x19
    adrp    x1, ssh_cmd_help
    add     x1, x1, :lo12:ssh_cmd_help
    bl      ssh_streq
    cbnz    w0, sshrun_help
    mov     x0, x19
    adrp    x1, ssh_cmd_exit
    add     x1, x1, :lo12:ssh_cmd_exit
    bl      ssh_streq
    cbnz    w0, sshrun_exit
    mov     x0, x19
    adrp    x1, ssh_cmd_logout
    add     x1, x1, :lo12:ssh_cmd_logout
    bl      ssh_streq
    cbnz    w0, sshrun_exit
    mov     x0, x19
    adrp    x1, ssh_cmd_whoami
    add     x1, x1, :lo12:ssh_cmd_whoami
    bl      ssh_streq
    cbnz    w0, sshrun_whoami
    mov     x0, x19
    adrp    x1, ssh_cmd_hostname
    add     x1, x1, :lo12:ssh_cmd_hostname
    bl      ssh_streq
    cbnz    w0, sshrun_hostname
    mov     x0, x19
    adrp    x1, ssh_cmd_pwd
    add     x1, x1, :lo12:ssh_cmd_pwd
    bl      ssh_streq
    cbnz    w0, sshrun_pwd
    mov     x0, x19
    adrp    x1, ssh_cmd_echo
    add     x1, x1, :lo12:ssh_cmd_echo
    bl      ssh_streq
    cbnz    w0, sshrun_echo
    mov     x0, x19
    adrp    x1, ssh_cmd_clear
    add     x1, x1, :lo12:ssh_cmd_clear
    bl      ssh_streq
    cbnz    w0, sshrun_clear
    mov     x0, x19
    adrp    x1, ssh_cmd_true
    add     x1, x1, :lo12:ssh_cmd_true
    bl      ssh_streq
    cbnz    w0, 80f
    mov     x0, x19
    adrp    x1, ssh_cmd_false
    add     x1, x1, :lo12:ssh_cmd_false
    bl      ssh_streq
    cbnz    w0, 81f
    mov     x0, x19
    adrp    x1, ssh_cmd_id
    add     x1, x1, :lo12:ssh_cmd_id
    bl      ssh_streq
    cbnz    w0, sshrun_id
    mov     x0, x19
    adrp    x1, ssh_cmd_uname
    add     x1, x1, :lo12:ssh_cmd_uname
    bl      ssh_streq
    cbnz    w0, sshrun_uname
    mov     x0, x19
    adrp    x1, ssh_cmd_uptime
    add     x1, x1, :lo12:ssh_cmd_uptime
    bl      ssh_streq
    cbnz    w0, sshrun_uptime
    mov     x0, x19
    adrp    x1, ssh_cmd_date
    add     x1, x1, :lo12:ssh_cmd_date
    bl      ssh_streq
    cbnz    w0, sshrun_date
    mov     x0, x19
    adrp    x1, ssh_cmd_env
    add     x1, x1, :lo12:ssh_cmd_env
    bl      ssh_streq
    cbnz    w0, sshrun_env
    // comandos com FS: sessao aplicada durante todo o resto
    bl      ssh_session_apply
    mov     x0, x19
    adrp    x1, ssh_cmd_cd
    add     x1, x1, :lo12:ssh_cmd_cd
    bl      ssh_streq
    cbnz    w0, sshrun_cd
    mov     x0, x19
    adrp    x1, ssh_cmd_ls
    add     x1, x1, :lo12:ssh_cmd_ls
    bl      ssh_streq
    cbnz    w0, sshrun_ls
    mov     x0, x19
    adrp    x1, ssh_cmd_cat
    add     x1, x1, :lo12:ssh_cmd_cat
    bl      ssh_streq
    cbnz    w0, sshrun_cat
    mov     x0, x19
    adrp    x1, ssh_cmd_mkdir
    add     x1, x1, :lo12:ssh_cmd_mkdir
    bl      ssh_streq
    cbnz    w0, sshrun_mkdir
    mov     x0, x19
    adrp    x1, ssh_cmd_rmdir
    add     x1, x1, :lo12:ssh_cmd_rmdir
    bl      ssh_streq
    cbnz    w0, sshrun_rm
    mov     x0, x19
    adrp    x1, ssh_cmd_rm
    add     x1, x1, :lo12:ssh_cmd_rm
    bl      ssh_streq
    cbnz    w0, sshrun_rm
    mov     x0, x19
    adrp    x1, ssh_cmd_cp
    add     x1, x1, :lo12:ssh_cmd_cp
    bl      ssh_streq
    cbnz    w0, sshrun_cp
    mov     x0, x19
    adrp    x1, ssh_cmd_mv
    add     x1, x1, :lo12:ssh_cmd_mv
    bl      ssh_streq
    cbnz    w0, sshrun_mv
    mov     x0, x19
    adrp    x1, ssh_cmd_touch
    add     x1, x1, :lo12:ssh_cmd_touch
    bl      ssh_streq
    cbnz    w0, sshrun_touch
    mov     x0, x19
    adrp    x1, ssh_cmd_write
    add     x1, x1, :lo12:ssh_cmd_write
    bl      ssh_streq
    cbnz    w0, sshrun_write
    mov     x0, x19
    adrp    x1, ssh_cmd_df
    add     x1, x1, :lo12:ssh_cmd_df
    bl      ssh_streq
    cbnz    w0, sshrun_df
    mov     x0, x19
    adrp    x1, ssh_cmd_stat
    add     x1, x1, :lo12:ssh_cmd_stat
    bl      ssh_streq
    cbnz    w0, sshrun_stat
    bl      ssh_session_leave
    bl      ssh_text_reset
    adrp    x0, ssh_str_shell_prefix
    add     x0, x0, :lo12:ssh_str_shell_prefix
    bl      ssh_text_add
    mov     x0, x19
    bl      ssh_text_add
    adrp    x0, ssh_str_cmd_unknown
    add     x0, x0, :lo12:ssh_str_cmd_unknown
    bl      ssh_text_add
    bl      ssh_text_flush_err
    mov     w0, #127
    b       99f
80: mov     w0, #0
    b       99f
81: mov     w0, #1
    b       99f

sshrun_help:
    adrp    x0, ssh_str_help
    add     x0, x0, :lo12:ssh_str_help
    bl      ssh_chan_text
    mov     w0, #0
    b       99f
sshrun_exit:
    mov     w0, #257
    b       99f
sshrun_whoami:
    bl      ssh_text_reset
    adrp    x0, ssh_auth_name
    add     x0, x0, :lo12:ssh_auth_name
    bl      ssh_text_add
    adrp    x0, ssh_str_nl
    add     x0, x0, :lo12:ssh_str_nl
    bl      ssh_text_add
    bl      ssh_text_flush
    mov     w0, #0
    b       99f
sshrun_hostname:
    adrp    x0, ssh_str_hostname_nl
    add     x0, x0, :lo12:ssh_str_hostname_nl
    bl      ssh_chan_text
    mov     w0, #0
    b       99f
sshrun_pwd:
    bl      ssh_text_reset
    adrp    x0, ssh_cwd
    add     x0, x0, :lo12:ssh_cwd
    bl      ssh_text_add
    adrp    x0, ssh_str_nl
    add     x0, x0, :lo12:ssh_str_nl
    bl      ssh_text_add
    bl      ssh_text_flush
    mov     w0, #0
    b       99f
sshrun_echo:
    bl      ssh_text_reset
    mov     w20, #1
1:  mov     w0, w20
    bl      ssh_arg
    cbz     x0, 2f
    cmp     w20, #1
    b.eq    11f
    str     x0, [sp, #72]
    adrp    x0, ssh_str_space
    add     x0, x0, :lo12:ssh_str_space
    bl      ssh_text_add
    ldr     x0, [sp, #72]
11: bl      ssh_text_add
    add     w20, w20, #1
    b       1b
2:  adrp    x0, ssh_str_nl
    add     x0, x0, :lo12:ssh_str_nl
    bl      ssh_text_add
    bl      ssh_text_flush
    mov     w0, #0
    b       99f
sshrun_clear:
    adrp    x0, ssh_str_clear
    add     x0, x0, :lo12:ssh_str_clear
    bl      ssh_chan_text
    mov     w0, #0
    b       99f
sshrun_id:
    bl      ssh_text_reset
    adrp    x0, ssh_str_uid_eq
    add     x0, x0, :lo12:ssh_str_uid_eq
    bl      ssh_text_add
    adrp    x0, ssh_auth_uid
    add     x0, x0, :lo12:ssh_auth_uid
    ldr     w0, [x0]
    bl      ssh_text_add_dec
    adrp    x0, ssh_str_lparen
    add     x0, x0, :lo12:ssh_str_lparen
    bl      ssh_text_add
    adrp    x0, ssh_auth_name
    add     x0, x0, :lo12:ssh_auth_name
    bl      ssh_text_add
    adrp    x0, ssh_str_gid_eq
    add     x0, x0, :lo12:ssh_str_gid_eq
    bl      ssh_text_add
    adrp    x0, ssh_auth_role
    add     x0, x0, :lo12:ssh_auth_role
    ldr     w0, [x0]
    bl      ssh_text_add_dec
    adrp    x0, ssh_str_role_mid
    add     x0, x0, :lo12:ssh_str_role_mid
    bl      ssh_text_add
    adrp    x0, ssh_auth_role
    add     x0, x0, :lo12:ssh_auth_role
    ldr     w0, [x0]
    cmp     w0, #2
    b.eq    1f
    adrp    x0, ssh_str_admin
    add     x0, x0, :lo12:ssh_str_admin
    b       2f
1:  adrp    x0, ssh_str_guard
    add     x0, x0, :lo12:ssh_str_guard
2:  bl      ssh_text_add
    adrp    x0, ssh_str_rparen_nl
    add     x0, x0, :lo12:ssh_str_rparen_nl
    bl      ssh_text_add
    bl      ssh_text_flush
    mov     w0, #0
    b       99f
sshrun_uname:
    adrp    x0, ssh_str_uname
    add     x0, x0, :lo12:ssh_str_uname
    bl      ssh_chan_text
    mov     w0, #0
    b       99f
sshrun_uptime:
    bl      ssh_text_reset
    adrp    x0, ssh_str_uptime_pre
    add     x0, x0, :lo12:ssh_str_uptime_pre
    bl      ssh_text_add
    bl      uptime_seconds
    bl      ssh_text_add_u64
    adrp    x0, ssh_str_uptime_post
    add     x0, x0, :lo12:ssh_str_uptime_post
    bl      ssh_text_add
    bl      ssh_text_flush
    mov     w0, #0
    b       99f
sshrun_date:
    adrp    x0, wall_year
    add     x0, x0, :lo12:wall_year
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      ssh_text_reset
    adrp    x0, wall_year
    add     x0, x0, :lo12:wall_year
    ldr     w0, [x0]
    bl      ssh_text_add_dec
    adrp    x0, ssh_str_dash
    add     x0, x0, :lo12:ssh_str_dash
    bl      ssh_text_add
    adrp    x0, wall_month
    add     x0, x0, :lo12:wall_month
    ldr     w0, [x0]
    bl      ssh_text_add_pad2
    adrp    x0, ssh_str_dash
    add     x0, x0, :lo12:ssh_str_dash
    bl      ssh_text_add
    adrp    x0, wall_day
    add     x0, x0, :lo12:wall_day
    ldr     w0, [x0]
    bl      ssh_text_add_pad2
    adrp    x0, ssh_str_space
    add     x0, x0, :lo12:ssh_str_space
    bl      ssh_text_add
    adrp    x0, wall_hour
    add     x0, x0, :lo12:wall_hour
    ldr     w0, [x0]
    bl      ssh_text_add_pad2
    adrp    x0, ssh_str_colon
    add     x0, x0, :lo12:ssh_str_colon
    bl      ssh_text_add
    adrp    x0, wall_min
    add     x0, x0, :lo12:wall_min
    ldr     w0, [x0]
    bl      ssh_text_add_pad2
    adrp    x0, ssh_str_colon
    add     x0, x0, :lo12:ssh_str_colon
    bl      ssh_text_add
    adrp    x0, wall_sec
    add     x0, x0, :lo12:wall_sec
    ldr     w0, [x0]
    bl      ssh_text_add_pad2
    adrp    x0, ssh_str_nl
    add     x0, x0, :lo12:ssh_str_nl
    bl      ssh_text_add
    bl      ssh_text_flush
    mov     w0, #0
    b       99f
1:  adrp    x0, ssh_str_date_none
    add     x0, x0, :lo12:ssh_str_date_none
    bl      ssh_cmd_error
    b       99f
sshrun_env:
    bl      ssh_text_reset
    adrp    x0, ssh_str_env_user
    add     x0, x0, :lo12:ssh_str_env_user
    bl      ssh_text_add
    adrp    x0, ssh_auth_name
    add     x0, x0, :lo12:ssh_auth_name
    bl      ssh_text_add
    adrp    x0, ssh_str_env_home
    add     x0, x0, :lo12:ssh_str_env_home
    bl      ssh_text_add
    adrp    x0, ssh_home
    add     x0, x0, :lo12:ssh_home
    bl      ssh_text_add
    adrp    x0, ssh_str_env_rest
    add     x0, x0, :lo12:ssh_str_env_rest
    bl      ssh_text_add
    bl      ssh_text_flush
    mov     w0, #0
    b       99f

// --- daqui para baixo: sessao FS aplicada; sair por sshrun_fs_done
sshrun_cd:
    mov     w0, #1
    bl      ssh_arg
    cbz     x0, 1f
    mov     w0, #1
    adrp    x1, ssh_path_a
    add     x1, x1, :lo12:ssh_path_a
    bl      ssh_path_arg
    cbnz    w0, sshrun_fs_badpath
    b       2f
1:  adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_home
    add     x1, x1, :lo12:ssh_home
    mov     x2, #SSH_PATH_MAX
    bl      ssh_memcpy
2:  adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    bl      fs_stat_path
    cbnz    w0, sshrun_fs_notfound
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    ldr     w0, [x0, #268]
    cmp     w0, #1
    b.ne    sshrun_fs_notdir
    adrp    x0, ssh_cwd
    add     x0, x0, :lo12:ssh_cwd
    adrp    x1, ssh_path_a
    add     x1, x1, :lo12:ssh_path_a
    mov     x2, #SSH_PATH_MAX
    bl      ssh_memcpy
    mov     w20, #0
    b       sshrun_fs_done
sshrun_ls:
    mov     w20, #1                 // indice arg
    mov     w21, #0                 // -l
1:  mov     w0, w20
    bl      ssh_arg
    cbz     x0, 2f
    ldrb    w1, [x0]
    cmp     w1, #'-'
    b.ne    2f
    mov     w21, #1
    add     w20, w20, #1
    b       1b
2:  mov     w0, w20
    bl      ssh_arg
    cbz     x0, 21f
    mov     w0, w20
    adrp    x1, ssh_path_a
    add     x1, x1, :lo12:ssh_path_a
    bl      ssh_path_arg
    cbnz    w0, sshrun_fs_badpath
    b       22f
21: adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_cwd
    add     x1, x1, :lo12:ssh_cwd
    mov     x2, #SSH_PATH_MAX
    bl      ssh_memcpy
22: adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    bl      fs_stat_path
    cbnz    w0, sshrun_fs_notfound
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    ldr     w22, [x0, #264]         // id
    ldr     w0, [x0, #268]
    cmp     w0, #1
    b.eq    3f
    // arquivo unico
    bl      ssh_text_reset
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    bl      ssh_text_add
    adrp    x0, ssh_str_nl
    add     x0, x0, :lo12:ssh_str_nl
    bl      ssh_text_add
    bl      ssh_text_flush
    mov     w20, #0
    b       sshrun_fs_done
3:  bl      ssh_text_reset
    adrp    x23, fs_table
    add     x23, x23, :lo12:fs_table
    adrp    x0, fs_slots
    add     x0, x0, :lo12:fs_slots
    ldr     w24, [x0]
31: cbz     w24, 39f
    ldrb    w0, [x23]
    cbz     w0, 38f
    ldr     w0, [x23, #272]
    cmp     w0, w22
    b.ne    38f
    ldr     w0, [x23, #264]
    mov     w1, #0
    str     x23, [sp, #72]
    str     w24, [sp, #80]
    bl      fs_perm_id
    ldr     x23, [sp, #72]
    ldr     w24, [sp, #80]
    cbz     w0, 38f
    cbz     w21, 32f
    ldr     w0, [x23, #268]
    cmp     w0, #1
    b.ne    311f
    adrp    x0, ssh_str_d_space
    add     x0, x0, :lo12:ssh_str_d_space
    b       312f
311:adrp    x0, ssh_str_dash_space
    add     x0, x0, :lo12:ssh_str_dash_space
312:bl      ssh_text_add
    ldr     x0, [x23, #256]
    bl      ssh_text_add_u64
    adrp    x0, ssh_str_space
    add     x0, x0, :lo12:ssh_str_space
    bl      ssh_text_add
32: mov     x0, x23
    bl      ssh_text_add
    ldr     w0, [x23, #268]
    cmp     w0, #1
    b.ne    33f
    adrp    x0, ssh_str_slash
    add     x0, x0, :lo12:ssh_str_slash
    bl      ssh_text_add
33: adrp    x0, ssh_str_nl
    add     x0, x0, :lo12:ssh_str_nl
    bl      ssh_text_add
    adrp    x0, ssh_text_len
    add     x0, x0, :lo12:ssh_text_len
    ldr     w0, [x0]
    cmp     w0, #3000
    b.lt    38f
    str     x23, [sp, #72]
    str     w24, [sp, #80]
    bl      ssh_text_flush
    ldr     x23, [sp, #72]
    ldr     w24, [sp, #80]
38: add     x23, x23, #288
    sub     w24, w24, #1
    b       31b
39: bl      ssh_text_flush
    mov     w20, #0
    b       sshrun_fs_done
sshrun_cat:
    mov     w0, #1
    adrp    x1, ssh_path_a
    add     x1, x1, :lo12:ssh_path_a
    bl      ssh_path_arg
    cbnz    w0, sshrun_fs_badpath
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    bl      fs_stat_path
    cbnz    w0, sshrun_fs_notfound
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    ldr     w0, [x0, #268]
    cmp     w0, #1
    b.eq    sshrun_fs_isdir
    adrp    x0, ssh_job_path
    add     x0, x0, :lo12:ssh_job_path
    adrp    x1, ssh_path_a
    add     x1, x1, :lo12:ssh_path_a
    mov     x2, #SSH_PATH_MAX
    bl      ssh_memcpy
    adrp    x0, ssh_job_offset
    add     x0, x0, :lo12:ssh_job_offset
    str     wzr, [x0]
    adrp    x0, ssh_job_exit
    add     x0, x0, :lo12:ssh_job_exit
    str     wzr, [x0]
    adrp    x0, ssh_job_kind
    add     x0, x0, :lo12:ssh_job_kind
    mov     w1, #1
    str     w1, [x0]
    bl      ssh_session_leave
    mov     w0, #256
    b       99f
sshrun_mkdir:
    mov     w0, #1
    adrp    x1, ssh_path_a
    add     x1, x1, :lo12:ssh_path_a
    bl      ssh_path_arg
    cbnz    w0, sshrun_fs_badpath
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    bl      fs_mkdir
    cmp     w0, #0
    b.lt    sshrun_fs_fail
    mov     w20, #0
    b       sshrun_fs_done
sshrun_rm:
    mov     w20, #1
    mov     w21, #0                 // codigo
1:  mov     w0, w20
    bl      ssh_arg
    cbz     x0, 2f
    ldrb    w1, [x0]
    cmp     w1, #'-'
    b.ne    11f
    add     w20, w20, #1
    b       1b
11: mov     w0, w20
    adrp    x1, ssh_path_a
    add     x1, x1, :lo12:ssh_path_a
    str     w20, [sp, #72]
    str     w21, [sp, #76]
    bl      ssh_path_arg
    ldr     w20, [sp, #72]
    ldr     w21, [sp, #76]
    cbnz    w0, 12f
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    str     w20, [sp, #72]
    str     w21, [sp, #76]
    bl      fs_delete_tree
    ldr     w20, [sp, #72]
    ldr     w21, [sp, #76]
    cbz     w0, 13f
12: mov     w21, #1
13: add     w20, w20, #1
    b       1b
2:  mov     w20, w21
    b       sshrun_fs_done
sshrun_cp:
    mov     w0, #1
    adrp    x1, ssh_path_a
    add     x1, x1, :lo12:ssh_path_a
    bl      ssh_path_arg
    cbnz    w0, sshrun_fs_badpath
    mov     w0, #2
    adrp    x1, ssh_path_b
    add     x1, x1, :lo12:ssh_path_b
    bl      ssh_path_arg
    cbnz    w0, sshrun_fs_badpath
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_path_b
    add     x1, x1, :lo12:ssh_path_b
    bl      fs_copy_path
    cbnz    w0, sshrun_fs_fail
    mov     w20, #0
    b       sshrun_fs_done
sshrun_mv:
    mov     w0, #1
    adrp    x1, ssh_path_a
    add     x1, x1, :lo12:ssh_path_a
    bl      ssh_path_arg
    cbnz    w0, sshrun_fs_badpath
    mov     w0, #2
    adrp    x1, ssh_path_b
    add     x1, x1, :lo12:ssh_path_b
    bl      ssh_path_arg
    cbnz    w0, sshrun_fs_badpath
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_path_b
    add     x1, x1, :lo12:ssh_path_b
    bl      fs_move
    cbnz    w0, sshrun_fs_fail
    mov     w20, #0
    b       sshrun_fs_done
sshrun_touch:
    mov     w0, #1
    adrp    x1, ssh_path_a
    add     x1, x1, :lo12:ssh_path_a
    bl      ssh_path_arg
    cbnz    w0, sshrun_fs_badpath
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    bl      fs_stat_path
    cbz     w0, 1f
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    bl      fs_create_file
    cmp     w0, #0
    b.lt    sshrun_fs_fail
1:  mov     w20, #0
    b       sshrun_fs_done
sshrun_write:
    mov     w0, #1
    adrp    x1, ssh_path_a
    add     x1, x1, :lo12:ssh_path_a
    bl      ssh_path_arg
    cbnz    w0, sshrun_fs_badpath
    bl      ssh_text_reset
    mov     w20, #2
1:  mov     w0, w20
    bl      ssh_arg
    cbz     x0, 2f
    cmp     w20, #2
    b.eq    11f
    str     x0, [sp, #72]
    adrp    x0, ssh_str_space
    add     x0, x0, :lo12:ssh_str_space
    bl      ssh_text_add
    ldr     x0, [sp, #72]
11: bl      ssh_text_add
    add     w20, w20, #1
    b       1b
2:  adrp    x0, ssh_str_nl
    add     x0, x0, :lo12:ssh_str_nl
    bl      ssh_text_add
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_text_buf
    add     x1, x1, :lo12:ssh_text_buf
    adrp    x2, ssh_text_len
    add     x2, x2, :lo12:ssh_text_len
    ldr     w2, [x2]
    bl      fs_write_path
    mov     w20, w0
    bl      ssh_text_reset
    b       sshrun_fs_done
sshrun_df:
    adrp    x0, ssh_space_buf
    add     x0, x0, :lo12:ssh_space_buf
    bl      fs_space_info
    cbnz    w0, sshrun_fs_fail
    bl      ssh_text_reset
    adrp    x0, ssh_str_df_head
    add     x0, x0, :lo12:ssh_str_df_head
    bl      ssh_text_add
    adrp    x0, ssh_space_buf
    add     x0, x0, :lo12:ssh_space_buf
    ldr     x0, [x0]
    bl      ssh_text_add_u64
    adrp    x0, ssh_str_space
    add     x0, x0, :lo12:ssh_str_space
    bl      ssh_text_add
    adrp    x0, ssh_space_buf
    add     x0, x0, :lo12:ssh_space_buf
    ldr     x0, [x0, #8]
    bl      ssh_text_add_u64
    adrp    x0, ssh_str_space
    add     x0, x0, :lo12:ssh_str_space
    bl      ssh_text_add
    adrp    x0, ssh_space_buf
    add     x0, x0, :lo12:ssh_space_buf
    ldr     x0, [x0, #16]
    bl      ssh_text_add_u64
    adrp    x0, ssh_str_df_tail
    add     x0, x0, :lo12:ssh_str_df_tail
    bl      ssh_text_add
    bl      ssh_text_flush
    mov     w20, #0
    b       sshrun_fs_done
sshrun_stat:
    mov     w0, #1
    adrp    x1, ssh_path_a
    add     x1, x1, :lo12:ssh_path_a
    bl      ssh_path_arg
    cbnz    w0, sshrun_fs_badpath
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    bl      fs_stat_path
    cbnz    w0, sshrun_fs_notfound
    bl      ssh_text_reset
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    bl      ssh_text_add
    adrp    x0, ssh_str_stat_mid
    add     x0, x0, :lo12:ssh_str_stat_mid
    bl      ssh_text_add
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    ldr     x0, [x0, #256]
    bl      ssh_text_add_u64
    adrp    x0, ssh_str_stat_type
    add     x0, x0, :lo12:ssh_str_stat_type
    bl      ssh_text_add
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    ldr     w0, [x0, #268]
    cmp     w0, #1
    b.eq    1f
    adrp    x0, ssh_str_file
    add     x0, x0, :lo12:ssh_str_file
    b       2f
1:  adrp    x0, ssh_str_dir
    add     x0, x0, :lo12:ssh_str_dir
2:  bl      ssh_text_add
    adrp    x0, ssh_str_nl
    add     x0, x0, :lo12:ssh_str_nl
    bl      ssh_text_add
    bl      ssh_text_flush
    mov     w20, #0
    b       sshrun_fs_done
sshrun_fs_badpath:
    bl      ssh_session_leave
    adrp    x0, ssh_str_badpath
    add     x0, x0, :lo12:ssh_str_badpath
    bl      ssh_cmd_error
    b       99f
sshrun_fs_notfound:
    bl      ssh_session_leave
    adrp    x0, ssh_str_notfound
    add     x0, x0, :lo12:ssh_str_notfound
    bl      ssh_cmd_error
    b       99f
sshrun_fs_notdir:
    bl      ssh_session_leave
    adrp    x0, ssh_str_notdir
    add     x0, x0, :lo12:ssh_str_notdir
    bl      ssh_cmd_error
    b       99f
sshrun_fs_isdir:
    bl      ssh_session_leave
    adrp    x0, ssh_str_isdir
    add     x0, x0, :lo12:ssh_str_isdir
    bl      ssh_cmd_error
    b       99f
sshrun_fs_fail:
    bl      ssh_session_leave
    adrp    x0, ssh_str_fs_fail
    add     x0, x0, :lo12:ssh_str_fs_fail
    bl      ssh_cmd_error
    b       99f
sshrun_fs_done:
    bl      ssh_session_leave
    mov     w0, w20
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ---------- SFTP v3 ----------
ssh_sftp_send_built:
    stp     x19, x30, [sp, #-16]!
    bl      ssh_build_len
    cmp     w0, #0
    b.lt    9f
    mov     w19, w0
    // garantir espaco para prefixo+corpo antes de enfileirar
    // qualquer um, senao o stream SFTP dessincroniza.
    bl      ssh_out_compact
    adrp    x0, ssh_out_len
    add     x0, x0, :lo12:ssh_out_len
    ldr     w0, [x0]
    add     w0, w0, w19
    add     w0, w0, #4
    mov     w1, #131072
    cmp     w0, w1
    b.hi    9f
    // prefixo de comprimento em ssh_sftp_lenbuf
    adrp    x0, ssh_sftp_lenbuf
    add     x0, x0, :lo12:ssh_sftp_lenbuf
    lsr     w1, w19, #24
    strb    w1, [x0]
    lsr     w1, w19, #16
    strb    w1, [x0, #1]
    lsr     w1, w19, #8
    strb    w1, [x0, #2]
    strb    w19, [x0, #3]
    mov     w1, #4
    bl      ssh_chan_send
    adrp    x0, ssh_sftp_buf
    add     x0, x0, :lo12:ssh_sftp_buf
    mov     w1, w19
    bl      ssh_chan_send
    mov     w0, #0
    b       8f
9:  mov     w0, #-1
8:  ldp     x19, x30, [sp], #16
    ret

ssh_sftp_build:                     // w0=tipo w1=id
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    adrp    x0, ssh_sftp_buf
    add     x0, x0, :lo12:ssh_sftp_buf
    mov     w1, #40000
    bl      ssh_build_init
    mov     w0, w19
    bl      ssh_put_u8
    mov     w0, w20
    bl      ssh_put_u32
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ssh_sftp_status: w0=id w1=codigo x2=msg
ssh_sftp_status:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     x21, x2
    mov     w0, #101
    mov     w1, w19
    bl      ssh_sftp_build
    mov     w0, w20
    bl      ssh_put_u32
    mov     x0, x21
    bl      ssh_put_cstr
    adrp    x0, ssh_str_empty
    add     x0, x0, :lo12:ssh_str_empty
    bl      ssh_put_cstr
    bl      ssh_sftp_send_built
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

ssh_sftp_ok:                        // w0=id
    mov     w1, #0
    adrp    x2, ssh_str_ok
    add     x2, x2, :lo12:ssh_str_ok
    b       ssh_sftp_status

ssh_sftp_fail:                      // w0=id
    mov     w1, #4
    adrp    x2, ssh_str_failure
    add     x2, x2, :lo12:ssh_str_failure
    b       ssh_sftp_status

ssh_sftp_notfound:                  // w0=id
    mov     w1, #2
    adrp    x2, ssh_str_no_such
    add     x2, x2, :lo12:ssh_str_no_such
    b       ssh_sftp_status

ssh_sftp_perm:                      // w0=id
    mov     w1, #3
    adrp    x2, ssh_str_perm_denied
    add     x2, x2, :lo12:ssh_str_perm_denied
    b       ssh_sftp_status

// ssh_sftp_attrs: x0=dirent288 (builder corrente)
ssh_sftp_attrs:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    mov     w0, #15
    bl      ssh_put_u32
    ldr     x0, [x19, #256]
    bl      ssh_put_u64
    ldrh    w0, [x19, #276]
    bl      ssh_put_u32
    ldrh    w0, [x19, #276]
    bl      ssh_put_u32
    ldrh    w0, [x19, #278]
    and     w0, w0, #0xFFF
    ldr     w1, [x19, #268]
    cmp     w1, #1
    b.ne    1f
    mov     w1, #0x4000
    b       2f
1:  mov     w1, #0x8000
2:  orr     w0, w0, w1
    bl      ssh_put_u32
    mov     w0, #0
    bl      ssh_put_u32
    mov     w0, #0
    bl      ssh_put_u32
    ldp     x19, x30, [sp], #16
    ret

// ssh_sftp_handle_alloc: w0=tipo(0 arquivo 1 pasta) x1=caminho w2=flags
// -> w0=indice ou -1
ssh_sftp_handle_alloc:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    mov     w22, #0
1:  cmp     w22, #16
    b.ge    9f
    adrp    x0, ssh_sftp_used
    add     x0, x0, :lo12:ssh_sftp_used
    ldrb    w0, [x0, x22]
    cbz     w0, 2f
    add     w22, w22, #1
    b       1b
2:  adrp    x0, ssh_sftp_used
    add     x0, x0, :lo12:ssh_sftp_used
    mov     w1, #1
    strb    w1, [x0, x22]
    adrp    x0, ssh_sftp_type
    add     x0, x0, :lo12:ssh_sftp_type
    str     w19, [x0, w22, uxtw #2]
    adrp    x0, ssh_sftp_flags
    add     x0, x0, :lo12:ssh_sftp_flags
    str     w21, [x0, w22, uxtw #2]
    adrp    x0, ssh_sftp_index
    add     x0, x0, :lo12:ssh_sftp_index
    str     wzr, [x0, w22, uxtw #2]
    adrp    x0, ssh_sftp_cache_ptr
    add     x0, x0, :lo12:ssh_sftp_cache_ptr
    str     xzr, [x0, w22, uxtw #3]
    adrp    x0, ssh_sftp_cache_size
    add     x0, x0, :lo12:ssh_sftp_cache_size
    str     xzr, [x0, w22, uxtw #3]
    adrp    x0, ssh_sftp_cache_dirty
    add     x0, x0, :lo12:ssh_sftp_cache_dirty
    str     wzr, [x0, w22, uxtw #2]
    adrp    x0, ssh_sftp_paths
    add     x0, x0, :lo12:ssh_sftp_paths
    lsl     w9, w22, #10
    add     x0, x0, w9, uxtw
    mov     x1, x20
    mov     x2, #SSH_PATH_MAX
    bl      ssh_memcpy
    mov     w0, w22
    b       8f
9:  mov     w0, #-1
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ssh_sftp_handle_get: le string handle -> w0=indice/-1
ssh_sftp_handle_get:
    stp     x19, x30, [sp, #-16]!
    bl      ssh_get_string
    cmp     w1, #4
    b.ne    9f
    ldrb    w1, [x0]
    lsl     w1, w1, #8
    ldrb    w2, [x0, #1]
    orr     w1, w1, w2
    lsl     w1, w1, #8
    ldrb    w2, [x0, #2]
    orr     w1, w1, w2
    lsl     w1, w1, #8
    ldrb    w2, [x0, #3]
    orr     w1, w1, w2
    sub     w1, w1, #1
    cmp     w1, #16
    b.hs    9f
    adrp    x0, ssh_sftp_used
    add     x0, x0, :lo12:ssh_sftp_used
    ldrb    w0, [x0, x1]
    cbz     w0, 9f
    mov     w0, w1
    b       8f
9:  mov     w0, #-1
8:  ldp     x19, x30, [sp], #16
    ret

ssh_sftp_handle_path:               // w0=indice -> x0=caminho
    adrp    x1, ssh_sftp_paths
    add     x1, x1, :lo12:ssh_sftp_paths
    lsl     w0, w0, #10
    add     x0, x1, w0, uxtw
    ret

// ssh_sftp_truncate: x0=caminho x1=novo tamanho -> w0=0/-1
// (sessao FS ja aplicada; buffer dinamico ate SSH_FILE_MAX)
ssh_sftp_truncate:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x0, #SSH_FILE_MAX
    cmp     x20, x0
    b.hi    90f
    mov     x0, x19
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    bl      fs_stat_path
    cbnz    w0, 90f
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    ldr     x21, [x0, #256]         // tamanho atual
    cmp     x20, x21
    b.eq    80f
    mov     x0, x20
    cbnz    x0, 1f
    mov     x0, #1
1:  bl      kmalloc
    cbz     x0, 90f
    mov     x22, x0
    mov     x0, x22
    mov     w1, #0
    mov     x2, x20
    bl      ssh_memset
    cmp     x21, x20
    b.le    2f
    mov     x21, x20
2:  mov     x0, x19
    mov     x1, x22
    mov     w2, w21
    mov     w3, #0
    bl      fs_read_at
    cmp     w0, #0
    b.lt    91f
    mov     x0, x19
    mov     x1, x22
    mov     w2, w20
    bl      fs_write_path
    mov     w19, w0
    mov     x0, x22
    bl      kfree
    cbnz    w19, 90f
80: mov     w0, #0
    b       99f
91: mov     x0, x22
    bl      kfree
90: mov     w0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret


// ssh_sftp_flush_handle: w0=indice -> w0=0/-1 (sessao aplicada)
// Escritas SFTP ficam em cache por handle e gravam uma vez
// no fecho (o PiOSFS grava o arquivo inteiro).
ssh_sftp_flush_handle:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    adrp    x0, ssh_sftp_cache_dirty
    add     x0, x0, :lo12:ssh_sftp_cache_dirty
    ldr     w0, [x0, w19, uxtw #2]
    cbz     w0, 80f
    mov     w0, w19
    bl      ssh_sftp_handle_path
    mov     x1, x0
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    mov     x2, #SSH_PATH_MAX
    bl      ssh_memcpy
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    adrp    x1, ssh_sftp_cache_ptr
    add     x1, x1, :lo12:ssh_sftp_cache_ptr
    ldr     x1, [x1, w19, uxtw #3]
    adrp    x2, ssh_sftp_cache_size
    add     x2, x2, :lo12:ssh_sftp_cache_size
    ldr     x2, [x2, w19, uxtw #3]
    mov     w2, w2
    bl      fs_write_path
    cbnz    w0, 90f
    adrp    x0, ssh_sftp_cache_dirty
    add     x0, x0, :lo12:ssh_sftp_cache_dirty
    str     wzr, [x0, w19, uxtw #2]
80: mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

ssh_sftp_flush_all:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, #0
    mov     w20, #0
1:  cmp     w19, #16
    b.ge    9f
    adrp    x0, ssh_sftp_used
    add     x0, x0, :lo12:ssh_sftp_used
    ldrb    w0, [x0, x19]
    cbz     w0, 2f
    mov     w0, w19
    bl      ssh_sftp_flush_handle
    cbz     w0, 2f
    mov     w20, #-1
2:  add     w19, w19, #1
    b       1b
9:  mov     w0, w20
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

ssh_sftp_cache_free:                // w0=indice
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    adrp    x0, ssh_sftp_cache_ptr
    add     x0, x0, :lo12:ssh_sftp_cache_ptr
    ldr     x0, [x0, w19, uxtw #3]
    cbz     x0, 1f
    bl      kfree
    adrp    x0, ssh_sftp_cache_ptr
    add     x0, x0, :lo12:ssh_sftp_cache_ptr
    str     xzr, [x0, w19, uxtw #3]
1:  adrp    x0, ssh_sftp_cache_size
    add     x0, x0, :lo12:ssh_sftp_cache_size
    str     xzr, [x0, w19, uxtw #3]
    adrp    x0, ssh_sftp_cache_dirty
    add     x0, x0, :lo12:ssh_sftp_cache_dirty
    str     wzr, [x0, w19, uxtw #2]
    ldp     x19, x30, [sp], #16
    ret

ssh_sftp_cache_free_all:
    stp     x19, x30, [sp, #-16]!
    mov     w19, #0
1:  cmp     w19, #16
    b.ge    9f
    mov     w0, w19
    bl      ssh_sftp_cache_free
    add     w19, w19, #1
    b       1b
9:  ldp     x19, x30, [sp], #16
    ret

// ssh_sftp_packet: x0=payload w1=len (sem prefixo) -> w0=0/-1 fatal
ssh_sftp_packet:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    bl      ssh_parse_init
    bl      ssh_get_u8
    mov     w19, w0                 // tipo
    cmp     w19, #1
    b.eq    sftp_init
    bl      ssh_get_u32
    mov     w20, w0                 // id
    bl      ssh_parse_ok
    cbz     w0, 90f
    bl      ssh_session_apply
    cmp     w19, #3
    b.eq    sftp_open
    cmp     w19, #4
    b.eq    sftp_close
    cmp     w19, #5
    b.eq    sftp_read
    cmp     w19, #6
    b.eq    sftp_write
    cmp     w19, #7
    b.eq    sftp_stat
    cmp     w19, #17
    b.eq    sftp_stat
    cmp     w19, #8
    b.eq    sftp_fstat
    cmp     w19, #9
    b.eq    sftp_setstat
    cmp     w19, #10
    b.eq    sftp_fsetstat
    cmp     w19, #11
    b.eq    sftp_opendir
    cmp     w19, #12
    b.eq    sftp_readdir
    cmp     w19, #13
    b.eq    sftp_remove
    cmp     w19, #14
    b.eq    sftp_mkdir
    cmp     w19, #15
    b.eq    sftp_remove
    cmp     w19, #16
    b.eq    sftp_realpath
    cmp     w19, #18
    b.eq    sftp_rename
    cmp     w19, #200
    b.eq    sftp_extended
    mov     w0, w20
    mov     w1, #8
    adrp    x2, ssh_str_unsupported
    add     x2, x2, :lo12:ssh_str_unsupported
    bl      ssh_sftp_status
    b       sftp_done
sftp_init:
    bl      ssh_get_u32             // versao cliente
    mov     w0, #2
    mov     w1, #3
    // VERSION nao tem id: construir a mao
    adrp    x0, ssh_sftp_buf
    add     x0, x0, :lo12:ssh_sftp_buf
    mov     w1, #40000
    bl      ssh_build_init
    mov     w0, #2
    bl      ssh_put_u8
    mov     w0, #3
    bl      ssh_put_u32
    adrp    x0, ssh_str_ext_posix
    add     x0, x0, :lo12:ssh_str_ext_posix
    bl      ssh_put_cstr
    adrp    x0, ssh_str_one
    add     x0, x0, :lo12:ssh_str_one
    bl      ssh_put_cstr
    adrp    x0, ssh_str_ext_statvfs
    add     x0, x0, :lo12:ssh_str_ext_statvfs
    bl      ssh_put_cstr
    adrp    x0, ssh_str_two
    add     x0, x0, :lo12:ssh_str_two
    bl      ssh_put_cstr
    bl      ssh_sftp_send_built
    mov     w0, #0
    b       99f
sftp_open:
    bl      ssh_sftp_flush_all
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    mov     w1, #SSH_PATH_MAX
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    sftp_bad
    bl      ssh_get_u32
    mov     w21, w0                 // pflags
    // attrs: ignorar resto
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_path_b
    add     x1, x1, :lo12:ssh_path_b
    bl      ssh_normalize_path
    cbnz    w0, sftp_bad
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    bl      fs_stat_path
    cbz     w0, 1f
    tst     w21, #8                 // CREAT
    b.eq    sftp_noent
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    bl      fs_create_file
    cmp     w0, #0
    b.lt    sftp_fail
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    bl      fs_stat_path
    cbnz    w0, sftp_fail
    b       2f
1:  tst     w21, #32                // EXCL
    b.eq    2f
    tst     w21, #8
    b.ne    sftp_fail
2:  adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    ldr     w0, [x0, #268]
    cmp     w0, #1
    b.eq    sftp_fail
    tst     w21, #16                // TRUNC
    b.eq    3f
    bl      ssh_sftp_cache_free_all
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    adrp    x1, ssh_zero_byte
    add     x1, x1, :lo12:ssh_zero_byte
    mov     w2, #0
    bl      fs_write_path
    cbnz    w0, sftp_fail
3:  mov     w0, #0
    adrp    x1, ssh_path_b
    add     x1, x1, :lo12:ssh_path_b
    mov     w2, w21
    bl      ssh_sftp_handle_alloc
    cmp     w0, #0
    b.lt    sftp_fail
    mov     w21, w0
    mov     w0, #102
    mov     w1, w20
    bl      ssh_sftp_build
    // handle = string de 4 bytes BE (indice+1)
    add     w0, w21, #1
    str     w0, [sp, #72]
    adrp    x0, ssh_tmp_be32
    add     x0, x0, :lo12:ssh_tmp_be32
    ldr     w1, [sp, #72]
    lsr     w2, w1, #24
    strb    w2, [x0]
    lsr     w2, w1, #16
    strb    w2, [x0, #1]
    lsr     w2, w1, #8
    strb    w2, [x0, #2]
    strb    w1, [x0, #3]
    mov     w1, #4
    bl      ssh_put_string
    bl      ssh_sftp_send_built
    b       sftp_done
sftp_close:
    bl      ssh_sftp_handle_get
    cmp     w0, #0
    b.lt    sftp_fail
    mov     w21, w0
    bl      ssh_sftp_flush_handle
    mov     w22, w0
    mov     w0, w21
    bl      ssh_sftp_cache_free
    adrp    x1, ssh_sftp_used
    add     x1, x1, :lo12:ssh_sftp_used
    strb    wzr, [x1, x21]
    cbnz    w22, sftp_fail
    mov     w0, w20
    bl      ssh_sftp_ok
    b       sftp_done
sftp_read:
    bl      ssh_sftp_handle_get
    cmp     w0, #0
    b.lt    sftp_fail
    mov     w21, w0
    bl      ssh_get_u64
    mov     x22, x0                 // offset
    bl      ssh_get_u32
    mov     w23, w0                 // len pedido
    bl      ssh_parse_ok
    cbz     w0, sftp_bad
    mov     w0, w21
    bl      ssh_sftp_flush_handle
    cbnz    w0, sftp_fail
    movz    x0, #65535
    movk    x0, #65535, lsl #16
    cmp     x22, x0
    b.hi    sftp_eof
    cmp     w23, #8192
    b.le    1f
    mov     w23, #8192
1:  mov     w0, w21
    bl      ssh_sftp_handle_path
    mov     x1, x0
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    mov     x2, #SSH_PATH_MAX
    bl      ssh_memcpy
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    adrp    x1, ssh_io_buf
    add     x1, x1, :lo12:ssh_io_buf
    mov     w2, w23
    mov     w3, w22
    bl      fs_read_at
    cmp     w0, #0
    b.le    sftp_eof
    mov     w23, w0
    mov     w0, #103
    mov     w1, w20
    bl      ssh_sftp_build
    adrp    x0, ssh_io_buf
    add     x0, x0, :lo12:ssh_io_buf
    mov     w1, w23
    bl      ssh_put_string
    bl      ssh_sftp_send_built
    b       sftp_done
sftp_eof:
    mov     w0, w20
    mov     w1, #1
    adrp    x2, ssh_str_eof
    add     x2, x2, :lo12:ssh_str_eof
    bl      ssh_sftp_status
    b       sftp_done
sftp_write:
    bl      ssh_sftp_handle_get
    cmp     w0, #0
    b.lt    sftp_fail
    mov     w21, w0
    bl      ssh_get_u64
    mov     x22, x0
    bl      ssh_get_string
    mov     x23, x0
    mov     w24, w1
    bl      ssh_parse_ok
    cbz     w0, sftp_bad
    mov     w0, w21
    bl      ssh_sftp_handle_path
    mov     x1, x0
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    mov     x2, #SSH_PATH_MAX
    bl      ssh_memcpy
    adrp    x0, ssh_sftp_cache_ptr
    add     x0, x0, :lo12:ssh_sftp_cache_ptr
    ldr     x25, [x0, w21, uxtw #3]
    cbnz    x25, 10f
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    bl      fs_stat_path
    cbnz    w0, sftp_noent
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    ldr     x25, [x0, #256]
    mov     x0, #SSH_FILE_MAX
    cmp     x25, x0
    b.hi    sftp_fail
    mov     x0, #SSH_FILE_MAX
    bl      kmalloc
    cbz     x0, sftp_fail
    adrp    x1, ssh_sftp_cache_ptr
    add     x1, x1, :lo12:ssh_sftp_cache_ptr
    str     x0, [x1, w21, uxtw #3]
    mov     w1, #0
    mov     x2, #SSH_FILE_MAX
    bl      ssh_memset
    adrp    x0, ssh_sftp_cache_size
    add     x0, x0, :lo12:ssh_sftp_cache_size
    str     x25, [x0, w21, uxtw #3]
    cbz     x25, 10f
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    adrp    x1, ssh_sftp_cache_ptr
    add     x1, x1, :lo12:ssh_sftp_cache_ptr
    ldr     x1, [x1, w21, uxtw #3]
    mov     w2, w25
    mov     w3, #0
    bl      fs_read_at
    cmp     w0, #0
    b.lt    sftp_fail
10: adrp    x0, ssh_sftp_cache_size
    add     x0, x0, :lo12:ssh_sftp_cache_size
    ldr     x25, [x0, w21, uxtw #3]
    adrp    x0, ssh_sftp_flags
    add     x0, x0, :lo12:ssh_sftp_flags
    ldr     w0, [x0, w21, uxtw #2]
    tst     w0, #4                  // APPEND
    b.eq    1f
    mov     x22, x25
1:  add     x26, x22, w24, uxtw
    mov     x0, #SSH_FILE_MAX
    cmp     x26, x0
    b.hi    sftp_fail
    adrp    x0, ssh_sftp_cache_ptr
    add     x0, x0, :lo12:ssh_sftp_cache_ptr
    ldr     x0, [x0, w21, uxtw #3]
    add     x0, x0, x22
    mov     x1, x23
    mov     w2, w24
    bl      ssh_memcpy
    cmp     x26, x25
    b.le    2f
    adrp    x0, ssh_sftp_cache_size
    add     x0, x0, :lo12:ssh_sftp_cache_size
    str     x26, [x0, w21, uxtw #3]
2:  adrp    x0, ssh_sftp_cache_dirty
    add     x0, x0, :lo12:ssh_sftp_cache_dirty
    mov     w1, #1
    str     w1, [x0, w21, uxtw #2]
    mov     w0, w20
    bl      ssh_sftp_ok
    b       sftp_done
sftp_stat:
    bl      ssh_sftp_flush_all
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    mov     w1, #SSH_PATH_MAX
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    sftp_bad
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_path_b
    add     x1, x1, :lo12:ssh_path_b
    bl      ssh_normalize_path
    cbnz    w0, sftp_bad
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    bl      fs_stat_path
    cbnz    w0, sftp_noent
    mov     w0, #105
    mov     w1, w20
    bl      ssh_sftp_build
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    bl      ssh_sftp_attrs
    bl      ssh_sftp_send_built
    b       sftp_done
sftp_fstat:
    bl      ssh_sftp_handle_get
    cmp     w0, #0
    b.lt    sftp_fail
    mov     w21, w0
    bl      ssh_sftp_flush_handle
    cbnz    w0, sftp_fail
    mov     w0, w21
    bl      ssh_sftp_handle_path
    mov     x1, x0
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    mov     x2, #SSH_PATH_MAX
    bl      ssh_memcpy
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    bl      fs_stat_path
    cbnz    w0, sftp_noent
    mov     w0, #105
    mov     w1, w20
    bl      ssh_sftp_build
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    bl      ssh_sftp_attrs
    bl      ssh_sftp_send_built
    b       sftp_done
sftp_setstat:
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    mov     w1, #SSH_PATH_MAX
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    sftp_bad
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_path_b
    add     x1, x1, :lo12:ssh_path_b
    bl      ssh_normalize_path
    cbnz    w0, sftp_bad
    b       sftp_attrs_apply
sftp_fsetstat:
    bl      ssh_sftp_handle_get
    cmp     w0, #0
    b.lt    sftp_fail
    bl      ssh_sftp_handle_path
    mov     x1, x0
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    mov     x2, #SSH_PATH_MAX
    bl      ssh_memcpy
sftp_attrs_apply:
    bl      ssh_get_u32
    mov     w21, w0                 // flags attrs
    bl      ssh_parse_ok
    cbz     w0, sftp_bad
    tst     w21, #1
    b.eq    1f
    bl      ssh_get_u64
    mov     x22, x0
    bl      ssh_sftp_flush_all
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    mov     x1, x22
    bl      ssh_sftp_truncate
    cbnz    w0, sftp_fail
    bl      ssh_sftp_cache_free_all
1:  mov     w0, w20
    bl      ssh_sftp_ok
    b       sftp_done
sftp_opendir:
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    mov     w1, #SSH_PATH_MAX
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    sftp_bad
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_path_b
    add     x1, x1, :lo12:ssh_path_b
    bl      ssh_normalize_path
    cbnz    w0, sftp_bad
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    bl      fs_stat_path
    cbnz    w0, sftp_noent
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    ldr     w0, [x0, #268]
    cmp     w0, #1
    b.ne    sftp_fail
    mov     w0, #1
    adrp    x1, ssh_path_b
    add     x1, x1, :lo12:ssh_path_b
    mov     w2, #0
    bl      ssh_sftp_handle_alloc
    cmp     w0, #0
    b.lt    sftp_fail
    mov     w21, w0
    mov     w0, #102
    mov     w1, w20
    bl      ssh_sftp_build
    add     w0, w21, #1
    str     w0, [sp, #72]
    adrp    x0, ssh_tmp_be32
    add     x0, x0, :lo12:ssh_tmp_be32
    ldr     w1, [sp, #72]
    lsr     w2, w1, #24
    strb    w2, [x0]
    lsr     w2, w1, #16
    strb    w2, [x0, #1]
    lsr     w2, w1, #8
    strb    w2, [x0, #2]
    strb    w1, [x0, #3]
    mov     w1, #4
    bl      ssh_put_string
    bl      ssh_sftp_send_built
    b       sftp_done
sftp_readdir:
    bl      ssh_sftp_handle_get
    cmp     w0, #0
    b.lt    sftp_fail
    mov     w21, w0
    bl      ssh_sftp_handle_path
    mov     x1, x0
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    mov     x2, #SSH_PATH_MAX
    bl      ssh_memcpy
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    bl      fs_stat_path
    cbnz    w0, sftp_noent
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    ldr     w22, [x0, #264]         // id pasta
    adrp    x0, ssh_sftp_index
    add     x0, x0, :lo12:ssh_sftp_index
    ldr     w23, [x0, w21, uxtw #2] // slot inicial
    // contar primeiro (max 16) sem construir
    mov     w24, #0
    mov     w25, w23
1:  adrp    x0, fs_slots
    add     x0, x0, :lo12:fs_slots
    ldr     w0, [x0]
    cmp     w25, w0
    b.ge    2f
    cmp     w24, #16
    b.ge    2f
    adrp    x0, fs_table
    add     x0, x0, :lo12:fs_table
    mov     w1, #288
    mul     w1, w25, w1
    add     x0, x0, w1, uxtw
    ldrb    w1, [x0]
    cbz     w1, 11f
    ldr     w1, [x0, #272]
    cmp     w1, w22
    b.ne    11f
    ldr     w0, [x0, #264]
    mov     w1, #0
    str     w24, [sp, #72]
    str     w25, [sp, #76]
    bl      fs_perm_id
    ldr     w24, [sp, #72]
    ldr     w25, [sp, #76]
    cbz     w0, 11f
    add     w24, w24, #1
11: add     w25, w25, #1
    b       1b
2:  cbz     w24, sftp_eof
    mov     w0, #104
    mov     w1, w20
    bl      ssh_sftp_build
    mov     w0, w24
    bl      ssh_put_u32
    mov     w26, #0                 // emitidos
    mov     w25, w23
3:  cmp     w26, w24
    b.ge    4f
    adrp    x0, fs_table
    add     x0, x0, :lo12:fs_table
    mov     w1, #288
    mul     w1, w25, w1
    add     x23, x0, w1, uxtw
    ldrb    w0, [x23]
    cbz     w0, 31f
    ldr     w0, [x23, #272]
    cmp     w0, w22
    b.ne    31f
    ldr     w0, [x23, #264]
    mov     w1, #0
    str     w25, [sp, #72]
    str     w26, [sp, #76]
    bl      fs_perm_id
    ldr     w25, [sp, #72]
    ldr     w26, [sp, #76]
    cbz     w0, 31f
    adrp    x0, fs_table
    add     x0, x0, :lo12:fs_table
    mov     w1, #288
    mul     w1, w25, w1
    add     x23, x0, w1, uxtw
    mov     x0, x23
    bl      ssh_put_cstr            // filename
    // longname estilo ls -l (tipo, tamanho, data zero, nome)
    bl      ssh_text_reset
    ldr     w0, [x23, #268]
    cmp     w0, #1
    b.ne    32f
    adrp    x0, ssh_str_ls_dir
    add     x0, x0, :lo12:ssh_str_ls_dir
    bl      ssh_text_add
    b       33f
32: adrp    x0, ssh_str_ls_file
    add     x0, x0, :lo12:ssh_str_ls_file
    bl      ssh_text_add
    ldr     x0, [x23, #256]
    bl      ssh_text_add_u64
    adrp    x0, ssh_str_ls_date
    add     x0, x0, :lo12:ssh_str_ls_date
    bl      ssh_text_add
33: mov     x0, x23
    bl      ssh_text_add
    adrp    x0, ssh_text_buf
    add     x0, x0, :lo12:ssh_text_buf
    bl      ssh_put_cstr
    mov     x0, x23
    bl      ssh_sftp_attrs
    add     w26, w26, #1
31: add     w25, w25, #1
    b       3b
4:  adrp    x0, ssh_sftp_index
    add     x0, x0, :lo12:ssh_sftp_index
    str     w25, [x0, w21, uxtw #2]
    bl      ssh_sftp_send_built
    b       sftp_done
sftp_remove:
    bl      ssh_sftp_flush_all
    bl      ssh_sftp_cache_free_all
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    mov     w1, #SSH_PATH_MAX
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    sftp_bad
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_path_b
    add     x1, x1, :lo12:ssh_path_b
    bl      ssh_normalize_path
    cbnz    w0, sftp_bad
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    bl      fs_delete_tree
    cbnz    w0, sftp_fail
    mov     w0, w20
    bl      ssh_sftp_ok
    b       sftp_done
sftp_mkdir:
    bl      ssh_sftp_flush_all
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    mov     w1, #SSH_PATH_MAX
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    sftp_bad
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_path_b
    add     x1, x1, :lo12:ssh_path_b
    bl      ssh_normalize_path
    cbnz    w0, sftp_bad
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    bl      fs_mkdir
    cmp     w0, #0
    b.lt    sftp_fail
    mov     w0, w20
    bl      ssh_sftp_ok
    b       sftp_done
sftp_realpath:
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    mov     w1, #SSH_PATH_MAX
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    sftp_bad
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_path_b
    add     x1, x1, :lo12:ssh_path_b
    bl      ssh_normalize_path
    cbnz    w0, sftp_bad
    mov     w0, #104
    mov     w1, w20
    bl      ssh_sftp_build
    mov     w0, #1
    bl      ssh_put_u32
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    bl      ssh_put_cstr
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    bl      ssh_put_cstr
    // attrs: stat se existir, senao pasta generica
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    bl      fs_stat_path
    cbz     w0, 1f
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    mov     w1, #0
    mov     x2, #288
    bl      ssh_memset
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    mov     w1, #1
    str     w1, [x0, #268]
    mov     w1, #((7<<6)|5)
    strh    w1, [x0, #278]
1:  adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    bl      ssh_sftp_attrs
    bl      ssh_sftp_send_built
    b       sftp_done
sftp_rename:
    bl      ssh_sftp_flush_all
    bl      ssh_sftp_cache_free_all
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    mov     w1, #SSH_PATH_MAX
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    sftp_bad
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_path_b
    add     x1, x1, :lo12:ssh_path_b
    bl      ssh_normalize_path
    cbnz    w0, sftp_bad
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    mov     w1, #SSH_PATH_MAX
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    sftp_bad
    // destino normalizado para ssh_job_path (temporario)
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_job_path
    add     x1, x1, :lo12:ssh_job_path
    bl      ssh_normalize_path
    cbnz    w0, sftp_bad
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    adrp    x1, ssh_job_path
    add     x1, x1, :lo12:ssh_job_path
    bl      fs_move
    cbnz    w0, sftp_fail
    mov     w0, w20
    bl      ssh_sftp_ok
    b       sftp_done
sftp_extended:
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    mov     w1, #128
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    sftp_bad
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_str_ext_statvfs
    add     x1, x1, :lo12:ssh_str_ext_statvfs
    bl      ssh_streq
    cbnz    w0, sftp_ext_statvfs
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_str_ext_posix
    add     x1, x1, :lo12:ssh_str_ext_posix
    bl      ssh_streq
    cbnz    w0, sftp_rename
    mov     w0, w20
    mov     w1, #8
    adrp    x2, ssh_str_unsupported
    add     x2, x2, :lo12:ssh_str_unsupported
    bl      ssh_sftp_status
    b       sftp_done
sftp_ext_statvfs:
    adrp    x0, ssh_space_buf
    add     x0, x0, :lo12:ssh_space_buf
    bl      fs_space_info
    cbnz    w0, sftp_fail
    mov     w0, #201
    mov     w1, w20
    bl      ssh_sftp_build
    mov     x0, #512
    bl      ssh_put_u64              // f_bsize
    mov     x0, #512
    bl      ssh_put_u64              // f_frsize
    adrp    x0, ssh_space_buf
    add     x0, x0, :lo12:ssh_space_buf
    ldr     x0, [x0, #48]
    bl      ssh_put_u64              // f_blocks
    adrp    x0, ssh_space_buf
    add     x0, x0, :lo12:ssh_space_buf
    ldr     x0, [x0, #40]
    bl      ssh_put_u64              // f_bfree
    adrp    x0, ssh_space_buf
    add     x0, x0, :lo12:ssh_space_buf
    ldr     x0, [x0, #40]
    bl      ssh_put_u64              // f_bavail
    adrp    x0, ssh_space_buf
    add     x0, x0, :lo12:ssh_space_buf
    ldr     w0, [x0, #28]
    bl      ssh_put_u64              // f_files
    adrp    x0, ssh_space_buf
    add     x0, x0, :lo12:ssh_space_buf
    ldr     w1, [x0, #28]
    ldr     w0, [x0, #24]
    sub     w0, w1, w0
    bl      ssh_put_u64              // f_ffree
    adrp    x0, ssh_space_buf
    add     x0, x0, :lo12:ssh_space_buf
    ldr     w1, [x0, #28]
    ldr     w0, [x0, #24]
    sub     w0, w1, w0
    bl      ssh_put_u64              // f_favail
    mov     x0, #0
    bl      ssh_put_u64              // f_fsid
    mov     x0, #0
    bl      ssh_put_u64              // f_flag
    mov     x0, #255
    bl      ssh_put_u64              // f_namemax
    bl      ssh_sftp_send_built
    b       sftp_done
sftp_noent:
    mov     w0, w20
    bl      ssh_sftp_notfound
    b       sftp_done
sftp_fail:
    mov     w0, w20
    bl      ssh_sftp_fail
    b       sftp_done
sftp_bad:
    mov     w0, w20
    mov     w1, #5
    adrp    x2, ssh_str_bad_msg
    add     x2, x2, :lo12:ssh_str_bad_msg
    bl      ssh_sftp_status
sftp_done:
    bl      ssh_session_leave
    mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ssh_sftp_data: x0=dados w1=len -> w0=0/-1
// Acrescenta e processa em fatias: um pacote completo seguido
// de bytes do seguinte nunca transborda ssh_sftp_rx.
ssh_sftp_data:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     w21, #0                 // indice na entrada
sftp_data_loop:
    cmp     w21, w20
    b.ge    sftp_data_final

sftp_data_proc_a:
    bl      ssh_tx_free
    cmp     w0, #16384
    b.lt    sftp_data_done_a
    adrp    x0, ssh_sftp_rx_len
    add     x0, x0, :lo12:ssh_sftp_rx_len
    ldr     w22, [x0]
    cmp     w22, #4
    b.lt    sftp_data_done_a
    adrp    x0, ssh_sftp_rx
    add     x0, x0, :lo12:ssh_sftp_rx
    ldrb    w1, [x0]
    lsl     w1, w1, #8
    ldrb    w2, [x0, #1]
    orr     w1, w1, w2
    lsl     w1, w1, #8
    ldrb    w2, [x0, #2]
    orr     w1, w1, w2
    lsl     w1, w1, #8
    ldrb    w2, [x0, #3]
    orr     w1, w1, w2
    cmp     w1, #1
    b.lt    sftp_data_fail
    mov     w9, #65532
    cmp     w1, w9
    b.hi    sftp_data_fail
    add     w2, w1, #4
    cmp     w22, w2
    b.lt    sftp_data_done_a
    ldrb    w9, [x0, #4]            // tipo SFTP
    cmp     w9, #5                  // READ: resposta ate 8 KiB
    b.ne    sftp_data_go_a
    adrp    x9, ssh_chan_window
    add     x9, x9, :lo12:ssh_chan_window
    ldr     w9, [x9]
    cmp     w9, #16384
    b.lt    sftp_data_done_a
    adrp    x9, ssh_out_len
    add     x9, x9, :lo12:ssh_out_len
    ldr     w9, [x9]
    cmp     w9, #65536
    b.hi    sftp_data_done_a
sftp_data_go_a:
    str     w2, [sp, #48]
    adrp    x0, ssh_sftp_rx
    add     x0, x0, :lo12:ssh_sftp_rx
    add     x0, x0, #4
    bl      ssh_sftp_packet
    cbnz    w0, sftp_data_fail
    ldr     w2, [sp, #48]
    adrp    x0, ssh_sftp_rx_len
    add     x0, x0, :lo12:ssh_sftp_rx_len
    ldr     w22, [x0]
    sub     w22, w22, w2
    str     w22, [x0]
    cbz     w22, sftp_data_proc_a
    adrp    x0, ssh_sftp_rx
    add     x0, x0, :lo12:ssh_sftp_rx
    add     x1, x0, w2, uxtw
    mov     w2, w22
    bl      ssh_memcpy
    b       sftp_data_proc_a
sftp_data_done_a:
    adrp    x0, ssh_sftp_rx_len
    add     x0, x0, :lo12:ssh_sftp_rx_len
    ldr     w22, [x0]
    mov     w9, #65536
    sub     w9, w9, w22             // capacidade livre
    cbz     w9, sftp_data_fail
    sub     w10, w20, w21           // restantes
    cmp     w10, w9
    b.le    sftp_data_chunk
    mov     w10, w9
sftp_data_chunk:
    str     w10, [sp, #44]
    adrp    x0, ssh_sftp_rx
    add     x0, x0, :lo12:ssh_sftp_rx
    add     x0, x0, w22, uxtw
    add     x1, x19, w21, uxtw
    mov     w2, w10
    bl      ssh_memcpy
    ldr     w10, [sp, #44]
    add     w21, w21, w10
    adrp    x0, ssh_sftp_rx_len
    add     x0, x0, :lo12:ssh_sftp_rx_len
    ldr     w22, [x0]
    add     w22, w22, w10
    str     w22, [x0]
    b       sftp_data_loop
sftp_data_final:

sftp_data_proc_b:
    bl      ssh_tx_free
    cmp     w0, #16384
    b.lt    sftp_data_done_b
    adrp    x0, ssh_sftp_rx_len
    add     x0, x0, :lo12:ssh_sftp_rx_len
    ldr     w22, [x0]
    cmp     w22, #4
    b.lt    sftp_data_done_b
    adrp    x0, ssh_sftp_rx
    add     x0, x0, :lo12:ssh_sftp_rx
    ldrb    w1, [x0]
    lsl     w1, w1, #8
    ldrb    w2, [x0, #1]
    orr     w1, w1, w2
    lsl     w1, w1, #8
    ldrb    w2, [x0, #2]
    orr     w1, w1, w2
    lsl     w1, w1, #8
    ldrb    w2, [x0, #3]
    orr     w1, w1, w2
    cmp     w1, #1
    b.lt    sftp_data_fail
    mov     w9, #65532
    cmp     w1, w9
    b.hi    sftp_data_fail
    add     w2, w1, #4
    cmp     w22, w2
    b.lt    sftp_data_done_b
    ldrb    w9, [x0, #4]            // tipo SFTP
    cmp     w9, #5                  // READ: resposta ate 8 KiB
    b.ne    sftp_data_go_b
    adrp    x9, ssh_chan_window
    add     x9, x9, :lo12:ssh_chan_window
    ldr     w9, [x9]
    cmp     w9, #16384
    b.lt    sftp_data_done_b
    adrp    x9, ssh_out_len
    add     x9, x9, :lo12:ssh_out_len
    ldr     w9, [x9]
    cmp     w9, #65536
    b.hi    sftp_data_done_b
sftp_data_go_b:
    str     w2, [sp, #48]
    adrp    x0, ssh_sftp_rx
    add     x0, x0, :lo12:ssh_sftp_rx
    add     x0, x0, #4
    bl      ssh_sftp_packet
    cbnz    w0, sftp_data_fail
    ldr     w2, [sp, #48]
    adrp    x0, ssh_sftp_rx_len
    add     x0, x0, :lo12:ssh_sftp_rx_len
    ldr     w22, [x0]
    sub     w22, w22, w2
    str     w22, [x0]
    cbz     w22, sftp_data_proc_b
    adrp    x0, ssh_sftp_rx
    add     x0, x0, :lo12:ssh_sftp_rx
    add     x1, x0, w2, uxtw
    mov     w2, w22
    bl      ssh_memcpy
    b       sftp_data_proc_b
sftp_data_done_b:
    mov     w0, #0
    b       sftp_data_ret
sftp_data_fail:
    mov     w0, #-1
sftp_data_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- SCP legado (-O) ----------
ssh_scp_ack:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, ssh_zero_byte
    add     x0, x0, :lo12:ssh_zero_byte
    mov     w1, #1
    bl      ssh_chan_send
    ldp     x19, x30, [sp], #16
    ret

ssh_scp_fail_exit:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, ssh_str_scp_fail
    add     x0, x0, :lo12:ssh_str_scp_fail
    bl      ssh_chan_send_err
    mov     w0, #1
    bl      ssh_chan_exit_status
    bl      ssh_chan_close_send
    adrp    x0, ssh_scp_state
    add     x0, x0, :lo12:ssh_scp_state
    str     wzr, [x0]
    ldp     x19, x30, [sp], #16
    ret

// ssh_scp_start: w0=0 sink(-t) 1 source(-f) x1=caminho -> w0=0/-1
ssh_scp_start:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    mov     x0, x20
    adrp    x1, ssh_scp_target
    add     x1, x1, :lo12:ssh_scp_target
    bl      ssh_normalize_path
    cbnz    w0, 90f
    adrp    x0, ssh_chan_mode
    add     x0, x0, :lo12:ssh_chan_mode
    mov     w1, #4
    str     w1, [x0]
    cbz     w19, 1f
    // source
    bl      ssh_session_apply
    adrp    x0, ssh_scp_target
    add     x0, x0, :lo12:ssh_scp_target
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    bl      fs_stat_path
    mov     w21, w0
    bl      ssh_session_leave
    cbnz    w21, 90f
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    ldr     w0, [x0, #268]
    cmp     w0, #1
    b.eq    90f
    adrp    x0, ssh_job_path
    add     x0, x0, :lo12:ssh_job_path
    adrp    x1, ssh_scp_target
    add     x1, x1, :lo12:ssh_scp_target
    mov     x2, #SSH_PATH_MAX
    bl      ssh_memcpy
    adrp    x0, ssh_scp_state
    add     x0, x0, :lo12:ssh_scp_state
    mov     w1, #3
    str     w1, [x0]
    adrp    x0, ssh_scp_stage
    add     x0, x0, :lo12:ssh_scp_stage
    str     wzr, [x0]
    mov     w0, #0
    b       99f
1:  adrp    x0, ssh_scp_state
    add     x0, x0, :lo12:ssh_scp_state
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, ssh_scp_line_len
    add     x0, x0, :lo12:ssh_scp_line_len
    str     wzr, [x0]
    bl      ssh_scp_ack
    mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ssh_scp_header: linha completa em ssh_scp_line -> w0=0/-1
ssh_scp_header:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x19, ssh_scp_line
    add     x19, x19, :lo12:ssh_scp_line
    ldrb    w0, [x19]
    cmp     w0, #'T'
    b.eq    80f
    cmp     w0, #'E'
    b.eq    80f
    cmp     w0, #'C'
    b.eq    1f
    cmp     w0, #'D'
    b.eq    1f
    b       90f
1:  // Cmmmm tamanho nome / Dmmmm 0 nome
    mov     x20, x19
2:  ldrb    w0, [x20]
    cbz     w0, 90f
    cmp     w0, #' '
    b.eq    3f
    add     x20, x20, #1
    b       2b
3:  add     x20, x20, #1
    mov     x21, #0                 // tamanho
31: ldrb    w0, [x20]
    cmp     w0, #'0'
    b.lt    32f
    cmp     w0, #'9'
    b.gt    32f
    mov     x1, #10
    mul     x21, x21, x1
    sub     w0, w0, #'0'
    add     x21, x21, w0, uxtw
    add     x20, x20, #1
    b       31b
32: cmp     w0, #' '
    b.ne    90f
    add     x20, x20, #1            // nome (sem barras)
    mov     x22, x20
33: ldrb    w0, [x22]
    cbz     w0, 34f
    cmp     w0, #'/'
    b.eq    90f
    add     x22, x22, #1
    b       33b
34: // destino: se target for pasta, juntar nome
    bl      ssh_session_apply
    adrp    x0, ssh_scp_target
    add     x0, x0, :lo12:ssh_scp_target
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    bl      fs_stat_path
    mov     w9, w0
    bl      ssh_session_leave
    str     w9, [sp, #40]
    adrp    x0, ssh_scp_target
    add     x0, x0, :lo12:ssh_scp_target
    bl      ssh_strlen
    str     w0, [sp, #44]
    mov     x0, x20
    bl      ssh_strlen
    ldr     w1, [sp, #44]
    add     w0, w0, w1
    add     w0, w0, #2
    cmp     w0, #1000
    b.hi    90f
    ldr     w9, [sp, #40]
    adrp    x0, ssh_scp_path
    add     x0, x0, :lo12:ssh_scp_path
    adrp    x1, ssh_scp_target
    add     x1, x1, :lo12:ssh_scp_target
    bl      ssh_append_str
    cbnz    w9, 35f
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    ldr     w1, [x1, #268]
    cmp     w1, #1
    b.ne    35f
    mov     w1, #'/'
    strb    w1, [x0], #1
    mov     x1, x20
    bl      ssh_append_str
35: strb    wzr, [x0]
    ldrb    w0, [x19]
    cmp     w0, #'D'
    b.ne    4f
    bl      ssh_session_apply
    adrp    x0, ssh_scp_path
    add     x0, x0, :lo12:ssh_scp_path
    bl      fs_mkdir
    bl      ssh_session_leave
    // pasta nova vira target dos proximos (recursivo simples)
    adrp    x0, ssh_scp_target
    add     x0, x0, :lo12:ssh_scp_target
    adrp    x1, ssh_scp_path
    add     x1, x1, :lo12:ssh_scp_path
    mov     x2, #SSH_PATH_MAX
    bl      ssh_memcpy
    b       80f
4:  mov     x0, #SSH_FILE_MAX
    cmp     x21, x0
    b.hi    90f
    adrp    x0, ssh_scp_size
    add     x0, x0, :lo12:ssh_scp_size
    str     x21, [x0]
    adrp    x0, ssh_scp_remaining
    add     x0, x0, :lo12:ssh_scp_remaining
    str     x21, [x0]
    mov     x0, x21
    cbnz    x0, 41f
    mov     x0, #1
41: bl      kmalloc
    cbz     x0, 90f
    adrp    x1, ssh_scp_buf
    add     x1, x1, :lo12:ssh_scp_buf
    str     x0, [x1]
    adrp    x0, ssh_scp_state
    add     x0, x0, :lo12:ssh_scp_state
    mov     w1, #2
    str     w1, [x0]
80: bl      ssh_scp_ack
    mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ssh_scp_data: x0=dados w1=len
ssh_scp_data:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     w21, #0                 // indice
1:  cmp     w21, w20
    b.ge    99f
    adrp    x0, ssh_scp_state
    add     x0, x0, :lo12:ssh_scp_state
    ldr     w22, [x0]
    cmp     w22, #1
    b.eq    2f
    cmp     w22, #2
    b.eq    3f
    cmp     w22, #4
    b.eq    4f
    cmp     w22, #3
    b.eq    5f
    b       99f
2:  ldrb    w0, [x19, x21]
    add     w21, w21, #1
    cmp     w0, #10
    b.eq    21f
    adrp    x1, ssh_scp_line_len
    add     x1, x1, :lo12:ssh_scp_line_len
    ldr     w2, [x1]
    cmp     w2, #1000
    b.ge    90f
    adrp    x3, ssh_scp_line
    add     x3, x3, :lo12:ssh_scp_line
    strb    w0, [x3, x2]
    add     w2, w2, #1
    str     w2, [x1]
    b       1b
21: adrp    x1, ssh_scp_line_len
    add     x1, x1, :lo12:ssh_scp_line_len
    ldr     w2, [x1]
    adrp    x3, ssh_scp_line
    add     x3, x3, :lo12:ssh_scp_line
    strb    wzr, [x3, x2]
    str     wzr, [x1]
    str     w21, [sp, #40]
    bl      ssh_scp_header
    ldr     w21, [sp, #40]
    cbnz    w0, 90f
    b       1b
3:  adrp    x0, ssh_scp_remaining
    add     x0, x0, :lo12:ssh_scp_remaining
    ldr     x22, [x0]
    cbz     x22, 31f
    sub     w9, w20, w21
    cmp     x22, w9, uxtw
    b.le    32f
    mov     x22, x9
32: adrp    x0, ssh_scp_buf
    add     x0, x0, :lo12:ssh_scp_buf
    ldr     x0, [x0]
    adrp    x1, ssh_scp_size
    add     x1, x1, :lo12:ssh_scp_size
    ldr     x1, [x1]
    adrp    x2, ssh_scp_remaining
    add     x2, x2, :lo12:ssh_scp_remaining
    ldr     x2, [x2]
    sub     x1, x1, x2
    add     x0, x0, x1
    add     x1, x19, w21, uxtw
    mov     w2, w22
    str     w21, [sp, #40]
    str     x22, [sp, #48]
    bl      ssh_memcpy
    ldr     w21, [sp, #40]
    ldr     x22, [sp, #48]
    add     w21, w21, w22
    adrp    x0, ssh_scp_remaining
    add     x0, x0, :lo12:ssh_scp_remaining
    ldr     x1, [x0]
    sub     x1, x1, x22
    str     x1, [x0]
    cbnz     x1, 1b
31: adrp    x0, ssh_scp_state
    add     x0, x0, :lo12:ssh_scp_state
    mov     w1, #4
    str     w1, [x0]
    b       1b
4:  ldrb    w0, [x19, x21]
    add     w21, w21, #1
    cbnz    w0, 90f
    bl      ssh_session_apply
    adrp    x0, ssh_scp_path
    add     x0, x0, :lo12:ssh_scp_path
    adrp    x1, ssh_scp_buf
    add     x1, x1, :lo12:ssh_scp_buf
    ldr     x1, [x1]
    adrp    x2, ssh_scp_size
    add     x2, x2, :lo12:ssh_scp_size
    ldr     w2, [x2]
    str     w21, [sp, #40]
    bl      fs_write_path
    ldr     w21, [sp, #40]
    mov     w22, w0
    bl      ssh_session_leave
    adrp    x0, ssh_scp_buf
    add     x0, x0, :lo12:ssh_scp_buf
    ldr     x0, [x0]
    cbz     x0, 41f
    str     w21, [sp, #40]
    str     w22, [sp, #44]
    bl      kfree
    ldr     w21, [sp, #40]
    ldr     w22, [sp, #44]
    adrp    x0, ssh_scp_buf
    add     x0, x0, :lo12:ssh_scp_buf
    str     xzr, [x0]
41: cbnz    w22, 90f
    adrp    x0, ssh_scp_state
    add     x0, x0, :lo12:ssh_scp_state
    mov     w1, #1
    str     w1, [x0]
    str     w21, [sp, #40]
    bl      ssh_scp_ack
    ldr     w21, [sp, #40]
    b       1b
5:  // source: acks do cliente
    ldrb    w0, [x19, x21]
    add     w21, w21, #1
    cbnz    w0, 90f
    adrp    x0, ssh_scp_stage
    add     x0, x0, :lo12:ssh_scp_stage
    ldr     w22, [x0]
    cbz     w22, 51f
    cmp     w22, #1
    b.eq    52f
    // ack final: terminar
    adrp    x0, ssh_scp_state
    add     x0, x0, :lo12:ssh_scp_state
    str     wzr, [x0]
    mov     w0, #0
    str     w21, [sp, #40]
    bl      ssh_chan_exit_status
    bl      ssh_chan_close_send
    ldr     w21, [sp, #40]
    b       1b
51: // enviar cabecalho C
    bl      ssh_text_reset
    adrp    x0, ssh_str_scp_c
    add     x0, x0, :lo12:ssh_str_scp_c
    bl      ssh_text_add
    bl      ssh_session_apply
    adrp    x0, ssh_scp_target
    add     x0, x0, :lo12:ssh_scp_target
    adrp    x1, ssh_dirent
    add     x1, x1, :lo12:ssh_dirent
    str     w21, [sp, #40]
    bl      fs_stat_path
    ldr     w21, [sp, #40]
    bl      ssh_session_leave
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    ldr     x0, [x0, #256]
    str     w21, [sp, #40]
    bl      ssh_text_add_u64
    ldr     w21, [sp, #40]
    adrp    x0, ssh_str_space
    add     x0, x0, :lo12:ssh_str_space
    bl      ssh_text_add
    adrp    x0, ssh_dirent
    add     x0, x0, :lo12:ssh_dirent
    bl      ssh_text_add
    adrp    x0, ssh_str_nl
    add     x0, x0, :lo12:ssh_str_nl
    bl      ssh_text_add
    str     w21, [sp, #40]
    bl      ssh_text_flush
    ldr     w21, [sp, #40]
    adrp    x0, ssh_scp_stage
    add     x0, x0, :lo12:ssh_scp_stage
    mov     w1, #1
    str     w1, [x0]
    b       1b
52: adrp    x0, ssh_job_offset
    add     x0, x0, :lo12:ssh_job_offset
    str     wzr, [x0]
    adrp    x0, ssh_job_kind
    add     x0, x0, :lo12:ssh_job_kind
    mov     w1, #2
    str     w1, [x0]
    adrp    x0, ssh_scp_stage
    add     x0, x0, :lo12:ssh_scp_stage
    mov     w1, #2
    str     w1, [x0]
    b       1b
90: bl      ssh_scp_fail_exit
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- autenticacao e canal ----------
ssh_send_disconnect:                // w0=codigo x1=descricao
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    mov     w0, #1
    bl      ssh_build_packet
    mov     w0, w19
    bl      ssh_put_u32
    mov     x0, x20
    bl      ssh_put_cstr
    adrp    x0, ssh_str_empty
    add     x0, x0, :lo12:ssh_str_empty
    bl      ssh_put_cstr
    bl      ssh_send_built
    adrp    x0, ssh_close_after_flush
    add     x0, x0, :lo12:ssh_close_after_flush
    mov     w1, #1
    str     w1, [x0]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

ssh_auth_failure:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #51
    bl      ssh_build_packet
    adrp    x0, ssh_str_password
    add     x0, x0, :lo12:ssh_str_password
    bl      ssh_put_cstr
    mov     w0, #0
    bl      ssh_put_u8
    bl      ssh_send_built
    adrp    x0, ssh_auth_attempts
    add     x0, x0, :lo12:ssh_auth_attempts
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    cmp     w1, #SSH_AUTH_MAX
    b.lt    9f
    mov     w0, #14
    adrp    x1, ssh_str_too_many
    add     x1, x1, :lo12:ssh_str_too_many
    bl      ssh_send_disconnect
9:  ldp     x19, x30, [sp], #16
    ret

ssh_handle_service:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    mov     w1, #64
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    90f
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_str_userauth_svc
    add     x1, x1, :lo12:ssh_str_userauth_svc
    bl      ssh_streq
    cbnz    w0, 1f
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_str_connection_svc
    add     x1, x1, :lo12:ssh_str_connection_svc
    bl      ssh_streq
    cbz    w0, 90f
    adrp    x0, ssh_authed
    add     x0, x0, :lo12:ssh_authed
    ldr     w0, [x0]
    cbz    w0, 90f
1:  mov     w0, #6
    bl      ssh_build_packet
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    bl      ssh_put_cstr
    bl      ssh_send_built
    mov     w0, #0
    b       99f
90: mov     w0, #7
    adrp    x1, ssh_str_bad_service
    add     x1, x1, :lo12:ssh_str_bad_service
    bl      ssh_send_disconnect
    mov     w0, #0
99: ldp     x19, x30, [sp], #16
    ret

ssh_handle_auth:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, ssh_auth_user
    add     x0, x0, :lo12:ssh_auth_user
    mov     w1, #64
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    90f
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    mov     w1, #64
    bl      ssh_get_copy             // servico
    cmp     w0, #0
    b.lt    90f
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    mov     w1, #64
    bl      ssh_get_copy             // metodo
    cmp     w0, #0
    b.lt    90f
    bl      ssh_parse_ok
    cbz     w0, 90f
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    adrp    x1, ssh_str_password
    add     x1, x1, :lo12:ssh_str_password
    bl      ssh_streq
    cbz    w0, 80f                  // none/publickey/etc: recusar
    bl      ssh_get_u8               // quer trocar senha?
    cbnz    w0, 80f
    adrp    x0, ssh_auth_pass
    add     x0, x0, :lo12:ssh_auth_pass
    mov     w1, #160
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    80f
    cmp     w0, #128
    b.hi    80f
    bl      ssh_parse_ok
    cbz     w0, 90f
    adrp    x0, ssh_auth_pass
    add     x0, x0, :lo12:ssh_auth_pass
    bl      ssh_strlen
    mov     w2, w0
    adrp    x0, ssh_auth_user
    add     x0, x0, :lo12:ssh_auth_user
    adrp    x1, ssh_auth_pass
    add     x1, x1, :lo12:ssh_auth_pass
    bl      ssh_auth_check
    mov     w19, w0                 // 0=sucesso
    // limpar copia da senha
    adrp    x1, ssh_auth_pass
    add     x1, x1, :lo12:ssh_auth_pass
    mov     w2, #0
1:  cmp     w2, #160
    b.ge    2f
    strb    wzr, [x1, x2]
    add     w2, w2, #1
    b       1b
2:  cbnz    w19, 80f
    adrp    x0, ssh_authed
    add     x0, x0, :lo12:ssh_authed
    mov     w1, #1
    str     w1, [x0]
    bl      ssh_home_init
    mov     w0, #52
    bl      ssh_build_packet
    bl      ssh_send_built
    mov     w0, #0
    b       99f
80: bl      ssh_auth_failure
    mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

ssh_handle_chan_open:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    mov     w1, #64
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    90f
    bl      ssh_get_u32
    mov     w19, w0                 // canal remoto
    bl      ssh_get_u32
    mov     w20, w0                 // janela
    bl      ssh_get_u32
    mov     w21, w0                 // max packet
    bl      ssh_parse_ok
    cbz     w0, 90f
    adrp    x0, ssh_authed
    add     x0, x0, :lo12:ssh_authed
    ldr     w0, [x0]
    cbz     w0, 80f
    adrp    x0, ssh_chan_open
    add     x0, x0, :lo12:ssh_chan_open
    ldr     w0, [x0]
    cbnz    w0, 80f
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_str_session
    add     x1, x1, :lo12:ssh_str_session
    bl      ssh_streq
    cbz    w0, 80f
    adrp    x0, ssh_chan_remote
    add     x0, x0, :lo12:ssh_chan_remote
    str     w19, [x0]
    adrp    x0, ssh_chan_window
    add     x0, x0, :lo12:ssh_chan_window
    str     w20, [x0]
    adrp    x0, ssh_chan_maxpkt
    add     x0, x0, :lo12:ssh_chan_maxpkt
    str     w21, [x0]
    adrp    x0, ssh_chan_open
    add     x0, x0, :lo12:ssh_chan_open
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, ssh_chan_mode
    add     x0, x0, :lo12:ssh_chan_mode
    str     wzr, [x0]
    adrp    x0, ssh_chan_close_sent
    add     x0, x0, :lo12:ssh_chan_close_sent
    str     wzr, [x0]
    adrp    x0, ssh_chan_eof_sent
    add     x0, x0, :lo12:ssh_chan_eof_sent
    str     wzr, [x0]
    adrp    x0, ssh_chan_eof
    add     x0, x0, :lo12:ssh_chan_eof
    str     wzr, [x0]
    adrp    x0, ssh_out_head
    add     x0, x0, :lo12:ssh_out_head
    str     wzr, [x0]
    adrp    x0, ssh_out_len
    add     x0, x0, :lo12:ssh_out_len
    str     wzr, [x0]
    adrp    x0, ssh_win_pending
    add     x0, x0, :lo12:ssh_win_pending
    str     wzr, [x0]
    adrp    x0, ssh_exit_pending
    add     x0, x0, :lo12:ssh_exit_pending
    str     wzr, [x0]
    adrp    x0, ssh_exit_sent
    add     x0, x0, :lo12:ssh_exit_sent
    str     wzr, [x0]
    adrp    x0, ssh_close_pending
    add     x0, x0, :lo12:ssh_close_pending
    str     wzr, [x0]
    adrp    x0, ssh_line_len
    add     x0, x0, :lo12:ssh_line_len
    str     wzr, [x0]
    mov     w0, #91
    bl      ssh_build_packet
    mov     w0, w19
    bl      ssh_put_u32
    mov     w0, #0                  // canal local
    bl      ssh_put_u32
    mov     w0, #SSH_CHAN_WINDOW
    bl      ssh_put_u32
    mov     w0, #SSH_CHAN_MAXPKT
    bl      ssh_put_u32
    bl      ssh_send_built
    mov     w0, #0
    b       99f
80: mov     w0, #92
    bl      ssh_build_packet
    mov     w0, w19
    bl      ssh_put_u32
    mov     w0, #2
    bl      ssh_put_u32
    adrp    x0, ssh_str_chan_refused
    add     x0, x0, :lo12:ssh_str_chan_refused
    bl      ssh_put_cstr
    adrp    x0, ssh_str_empty
    add     x0, x0, :lo12:ssh_str_empty
    bl      ssh_put_cstr
    bl      ssh_send_built
    mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ssh_try_scp_exec: ssh_cmd_buf comeca por "scp " -> w0=1 tratado
ssh_try_scp_exec:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x19, ssh_cmd_buf
    add     x19, x19, :lo12:ssh_cmd_buf
    ldrb    w0, [x19]
    cmp     w0, #'s'
    b.ne    90f
    ldrb    w0, [x19, #1]
    cmp     w0, #'c'
    b.ne    90f
    ldrb    w0, [x19, #2]
    cmp     w0, #'p'
    b.ne    90f
    ldrb    w0, [x19, #3]
    cmp     w0, #' '
    b.ne    90f
    bl      ssh_tokenize
    mov     w20, #1
    mov     w21, #-1                // modo
1:  mov     w0, w20
    bl      ssh_arg
    cbz     x0, 90f
    mov     x22, x0
    ldrb    w0, [x22]
    cmp     w0, #'-'
    b.ne    3f
    mov     w9, #1
2:  ldrb    w0, [x22, x9]
    cbz     w0, 21f
    cmp     w0, #'t'
    b.ne    22f
    mov     w21, #0
22: cmp     w0, #'f'
    b.ne    23f
    mov     w21, #1
23: add     w9, w9, #1
    b       2b
21: add     w20, w20, #1
    b       1b
3:  cmp     w21, #0
    b.lt    90f
    mov     w0, w21
    mov     x1, x22
    bl      ssh_scp_start
    cbnz    w0, 91f
    mov     w0, #1
    b       99f
91: bl      ssh_scp_fail_exit
    mov     w0, #1
    b       99f
90: mov     w0, #0
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

ssh_handle_chan_request:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      ssh_get_u32              // destinatario
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    mov     w1, #64
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    90f
    bl      ssh_get_u8
    mov     w19, w0                 // quer resposta
    bl      ssh_parse_ok
    cbz     w0, 90f
    adrp    x0, ssh_chan_open
    add     x0, x0, :lo12:ssh_chan_open
    ldr     w0, [x0]
    cbz     w0, 80f
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_str_pty_req
    add     x1, x1, :lo12:ssh_str_pty_req
    bl      ssh_streq
    cbnz    w0, 10f
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_str_env
    add     x1, x1, :lo12:ssh_str_env
    bl      ssh_streq
    cbnz    w0, 11f
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_str_shell_req
    add     x1, x1, :lo12:ssh_str_shell_req
    bl      ssh_streq
    cbnz    w0, 12f
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_str_exec_req
    add     x1, x1, :lo12:ssh_str_exec_req
    bl      ssh_streq
    cbnz    w0, 13f
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_str_subsystem
    add     x1, x1, :lo12:ssh_str_subsystem
    bl      ssh_streq
    cbnz    w0, 14f
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_str_window_change
    add     x1, x1, :lo12:ssh_str_window_change
    bl      ssh_streq
    cbnz    w0, 15f
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    adrp    x1, ssh_str_signal
    add     x1, x1, :lo12:ssh_str_signal
    bl      ssh_streq
    cbnz    w0, 16f
    b       80f
10: adrp    x0, ssh_pty
    add     x0, x0, :lo12:ssh_pty
    mov     w1, #1
    str     w1, [x0]
    b       81f
11: b       81f                      // env aceite (TERM etc.)
12: adrp    x0, ssh_chan_mode
    add     x0, x0, :lo12:ssh_chan_mode
    ldr     w0, [x0]
    cbnz    w0, 80f
    mov     w1, #1
    adrp    x0, ssh_chan_mode
    add     x0, x0, :lo12:ssh_chan_mode
    str     w1, [x0]
    cbz     w19, 121f
    mov     w0, #1
    bl      ssh_chan_reply
121:adrp    x0, ssh_str_welcome
    add     x0, x0, :lo12:ssh_str_welcome
    bl      ssh_chan_text
    bl      ssh_prompt
    b       99f
13: adrp    x0, ssh_chan_mode
    add     x0, x0, :lo12:ssh_chan_mode
    ldr     w0, [x0]
    cbnz    w0, 80f
    adrp    x0, ssh_cmd_buf
    add     x0, x0, :lo12:ssh_cmd_buf
    mov     w1, #1024
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    80f
    cbz     w19, 131f
    mov     w0, #1
    bl      ssh_chan_reply
131:bl      ssh_try_scp_exec
    cbnz    w0, 99f
    adrp    x0, ssh_chan_mode
    add     x0, x0, :lo12:ssh_chan_mode
    mov     w1, #2
    str     w1, [x0]
    bl      ssh_run_command
    cmp     w0, #256
    b.eq    99f
    cmp     w0, #257
    b.ne    132f
    mov     w0, #0
132:bl      ssh_exec_finish
    b       99f
14: adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    mov     w1, #64
    bl      ssh_get_copy
    cmp     w0, #0
    b.lt    80f
    adrp    x0, ssh_path_b
    add     x0, x0, :lo12:ssh_path_b
    adrp    x1, ssh_str_sftp
    add     x1, x1, :lo12:ssh_str_sftp
    bl      ssh_streq
    cbz    w0, 80f
    adrp    x0, ssh_chan_mode
    add     x0, x0, :lo12:ssh_chan_mode
    ldr     w0, [x0]
    cbnz    w0, 80f
    mov     w1, #3
    adrp    x0, ssh_chan_mode
    add     x0, x0, :lo12:ssh_chan_mode
    str     w1, [x0]
    adrp    x0, ssh_sftp_rx_len
    add     x0, x0, :lo12:ssh_sftp_rx_len
    str     wzr, [x0]
    b       81f
15: b       81f
16: mov     w0, #0
    b       99f
80: cbz     w19, 99f
    mov     w0, #0
    bl      ssh_chan_reply
    b       99f
81: cbz     w19, 99f
    mov     w0, #1
    bl      ssh_chan_reply
99: mov     w0, #0
    b       98f
90: mov     w0, #-1
98: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ssh_shell_data: x0=dados w1=len
ssh_shell_data:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     w21, #0
1:  cmp     w21, w20
    b.ge    99f
    ldrb    w22, [x19, x21]
    add     w21, w21, #1
    cmp     w22, #13
    b.eq    2f
    cmp     w22, #10
    b.eq    2f
    cmp     w22, #3                 // Ctrl-C
    b.eq    3f
    cmp     w22, #4                 // Ctrl-D
    b.eq    4f
    cmp     w22, #127
    b.eq    5f
    cmp     w22, #8
    b.eq    5f
    cmp     w22, #9
    b.eq    6f
    cmp     w22, #32
    b.lt    1b
    adrp    x0, ssh_line_len
    add     x0, x0, :lo12:ssh_line_len
    ldr     w0, [x0]
    cmp     w0, #1000
    b.ge    1b
    adrp    x1, ssh_line_buf
    add     x1, x1, :lo12:ssh_line_buf
    strb    w22, [x1, x0]
    add     w0, w0, #1
    adrp    x1, ssh_line_len
    add     x1, x1, :lo12:ssh_line_len
    str     w0, [x1]
    adrp    x0, ssh_pty
    add     x0, x0, :lo12:ssh_pty
    ldr     w0, [x0]
    cbz     w0, 1b
    str     w21, [sp, #40]
    str     w22, [sp, #44]
    add     x0, sp, #44
    mov     w1, #1
    bl      ssh_chan_send
    ldr     w21, [sp, #40]
    b       1b
6:  mov     w22, #' '
    b       1b
5:  adrp    x0, ssh_line_len
    add     x0, x0, :lo12:ssh_line_len
    ldr     w0, [x0]
    cbz     w0, 1b
    sub     w0, w0, #1
    adrp    x1, ssh_line_len
    add     x1, x1, :lo12:ssh_line_len
    str     w0, [x1]
    adrp    x0, ssh_pty
    add     x0, x0, :lo12:ssh_pty
    ldr     w0, [x0]
    cbz     w0, 1b
    str     w21, [sp, #40]
    adrp    x0, ssh_str_backspace
    add     x0, x0, :lo12:ssh_str_backspace
    bl      ssh_chan_text
    ldr     w21, [sp, #40]
    b       1b
3:  adrp    x0, ssh_line_len
    add     x0, x0, :lo12:ssh_line_len
    str     wzr, [x0]
    str     w21, [sp, #40]
    adrp    x0, ssh_str_crlf
    add     x0, x0, :lo12:ssh_str_crlf
    bl      ssh_chan_text
    bl      ssh_prompt
    ldr     w21, [sp, #40]
    b       1b
4:  adrp    x0, ssh_line_len
    add     x0, x0, :lo12:ssh_line_len
    ldr     w0, [x0]
    cbnz    w0, 1b
    str     w21, [sp, #40]
    mov     w0, #0
    bl      ssh_chan_exit_status
    bl      ssh_chan_close_send
    ldr     w21, [sp, #40]
    b       99f
2:  // executar linha (ignorar LF logo apos CR via linha vazia)
    adrp    x0, ssh_line_len
    add     x0, x0, :lo12:ssh_line_len
    ldr     w0, [x0]
    adrp    x1, ssh_line_buf
    add     x1, x1, :lo12:ssh_line_buf
    strb    wzr, [x1, x0]
    adrp    x0, ssh_cmd_buf
    add     x0, x0, :lo12:ssh_cmd_buf
    adrp    x1, ssh_line_buf
    add     x1, x1, :lo12:ssh_line_buf
    mov     x2, #1024
    bl      ssh_memcpy
    adrp    x0, ssh_line_len
    add     x0, x0, :lo12:ssh_line_len
    str     wzr, [x0]
    str     w21, [sp, #40]
    adrp    x0, ssh_pty
    add     x0, x0, :lo12:ssh_pty
    ldr     w0, [x0]
    cbz     w0, 21f
    adrp    x0, ssh_str_crlf
    add     x0, x0, :lo12:ssh_str_crlf
    bl      ssh_chan_text
21: bl      ssh_run_command
    ldr     w21, [sp, #40]
    cmp     w0, #256
    b.eq    99f
    cmp     w0, #257
    b.ne    22f
    str     w21, [sp, #40]
    mov     w0, #0
    bl      ssh_chan_exit_status
    bl      ssh_chan_close_send
    ldr     w21, [sp, #40]
    b       99f
22: str     w0, [sp, #44]
    str     w21, [sp, #40]
    ldr     w0, [sp, #44]
    bl      ssh_exec_finish
    ldr     w21, [sp, #40]
    b       1b
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

ssh_handle_chan_data:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      ssh_get_u32
    bl      ssh_get_string
    mov     x19, x0
    mov     w20, w1
    bl      ssh_parse_ok
    cbz     w0, 90f
    // repor janela (diferido se TX cheio, nunca perdido)
    adrp    x0, ssh_win_pending
    add     x0, x0, :lo12:ssh_win_pending
    ldr     w1, [x0]
    add     w1, w1, w20
    str     w1, [x0]
    bl      ssh_win_flush
    adrp    x0, ssh_chan_mode
    add     x0, x0, :lo12:ssh_chan_mode
    ldr     w0, [x0]
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #3
    b.eq    2f
    cmp     w0, #4
    b.eq    3f
    mov     w0, #0
    b       99f
1:  mov     x0, x19
    mov     w1, w20
    bl      ssh_shell_data
    mov     w0, #0
    b       99f
2:  mov     x0, x19
    mov     w1, w20
    bl      ssh_sftp_data
    b       99f
3:  mov     x0, x19
    mov     w1, w20
    bl      ssh_scp_data
    mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- transporte / poll ----------
ssh_reset_client:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, ssh_scp_buf
    add     x0, x0, :lo12:ssh_scp_buf
    ldr     x0, [x0]
    cbz     x0, 1f
    bl      kfree
    adrp    x0, ssh_scp_buf
    add     x0, x0, :lo12:ssh_scp_buf
    str     xzr, [x0]
1:  bl      ssh_sftp_cache_free_all
    adrp    x0, ssh_client_handle
    add     x0, x0, :lo12:ssh_client_handle
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, ssh_state
    add     x0, x0, :lo12:ssh_state
    str     wzr, [x0]
    adrp    x0, ssh_kex_state
    add     x0, x0, :lo12:ssh_kex_state
    str     wzr, [x0]
    adrp    x0, ssh_authed
    add     x0, x0, :lo12:ssh_authed
    str     wzr, [x0]
    adrp    x0, ssh_auth_attempts
    add     x0, x0, :lo12:ssh_auth_attempts
    str     wzr, [x0]
    adrp    x0, ssh_auth_uid
    add     x0, x0, :lo12:ssh_auth_uid
    str     wzr, [x0]
    adrp    x0, ssh_auth_role
    add     x0, x0, :lo12:ssh_auth_role
    str     wzr, [x0]
    adrp    x0, ssh_chan_open
    add     x0, x0, :lo12:ssh_chan_open
    str     wzr, [x0]
    adrp    x0, ssh_chan_mode
    add     x0, x0, :lo12:ssh_chan_mode
    str     wzr, [x0]
    adrp    x0, ssh_chan_remote
    add     x0, x0, :lo12:ssh_chan_remote
    str     wzr, [x0]
    adrp    x0, ssh_chan_window
    add     x0, x0, :lo12:ssh_chan_window
    str     wzr, [x0]
    adrp    x0, ssh_chan_maxpkt
    add     x0, x0, :lo12:ssh_chan_maxpkt
    str     wzr, [x0]
    adrp    x0, ssh_chan_close_sent
    add     x0, x0, :lo12:ssh_chan_close_sent
    str     wzr, [x0]
    adrp    x0, ssh_chan_eof
    add     x0, x0, :lo12:ssh_chan_eof
    str     wzr, [x0]
    adrp    x0, ssh_out_head
    add     x0, x0, :lo12:ssh_out_head
    str     wzr, [x0]
    adrp    x0, ssh_out_len
    add     x0, x0, :lo12:ssh_out_len
    str     wzr, [x0]
    adrp    x0, ssh_win_pending
    add     x0, x0, :lo12:ssh_win_pending
    str     wzr, [x0]
    adrp    x0, ssh_exit_pending
    add     x0, x0, :lo12:ssh_exit_pending
    str     wzr, [x0]
    adrp    x0, ssh_exit_sent
    add     x0, x0, :lo12:ssh_exit_sent
    str     wzr, [x0]
    adrp    x0, ssh_close_pending
    add     x0, x0, :lo12:ssh_close_pending
    str     wzr, [x0]
    adrp    x0, ssh_chan_eof_sent
    add     x0, x0, :lo12:ssh_chan_eof_sent
    str     wzr, [x0]
    adrp    x0, ssh_enc_on
    add     x0, x0, :lo12:ssh_enc_on
    str     wzr, [x0]
    adrp    x0, ssh_dec_on
    add     x0, x0, :lo12:ssh_dec_on
    str     wzr, [x0]
    adrp    x0, ssh_seq_in
    add     x0, x0, :lo12:ssh_seq_in
    str     wzr, [x0]
    adrp    x0, ssh_seq_out
    add     x0, x0, :lo12:ssh_seq_out
    str     wzr, [x0]
    adrp    x0, ssh_strict
    add     x0, x0, :lo12:ssh_strict
    str     wzr, [x0]
    adrp    x0, ssh_discard_guess
    add     x0, x0, :lo12:ssh_discard_guess
    str     wzr, [x0]
    adrp    x0, ssh_session_valid
    add     x0, x0, :lo12:ssh_session_valid
    str     wzr, [x0]
    adrp    x0, ssh_rx_len
    add     x0, x0, :lo12:ssh_rx_len
    str     wzr, [x0]
    adrp    x0, ssh_tx_head
    add     x0, x0, :lo12:ssh_tx_head
    str     wzr, [x0]
    adrp    x0, ssh_tx_len
    add     x0, x0, :lo12:ssh_tx_len
    str     wzr, [x0]
    adrp    x0, ssh_banner_len
    add     x0, x0, :lo12:ssh_banner_len
    str     wzr, [x0]
    adrp    x0, ssh_line_len
    add     x0, x0, :lo12:ssh_line_len
    str     wzr, [x0]
    adrp    x0, ssh_argc
    add     x0, x0, :lo12:ssh_argc
    str     wzr, [x0]
    adrp    x0, ssh_text_len
    add     x0, x0, :lo12:ssh_text_len
    str     wzr, [x0]
    adrp    x0, ssh_job_kind
    add     x0, x0, :lo12:ssh_job_kind
    str     wzr, [x0]
    adrp    x0, ssh_job_offset
    add     x0, x0, :lo12:ssh_job_offset
    str     wzr, [x0]
    adrp    x0, ssh_job_exit
    add     x0, x0, :lo12:ssh_job_exit
    str     wzr, [x0]
    adrp    x0, ssh_scp_state
    add     x0, x0, :lo12:ssh_scp_state
    str     wzr, [x0]
    adrp    x0, ssh_scp_stage
    add     x0, x0, :lo12:ssh_scp_stage
    str     wzr, [x0]
    adrp    x0, ssh_scp_line_len
    add     x0, x0, :lo12:ssh_scp_line_len
    str     wzr, [x0]
    adrp    x0, ssh_sftp_rx_len
    add     x0, x0, :lo12:ssh_sftp_rx_len
    str     wzr, [x0]
    adrp    x0, ssh_close_after_flush
    add     x0, x0, :lo12:ssh_close_after_flush
    str     wzr, [x0]
    adrp    x0, ssh_pty
    add     x0, x0, :lo12:ssh_pty
    str     wzr, [x0]
    adrp    x0, ssh_scp_size
    add     x0, x0, :lo12:ssh_scp_size
    str     xzr, [x0]
    adrp    x0, ssh_scp_remaining
    add     x0, x0, :lo12:ssh_scp_remaining
    str     xzr, [x0]
    adrp    x0, ssh_first_kex
    add     x0, x0, :lo12:ssh_first_kex
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, ssh_auth_name
    add     x0, x0, :lo12:ssh_auth_name
    mov     w1, #0
    mov     x2, #32
    bl      ssh_memset
    adrp    x0, ssh_auth_user
    add     x0, x0, :lo12:ssh_auth_user
    mov     w1, #0
    mov     x2, #64
    bl      ssh_memset
    adrp    x0, ssh_auth_pass
    add     x0, x0, :lo12:ssh_auth_pass
    mov     w1, #0
    mov     x2, #160
    bl      ssh_memset
    adrp    x0, ssh_sftp_used
    add     x0, x0, :lo12:ssh_sftp_used
    mov     w1, #0
    mov     x2, #16
    bl      ssh_memset
    adrp    x0, ssh_sftp_type
    add     x0, x0, :lo12:ssh_sftp_type
    mov     w1, #0
    mov     x2, #64
    bl      ssh_memset
    adrp    x0, ssh_sftp_flags
    add     x0, x0, :lo12:ssh_sftp_flags
    mov     w1, #0
    mov     x2, #64
    bl      ssh_memset
    adrp    x0, ssh_sftp_index
    add     x0, x0, :lo12:ssh_sftp_index
    mov     w1, #0
    mov     x2, #64
    bl      ssh_memset
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

ssh_close_client:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, ssh_client_handle
    add     x0, x0, :lo12:ssh_client_handle
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    1f
    bl      tcp_conn_close
1:  bl      ssh_reset_client
    ldp     x19, x30, [sp], #16
    ret

// ssh_dispatch: x0=payload w1=len -> w0=0/-1
ssh_dispatch:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    cbz     w20, 90f
    ldrb    w21, [x19]
    cmp     w21, #1
    b.eq    91f
    cmp     w21, #2
    b.eq    80f
    cmp     w21, #3
    b.eq    80f
    cmp     w21, #4
    b.eq    80f
    adrp    x0, ssh_kex_state
    add     x0, x0, :lo12:ssh_kex_state
    ldr     w22, [x0]
    cmp     w22, #3
    b.eq    1f
    // durante troca de chaves: so mensagens da troca
    cmp     w22, #0
    b.ne    11f
    cmp     w21, #20
    b.ne    90f
    mov     x0, x19
    mov     w1, w20
    bl      ssh_handle_kexinit
    cbnz    w0, 90f
    adrp    x0, ssh_kex_state
    add     x0, x0, :lo12:ssh_kex_state
    mov     w1, #1
    str     w1, [x0]
    b       80f
11: cmp     w22, #1
    b.ne    12f
    adrp    x0, ssh_discard_guess
    add     x0, x0, :lo12:ssh_discard_guess
    ldr     w0, [x0]
    cbz     w0, 111f
    str     wzr, [x0]
    // descartar palpite: repor como a aguardar KEXDH
    adrp    x0, ssh_discard_guess
    add     x0, x0, :lo12:ssh_discard_guess
    str     wzr, [x0]
    b       80f
111:cmp     w21, #30
    b.ne    90f
    mov     x0, x19
    mov     w1, w20
    bl      ssh_handle_kexdh
    cbnz    w0, 90f
    adrp    x0, ssh_kex_state
    add     x0, x0, :lo12:ssh_kex_state
    mov     w1, #2
    str     w1, [x0]
    b       80f
12: cmp     w21, #21
    b.ne    90f
    bl      ssh_handle_newkeys
    adrp    x0, ssh_kex_state
    add     x0, x0, :lo12:ssh_kex_state
    mov     w1, #3
    str     w1, [x0]
    b       80f
1:  cmp     w21, #20
    b.ne    2f
    // rekey pedido pelo cliente
    mov     x0, x19
    mov     w1, w20
    bl      ssh_handle_kexinit
    cbnz    w0, 90f
    bl      ssh_send_kexinit
    cbnz    w0, 90f
    adrp    x0, ssh_kex_state
    add     x0, x0, :lo12:ssh_kex_state
    mov     w1, #1
    str     w1, [x0]
    b       80f
2:  mov     x0, x19
    mov     w1, w20
    bl      ssh_parse_init
    bl      ssh_get_u8
    cmp     w21, #5
    b.ne    21f
    bl      ssh_handle_service
    b       79f
21: cmp     w21, #50
    b.ne    22f
    bl      ssh_handle_auth
    b       79f
22: cmp     w21, #90
    b.ne    23f
    bl      ssh_handle_chan_open
    b       79f
23: cmp     w21, #94
    b.ne    24f
    bl      ssh_handle_chan_data
    b       79f
24: cmp     w21, #98
    b.ne    25f
    bl      ssh_handle_chan_request
    b       79f
25: cmp     w21, #93
    b.ne    26f
    bl      ssh_get_u32
    bl      ssh_get_u32
    adrp    x1, ssh_chan_window
    add     x1, x1, :lo12:ssh_chan_window
    ldr     w2, [x1]
    add     w2, w2, w0
    str     w2, [x1]
    mov     w0, #0
    b       79f
26: cmp     w21, #96
    b.ne    27f
    // EOF: sem mais dados do cliente. Fechar ja so se nao ha
    // respostas pendentes; SFTP com pacotes por processar e
    // exec com job a correr fecham quando terminarem (o
    // cliente espera o nosso EOF para sair).
    adrp    x0, ssh_chan_eof
    add     x0, x0, :lo12:ssh_chan_eof
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, ssh_chan_mode
    add     x0, x0, :lo12:ssh_chan_mode
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    261f
    adrp    x0, ssh_sftp_rx_len
    add     x0, x0, :lo12:ssh_sftp_rx_len
    ldr     w0, [x0]
    cbnz    w0, 262f
    mov     w0, #0
    bl      ssh_chan_exit_status
    b       263f
261:cmp     w0, #2
    b.ne    263f
    adrp    x0, ssh_job_kind
    add     x0, x0, :lo12:ssh_job_kind
    ldr     w0, [x0]
    cbnz    w0, 262f
263:// exit-status antes de EOF/close (scp/sftp esperam; guarda
    // ssh_exit_sent evita duplicar exec/shell ja terminados)
    mov     w0, #0
    bl      ssh_chan_exit_status
    bl      ssh_chan_close_send
262:mov     w0, #0
    b       79f
27: cmp     w21, #97
    b.ne    28f
    bl      ssh_chan_close_send
    // so fechar o canal quando EOF/close foram mesmo enfileirados;
    // se ficou close_pending, o poll repete com o canal aberto.
    adrp    x0, ssh_chan_close_sent
    add     x0, x0, :lo12:ssh_chan_close_sent
    ldr     w0, [x0]
    cbz     w0, 271f
    adrp    x0, ssh_chan_open
    add     x0, x0, :lo12:ssh_chan_open
    str     wzr, [x0]
    adrp    x0, ssh_close_after_flush
    add     x0, x0, :lo12:ssh_close_after_flush
    mov     w1, #1
    str     w1, [x0]
271:
    mov     w0, #0
    b       79f
28: cmp     w21, #80
    b.ne    29f
    // pedido global: ler nome/quer-resposta, recusar
    adrp    x0, ssh_path_a
    add     x0, x0, :lo12:ssh_path_a
    mov     w1, #64
    bl      ssh_get_copy
    bl      ssh_get_u8
    cbz     w0, 281f
    mov     w0, #82
    bl      ssh_build_packet
    bl      ssh_send_built
281:mov     w0, #0
    b       79f
29: cmp     w21, #95
    b.ne    30f
    mov     w0, #0
    b       79f
30: // nao implementado
    mov     w0, #4
    bl      ssh_build_packet
    adrp    x0, ssh_seq_in
    add     x0, x0, :lo12:ssh_seq_in
    ldr     w0, [x0]
    sub     w0, w0, #1
    bl      ssh_put_u32
    bl      ssh_send_built
    mov     w0, #0
79: cbnz    w0, 90f
80: mov     w0, #0
    b       99f
91: adrp    x0, ssh_close_after_flush
    add     x0, x0, :lo12:ssh_close_after_flush
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #0
    b       99f
90: mov     w0, #11
    bl      ssh_set_error
    mov     w0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ssh_process_rx: consome ssh_rx_buf -> w0=0/-1
ssh_process_rx:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
1:  adrp    x0, ssh_state
    add     x0, x0, :lo12:ssh_state
    ldr     w0, [x0]
    cbnz    w0, 2f
    // banner: procurar LF
    adrp    x19, ssh_rx_buf
    add     x19, x19, :lo12:ssh_rx_buf
    adrp    x0, ssh_rx_len
    add     x0, x0, :lo12:ssh_rx_len
    ldr     w20, [x0]
    mov     w21, #0
11: cmp     w21, w20
    b.ge    80f
    ldrb    w0, [x19, x21]
    cmp     w0, #10
    b.eq    12f
    add     w21, w21, #1
    b       11b
12: // linha [0,w21) sem LF; tirar CR
    mov     w22, w21
    cbz     w22, 13f
    sub     w9, w22, #1
    ldrb    w0, [x19, x9]
    cmp     w0, #13
    b.ne    13f
    sub     w22, w22, #1
13: cmp     w22, #4
    b.lt    14f
    ldrb    w0, [x19]
    cmp     w0, #'S'
    b.ne    14f
    ldrb    w0, [x19, #1]
    cmp     w0, #'S'
    b.ne    14f
    ldrb    w0, [x19, #2]
    cmp     w0, #'H'
    b.ne    14f
    ldrb    w0, [x19, #3]
    cmp     w0, #'-'
    b.ne    14f
    cmp     w22, #255
    b.hi    90f
    adrp    x0, ssh_v_c
    add     x0, x0, :lo12:ssh_v_c
    mov     x1, x19
    mov     w2, w22
    bl      ssh_memcpy
    adrp    x0, ssh_v_c
    add     x0, x0, :lo12:ssh_v_c
    strb    wzr, [x0, x22]
    adrp    x0, ssh_state
    add     x0, x0, :lo12:ssh_state
    mov     w1, #1
    str     w1, [x0]
14: // consumir linha
    add     w21, w21, #1
    adrp    x0, ssh_rx_len
    add     x0, x0, :lo12:ssh_rx_len
    ldr     w20, [x0]
    sub     w20, w20, w21
    str     w20, [x0]
    cbz     w20, 1b
    adrp    x0, ssh_rx_buf
    add     x0, x0, :lo12:ssh_rx_buf
    add     x1, x0, w21, uxtw
    mov     w2, w20
    bl      ssh_memcpy
    b       1b
2:  adrp    x0, ssh_dec_on
    add     x0, x0, :lo12:ssh_dec_on
    ldr     w0, [x0]
    cbz     w0, 201f
    bl      ssh_tx_free
    cmp     w0, #16384
    b.lt    80f
201:adrp    x0, ssh_rx_len
    add     x0, x0, :lo12:ssh_rx_len
    ldr     w20, [x0]
    cmp     w20, #4
    b.lt    80f
    adrp    x19, ssh_rx_buf
    add     x19, x19, :lo12:ssh_rx_buf
    ldrb    w21, [x19]
    lsl     w21, w21, #8
    ldrb    w0, [x19, #1]
    orr     w21, w21, w0
    lsl     w21, w21, #8
    ldrb    w0, [x19, #2]
    orr     w21, w21, w0
    lsl     w21, w21, #8
    ldrb    w0, [x19, #3]
    orr     w21, w21, w0            // packet_length
    cmp     w21, #5
    b.lt    90f
    cmp     w21, #SSH_PKT_MAX
    b.hi    90f
    add     w22, w21, #4            // total claro
    adrp    x0, ssh_dec_on
    add     x0, x0, :lo12:ssh_dec_on
    ldr     w0, [x0]
    cbz     w0, 21f
    add     w22, w22, #16
21: cmp     w20, w22
    b.lt    80f
    adrp    x0, ssh_dec_on
    add     x0, x0, :lo12:ssh_dec_on
    ldr     w0, [x0]
    cbz     w0, 22f
    // decifrar para ssh_plain_buf
    adrp    x0, ssh_recv_key
    add     x0, x0, :lo12:ssh_recv_key
    adrp    x1, ssh_recv_iv
    add     x1, x1, :lo12:ssh_recv_iv
    mov     x2, x19
    mov     w3, #4
    add     x4, x19, #4
    sub     w5, w21, #0
    adrp    x6, ssh_plain_buf
    add     x6, x6, :lo12:ssh_plain_buf
    add     x6, x6, #4
    add     x7, x19, w22, uxtw
    sub     x7, x7, #16
    adrp    x9, ssh_recv_keylen
    add     x9, x9, :lo12:ssh_recv_keylen
    ldr     w9, [x9]
    str     w21, [sp, #40]
    str     w22, [sp, #44]
    cmp     w9, #16
    b.eq    211f
    bl      aes256_gcm_open
    b       212f
211:bl      aes128_gcm_open
212:ldr     w21, [sp, #40]
    ldr     w22, [sp, #44]
    cbnz    w0, 90f
    adrp    x0, ssh_plain_buf
    add     x0, x0, :lo12:ssh_plain_buf
    mov     x1, x19
    mov     x2, #4
    bl      ssh_memcpy
    adrp    x0, ssh_recv_iv
    add     x0, x0, :lo12:ssh_recv_iv
    bl      ssh_iv_inc
    adrp    x19, ssh_plain_buf
    add     x19, x19, :lo12:ssh_plain_buf
22: ldrb    w0, [x19, #4]           // padding_length
    cmp     w0, #4
    b.lt    90f
    add     w9, w0, #1
    cmp     w9, w21
    b.ge    90f
    sub     w9, w21, w9             // payload len
    str     w22, [sp, #40]
    add     x0, x19, #5
    mov     w1, w9
    bl      ssh_dispatch
    ldr     w22, [sp, #40]
    cbnz    w0, 90f
    adrp    x0, ssh_seq_in
    add     x0, x0, :lo12:ssh_seq_in
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    adrp    x0, ssh_rx_len
    add     x0, x0, :lo12:ssh_rx_len
    ldr     w20, [x0]
    sub     w20, w20, w22
    str     w20, [x0]
    cbz     w20, 1b
    adrp    x0, ssh_rx_buf
    add     x0, x0, :lo12:ssh_rx_buf
    add     x1, x0, w22, uxtw
    mov     w2, w20
    bl      ssh_memcpy
    b       1b
80: mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ssh_client_dead: -> w0=1 se o cliente ja caiu e a fila TX
// nunca vai esvaziar (EOF do par + fecho pedido, ou TCP livre/
// FIN_WAIT com EOF). Sem isto um cliente morto bloqueava o
// servidor de um cliente de cada vez para sempre.
ssh_client_dead:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, ssh_client_handle
    add     x0, x0, :lo12:ssh_client_handle
    ldr     w19, [x0]
    cmp     w19, #0
    b.lt    80f
    mov     w0, w19
    bl      tcp_conn_state
    mov     w20, w0
    cbz     w20, 81f
    mov     w0, w19
    bl      tcp_conn_eof
    cbz     w0, 80f
    cmp     w20, #3
    b.eq    82f
    adrp    x0, ssh_close_after_flush
    add     x0, x0, :lo12:ssh_close_after_flush
    ldr     w0, [x0]
    cbz     w0, 80f
82: // par em EOF mas ainda pode receber: so libertar depois de
    // drenar fila de canal e TX, senao truncava pacotes (MAC).
    adrp    x0, ssh_out_len
    add     x0, x0, :lo12:ssh_out_len
    ldr     w0, [x0]
    adrp    x1, ssh_out_head
    add     x1, x1, :lo12:ssh_out_head
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    80f
    adrp    x0, ssh_tx_len
    add     x0, x0, :lo12:ssh_tx_len
    ldr     w0, [x0]
    adrp    x1, ssh_tx_head
    add     x1, x1, :lo12:ssh_tx_head
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    80f
    b       81f
80: mov     w0, #0
    b       99f
81: mov     w0, #1
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

ssh_poll:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    // reconciliar escuta
    adrp    x0, cfg_ssh_on
    add     x0, x0, :lo12:cfg_ssh_on
    ldr     w19, [x0]
    adrp    x0, cfg_ssh_port
    add     x0, x0, :lo12:cfg_ssh_port
    ldr     w20, [x0]
    adrp    x0, ssh_listening
    add     x0, x0, :lo12:ssh_listening
    ldr     w21, [x0]
    adrp    x0, ssh_listen_port
    add     x0, x0, :lo12:ssh_listen_port
    ldr     w22, [x0]
    cbz     w19, 10f
    cbz     w21, 11f
    cmp     w22, w20
    b.eq    12f
    bl      ssh_close_client
    bl      tcp_unlisten
    adrp    x0, ssh_listening
    add     x0, x0, :lo12:ssh_listening
    str     wzr, [x0]
11: bl      ssh_hostkey_load
    cbnz    w0, 99f
    mov     w0, w20
    bl      tcp_listen
    cbnz    w0, 99f
    adrp    x0, ssh_listening
    add     x0, x0, :lo12:ssh_listening
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, ssh_listen_port
    add     x0, x0, :lo12:ssh_listen_port
    str     w20, [x0]
    b       12f
10: cbz     w21, 99f
    bl      ssh_close_client
    bl      tcp_unlisten
    adrp    x0, ssh_listening
    add     x0, x0, :lo12:ssh_listening
    str     wzr, [x0]
    b       99f
12: // drenar respostas pendentes antes de libertar/aceitar outro
    bl      ssh_out_flush
    bl      ssh_flush_tx
    bl      ssh_client_dead
    cbz     w0, 121f
    bl      ssh_close_client
121:// aceitar
    bl      tcp_accept
    cmp     w0, #0
    b.lt    20f
    mov     w19, w0
    adrp    x0, ssh_client_handle
    add     x0, x0, :lo12:ssh_client_handle
    ldr     w0, [x0]
    cmp     w0, #0
    b.ge    13f
    bl      ssh_reset_client
    adrp    x0, ssh_client_handle
    add     x0, x0, :lo12:ssh_client_handle
    str     w19, [x0]
    bl      net_now_ms
    adrp    x1, ssh_accept_ms
    add     x1, x1, :lo12:ssh_accept_ms
    str     x0, [x1]
    adrp    x1, ssh_activity_ms
    add     x1, x1, :lo12:ssh_activity_ms
    str     x0, [x1]
    adrp    x0, ssh_str_banner_crlf
    add     x0, x0, :lo12:ssh_str_banner_crlf
    bl      ssh_strlen
    mov     w1, w0
    adrp    x0, ssh_str_banner_crlf
    add     x0, x0, :lo12:ssh_str_banner_crlf
    bl      ssh_queue_raw
    bl      ssh_send_kexinit
    b       20f
13: mov     w0, w19                 // um cliente de cada vez
    bl      tcp_conn_close
20: adrp    x0, ssh_client_handle
    add     x0, x0, :lo12:ssh_client_handle
    ldr     w19, [x0]
    cmp     w19, #0
    b.lt    99f
    // prazos
    bl      net_now_ms
    mov     x20, x0
    adrp    x0, ssh_authed
    add     x0, x0, :lo12:ssh_authed
    ldr     w0, [x0]
    cbnz    w0, 21f
    adrp    x0, ssh_accept_ms
    add     x0, x0, :lo12:ssh_accept_ms
    ldr     x0, [x0]
    sub     x0, x20, x0
    movz    x1, #54464
    movk    x1, #1, lsl #16
    cmp     x0, x1
    b.hi    90f
21: adrp    x0, ssh_activity_ms
    add     x0, x0, :lo12:ssh_activity_ms
    ldr     x0, [x0]
    sub     x0, x20, x0
    movz    x1, #30528
    movk    x1, #27, lsl #16
    cmp     x0, x1
    b.hi    90f
    // retomar pacotes ja em buffer (backpressure/RX cheio):
    // sem isto, RX cheio nunca era processado outra vez.
    bl      ssh_process_rx
    cbnz    w0, 90f
    // receber
    mov     w21, #0
22: cmp     w21, #8
    b.ge    30f
    adrp    x0, ssh_rx_len
    add     x0, x0, :lo12:ssh_rx_len
    ldr     w22, [x0]
    mov     w0, #SSH_RX_SIZE
    sub     w0, w0, w22
    cbz     w0, 30f
    cmp     w0, #4096
    b.le    23f
    mov     w0, #4096
23: mov     w2, w0
    mov     w0, w19
    adrp    x1, ssh_rx_buf
    add     x1, x1, :lo12:ssh_rx_buf
    add     x1, x1, w22, uxtw
    str     w21, [sp, #40]
    bl      tcp_conn_recv
    ldr     w21, [sp, #40]
    cmp     w0, #0
    b.lt    90f
    cbz     w0, 30f
    adrp    x1, ssh_rx_len
    add     x1, x1, :lo12:ssh_rx_len
    ldr     w22, [x1]
    add     w22, w22, w0
    str     w22, [x1]
    bl      net_now_ms
    adrp    x1, ssh_activity_ms
    add     x1, x1, :lo12:ssh_activity_ms
    str     x0, [x1]
    str     w21, [sp, #40]
    bl      ssh_process_rx
    ldr     w21, [sp, #40]
    cbnz    w0, 90f
    add     w21, w21, #1
    b       22b
30: adrp    x0, ssh_chan_mode
    add     x0, x0, :lo12:ssh_chan_mode
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    3010f
    adrp    x0, ssh_sftp_rx
    add     x0, x0, :lo12:ssh_sftp_rx
    mov     w1, #0
    bl      ssh_sftp_data
    cbnz    w0, 90f
    adrp    x0, ssh_chan_eof
    add     x0, x0, :lo12:ssh_chan_eof
    ldr     w0, [x0]
    cbz     w0, 3010f
    adrp    x0, ssh_sftp_rx_len
    add     x0, x0, :lo12:ssh_sftp_rx_len
    ldr     w0, [x0]
    cbnz    w0, 3010f
    mov     w0, #0
    bl      ssh_chan_exit_status
    bl      ssh_chan_close_send
3010:
    bl      ssh_job_poll
    bl      ssh_out_flush
    adrp    x0, ssh_out_len
    add     x0, x0, :lo12:ssh_out_len
    ldr     w0, [x0]
    adrp    x1, ssh_out_head
    add     x1, x1, :lo12:ssh_out_head
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    3020f
    adrp    x0, ssh_exit_pending
    add     x0, x0, :lo12:ssh_exit_pending
    ldr     w0, [x0]
    cbz     w0, 3011f
    str     wzr, [x0]
    adrp    x0, ssh_exit_code
    add     x0, x0, :lo12:ssh_exit_code
    ldr     w0, [x0]
    bl      ssh_chan_exit_status
3011:
    adrp    x0, ssh_close_pending
    add     x0, x0, :lo12:ssh_close_pending
    ldr     w0, [x0]
    cbz     w0, 3020f
    str     wzr, [x0]
    bl      ssh_chan_close_send
3020:
    bl      ssh_win_flush
    bl      ssh_flush_tx
    bl      ssh_client_dead
    cbnz    w0, 90f
    mov     w0, w19
    bl      tcp_conn_eof
    cbz     w0, 301f
    adrp    x0, ssh_tx_len
    add     x0, x0, :lo12:ssh_tx_len
    ldr     w0, [x0]
    cbnz    w0, 301f
    adrp    x0, ssh_out_len
    add     x0, x0, :lo12:ssh_out_len
    ldr     w0, [x0]
    adrp    x1, ssh_out_head
    add     x1, x1, :lo12:ssh_out_head
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    301f
    adrp    x0, ssh_exit_pending
    add     x0, x0, :lo12:ssh_exit_pending
    ldr     w0, [x0]
    cbnz    w0, 301f
    adrp    x0, ssh_close_pending
    add     x0, x0, :lo12:ssh_close_pending
    ldr     w0, [x0]
    cbnz    w0, 301f
    adrp    x0, ssh_job_kind
    add     x0, x0, :lo12:ssh_job_kind
    ldr     w0, [x0]
    cbnz    w0, 301f
    b       90f
301:// ligacao caiu?
    mov     w0, w19
    bl      tcp_conn_state
    cmp     w0, #3
    b.eq    31f
    cmp     w0, #0
    b.ne    32f
31: adrp    x0, ssh_tx_len
    add     x0, x0, :lo12:ssh_tx_len
    ldr     w0, [x0]
    cbz     w0, 90f
32: adrp    x0, ssh_close_after_flush
    add     x0, x0, :lo12:ssh_close_after_flush
    ldr     w0, [x0]
    cbz     w0, 99f
    adrp    x0, ssh_out_len
    add     x0, x0, :lo12:ssh_out_len
    ldr     w0, [x0]
    adrp    x1, ssh_out_head
    add     x1, x1, :lo12:ssh_out_head
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    99f
    adrp    x0, ssh_exit_pending
    add     x0, x0, :lo12:ssh_exit_pending
    ldr     w0, [x0]
    cbnz    w0, 99f
    adrp    x0, ssh_close_pending
    add     x0, x0, :lo12:ssh_close_pending
    ldr     w0, [x0]
    cbnz    w0, 99f
    adrp    x0, ssh_tx_len
    add     x0, x0, :lo12:ssh_tx_len
    ldr     w0, [x0]
    cbnz    w0, 99f
90: bl      ssh_close_client
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- dados ----------
.section .rodata,"a",@progbits
.align 3
ssh_str_banner:       .asciz "SSH-2.0-PiOS-ASM_0.13"
ssh_str_banner_crlf:  .asciz "SSH-2.0-PiOS-ASM_0.13\r\n"
ssh_str_kex_list:     .asciz "curve25519-sha256,curve25519-sha256@libssh.org,kex-strict-s-v00@openssh.com"
ssh_str_curve:        .asciz "curve25519-sha256"
ssh_str_curve_libssh: .asciz "curve25519-sha256@libssh.org"
ssh_str_strict_c:     .asciz "kex-strict-c-v00@openssh.com"
ssh_str_ed25519:      .asciz "ssh-ed25519"
ssh_str_cipher_list:  .asciz "aes256-gcm@openssh.com,aes128-gcm@openssh.com"
ssh_str_aes256gcm:    .asciz "aes256-gcm@openssh.com"
ssh_str_aes128gcm:    .asciz "aes128-gcm@openssh.com"
ssh_str_mac_list:     .asciz "hmac-sha2-256"
ssh_str_none:         .asciz "none"
ssh_str_empty:        .asciz ""
ssh_str_password:     .asciz "password"
ssh_str_userauth_svc: .asciz "ssh-userauth"
ssh_str_connection_svc:.asciz "ssh-connection"
ssh_str_session:      .asciz "session"
ssh_str_pty_req:      .asciz "pty-req"
ssh_str_env:          .asciz "env"
ssh_str_shell_req:    .asciz "shell"
ssh_str_exec_req:     .asciz "exec"
ssh_str_subsystem:    .asciz "subsystem"
ssh_str_sftp:         .asciz "sftp"
ssh_str_window_change:.asciz "window-change"
ssh_str_signal:       .asciz "signal"
ssh_str_exit_status:  .asciz "exit-status"
ssh_str_hostkey:      .asciz "/Sistema/SSH/ssh_host_ed25519_key"
ssh_str_sshdir:       .asciz "/Sistema/SSH"
ssh_str_system:       .asciz "/Sistema"
ssh_str_hostmagic:    .asciz "PIOSSSH1"
ssh_str_home_prefix:  .asciz "/Usu\303\241rio/"
ssh_x25519_base:      .byte 9
                      .fill 31,1,0
ssh_zero_byte:        .byte 0
ssh_str_nl:           .asciz "\n"
ssh_str_crlf:         .asciz "\r\n"
ssh_str_space:        .asciz " "
ssh_str_slash:        .asciz "/"
ssh_str_dash:         .asciz "-"
ssh_str_colon:        .asciz ":"
ssh_str_tilde:        .asciz "~"
ssh_str_backspace:    .asciz "\b \b"
ssh_str_clear:        .asciz "\x1b[2J\x1b[H"
ssh_str_prompt_mid:   .asciz "@pios:"
ssh_str_prompt_end:   .asciz "$ "
ssh_str_welcome:      .asciz "PiOS-ASM 0.13 - SSH (digite help)\r\n"
ssh_str_shell_prefix: .asciz "pios-sh: "
ssh_str_cmd_unknown:  .asciz ": comando nao encontrado\n"
ssh_str_hostname_nl:  .asciz "pios\n"
ssh_str_uid_eq:       .asciz "uid="
ssh_str_lparen:       .asciz " ("
ssh_str_gid_eq:       .asciz ") gid="
ssh_str_role_mid:     .asciz " ("
ssh_str_admin:       .asciz "administrador"
ssh_str_guard:       .asciz "guard"
ssh_str_rparen_nl:    .asciz ")\n"
ssh_str_uname:        .asciz "PiOS-ASM 0.13 aarch64\n"
ssh_str_uptime_pre:   .asciz "up "
ssh_str_uptime_post:  .asciz " s\n"
ssh_str_date_none:    .asciz "relogio ainda nao acertado pela rede"
ssh_str_env_user:     .asciz "USER="
ssh_str_env_home:     .asciz "\nHOME="
ssh_str_env_rest:     .asciz "\nSHELL=/bin/pios-sh\nTERM=xterm\n"
ssh_str_badpath:      .asciz "caminho invalido"
ssh_str_notfound:     .asciz "nao encontrado"
ssh_str_notdir:       .asciz "nao e uma pasta"
ssh_str_isdir:        .asciz "e uma pasta"
ssh_str_fs_fail:      .asciz "operacao recusada"
ssh_str_d_space:      .asciz "d "
ssh_str_dash_space:   .asciz "- "
ssh_str_df_head:      .asciz "PiOSFS total usado livre (bytes)\n"
ssh_str_df_tail:      .asciz " /\n"
ssh_str_stat_mid:     .asciz " tamanho="
ssh_str_stat_type:    .asciz " tipo="
ssh_str_file:         .asciz "arquivo"
ssh_str_dir:          .asciz "pasta"
ssh_str_help:
    .ascii "Comandos: help whoami hostname pwd cd ls [-l] cat echo mkdir\n"
    .ascii "rm rmdir cp mv touch write df stat id env date uptime uname\n"
    .ascii "clear true false exit. Caminhos relativos a pasta atual;\n"
    .ascii "~ e a sua pasta. SFTP e SCP tambem funcionam.\n"
    .byte 0
ssh_cmd_help:     .asciz "help"
ssh_cmd_exit:     .asciz "exit"
ssh_cmd_logout:   .asciz "logout"
ssh_cmd_whoami:   .asciz "whoami"
ssh_cmd_hostname: .asciz "hostname"
ssh_cmd_pwd:      .asciz "pwd"
ssh_cmd_echo:     .asciz "echo"
ssh_cmd_clear:    .asciz "clear"
ssh_cmd_true:     .asciz "true"
ssh_cmd_false:    .asciz "false"
ssh_cmd_id:       .asciz "id"
ssh_cmd_uname:    .asciz "uname"
ssh_cmd_uptime:   .asciz "uptime"
ssh_cmd_date:     .asciz "date"
ssh_cmd_env:      .asciz "env"
ssh_cmd_cd:       .asciz "cd"
ssh_cmd_ls:       .asciz "ls"
ssh_cmd_cat:      .asciz "cat"
ssh_cmd_mkdir:    .asciz "mkdir"
ssh_cmd_rmdir:    .asciz "rmdir"
ssh_cmd_rm:       .asciz "rm"
ssh_cmd_cp:       .asciz "cp"
ssh_cmd_mv:       .asciz "mv"
ssh_cmd_touch:    .asciz "touch"
ssh_cmd_write:    .asciz "write"
ssh_cmd_df:       .asciz "df"
ssh_cmd_stat:     .asciz "stat"
ssh_str_ok:           .asciz "OK"
ssh_str_failure:      .asciz "Failure"
ssh_str_no_such:      .asciz "No such file"
ssh_str_perm_denied:  .asciz "Permission denied"
ssh_str_eof:          .asciz "End of file"
ssh_str_unsupported:  .asciz "Operation unsupported"
ssh_str_bad_msg:      .asciz "Bad message"
ssh_str_ext_posix:    .asciz "posix-rename@openssh.com"
ssh_str_ext_statvfs:  .asciz "statvfs@openssh.com"
ssh_str_one:          .asciz "1"
ssh_str_two:          .asciz "2"
ssh_str_scp_c:        .asciz "C0644 "
ssh_str_scp_fail:     .asciz "scp: operacao recusada\n"
ssh_str_too_many:     .asciz "muitas tentativas"
ssh_str_bad_service:  .asciz "servico nao suportado"
ssh_str_chan_refused: .asciz "canal recusado"
ssh_str_ls_dir:       .asciz "drwxr-xr-x 1 guard guard 0 Jan  1  1970 "
ssh_str_ls_file:      .asciz "-rw-r--r-- 1 guard guard "
ssh_str_ls_date:      .asciz " Jan  1  1970 "

.section .data,"aw",@progbits
.align 3
cfg_ssh_on:       .word 0
cfg_ssh_port:     .word 22
ssh_client_handle:.word -1
ssh_first_kex:    .word 1
ssh_listening:    .word 0
ssh_listen_port:  .word 0
ssh_last_error:   .word 0
ssh_dummy_salt:   .byte 0x50,0x69,0x4F,0x53,0x53,0x53,0x48,0x21
                  .byte 0xA5,0x5A,0xC3,0x3C,0x96,0x69,0xF0,0x0F

.section .bss,"aw",@nobits
.align 4
ssh_state:        .skip 4
ssh_kex_state:    .skip 4
ssh_authed:       .skip 4
ssh_auth_attempts:.skip 4
ssh_auth_uid:     .skip 4
ssh_auth_role:    .skip 4
ssh_auth_name:    .skip 32
ssh_auth_user:    .skip 64
ssh_auth_pass:    .skip 160
ssh_saved_uid:    .skip 4
ssh_saved_role:   .skip 4
ssh_saved_name:   .skip 32
ssh_chan_open:    .skip 4
ssh_chan_mode:    .skip 4
ssh_chan_remote:  .skip 4
ssh_chan_window:  .skip 4
ssh_chan_maxpkt:  .skip 4
ssh_chan_close_sent:.skip 4
ssh_chan_eof_sent:.skip 4
ssh_chan_eof:     .skip 4
ssh_out_head:     .skip 4
ssh_out_len:      .skip 4
ssh_win_pending:  .skip 4
ssh_exit_pending: .skip 4
ssh_exit_sent:    .skip 4
ssh_exit_code:    .skip 4
ssh_close_pending:.skip 4
ssh_pty:          .skip 4
ssh_enc_on:       .skip 4
ssh_dec_on:       .skip 4
ssh_seq_in:       .skip 4
ssh_seq_out:      .skip 4
ssh_strict:       .skip 4
ssh_discard_guess:.skip 4
ssh_session_valid:.skip 4
ssh_close_after_flush:.skip 4
ssh_last_exit:    .skip 4
ssh_accept_ms:    .skip 8
ssh_activity_ms:  .skip 8
ssh_rx_len:       .skip 4
ssh_tx_head:      .skip 4
ssh_tx_len:       .skip 4
ssh_banner_len:   .skip 4
ssh_line_len:     .skip 4
ssh_argc:         .skip 4
ssh_text_len:     .skip 4
ssh_job_kind:     .skip 4
ssh_job_offset:   .skip 4
ssh_job_exit:     .skip 4
ssh_scp_state:    .skip 4
ssh_scp_stage:    .skip 4
ssh_scp_line_len: .skip 4
ssh_scp_size:     .skip 8
ssh_scp_remaining:.skip 8
ssh_scp_buf:      .skip 8
ssh_sftp_rx_len:  .skip 4
ssh_host_ready:   .skip 4
ssh_host_test:    .skip 4
ssh_i_c_len:      .skip 4
ssh_i_s_len:      .skip 4
ssh_send_keylen:  .skip 4
ssh_recv_keylen:  .skip 4
ssh_pend_send_keylen:.skip 4
ssh_pend_recv_keylen:.skip 4
.align 3
ssh_p_start:      .skip 8
ssh_p_ptr:        .skip 8
ssh_p_end:        .skip 8
ssh_p_err:        .skip 4
ssh_b_start:      .skip 8
ssh_b_ptr:        .skip 8
ssh_b_end:        .skip 8
ssh_b_err:        .skip 4
ssh_nl_ptr:       .skip 48
ssh_nl_len:       .skip 24
ssh_argv:         .skip 128
ssh_sftp_used:    .skip 16
ssh_sftp_type:    .skip 64
ssh_sftp_flags:   .skip 64
ssh_sftp_index:   .skip 64
ssh_sftp_cache_ptr:.skip 128
ssh_sftp_cache_size:.skip 128
ssh_sftp_cache_dirty:.skip 64
ssh_cookie:       .skip 16
ssh_v_c:          .skip 256
ssh_i_c:          .skip 4096
ssh_i_s:          .skip 512
ssh_host_seed:    .skip 32
ssh_host_pub:     .skip 32
ssh_host_file:    .skip 64
ssh_host_blob_buf:.skip 128
ssh_sig_blob:     .skip 128
ssh_sig:          .skip 64
ssh_eph_priv:     .skip 32
ssh_q_c:          .skip 32
ssh_q_s:          .skip 32
ssh_shared:       .skip 32
ssh_exchange_h:   .skip 32
ssh_session_id:   .skip 32
ssh_send_key:     .skip 32
ssh_recv_key:     .skip 32
ssh_pend_send_key:.skip 32
ssh_pend_recv_key:.skip 32
ssh_send_iv:      .skip 12
ssh_recv_iv:      .skip 12
ssh_pend_send_iv: .skip 12
ssh_pend_recv_iv: .skip 12
ssh_hash_ctx:     .skip 128
ssh_tmp_hash:     .skip 32
ssh_tmp_be32:     .skip 4
ssh_derive_buf:   .skip 160
ssh_derive_block: .skip 32
ssh_home:         .skip 1024
ssh_cwd:          .skip 1024
ssh_path_raw:     .skip 1024
ssh_path_a:       .skip 1024
ssh_path_b:       .skip 1024
ssh_job_path:     .skip 1024
ssh_scp_target:   .skip 1024
ssh_scp_path:     .skip 1024
ssh_scp_line:     .skip 1024
ssh_line_buf:     .skip 1024
ssh_cmd_buf:      .skip 1024
ssh_dirent:       .skip 288
ssh_space_buf:    .skip 64
ssh_text_buf:     .skip 4096
ssh_io_buf:       .skip 32768
ssh_sftp_lenbuf:  .skip 4
ssh_sftp_buf:     .skip 40000
ssh_sftp_rx:      .skip 65536
ssh_sftp_paths:   .skip 16384
ssh_pkt_buf:      .skip 16384
ssh_frame_buf:    .skip 16448
ssh_frame_enc:    .skip 16448
ssh_plain_buf:    .skip 16448
ssh_rx_buf:       .skip 24576
ssh_tx_buf:       .skip 65536
ssh_out_buf:      .skip 131072
