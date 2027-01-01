.section .text,"ax",@progbits
// ============================================================
// mail.S - Email (app 11) e Mensagens (app 12), v0.6
// 100% assembly AArch64, sobre o TCP de net.S (uma ligacao).
//
// INTERFACE (contrato em apps.S):
//   mail_draw_app w0=11/12: desenha o conteudo em coordenadas
//     absolutas dentro de win_content_* (clip ja ativo,
//     offset 0). Nao desenha moldura/titulo.
//   mail_click w0=app w1=x w2=y relativos ao canto da janela.
//   mail_key w0=app w1=carater (ASCII, 8=backspace, 9=Tab,
//     13=Enter, 256..259=setas). Devolve w0=1 (consumiu).
//   mail_tick sem argumentos (~50 ms): avanca sessoes
//     POP3/SMTP/chat sem bloquear; poe mail_dirty=1 quando
//     algo muda (o gestor redesenha apos o tick na mesma).
//   Simbolos esperados de apps.S/gui.S: win_cur_x/y/w/h,
//     win_content_x/y/w/h, win_focused (.word, atualizados
//     antes de cada chamada), fill_rect, fill_rounded_rect,
//     draw_text_t, draw_button; de fs.S: fs_read_file,
//     fs_write_file; de net.S: tcp_*, net_parse_ip/dec,
//     net_now_ms, net_poll, net_ready.
//   win_* sao definidos por apps.S (confirmado); sem eles
//   mail.S compila isolado mas nao liga.
//   AVISO integracao: se o gestor de janelas intercetar
//   m/r/z/x com a app focada, nao da para escrever essas
//   letras nos campos - isentar 11/12 como o Editor.
//
// O QUE FAZ:
//   Email: POP3 (USER/PASS/STAT/RETR, ate 10 mensagens,
//     assunto/remetente/corpo truncado guardados em RAM),
//     SMTP (HELO/MAIL FROM/RCPT TO/DATA), compor e enviar,
//     ler da lista. Configuracao em mail.cfg (PiOSFS):
//       smtp_ip=192.168.1.10   smtp_port=25
//       pop_ip=192.168.1.10    pop_port=110
//       user=eu@exemplo.pt     pass=segredo
//       from=eu@exemplo.pt
//       chat_ip=192.168.1.10   chat_port=7777
//       nick=pios
//     Editavel no ecra Config (Guardar/Carregar). A senha
//     fica em texto simples no cartao - rede local apenas.
//   Mensagens: chat LAN de linhas de texto sobre TCP,
//     porta 7777 (configuravel). Protocolo:
//       cliente -> "NICK <nick>\n" ao ligar, depois cada
//                  linha de texto e uma mensagem
//       servidor -> difunde "<nick>: <texto>\n" a todos
//                  (inclui o remetente) e avisos "* ...\n"
//     Servidor p/ PC: tools/chat_server.py. Servidor de
//     teste SMTP+POP3: tools/mail_test_server.py.
//   Uma ligacao TCP de cada vez: comecar email desliga o
//     chat (com aviso no historico); chat com email ocupado
//     da erro claro. Sem servidor/rede: estado/erro na
//     janela, nunca crash, timeouts de 10 s por passo.
//
// TLS - O QUE FALTA (nao fingido):
//   Nao ha TLS. Servidores reais (Gmail/Outlook/etc.) exigem
//   TLS (465/587/993/995) e recusam texto simples; isto so
//   serve servidores locais/de teste sem TLS. Para TLS
//   faltaria implementar, tudo em assembly:
//     - handshake TLS 1.2/1.3 (ClientHello, extensoes SNI/
//       ALPN, parsing de certificados X.509 DER);
//     - troca de chaves ECDHE (X25519 ou P-256: aritmetica
//       de campo/curva) e/ou RSA (modexp de 2048+ bits);
//     - verificacao de assinatura do certificado (RSA-PSS/
//       ECDSA) e cadeia ate uma raiz de confianca embutida,
//       validade temporal (sem RTC! data base + uptime nao
//       chega) e nome do servidor;
//     - HKDF/HMAC-SHA-256, SHA-256, AES-GCM (ou ChaCha20-
//       Poly1305) para registos, com fonte de aleatoriedade
//       a serio (o BCM2837 tem RNG por hardware, por ligar).
//   Sao milhares de linhas e auditoria propria; nao entrou
//   nesta versao. Ponto de extensao preparado: todo o
//   trafego passa por mail_q_* (envio) e mail_pump (rececao)
//   sobre tcp_send/tcp_recv - uma camada TLS futura entra
//   entre essas funcoes e o TCP sem tocar nas maquinas de
//   estado POP3/SMTP/chat.
//
// WHATSAPP - POR QUE NAO ENTRA:
//   Nao ha cliente oficial nem protocolo aberto para
//   terceiros; as vias nao oficiais (reversao do protocolo,
//   bibliotecas nao autorizadas) violam os Termos de Servico
//   do WhatsApp e arriscam o banimento do numero, alem de
//   exigirem registo por telemovel e cifragem Signal
//   completa. A app chama-se Mensagens e e chat LAN proprio,
//   sem qualquer ligacao ao WhatsApp.
// ============================================================

.equ MAIL_APP_EMAIL, 11
.equ MAIL_APP_CHAT, 12
.equ MAIL_MODE_LIST, 0
.equ MAIL_MODE_READ, 1
.equ MAIL_MODE_COMPOSE, 2
.equ MAIL_MODE_CONFIG, 3
.equ MAIL_SESS_IDLE, 0
.equ MAIL_SESS_POP, 1
.equ MAIL_SESS_SMTP, 2
.equ MAIL_SESS_CHAT, 3
.equ MAIL_MAX_MSGS, 10
.equ MAIL_MSG_SUBJ, 0               // offsets na entrada
.equ MAIL_MSG_FROM, 80
.equ MAIL_MSG_BODY, 144
.equ MAIL_MSG_STRIDE, 1168          // 144 + 1024 corpo
.equ MAIL_CFG_FIELDS, 10
.equ MAIL_COL_INK, 0x0017323B
.equ MAIL_COL_MUTED, 0x005F747A
.equ MAIL_COL_PAPER, 0x00FFFFFF
.equ MAIL_COL_FIELD, 0x00FFFDF4
.equ MAIL_COL_EDGE, 0x00B4A888
.equ MAIL_COL_SEL, 0x00F3D9A8
.equ MAIL_COL_PANEL, 0x0010262F
.equ MAIL_COL_PANEL_TX, 0x00BFE3C8
.equ MAIL_COL_ERR, 0x00B03A2A
.equ MAIL_COL_OK, 0x001E7A4F

// ---------- utilidades de texto ----------
// mail_strlen: x0=str -> w0=len
mail_strlen:
    mov     w2, #0
1:  ldrb    w1, [x0, x2]
    cbz     w1, 2f
    add     w2, w2, #1
    b       1b
2:  mov     w0, w2
    ret

// mail_strcpy: x0=dst x1=src w2=max (inclui NUL)
mail_strcpy:
    mov     w3, #0
    sub     w2, w2, #1
1:  cmp     w3, w2
    b.ge    2f
    ldrb    w4, [x1, x3]
    cbz     w4, 2f
    strb    w4, [x0, x3]
    add     w3, w3, #1
    b       1b
2:  strb    wzr, [x0, x3]
    ret

// mail_streq: x0,x1 -> w0=1 se iguais
mail_streq:
1:  ldrb    w2, [x0], #1
    ldrb    w3, [x1], #1
    cmp     w2, w3
    b.ne    2f
    cbnz    w2, 1b
    mov     w0, #1
    ret
2:  mov     w0, #0
    ret

// mail_prefix_ci: x0=linha x1=prefixo -> w0=1 se a linha
// comeca pelo prefixo (sem distinguir maiusculas)
mail_prefix_ci:
    mov     w2, #0
1:  ldrb    w3, [x1, x2]
    cbz     w3, 3f
    ldrb    w4, [x0, x2]
    cmp     w3, #'a'
    b.lt    2f
    cmp     w3, #'z'
    b.gt    2f
    sub     w3, w3, #32
2:  cmp     w4, #'a'
    b.lt    4f
    cmp     w4, #'z'
    b.gt    4f
    sub     w4, w4, #32
4:  cmp     w3, w4
    b.ne    5f
    add     w2, w2, #1
    b       1b
3:  mov     w0, #1
    ret
5:  mov     w0, #0
    ret

// mail_set_status: x0=texto
mail_set_status:
    stp     x29, x30, [sp, #-16]!
    mov     x1, x0
    ldr     x0, =mail_status_buf
    mov     w2, #96
    bl      mail_strcpy
    ldr     x0, =mail_dirty
    mov     w1, #1
    str     w1, [x0]
    ldp     x29, x30, [sp], #16
    ret

// mail_set_status_num: x0=prefixo w1=numero (decimal no fim)
mail_set_status_num:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    bl      mail_set_status
    ldr     x0, =mail_status_buf
    bl      mail_strlen
    ldr     x19, =mail_status_buf
    add     x19, x19, w0, uxtw        // fim
    // converter w20 (ate 10 digitos) invertido em pilha
    sub     sp, sp, #16
    mov     x1, sp
    add     x1, x1, #15
    strb    wzr, [x1]
    mov     w2, w20
    cbnz    w2, 1f
    sub     x1, x1, #1
    mov     w3, #'0'
    strb    w3, [x1]
    b       3f
1:  cbz     w2, 3f
    mov     w3, #10
    udiv    w4, w2, w3
    msub    w5, w4, w3, w2
    add     w5, w5, #'0'
    sub     x1, x1, #1
    strb    w5, [x1]
    mov     w2, w4
    b       1b
3:  mov     x0, x19
    mov     w2, #32
    bl      mail_strcpy               // x1 ja e a fonte
    add     sp, sp, #16
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- fila de envio (ponto de extensao TLS) ----------
// mail_q_mem: x0=ptr w1=len -> w0=aceites na fila
mail_q_mem:
    ldr     x2, =mail_outq_len
    ldr     w3, [x2]
    mov     w4, #8192
    sub     w4, w4, w3
    cmp     w1, w4
    b.le    1f
    mov     w1, w4
1:  cmp     w1, #0
    b.le    3f
    ldr     x2, =mail_outq
    add     x2, x2, w3, uxtw
    mov     w4, #0
2:  cmp     w4, w1
    b.ge    4f
    ldrb    w5, [x0, x4]
    strb    w5, [x2, x4]
    add     w4, w4, #1
    b       2b
4:  ldr     x2, =mail_outq_len
    ldr     w3, [x2]
    add     w3, w3, w1
    str     w3, [x2]
3:  mov     w0, w1
    ret

// mail_q_str: x0=str
mail_q_str:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    bl      mail_strlen
    mov     w1, w0                    // comprimento (antes do ptr!)
    mov     x0, x19
    bl      mail_q_mem
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_q_char: w0=carater
mail_q_char:
    sub     sp, sp, #16
    strb    w0, [sp]
    mov     x0, sp
    mov     w1, #1
    stp     x29, x30, [sp, #-16]!
    bl      mail_q_mem
    ldp     x29, x30, [sp], #16
    add     sp, sp, #16
    ret

// mail_q_flush: tenta escoar a fila p/ o TCP
mail_q_flush:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =mail_outq_len
    ldr     w19, [x0]
    cbz     w19, 9f
    ldr     x0, =mail_outq
    mov     w1, w19
    bl      tcp_send
    cbz     w0, 9f
    mov     w20, w0                   // enviados
    sub     w19, w19, w20
    ldr     x0, =mail_outq_len
    str     w19, [x0]
    cbz     w19, 9f
    ldr     x0, =mail_outq
    add     x1, x0, w20, uxtw
    mov     w2, w19
    bl      net_memcpy                // sobreposto p/ a frente
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- configuracao mail.cfg ----------
// campos: 0 smtp_ip 1 smtp_port 2 pop_ip 3 pop_port
//         4 user 5 pass 6 from 7 chat_ip 8 chat_port 9 nick
// mail_cfg_field: w0=indice -> x0=ptr (64 bytes)
mail_cfg_field:
    ldr     x1, =mail_cfg_fields
    lsl     w0, w0, #6                // 64 bytes por campo
    add     x0, x1, w0, uxtw
    ret

mail_cfg_defaults:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, #0
1:  cmp     w19, #MAIL_CFG_FIELDS
    b.ge    2f
    mov     w0, w19
    bl      mail_cfg_field
    strb    wzr, [x0]
    add     w19, w19, #1
    b       1b
2:  mov     w0, #1
    bl      mail_cfg_field
    ldr     x1, =mail_str_25
    mov     w2, #64
    bl      mail_strcpy
    mov     w0, #3
    bl      mail_cfg_field
    ldr     x1, =mail_str_110
    mov     w2, #64
    bl      mail_strcpy
    mov     w0, #8
    bl      mail_cfg_field
    ldr     x1, =mail_str_7777
    mov     w2, #64
    bl      mail_strcpy
    mov     w0, #9
    bl      mail_cfg_field
    ldr     x1, =mail_str_pios
    mov     w2, #64
    bl      mail_strcpy
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_cfg_load: omissoes + mail.cfg se existir
mail_cfg_load:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    bl      mail_cfg_defaults
    ldr     x0, =mail_str_cfgname
    ldr     x1, =mail_cfg_file_buf
    mov     w2, #1023
    bl      fs_read_file
    cmp     w0, #0
    b.le    mail_cfg_load_none
    ldr     x20, =mail_cfg_file_buf
    strb    wzr, [x20, w0, uxtw]
    mov     x21, x20                  // cursor (inicio linha)
mail_cfg_line_loop:
    ldrb    w0, [x21]
    cbz     w0, mail_cfg_load_ok
    mov     x22, x21                  // procurar fim da linha
1:  ldrb    w0, [x22]
    cbz     w0, 2f
    cmp     w0, #'\n'
    b.eq    2f
    cmp     w0, #'\r'
    b.eq    2f
    add     x22, x22, #1
    b       1b
2:  ldrb    w23, [x22]                // char no fim (0/\n/\r)
    strb    wzr, [x22]
    // procurar '=' ; valor em x24
    mov     x24, #0
    mov     x0, x21
3:  ldrb    w1, [x0]
    cbz     w1, 4f
    cmp     w1, #'='
    b.eq    5f
    add     x0, x0, #1
    b       3b
5:  strb    wzr, [x0]
    add     x24, x0, #1
4:  cbz     x24, mail_cfg_next_line
    mov     w19, #0                   // campo candidato
6:  cmp     w19, #MAIL_CFG_FIELDS
    b.ge    mail_cfg_next_line
    ldr     x0, =mail_cfg_keys
    ldr     x1, [x0, w19, uxtw #3]
    mov     x0, x21
    bl      mail_streq
    cbz     w0, 7f
    mov     w0, w19
    bl      mail_cfg_field
    mov     x1, x24
    mov     w2, #64
    bl      mail_strcpy
    b       mail_cfg_next_line
7:  add     w19, w19, #1
    b       6b
mail_cfg_next_line:
    cbz     w23, mail_cfg_load_ok
    add     x21, x22, #1
8:  ldrb    w0, [x21]
    cmp     w0, #'\r'
    b.eq    9f
    cmp     w0, #'\n'
    b.ne    mail_cfg_line_loop
9:  add     x21, x21, #1
    b       8b
mail_cfg_load_ok:
    ldr     x0, =mail_str_cfg_loaded
    bl      mail_set_status
    b       mail_cfg_load_ret
mail_cfg_load_none:
    ldr     x0, =mail_str_cfg_none
    bl      mail_set_status
mail_cfg_load_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mail_cfg_save: escreve mail.cfg no PiOSFS -> w0=0 ok
mail_cfg_save:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    ldr     x19, =mail_cfg_file_buf
    mov     w20, #0                   // comprimento
    mov     w21, #0                   // campo
1:  cmp     w21, #MAIL_CFG_FIELDS
    b.ge    4f
    ldr     x0, =mail_cfg_keys
    ldr     x22, [x0, w21, uxtw #3]   // chave
    mov     x0, x22
    bl      mail_strlen
    mov     w2, w0
    add     x0, x19, w20, uxtw
    mov     x1, x22
    bl      net_memcpy
    add     w20, w20, w2
    mov     w0, #'='
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, w21
    bl      mail_cfg_field
    mov     x22, x0                   // valor
    bl      mail_strlen
    mov     w2, w0
    add     x0, x19, w20, uxtw
    mov     x1, x22
    bl      net_memcpy
    add     w20, w20, w2
    mov     w0, #'\n'
    strb    w0, [x19, x20]
    add     w20, w20, #1
    add     w21, w21, #1
    b       1b
4:  ldr     x0, =mail_str_cfgname
    mov     x1, x19
    mov     w2, w20
    bl      fs_write_file
    cbnz    w0, 5f
    ldr     x0, =mail_str_cfg_saved
    bl      mail_set_status
    mov     w0, #0
    b       6f
5:  ldr     x0, =mail_str_cfg_save_err
    bl      mail_set_status
    mov     w0, #1
6:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_ensure_init: carrega config uma vez
mail_ensure_init:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =mail_inited
    ldr     w0, [x0]
    cbnz    w0, 1f
    ldr     x0, =mail_inited
    mov     w1, #1
    str     w1, [x0]
    bl      mail_cfg_load
1:  ldp     x29, x30, [sp], #16
    ret

// ---------- sessoes POP3/SMTP/chat ----------
// mail_sess_deadline_arm: prazo = agora + 10 s
mail_sess_arm:
    stp     x29, x30, [sp, #-16]!
    bl      net_now_ms
    ldr     x1, =10000
    add     x0, x0, x1
    ldr     x1, =mail_sess_deadline
    str     x0, [x1]
    ldp     x29, x30, [sp], #16
    ret

// mail_sess_fail: x0=mensagem; fecha sessao e TCP
mail_sess_fail:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    ldr     x0, =mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_CHAT
    b.ne    1f
    mov     x0, x19
    bl      mail_chat_add_line
1:  mov     x0, x19
    bl      mail_set_status
    ldr     x0, =mail_sess
    str     wzr, [x0]
    ldr     x0, =mail_outq_len
    str     wzr, [x0]
    bl      tcp_abort
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_cfg_ip_port: w0=campo ip w1=campo porta
// -> w0=0 ok (mail_sess_ip/porta prontos) 1 config ma
mail_cfg_ip_port:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    mov     w0, w19
    bl      mail_cfg_field
    ldr     x1, =mail_sess_ip
    bl      net_parse_ip
    cbz     x0, 9f
    ldrb    w0, [x0]
    cbnz    w0, 9f                    // lixo apos o IP
    mov     w0, w20
    bl      mail_cfg_field
    bl      net_parse_dec
    cbz     w2, 9f
    cmp     w0, #0
    b.le    9f
    ldr     w1, =65535
    cmp     w0, w1
    b.gt    9f
    ldr     x1, =mail_sess_port
    str     w0, [x1]
    mov     w0, #0
    b       8f
9:  mov     w0, #1
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_sess_begin: w0=sessao; liga TCP p/ mail_sess_ip:porta
// -> w0=0 a ligar, 1 erro (estado ja posto)
mail_sess_begin:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    ldr     x0, =mail_outq_len
    str     wzr, [x0]
    ldr     x0, =mail_rx_len
    str     wzr, [x0]
    ldr     x0, =mail_sess_ip
    ldr     x1, =mail_sess_port
    ldr     w1, [x1]
    bl      tcp_connect
    cmp     w0, #1
    b.ne    1f
    // ligacao anterior ainda a fechar (FIN_WAIT): abortar e
    // tentar outra vez, senao trocar chat<->email falha
    ldr     x0, =tcp_state
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    3f
    bl      tcp_abort
    ldr     x0, =mail_sess_ip
    ldr     x1, =mail_sess_port
    ldr     w1, [x1]
    bl      tcp_connect
1:  cmp     w0, #2
    b.eq    2f
    cbnz    w0, 3f
    ldr     x0, =mail_sess
    str     w19, [x0]
    ldr     x0, =mail_sess_step
    str     wzr, [x0]                 // passo 0 = a ligar
    bl      mail_sess_arm
    ldr     x0, =mail_str_connecting
    bl      mail_set_status
    mov     w0, #0
    b       9f
2:  ldr     x0, =mail_str_no_net
    bl      mail_set_status
    mov     w0, #1
    b       9f
3:  ldr     x0, =mail_str_busy
    bl      mail_set_status
    mov     w0, #1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_start_pop: botao Receber
mail_start_pop:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_POP
    b.eq    9f
    cmp     w0, #MAIL_SESS_SMTP
    b.eq    8f
    cmp     w0, #MAIL_SESS_CHAT
    b.ne    1f
    bl      mail_chat_disconnect      // uma ligacao de cada vez
1:  mov     w0, #2                    // pop_ip
    mov     w1, #3                    // pop_port
    bl      mail_cfg_ip_port
    cbnz    w0, 7f
    mov     w0, #4                    // user
    bl      mail_cfg_field
    ldrb    w0, [x0]
    cbz    w0, 7f
    mov     w0, #MAIL_SESS_POP
    bl      mail_sess_begin
    b       9f
7:  ldr     x0, =mail_str_cfg_bad_pop
    bl      mail_set_status
    b       9f
8:  ldr     x0, =mail_str_busy
    bl      mail_set_status
    ldr     x30, [sp, #16]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_start_smtp: botao Enviar (composicao valida)
mail_start_smtp:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_SMTP
    b.eq    9f
    cmp     w0, #MAIL_SESS_POP
    b.eq    8f
    cmp     w0, #MAIL_SESS_CHAT
    b.ne    1f
    bl      mail_chat_disconnect
1:  ldr     x0, =mail_cmp_to
    ldrb    w0, [x0]
    cbz    w0, 6f
    mov     w0, #0                    // smtp_ip
    mov     w1, #1                    // smtp_port
    bl      mail_cfg_ip_port
    cbnz    w0, 7f
    mov     w0, #6                    // from
    bl      mail_cfg_field
    ldrb    w0, [x0]
    cbnz    w0, 2f
    mov     w0, #4                    // senao user
    bl      mail_cfg_field
    ldrb    w0, [x0]
    cbz    w0, 7f
2:  mov     w0, #MAIL_SESS_SMTP
    bl      mail_sess_begin
    b       9f
6:  ldr     x0, =mail_str_no_to
    bl      mail_set_status
    b       9f
7:  ldr     x0, =mail_str_cfg_bad_smtp
    bl      mail_set_status
    b       9f
8:  ldr     x0, =mail_str_busy
    bl      mail_set_status
    ldr     x30, [sp, #16]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_chat_disconnect: fecha chat com aviso no historico
mail_chat_disconnect:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_CHAT
    b.ne    1f
    ldr     x0, =mail_sess
    str     wzr, [x0]
    ldr     x0, =mail_outq_len
    str     wzr, [x0]
    bl      tcp_close
    ldr     x0, =mail_str_chat_off
    bl      mail_chat_add_line
    ldr     x0, =mail_str_chat_off
    bl      mail_set_status
1:  ldp     x29, x30, [sp], #16
    ret

// mail_start_chat: botao Ligar
mail_start_chat:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_CHAT
    b.eq    9f
    cbnz    w0, 8f                    // email ocupado
    mov     w0, #7                    // chat_ip
    mov     w1, #8                    // chat_port
    bl      mail_cfg_ip_port
    cbnz    w0, 7f
    mov     w0, #MAIL_SESS_CHAT
    bl      mail_sess_begin
    cbz     w0, 9f
    ldr     x0, =mail_str_chat_fail
    bl      mail_chat_add_line
    b       9f
7:  ldr     x0, =mail_str_cfg_bad_chat
    bl      mail_set_status
    bl      mail_chat_add_line
    b       9f
8:  ldr     x0, =mail_str_busy_email
    bl      mail_set_status
    ldr     x30, [sp, #16]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_chat_add_line: x0=texto (historico 24 linhas x 100)
mail_chat_add_line:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    ldr     x0, =mail_chat_count
    ldr     w20, [x0]
    cmp     w20, #24
    b.lt    1f
    // cheio: deslocar tudo uma linha p/ cima
    ldr     x0, =mail_chat_hist
    add     x1, x0, #100
    mov     w2, #(23 * 100)
    bl      net_memcpy
    mov     w20, #23
1:  ldr     x0, =mail_chat_hist
    mov     w1, #100
    mul     w1, w20, w1
    add     x0, x0, w1, uxtw
    mov     x1, x19
    mov     w2, #100
    bl      mail_strcpy
    add     w20, w20, #1
    ldr     x0, =mail_chat_count
    str     w20, [x0]
    ldr     x0, =mail_dirty
    mov     w1, #1
    str     w1, [x0]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- rececao por linhas ----------
// mail_pump: le do TCP, junta linhas completas e despacha
// para mail_on_line. Devolve w0=bytes lidos neste tick.
mail_pump:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w21, #0                   // total lido
1:  ldr     x0, =mail_rx_tmp
    mov     w1, #256
    bl      tcp_recv
    cbz     w0, 9f
    add     w21, w21, w0
    mov     w19, w0                   // bytes no tmp
    mov     w20, #0                   // i
2:  cmp     w20, w19
    b.ge    1b
    ldr     x0, =mail_rx_tmp
    ldrb    w1, [x0, x20]
    add     w20, w20, #1
    cmp     w1, #'\n'
    b.eq    3f
    cmp     w1, #'\r'
    b.eq    2b
    ldr     x0, =mail_rx_len
    ldr     w2, [x0]
    cmp     w2, #511
    b.ge    2b                        // linha longa: truncar
    ldr     x3, =mail_rx_line
    strb    w1, [x3, x2]
    add     w2, w2, #1
    str     w2, [x0]
    b       2b
3:  // linha completa
    ldr     x0, =mail_rx_len
    ldr     w2, [x0]
    ldr     x3, =mail_rx_line
    strb    wzr, [x3, x2]
    str     wzr, [x0]
    str     w19, [sp, #40]
    str     w20, [sp, #44]
    bl      mail_sess_arm             // progresso: novo prazo
    ldr     x0, =mail_rx_line
    bl      mail_on_line
    ldr     w19, [sp, #40]
    ldr     w20, [sp, #44]
    // sessao pode ter terminado a meio do tmp: parar
    ldr     x0, =mail_sess
    ldr     w0, [x0]
    cbz     w0, 9f
    b       2b
9:  mov     w0, w21
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_on_line: x0=linha completa (sem CRLF)
mail_on_line:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    ldr     x0, =mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_POP
    b.ne    1f
    bl      mail_pop_line
    b       9f
1:  cmp     w0, #MAIL_SESS_SMTP
    b.ne    2f
    bl      mail_smtp_line
    b       9f
2:
    cmp     w0, #MAIL_SESS_CHAT
    b.ne    9f
    mov     x0, x19
    bl      mail_chat_add_line
    ldr     x30, [sp, #16]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- POP3 ----------
// passos: 1 saudacao 2 USER 3 PASS 4 STAT 5 RETR(cabecalho
//   da resposta) 6 a receber mensagem 7 QUIT
// mail_pop_index = proxima mensagem (1..), mail_pop_total
mail_pop_ok:                          // x19=linha -> w0=1 se +OK
    ldrb    w0, [x19]
    cmp     w0, #'+'
    b.ne    1f
    ldrb    w0, [x19, #1]
    cmp     w0, #'O'
    b.ne    1f
    ldrb    w0, [x19, #2]
    cmp     w0, #'K'
    b.ne    1f
    mov     w0, #1
    ret
1:  mov     w0, #0
    ret

mail_pop_line:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    // x19 ja vem de mail_on_line? nao: recarregar
    ldr     x19, =mail_rx_line
    ldr     x0, =mail_sess_step
    ldr     w20, [x0]
    cmp     w20, #6
    b.eq    mail_pop_body_line
    bl      mail_pop_ok
    cbz     w0, mail_pop_err_reply
    cmp     w20, #1
    b.eq    mail_pop_send_user
    cmp     w20, #2
    b.eq    mail_pop_send_pass
    cmp     w20, #3
    b.eq    mail_pop_send_stat
    cmp     w20, #4
    b.eq    mail_pop_stat_reply
    cmp     w20, #5
    b.eq    mail_pop_retr_begin
    cmp     w20, #7
    b.eq    mail_pop_done
    b       mail_pop_ret
mail_pop_send_user:
    ldr     x0, =mail_str_pop_user
    bl      mail_q_str
    mov     w0, #4
    bl      mail_cfg_field
    bl      mail_q_str
    ldr     x0, =mail_str_crlf
    bl      mail_q_str
    mov     w0, #2
    b       mail_pop_set_step
mail_pop_send_pass:
    ldr     x0, =mail_str_pop_pass
    bl      mail_q_str
    mov     w0, #5
    bl      mail_cfg_field
    bl      mail_q_str
    ldr     x0, =mail_str_crlf
    bl      mail_q_str
    mov     w0, #3
    b       mail_pop_set_step
mail_pop_send_stat:
    ldr     x0, =mail_str_pop_stat
    bl      mail_q_str
    mov     w0, #4
    b       mail_pop_set_step
mail_pop_stat_reply:
    // "+OK <n> <bytes>"
    add     x0, x19, #3
1:  ldrb    w1, [x0]
    cmp     w1, #' '
    b.ne    2f
    add     x0, x0, #1
    b       1b
2:  bl      net_parse_dec
    ldr     x1, =mail_pop_total
    str     w0, [x1]
    ldr     x1, =mail_count
    str     wzr, [x1]
    ldr     x1, =mail_pop_index
    mov     w0, #1
    str     w0, [x1]
    b       mail_pop_next_retr
mail_pop_next_retr:
    ldr     x0, =mail_pop_index
    ldr     w0, [x0]
    ldr     x1, =mail_pop_total
    ldr     w1, [x1]
    cmp     w0, w1
    b.gt    mail_pop_send_quit
    cmp     w0, #MAIL_MAX_MSGS
    b.gt    mail_pop_send_quit
    // "RETR <i>\r\n" (i 1..10: um ou dois digitos)
    ldr     x0, =mail_str_pop_retr
    bl      mail_q_str
    ldr     x0, =mail_pop_index
    ldr     w0, [x0]
    cmp     w0, #10
    b.lt    1f
    mov     w1, #'1'
    str     w0, [sp, #40]
    mov     w0, w1
    bl      mail_q_char
    ldr     w0, [sp, #40]
    sub     w0, w0, #10
1:  add     w0, w0, #'0'
    bl      mail_q_char
    ldr     x0, =mail_str_crlf
    bl      mail_q_str
    ldr     x0, =mail_str_receiving
    ldr     x1, =mail_pop_index
    ldr     w1, [x1]
    bl      mail_set_status_num
    mov     w0, #5
    b       mail_pop_set_step
mail_pop_retr_begin:
    // preparar entrada mail_count (0-based) a zero
    ldr     x0, =mail_count
    ldr     w0, [x0]
    ldr     w1, =MAIL_MSG_STRIDE
    mul     w0, w0, w1
    ldr     x21, =mail_store
    add     x21, x21, w0, uxtw
    str     x21, [sp, #40]
    mov     x0, x21
    mov     w1, #0
    ldr     x2, =MAIL_MSG_STRIDE
    bl      net_memset
    ldr     x0, =mail_pop_in_body
    str     wzr, [x0]
    ldr     x0, =mail_pop_body_len
    str     wzr, [x0]
    mov     w0, #6
    b       mail_pop_set_step
mail_pop_body_line:
    // fim: linha "."
    ldrb    w0, [x19]
    cmp     w0, #'.'
    b.ne    mail_pop_body_content
    ldrb    w0, [x19, #1]
    cbz     w0, mail_pop_msg_done
mail_pop_body_content:
    ldr     x0, =mail_count
    ldr     w0, [x0]
    ldr     w1, =MAIL_MSG_STRIDE
    mul     w0, w0, w1
    ldr     x21, =mail_store
    add     x21, x21, w0, uxtw        // entrada atual
    ldr     x0, =mail_pop_in_body
    ldr     w0, [x0]
    cbnz    w0, mail_pop_append_body
    // cabecalhos: linha vazia -> corpo
    ldrb    w0, [x19]
    cbz     w0, 1f
    mov     x0, x19
    ldr     x1, =mail_str_hdr_subject
    bl      mail_prefix_ci
    cbnz    w0, 2f
    mov     x0, x19
    ldr     x1, =mail_str_hdr_from
    bl      mail_prefix_ci
    cbnz    w0, 3f
    b       mail_pop_ret
1:  ldr     x0, =mail_pop_in_body
    mov     w1, #1
    str     w1, [x0]
    b       mail_pop_ret
2:  add     x0, x21, #MAIL_MSG_SUBJ
    add     x1, x19, #8              // apos "Subject:"
    mov     w20, #80
    b       4f
3:  add     x0, x21, #MAIL_MSG_FROM
    add     x1, x19, #5               // apos "From:"
    mov     w20, #64
4:  ldrb    w2, [x1]
    cmp     w2, #' '
    b.ne    5f
    add     x1, x1, #1
    b       4b
5:  mov     w2, w20
    bl      mail_strcpy
    b       mail_pop_ret
mail_pop_append_body:
    // dot-unstuffing: ".." -> "."
    mov     x20, x19
    ldrb    w0, [x20]
    cmp     w0, #'.'
    b.ne    1f
    ldrb    w0, [x20, #1]
    cmp     w0, #'.'
    b.ne    1f
    add     x20, x20, #1
1:  mov     x0, x20
    bl      mail_strlen
    mov     w2, w0                    // len linha
    ldr     x0, =mail_pop_body_len
    ldr     w3, [x0]
    mov     w4, #1023
    sub     w4, w4, w3                // espaco (com \n e NUL)
    cmp     w2, w4
    b.le    2f
    mov     w2, w4
2:  cmp     w2, #0
    b.lt    mail_pop_ret
    add     x0, x21, #MAIL_MSG_BODY
    add     x0, x0, w3, uxtw
    mov     x1, x20
    bl      net_memcpy                // w2=len
    ldr     x0, =mail_pop_body_len
    ldr     w3, [x0]
    add     w3, w3, w2
    cmp     w3, #1023
    b.ge    3f
    add     x1, x21, #MAIL_MSG_BODY
    mov     w2, #'\n'
    strb    w2, [x1, x3]
    add     w3, w3, #1
3:  str     w3, [x0]
    add     x1, x21, #MAIL_MSG_BODY
    strb    wzr, [x1, x3]
    b       mail_pop_ret
mail_pop_msg_done:
    ldr     x0, =mail_count
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    ldr     x0, =mail_pop_index
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    ldr     x0, =mail_dirty
    mov     w1, #1
    str     w1, [x0]
    b       mail_pop_next_retr
mail_pop_send_quit:
    ldr     x0, =mail_str_pop_quit
    bl      mail_q_str
    mov     w0, #7
    b       mail_pop_set_step
mail_pop_done:
    ldr     x0, =mail_sess
    str     wzr, [x0]
    bl      tcp_close
    ldr     x0, =mail_str_received
    ldr     x1, =mail_count
    ldr     w1, [x1]
    bl      mail_set_status_num
    ldr     x0, =mail_sel
    str     wzr, [x0]
    b       mail_pop_ret
mail_pop_err_reply:
    // mostrar a resposta do servidor (ex.: -ERR ...)
    ldr     x0, =mail_str_pop_err
    bl      mail_set_status
    // acrescentar linha a seguir ao prefixo se couber
    ldr     x0, =mail_sess
    str     wzr, [x0]
    bl      tcp_abort
    b       mail_pop_ret
mail_pop_set_step:
    ldr     x1, =mail_sess_step
    str     w0, [x1]
mail_pop_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- SMTP ----------
// passos: 1 saudacao(220) 2 HELO(250) 3 MAIL(250)
//         4 RCPT(250) 5 DATA(354) 6 corpo(250) 7 QUIT
mail_smtp_line:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    ldr     x19, =mail_rx_line
    // codigo de 3 digitos; "250-" = continuacao, esperar
    mov     w20, #0                   // codigo
    mov     w1, #0
1:  cmp     w1, #3
    b.ge    2f
    ldrb    w2, [x19, x1]
    cmp     w2, #'0'
    b.lt    mail_smtp_bad_reply
    cmp     w2, #'9'
    b.gt    mail_smtp_bad_reply
    sub     w2, w2, #'0'
    mov     w3, #10
    mul     w20, w20, w3
    add     w20, w20, w2
    add     w1, w1, #1
    b       1b
2:  ldrb    w1, [x19, #3]
    cmp     w1, #'-'
    b.eq    mail_smtp_ret                  // multiline: vem mais
    ldr     x0, =mail_sess_step
    ldr     w21, [x0]
    cmp     w21, #1
    b.eq    mail_smtp_greeting
    cmp     w21, #2
    b.eq    mail_smtp_helo_ok
    cmp     w21, #3
    b.eq    mail_smtp_mail_ok
    cmp     w21, #4
    b.eq    mail_smtp_rcpt_ok
    cmp     w21, #5
    b.eq    mail_smtp_data_ok
    cmp     w21, #6
    b.eq    mail_smtp_body_ok
    cmp     w21, #7
    b.eq    mail_smtp_done
    b       mail_smtp_ret
mail_smtp_greeting:
    cmp     w20, #220
    b.ne    mail_smtp_err_reply
    ldr     x0, =mail_str_smtp_helo
    bl      mail_q_str
    mov     w0, #2
    b       mail_smtp_set_step
mail_smtp_helo_ok:
    cmp     w20, #250
    b.ne    mail_smtp_err_reply
    ldr     x0, =mail_str_smtp_mailfrom
    bl      mail_q_str
    mov     w0, #6                    // from
    bl      mail_cfg_field
    ldrb    w1, [x0]
    cbnz    w1, 1f
    mov     w0, #4                    // user
    bl      mail_cfg_field
1:  bl      mail_q_str
    ldr     x0, =mail_str_smtp_gt_crlf
    bl      mail_q_str
    mov     w0, #3
    b       mail_smtp_set_step
mail_smtp_mail_ok:
    cmp     w20, #250
    b.ne    mail_smtp_err_reply
    ldr     x0, =mail_str_smtp_rcpt
    bl      mail_q_str
    ldr     x0, =mail_cmp_to
    bl      mail_q_str
    ldr     x0, =mail_str_smtp_gt_crlf
    bl      mail_q_str
    mov     w0, #4
    b       mail_smtp_set_step
mail_smtp_rcpt_ok:
    cmp     w20, #250
    b.eq    1f
    cmp     w20, #251
    b.ne    mail_smtp_err_reply
1:  ldr     x0, =mail_str_smtp_data
    bl      mail_q_str
    mov     w0, #5
    b       mail_smtp_set_step
mail_smtp_data_ok:
    cmp     w20, #354
    b.ne    mail_smtp_err_reply
    // cabecalhos + corpo + "."
    ldr     x0, =mail_str_hdr_from_sp
    bl      mail_q_str
    mov     w0, #6
    bl      mail_cfg_field
    ldrb    w1, [x0]
    cbnz    w1, 1f
    mov     w0, #4
    bl      mail_cfg_field
1:  bl      mail_q_str
    ldr     x0, =mail_str_crlf
    bl      mail_q_str
    ldr     x0, =mail_str_hdr_to_sp
    bl      mail_q_str
    ldr     x0, =mail_cmp_to
    bl      mail_q_str
    ldr     x0, =mail_str_crlf
    bl      mail_q_str
    ldr     x0, =mail_str_hdr_subject_sp
    bl      mail_q_str
    ldr     x0, =mail_cmp_subject
    bl      mail_q_str
    ldr     x0, =mail_str_crlf2
    bl      mail_q_str
    // corpo: \n -> \r\n, dot-stuffing no inicio de linha
    ldr     x19, =mail_cmp_body
    mov     w20, #1                   // inicio de linha
2:  ldrb    w0, [x19], #1
    cbz     w0, 5f
    cmp     w0, #'\n'
    b.eq    4f
    cbz     w20, 3f
    cmp     w0, #'.'
    b.ne    3f
    str     w0, [sp, #40]
    mov     w0, #'.'
    bl      mail_q_char
    ldr     w0, [sp, #40]
3:  bl      mail_q_char
    mov     w20, #0
    b       2b
4:  ldr     x0, =mail_str_crlf
    bl      mail_q_str
    mov     w20, #1
    b       2b
5:  ldr     x0, =mail_str_smtp_end
    bl      mail_q_str                 // "\r\n.\r\n"
    ldr     x0, =mail_str_sending
    bl      mail_set_status
    mov     w0, #6
    b       mail_smtp_set_step
mail_smtp_body_ok:
    cmp     w20, #250
    b.ne    mail_smtp_err_reply
    ldr     x0, =mail_str_smtp_quit
    bl      mail_q_str
    mov     w0, #7
    b       mail_smtp_set_step
mail_smtp_done:
    ldr     x0, =mail_sess
    str     wzr, [x0]
    bl      tcp_close
    ldr     x0, =mail_str_sent
    bl      mail_set_status
    ldr     x0, =mail_mode
    str     wzr, [x0]                 // voltar a lista
    b       mail_smtp_ret
mail_smtp_err_reply:
    ldr     x0, =mail_str_smtp_err
    mov     w1, w20
    bl      mail_set_status_num
    ldr     x0, =mail_sess
    str     wzr, [x0]
    bl      tcp_abort
    b       mail_smtp_ret
mail_smtp_bad_reply:
    ldr     x0, =mail_str_smtp_bad
    bl      mail_sess_fail
    b       mail_smtp_ret
mail_smtp_set_step:
    ldr     x1, =mail_sess_step
    str     w0, [x1]
mail_smtp_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- tick ----------
// mail_tick: chamado ~50 ms pelo gestor; tambem da shell/GUI
// quem quiser. Avanca rede + sessoes sem bloquear.
mail_tick:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      mail_ensure_init
    bl      net_poll                  // RX + tcp_tick
    ldr     x0, =mail_sess
    ldr     w19, [x0]
    cbz     w19, mail_tick_done
    ldr     x0, =tcp_state
    ldr     w20, [x0]
    ldr     x0, =mail_sess_step
    ldr     w0, [x0]
    cbnz    w0, mail_tick_active
    // passo 0: a ligar
    cmp     w20, #2                   // TCP_ESTAB
    b.eq    mail_tick_connected
    cbz     w20, mail_tick_conn_failed
    b       mail_tick_deadline
mail_tick_connected:
    ldr     x0, =mail_sess_step
    mov     w1, #1
    str     w1, [x0]
    bl      mail_sess_arm
    cmp     w19, #MAIL_SESS_CHAT
    b.ne    mail_tick_active
    // chat: apresentar-se
    ldr     x0, =mail_str_chat_nick
    bl      mail_q_str
    mov     w0, #9                    // nick
    bl      mail_cfg_field
    ldrb    w1, [x0]
    cbnz    w1, 1f
    ldr     x0, =mail_str_pios
1:  bl      mail_q_str
    mov     w0, #'\n'
    bl      mail_q_char
    ldr     x0, =mail_str_chat_on
    bl      mail_set_status
    ldr     x0, =mail_str_chat_on
    bl      mail_chat_add_line
    b       mail_tick_active
mail_tick_conn_failed:
    ldr     x0, =tcp_err
    ldr     w1, [x0]
    cmp     w1, #2
    b.eq    1f
    cmp     w1, #3
    b.eq    2f
    ldr     x0, =mail_str_conn_timeout
    b       3f
1:  ldr     x0, =mail_str_conn_refused
    b       3f
2:  ldr     x0, =mail_str_conn_arp
3:  bl      mail_sess_fail
    b       mail_tick_done
mail_tick_active:
    bl      mail_q_flush
    bl      mail_pump
    bl      mail_q_flush               // respostas do pump saem ja
    // par fechou e ja nao ha dados?
    ldr     x0, =mail_sess
    ldr     w19, [x0]
    cbz     w19, mail_tick_done
    ldr     x0, =tcp_eof
    ldr     w0, [x0]
    cbz     w0, mail_tick_deadline
    // FIN do par e pump ja drenou: sessao acabou
    cmp     w19, #MAIL_SESS_CHAT
    b.eq    1f
    ldr     x0, =mail_sess_step
    ldr     w0, [x0]
    cmp     w0, #7                    // a esperar QUIT: ok fechar
    b.eq    2f
    ldr     x0, =mail_str_conn_closed
    bl      mail_sess_fail
    b       mail_tick_done
2:  ldr     x0, =mail_sess
    str     wzr, [x0]
    bl      tcp_close
    cmp     w19, #MAIL_SESS_POP
    b.ne    3f
    ldr     x0, =mail_str_received
    ldr     x1, =mail_count
    ldr     w1, [x1]
    bl      mail_set_status_num
    b       mail_tick_done
3:  ldr     x0, =mail_str_sent
    bl      mail_set_status
    ldr     x0, =mail_mode
    str     wzr, [x0]
    b       mail_tick_done
1:  ldr     x0, =mail_str_chat_closed
    bl      mail_sess_fail
    b       mail_tick_done
mail_tick_deadline:
    cmp     w19, #MAIL_SESS_CHAT
    b.eq    mail_tick_done                 // chat sem prazo (idle ok)
    ldr     x0, =mail_sess_step
    ldr     w0, [x0]
    cmp     w0, #1
    b.lt    mail_tick_done                 // a ligar: TCP tem o seu RTO
    bl      net_now_ms
    ldr     x1, =mail_sess_deadline
    ldr     x1, [x1]
    cmp     x0, x1
    b.lt    mail_tick_done
    ldr     x0, =mail_str_sess_timeout
    bl      mail_sess_fail
mail_tick_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- desenho ----------
// mail_geom_load: win_content_* -> mail_cx/cy/cw/ch
mail_geom_load:
    ldr     x0, =win_content_x
    ldr     w0, [x0]
    ldr     x1, =mail_cx
    str     w0, [x1]
    ldr     x0, =win_content_y
    ldr     w0, [x0]
    ldr     x1, =mail_cy
    str     w0, [x1]
    ldr     x0, =win_content_w
    ldr     w0, [x0]
    cmp     w0, #320
    b.ge    1f
    mov     w0, #320
1:  ldr     x1, =mail_cw
    str     w0, [x1]
    ldr     x0, =win_content_h
    ldr     w0, [x0]
    cmp     w0, #240
    b.ge    2f
    mov     w0, #240
2:  ldr     x1, =mail_ch
    str     w0, [x1]
    ret

// mail_text_trunc: w0=x w1=y x2=str w3=cor w4=max carateres
mail_text_trunc:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     x21, x2
    mov     w22, w3
    cmp     w4, #120
    b.le    1f
    mov     w4, #120
1:  ldr     x0, =mail_draw_scratch
    mov     x1, x21
    add     w2, w4, #1
    bl      mail_strcpy
    mov     w0, w19
    mov     w1, w20
    ldr     x2, =mail_draw_scratch
    mov     w3, w22
    bl      draw_text_t
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_field_draw: w0=x w1=y w2=w w3=h x4=texto w5=focado
// w6=mascarar (senha). Mostra a cauda se nao couber.
mail_field_draw:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     x23, x4
    mov     w24, w5
    str     w6, [sp, #56]
    // fundo + moldura
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    ldr     w4, =MAIL_COL_FIELD
    bl      fill_rect
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #1
    ldr     w4, =MAIL_COL_EDGE
    bl      fill_rect
    mov     w0, w19
    add     w1, w20, w22
    sub     w1, w1, #1
    mov     w2, w21
    mov     w3, #1
    ldr     w4, =MAIL_COL_EDGE
    bl      fill_rect
    mov     w0, w19
    mov     w1, w20
    mov     w2, #1
    mov     w3, w22
    ldr     w4, =MAIL_COL_EDGE
    bl      fill_rect
    add     w0, w19, w21
    sub     w0, w0, #1
    mov     w1, w20
    mov     w2, #1
    mov     w3, w22
    ldr     w4, =MAIL_COL_EDGE
    bl      fill_rect
    cbz     w24, 1f
    // foco: faixa ambar em baixo
    mov     w0, w19
    add     w1, w20, w22
    sub     w1, w1, #3
    mov     w2, w21
    mov     w3, #3
    ldr     w4, =0x00E88B3A
    bl      fill_rect
1:  // texto (cauda) + cursor se focado
    sub     w4, w21, #16
    lsr     w4, w4, #3                // carateres que cabem
    cmp     w4, #110
    b.le    2f
    mov     w4, #110
2:  str     w4, [sp, #60]
    mov     x0, x23
    bl      mail_strlen
    ldr     w4, [sp, #60]
    cmp     w0, w4
    b.le    3f
    sub     w0, w0, w4
    add     x23, x23, w0, uxtw        // mostrar cauda
3:  ldr     w6, [sp, #56]
    cbz     w6, 4f
    // mascara: asteriscos
    ldr     x0, =mail_draw_scratch
    mov     w1, #0
5:  ldrb    w2, [x23, x1]
    cbz     w2, 6f
    cmp     w1, #110
    b.ge    6f
    mov     w2, #'*'
    strb    w2, [x0, x1]
    add     w1, w1, #1
    b       5b
6:  strb    wzr, [x0, x1]
    ldr     x23, =mail_draw_scratch
4:  add     w0, w19, #8
    add     w1, w20, #6
    mov     x2, x23
    ldr     w3, =MAIL_COL_INK
    ldr     w4, [sp, #60]
    bl      mail_text_trunc
    cbz     w24, 9f
    mov     x0, x23
    bl      mail_strlen
    ldr     w4, [sp, #60]
    cmp     w0, w4
    b.le    7f
    mov     w0, w4
7:  lsl     w0, w0, #3
    add     w0, w0, w19
    add     w0, w0, #8
    add     w1, w20, #6
    ldr     x2, =mail_str_cursor
    ldr     w3, =MAIL_COL_INK
    bl      draw_text_t
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mail_toolbar: botoes conforme app/modo (geometria partilhada
// com o clique: botao i em cx+i*118, cy, 110x26)
mail_toolbar:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =mail_draw_app_id
    ldr     w19, [x0]
    cmp     w19, #MAIL_APP_CHAT
    b.eq    mail_tb_chat
    ldr     x0, =mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_CONFIG
    b.eq    mail_tb_config
    cmp     w0, #MAIL_MODE_COMPOSE
    b.eq    mail_tb_compose
    cmp     w0, #MAIL_MODE_READ
    b.eq    mail_tb_read
    // lista: Receber | Escrever | Config
    mov     w0, #0
    ldr     x1, =mail_str_btn_receive
    bl      mail_button
    mov     w0, #1
    ldr     x1, =mail_str_btn_compose
    bl      mail_button
    mov     w0, #2
    ldr     x1, =mail_str_btn_config
    bl      mail_button
    b       mail_tb_ret
mail_tb_read:
    mov     w0, #0
    ldr     x1, =mail_str_btn_back
    bl      mail_button
    mov     w0, #1
    ldr     x1, =mail_str_btn_compose
    bl      mail_button
    b       mail_tb_ret
mail_tb_compose:
    mov     w0, #0
    ldr     x1, =mail_str_btn_send
    bl      mail_button
    mov     w0, #1
    ldr     x1, =mail_str_btn_back
    bl      mail_button
    b       mail_tb_ret
mail_tb_config:
    mov     w0, #0
    ldr     x1, =mail_str_btn_save
    bl      mail_button
    mov     w0, #1
    ldr     x1, =mail_str_btn_load
    bl      mail_button
    mov     w0, #2
    ldr     x1, =mail_str_btn_back
    bl      mail_button
    b       mail_tb_ret
mail_tb_chat:
    ldr     x0, =mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_CONFIG
    b.eq    mail_tb_config
    ldr     x0, =mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_CHAT
    b.eq    1f
    mov     w0, #0
    ldr     x1, =mail_str_btn_connect
    bl      mail_button
    b       2f
1:  mov     w0, #0
    ldr     x1, =mail_str_btn_disconnect
    bl      mail_button
2:  mov     w0, #1
    ldr     x1, =mail_str_btn_config
    bl      mail_button
mail_tb_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_button: w0=indice x1=rotulo
mail_button:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    mov     w1, #118
    mul     w0, w19, w1
    ldr     x1, =mail_cx
    ldr     w1, [x1]
    add     w0, w0, w1
    ldr     x1, =mail_cy
    ldr     w1, [x1]
    mov     w2, #110
    mov     w3, #26
    mov     x4, x20
    bl      draw_button
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_status_draw: linha de estado em baixo
mail_status_draw:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =mail_cx
    ldr     w0, [x0]
    ldr     x1, =mail_cy
    ldr     w1, [x1]
    ldr     x2, =mail_ch
    ldr     w2, [x2]
    add     w1, w1, w2
    sub     w1, w1, #18
    ldr     x2, =mail_status_buf
    ldr     w3, =MAIL_COL_MUTED
    ldr     x4, =mail_cw
    ldr     w4, [x4]
    lsr     w4, w4, #3
    bl      mail_text_trunc
    ldp     x29, x30, [sp], #16
    ret

// mail_draw_wrapped: x0=texto w1=x w2=y w3=max linhas
// w4=scroll (linhas a saltar); largura de mail_cw
mail_draw_wrapped:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                   // cursor texto
    mov     w20, w1                   // x
    mov     w21, w2                   // y
    mov     w22, w3                   // linhas max
    mov     w23, w4                   // scroll
    ldr     x0, =mail_cw
    ldr     w0, [x0]
    sub     w0, w0, #24
    lsr     w24, w0, #3               // carateres por linha
    cmp     w24, #110
    b.le    1f
    mov     w24, #110
1:  cmp     w22, #0
    b.le    mail_wrap_ret
    ldrb    w0, [x19]
    cbz     w0, mail_wrap_ret
    // recolher uma linha logica (ate \n ou largura)
    ldr     x1, =mail_draw_scratch
    mov     w2, #0
2:  cmp     w2, w24
    b.ge    3f
    ldrb    w0, [x19]
    cbz     w0, 3f
    cmp     w0, #'\n'
    b.eq    3f
    strb    w0, [x1, x2]
    add     x19, x19, #1
    add     w2, w2, #1
    b       2b
3:  strb    wzr, [x1, x2]
    ldrb    w0, [x19]
    cmp     w0, #'\n'
    b.ne    4f
    add     x19, x19, #1
4:  cbz     w23, 5f
    sub     w23, w23, #1
    b       1b
5:  mov     w0, w20
    mov     w1, w21
    ldr     x2, =mail_draw_scratch
    ldr     w3, =MAIL_COL_INK
    bl      draw_text_t
    add     w21, w21, #18
    sub     w22, w22, #1
    b       1b
mail_wrap_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- ecras Email ----------
mail_draw_list:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    ldr     x0, =mail_cx
    ldr     w19, [x0]
    ldr     x0, =mail_cy
    ldr     w20, [x0]
    add     w20, w20, #40             // primeira linha
    ldr     x0, =mail_count
    ldr     w21, [x0]
    cbnz    w21, 1f
    mov     w0, w19
    mov     w1, w20
    ldr     x2, =mail_str_no_msgs
    ldr     w3, =MAIL_COL_MUTED
    bl      draw_text_t
    add     w20, w20, #22
    mov     w0, w19
    mov     w1, w20
    ldr     x2, =mail_str_no_msgs2
    ldr     w3, =MAIL_COL_MUTED
    bl      draw_text_t
    b       mail_list_ret
1:  mov     w22, #0                   // i
mail_list_loop:
    cmp     w22, w21
    b.ge    mail_list_ret
    ldr     x0, =mail_cy
    ldr     w0, [x0]
    ldr     x1, =mail_ch
    ldr     w1, [x1]
    add     w0, w0, w1
    sub     w0, w0, #70
    cmp     w20, w0
    b.ge    mail_list_ret                 // sem espaco
    ldr     x0, =mail_sel
    ldr     w0, [x0]
    cmp     w0, w22
    b.ne    2f
    mov     w0, w19
    mov     w1, w20
    ldr     x2, =mail_cw
    ldr     w2, [x2]
    mov     w3, #34
    ldr     w4, =MAIL_COL_SEL
    bl      fill_rect
2:  ldr     w0, =MAIL_MSG_STRIDE
    mul     w0, w22, w0
    ldr     x1, =mail_store
    add     x1, x1, w0, uxtw          // entrada
    str     x1, [sp, #40]
    add     x2, x1, #MAIL_MSG_SUBJ
    add     w0, w19, #8
    add     w1, w20, #2
    ldrb    w3, [x2]
    cbnz    w3, 3f
    ldr     x2, =mail_str_no_subject
3:  ldr     w3, =MAIL_COL_INK
    ldr     x4, =mail_cw
    ldr     w4, [x4]
    sub     w4, w4, #16
    lsr     w4, w4, #3
    bl      mail_text_trunc
    ldr     x1, [sp, #40]
    add     x2, x1, #MAIL_MSG_FROM
    add     w0, w19, #8
    add     w1, w20, #18
    ldr     w3, =MAIL_COL_MUTED
    ldr     x4, =mail_cw
    ldr     w4, [x4]
    sub     w4, w4, #16
    lsr     w4, w4, #3
    bl      mail_text_trunc
    add     w20, w20, #36
    add     w22, w22, #1
    b       mail_list_loop
mail_list_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

mail_draw_read:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    ldr     x0, =mail_sel
    ldr     w0, [x0]
    ldr     x1, =mail_count
    ldr     w1, [x1]
    cmp     w0, w1
    b.lt    1f
    mov     w0, #0
1:  ldr     w1, =MAIL_MSG_STRIDE
    mul     w0, w0, w1
    ldr     x19, =mail_store
    add     x19, x19, w0, uxtw
    ldr     x0, =mail_cx
    ldr     w20, [x0]
    ldr     x0, =mail_cy
    ldr     w21, [x0]
    add     w21, w21, #40
    mov     w0, w20
    mov     w1, w21
    add     x2, x19, #MAIL_MSG_SUBJ
    ldrb    w3, [x2]
    cbnz    w3, 2f
    ldr     x2, =mail_str_no_subject
2:  ldr     w3, =MAIL_COL_INK
    ldr     x4, =mail_cw
    ldr     w4, [x4]
    lsr     w4, w4, #3
    bl      mail_text_trunc
    add     w21, w21, #20
    mov     w0, w20
    mov     w1, w21
    add     x2, x19, #MAIL_MSG_FROM
    ldr     w3, =MAIL_COL_MUTED
    ldr     x4, =mail_cw
    ldr     w4, [x4]
    lsr     w4, w4, #3
    bl      mail_text_trunc
    add     w21, w21, #26
    // corpo com scroll
    ldr     x0, =mail_ch
    ldr     w0, [x0]
    sub     w0, w0, #130
    mov     w1, #18
    udiv    w3, w0, w1                // linhas que cabem
    add     x0, x19, #MAIL_MSG_BODY
    mov     w1, w20
    mov     w2, w21
    ldr     x4, =mail_read_scroll
    ldr     w4, [x4]
    bl      mail_draw_wrapped
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

mail_draw_compose:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    ldr     x0, =mail_cx
    ldr     w19, [x0]
    ldr     x0, =mail_cy
    ldr     w20, [x0]
    add     w20, w20, #40
    // Para
    mov     w0, w19
    add     w1, w20, #6
    ldr     x2, =mail_str_lbl_to
    ldr     w3, =MAIL_COL_MUTED
    bl      draw_text_t
    add     w0, w19, #80
    mov     w1, w20
    ldr     x2, =mail_cw
    ldr     w2, [x2]
    sub     w2, w2, #80
    mov     w3, #28
    ldr     x4, =mail_cmp_to
    ldr     x5, =mail_cmp_focus
    ldr     w5, [x5]
    cmp     w5, #0
    cset    w5, eq
    mov     w6, #0
    bl      mail_field_draw
    add     w20, w20, #36
    // Assunto
    mov     w0, w19
    add     w1, w20, #6
    ldr     x2, =mail_str_lbl_subject
    ldr     w3, =MAIL_COL_MUTED
    bl      draw_text_t
    add     w0, w19, #80
    mov     w1, w20
    ldr     x2, =mail_cw
    ldr     w2, [x2]
    sub     w2, w2, #80
    mov     w3, #28
    ldr     x4, =mail_cmp_subject
    ldr     x5, =mail_cmp_focus
    ldr     w5, [x5]
    cmp     w5, #1
    cset    w5, eq
    mov     w6, #0
    bl      mail_field_draw
    add     w20, w20, #36
    // Corpo (caixa + texto com wrap)
    mov     w0, w19
    mov     w1, w20
    ldr     x2, =mail_cw
    ldr     w2, [x2]
    ldr     x3, =mail_ch
    ldr     w3, [x3]
    sub     w3, w3, #140
    ldr     w4, =MAIL_COL_FIELD
    bl      fill_rect
    ldr     x5, =mail_cmp_focus
    ldr     w5, [x5]
    cmp     w5, #2
    b.ne    1f
    mov     w0, w19
    ldr     x1, =mail_cy
    ldr     w1, [x1]
    ldr     x2, =mail_ch
    ldr     w2, [x2]
    add     w1, w1, w2
    sub     w1, w1, #31
    ldr     x2, =mail_cw
    ldr     w2, [x2]
    mov     w3, #3
    ldr     w4, =0x00E88B3A
    bl      fill_rect
1:  ldr     x0, =mail_ch
    ldr     w0, [x0]
    sub     w0, w0, #150
    mov     w1, #18
    udiv    w3, w0, w1
    ldr     x0, =mail_cmp_body
    add     w1, w19, #8
    add     w2, w20, #6
    mov     w4, #0
    bl      mail_draw_wrapped
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

mail_draw_config:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    ldr     x0, =mail_cx
    ldr     w19, [x0]
    ldr     x0, =mail_cy
    ldr     w20, [x0]
    add     w20, w20, #40
    mov     w21, #0                   // campo
mail_cfg_draw_loop:
    cmp     w21, #MAIL_CFG_FIELDS
    b.ge    mail_cfg_draw_note
    mov     w0, w19
    add     w1, w20, #6
    ldr     x2, =mail_cfg_labels
    ldr     x2, [x2, w21, uxtw #3]
    ldr     w3, =MAIL_COL_MUTED
    bl      draw_text_t
    add     w0, w19, #150
    mov     w1, w20
    ldr     x2, =mail_cw
    ldr     w2, [x2]
    sub     w2, w2, #150
    mov     w3, #26
    mov     w0, w21
    str     w20, [sp, #40]
    bl      mail_cfg_field
    mov     x4, x0
    ldr     w20, [sp, #40]
    add     w0, w19, #150
    mov     w1, w20
    ldr     x5, =mail_cfg_focus
    ldr     w5, [x5]
    cmp     w5, w21
    cset    w5, eq
    cmp     w21, #5                   // pass mascarada
    cset    w6, eq
    bl      mail_field_draw
    add     w20, w20, #32
    add     w21, w21, #1
    b       mail_cfg_draw_loop
mail_cfg_draw_note:
    mov     w0, w19
    add     w1, w20, #4
    ldr     x2, =mail_str_cfg_note
    ldr     w3, =MAIL_COL_ERR
    ldr     x4, =mail_cw
    ldr     w4, [x4]
    lsr     w4, w4, #3
    bl      mail_text_trunc
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- ecra Mensagens ----------
mail_draw_chat:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    ldr     x0, =mail_cx
    ldr     w19, [x0]
    ldr     x0, =mail_cy
    ldr     w20, [x0]
    // historico: painel escuro
    add     w1, w20, #40
    mov     w0, w19
    ldr     x2, =mail_cw
    ldr     w2, [x2]
    ldr     x3, =mail_ch
    ldr     w3, [x3]
    sub     w3, w3, #118
    mov     w4, #8
    ldr     w5, =MAIL_COL_PANEL
    bl      fill_rounded_rect
    // linhas visiveis (ultimas que cabem)
    ldr     x0, =mail_ch
    ldr     w0, [x0]
    sub     w0, w0, #134
    mov     w1, #18
    udiv    w21, w0, w1               // max linhas
    ldr     x0, =mail_chat_count
    ldr     w22, [x0]
    mov     w1, #0                    // primeira a mostrar
    cmp     w22, w21
    b.le    1f
    sub     w1, w22, w21
1:  str     w1, [sp, #40]
    add     w20, w20, #48             // y primeira linha
mail_chat_draw_loop:
    ldr     w1, [sp, #40]
    cmp     w1, w22
    b.ge    mail_chat_draw_input
    ldr     x0, =mail_chat_hist
    mov     w2, #100
    mul     w2, w1, w2
    add     x2, x0, w2, uxtw
    add     w0, w19, #10
    mov     w1, w20
    ldr     w3, =MAIL_COL_PANEL_TX
    ldr     x4, =mail_cw
    ldr     w4, [x4]
    sub     w4, w4, #20
    lsr     w4, w4, #3
    bl      mail_text_trunc
    add     w20, w20, #18
    ldr     w1, [sp, #40]
    add     w1, w1, #1
    str     w1, [sp, #40]
    b       mail_chat_draw_loop
mail_chat_draw_input:
    ldr     x0, =mail_cy
    ldr     w1, [x0]
    ldr     x2, =mail_ch
    ldr     w2, [x2]
    add     w1, w1, w2
    sub     w1, w1, #68
    mov     w0, w19
    ldr     x2, =mail_cw
    ldr     w2, [x2]
    mov     w3, #30
    ldr     x4, =mail_chat_input
    mov     w5, #1                     // sempre focado
    mov     w6, #0
    bl      mail_field_draw
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_draw_app: w0=11/12
mail_draw_app:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    ldr     x0, =mail_draw_app_id
    str     w19, [x0]
    bl      mail_ensure_init
    bl      mail_geom_load
    bl      mail_toolbar
    cmp     w19, #MAIL_APP_CHAT
    b.eq    mail_draw_chat_app
    ldr     x0, =mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_READ
    b.eq    1f
    cmp     w0, #MAIL_MODE_COMPOSE
    b.eq    2f
    cmp     w0, #MAIL_MODE_CONFIG
    b.eq    3f
    bl      mail_draw_list
    b       mail_draw_status
1:  bl      mail_draw_read
    b       mail_draw_status
2:  bl      mail_draw_compose
    b       mail_draw_status
3:  bl      mail_draw_config
    b       mail_draw_status
mail_draw_chat_app:
    ldr     x0, =mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_CONFIG
    b.eq    3b
    bl      mail_draw_chat
mail_draw_status:
    bl      mail_status_draw
    ldr     x0, =mail_dirty
    str     wzr, [x0]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- clique ----------
// mail_hit: w0=px w1=py w2=x w3=y w4=w w5=h -> w0=1 se dentro
mail_hit:
    cmp     w0, w2
    b.lt    1f
    add     w6, w2, w4
    cmp     w0, w6
    b.ge    1f
    cmp     w1, w3
    b.lt    1f
    add     w6, w3, w5
    cmp     w1, w6
    b.ge    1f
    mov     w0, #1
    ret
1:  mov     w0, #0
    ret

// mail_click: w0=app w1=x w2=y relativos a janela
mail_click:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0                   // app
    ldr     x0, =win_cur_x
    ldr     w0, [x0]
    add     w20, w1, w0               // px absoluto
    ldr     x0, =win_cur_y
    ldr     w0, [x0]
    add     w21, w2, w0               // py absoluto
    bl      mail_ensure_init
    bl      mail_geom_load
    // botoes da toolbar (indice em w22, -1 nenhum)
    mov     w22, #-1
    mov     w1, #0
1:  cmp     w1, #3
    b.ge    2f
    str     w1, [sp, #40]
    mov     w2, #118
    mul     w2, w1, w2
    ldr     x3, =mail_cx
    ldr     w3, [x3]
    add     w2, w2, w3
    ldr     x3, =mail_cy
    ldr     w3, [x3]
    mov     w0, w20
    mov     w1, w21
    mov     w4, #110
    mov     w5, #26
    bl      mail_hit
    ldr     w1, [sp, #40]
    cbz     w0, 3f
    mov     w22, w1
    b       2f
3:  add     w1, w1, #1
    b       1b
2:  cmp     w22, #0
    b.lt    mail_click_content
    // acao do botao conforme app/modo
    cmp     w19, #MAIL_APP_CHAT
    b.eq    mail_click_btn_chat
    ldr     x0, =mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_CONFIG
    b.eq    mail_click_btn_config
    cmp     w0, #MAIL_MODE_COMPOSE
    b.eq    mail_click_btn_compose
    cmp     w0, #MAIL_MODE_READ
    b.eq    mail_click_btn_read
    // lista
    cmp     w22, #0
    b.eq    mail_click_receive
    cmp     w22, #1
    b.eq    mail_click_compose_open
    cmp     w22, #2
    b.eq    mail_click_config_open
    b       mail_click_done
mail_click_btn_read:
    cmp     w22, #0
    b.eq    mail_click_back_list
    cmp     w22, #1
    b.eq    mail_click_compose_open
    b       mail_click_done
mail_click_btn_compose:
    cmp     w22, #0
    b.eq    mail_click_send
    cmp     w22, #1
    b.eq    mail_click_back_list
    b       mail_click_done
mail_click_btn_config:
    cmp     w22, #0
    b.eq    mail_click_cfg_save
    cmp     w22, #1
    b.eq    mail_click_cfg_load
    cmp     w22, #2
    b.eq    mail_click_cfg_back
    b       mail_click_done
mail_click_btn_chat:
    ldr     x0, =mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_CONFIG
    b.eq    mail_click_btn_config
    cmp     w22, #0
    b.eq    mail_click_chat_toggle
    cmp     w22, #1
    b.eq    mail_click_config_open
    b       mail_click_done
mail_click_receive:
    bl      mail_start_pop
    b       mail_click_done
mail_click_compose_open:
    ldr     x0, =mail_mode
    mov     w1, #MAIL_MODE_COMPOSE
    str     w1, [x0]
    b       mail_click_done
mail_click_config_open:
    ldr     x0, =mail_cfg_return_mode
    ldr     x1, =mail_mode
    ldr     w1, [x1]
    str     w1, [x0]
    ldr     x0, =mail_mode
    mov     w1, #MAIL_MODE_CONFIG
    str     w1, [x0]
    b       mail_click_done
mail_click_back_list:
    ldr     x0, =mail_mode
    str     wzr, [x0]
    b       mail_click_done
mail_click_send:
    bl      mail_start_smtp
    b       mail_click_done
mail_click_cfg_save:
    bl      mail_cfg_save
    b       mail_click_done
mail_click_cfg_load:
    bl      mail_cfg_load
    b       mail_click_done
mail_click_cfg_back:
    ldr     x0, =mail_cfg_return_mode
    ldr     w1, [x0]
    ldr     x0, =mail_mode
    str     w1, [x0]
    b       mail_click_done
mail_click_chat_toggle:
    ldr     x0, =mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_CHAT
    b.eq    1f
    bl      mail_start_chat
    b       mail_click_done
1:  bl      mail_chat_disconnect
    b       mail_click_done
mail_click_content:
    // cliques no conteudo: lista, campos compose/config
    ldr     x0, =mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_CONFIG
    b.eq    mail_click_cfg_fields
    cmp     w19, #MAIL_APP_CHAT
    b.eq    mail_click_done
    cmp     w0, #MAIL_MODE_COMPOSE
    b.eq    mail_click_cmp_fields
    cmp     w0, #MAIL_MODE_LIST
    b.ne    mail_click_done
    // linha da lista
    ldr     x0, =mail_cy
    ldr     w0, [x0]
    add     w0, w0, #40
    sub     w1, w21, w0
    cmp     w1, #0
    b.lt    mail_click_done
    mov     w2, #36
    udiv    w1, w1, w2                // indice
    ldr     x0, =mail_count
    ldr     w0, [x0]
    cmp     w1, w0
    b.ge    mail_click_done
    ldr     x0, =mail_sel
    str     w1, [x0]
    ldr     x0, =mail_read_scroll
    str     wzr, [x0]
    ldr     x0, =mail_mode
    mov     w1, #MAIL_MODE_READ
    str     w1, [x0]
    b       mail_click_done
mail_click_cmp_fields:
    ldr     x0, =mail_cy
    ldr     w0, [x0]
    add     w0, w0, #40
    sub     w1, w21, w0
    cmp     w1, #0
    b.lt    mail_click_done
    cmp     w1, #28
    b.lt    1f
    cmp     w1, #36
    b.lt    mail_click_done
    cmp     w1, #64
    b.lt    2f
    cmp     w1, #72
    b.lt    mail_click_done
    mov     w1, #2
    b       3f
1:  mov     w1, #0
    b       3f
2:  mov     w1, #1
3:  ldr     x0, =mail_cmp_focus
    str     w1, [x0]
    b       mail_click_done
mail_click_cfg_fields:
    ldr     x0, =mail_cy
    ldr     w0, [x0]
    add     w0, w0, #40
    sub     w1, w21, w0
    cmp     w1, #0
    b.lt    mail_click_done
    mov     w2, #32
    udiv    w1, w1, w2
    cmp     w1, #MAIL_CFG_FIELDS
    b.ge    mail_click_done
    ldr     x0, =mail_cfg_focus
    str     w1, [x0]
mail_click_done:
    ldr     x0, =mail_dirty
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #1
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- teclas ----------
// mail_edit_key: x0=buffer w1=max w2=tecla -> w0=1 se editou
// (backspace/apagar, imprimiveis; Enter/Tab tratados fora)
mail_edit_key:
    cmp     w2, #8
    b.eq    1f
    cmp     w2, #127
    b.eq    1f
    cmp     w2, #32
    b.lt    9f
    cmp     w2, #126
    b.gt    9f
    // acrescentar se houver espaco
    mov     w3, #0
2:  ldrb    w4, [x0, x3]
    cbz     w4, 3f
    add     w3, w3, #1
    b       2b
3:  sub     w1, w1, #1
    cmp     w3, w1
    b.ge    9f
    strb    w2, [x0, x3]
    add     w3, w3, #1
    strb    wzr, [x0, x3]
    mov     w0, #1
    ret
1:  mov     w3, #0
4:  ldrb    w4, [x0, x3]
    cbz     w4, 5f
    add     w3, w3, #1
    b       4b
5:  cbz     w3, 9f
    sub     w3, w3, #1
    strb    wzr, [x0, x3]
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// mail_key: w0=app w1=tecla -> w0=1 consumiu
mail_key:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    bl      mail_ensure_init
    ldr     x0, =mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_CONFIG
    b.eq    mail_key_config
    cmp     w19, #MAIL_APP_CHAT
    b.eq    mail_key_chat
    ldr     x0, =mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_COMPOSE
    b.eq    mail_key_compose
    cmp     w0, #MAIL_MODE_READ
    b.eq    mail_key_read
    // lista: setas + Enter abre
    cmp     w20, #257                 // baixo
    b.eq    1f
    cmp     w20, #256                 // cima
    b.eq    2f
    cmp     w20, #13
    b.eq    3f
    cmp     w20, #10
    b.eq    3f
    b       mail_key_done
1:  ldr     x0, =mail_sel
    ldr     w1, [x0]
    add     w1, w1, #1
    ldr     x2, =mail_count
    ldr     w2, [x2]
    cmp     w1, w2
    b.ge    mail_key_done
    str     w1, [x0]
    b       mail_key_done
2:  ldr     x0, =mail_sel
    ldr     w1, [x0]
    cbz     w1, mail_key_done
    sub     w1, w1, #1
    str     w1, [x0]
    b       mail_key_done
3:  ldr     x0, =mail_count
    ldr     w0, [x0]
    cbz     w0, mail_key_done
    ldr     x0, =mail_read_scroll
    str     wzr, [x0]
    ldr     x0, =mail_mode
    mov     w1, #MAIL_MODE_READ
    str     w1, [x0]
    b       mail_key_done
mail_key_read:
    cmp     w20, #257
    b.eq    1f
    cmp     w20, #256
    b.ne    mail_key_done
    ldr     x0, =mail_read_scroll
    ldr     w1, [x0]
    cbz     w1, mail_key_done
    sub     w1, w1, #1
    str     w1, [x0]
    b       mail_key_done
1:  ldr     x0, =mail_read_scroll
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    b       mail_key_done
mail_key_compose:
    cmp     w20, #9                   // Tab: campo seguinte
    b.eq    1f
    ldr     x0, =mail_cmp_focus
    ldr     w0, [x0]
    cmp     w0, #2
    b.eq    mail_key_cmp_body
    cmp     w20, #13
    b.eq    1f
    cmp     w20, #10
    b.eq    1f
    cmp     w0, #0
    b.eq    2f
    ldr     x0, =mail_cmp_subject
    mov     w1, #96
    b       3f
2:  ldr     x0, =mail_cmp_to
    mov     w1, #64
3:  mov     w2, w20
    bl      mail_edit_key
    b       mail_key_done
1:  ldr     x0, =mail_cmp_focus
    ldr     w1, [x0]
    add     w1, w1, #1
    cmp     w1, #3
    b.lt    4f
    mov     w1, #0
4:  str     w1, [x0]
    b       mail_key_done
mail_key_cmp_body:
    cmp     w20, #13
    b.eq    1f
    cmp     w20, #10
    b.eq    1f
    ldr     x0, =mail_cmp_body
    mov     w1, #1024
    mov     w2, w20
    bl      mail_edit_key
    b       mail_key_done
1:  // Enter no corpo = nova linha
    ldr     x0, =mail_cmp_body
    bl      mail_strlen
    cmp     w0, #1022
    b.ge    mail_key_done
    ldr     x1, =mail_cmp_body
    mov     w2, #'\n'
    strb    w2, [x1, x0]
    add     w0, w0, #1
    strb    wzr, [x1, x0]
    b       mail_key_done
mail_key_config:
    cmp     w20, #9
    b.eq    1f
    cmp     w20, #13
    b.eq    1f
    cmp     w20, #10
    b.eq    1f
    cmp     w20, #257
    b.eq    1f
    cmp     w20, #256
    b.eq    2f
    ldr     x0, =mail_cfg_focus
    ldr     w0, [x0]
    bl      mail_cfg_field
    mov     w1, #48
    mov     w2, w20
    bl      mail_edit_key
    b       mail_key_done
1:  ldr     x0, =mail_cfg_focus
    ldr     w1, [x0]
    add     w1, w1, #1
    cmp     w1, #MAIL_CFG_FIELDS
    b.lt    3f
    mov     w1, #0
3:  str     w1, [x0]
    b       mail_key_done
2:  ldr     x0, =mail_cfg_focus
    ldr     w1, [x0]
    cbz     w1, mail_key_done
    sub     w1, w1, #1
    str     w1, [x0]
    b       mail_key_done
mail_key_chat:
    cmp     w20, #13
    b.eq    mail_chat_send_line
    cmp     w20, #10
    b.eq    mail_chat_send_line
    ldr     x0, =mail_chat_input
    mov     w1, #128
    mov     w2, w20
    bl      mail_edit_key
    b       mail_key_done
mail_chat_send_line:
    ldr     x0, =mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_CHAT
    b.ne    1f
    ldr     x0, =tcp_state
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    1f
    ldr     x0, =mail_chat_input
    ldrb    w0, [x0]
    cbz     w0, mail_key_done
    ldr     x0, =mail_chat_input
    bl      mail_q_str
    mov     w0, #'\n'
    bl      mail_q_char
    bl      mail_q_flush
    ldr     x0, =mail_chat_input
    strb    wzr, [x0]
    b       mail_key_done
1:  ldr     x0, =mail_str_chat_not_conn
    bl      mail_set_status
mail_key_done:
    ldr     x0, =mail_dirty
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #1
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- dados ----------
.section .rodata,"a",@progbits
mail_cfg_keys:
    .quad mail_key_smtp_ip, mail_key_smtp_port
    .quad mail_key_pop_ip, mail_key_pop_port
    .quad mail_key_user, mail_key_pass
    .quad mail_key_from, mail_key_chat_ip
    .quad mail_key_chat_port, mail_key_nick
mail_key_smtp_ip:   .asciz "smtp_ip"
mail_key_smtp_port: .asciz "smtp_port"
mail_key_pop_ip:    .asciz "pop_ip"
mail_key_pop_port:  .asciz "pop_port"
mail_key_user:      .asciz "user"
mail_key_pass:      .asciz "pass"
mail_key_from:      .asciz "from"
mail_key_chat_ip:   .asciz "chat_ip"
mail_key_chat_port: .asciz "chat_port"
mail_key_nick:      .asciz "nick"
mail_cfg_labels:
    .quad mail_lbl_smtp_ip, mail_lbl_smtp_port
    .quad mail_lbl_pop_ip, mail_lbl_pop_port
    .quad mail_lbl_user, mail_lbl_pass
    .quad mail_lbl_from, mail_lbl_chat_ip
    .quad mail_lbl_chat_port, mail_lbl_nick
mail_lbl_smtp_ip:   .asciz "SMTP IP"
mail_lbl_smtp_port: .asciz "SMTP porta"
mail_lbl_pop_ip:    .asciz "POP3 IP"
mail_lbl_pop_port:  .asciz "POP3 porta"
mail_lbl_user:      .asciz "Utilizador"
mail_lbl_pass:      .asciz "Senha"
mail_lbl_from:      .asciz "De (from)"
mail_lbl_chat_ip:   .asciz "Chat IP"
mail_lbl_chat_port: .asciz "Chat porta"
mail_lbl_nick:      .asciz "Nick"
mail_str_cfgname:   .asciz "mail.cfg"
mail_str_25:        .asciz "25"
mail_str_110:       .asciz "110"
mail_str_7777:      .asciz "7777"
mail_str_pios:      .asciz "pios"
mail_str_cursor:    .asciz "_"
mail_str_crlf:      .asciz "\r\n"
mail_str_crlf2:     .asciz "\r\n\r\n"
mail_str_cfg_loaded:.asciz "Configuracao carregada de mail.cfg."
mail_str_cfg_none:  .asciz "Sem mail.cfg: preenche Config e Salvar."
mail_str_cfg_saved: .asciz "mail.cfg guardado no PiOSFS."
mail_str_cfg_save_err:.asciz "Erro ao salvar mail.cfg (SD/PiOSFS?)."
mail_str_cfg_note:  .asciz "Sem TLS: so servidor local. Senha em texto simples no cartao!"
mail_str_cfg_bad_pop:.asciz "Config POP3 incompleta (IP/usuario) - ve Config."
mail_str_cfg_bad_smtp:.asciz "Config SMTP incompleta (IP/de) - ve Config."
mail_str_cfg_bad_chat:.asciz "Config chat incompleta (IP) - ve Config."
mail_str_no_net:    .asciz "Sem rede/IP: corre 'net' na shell primeiro."
mail_str_busy:      .asciz "Ja ha uma sessao de email ativa."
mail_str_busy_email:.asciz "Email ocupado: espera que termine."
mail_str_connecting:.asciz "A ligar..."
mail_str_conn_timeout:.asciz "Sem resposta do servidor (timeout)."
mail_str_conn_refused:.asciz "Ligacao recusada (servidor/porta?)."
mail_str_conn_arp:  .asciz "Sem resposta ARP (IP/cabo/rede?)."
mail_str_conn_closed:.asciz "Servidor fechou a ligacao a meio."
mail_str_sess_timeout:.asciz "Servidor nao respondeu (timeout 10s)."
mail_str_no_to:     .asciz "Falta o destinatario (Para)."
mail_str_receiving: .asciz "A receber mensagem "
mail_str_received:  .asciz "Mensagens recebidas: "
mail_str_sending:   .asciz "A enviar..."
mail_str_sent:      .asciz "Email enviado."
mail_str_pop_user:  .asciz "USER "
mail_str_pop_pass:  .asciz "PASS "
mail_str_pop_stat:  .asciz "STAT\r\n"
mail_str_pop_retr:  .asciz "RETR "
mail_str_pop_quit:  .asciz "QUIT\r\n"
mail_str_pop_err:   .asciz "POP3: servidor recusou (user/senha?)."
mail_str_hdr_subject:.asciz "Subject:"
mail_str_hdr_from:  .asciz "From:"
mail_str_hdr_from_sp:.asciz "From: "
mail_str_hdr_to_sp: .asciz "To: "
mail_str_hdr_subject_sp:.asciz "Subject: "
mail_str_smtp_helo: .asciz "HELO pios.local\r\n"
mail_str_smtp_mailfrom:.asciz "MAIL FROM:<"
mail_str_smtp_rcpt: .asciz "RCPT TO:<"
mail_str_smtp_gt_crlf:.asciz ">\r\n"
mail_str_smtp_data: .asciz "DATA\r\n"
mail_str_smtp_end:  .asciz "\r\n.\r\n"
mail_str_smtp_quit: .asciz "QUIT\r\n"
mail_str_smtp_err:  .asciz "SMTP: erro do servidor, codigo "
mail_str_smtp_bad:  .asciz "SMTP: resposta nao reconhecida."
mail_str_chat_nick: .asciz "NICK "
mail_str_chat_on:   .asciz "* ligado ao chat"
mail_str_chat_off:  .asciz "* desligado"
mail_str_chat_closed:.asciz "* servidor fechou a ligacao"
mail_str_chat_fail: .asciz "* nao foi possivel ligar"
mail_str_chat_not_conn:.asciz "Nao ligado: prime Ligar (ve Config)."
mail_str_btn_receive:.asciz "Receber"
mail_str_btn_compose:.asciz "Escrever"
mail_str_btn_config:.asciz "Config"
mail_str_btn_back:  .asciz "Voltar"
mail_str_btn_send:  .asciz "Enviar"
mail_str_btn_save:  .asciz "Salvar"
mail_str_btn_load:  .asciz "Carregar"
mail_str_btn_connect:.asciz "Ligar"
mail_str_btn_disconnect:.asciz "Desligar"
mail_str_no_msgs:   .asciz "Sem mensagens. Prime Receber (POP3)."
mail_str_no_msgs2:  .asciz "Servidor local sem TLS: ve Config."
mail_str_no_subject:.asciz "(sem assunto)"
mail_str_lbl_to:    .asciz "Para"
mail_str_lbl_subject:.asciz "Assunto"

.section .bss,"aw",@nobits
.align 3
mail_inited:    .word 0
mail_dirty:     .word 0
mail_mode:      .word 0
mail_cfg_return_mode:.word 0
mail_cfg_focus: .word 0
mail_cmp_focus: .word 0
mail_count:     .word 0
mail_sel:       .word 0
mail_read_scroll:.word 0
mail_sess:      .word 0
mail_sess_step: .word 0
mail_sess_port: .word 0
mail_pop_total: .word 0
mail_pop_index: .word 0
mail_pop_in_body:.word 0
mail_pop_body_len:.word 0
mail_chat_count:.word 0
mail_draw_app_id:.word 0
mail_cx:        .word 0
mail_cy:        .word 0
mail_cw:        .word 0
mail_ch:        .word 0
mail_rx_len:    .word 0
mail_outq_len:  .word 0
.align 3
mail_sess_deadline:.quad 0
mail_sess_ip:   .space 4
mail_status_buf:.space 96
mail_cfg_fields:.space MAIL_CFG_FIELDS*64
mail_cfg_file_buf:.space 1024
mail_cmp_to:    .space 64
mail_cmp_subject:.space 96
mail_cmp_body:  .space 1024
mail_chat_input:.space 128
mail_chat_hist: .space 24*100
mail_rx_line:   .space 512
mail_rx_tmp:    .space 256
mail_draw_scratch:.space 128
mail_outq:      .space 8192
mail_store:     .space MAIL_MAX_MSGS*MAIL_MSG_STRIDE

.section .text,"ax",@progbits

// ============================================================
// mail_open_eml: x0=caminho .eml -> w0=0 ok / -1 erro
// Le o arquivo do PiOSFS, extrai Subject:/From: e o corpo
// (apos a linha em branco) para uma entrada da lista e abre
// em modo leitura. Cabecalhos dobrados e MIME nao sao
// descodificados (texto como esta, honesto).
// ============================================================
mail_open_eml:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    ldr     x1, =mail_eml_buf
    mov     w2, #8191
    bl      fs_read_path
    cmp     w0, #0
    b.le    mail_eml_fail
    mov     w19, w0                // bytes lidos
    ldr     x0, =mail_eml_buf
    strb    wzr, [x0, x19]
    // entrada destino: acrescenta ou reutiliza a ultima
    ldr     x0, =mail_count
    ldr     w20, [x0]
    cmp     w20, #MAIL_MAX_MSGS
    b.lt    1f
    mov     w20, #(MAIL_MAX_MSGS - 1)
    b       2f
1:  add     w21, w20, #1
    str     w21, [x0]
2:  ldr     w1, =MAIL_MSG_STRIDE
    mul     w1, w20, w1
    ldr     x21, =mail_store
    add     x21, x21, w1, uxtw     // entrada
    // limpar entrada
    mov     w1, #0
3:  cmp     w1, #MAIL_MSG_STRIDE
    b.ge    4f
    strb    wzr, [x21, x1]
    add     w1, w1, #1
    b       3b
4:  ldr     x22, =mail_eml_buf     // cursor
    add     x23, x22, x19          // fim
mail_eml_hdr:
    cmp     x22, x23
    b.ge    mail_eml_body
    ldrb    w0, [x22]
    cmp     w0, #'\n'
    b.eq    mail_eml_body_start
    cmp     w0, #'\r'
    b.ne    5f
    add     x22, x22, #1
    b       mail_eml_hdr
5:  // Subject: / From: (sem caixa no primeiro carater nao)
    ldr     x0, =mail_str_subject_hdr
    mov     x1, x22
    bl      mail_eml_prefix
    cbz     w0, 6f
    add     x22, x22, #8
    add     x0, x21, #MAIL_MSG_SUBJ
    mov     w1, #79
    bl      mail_eml_line
    b       mail_eml_hdr
6:  ldr     x0, =mail_str_from_hdr
    mov     x1, x22
    bl      mail_eml_prefix
    cbz     w0, 7f
    add     x22, x22, #5
    add     x0, x21, #MAIL_MSG_FROM
    mov     w1, #63
    bl      mail_eml_line
    b       mail_eml_hdr
7:  // saltar linha
    cmp     x22, x23
    b.ge    mail_eml_body
    ldrb    w0, [x22], #1
    cmp     w0, #'\n'
    b.ne    7b
    b       mail_eml_hdr
mail_eml_body_start:
    add     x22, x22, #1
mail_eml_body:
    add     x0, x21, #MAIL_MSG_BODY
    mov     w1, #0
8:  cmp     x22, x23
    b.ge    9f
    cmp     w1, #1023
    b.ge    9f
    ldrb    w2, [x22], #1
    cmp     w2, #'\r'
    b.eq    8b
    strb    w2, [x0, x1]
    add     w1, w1, #1
    b       8b
9:  ldr     x0, =mail_sel
    str     w20, [x0]
    ldr     x0, =mail_mode
    mov     w1, #MAIL_MODE_READ
    str     w1, [x0]
    ldr     x0, =mail_read_scroll
    str     wzr, [x0]
    ldr     x0, =mail_str_eml_ok
    bl      mail_set_status
    mov     w0, #0
    b       mail_eml_done
mail_eml_fail:
    ldr     x0, =mail_str_eml_fail
    bl      mail_set_status
    mov     w0, #-1
mail_eml_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mail_eml_prefix: x0=prefixo x1=texto -> w0=1 se comeca assim
mail_eml_prefix:
    mov     w2, #0
1:  ldrb    w3, [x0, x2]
    cbz     w3, 2f
    ldrb    w4, [x1, x2]
    cmp     w3, w4
    b.ne    3f
    add     w2, w2, #1
    b       1b
2:  mov     w0, #1
    ret
3:  mov     w0, #0
    ret

// mail_eml_line: x0=dst w1=max; copia de x22 ate \n (salta
// espacos iniciais), avanca x22 para depois do \n. Usa x23=fim.
mail_eml_line:
    mov     w2, #0
1:  cmp     x22, x23
    b.ge    4f
    ldrb    w3, [x22]
    cmp     w3, #' '
    b.ne    2f
    add     x22, x22, #1
    b       1b
2:  cmp     x22, x23
    b.ge    4f
    ldrb    w3, [x22], #1
    cmp     w3, #'\n'
    b.eq    4f
    cmp     w3, #'\r'
    b.eq    2b
    cmp     w2, w1
    b.ge    2b
    strb    w3, [x0, x2]
    add     w2, w2, #1
    b       2b
4:  strb    wzr, [x0, x2]
    ret

.section .rodata,"a",@progbits
mail_str_subject_hdr: .asciz "Subject:"
mail_str_from_hdr:    .asciz "From:"
mail_str_eml_ok:      .asciz "Arquivo .eml aberto."
mail_str_eml_fail:    .asciz "Nao foi possivel abrir o .eml."
.section .bss,"aw",@nobits
mail_eml_buf: .space 8192
.section .text,"ax",@progbits
