.section .text,"ax",@progbits
// ============================================================
// mail.S - Email rico (app 11) e Mensagens (app 12), v0.8
// Desenvolvido por tiagoclc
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
//   Email: POP3 (USER/PASS/STAT/RETR), IMAP (LOGIN/SELECT/
//     FETCH BODY.PEEK[], ultimas 10) e SMTP (EHLO/AUTH/
//     MAIL FROM/RCPT TO/DATA), compor e enviar, ler da
//     lista. Configuracao em mail.cfg (PiOSFS); o servidor
//     pode ser nome ou IP (nome vai para DNS e para a
//     verificacao do certificado):
//       smtp_ip=smtp.exemplo.com  smtp_port=465
//       pop_ip=imap.exemplo.com   pop_port=993
//       user=eu@exemplo.com       pass=segredo
//       from=eu@exemplo.com
//       chat_ip=192.168.1.10      chat_port=7777
//       nick=pios
//     (chaves smtp_ip/pop_ip sao historicas; guardam o
//     servidor.) Editavel no ecra Config (Salvar/Carregar).
//     A senha fica em texto simples no cartao.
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
// CONEXAO SEGURA (TLS 1.3 de tls.S, por baixo de mail_q_*
// e mail_pump; as maquinas de estado nao mudam):
//   - envio porta 465: TLS desde o inicio (SMTPS);
//     porta 587: STARTTLS obrigatorio antes de AUTH/dados;
//   - receber porta 993: IMAPS; 143: IMAP com STARTTLS
//     obrigatorio antes do LOGIN; 995: POP3S;
//   - outras portas (25/110/2525...): texto simples, como
//     antes, para servidor local/de teste.
//   Se a porta segura nao conseguir TLS (ou o servidor nao
//   oferecer STARTTLS), a sessao termina com erro claro:
//   nunca cai para texto simples nem envia a senha. Erro de
//   certificado (validade/nome/confianca) tem mensagem
//   propria. AUTH LOGIN/PLAIN so dentro de TLS. Sem OAuth2:
//   provedores que o exigem precisam de senha de aplicativo
//   quando o provedor a oferece.
//   Externos de tls.S: tls_connect(ip,porta,nome,len),
//   tls_send/tls_recv/tls_close, tls_last_error,
//   tls_last_x509_error (detalhe do certificado) e
//   tls_upgrade(nome,len) para STARTTLS sobre o TCP ja
//   ligado (mesmo handshake/verificacao; 0 ok, <0 erro com
//   os mesmos codigos de tls_last_error). tls_connect/
//   tls_upgrade sao bloqueantes (handshake); o resto da
//   sessao continua por tick, sem bloquear. Antes de cada
//   connect/upgrade chama-se tls_set_alpn("", 0): e-mail
//   nao oferece ALPN (http/1.1 podia ser recusado); o
//   https repoe "http/1.1" antes do seu connect.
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
.equ MAIL_SESS_IMAP, 4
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
// constantes do motor rico (definidas tambem junto ao motor)
.equ MAIL_FOLDER_INBOX, 0
.equ MAIL_FOLDER_SENT, 1
.equ MAIL_FOLDER_DRAFTS, 2
.equ MAIL_FOLDER_TRASH, 3
.equ MAIL_MODE_PICKER, 4
.equ MAIL_RAW_MAX, 262144
.equ MAIL_TEXT_MAX, 65536
.equ MAIL_HTML_MAX, 131072
.equ MAIL_ATT_MAX, 16
.equ MAIL_ATT_STRIDE, 288
.equ MAIL_ATT_POOL_MAX, 524288
.equ MAIL_CMP_ATT_MAX, 8
.equ MAIL_CMP_ATT_STRIDE, 256
.equ MAIL_CMP_ATT_EACH, 131072
.equ MAIL_DB_MAX, 1048576
.equ MAIL_DB_MAX_MSGS, 128
.equ MAIL_DB_IDX_STRIDE, 320
.equ MAIL_BUILD_MAX, 1048576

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
    adrp    x0, mail_status_buf
    add     x0, x0, :lo12:mail_status_buf
    mov     w2, #96
    bl      mail_strcpy
    adrp    x0, mail_dirty
    add     x0, x0, :lo12:mail_dirty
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
    adrp    x0, mail_status_buf
    add     x0, x0, :lo12:mail_status_buf
    bl      mail_strlen
    adrp    x19, mail_status_buf
    add     x19, x19, :lo12:mail_status_buf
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
    adrp    x2, mail_outq_len
    add     x2, x2, :lo12:mail_outq_len
    ldr     w3, [x2]
    mov     w4, #8192
    sub     w4, w4, w3
    cmp     w1, w4
    b.le    1f
    mov     w1, w4
1:  cmp     w1, #0
    b.le    3f
    adrp    x2, mail_outq
    add     x2, x2, :lo12:mail_outq
    add     x2, x2, w3, uxtw
    mov     w4, #0
2:  cmp     w4, w1
    b.ge    4f
    ldrb    w5, [x0, x4]
    strb    w5, [x2, x4]
    add     w4, w4, #1
    b       2b
4:  adrp    x2, mail_outq_len
    add     x2, x2, :lo12:mail_outq_len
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

// mail_q_flush: tenta escoar a fila p/ o TCP ou TLS
mail_q_flush:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    // sessao terminada a meio do tick: a fila e da sessao
    // anterior (pode ter senha); descartar, nunca escoar
    // pela camada errada
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, mail_outq_len
    add     x0, x0, :lo12:mail_outq_len
    str     wzr, [x0]
    b       9f
1:  adrp    x0, mail_outq_len
    add     x0, x0, :lo12:mail_outq_len
    ldr     w19, [x0]
    cbz     w19, 9f
    adrp    x0, mail_outq
    add     x0, x0, :lo12:mail_outq
    mov     w1, w19
    adrp    x2, mail_tls_active
    add     x2, x2, :lo12:mail_tls_active
    ldr     w2, [x2]
    cbz     w2, 1f
    bl      tls_send
    cmp     w0, #0
    b.ge    2f
    adrp    x0, mail_tls_io_err
    add     x0, x0, :lo12:mail_tls_io_err
    mov     w1, #1
    str     w1, [x0]                  // tick termina a sessao
    b       9f
1:  bl      tcp_send
2:  cbz     w0, 9f
    mov     w20, w0                   // enviados
    sub     w19, w19, w20
    adrp    x0, mail_outq_len
    add     x0, x0, :lo12:mail_outq_len
    str     w19, [x0]
    cbz     w19, 3f
    adrp    x0, mail_outq
    add     x0, x0, :lo12:mail_outq
    add     x1, x0, w20, uxtw
    mov     w2, w19
    bl      net_memcpy                // sobreposto p/ a frente
3:  // apagar os bytes ja enviados (podem ter a senha)
    adrp    x0, mail_outq
    add     x0, x0, :lo12:mail_outq
    add     x0, x0, w19, uxtw
    mov     w1, #0
    mov     w2, w20
    bl      net_memset
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- configuracao mail.cfg ----------
// campos: 0 smtp_ip 1 smtp_port 2 pop_ip 3 pop_port
//         4 user 5 pass 6 from 7 chat_ip 8 chat_port 9 nick
// mail_cfg_field: w0=indice -> x0=ptr (64 bytes)
mail_cfg_field:
    adrp    x1, mail_cfg_fields
    add     x1, x1, :lo12:mail_cfg_fields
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
    adrp    x1, mail_str_25
    add     x1, x1, :lo12:mail_str_25
    mov     w2, #64
    bl      mail_strcpy
    mov     w0, #3
    bl      mail_cfg_field
    adrp    x1, mail_str_110
    add     x1, x1, :lo12:mail_str_110
    mov     w2, #64
    bl      mail_strcpy
    mov     w0, #8
    bl      mail_cfg_field
    adrp    x1, mail_str_7777
    add     x1, x1, :lo12:mail_str_7777
    mov     w2, #64
    bl      mail_strcpy
    mov     w0, #9
    bl      mail_cfg_field
    adrp    x1, mail_str_pios
    add     x1, x1, :lo12:mail_str_pios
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
    adrp    x0, mail_str_cfgname
    add     x0, x0, :lo12:mail_str_cfgname
    adrp    x1, mail_cfg_file_buf
    add     x1, x1, :lo12:mail_cfg_file_buf
    mov     w2, #1023
    bl      fs_read_file
    cmp     w0, #0
    b.le    mail_cfg_load_none
    adrp    x20, mail_cfg_file_buf
    add     x20, x20, :lo12:mail_cfg_file_buf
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
    adrp    x0, mail_cfg_keys
    add     x0, x0, :lo12:mail_cfg_keys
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
    adrp    x0, mail_str_cfg_loaded
    add     x0, x0, :lo12:mail_str_cfg_loaded
    bl      mail_set_status
    b       mail_cfg_load_ret
mail_cfg_load_none:
    adrp    x0, mail_str_cfg_none
    add     x0, x0, :lo12:mail_str_cfg_none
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
    adrp    x19, mail_cfg_file_buf
    add     x19, x19, :lo12:mail_cfg_file_buf
    mov     w20, #0                   // comprimento
    mov     w21, #0                   // campo
1:  cmp     w21, #MAIL_CFG_FIELDS
    b.ge    4f
    adrp    x0, mail_cfg_keys
    add     x0, x0, :lo12:mail_cfg_keys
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
4:  adrp    x0, mail_str_cfgname
    add     x0, x0, :lo12:mail_str_cfgname
    mov     x1, x19
    mov     w2, w20
    bl      fs_write_file
    cbnz    w0, 5f
    adrp    x0, mail_str_cfg_saved
    add     x0, x0, :lo12:mail_str_cfg_saved
    bl      mail_set_status
    mov     w0, #0
    b       6f
5:  adrp    x0, mail_str_cfg_save_err
    add     x0, x0, :lo12:mail_str_cfg_save_err
    bl      mail_set_status
    mov     w0, #1
6:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_ensure_init: carrega config uma vez
mail_ensure_init:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, mail_inited
    add     x0, x0, :lo12:mail_inited
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, mail_inited
    add     x0, x0, :lo12:mail_inited
    mov     w1, #1
    str     w1, [x0]
    bl      mail_cfg_load
    bl      mail_db_open
    adrp    x0, mail_db_n
    add     x0, x0, :lo12:mail_db_n
    ldr     w0, [x0]
    cbnz    w0, 1f
    bl      mail_db_import_scan
1:  ldp     x29, x30, [sp], #16
    ret

// ---------- sessoes POP3/SMTP/chat ----------
// mail_sess_deadline_arm: prazo = agora + 10 s
mail_sess_arm:
    stp     x29, x30, [sp, #-16]!
    bl      net_now_ms
    movz    x1, #10000
    add     x0, x0, x1
    adrp    x1, mail_sess_deadline
    add     x1, x1, :lo12:mail_sess_deadline
    str     x0, [x1]
    ldp     x29, x30, [sp], #16
    ret

// mail_sess_fail: x0=mensagem; fecha sessao e TCP
mail_sess_fail:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_CHAT
    b.ne    1f
    mov     x0, x19
    bl      mail_chat_add_line
1:  mov     x0, x19
    bl      mail_set_status
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    str     wzr, [x0]
    adrp    x0, mail_outq_len
    add     x0, x0, :lo12:mail_outq_len
    str     wzr, [x0]
    adrp    x0, mail_send_active
    add     x0, x0, :lo12:mail_send_active
    str     wzr, [x0]
    bl      mail_abort_conn
    bl      mail_tls_reset
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_sess_fail_keep_status: termina a sessao mantendo a
// mensagem de estado atual (x0 ignorado)
mail_sess_fail_keep_status:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    str     wzr, [x0]
    adrp    x0, mail_outq_len
    add     x0, x0, :lo12:mail_outq_len
    str     wzr, [x0]
    adrp    x0, mail_send_active
    add     x0, x0, :lo12:mail_send_active
    str     wzr, [x0]
    bl      mail_abort_conn
    adrp    x0, mail_dirty
    add     x0, x0, :lo12:mail_dirty
    mov     w1, #1
    str     w1, [x0]
    ldp     x19, x30, [sp], #16
    ret

// mail_tls_reset: limpa flags da conexao segura
mail_tls_reset:
    adrp    x0, mail_tls_active
    add     x0, x0, :lo12:mail_tls_active
    str     wzr, [x0]
    adrp    x0, mail_tls_pending
    add     x0, x0, :lo12:mail_tls_pending
    str     wzr, [x0]
    adrp    x0, mail_tls_io_err
    add     x0, x0, :lo12:mail_tls_io_err
    str     wzr, [x0]
    adrp    x0, mail_tls_upgraded
    add     x0, x0, :lo12:mail_tls_upgraded
    str     wzr, [x0]
    ret

// mail_close_conn / mail_abort_conn: TLS fecha tambem o
// TCP por baixo; sem TLS e o fecho TCP de sempre
mail_close_conn:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, mail_tls_active
    add     x0, x0, :lo12:mail_tls_active
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      tls_close
    b       2f
1:  bl      tcp_close
2:  bl      mail_tls_reset
    ldp     x29, x30, [sp], #16
    ret
mail_abort_conn:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, mail_tls_active
    add     x0, x0, :lo12:mail_tls_active
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      tls_close
    b       2f
1:  bl      tcp_abort
2:  bl      mail_tls_reset
    ldp     x29, x30, [sp], #16
    ret

// mail_tls_error_msg: w0=codigo tls -> x0=mensagem clara
// (codigos de tls.S; detalhe de certificado de
// tls_x509.S via tls_last_x509_error)
mail_tls_error_msg:
    stp     x19, x30, [sp, #-16]!
    cmp     w0, #-8
    b.eq    mail_tls_msg_cert
    cmp     w0, #-9
    b.eq    3f                        // CertificateVerify
    cmp     w0, #-5
    b.eq    8f                        // sem relogio/NTP
    cmp     w0, #-2
    b.eq    4f                        // TCP
    cmp     w0, #-3
    b.eq    6f                        // prazo
    cmp     w0, #-15
    b.eq    9f                        // servidor invalido
    adrp    x0, mail_str_tls_fail
    add     x0, x0, :lo12:mail_str_tls_fail
    b       mail_tls_msg_ret
mail_tls_msg_cert:
    bl      tls_last_x509_error
    cmp     w0, #-3
    b.eq    1f
    cmp     w0, #-4
    b.eq    1f
    cmp     w0, #-5
    b.eq    2f
3:  adrp    x0, mail_str_cert_confianca
    add     x0, x0, :lo12:mail_str_cert_confianca
    b       mail_tls_msg_ret
1:  adrp    x0, mail_str_cert_validade
    add     x0, x0, :lo12:mail_str_cert_validade
    b       mail_tls_msg_ret
2:  adrp    x0, mail_str_cert_nome
    add     x0, x0, :lo12:mail_str_cert_nome
    b       mail_tls_msg_ret
4:  adrp    x0, mail_str_conn_refused
    add     x0, x0, :lo12:mail_str_conn_refused
    b       mail_tls_msg_ret
6:  adrp    x0, mail_str_conn_timeout
    add     x0, x0, :lo12:mail_str_conn_timeout
    b       mail_tls_msg_ret
8:  adrp    x0, mail_str_clock_fail
    add     x0, x0, :lo12:mail_str_clock_fail
    b       mail_tls_msg_ret
9:  adrp    x0, mail_str_cfg_bad_host
    add     x0, x0, :lo12:mail_str_cfg_bad_host
mail_tls_msg_ret:
    ldp     x19, x30, [sp], #16
    ret

// mail_tls_fail_status: w0=retorno tls (<0); poe o estado
// com a mensagem certa (consulta tls_last_error)
mail_tls_fail_status:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      tls_last_error
    cbnz    w0, 1f
    mov     w0, w19
1:  bl      mail_tls_error_msg
    bl      mail_set_status
    ldp     x19, x30, [sp], #16
    ret

// mail_tls_no_alpn: e-mail nao oferece ALPN (nada de
// http/1.1, que servidores de e-mail podem recusar).
// Chamado antes de cada tls_connect/tls_upgrade do e-mail;
// o https (.pia) repoe "http/1.1" antes do seu connect.
mail_tls_no_alpn:
    adrp    x0, mail_str_empty
    add     x0, x0, :lo12:mail_str_empty
    mov     x1, #0
    b       tls_set_alpn        // cauda: w0=0

// mail_tls_upgrade_now: STARTTLS sobre o TCP ja ligado.
// Escoa a fila em texto simples primeiro, recusa se houver
// bytes simples por ler (nao sao ServerHello) e faz o
// handshake com verificacao. -> w0=0 ok (TLS ativo),
// 1 falhou (estado ja posto; chamador termina a sessao)
mail_tls_upgrade_now:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, mail_str_tls_connecting
    add     x0, x0, :lo12:mail_str_tls_connecting
    bl      mail_set_status
1:  bl      mail_q_flush
    adrp    x0, mail_outq_len
    add     x0, x0, :lo12:mail_outq_len
    ldr     w0, [x0]
    cbz     w0, 2f
    bl      net_poll
    bl      net_now_ms
    adrp    x1, mail_sess_deadline
    add     x1, x1, :lo12:mail_sess_deadline
    ldr     x1, [x1]
    cmp     x0, x1
    b.lt    1b
    adrp    x0, mail_str_conn_timeout
    add     x0, x0, :lo12:mail_str_conn_timeout
    bl      mail_set_status
    mov     w0, #1
    b       9f
2:  adrp    x0, mail_rx_len
    add     x0, x0, :lo12:mail_rx_len
    ldr     w0, [x0]
    cbnz    w0, 3f
    adrp    x0, tcp_rx_count
    add     x0, x0, :lo12:tcp_rx_count
    ldr     w0, [x0]
    cbz     w0, 4f
3:  adrp    x0, mail_str_tls_fail
    add     x0, x0, :lo12:mail_str_tls_fail
    bl      mail_set_status
    mov     w0, #1
    b       9f
4:  bl      mail_tls_no_alpn
    adrp    x0, mail_sess_host
    add     x0, x0, :lo12:mail_sess_host
    bl      mail_strlen
    mov     w1, w0
    adrp    x0, mail_sess_host
    add     x0, x0, :lo12:mail_sess_host
    bl      tls_upgrade
    cbz     w0, 5f
    bl      mail_tls_fail_status
    mov     w0, #1
    b       9f
5:  adrp    x0, mail_tls_active
    add     x0, x0, :lo12:mail_tls_active
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, mail_tls_pending
    add     x0, x0, :lo12:mail_tls_pending
    str     wzr, [x0]
    adrp    x0, mail_tls_upgraded
    add     x0, x0, :lo12:mail_tls_upgraded
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, mail_rx_len
    add     x0, x0, :lo12:mail_rx_len
    str     wzr, [x0]
    bl      mail_sess_arm
    mov     w0, #0
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_q_dec: w0=numero decimal sem sinal p/ a fila
mail_q_dec:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    sub     sp, sp, #16
    mov     x19, sp
    add     x19, x19, #15
    strb    wzr, [x19]
    cbnz    w0, 1f
    sub     x19, x19, #1
    mov     w1, #'0'
    strb    w1, [x19]
    b       3f
1:  cbz     w0, 3f
    mov     w1, #10
    udiv    w2, w0, w1
    msub    w3, w2, w1, w0
    add     w3, w3, #'0'
    sub     x19, x19, #1
    strb    w3, [x19]
    mov     w0, w2
    b       1b
3:  mov     x0, x19
    bl      mail_q_str
    add     sp, sp, #16
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_q_b64: x0=ptr w1=len -> base64 p/ a fila (AUTH)
mail_q_b64:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    adrp    x21, mail_auth_buf
    add     x21, x21, :lo12:mail_auth_buf
    mov     w22, #0                   // lidos
    mov     w23, #0                   // escritos
1:  cmp     w22, w20
    b.ge    8f
    sub     w0, w20, w22
    cmp     w0, #3
    b.le    2f
    mov     w0, #3
2:  str     w0, [sp, #48]             // n do grupo
    ldrb    w1, [x19, x22]
    lsl     w1, w1, #16
    cmp     w0, #2
    b.lt    3f
    add     w2, w22, #1
    ldrb    w2, [x19, x2]
    lsl     w2, w2, #8
    orr     w1, w1, w2
3:  cmp     w0, #3
    b.lt    4f
    add     w2, w22, #2
    ldrb    w2, [x19, x2]
    orr     w1, w1, w2
4:  str     w1, [sp, #52]             // grupo de 24 bits
    mov     w0, #0
    str     w0, [sp, #56]             // i 0..3
5:  ldr     w0, [sp, #56]
    cmp     w0, #4
    b.ge    7f
    ldr     w1, [sp, #48]
    add     w1, w1, #1
    cmp     w0, w1
    b.lt    6f
    mov     w1, #'='
    strb    w1, [x21, x23]
    b       10f
6:  mov     w2, #18
    mov     w3, #6
    mul     w3, w0, w3
    sub     w2, w2, w3
    ldr     w1, [sp, #52]
    lsr     w1, w1, w2
    and     w1, w1, #63
    adrp    x0, mail_b64_alphabet
    add     x0, x0, :lo12:mail_b64_alphabet
    ldrb    w1, [x0, x1]
    strb    w1, [x21, x23]
10: add     w23, w23, #1
    ldr     w0, [sp, #56]
    add     w0, w0, #1
    str     w0, [sp, #56]
    b       5b
7:  ldr     w0, [sp, #48]
    add     w22, w22, w0
    b       1b
8:  mov     x0, x21
    mov     w1, w23
    bl      mail_q_mem
    // apagar a copia codificada da senha
    mov     x0, x21
    mov     w1, #0
    mov     w2, #256
    bl      mail_memset
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mail_cfg_ip_port: w0=campo servidor w1=campo porta
// -> w0=0 ok (mail_sess_host/ip/porta prontos)
//    1 configuracao invalida  2 nome nao resolvido (DNS)
//    3 sem rede/IP
// O servidor pode ser nome (imap.exemplo.com) ou IP; o
// nome fica em mail_sess_host para SNI/verificacao.
mail_cfg_ip_port:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    mov     w0, w19
    bl      mail_cfg_field
    mov     x1, x0
    adrp    x0, mail_sess_host
    add     x0, x0, :lo12:mail_sess_host
    mov     w2, #64
    bl      mail_strcpy
    adrp    x0, mail_sess_host
    add     x0, x0, :lo12:mail_sess_host
    ldrb    w1, [x0]
    cbz     w1, 9f
    // sem espacos/controlos no servidor
    mov     w2, #0
1:  ldrb    w1, [x0, x2]
    cbz     w1, 2f
    cmp     w1, #0x20
    b.le    9f
    cmp     w1, #0x7f
    b.eq    9f
    add     w2, w2, #1
    b       1b
2:  mov     w0, w20
    bl      mail_cfg_field
    bl      net_parse_dec
    cbz     w2, 9f
    cmp     w0, #0
    b.le    9f
    movz    w1, #65535
    cmp     w0, w1
    b.gt    9f
    adrp    x1, mail_sess_port
    add     x1, x1, :lo12:mail_sess_port
    str     w0, [x1]
    adrp    x0, mail_sess_host
    add     x0, x0, :lo12:mail_sess_host
    adrp    x1, mail_sess_ip
    add     x1, x1, :lo12:mail_sess_ip
    bl      net_resolve               // IP literal ou DNS
    cbz     w0, 8f
    cmp     w0, #2
    b.eq    7f
    cmp     w0, #1
    b.eq    9f
    mov     w0, #2
    b       6f
7:  mov     w0, #3
    b       6f
8:  mov     w0, #0
    b       6f
9:  mov     w0, #1
6:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_cfg_fail_status: w0=codigo de mail_cfg_ip_port,
// x1=mensagem de configuracao incompleta
mail_cfg_fail_status:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x1
    cmp     w0, #2
    b.eq    1f
    cmp     w0, #3
    b.eq    2f
    mov     x0, x19
    b       3f
1:  adrp    x0, mail_str_dns_fail
    add     x0, x0, :lo12:mail_str_dns_fail
    b       3f
2:  adrp    x0, mail_str_no_net
    add     x0, x0, :lo12:mail_str_no_net
3:  bl      mail_set_status
    ldp     x19, x30, [sp], #16
    ret

// mail_sess_begin: w0=sessao; liga p/ mail_sess_ip:porta
// Modo seguro decidido pela porta (ver cabecalho): TLS
// imediato (465/993/995) liga ja com tls_connect e entra
// no passo 1 (saudacao); STARTTLS (587/143) liga em texto
// simples com mail_tls_pending=1 e a maquina de estado
// faz o upgrade antes de senha/dados; resto texto simples.
// -> w0=0 a ligar/ligado, 1 erro (estado ja posto)
mail_sess_begin:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x0, mail_outq_len
    add     x0, x0, :lo12:mail_outq_len
    str     wzr, [x0]
    adrp    x0, mail_rx_len
    add     x0, x0, :lo12:mail_rx_len
    str     wzr, [x0]
    adrp    x0, mail_rx_raw
    add     x0, x0, :lo12:mail_rx_raw
    str     wzr, [x0]
    adrp    x0, mail_send_active
    add     x0, x0, :lo12:mail_send_active
    str     wzr, [x0]
    adrp    x0, mail_imap_literal
    add     x0, x0, :lo12:mail_imap_literal
    str     wzr, [x0]
    adrp    x0, mail_smtp_cap_starttls
    add     x0, x0, :lo12:mail_smtp_cap_starttls
    str     wzr, [x0]
    adrp    x0, mail_smtp_cap_auth
    add     x0, x0, :lo12:mail_smtp_cap_auth
    str     wzr, [x0]
    bl      mail_tls_reset
    // decidir modo: w20=0 simples 1 TLS ja 2 STARTTLS
    mov     w20, #0
    adrp    x0, mail_sess_port
    add     x0, x0, :lo12:mail_sess_port
    ldr     w0, [x0]
    cmp     w19, #MAIL_SESS_SMTP
    b.ne    1f
    cmp     w0, #465
    b.eq    mail_begin_tls
    cmp     w0, #587
    b.ne    mail_begin_tcp
    mov     w20, #2
    b       mail_begin_tcp
1:  cmp     w19, #MAIL_SESS_IMAP
    b.ne    2f
    cmp     w0, #993
    b.eq    mail_begin_tls
    cmp     w0, #143
    b.ne    mail_begin_tcp
    mov     w20, #2
    b       mail_begin_tcp
2:  cmp     w19, #MAIL_SESS_POP
    b.ne    mail_begin_tcp
    cmp     w0, #995
    b.ne    mail_begin_tcp
mail_begin_tls:
    bl      bnet_close
    mov     w20, #1
    adrp    x0, mail_str_tls_connecting
    add     x0, x0, :lo12:mail_str_tls_connecting
    bl      mail_set_status
    bl      mail_tls_no_alpn
    adrp    x0, mail_sess_host
    add     x0, x0, :lo12:mail_sess_host
    bl      mail_strlen
    mov     x3, x0
    adrp    x0, mail_sess_ip
    add     x0, x0, :lo12:mail_sess_ip
    adrp    x1, mail_sess_port
    add     x1, x1, :lo12:mail_sess_port
    ldr     w1, [x1]
    adrp    x2, mail_sess_host
    add     x2, x2, :lo12:mail_sess_host
    bl      tls_connect
    cbz     w0, mail_begin_tls_ok
    bl      mail_tls_fail_status      // certificado etc.
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    str     wzr, [x0]
    mov     w0, #1
    b       9f
mail_begin_tls_ok:
    adrp    x0, mail_tls_active
    add     x0, x0, :lo12:mail_tls_active
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    str     w19, [x0]
    adrp    x0, mail_sess_step
    add     x0, x0, :lo12:mail_sess_step
    mov     w1, #1                    // a espera da saudacao
    str     w1, [x0]
    bl      mail_sess_arm
    adrp    x0, mail_str_tls_connected
    add     x0, x0, :lo12:mail_str_tls_connected
    bl      mail_set_status
    mov     w0, #0
    b       9f
mail_begin_tcp:
    bl      bnet_close
    cmp     w20, #2
    b.ne    1f
    adrp    x0, mail_tls_pending
    add     x0, x0, :lo12:mail_tls_pending
    mov     w1, #1
    str     w1, [x0]
1:  adrp    x0, mail_sess_ip
    add     x0, x0, :lo12:mail_sess_ip
    adrp    x1, mail_sess_port
    add     x1, x1, :lo12:mail_sess_port
    ldr     w1, [x1]
    bl      tcp_connect
    cmp     w0, #1
    b.ne    1f
    // ligacao anterior ainda a fechar (FIN_WAIT): abortar e
    // tentar outra vez, senao trocar chat<->email falha
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    3f
    bl      tcp_abort
    adrp    x0, mail_sess_ip
    add     x0, x0, :lo12:mail_sess_ip
    adrp    x1, mail_sess_port
    add     x1, x1, :lo12:mail_sess_port
    ldr     w1, [x1]
    bl      tcp_connect
1:  cmp     w0, #2
    b.eq    2f
    cbnz    w0, 3f
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    str     w19, [x0]
    adrp    x0, mail_sess_step
    add     x0, x0, :lo12:mail_sess_step
    str     wzr, [x0]                 // passo 0 = a ligar
    bl      mail_sess_arm
    adrp    x0, mail_str_connecting
    add     x0, x0, :lo12:mail_str_connecting
    bl      mail_set_status
    mov     w0, #0
    b       9f
2:  bl      mail_tls_reset
    adrp    x0, mail_str_no_net
    add     x0, x0, :lo12:mail_str_no_net
    bl      mail_set_status
    mov     w0, #1
    b       9f
3:  bl      mail_tls_reset
    adrp    x0, mail_str_busy
    add     x0, x0, :lo12:mail_str_busy
    bl      mail_set_status
    mov     w0, #1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_start_pop: botao Receber (POP3 ou IMAP pela porta:
// 993/143 = IMAP seguro, 995 = POP3 seguro, resto POP3)
mail_start_pop:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_POP
    b.eq    9f
    cmp     w0, #MAIL_SESS_IMAP
    b.eq    9f
    cmp     w0, #MAIL_SESS_SMTP
    b.eq    8f
    cmp     w0, #MAIL_SESS_CHAT
    b.ne    1f
    bl      mail_chat_disconnect      // uma ligacao de cada vez
1:  mov     w0, #2                    // servidor de entrada
    mov     w1, #3                    // porta de entrada
    bl      mail_cfg_ip_port
    cbnz    w0, 7f
    mov     w0, #4                    // user
    bl      mail_cfg_field
    ldrb    w0, [x0]
    cbz     w0, 6f
    adrp    x0, mail_sess_port
    add     x0, x0, :lo12:mail_sess_port
    ldr     w0, [x0]
    cmp     w0, #993
    b.eq    5f
    cmp     w0, #143
    b.ne    4f
5:  mov     w0, #MAIL_SESS_IMAP
    bl      mail_sess_begin
    b       9f
4:  mov     w0, #MAIL_SESS_POP
    bl      mail_sess_begin
    b       9f
6:  adrp    x0, mail_str_cfg_bad_pop
    add     x0, x0, :lo12:mail_str_cfg_bad_pop
    bl      mail_set_status
    b       9f
7:  adrp    x1, mail_str_cfg_bad_pop
    add     x1, x1, :lo12:mail_str_cfg_bad_pop
    bl      mail_cfg_fail_status
    b       9f
8:  adrp    x0, mail_str_busy
    add     x0, x0, :lo12:mail_str_busy
    bl      mail_set_status
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_start_smtp: botao Enviar (composicao valida)
mail_start_smtp:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_SMTP
    b.eq    9f
    cmp     w0, #MAIL_SESS_POP
    b.eq    8f
    cmp     w0, #MAIL_SESS_IMAP
    b.eq    8f
    cmp     w0, #MAIL_SESS_CHAT
    b.ne    1f
    bl      mail_chat_disconnect
1:  adrp    x0, mail_cmp_to
    add     x0, x0, :lo12:mail_cmp_to
    ldrb    w0, [x0]
    cbz    w0, 6f
    mov     w0, #0                    // smtp_ip
    mov     w1, #1                    // smtp_port
    bl      mail_cfg_ip_port
    cbnz    w0, 5f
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
6:  adrp    x0, mail_str_no_to
    add     x0, x0, :lo12:mail_str_no_to
    bl      mail_set_status
    b       9f
5:  adrp    x1, mail_str_cfg_bad_smtp
    add     x1, x1, :lo12:mail_str_cfg_bad_smtp
    bl      mail_cfg_fail_status
    b       9f
7:  adrp    x0, mail_str_cfg_bad_smtp
    add     x0, x0, :lo12:mail_str_cfg_bad_smtp
    bl      mail_set_status
    b       9f
8:  adrp    x0, mail_str_busy
    add     x0, x0, :lo12:mail_str_busy
    bl      mail_set_status
    ldr     x30, [sp, #16]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_chat_disconnect: fecha chat com aviso no historico
mail_chat_disconnect:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_CHAT
    b.ne    1f
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    str     wzr, [x0]
    adrp    x0, mail_outq_len
    add     x0, x0, :lo12:mail_outq_len
    str     wzr, [x0]
    bl      mail_close_conn
    adrp    x0, mail_str_chat_off
    add     x0, x0, :lo12:mail_str_chat_off
    bl      mail_chat_add_line
    adrp    x0, mail_str_chat_off
    add     x0, x0, :lo12:mail_str_chat_off
    bl      mail_set_status
1:  ldp     x29, x30, [sp], #16
    ret

// mail_start_chat: botao Ligar
mail_start_chat:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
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
    adrp    x0, mail_str_chat_fail
    add     x0, x0, :lo12:mail_str_chat_fail
    bl      mail_chat_add_line
    b       9f
7:  adrp    x1, mail_str_cfg_bad_chat
    add     x1, x1, :lo12:mail_str_cfg_bad_chat
    bl      mail_cfg_fail_status
    adrp    x0, mail_status_buf
    add     x0, x0, :lo12:mail_status_buf
    bl      mail_chat_add_line
    b       9f
8:  adrp    x0, mail_str_busy_email
    add     x0, x0, :lo12:mail_str_busy_email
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
    adrp    x0, mail_chat_count
    add     x0, x0, :lo12:mail_chat_count
    ldr     w20, [x0]
    cmp     w20, #24
    b.lt    1f
    // cheio: deslocar tudo uma linha p/ cima
    adrp    x0, mail_chat_hist
    add     x0, x0, :lo12:mail_chat_hist
    add     x1, x0, #100
    mov     w2, #(23 * 100)
    bl      net_memcpy
    mov     w20, #23
1:  adrp    x0, mail_chat_hist
    add     x0, x0, :lo12:mail_chat_hist
    mov     w1, #100
    mul     w1, w20, w1
    add     x0, x0, w1, uxtw
    mov     x1, x19
    mov     w2, #100
    bl      mail_strcpy
    add     w20, w20, #1
    adrp    x0, mail_chat_count
    add     x0, x0, :lo12:mail_chat_count
    str     w20, [x0]
    adrp    x0, mail_dirty
    add     x0, x0, :lo12:mail_dirty
    mov     w1, #1
    str     w1, [x0]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- rececao por linhas ----------
// mail_pump: le do TCP/TLS, junta linhas completas e
// despacha para mail_on_line. mail_rx_raw_line = bytes
// crus da linha (com CR/LF), p/ o literal IMAP contar.
// Devolve w0=bytes lidos neste tick.
mail_pump:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w21, #0                   // total lido
1:  adrp    x0, mail_rx_tmp
    add     x0, x0, :lo12:mail_rx_tmp
    mov     w1, #256
    adrp    x2, mail_tls_active
    add     x2, x2, :lo12:mail_tls_active
    ldr     w2, [x2]
    cbz     w2, mail_pump_tcp
    bl      tls_recv                  // 0 nenhum, -1 fechado/erro
    cmp     w0, #0
    b.gt    mail_pump_got
    b.eq    9f
    bl      tls_last_error
    cbnz    w0, mail_pump_tls_err     // truncado/erro, nao EOF
    adrp    x0, tcp_eof
    add     x0, x0, :lo12:tcp_eof              // fecho limpo do TLS
    mov     w1, #1
    str     w1, [x0]
    b       9f
mail_pump_tls_err:
    adrp    x0, mail_tls_io_err
    add     x0, x0, :lo12:mail_tls_io_err
    mov     w1, #1
    str     w1, [x0]
    b       9f
mail_pump_tcp:
    bl      tcp_recv
    cbz     w0, 9f
mail_pump_got:
    add     w21, w21, w0
    mov     w19, w0                   // bytes no tmp
    mov     w20, #0                   // i
2:  cmp     w20, w19
    b.ge    1b
    adrp    x0, mail_rx_tmp
    add     x0, x0, :lo12:mail_rx_tmp
    ldrb    w1, [x0, x20]
    add     w20, w20, #1
    adrp    x0, mail_rx_raw
    add     x0, x0, :lo12:mail_rx_raw
    ldr     w2, [x0]
    add     w2, w2, #1
    str     w2, [x0]
    cmp     w1, #'\n'
    b.eq    3f
    cmp     w1, #'\r'
    b.eq    2b
    adrp    x0, mail_rx_len
    add     x0, x0, :lo12:mail_rx_len
    ldr     w2, [x0]
    movz    w3, #8191
    cmp     w2, w3
    b.ge    2b                        // linha longa: truncar
    adrp    x3, mail_rx_line
    add     x3, x3, :lo12:mail_rx_line
    strb    w1, [x3, x2]
    add     w2, w2, #1
    str     w2, [x0]
    b       2b
3:  // linha completa
    adrp    x0, mail_rx_len
    add     x0, x0, :lo12:mail_rx_len
    ldr     w2, [x0]
    adrp    x3, mail_rx_line
    add     x3, x3, :lo12:mail_rx_line
    strb    wzr, [x3, x2]
    str     wzr, [x0]
    adrp    x0, mail_rx_raw
    add     x0, x0, :lo12:mail_rx_raw
    ldr     w2, [x0]
    adrp    x3, mail_rx_raw_line
    add     x3, x3, :lo12:mail_rx_raw_line
    str     w2, [x3]
    str     wzr, [x0]
    str     w19, [sp, #40]
    str     w20, [sp, #44]
    bl      mail_sess_arm             // progresso: novo prazo
    adrp    x0, mail_rx_line
    add     x0, x0, :lo12:mail_rx_line
    bl      mail_on_line
    ldr     w19, [sp, #40]
    ldr     w20, [sp, #44]
    // STARTTLS a meio do tmp: o resto seria texto simples
    // ja lido do TCP; nao e dados TLS, parar aqui
    adrp    x0, mail_tls_upgraded
    add     x0, x0, :lo12:mail_tls_upgraded
    ldr     w1, [x0]
    cbz     w1, 4f
    str     wzr, [x0]
    b       9f
4:  // sessao pode ter terminado a meio do tmp: parar
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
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
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_POP
    b.ne    1f
    bl      mail_pop_line
    b       9f
1:  cmp     w0, #MAIL_SESS_SMTP
    b.ne    2f
    bl      mail_smtp_line
    b       9f
2:  cmp     w0, #MAIL_SESS_IMAP
    b.ne    3f
    bl      mail_imap_line
    b       9f
3:  cmp     w0, #MAIL_SESS_CHAT
    b.ne    9f
    mov     x0, x19
    bl      mail_chat_add_line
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
    adrp    x19, mail_rx_line
    add     x19, x19, :lo12:mail_rx_line
    adrp    x0, mail_sess_step
    add     x0, x0, :lo12:mail_sess_step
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
    adrp    x0, mail_str_pop_user
    add     x0, x0, :lo12:mail_str_pop_user
    bl      mail_q_str
    mov     w0, #4
    bl      mail_cfg_field
    bl      mail_q_str
    adrp    x0, mail_str_crlf
    add     x0, x0, :lo12:mail_str_crlf
    bl      mail_q_str
    mov     w0, #2
    b       mail_pop_set_step
mail_pop_send_pass:
    adrp    x0, mail_str_pop_pass
    add     x0, x0, :lo12:mail_str_pop_pass
    bl      mail_q_str
    mov     w0, #5
    bl      mail_cfg_field
    bl      mail_q_str
    adrp    x0, mail_str_crlf
    add     x0, x0, :lo12:mail_str_crlf
    bl      mail_q_str
    mov     w0, #3
    b       mail_pop_set_step
mail_pop_send_stat:
    adrp    x0, mail_str_pop_stat
    add     x0, x0, :lo12:mail_str_pop_stat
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
    adrp    x1, mail_pop_total
    add     x1, x1, :lo12:mail_pop_total
    str     w0, [x1]
    adrp    x1, mail_pop_received
    add     x1, x1, :lo12:mail_pop_received
    str     wzr, [x1]
    adrp    x1, mail_pop_index
    add     x1, x1, :lo12:mail_pop_index
    mov     w0, #1
    str     w0, [x1]
    b       mail_pop_next_retr
mail_pop_next_retr:
    adrp    x0, mail_pop_index
    add     x0, x0, :lo12:mail_pop_index
    ldr     w0, [x0]
    adrp    x1, mail_pop_total
    add     x1, x1, :lo12:mail_pop_total
    ldr     w1, [x1]
    cmp     w0, w1
    b.gt    mail_pop_send_quit
    cmp     w0, #99
    b.gt    mail_pop_send_quit
    // "RETR <i>\r\n" (i 1..99)
    adrp    x0, mail_str_pop_retr
    add     x0, x0, :lo12:mail_str_pop_retr
    bl      mail_q_str
    adrp    x0, mail_pop_index
    add     x0, x0, :lo12:mail_pop_index
    ldr     w0, [x0]
    cmp     w0, #10
    b.lt    1f
    mov     w1, #10
    udiv    w2, w0, w1
    msub    w0, w2, w1, w0
    str     w0, [sp, #40]
    add     w0, w2, #'0'
    bl      mail_q_char
    ldr     w0, [sp, #40]
1:  add     w0, w0, #'0'
    bl      mail_q_char
    adrp    x0, mail_str_crlf
    add     x0, x0, :lo12:mail_str_crlf
    bl      mail_q_str
    adrp    x0, mail_str_receiving
    add     x0, x0, :lo12:mail_str_receiving
    adrp    x1, mail_pop_index
    add     x1, x1, :lo12:mail_pop_index
    ldr     w1, [x1]
    bl      mail_set_status_num
    mov     w0, #5
    b       mail_pop_set_step
mail_pop_retr_begin:
    adrp    x0, mail_pop_body_len
    add     x0, x0, :lo12:mail_pop_body_len
    str     wzr, [x0]
    mov     w0, #6
    b       mail_pop_set_step
mail_pop_body_line:
    ldrb    w0, [x19]
    cmp     w0, #'.'
    b.ne    mail_pop_body_content
    ldrb    w0, [x19, #1]
    cbz     w0, mail_pop_msg_done
mail_pop_body_content:
    // acumular mensagem crua completa (dot-unstuffing)
    mov     x20, x19
    ldrb    w0, [x20]
    cmp     w0, #'.'
    b.ne    1f
    add     x20, x20, #1
1:  mov     x0, x20
    bl      mail_strlen
    mov     w21, w0
    adrp    x0, mail_pop_body_len
    add     x0, x0, :lo12:mail_pop_body_len
    ldr     w22, [x0]
    mov     w0, #MAIL_RAW_MAX
    sub     w0, w0, w22
    sub     w0, w0, #2
    cmp     w21, w0
    b.le    2f
    mov     w21, w0
2:  cmp     w21, #0
    b.lt    mail_pop_ret
    adrp    x0, mail_raw_buf
    add     x0, x0, :lo12:mail_raw_buf
    add     x0, x0, w22, uxtw
    mov     x1, x20
    mov     w2, w21
    bl      mail_memcpy
    add     w22, w22, w21
    adrp    x0, mail_raw_buf
    add     x0, x0, :lo12:mail_raw_buf
    mov     w1, #13
    strb    w1, [x0, x22]
    add     w22, w22, #1
    mov     w1, #10
    strb    w1, [x0, x22]
    add     w22, w22, #1
    adrp    x0, mail_pop_body_len
    add     x0, x0, :lo12:mail_pop_body_len
    str     w22, [x0]
    b       mail_pop_ret
mail_pop_msg_done:
    mov     w0, #MAIL_FOLDER_INBOX
    adrp    x1, mail_raw_buf
    add     x1, x1, :lo12:mail_raw_buf
    adrp    x2, mail_pop_body_len
    add     x2, x2, :lo12:mail_pop_body_len
    ldr     w2, [x2]
    bl      mail_db_add_raw
    cmp     w0, #0
    b.lt    1f
    adrp    x0, mail_pop_received
    add     x0, x0, :lo12:mail_pop_received
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
1:  adrp    x0, mail_pop_index
    add     x0, x0, :lo12:mail_pop_index
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    adrp    x0, mail_dirty
    add     x0, x0, :lo12:mail_dirty
    mov     w1, #1
    str     w1, [x0]
    b       mail_pop_next_retr
mail_pop_send_quit:
    adrp    x0, mail_str_pop_quit
    add     x0, x0, :lo12:mail_str_pop_quit
    bl      mail_q_str
    mov     w0, #7
    b       mail_pop_set_step
mail_pop_done:
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    str     wzr, [x0]
    bl      mail_close_conn
    adrp    x0, mail_str_received
    add     x0, x0, :lo12:mail_str_received
    adrp    x1, mail_pop_received
    add     x1, x1, :lo12:mail_pop_received
    ldr     w1, [x1]
    bl      mail_set_status_num
    adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    str     wzr, [x0]
    b       mail_pop_ret
mail_pop_err_reply:
    // mostrar a resposta do servidor (ex.: -ERR ...)
    adrp    x0, mail_str_pop_err
    add     x0, x0, :lo12:mail_str_pop_err
    bl      mail_set_status
    // acrescentar linha a seguir ao prefixo se couber
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    str     wzr, [x0]
    bl      mail_abort_conn
    b       mail_pop_ret
mail_pop_set_step:
    adrp    x1, mail_sess_step
    add     x1, x1, :lo12:mail_sess_step
    str     w0, [x1]
mail_pop_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- IMAP (993 seguro / 143 STARTTLS) ----------
// passos: 1 saudacao 2 STARTTLS(a001) 3 LOGIN(a002)
//   4 SELECT INBOX(a003) 5 FETCH(a005, literal) 7 LOGOUT
// Recebe as ultimas 10 mensagens (BODY.PEEK[], sem marcar
// como lidas) para a Entrada, como o POP3. A senha so vai
// depois do TLS (993) ou do upgrade (143).
mail_q_quoted_field:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      mail_cfg_field
    mov     x19, x0
    mov     w0, #'"'
    bl      mail_q_char
    mov     w20, #0
1:  ldrb    w0, [x19, x20]
    cbz     w0, 3f
    add     w20, w20, #1
    cmp     w0, #0x20
    b.lt    1b                        // controlos nao entram
    cmp     w0, #'"'
    b.eq    2f
    cmp     w0, #'\\'
    b.ne    4f
2:  str     w0, [sp, #24]
    mov     w0, #'\\'
    bl      mail_q_char
    ldr     w0, [sp, #24]
4:  bl      mail_q_char
    b       1b
3:  mov     w0, #'"'
    bl      mail_q_char
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

mail_imap_send_login:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, mail_str_imap_login
    add     x0, x0, :lo12:mail_str_imap_login
    bl      mail_q_str
    mov     w0, #4                    // user
    bl      mail_q_quoted_field
    mov     w0, #' '
    bl      mail_q_char
    mov     w0, #5                    // pass
    bl      mail_q_quoted_field
    adrp    x0, mail_str_crlf
    add     x0, x0, :lo12:mail_str_crlf
    bl      mail_q_str
    ldp     x19, x30, [sp], #16
    ret

// mail_imap_next_fetch: FETCH da proxima ou LOGOUT;
// poe o passo (5 ou 7)
mail_imap_next_fetch:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, mail_pop_index
    add     x0, x0, :lo12:mail_pop_index
    ldr     w0, [x0]
    adrp    x1, mail_pop_total
    add     x1, x1, :lo12:mail_pop_total
    ldr     w1, [x1]
    cmp     w0, w1
    b.gt    mail_imap_send_logout
    adrp    x0, mail_imap_literal
    add     x0, x0, :lo12:mail_imap_literal
    str     wzr, [x0]
    adrp    x0, mail_imap_have
    add     x0, x0, :lo12:mail_imap_have
    str     wzr, [x0]
    adrp    x0, mail_pop_body_len
    add     x0, x0, :lo12:mail_pop_body_len
    str     wzr, [x0]
    adrp    x0, mail_str_imap_fetch
    add     x0, x0, :lo12:mail_str_imap_fetch
    bl      mail_q_str
    adrp    x0, mail_pop_index
    add     x0, x0, :lo12:mail_pop_index
    ldr     w0, [x0]
    bl      mail_q_dec
    adrp    x0, mail_str_imap_fetch2
    add     x0, x0, :lo12:mail_str_imap_fetch2
    bl      mail_q_str
    adrp    x0, mail_str_receiving
    add     x0, x0, :lo12:mail_str_receiving
    adrp    x1, mail_pop_index
    add     x1, x1, :lo12:mail_pop_index
    ldr     w1, [x1]
    bl      mail_set_status_num
    mov     w0, #5
    b       mail_imap_set_step_out
mail_imap_send_logout:
    adrp    x0, mail_str_imap_logout
    add     x0, x0, :lo12:mail_str_imap_logout
    bl      mail_q_str
    mov     w0, #7
mail_imap_set_step_out:
    adrp    x1, mail_sess_step
    add     x1, x1, :lo12:mail_sess_step
    str     w0, [x1]
    ldp     x19, x30, [sp], #16
    ret

mail_imap_line:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x19, mail_rx_line
    add     x19, x19, :lo12:mail_rx_line
    adrp    x0, mail_imap_literal
    add     x0, x0, :lo12:mail_imap_literal
    ldr     w0, [x0]
    cbnz    w0, mail_imap_body_line
    adrp    x0, mail_sess_step
    add     x0, x0, :lo12:mail_sess_step
    ldr     w20, [x0]
    cmp     w20, #1
    b.eq    mail_imap_greeting
    cmp     w20, #2
    b.eq    mail_imap_starttls
    cmp     w20, #3
    b.eq    mail_imap_login
    cmp     w20, #4
    b.eq    mail_imap_select
    cmp     w20, #5
    b.eq    mail_imap_fetch
    cmp     w20, #7
    b.eq    mail_imap_logout
    b       mail_imap_ret

mail_imap_greeting:
    mov     x0, x19
    adrp    x1, mail_str_imap_bye
    add     x1, x1, :lo12:mail_str_imap_bye
    mov     w2, #5
    bl      mail_prefix_ci
    cbnz    w0, mail_imap_err
    mov     x0, x19
    adrp    x1, mail_str_imap_ok
    add     x1, x1, :lo12:mail_str_imap_ok
    mov     w2, #4
    bl      mail_prefix_ci
    cbnz    w0, 1f
    mov     x0, x19
    adrp    x1, mail_str_imap_preauth
    add     x1, x1, :lo12:mail_str_imap_preauth
    mov     w2, #9
    bl      mail_prefix_ci
    cbz     w0, mail_imap_ret         // outra linha: esperar
1:  adrp    x0, mail_tls_pending
    add     x0, x0, :lo12:mail_tls_pending
    ldr     w0, [x0]
    cbz     w0, mail_imap_do_login
    adrp    x0, mail_str_imap_starttls
    add     x0, x0, :lo12:mail_str_imap_starttls
    bl      mail_q_str
    mov     w0, #2
    b       mail_imap_set_step
mail_imap_do_login:
    bl      mail_imap_send_login
    mov     w0, #3
    b       mail_imap_set_step
mail_imap_starttls:
    mov     x0, x19
    adrp    x1, mail_str_imap_a001_ok
    add     x1, x1, :lo12:mail_str_imap_a001_ok
    mov     w2, #7
    bl      mail_prefix_ci
    cbz     w0, 1f
    bl      mail_q_flush
    bl      mail_tls_upgrade_now
    cbz     w0, mail_imap_do_login
    adrp    x0, mail_status_buf
    add     x0, x0, :lo12:mail_status_buf
    bl      mail_sess_fail_keep_status
    b       mail_imap_ret
1:  mov     x0, x19
    adrp    x1, mail_str_imap_a001_no
    add     x1, x1, :lo12:mail_str_imap_a001_no
    mov     w2, #7
    bl      mail_prefix_ci
    cbnz    w0, mail_imap_starttls_refused
    mov     x0, x19
    adrp    x1, mail_str_imap_a001_bad
    add     x1, x1, :lo12:mail_str_imap_a001_bad
    mov     w2, #8
    bl      mail_prefix_ci
    cbnz    w0, mail_imap_starttls_refused
    b       mail_imap_ret              // nao etiquetada: esperar
mail_imap_starttls_refused:
    adrp    x0, mail_str_starttls_refused
    add     x0, x0, :lo12:mail_str_starttls_refused
    bl      mail_sess_fail             // senha nunca enviada
    b       mail_imap_ret
mail_imap_login:
    mov     x0, x19
    adrp    x1, mail_str_imap_a002_ok
    add     x1, x1, :lo12:mail_str_imap_a002_ok
    mov     w2, #7
    bl      mail_prefix_ci
    cbz     w0, 1f
    adrp    x0, mail_pop_total
    add     x0, x0, :lo12:mail_pop_total
    str     wzr, [x0]
    adrp    x0, mail_pop_received
    add     x0, x0, :lo12:mail_pop_received
    str     wzr, [x0]
    adrp    x0, mail_str_imap_select
    add     x0, x0, :lo12:mail_str_imap_select
    bl      mail_q_str
    mov     w0, #4
    b       mail_imap_set_step
1:  mov     x0, x19
    adrp    x1, mail_str_imap_a002_no
    add     x1, x1, :lo12:mail_str_imap_a002_no
    mov     w2, #7
    bl      mail_prefix_ci
    cbnz    w0, mail_imap_auth_err
    mov     x0, x19
    adrp    x1, mail_str_imap_a002_bad
    add     x1, x1, :lo12:mail_str_imap_a002_bad
    mov     w2, #8
    bl      mail_prefix_ci
    cbnz    w0, mail_imap_auth_err
    b       mail_imap_ret
mail_imap_auth_err:
    adrp    x0, mail_str_auth_fail
    add     x0, x0, :lo12:mail_str_auth_fail
    bl      mail_sess_fail
    b       mail_imap_ret
mail_imap_select:
    mov     x0, x19
    adrp    x1, mail_str_imap_a003_ok
    add     x1, x1, :lo12:mail_str_imap_a003_ok
    mov     w2, #7
    bl      mail_prefix_ci
    cbz     w0, 1f
    adrp    x0, mail_pop_total
    add     x0, x0, :lo12:mail_pop_total
    ldr     w0, [x0]
    cbz     w0, mail_imap_send_logout_in
    cmp     w0, #10
    b.le    2f
    sub     w0, w0, #9                // ultimas 10
    b       3f
2:  mov     w0, #1
3:  adrp    x1, mail_pop_index
    add     x1, x1, :lo12:mail_pop_index
    str     w0, [x1]
    bl      mail_imap_next_fetch
    b       mail_imap_ret
mail_imap_send_logout_in:
    bl      mail_imap_send_logout
    b       mail_imap_ret
1:  mov     x0, x19
    adrp    x1, mail_str_imap_a003_no
    add     x1, x1, :lo12:mail_str_imap_a003_no
    mov     w2, #7
    bl      mail_prefix_ci
    cbnz    w0, mail_imap_err
    mov     x0, x19
    adrp    x1, mail_str_imap_a003_bad
    add     x1, x1, :lo12:mail_str_imap_a003_bad
    mov     w2, #8
    bl      mail_prefix_ci
    cbnz    w0, mail_imap_err
    // "* N EXISTS"
    mov     x0, x19
    adrp    x1, mail_str_imap_exists
    add     x1, x1, :lo12:mail_str_imap_exists
    bl      mail_contains_ci
    cbz     w0, mail_imap_ret
    ldrb    w0, [x19]
    cmp     w0, #'*'
    b.ne    mail_imap_ret
    add     x0, x19, #2
    bl      net_parse_dec
    cbz     w2, mail_imap_ret
    adrp    x1, mail_pop_total
    add     x1, x1, :lo12:mail_pop_total
    str     w0, [x1]
    b       mail_imap_ret
mail_imap_fetch:
    mov     x0, x19
    adrp    x1, mail_str_imap_a005_ok
    add     x1, x1, :lo12:mail_str_imap_a005_ok
    mov     w2, #7
    bl      mail_prefix_ci
    cbz     w0, 1f
    adrp    x0, mail_imap_have
    add     x0, x0, :lo12:mail_imap_have
    ldr     w0, [x0]
    cbz     w0, 2f
    mov     w0, #MAIL_FOLDER_INBOX
    adrp    x1, mail_raw_buf
    add     x1, x1, :lo12:mail_raw_buf
    adrp    x2, mail_pop_body_len
    add     x2, x2, :lo12:mail_pop_body_len
    ldr     w2, [x2]
    bl      mail_db_add_raw
    cmp     w0, #0
    b.lt    2f
    adrp    x0, mail_pop_received
    add     x0, x0, :lo12:mail_pop_received
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
2:  adrp    x0, mail_pop_index
    add     x0, x0, :lo12:mail_pop_index
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    adrp    x0, mail_dirty
    add     x0, x0, :lo12:mail_dirty
    mov     w1, #1
    str     w1, [x0]
    bl      mail_imap_next_fetch
    b       mail_imap_ret
1:  mov     x0, x19
    adrp    x1, mail_str_imap_a005_no
    add     x1, x1, :lo12:mail_str_imap_a005_no
    mov     w2, #7
    bl      mail_prefix_ci
    cbnz    w0, mail_imap_err
    mov     x0, x19
    adrp    x1, mail_str_imap_a005_bad
    add     x1, x1, :lo12:mail_str_imap_a005_bad
    mov     w2, #8
    bl      mail_prefix_ci
    cbnz    w0, mail_imap_err
    // literal "{n}" no fim da linha FETCH
    mov     w21, #0                   // posicao do '{'
2:  ldrb    w0, [x19, x21]
    cbz     w0, mail_imap_ret         // sem literal: ignorar
    cmp     w0, #'{'
    b.eq    3f
    add     w21, w21, #1
    b       2b
3:  add     x0, x19, x21
    add     x0, x0, #1
    bl      net_parse_dec             // x1 = apos os digitos
    cbz     w2, mail_imap_ret
    ldrb    w1, [x1]                  // confirmar '}'
    cmp     w1, #'}'
    b.ne    mail_imap_ret
    adrp    x1, mail_imap_literal
    add     x1, x1, :lo12:mail_imap_literal
    str     w0, [x1]
    adrp    x1, mail_pop_body_len
    add     x1, x1, :lo12:mail_pop_body_len
    str     wzr, [x1]
    cbnz    w0, mail_imap_ret
    adrp    x1, mail_imap_have
    add     x1, x1, :lo12:mail_imap_have       // mensagem vazia
    mov     w0, #1
    str     w0, [x1]
    b       mail_imap_ret
mail_imap_body_line:
    // contar bytes crus (com CRLF) contra o literal
    mov     x0, x19
    bl      mail_strlen
    mov     w21, w0                   // conteudo visivel
    adrp    x0, mail_rx_raw_line
    add     x0, x0, :lo12:mail_rx_raw_line
    ldr     w22, [x0]                 // bytes crus da linha
    adrp    x0, mail_imap_literal
    add     x0, x0, :lo12:mail_imap_literal
    ldr     w0, [x0]                  // faltam
    cmp     w22, w0
    b.lt    1f
    // literal termina nesta linha
    cmp     w0, w21
    b.gt    2f
    mov     w21, w0                   // so os bytes do literal
    str     wzr, [sp, #40]            // sem CRLF extra
    b       3f
2:  mov     w1, #1
    str     w1, [sp, #40]             // CRLF faz parte
3:  adrp    x0, mail_imap_literal
    add     x0, x0, :lo12:mail_imap_literal
    str     wzr, [x0]
    adrp    x0, mail_imap_have
    add     x0, x0, :lo12:mail_imap_have
    mov     w1, #1
    str     w1, [x0]
    b       4f
1:  sub     w0, w0, w22
    adrp    x1, mail_imap_literal
    add     x1, x1, :lo12:mail_imap_literal
    str     w0, [x1]
    mov     w1, #1
    str     w1, [sp, #40]
4:  // acumular em mail_raw_buf (teto MAIL_RAW_MAX)
    adrp    x0, mail_pop_body_len
    add     x0, x0, :lo12:mail_pop_body_len
    ldr     w22, [x0]
    mov     w0, #MAIL_RAW_MAX
    sub     w0, w0, w22
    sub     w0, w0, #2
    cmp     w21, w0
    b.le    5f
    mov     w21, w0
5:  cmp     w21, #0
    b.lt    mail_imap_ret
    adrp    x0, mail_raw_buf
    add     x0, x0, :lo12:mail_raw_buf
    add     x0, x0, w22, uxtw
    mov     x1, x19
    mov     w2, w21
    bl      mail_memcpy
    add     w22, w22, w21
    ldr     w0, [sp, #40]
    cbz     w0, 6f
    adrp    x0, mail_raw_buf
    add     x0, x0, :lo12:mail_raw_buf
    mov     w1, #13
    strb    w1, [x0, x22]
    add     w22, w22, #1
    mov     w1, #10
    strb    w1, [x0, x22]
    add     w22, w22, #1
6:  adrp    x0, mail_pop_body_len
    add     x0, x0, :lo12:mail_pop_body_len
    str     w22, [x0]
    b       mail_imap_ret
mail_imap_logout:
    mov     x0, x19
    adrp    x1, mail_str_imap_a006_ok
    add     x1, x1, :lo12:mail_str_imap_a006_ok
    mov     w2, #7
    bl      mail_prefix_ci
    cbnz    w0, mail_imap_done
    mov     x0, x19
    adrp    x1, mail_str_imap_bye
    add     x1, x1, :lo12:mail_str_imap_bye
    mov     w2, #5
    bl      mail_prefix_ci
    cbz     w0, mail_imap_ret
mail_imap_done:
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    str     wzr, [x0]
    bl      mail_close_conn
    adrp    x0, mail_str_received
    add     x0, x0, :lo12:mail_str_received
    adrp    x1, mail_pop_received
    add     x1, x1, :lo12:mail_pop_received
    ldr     w1, [x1]
    bl      mail_set_status_num
    adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    str     wzr, [x0]
    b       mail_imap_ret
mail_imap_err:
    adrp    x0, mail_str_imap_err
    add     x0, x0, :lo12:mail_str_imap_err
    bl      mail_sess_fail
    b       mail_imap_ret
mail_imap_set_step:
    adrp    x1, mail_sess_step
    add     x1, x1, :lo12:mail_sess_step
    str     w0, [x1]
mail_imap_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- SMTP ----------
// passos: 1 saudacao(220) 2 EHLO/HELO(250) 3 MAIL(250)
//   4 RCPT(250) 5 DATA(354) 6 corpo(250) 7 QUIT
//   8 STARTTLS(220->upgrade->EHLO) 9 AUTH LOGIN(334 user)
//   10 AUTH LOGIN(334 senha) 11 AUTH(235)
// Texto simples (porta local): HELO, sem AUTH, como antes.
// TLS/STARTTLS: EHLO, capacidades lidas das linhas 250-,
// AUTH LOGIN/PLAIN so com TLS ativo e usuario+senha.
mail_smtp_line:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x19, mail_rx_line
    add     x19, x19, :lo12:mail_rx_line
    // codigo de 3 digitos; "250-" = continuacao
    mov     w20, #0                   // codigo (3 digitos)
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
2:  // capacidades EHLO em qualquer linha 250 (passo 2)
    adrp    x0, mail_sess_step
    add     x0, x0, :lo12:mail_sess_step
    ldr     w21, [x0]
    cmp     w21, #2
    b.ne    3f
    cmp     w20, #250
    b.ne    3f
    bl      mail_smtp_scan_caps
3:  ldrb    w1, [x19, #3]
    cmp     w1, #'-'
    b.eq    mail_smtp_ret                  // multiline: vem mais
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
    cmp     w21, #8
    b.eq    mail_smtp_starttls_ok
    cmp     w21, #9
    b.eq    mail_smtp_auth_user
    cmp     w21, #10
    b.eq    mail_smtp_auth_pass
    cmp     w21, #11
    b.eq    mail_smtp_auth_ok
    b       mail_smtp_ret

// mail_smtp_scan_caps: linha em x19; regista STARTTLS e
// AUTH LOGIN/PLAIN anunciados pelo servidor
mail_smtp_scan_caps:
    stp     x19, x30, [sp, #-16]!
    mov     x0, x19
    adrp    x1, mail_str_cap_starttls
    add     x1, x1, :lo12:mail_str_cap_starttls
    bl      mail_contains_ci
    cbz     w0, 1f
    adrp    x0, mail_smtp_cap_starttls
    add     x0, x0, :lo12:mail_smtp_cap_starttls
    mov     w1, #1
    str     w1, [x0]
1:  mov     x0, x19
    adrp    x1, mail_str_cap_auth
    add     x1, x1, :lo12:mail_str_cap_auth
    bl      mail_contains_ci
    cbz     w0, 9f
    mov     x0, x19
    adrp    x1, mail_str_cap_login
    add     x1, x1, :lo12:mail_str_cap_login
    bl      mail_contains_ci
    cbz     w0, 2f
    adrp    x0, mail_smtp_cap_auth
    add     x0, x0, :lo12:mail_smtp_cap_auth
    ldr     w1, [x0]
    orr     w1, w1, #1                // bit0 LOGIN
    str     w1, [x0]
2:  mov     x0, x19
    adrp    x1, mail_str_cap_plain
    add     x1, x1, :lo12:mail_str_cap_plain
    bl      mail_contains_ci
    cbz     w0, 9f
    adrp    x0, mail_smtp_cap_auth
    add     x0, x0, :lo12:mail_smtp_cap_auth
    ldr     w1, [x0]
    orr     w1, w1, #2                // bit1 PLAIN
    str     w1, [x0]
9:  ldp     x19, x30, [sp], #16
    ret

// mail_smtp_send_ehlo: EHLO se seguro/pendente, senao HELO;
// limpa capacidades. Passo fica 2 (chamador poe).
mail_smtp_send_ehlo:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, mail_smtp_cap_starttls
    add     x0, x0, :lo12:mail_smtp_cap_starttls
    str     wzr, [x0]
    adrp    x0, mail_smtp_cap_auth
    add     x0, x0, :lo12:mail_smtp_cap_auth
    str     wzr, [x0]
    adrp    x0, mail_tls_active
    add     x0, x0, :lo12:mail_tls_active
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, mail_tls_pending
    add     x0, x0, :lo12:mail_tls_pending
    ldr     w0, [x0]
    cbz     w0, 2f
1:  adrp    x0, mail_str_smtp_ehlo
    add     x0, x0, :lo12:mail_str_smtp_ehlo
    b       3f
2:  adrp    x0, mail_str_smtp_helo
    add     x0, x0, :lo12:mail_str_smtp_helo
3:  bl      mail_q_str
    ldp     x19, x30, [sp], #16
    ret

mail_smtp_greeting:
    cmp     w20, #220
    b.ne    mail_smtp_err_reply
    bl      mail_smtp_send_ehlo
    mov     w0, #2
    b       mail_smtp_set_step
mail_smtp_helo_ok:
    cmp     w20, #250
    b.ne    mail_smtp_err_reply
    // STARTTLS pendente: obrigatorio antes de tudo o resto
    adrp    x0, mail_tls_pending
    add     x0, x0, :lo12:mail_tls_pending
    ldr     w0, [x0]
    cbz     w0, mail_smtp_maybe_auth
    adrp    x0, mail_smtp_cap_starttls
    add     x0, x0, :lo12:mail_smtp_cap_starttls
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, mail_str_starttls_missing
    add     x0, x0, :lo12:mail_str_starttls_missing
    bl      mail_sess_fail             // nunca em texto simples
    b       mail_smtp_ret
1:  adrp    x0, mail_str_smtp_starttls
    add     x0, x0, :lo12:mail_str_smtp_starttls
    bl      mail_q_str
    mov     w0, #8
    b       mail_smtp_set_step
mail_smtp_starttls_ok:
    cmp     w20, #220
    b.ne    mail_smtp_err_reply
    // escoar o comando STARTTLS antes do handshake
    bl      mail_q_flush
    bl      mail_tls_upgrade_now
    cbz     w0, 1f
    // estado ja posto (certificado/TLS): terminar sessao
    adrp    x0, mail_status_buf
    add     x0, x0, :lo12:mail_status_buf
    bl      mail_sess_fail_keep_status
    b       mail_smtp_ret
1:  bl      mail_smtp_send_ehlo       // EHLO outra vez, ja seguro
    mov     w0, #2
    b       mail_smtp_set_step
mail_smtp_maybe_auth:
    adrp    x0, mail_tls_active
    add     x0, x0, :lo12:mail_tls_active
    ldr     w0, [x0]
    cbz     w0, mail_smtp_send_mail   // local simples: como antes
    mov     w0, #4                    // user
    bl      mail_cfg_field
    ldrb    w0, [x0]
    cbz     w0, mail_smtp_send_mail
    mov     w0, #5                    // pass
    bl      mail_cfg_field
    ldrb    w0, [x0]
    cbz     w0, mail_smtp_send_mail
    adrp    x0, mail_smtp_cap_auth
    add     x0, x0, :lo12:mail_smtp_cap_auth
    ldr     w0, [x0]
    tbz     w0, #0, 1f                // LOGIN?
    adrp    x0, mail_str_smtp_auth_login
    add     x0, x0, :lo12:mail_str_smtp_auth_login
    bl      mail_q_str
    mov     w0, #9
    b       mail_smtp_set_step
1:  tbz     w0, #1, 2f                // PLAIN?
    bl      mail_smtp_send_auth_plain
    mov     w0, #11
    b       mail_smtp_set_step
2:  adrp    x0, mail_str_auth_missing
    add     x0, x0, :lo12:mail_str_auth_missing
    bl      mail_sess_fail             // nao enviar a senha
    b       mail_smtp_ret
mail_smtp_auth_user:
    cmp     w20, #334
    b.ne    mail_smtp_auth_err
    mov     w0, #4
    bl      mail_cfg_field
    mov     x19, x0
    bl      mail_strlen
    mov     w1, w0
    mov     x0, x19
    bl      mail_q_b64
    adrp    x0, mail_str_crlf
    add     x0, x0, :lo12:mail_str_crlf
    bl      mail_q_str
    mov     w0, #10
    b       mail_smtp_set_step
mail_smtp_auth_pass:
    cmp     w20, #334
    b.ne    mail_smtp_auth_err
    mov     w0, #5
    bl      mail_cfg_field
    mov     x19, x0
    bl      mail_strlen
    mov     w1, w0
    mov     x0, x19
    bl      mail_q_b64
    adrp    x0, mail_str_crlf
    add     x0, x0, :lo12:mail_str_crlf
    bl      mail_q_str
    mov     w0, #11
    b       mail_smtp_set_step
mail_smtp_auth_ok:
    cmp     w20, #235
    b.ne    mail_smtp_auth_err
    b       mail_smtp_send_mail
mail_smtp_auth_err:
    adrp    x0, mail_str_auth_fail
    add     x0, x0, :lo12:mail_str_auth_fail
    bl      mail_sess_fail
    b       mail_smtp_ret
// AUTH PLAIN base64("\0usuario\0senha") numa linha
mail_smtp_send_auth_plain:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x19, mail_auth_plain_buf
    add     x19, x19, :lo12:mail_auth_plain_buf
    strb    wzr, [x19]
    mov     w20, #1
    mov     w0, #4
    bl      mail_cfg_field
    mov     x21, x0
1:  ldrb    w1, [x21], #1
    cbz     w1, 2f
    strb    w1, [x19, x20]
    add     w20, w20, #1
    b       1b
2:  strb    wzr, [x19, x20]
    add     w20, w20, #1
    mov     w0, #5
    bl      mail_cfg_field
    mov     x21, x0
3:  ldrb    w1, [x21], #1
    cbz     w1, 4f
    strb    w1, [x19, x20]
    add     w20, w20, #1
    b       3b
4:  adrp    x0, mail_str_smtp_auth_plain
    add     x0, x0, :lo12:mail_str_smtp_auth_plain
    bl      mail_q_str
    mov     x0, x19
    mov     w1, w20
    bl      mail_q_b64
    adrp    x0, mail_str_crlf
    add     x0, x0, :lo12:mail_str_crlf
    bl      mail_q_str
    mov     x0, x19
    mov     w1, #0
    mov     w2, #192
    bl      mail_memset                // apagar a senha em claro
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret
mail_smtp_send_mail:
    adrp    x0, mail_str_smtp_mailfrom
    add     x0, x0, :lo12:mail_str_smtp_mailfrom
    bl      mail_q_str
    mov     w0, #6                    // from
    bl      mail_cfg_field
    ldrb    w1, [x0]
    cbnz    w1, 1f
    mov     w0, #4                    // user
    bl      mail_cfg_field
1:  bl      mail_q_str
    adrp    x0, mail_str_smtp_gt_crlf
    add     x0, x0, :lo12:mail_str_smtp_gt_crlf
    bl      mail_q_str
    mov     w0, #3
    b       mail_smtp_set_step
mail_smtp_mail_ok:
    cmp     w20, #250
    b.ne    mail_smtp_err_reply
    adrp    x0, mail_str_smtp_rcpt
    add     x0, x0, :lo12:mail_str_smtp_rcpt
    bl      mail_q_str
    adrp    x0, mail_cmp_to
    add     x0, x0, :lo12:mail_cmp_to
    bl      mail_q_str
    adrp    x0, mail_str_smtp_gt_crlf
    add     x0, x0, :lo12:mail_str_smtp_gt_crlf
    bl      mail_q_str
    mov     w0, #4
    b       mail_smtp_set_step
mail_smtp_rcpt_ok:
    cmp     w20, #250
    b.eq    1f
    cmp     w20, #251
    b.ne    mail_smtp_err_reply
1:  adrp    x0, mail_str_smtp_data
    add     x0, x0, :lo12:mail_str_smtp_data
    bl      mail_q_str
    mov     w0, #5
    b       mail_smtp_set_step
mail_smtp_data_ok:
    cmp     w20, #354
    b.ne    mail_smtp_err_reply
    bl      mail_build_message
    adrp    x0, mail_send_pos
    add     x0, x0, :lo12:mail_send_pos
    str     wzr, [x0]
    adrp    x0, mail_send_line_start
    add     x0, x0, :lo12:mail_send_line_start
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, mail_send_active
    add     x0, x0, :lo12:mail_send_active
    mov     w1, #1
    str     w1, [x0]
    bl      mail_smtp_stream_refill
    adrp    x0, mail_str_sending
    add     x0, x0, :lo12:mail_str_sending
    bl      mail_set_status
    b       mail_smtp_ret
mail_smtp_body_ok:
    cmp     w20, #250
    b.ne    mail_smtp_err_reply
    mov     w0, #MAIL_FOLDER_SENT
    adrp    x1, mail_build_buf
    add     x1, x1, :lo12:mail_build_buf
    adrp    x2, mail_build_len
    add     x2, x2, :lo12:mail_build_len
    ldr     w2, [x2]
    bl      mail_db_add_raw
    adrp    x0, mail_cmp_draft_id
    add     x0, x0, :lo12:mail_cmp_draft_id
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      mail_db_delete_permanent
    adrp    x0, mail_cmp_draft_id
    add     x0, x0, :lo12:mail_cmp_draft_id
    str     wzr, [x0]
1:  bl      mail_compose_clear_attachments
    adrp    x0, mail_str_smtp_quit
    add     x0, x0, :lo12:mail_str_smtp_quit
    bl      mail_q_str
    mov     w0, #7
    b       mail_smtp_set_step
mail_smtp_done:
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    str     wzr, [x0]
    bl      mail_close_conn
    adrp    x0, mail_str_sent
    add     x0, x0, :lo12:mail_str_sent
    bl      mail_set_status
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    str     wzr, [x0]                 // voltar a lista
    b       mail_smtp_ret
mail_smtp_err_reply:
    adrp    x0, mail_str_smtp_err
    add     x0, x0, :lo12:mail_str_smtp_err
    mov     w1, w20
    bl      mail_set_status_num
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    str     wzr, [x0]
    bl      mail_abort_conn
    b       mail_smtp_ret
mail_smtp_bad_reply:
    adrp    x0, mail_str_smtp_bad
    add     x0, x0, :lo12:mail_str_smtp_bad
    bl      mail_sess_fail
    b       mail_smtp_ret
mail_smtp_set_step:
    adrp    x1, mail_sess_step
    add     x1, x1, :lo12:mail_sess_step
    str     w0, [x1]
mail_smtp_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_smtp_stream_refill: enche mail_outq a partir de
// mail_build_buf com dot-stuffing; no fim poe ".\r\n" e
// avanca para passo 6.
mail_smtp_stream_refill:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    adrp    x0, mail_send_active
    add     x0, x0, :lo12:mail_send_active
    ldr     w0, [x0]
    cbz     w0, 9f
1:  adrp    x0, mail_outq_len
    add     x0, x0, :lo12:mail_outq_len
    ldr     w19, [x0]
    movz    w0, #7000
    cmp     w19, w0
    b.ge    9f
    adrp    x0, mail_send_pos
    add     x0, x0, :lo12:mail_send_pos
    ldr     w20, [x0]
    adrp    x0, mail_build_len
    add     x0, x0, :lo12:mail_build_len
    ldr     w0, [x0]
    cmp     w20, w0
    b.ge    5f
    adrp    x0, mail_build_buf
    add     x0, x0, :lo12:mail_build_buf
    ldrb    w21, [x0, x20]
    add     w20, w20, #1
    adrp    x0, mail_send_pos
    add     x0, x0, :lo12:mail_send_pos
    str     w20, [x0]
    adrp    x0, mail_send_line_start
    add     x0, x0, :lo12:mail_send_line_start
    ldr     w0, [x0]
    cbz     w0, 2f
    cmp     w21, #'.'
    b.ne    2f
    mov     w0, #'.'
    bl      mail_q_char
2:  mov     w0, w21
    bl      mail_q_char
    adrp    x0, mail_send_line_start
    add     x0, x0, :lo12:mail_send_line_start
    cmp     w21, #10
    b.eq    3f
    str     wzr, [x0]
    b       1b
3:  mov     w1, #1
    str     w1, [x0]
    b       1b
5:  adrp    x0, mail_str_smtp_end
    add     x0, x0, :lo12:mail_str_smtp_end
    bl      mail_q_str
    adrp    x0, mail_send_active
    add     x0, x0, :lo12:mail_send_active
    str     wzr, [x0]
    adrp    x0, mail_sess_step
    add     x0, x0, :lo12:mail_sess_step
    mov     w1, #6
    str     w1, [x0]
    bl      mail_sess_arm
9:  ldp     x21, x30, [sp, #16]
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
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    ldr     w19, [x0]
    cbz     w19, mail_tick_done
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w20, [x0]
    adrp    x0, mail_sess_step
    add     x0, x0, :lo12:mail_sess_step
    ldr     w0, [x0]
    cbnz    w0, mail_tick_active
    // passo 0: a ligar
    cmp     w20, #2                   // TCP_ESTAB
    b.eq    mail_tick_connected
    cbz     w20, mail_tick_conn_failed
    b       mail_tick_deadline
mail_tick_connected:
    adrp    x0, mail_sess_step
    add     x0, x0, :lo12:mail_sess_step
    mov     w1, #1
    str     w1, [x0]
    bl      mail_sess_arm
    cmp     w19, #MAIL_SESS_CHAT
    b.ne    mail_tick_active
    // chat: apresentar-se
    adrp    x0, mail_str_chat_nick
    add     x0, x0, :lo12:mail_str_chat_nick
    bl      mail_q_str
    mov     w0, #9                    // nick
    bl      mail_cfg_field
    ldrb    w1, [x0]
    cbnz    w1, 1f
    adrp    x0, mail_str_pios
    add     x0, x0, :lo12:mail_str_pios
1:  bl      mail_q_str
    mov     w0, #'\n'
    bl      mail_q_char
    adrp    x0, mail_str_chat_on
    add     x0, x0, :lo12:mail_str_chat_on
    bl      mail_set_status
    adrp    x0, mail_str_chat_on
    add     x0, x0, :lo12:mail_str_chat_on
    bl      mail_chat_add_line
    b       mail_tick_active
mail_tick_conn_failed:
    adrp    x0, tcp_err
    add     x0, x0, :lo12:tcp_err
    ldr     w1, [x0]
    cmp     w1, #2
    b.eq    1f
    cmp     w1, #3
    b.eq    2f
    adrp    x0, mail_str_conn_timeout
    add     x0, x0, :lo12:mail_str_conn_timeout
    b       3f
1:  adrp    x0, mail_str_conn_refused
    add     x0, x0, :lo12:mail_str_conn_refused
    b       3f
2:  adrp    x0, mail_str_conn_arp
    add     x0, x0, :lo12:mail_str_conn_arp
3:  bl      mail_sess_fail
    b       mail_tick_done
mail_tick_active:
    bl      mail_smtp_stream_refill
    bl      mail_q_flush
    bl      mail_pump
    bl      mail_smtp_stream_refill
    bl      mail_q_flush               // respostas do pump saem ja
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    ldr     w19, [x0]
    cbz     w19, mail_tick_done
    adrp    x0, mail_tls_io_err
    add     x0, x0, :lo12:mail_tls_io_err
    ldr     w0, [x0]
    cbz     w0, mail_tick_eof_check
    adrp    x0, mail_str_tls_interrupted
    add     x0, x0, :lo12:mail_str_tls_interrupted
    bl      mail_sess_fail             // erro TLS a meio: claro
    b       mail_tick_done
mail_tick_eof_check:
    // par fechou e ja nao ha dados?
    adrp    x0, tcp_eof
    add     x0, x0, :lo12:tcp_eof
    ldr     w0, [x0]
    cbz     w0, mail_tick_deadline
    // FIN do par e pump ja drenou: sessao acabou
    cmp     w19, #MAIL_SESS_CHAT
    b.eq    1f
    adrp    x0, mail_sess_step
    add     x0, x0, :lo12:mail_sess_step
    ldr     w0, [x0]
    cmp     w0, #7                    // a esperar QUIT: ok fechar
    b.eq    2f
    adrp    x0, mail_str_conn_closed
    add     x0, x0, :lo12:mail_str_conn_closed
    bl      mail_sess_fail
    b       mail_tick_done
2:  adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    str     wzr, [x0]
    bl      mail_close_conn
    cmp     w19, #MAIL_SESS_POP
    b.eq    4f
    cmp     w19, #MAIL_SESS_IMAP
    b.ne    3f
4:
    adrp    x0, mail_str_received
    add     x0, x0, :lo12:mail_str_received
    adrp    x1, mail_pop_received
    add     x1, x1, :lo12:mail_pop_received
    ldr     w1, [x1]
    bl      mail_set_status_num
    b       mail_tick_done
3:  adrp    x0, mail_str_sent
    add     x0, x0, :lo12:mail_str_sent
    bl      mail_set_status
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    str     wzr, [x0]
    b       mail_tick_done
1:  adrp    x0, mail_str_chat_closed
    add     x0, x0, :lo12:mail_str_chat_closed
    bl      mail_sess_fail
    b       mail_tick_done
mail_tick_deadline:
    cmp     w19, #MAIL_SESS_CHAT
    b.eq    mail_tick_done                 // chat sem prazo (idle ok)
    adrp    x0, mail_sess_step
    add     x0, x0, :lo12:mail_sess_step
    ldr     w0, [x0]
    cmp     w0, #1
    b.lt    mail_tick_done                 // a ligar: TCP tem o seu RTO
    bl      net_now_ms
    adrp    x1, mail_sess_deadline
    add     x1, x1, :lo12:mail_sess_deadline
    ldr     x1, [x1]
    cmp     x0, x1
    b.lt    mail_tick_done
    adrp    x0, mail_str_sess_timeout
    add     x0, x0, :lo12:mail_str_sess_timeout
    bl      mail_sess_fail
mail_tick_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- desenho ----------
// mail_geom_load: win_content_* -> mail_cx/cy/cw/ch
mail_geom_load:
    adrp    x0, win_content_x
    add     x0, x0, :lo12:win_content_x
    ldr     w0, [x0]
    adrp    x1, mail_cx
    add     x1, x1, :lo12:mail_cx
    str     w0, [x1]
    adrp    x0, win_content_y
    add     x0, x0, :lo12:win_content_y
    ldr     w0, [x0]
    adrp    x1, mail_cy
    add     x1, x1, :lo12:mail_cy
    str     w0, [x1]
    adrp    x0, win_content_w
    add     x0, x0, :lo12:win_content_w
    ldr     w0, [x0]
    cmp     w0, #320
    b.ge    1f
    mov     w0, #320
1:  adrp    x1, mail_cw
    add     x1, x1, :lo12:mail_cw
    str     w0, [x1]
    adrp    x0, win_content_h
    add     x0, x0, :lo12:win_content_h
    ldr     w0, [x0]
    cmp     w0, #240
    b.ge    2f
    mov     w0, #240
2:  adrp    x1, mail_ch
    add     x1, x1, :lo12:mail_ch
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
1:  adrp    x0, mail_draw_scratch
    add     x0, x0, :lo12:mail_draw_scratch
    mov     x1, x21
    add     w2, w4, #1
    bl      mail_strcpy
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_draw_scratch
    add     x2, x2, :lo12:mail_draw_scratch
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
    movz    w4, #65012
    movk    w4, #255, lsl #16
    bl      fill_rect
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #1
    movz    w4, #43144
    movk    w4, #180, lsl #16
    bl      fill_rect
    mov     w0, w19
    add     w1, w20, w22
    sub     w1, w1, #1
    mov     w2, w21
    mov     w3, #1
    movz    w4, #43144
    movk    w4, #180, lsl #16
    bl      fill_rect
    mov     w0, w19
    mov     w1, w20
    mov     w2, #1
    mov     w3, w22
    movz    w4, #43144
    movk    w4, #180, lsl #16
    bl      fill_rect
    add     w0, w19, w21
    sub     w0, w0, #1
    mov     w1, w20
    mov     w2, #1
    mov     w3, w22
    movz    w4, #43144
    movk    w4, #180, lsl #16
    bl      fill_rect
    cbz     w24, 1f
    // foco: faixa ambar em baixo
    mov     w0, w19
    add     w1, w20, w22
    sub     w1, w1, #3
    mov     w2, w21
    mov     w3, #3
    movz    w4, #35642
    movk    w4, #232, lsl #16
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
    adrp    x0, mail_draw_scratch
    add     x0, x0, :lo12:mail_draw_scratch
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
    adrp    x23, mail_draw_scratch
    add     x23, x23, :lo12:mail_draw_scratch
4:  add     w0, w19, #8
    add     w1, w20, #6
    mov     x2, x23
    movz    w3, #12859
    movk    w3, #23, lsl #16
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
    adrp    x2, mail_str_cursor
    add     x2, x2, :lo12:mail_str_cursor
    movz    w3, #12859
    movk    w3, #23, lsl #16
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
    adrp    x0, mail_draw_app_id
    add     x0, x0, :lo12:mail_draw_app_id
    ldr     w19, [x0]
    cmp     w19, #MAIL_APP_CHAT
    b.eq    mail_tb_chat
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_CONFIG
    b.eq    mail_tb_config
    cmp     w0, #MAIL_MODE_PICKER
    b.eq    mail_tb_picker
    cmp     w0, #MAIL_MODE_COMPOSE
    b.eq    mail_tb_compose
    cmp     w0, #MAIL_MODE_READ
    b.eq    mail_tb_read
    // lista: Receber | Escrever | Importar | Config
    mov     w0, #0
    adrp    x1, mail_str_btn_receive
    add     x1, x1, :lo12:mail_str_btn_receive
    bl      mail_button
    mov     w0, #1
    adrp    x1, mail_str_btn_compose
    add     x1, x1, :lo12:mail_str_btn_compose
    bl      mail_button
    mov     w0, #2
    adrp    x1, mail_str_btn_import
    add     x1, x1, :lo12:mail_str_btn_import
    bl      mail_button
    mov     w0, #3
    adrp    x1, mail_str_btn_config
    add     x1, x1, :lo12:mail_str_btn_config
    bl      mail_button
    b       mail_tb_ret
mail_tb_read:
    mov     w0, #0
    adrp    x1, mail_str_btn_back
    add     x1, x1, :lo12:mail_str_btn_back
    bl      mail_button
    mov     w0, #1
    adrp    x1, mail_str_btn_reply
    add     x1, x1, :lo12:mail_str_btn_reply
    bl      mail_button
    mov     w0, #2
    adrp    x1, mail_str_btn_forward
    add     x1, x1, :lo12:mail_str_btn_forward
    bl      mail_button
    mov     w0, #3
    adrp    x1, mail_str_btn_delete
    add     x1, x1, :lo12:mail_str_btn_delete
    bl      mail_button
    b       mail_tb_ret
mail_tb_compose:
    mov     w0, #0
    adrp    x1, mail_str_btn_send
    add     x1, x1, :lo12:mail_str_btn_send
    bl      mail_button
    mov     w0, #1
    adrp    x1, mail_str_btn_back
    add     x1, x1, :lo12:mail_str_btn_back
    bl      mail_button
    mov     w0, #2
    adrp    x1, mail_str_btn_attach
    add     x1, x1, :lo12:mail_str_btn_attach
    bl      mail_button
    mov     w0, #3
    adrp    x1, mail_str_btn_draft
    add     x1, x1, :lo12:mail_str_btn_draft
    bl      mail_button
    b       mail_tb_ret
mail_tb_picker:
    mov     w0, #0
    adrp    x1, mail_str_btn_back
    add     x1, x1, :lo12:mail_str_btn_back
    bl      mail_button
    b       mail_tb_ret
mail_tb_config:
    mov     w0, #0
    adrp    x1, mail_str_btn_save
    add     x1, x1, :lo12:mail_str_btn_save
    bl      mail_button
    mov     w0, #1
    adrp    x1, mail_str_btn_load
    add     x1, x1, :lo12:mail_str_btn_load
    bl      mail_button
    mov     w0, #2
    adrp    x1, mail_str_btn_back
    add     x1, x1, :lo12:mail_str_btn_back
    bl      mail_button
    b       mail_tb_ret
mail_tb_chat:
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_CONFIG
    b.eq    mail_tb_config
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_CHAT
    b.eq    1f
    mov     w0, #0
    adrp    x1, mail_str_btn_connect
    add     x1, x1, :lo12:mail_str_btn_connect
    bl      mail_button
    b       2f
1:  mov     w0, #0
    adrp    x1, mail_str_btn_disconnect
    add     x1, x1, :lo12:mail_str_btn_disconnect
    bl      mail_button
2:  mov     w0, #1
    adrp    x1, mail_str_btn_config
    add     x1, x1, :lo12:mail_str_btn_config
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
    adrp    x1, mail_cx
    add     x1, x1, :lo12:mail_cx
    ldr     w1, [x1]
    add     w0, w0, w1
    adrp    x1, mail_cy
    add     x1, x1, :lo12:mail_cy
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
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w0, [x0]
    adrp    x1, mail_cy
    add     x1, x1, :lo12:mail_cy
    ldr     w1, [x1]
    adrp    x2, mail_ch
    add     x2, x2, :lo12:mail_ch
    ldr     w2, [x2]
    add     w1, w1, w2
    sub     w1, w1, #18
    adrp    x2, mail_status_buf
    add     x2, x2, :lo12:mail_status_buf
    movz    w3, #29818
    movk    w3, #95, lsl #16
    adrp    x4, mail_cw
    add     x4, x4, :lo12:mail_cw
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
    adrp    x0, mail_cw
    add     x0, x0, :lo12:mail_cw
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
    adrp    x1, mail_draw_scratch
    add     x1, x1, :lo12:mail_draw_scratch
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
    adrp    x2, mail_draw_scratch
    add     x2, x2, :lo12:mail_draw_scratch
    movz    w3, #12859
    movk    w3, #23, lsl #16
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
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w19, [x0]
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w20, [x0]
    add     w20, w20, #40             // primeira linha
    adrp    x0, mail_count
    add     x0, x0, :lo12:mail_count
    ldr     w21, [x0]
    cbnz    w21, 1f
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_str_no_msgs
    add     x2, x2, :lo12:mail_str_no_msgs
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w20, w20, #22
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_str_no_msgs2
    add     x2, x2, :lo12:mail_str_no_msgs2
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    b       mail_list_ret
1:  mov     w22, #0                   // i
mail_list_loop:
    cmp     w22, w21
    b.ge    mail_list_ret
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w0, [x0]
    adrp    x1, mail_ch
    add     x1, x1, :lo12:mail_ch
    ldr     w1, [x1]
    add     w0, w0, w1
    sub     w0, w0, #70
    cmp     w20, w0
    b.ge    mail_list_ret                 // sem espaco
    adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    ldr     w0, [x0]
    cmp     w0, w22
    b.ne    2f
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
    ldr     w2, [x2]
    mov     w3, #34
    movz    w4, #55720
    movk    w4, #243, lsl #16
    bl      fill_rect
2:  mov     w0, #1168
    mul     w0, w22, w0
    adrp    x1, mail_store
    add     x1, x1, :lo12:mail_store
    add     x1, x1, w0, uxtw          // entrada
    str     x1, [sp, #40]
    add     x2, x1, #MAIL_MSG_SUBJ
    add     w0, w19, #8
    add     w1, w20, #2
    ldrb    w3, [x2]
    cbnz    w3, 3f
    adrp    x2, mail_str_no_subject
    add     x2, x2, :lo12:mail_str_no_subject
3:  movz    w3, #12859
    movk    w3, #23, lsl #16
    adrp    x4, mail_cw
    add     x4, x4, :lo12:mail_cw
    ldr     w4, [x4]
    sub     w4, w4, #16
    lsr     w4, w4, #3
    bl      mail_text_trunc
    ldr     x1, [sp, #40]
    add     x2, x1, #MAIL_MSG_FROM
    add     w0, w19, #8
    add     w1, w20, #18
    movz    w3, #29818
    movk    w3, #95, lsl #16
    adrp    x4, mail_cw
    add     x4, x4, :lo12:mail_cw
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
    adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    ldr     w0, [x0]
    adrp    x1, mail_count
    add     x1, x1, :lo12:mail_count
    ldr     w1, [x1]
    cmp     w0, w1
    b.lt    1f
    mov     w0, #0
1:  mov     w1, #1168
    mul     w0, w0, w1
    adrp    x19, mail_store
    add     x19, x19, :lo12:mail_store
    add     x19, x19, w0, uxtw
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w20, [x0]
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w21, [x0]
    add     w21, w21, #40
    mov     w0, w20
    mov     w1, w21
    add     x2, x19, #MAIL_MSG_SUBJ
    ldrb    w3, [x2]
    cbnz    w3, 2f
    adrp    x2, mail_str_no_subject
    add     x2, x2, :lo12:mail_str_no_subject
2:  movz    w3, #12859
    movk    w3, #23, lsl #16
    adrp    x4, mail_cw
    add     x4, x4, :lo12:mail_cw
    ldr     w4, [x4]
    lsr     w4, w4, #3
    bl      mail_text_trunc
    add     w21, w21, #20
    mov     w0, w20
    mov     w1, w21
    add     x2, x19, #MAIL_MSG_FROM
    movz    w3, #29818
    movk    w3, #95, lsl #16
    adrp    x4, mail_cw
    add     x4, x4, :lo12:mail_cw
    ldr     w4, [x4]
    lsr     w4, w4, #3
    bl      mail_text_trunc
    add     w21, w21, #26
    // corpo com scroll
    adrp    x0, mail_ch
    add     x0, x0, :lo12:mail_ch
    ldr     w0, [x0]
    sub     w0, w0, #130
    mov     w1, #18
    udiv    w3, w0, w1                // linhas que cabem
    add     x0, x19, #MAIL_MSG_BODY
    mov     w1, w20
    mov     w2, w21
    adrp    x4, mail_read_scroll
    add     x4, x4, :lo12:mail_read_scroll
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
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w19, [x0]
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w20, [x0]
    add     w20, w20, #40
    // Para
    mov     w0, w19
    add     w1, w20, #6
    adrp    x2, mail_str_lbl_to
    add     x2, x2, :lo12:mail_str_lbl_to
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w0, w19, #80
    mov     w1, w20
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
    ldr     w2, [x2]
    sub     w2, w2, #80
    mov     w3, #28
    adrp    x4, mail_cmp_to
    add     x4, x4, :lo12:mail_cmp_to
    adrp    x5, mail_cmp_focus
    add     x5, x5, :lo12:mail_cmp_focus
    ldr     w5, [x5]
    cmp     w5, #0
    cset    w5, eq
    mov     w6, #0
    bl      mail_field_draw
    add     w20, w20, #36
    // Assunto
    mov     w0, w19
    add     w1, w20, #6
    adrp    x2, mail_str_lbl_subject
    add     x2, x2, :lo12:mail_str_lbl_subject
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w0, w19, #80
    mov     w1, w20
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
    ldr     w2, [x2]
    sub     w2, w2, #80
    mov     w3, #28
    adrp    x4, mail_cmp_subject
    add     x4, x4, :lo12:mail_cmp_subject
    adrp    x5, mail_cmp_focus
    add     x5, x5, :lo12:mail_cmp_focus
    ldr     w5, [x5]
    cmp     w5, #1
    cset    w5, eq
    mov     w6, #0
    bl      mail_field_draw
    add     w20, w20, #36
    // Corpo (caixa + texto com wrap)
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
    ldr     w2, [x2]
    adrp    x3, mail_ch
    add     x3, x3, :lo12:mail_ch
    ldr     w3, [x3]
    sub     w3, w3, #140
    movz    w4, #65012
    movk    w4, #255, lsl #16
    bl      fill_rect
    adrp    x5, mail_cmp_focus
    add     x5, x5, :lo12:mail_cmp_focus
    ldr     w5, [x5]
    cmp     w5, #2
    b.ne    1f
    mov     w0, w19
    adrp    x1, mail_cy
    add     x1, x1, :lo12:mail_cy
    ldr     w1, [x1]
    adrp    x2, mail_ch
    add     x2, x2, :lo12:mail_ch
    ldr     w2, [x2]
    add     w1, w1, w2
    sub     w1, w1, #31
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
    ldr     w2, [x2]
    mov     w3, #3
    movz    w4, #35642
    movk    w4, #232, lsl #16
    bl      fill_rect
1:  adrp    x0, mail_ch
    add     x0, x0, :lo12:mail_ch
    ldr     w0, [x0]
    sub     w0, w0, #150
    mov     w1, #18
    udiv    w3, w0, w1
    adrp    x0, mail_cmp_body
    add     x0, x0, :lo12:mail_cmp_body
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
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w19, [x0]
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w20, [x0]
    add     w20, w20, #40
    mov     w21, #0                   // campo
mail_cfg_draw_loop:
    cmp     w21, #MAIL_CFG_FIELDS
    b.ge    mail_cfg_draw_note
    mov     w0, w19
    add     w1, w20, #6
    adrp    x2, mail_cfg_labels
    add     x2, x2, :lo12:mail_cfg_labels
    ldr     x2, [x2, w21, uxtw #3]
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w0, w19, #150
    mov     w1, w20
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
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
    adrp    x5, mail_cfg_focus
    add     x5, x5, :lo12:mail_cfg_focus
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
    adrp    x2, mail_str_cfg_note
    add     x2, x2, :lo12:mail_str_cfg_note
    movz    w3, #29818
    movk    w3, #95, lsl #16
    adrp    x4, mail_cw
    add     x4, x4, :lo12:mail_cw
    ldr     w4, [x4]
    lsr     w4, w4, #3
    bl      mail_text_trunc
    mov     w0, w19
    add     w1, w20, #26
    adrp    x2, mail_str_cfg_note2
    add     x2, x2, :lo12:mail_str_cfg_note2
    movz    w3, #29818
    movk    w3, #95, lsl #16
    adrp    x4, mail_cw
    add     x4, x4, :lo12:mail_cw
    ldr     w4, [x4]
    lsr     w4, w4, #3
    bl      mail_text_trunc
    mov     w0, w19
    add     w1, w20, #48
    adrp    x2, mail_str_cfg_note3
    add     x2, x2, :lo12:mail_str_cfg_note3
    movz    w3, #14890
    movk    w3, #176, lsl #16
    adrp    x4, mail_cw
    add     x4, x4, :lo12:mail_cw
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
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w19, [x0]
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w20, [x0]
    // historico: painel escuro
    add     w1, w20, #40
    mov     w0, w19
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
    ldr     w2, [x2]
    adrp    x3, mail_ch
    add     x3, x3, :lo12:mail_ch
    ldr     w3, [x3]
    sub     w3, w3, #118
    mov     w4, #8
    movz    w5, #9775
    movk    w5, #16, lsl #16
    bl      fill_rounded_rect
    // linhas visiveis (ultimas que cabem)
    adrp    x0, mail_ch
    add     x0, x0, :lo12:mail_ch
    ldr     w0, [x0]
    sub     w0, w0, #134
    mov     w1, #18
    udiv    w21, w0, w1               // max linhas
    adrp    x0, mail_chat_count
    add     x0, x0, :lo12:mail_chat_count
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
    adrp    x0, mail_chat_hist
    add     x0, x0, :lo12:mail_chat_hist
    mov     w2, #100
    mul     w2, w1, w2
    add     x2, x0, w2, uxtw
    add     w0, w19, #10
    mov     w1, w20
    movz    w3, #58312
    movk    w3, #191, lsl #16
    adrp    x4, mail_cw
    add     x4, x4, :lo12:mail_cw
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
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w1, [x0]
    adrp    x2, mail_ch
    add     x2, x2, :lo12:mail_ch
    ldr     w2, [x2]
    add     w1, w1, w2
    sub     w1, w1, #68
    mov     w0, w19
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
    ldr     w2, [x2]
    mov     w3, #30
    adrp    x4, mail_chat_input
    add     x4, x4, :lo12:mail_chat_input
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
    adrp    x0, mail_draw_app_id
    add     x0, x0, :lo12:mail_draw_app_id
    str     w19, [x0]
    bl      mail_ensure_init
    bl      mail_geom_load
    bl      mail_toolbar
    cmp     w19, #MAIL_APP_CHAT
    b.eq    mail_draw_chat_app
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_READ
    b.eq    1f
    cmp     w0, #MAIL_MODE_COMPOSE
    b.eq    2f
    cmp     w0, #MAIL_MODE_CONFIG
    b.eq    3f
    cmp     w0, #MAIL_MODE_PICKER
    b.eq    4f
    bl      mail_draw_list2
    b       mail_draw_status
1:  bl      mail_draw_read2
    b       mail_draw_status
2:  bl      mail_draw_compose2
    b       mail_draw_status
4:  bl      mail_draw_picker
    b       mail_draw_status
3:  bl      mail_draw_config
    b       mail_draw_status
mail_draw_chat_app:
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_CONFIG
    b.eq    3b
    bl      mail_draw_chat
mail_draw_status:
    bl      mail_status_draw
    adrp    x0, mail_dirty
    add     x0, x0, :lo12:mail_dirty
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

// mail_click: w0=app w1=x w2=y relativos a janela w3=direito
mail_click:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    str     w3, [sp, #48]             // botao direito?
    mov     w19, w0                   // app
    adrp    x0, win_cur_x
    add     x0, x0, :lo12:win_cur_x
    ldr     w0, [x0]
    add     w20, w1, w0               // px absoluto
    adrp    x0, win_cur_y
    add     x0, x0, :lo12:win_cur_y
    ldr     w0, [x0]
    add     w21, w2, w0               // py absoluto
    bl      mail_ensure_init
    bl      mail_geom_load
    ldr     w0, [sp, #48]
    cbnz    w0, mail_click_right_menu
    // botoes da toolbar (indice em w22, -1 nenhum)
    mov     w22, #-1
    mov     w1, #0
1:  cmp     w1, #4                  // 4 botoes (0..3)
    b.ge    2f
    str     w1, [sp, #40]
    mov     w2, #118
    mul     w2, w1, w2
    adrp    x3, mail_cx
    add     x3, x3, :lo12:mail_cx
    ldr     w3, [x3]
    add     w2, w2, w3
    adrp    x3, mail_cy
    add     x3, x3, :lo12:mail_cy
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
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_CONFIG
    b.eq    mail_click_btn_config
    cmp     w0, #MAIL_MODE_PICKER
    b.eq    mail_click_btn_picker
    cmp     w0, #MAIL_MODE_COMPOSE
    b.eq    mail_click_btn_compose
    cmp     w0, #MAIL_MODE_READ
    b.eq    mail_click_btn_read
    // lista
    cmp     w22, #0
    b.eq    mail_click_receive
    cmp     w22, #1
    b.eq    mail_click_compose_new
    cmp     w22, #2
    b.eq    mail_click_import
    cmp     w22, #3
    b.eq    mail_click_config_open
    b       mail_click_done
mail_click_btn_picker:
    cmp     w22, #0
    b.ne    mail_click_done
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    mov     w1, #MAIL_MODE_COMPOSE
    str     w1, [x0]
    b       mail_click_done
mail_click_btn_read:
    cmp     w22, #0
    b.eq    mail_click_back_list
    cmp     w22, #1
    b.eq    mail_click_reply
    cmp     w22, #2
    b.eq    mail_click_forward
    cmp     w22, #3
    b.eq    mail_click_delete_cur
    b       mail_click_done
mail_click_reply:
    bl      mail_compose_reply
    b       mail_click_done
mail_click_forward:
    bl      mail_compose_forward
    b       mail_click_done
mail_click_delete_cur:
    adrp    x0, mail_cur_id
    add     x0, x0, :lo12:mail_cur_id
    ldr     w0, [x0]
    bl      mail_db_delete
    adrp    x0, mail_str_deleted
    add     x0, x0, :lo12:mail_str_deleted
    bl      mail_set_status
    b       mail_click_back_list
mail_click_compose_new:
    bl      mail_compose_new
    b       mail_click_done
mail_click_import:
    bl      mail_db_import_scan
    adrp    x0, mail_str_imported
    add     x0, x0, :lo12:mail_str_imported
    mov     w1, w0
    bl      mail_set_status_num
    b       mail_click_done
mail_click_btn_compose:
    cmp     w22, #0
    b.eq    mail_click_send
    cmp     w22, #1
    b.eq    mail_click_back_list
    cmp     w22, #2
    b.eq    mail_click_attach_open
    cmp     w22, #3
    b.eq    mail_click_draft_save
    b       mail_click_done
mail_click_attach_open:
    bl      mail_picker_refresh
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    mov     w1, #MAIL_MODE_PICKER
    str     w1, [x0]
    b       mail_click_done
mail_click_draft_save:
    bl      mail_draft_save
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
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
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
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    mov     w1, #MAIL_MODE_COMPOSE
    str     w1, [x0]
    b       mail_click_done
mail_click_config_open:
    adrp    x0, mail_cfg_return_mode
    add     x0, x0, :lo12:mail_cfg_return_mode
    adrp    x1, mail_mode
    add     x1, x1, :lo12:mail_mode
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    mov     w1, #MAIL_MODE_CONFIG
    str     w1, [x0]
    b       mail_click_done
mail_click_back_list:
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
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
    adrp    x0, mail_cfg_return_mode
    add     x0, x0, :lo12:mail_cfg_return_mode
    ldr     w1, [x0]
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    str     w1, [x0]
    b       mail_click_done
mail_click_chat_toggle:
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_CHAT
    b.eq    1f
    bl      mail_start_chat
    b       mail_click_done
1:  bl      mail_chat_disconnect
    b       mail_click_done
mail_click_content:
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_CONFIG
    b.eq    mail_click_cfg_fields
    cmp     w19, #MAIL_APP_CHAT
    b.eq    mail_click_done
    mov     w0, w20
    mov     w1, w21
    bl      mail_click_rich
    b       mail_click_done
    cmp     w0, #MAIL_MODE_COMPOSE
    b.eq    mail_click_cmp_fields
    cmp     w0, #MAIL_MODE_LIST
    b.ne    mail_click_done
    // linha da lista
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w0, [x0]
    add     w0, w0, #40
    sub     w1, w21, w0
    cmp     w1, #0
    b.lt    mail_click_done
    mov     w2, #36
    udiv    w1, w1, w2                // indice
    adrp    x0, mail_count
    add     x0, x0, :lo12:mail_count
    ldr     w0, [x0]
    cmp     w1, w0
    b.ge    mail_click_done
    adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    str     w1, [x0]
    adrp    x0, mail_read_scroll
    add     x0, x0, :lo12:mail_read_scroll
    str     wzr, [x0]
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    mov     w1, #MAIL_MODE_READ
    str     w1, [x0]
    b       mail_click_done
mail_click_cmp_fields:
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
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
3:  adrp    x0, mail_cmp_focus
    add     x0, x0, :lo12:mail_cmp_focus
    str     w1, [x0]
    b       mail_click_done
mail_click_cfg_fields:
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w0, [x0]
    add     w0, w0, #40
    sub     w1, w21, w0
    cmp     w1, #0
    b.lt    mail_click_done
    mov     w2, #32
    udiv    w1, w1, w2
    cmp     w1, #MAIL_CFG_FIELDS
    b.ge    mail_click_done
    adrp    x0, mail_cfg_focus
    add     x0, x0, :lo12:mail_cfg_focus
    str     w1, [x0]
mail_click_done:
    adrp    x0, mail_dirty
    add     x0, x0, :lo12:mail_dirty
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #1
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// Botao direito na lista/leitura: seleciona a linha (sem
// abrir) e abre o menu contextual do sistema (ctx=5).
mail_click_right_menu:
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_READ
    b.eq    2f
    cmp     w0, #MAIL_MODE_LIST
    b.ne    mail_click_done
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w0, [x0]
    add     w0, w0, #96
    sub     w1, w21, w0
    cmp     w1, #0
    b.lt    mail_click_done
    mov     w2, #36
    udiv    w1, w1, w2
    adrp    x0, mail_list_n
    add     x0, x0, :lo12:mail_list_n
    ldr     w0, [x0]
    cmp     w1, w0
    b.ge    mail_click_done
    adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    str     w1, [x0]
2:  mov     w0, w20
    mov     w1, w21
    adrp    x2, mail_menu_items
    add     x2, x2, :lo12:mail_menu_items
    mov     w3, #4
    mov     w4, #5
    mov     w5, #0
    bl      menu_ctx_open
    b       mail_click_done

// mail_menu_action: w0=id (1 abrir 2 responder 3 encaminhar
// 4 apagar); chamado pelo menu_ctx_dispatch (ctx=5).
mail_menu_action:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w19, w0
    bl      mail_ensure_init
    bl      mail_geom_load
    cmp     w19, #4
    b.eq    mail_menu_delete
    // abrir a selecionada se ainda estamos na lista
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_LIST
    b.ne    1f
    adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    ldr     w0, [x0]
    bl      mail_list_entry
    cbz     x0, mail_menu_done
    ldr     w20, [x0]
    ldr     w0, [x0, #4]
    cmp     w0, #MAIL_FOLDER_DRAFTS
    b.eq    2f
    mov     w0, w20
    bl      mail_open_message
    b       1f
2:  mov     w0, w20
    bl      mail_draft_open
    b       mail_menu_done
1:  cmp     w19, #2
    b.ne    3f
    bl      mail_compose_reply
    b       mail_menu_done
3:  cmp     w19, #3
    b.ne    mail_menu_done
    bl      mail_compose_forward
    b       mail_menu_done
mail_menu_delete:
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_READ
    b.eq    1f
    adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    ldr     w0, [x0]
    bl      mail_list_entry
    cbz     x0, mail_menu_done
    ldr     w0, [x0]
    b       2f
1:  adrp    x0, mail_cur_id
    add     x0, x0, :lo12:mail_cur_id
    ldr     w0, [x0]
2:  bl      mail_db_delete
    adrp    x0, mail_str_deleted
    add     x0, x0, :lo12:mail_str_deleted
    bl      mail_set_status
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    str     wzr, [x0]
    bl      mail_db_refresh_list
mail_menu_done:
    adrp    x0, mail_dirty
    add     x0, x0, :lo12:mail_dirty
    mov     w1, #1
    str     w1, [x0]
    ldr     x30, [sp, #32]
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
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_CONFIG
    b.eq    mail_key_config
    cmp     w19, #MAIL_APP_CHAT
    b.eq    mail_key_chat
    mov     w0, w20
    bl      mail_key_rich
    b       mail_key_done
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
1:  adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    ldr     w1, [x0]
    add     w1, w1, #1
    adrp    x2, mail_count
    add     x2, x2, :lo12:mail_count
    ldr     w2, [x2]
    cmp     w1, w2
    b.ge    mail_key_done
    str     w1, [x0]
    b       mail_key_done
2:  adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    ldr     w1, [x0]
    cbz     w1, mail_key_done
    sub     w1, w1, #1
    str     w1, [x0]
    b       mail_key_done
3:  adrp    x0, mail_count
    add     x0, x0, :lo12:mail_count
    ldr     w0, [x0]
    cbz     w0, mail_key_done
    adrp    x0, mail_read_scroll
    add     x0, x0, :lo12:mail_read_scroll
    str     wzr, [x0]
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    mov     w1, #MAIL_MODE_READ
    str     w1, [x0]
    b       mail_key_done
mail_key_read:
    cmp     w20, #257
    b.eq    1f
    cmp     w20, #256
    b.ne    mail_key_done
    adrp    x0, mail_read_scroll
    add     x0, x0, :lo12:mail_read_scroll
    ldr     w1, [x0]
    cbz     w1, mail_key_done
    sub     w1, w1, #1
    str     w1, [x0]
    b       mail_key_done
1:  adrp    x0, mail_read_scroll
    add     x0, x0, :lo12:mail_read_scroll
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    b       mail_key_done
mail_key_compose:
    cmp     w20, #9                   // Tab: campo seguinte
    b.eq    1f
    adrp    x0, mail_cmp_focus
    add     x0, x0, :lo12:mail_cmp_focus
    ldr     w0, [x0]
    cmp     w0, #2
    b.eq    mail_key_cmp_body
    cmp     w20, #13
    b.eq    1f
    cmp     w20, #10
    b.eq    1f
    cmp     w0, #0
    b.eq    2f
    adrp    x0, mail_cmp_subject
    add     x0, x0, :lo12:mail_cmp_subject
    mov     w1, #96
    b       3f
2:  adrp    x0, mail_cmp_to
    add     x0, x0, :lo12:mail_cmp_to
    mov     w1, #64
3:  mov     w2, w20
    bl      mail_edit_key
    b       mail_key_done
1:  adrp    x0, mail_cmp_focus
    add     x0, x0, :lo12:mail_cmp_focus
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
    adrp    x0, mail_cmp_body
    add     x0, x0, :lo12:mail_cmp_body
    mov     w1, #1024
    mov     w2, w20
    bl      mail_edit_key
    b       mail_key_done
1:  // Enter no corpo = nova linha
    adrp    x0, mail_cmp_body
    add     x0, x0, :lo12:mail_cmp_body
    bl      mail_strlen
    cmp     w0, #1022
    b.ge    mail_key_done
    adrp    x1, mail_cmp_body
    add     x1, x1, :lo12:mail_cmp_body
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
    adrp    x0, mail_cfg_focus
    add     x0, x0, :lo12:mail_cfg_focus
    ldr     w0, [x0]
    bl      mail_cfg_field
    mov     w1, #48
    mov     w2, w20
    bl      mail_edit_key
    b       mail_key_done
1:  adrp    x0, mail_cfg_focus
    add     x0, x0, :lo12:mail_cfg_focus
    ldr     w1, [x0]
    add     w1, w1, #1
    cmp     w1, #MAIL_CFG_FIELDS
    b.lt    3f
    mov     w1, #0
3:  str     w1, [x0]
    b       mail_key_done
2:  adrp    x0, mail_cfg_focus
    add     x0, x0, :lo12:mail_cfg_focus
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
    adrp    x0, mail_chat_input
    add     x0, x0, :lo12:mail_chat_input
    mov     w1, #128
    mov     w2, w20
    bl      mail_edit_key
    b       mail_key_done
mail_chat_send_line:
    adrp    x0, mail_sess
    add     x0, x0, :lo12:mail_sess
    ldr     w0, [x0]
    cmp     w0, #MAIL_SESS_CHAT
    b.ne    1f
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    1f
    adrp    x0, mail_chat_input
    add     x0, x0, :lo12:mail_chat_input
    ldrb    w0, [x0]
    cbz     w0, mail_key_done
    adrp    x0, mail_chat_input
    add     x0, x0, :lo12:mail_chat_input
    bl      mail_q_str
    mov     w0, #'\n'
    bl      mail_q_char
    bl      mail_q_flush
    adrp    x0, mail_chat_input
    add     x0, x0, :lo12:mail_chat_input
    strb    wzr, [x0]
    b       mail_key_done
1:  adrp    x0, mail_str_chat_not_conn
    add     x0, x0, :lo12:mail_str_chat_not_conn
    bl      mail_set_status
mail_key_done:
    adrp    x0, mail_dirty
    add     x0, x0, :lo12:mail_dirty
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
mail_lbl_smtp_ip:   .asciz "SMTP servidor"
mail_lbl_smtp_port: .asciz "SMTP porta"
mail_lbl_pop_ip:    .asciz "Receber servidor"
mail_lbl_pop_port:  .asciz "Receber porta"
mail_lbl_user:      .asciz "Usu\341rio"
mail_lbl_pass:      .asciz "Senha"
mail_lbl_from:      .asciz "De"
mail_lbl_chat_ip:   .asciz "Chat servidor"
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
mail_str_cfg_loaded:.asciz "Configura\347\343o carregada."
mail_str_cfg_none:  .asciz "Sem configura\347\343o guardada: preencha Config e toque em Salvar."
mail_str_cfg_saved: .asciz "Configura\347\343o guardada."
mail_str_cfg_save_err:.asciz "N\343o foi poss\355vel guardar a configura\347\343o (cart\343o SD?)."
mail_str_cfg_note:  .asciz "Portas seguras: enviar 465 ou 587; receber 993, 143 ou 995."
mail_str_cfg_note2: .asciz "Servidor pode ser nome (ex.: imap.exemplo.com) ou IP."
mail_str_cfg_note3: .asciz "A senha fica guardada no cart\343o. Alguns provedores pedem senha de aplicativo."
mail_str_cfg_bad_pop:.asciz "Configura\347\343o de recebimento incompleta (servidor/usu\341rio)."
mail_str_cfg_bad_smtp:.asciz "Configura\347\343o de envio incompleta (servidor/de)."
mail_str_cfg_bad_chat:.asciz "Configura\347\343o do chat incompleta (servidor)."
mail_str_dns_fail:  .asciz "N\343o foi poss\355vel encontrar o servidor (nome/DNS)."
mail_str_tls_connecting:.asciz "Conectando de forma segura..."
mail_str_empty:        .asciz ""
mail_str_tls_connected:.asciz "Conex\343o segura estabelecida."
mail_str_tls_fail:  .asciz "Falha na conex\343o segura. Nada foi enviado."
mail_str_tls_interrupted:.asciz "A conex\343o segura foi interrompida."
mail_str_cert_validade:.asciz "Certificado expirado ou ainda n\343o v\341lido (verifique data/hora)."
mail_str_cert_nome: .asciz "O certificado n\343o corresponde a este servidor."
mail_str_cert_confianca:.asciz "Certificado n\343o confi\341vel. Conex\343o recusada."
mail_str_starttls_missing:.asciz "O servidor n\343o oferece conex\343o segura. Nada foi enviado."
mail_str_starttls_refused:.asciz "O servidor recusou a conex\343o segura. Nada foi enviado."
mail_str_auth_missing:.asciz "O servidor n\343o oferece login compat\355vel. Senha n\343o enviada."
mail_str_clock_fail:.asciz "Data/hora por acertar: sem isso n\343o d\341 para verificar o certificado."
mail_str_cfg_bad_host:.asciz "Nome do servidor inv\341lido. Veja Config."
mail_str_auth_fail: .asciz "Login recusado (usu\341rio/senha de aplicativo?)."
mail_str_imap_err:  .asciz "O servidor de e-mail recusou o pedido."
mail_str_cap_starttls:.asciz "STARTTLS"
mail_str_cap_auth:  .asciz "AUTH"
mail_str_cap_login: .asciz "LOGIN"
mail_str_cap_plain: .asciz "PLAIN"
mail_str_smtp_ehlo: .asciz "EHLO pios.local\r\n"
mail_str_smtp_starttls:.asciz "STARTTLS\r\n"
mail_str_smtp_auth_login:.asciz "AUTH LOGIN\r\n"
mail_str_smtp_auth_plain:.asciz "AUTH PLAIN "
mail_str_imap_bye:  .asciz "* BYE"
mail_str_imap_ok:   .asciz "* OK"
mail_str_imap_preauth:.asciz "* PREAUTH"
mail_str_imap_starttls:.asciz "a001 STARTTLS\r\n"
mail_str_imap_login:.asciz "a002 LOGIN "
mail_str_imap_select:.asciz "a003 SELECT INBOX\r\n"
mail_str_imap_fetch:.asciz "a005 FETCH "
mail_str_imap_fetch2:.asciz " (BODY.PEEK[])\r\n"
mail_str_imap_logout:.asciz "a006 LOGOUT\r\n"
mail_str_imap_exists:.asciz " EXISTS"
mail_str_imap_a001_ok:.asciz "a001 OK"
mail_str_imap_a001_no:.asciz "a001 NO"
mail_str_imap_a001_bad:.asciz "a001 BAD"
mail_str_imap_a002_ok:.asciz "a002 OK"
mail_str_imap_a002_no:.asciz "a002 NO"
mail_str_imap_a002_bad:.asciz "a002 BAD"
mail_str_imap_a003_ok:.asciz "a003 OK"
mail_str_imap_a003_no:.asciz "a003 NO"
mail_str_imap_a003_bad:.asciz "a003 BAD"
mail_str_imap_a005_ok:.asciz "a005 OK"
mail_str_imap_a005_no:.asciz "a005 NO"
mail_str_imap_a005_bad:.asciz "a005 BAD"
mail_str_imap_a006_ok:.asciz "a006 OK"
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
mail_str_pop_err:   .asciz "Servidor recusou (usu\341rio/senha?)."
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
mail_str_smtp_err:  .asciz "Erro do servidor de envio, c\363digo "
mail_str_smtp_bad:  .asciz "Resposta do servidor de envio n\343o reconhecida."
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
mail_str_no_msgs:   .asciz "Sem mensagens. Toque em Receber."
mail_str_no_msgs2:  .asciz "Configure o servidor em Config."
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
mail_pop_received:.word 0
mail_chat_count:.word 0
mail_draw_app_id:.word 0
mail_cx:        .word 0
mail_cy:        .word 0
mail_cw:        .word 0
mail_ch:        .word 0
mail_rx_len:    .word 0
mail_rx_raw:    .word 0
mail_rx_raw_line:.word 0
mail_outq_len:  .word 0
mail_tls_active:.word 0
mail_tls_pending:.word 0
mail_tls_io_err:.word 0
mail_tls_upgraded:.word 0
mail_smtp_cap_starttls:.word 0
mail_smtp_cap_auth:.word 0
mail_imap_literal:.word 0
mail_imap_have: .word 0
.align 3
mail_sess_deadline:.quad 0
mail_sess_ip:   .space 4
mail_sess_host: .space 64
mail_auth_buf:  .space 256
mail_auth_plain_buf:.space 192
mail_status_buf:.space 96
mail_cfg_fields:.space MAIL_CFG_FIELDS*64
mail_cfg_file_buf:.space 1024
mail_cmp_to:    .space 64
mail_cmp_subject:.space 96
mail_cmp_body:  .space 1024
mail_chat_input:.space 128
mail_chat_hist: .space 24*100
mail_rx_line:   .space 8192
mail_rx_tmp:    .space 256
mail_draw_scratch:.space 128
mail_outq:      .space 8192
mail_store:     .space MAIL_MAX_MSGS*MAIL_MSG_STRIDE

.section .text,"ax",@progbits

// ============================================================
// mail_open_eml: x0=caminho .eml -> w0=0 ok / -1 erro
// Le o arquivo, importa para o email.db (Entrada, com
// deduplicacao por Message-ID) e abre em leitura HTML.
// ============================================================
mail_open_eml:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x19, x0
    bl      mail_ensure_init
    mov     x0, x19
    mov     w1, #MAIL_FOLDER_INBOX
    bl      mail_db_import_eml
    cmp     w0, #0
    b.lt    mail_eml_fail
    mov     w20, w0
    adrp    x0, mail_folder
    add     x0, x0, :lo12:mail_folder
    str     wzr, [x0]
    bl      mail_db_refresh_list
    mov     w0, w20
    bl      mail_open_message
    cbnz    w0, mail_eml_fail
    adrp    x0, mail_str_eml_ok
    add     x0, x0, :lo12:mail_str_eml_ok
    bl      mail_set_status
    mov     w0, #0
    b       mail_eml_done
mail_eml_fail:
    adrp    x0, mail_str_eml_fail
    add     x0, x0, :lo12:mail_str_eml_fail
    bl      mail_set_status
    mov     w0, #-1
mail_eml_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

.section .rodata,"a",@progbits
mail_str_eml_ok:      .asciz "Arquivo .eml importado e aberto."
mail_str_eml_fail:    .asciz "Nao foi possivel abrir o .eml."
.section .text,"ax",@progbits

// ---------- utilidades ----------
mail_memcpy:
    // x0=dst x1=src w2=len
    mov     w3, #0
1:  cmp     w3, w2
    b.ge    2f
    ldrb    w4, [x1, x3]
    strb    w4, [x0, x3]
    add     w3, w3, #1
    b       1b
2:  ret

mail_memmove:
    // x0=dst x1=src w2=len (sobreposicao segura)
    cmp     x0, x1
    b.eq    9f
    b.lt    mail_memcpy
    mov     w3, w2
1:  cbz     w3, 9f
    sub     w3, w3, #1
    ldrb    w4, [x1, x3]
    strb    w4, [x0, x3]
    b       1b
9:  ret

mail_memset:
    // x0=dst w1=byte w2=len
    mov     w3, #0
1:  cmp     w3, w2
    b.ge    2f
    strb    w1, [x0, x3]
    add     w3, w3, #1
    b       1b
2:  ret

mail_lower_c:
    cmp     w0, #'A'
    b.lt    1f
    cmp     w0, #'Z'
    b.gt    1f
    add     w0, w0, #32
1:  ret

// mail_streq_ci: x0,x1 -> w0=1 se iguais sem caixa
mail_streq_ci:
    mov     w2, #0
1:  ldrb    w3, [x0, x2]
    ldrb    w4, [x1, x2]
    cmp     w3, #'A'
    b.lt    2f
    cmp     w3, #'Z'
    b.gt    2f
    add     w3, w3, #32
2:  cmp     w4, #'A'
    b.lt    3f
    cmp     w4, #'Z'
    b.gt    3f
    add     w4, w4, #32
3:  cmp     w3, w4
    b.ne    8f
    cbz     w3, 9f
    add     w2, w2, #1
    b       1b
8:  mov     w0, #0
    ret
9:  mov     w0, #1
    ret

// mail_contains_ci: x0=texto x1=agulha -> w0=1
mail_contains_ci:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    ldrb    w0, [x20]
    cbz     w0, 9f
    mov     x0, x20
    bl      mail_strlen
    mov     w21, w0
    mov     w22, #0
1:  ldrb    w0, [x19, x22]
    cbz     w0, 8f
    add     x0, x19, w22, uxtw
    mov     x1, x20
    mov     w2, w21
    bl      mail_prefix_ci
    cbnz    w0, 9f
    add     w22, w22, #1
    b       1b
8:  mov     w0, #0
    b       10f
9:  mov     w0, #1
10: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_crc32: x0=ptr w1=len -> w0=crc32 (IEEE)
mail_crc32:
    mov     w2, #-1
    mov     w3, #0
1:  cmp     w3, w1
    b.ge    9f
    ldrb    w4, [x0, x3]
    eor     w2, w2, w4
    mov     w5, #8
2:  cbz     w5, 3f
    and     w6, w2, #1
    lsr     w2, w2, #1
    cbz     w6, 4f
    movz    w6, #33568
    movk    w6, #60856, lsl #16
    eor     w2, w2, w6
4:  sub     w5, w5, #1
    b       2b
3:  add     w3, w3, #1
    b       1b
9:  mvn     w0, w2
    ret

// mail_b64_val: w0=carater -> w0=0..63 ou -1
mail_b64_val:
    cmp     w0, #'A'
    b.lt    1f
    cmp     w0, #'Z'
    b.gt    1f
    sub     w0, w0, #'A'
    ret
1:  cmp     w0, #'a'
    b.lt    2f
    cmp     w0, #'z'
    b.gt    2f
    sub     w0, w0, #('a' - 26)
    ret
2:  cmp     w0, #'0'
    b.lt    3f
    cmp     w0, #'9'
    b.gt    3f
    sub     w0, w0, #('0' - 52)
    ret
3:  cmp     w0, #'+'
    b.ne    4f
    mov     w0, #62
    ret
4:  cmp     w0, #'/'
    b.ne    5f
    mov     w0, #63
    ret
5:  cmp     w0, #'-'
    b.ne    6f
    mov     w0, #62
    ret
6:  cmp     w0, #'_'
    b.ne    7f
    mov     w0, #63
    ret
7:  mov     w0, #-1
    ret

// mail_b64_decode: x0=src w1=len x2=dst w3=cap -> w0=escritos
mail_b64_decode:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    mov     w22, w3
    mov     w23, #0                 // lidos
    mov     w24, #0                 // escritos
    str     wzr, [sp, #56]          // acumulador
    str     wzr, [sp, #60]          // bits
1:  cmp     w23, w20
    b.ge    9f
    ldrb    w0, [x19, x23]
    add     w23, w23, #1
    cmp     w0, #'='
    b.eq    9f
    bl      mail_b64_val
    cmp     w0, #0
    b.lt    1b
    ldr     w1, [sp, #56]
    lsl     w1, w1, #6
    orr     w1, w1, w0
    str     w1, [sp, #56]
    ldr     w1, [sp, #60]
    add     w1, w1, #6
    str     w1, [sp, #60]
    cmp     w1, #8
    b.lt    1b
    sub     w1, w1, #8
    str     w1, [sp, #60]
    ldr     w2, [sp, #56]
    lsr     w2, w2, w1
    cmp     w24, w22
    b.ge    1b
    strb    w2, [x21, x24]
    add     w24, w24, #1
    b       1b
9:  mov     w0, w24
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

mail_hex_val:
    cmp     w0, #'0'
    b.lt    9f
    cmp     w0, #'9'
    b.gt    1f
    sub     w0, w0, #'0'
    ret
1:  cmp     w0, #'a'
    b.lt    2f
    cmp     w0, #'f'
    b.gt    2f
    sub     w0, w0, #('a' - 10)
    ret
2:  cmp     w0, #'A'
    b.lt    9f
    cmp     w0, #'F'
    b.gt    9f
    sub     w0, w0, #('A' - 10)
    ret
9:  mov     w0, #-1
    ret

// mail_qp_decode: x0=src w1=len x2=dst w3=cap w4=1 se
// underscore=espaco (encoded-word Q) -> w0=escritos
mail_qp_decode:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    mov     w22, w3
    str     w4, [sp, #56]
    mov     w23, #0
    mov     w24, #0
1:  cmp     w23, w20
    b.ge    9f
    ldrb    w0, [x19, x23]
    add     w23, w23, #1
    cmp     w0, #'='
    b.ne    5f
    // =XX ou quebra suave =\r\n / =\n
    cmp     w23, w20
    b.ge    9f
    ldrb    w0, [x19, x23]
    cmp     w0, #'\r'
    b.eq    2f
    cmp     w0, #'\n'
    b.ne    3f
    add     w23, w23, #1
    b       1b
2:  add     w23, w23, #1
    cmp     w23, w20
    b.ge    1b
    ldrb    w0, [x19, x23]
    cmp     w0, #'\n'
    b.ne    1b
    add     w23, w23, #1
    b       1b
3:  bl      mail_hex_val
    cmp     w0, #0
    b.lt    4f
    mov     w1, w0
    add     w23, w23, #1
    cmp     w23, w20
    b.ge    4f
    ldrb    w0, [x19, x23]
    str     w1, [sp, #60]
    bl      mail_hex_val
    cmp     w0, #0
    b.lt    4f
    ldr     w1, [sp, #60]
    lsl     w1, w1, #4
    orr     w0, w1, w0
    add     w23, w23, #1
    b       6f
4:  mov     w0, #'='
    b       6f
5:  cmp     w0, #'_'
    b.ne    6f
    ldr     w1, [sp, #56]
    cbz     w1, 6f
    mov     w0, #' '
6:  cmp     w24, w22
    b.ge    1b
    strb    w0, [x21, x24]
    add     w24, w24, #1
    b       1b
9:  mov     w0, w24
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mail_charset_convert: x0=src w1=len x2=dst w3=cap
// x4=charset -> w0=escritos (UTF-8)
mail_charset_convert:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    mov     w22, w3
    mov     x23, x4
    mov     w24, #0                 // latin1?
    cbz     x23, 1f
    ldrb    w0, [x23]
    cbz     w0, 1f
    mov     x0, x23
    adrp    x1, mail_cs_iso
    add     x1, x1, :lo12:mail_cs_iso
    bl      mail_contains_ci
    cbnz    w0, 2f
    mov     x0, x23
    adrp    x1, mail_cs_1252
    add     x1, x1, :lo12:mail_cs_1252
    bl      mail_contains_ci
    cbnz    w0, 2f
    mov     x0, x23
    adrp    x1, mail_cs_latin
    add     x1, x1, :lo12:mail_cs_latin
    bl      mail_contains_ci
    cbz     w0, 1f
2:  mov     w24, #1
1:  mov     w0, #0                  // i
    str     w0, [sp, #56]           // escritos
    str     w0, [sp, #60]           // i
3:  ldr     w0, [sp, #60]
    cmp     w0, w20
    b.ge    9f
    ldrb    w1, [x19, x0]
    add     w0, w0, #1
    str     w0, [sp, #60]
    cbz     w24, 4f
    cmp     w1, #128
    b.lt    4f
    // windows-1252 0x80..0x9F: mapeamento parcial
    cmp     w1, #0xA0
    b.ge    5f
    cmp     w1, #0x80
    b.ne    6f
    mov     w1, #0xA4               // euro -> moeda (fonte)
    b       5f
6:  cmp     w1, #0x91
    b.eq    7f
    cmp     w1, #0x92
    b.eq    7f
    cmp     w1, #0x93
    b.eq    8f
    cmp     w1, #0x94
    b.eq    8f
    cmp     w1, #0x96
    b.eq    10f
    cmp     w1, #0x97
    b.eq    10f
    cmp     w1, #0x85
    b.ne    11f
    mov     w1, #'.'
    b       4f
7:  mov     w1, #0x27
    b       4f
8:  mov     w1, #0x22
    b       4f
10: mov     w1, #'-'
    b       4f
11: mov     w1, #'?'
    b       4f
5:  ldr     w0, [sp, #56]
    add     w2, w0, #2
    cmp     w2, w22
    b.gt    9f
    lsr     w2, w1, #6
    orr     w2, w2, #0xC0
    strb    w2, [x21, x0]
    and     w2, w1, #0x3F
    orr     w2, w2, #0x80
    add     w0, w0, #1
    strb    w2, [x21, x0]
    add     w0, w0, #1
    str     w0, [sp, #56]
    b       3b
4:  ldr     w0, [sp, #56]
    cmp     w0, w22
    b.ge    9f
    strb    w1, [x21, x0]
    add     w0, w0, #1
    str     w0, [sp, #56]
    b       3b
9:  ldr     w0, [sp, #56]
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mail_decode_word: descodifica encoded-words num valor de
// cabecalho. x0=src x1=dst w2=cap -> w0=len (NUL posto)
mail_decode_word:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     w22, #0                 // escritos
    mov     w23, #0                 // i
mail_dw_loop:
    ldrb    w0, [x19, x23]
    cbz     w0, mail_dw_done
    cmp     w0, #'='
    b.ne    mail_dw_copy
    ldrb    w0, [x19, x23]
    add     w1, w23, #1
    ldrb    w0, [x19, x1]
    cmp     w0, #'?'
    b.ne    mail_dw_copy
    // procurar ?X? e ?=
    add     w24, w23, #2            // inicio charset
    mov     w25, w24
1:  ldrb    w0, [x19, x25]
    cbz     w0, mail_dw_copy
    cmp     w0, #'?'
    b.eq    2f
    add     w25, w25, #1
    sub     w0, w25, w24
    cmp     w0, #40
    b.gt    mail_dw_copy
    b       1b
2:  // charset w24..w25, codificacao em w25+1, '?' em w25+2
    add     w1, w25, #1
    ldrb    w26, [x19, x1]          // B/Q
    add     w1, w25, #2
    ldrb    w0, [x19, x1]
    cmp     w0, #'?'
    b.ne    mail_dw_copy
    add     w1, w25, #3             // inicio dados
    str     w1, [sp, #72]
    mov     w25, w1
3:  ldrb    w0, [x19, x25]
    cbz     w0, mail_dw_copy
    cmp     w0, #'?'
    b.ne    4f
    add     w1, w25, #1
    ldrb    w0, [x19, x1]
    cmp     w0, #'='
    b.eq    5f
4:  add     w25, w25, #1
    b       3b
5:  // copiar charset p/ buffer
    adrp    x0, mail_dw_charset
    add     x0, x0, :lo12:mail_dw_charset
    mov     w1, #0
6:  add     w2, w24, w1
    ldrb    w3, [x19, x2]
    cmp     w3, #'?'
    b.eq    7f
    cmp     w1, #39
    b.ge    7f
    strb    w3, [x0, x1]
    add     w1, w1, #1
    b       6b
7:  strb    wzr, [x0, x1]
    // descodificar dados p/ scratch
    ldr     w1, [sp, #72]
    add     x0, x19, w1, uxtw
    sub     w1, w25, w1
    adrp    x2, mail_dw_scratch
    add     x2, x2, :lo12:mail_dw_scratch
    mov     w3, #1024
    cmp     w26, #'B'
    b.eq    8f
    cmp     w26, #'b'
    b.eq    8f
    mov     w4, #1
    bl      mail_qp_decode
    b       9f
8:  bl      mail_b64_decode
9:  mov     w1, w0
    adrp    x0, mail_dw_scratch
    add     x0, x0, :lo12:mail_dw_scratch
    add     x2, x20, w22, uxtw
    sub     w3, w21, w22
    sub     w3, w3, #1
    adrp    x4, mail_dw_charset
    add     x4, x4, :lo12:mail_dw_charset
    bl      mail_charset_convert
    add     w22, w22, w0
    add     w23, w25, #2            // apos ?=
    // espaco entre encoded-words seguidos: saltar
    mov     w1, w23
10: ldrb    w0, [x19, x1]
    cmp     w0, #' '
    b.eq    11f
    cmp     w0, #9
    b.ne    mail_dw_loop
11: add     w1, w1, #1
    ldrb    w0, [x19, x1]
    cmp     w0, #'='
    b.ne    mail_dw_loop
    add     w2, w1, #1
    ldrb    w0, [x19, x2]
    cmp     w0, #'?'
    b.ne    mail_dw_loop
    mov     w23, w1
    b       mail_dw_loop
mail_dw_copy:
    ldrb    w0, [x19, x23]
    add     w23, w23, #1
    sub     w1, w21, #1
    cmp     w22, w1
    b.ge    mail_dw_loop
    strb    w0, [x20, x22]
    add     w22, w22, #1
    b       mail_dw_loop
mail_dw_done:
    strb    wzr, [x20, x22]
    mov     w0, w22
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ---------- parser MIME ----------
// mail_line_end: x0=ptr x1=fim -> x0=inicio linha seguinte
// (apos \n; =fim se nao houver)
mail_line_end:
1:  cmp     x0, x1
    b.ge    9f
    ldrb    w2, [x0]
    add     x0, x0, #1
    cmp     w2, #10
    b.ne    1b
9:  ret

// mail_trim_copy: x0=dst w1=cap x2=src x3=fim
// copia aparando espacos/aspas das pontas
mail_trim_copy:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    mov     x22, x3
1:  cmp     x21, x22
    b.ge    2f
    ldrb    w0, [x21]
    cmp     w0, #' '
    b.eq    3f
    cmp     w0, #9
    b.eq    3f
    cmp     w0, #13
    b.eq    3f
    cmp     w0, #10
    b.ne    2f
3:  add     x21, x21, #1
    b       1b
2:  cmp     x22, x21
    b.le    4f
    sub     x0, x22, #1
    ldrb    w0, [x0]
    cmp     w0, #' '
    b.eq    5f
    cmp     w0, #9
    b.eq    5f
    cmp     w0, #13
    b.eq    5f
    cmp     w0, #10
    b.eq    5f
    cmp     w0, #';'
    b.ne    4f
5:  sub     x22, x22, #1
    b       2b
4:  ldrb    w0, [x21]
    cmp     w0, #0x22
    b.ne    6f
    add     x21, x21, #1
    cmp     x22, x21
    b.le    6f
    sub     x0, x22, #1
    ldrb    w0, [x0]
    cmp     w0, #0x22
    b.ne    6f
    sub     x22, x22, #1
6:  mov     w0, #0
7:  add     x1, x21, w0, uxtw
    cmp     x1, x22
    b.ge    8f
    sub     w2, w20, #1
    cmp     w0, w2
    b.ge    8f
    ldrb    w2, [x1]
    strb    w2, [x19, x0]
    add     w0, w0, #1
    b       7b
8:  strb    wzr, [x19, x0]
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_hdr_param: x0=valor x1=nome x2=dst w3=cap -> w0=1
// procura ; nome=valor (aspas ou token)
mail_hdr_param:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     w22, w3
    mov     x0, x20
    bl      mail_strlen
    mov     w23, w0                 // len nome
    mov     w24, #0                 // i
1:  ldrb    w0, [x19, x24]
    cbz     w0, 8f
    add     x0, x19, w24, uxtw
    mov     x1, x20
    mov     w2, w23
    bl      mail_prefix_ci
    cbz     w0, 7f
    add     w1, w24, w23
2:  ldrb    w0, [x19, x1]
    cmp     w0, #' '
    b.eq    3f
    cmp     w0, #9
    b.ne    4f
3:  add     w1, w1, #1
    b       2b
4:  cmp     w0, #'='
    b.ne    7f
    add     w1, w1, #1
5:  ldrb    w0, [x19, x1]
    cmp     w0, #' '
    b.eq    6f
    cmp     w0, #9
    b.ne    9f
6:  add     w1, w1, #1
    b       5b
9:  // valor em w1 ate ; ou fim (aspas tratadas no trim)
    add     x2, x19, w1, uxtw
    mov     x3, x2
10: ldrb    w0, [x3]
    cbz     w0, 11f
    cmp     w0, #';'
    b.eq    11f
    add     x3, x3, #1
    b       10b
11: mov     x0, x21
    mov     w1, w22
    bl      mail_trim_copy
    mov     w0, #1
    b       12f
7:  add     w24, w24, #1
    b       1b
8:  strb    wzr, [x21]
    mov     w0, #0
12: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mail_parse_headers: x0=inicio x1=fim w2=profundidade
// -> x0=inicio corpo. Preenche mp_* e, na raiz, mail_hdr_*.
mail_parse_headers:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    str     w2, [sp, #72]
    // limpar mp_*
    adrp    x0, mp_ctype
    add     x0, x0, :lo12:mp_ctype
    strb    wzr, [x0]
    adrp    x0, mp_boundary
    add     x0, x0, :lo12:mp_boundary
    strb    wzr, [x0]
    adrp    x0, mp_encoding
    add     x0, x0, :lo12:mp_encoding
    strb    wzr, [x0]
    adrp    x0, mp_charset
    add     x0, x0, :lo12:mp_charset
    strb    wzr, [x0]
    adrp    x0, mp_filename
    add     x0, x0, :lo12:mp_filename
    strb    wzr, [x0]
    adrp    x0, mp_name
    add     x0, x0, :lo12:mp_name
    strb    wzr, [x0]
    adrp    x0, mp_cid
    add     x0, x0, :lo12:mp_cid
    strb    wzr, [x0]
    adrp    x0, mp_disposition
    add     x0, x0, :lo12:mp_disposition
    strb    wzr, [x0]
    adrp    x0, mp_hdr_name
    add     x0, x0, :lo12:mp_hdr_name
    strb    wzr, [x0]
    adrp    x0, mp_hdr_val
    add     x0, x0, :lo12:mp_hdr_val
    strb    wzr, [x0]
mail_ph_loop:
    cmp     x19, x20
    b.ge    mail_ph_done
    mov     x0, x19
    mov     x1, x20
    bl      mail_line_end
    mov     x21, x0                 // proxima linha
    mov     x22, x19                // fim linha (sem CRLF)
1:  cmp     x22, x21
    b.ge    2f
    ldrb    w0, [x22]
    cmp     w0, #10
    b.eq    2f
    cmp     w0, #13
    b.eq    2f
    add     x22, x22, #1
    b       1b
2:  cmp     x22, x19
    b.ne    3f
    // linha vazia: fim cabecalhos
    bl      mail_ph_process
    mov     x19, x21
    b       mail_ph_done
3:  ldrb    w0, [x19]
    cmp     w0, #' '
    b.eq    mail_ph_cont
    cmp     w0, #9
    b.eq    mail_ph_cont
    // novo cabecalho: processar anterior
    bl      mail_ph_process
    // nome ate ':'
    mov     x23, x19
4:  cmp     x23, x22
    b.ge    5f
    ldrb    w0, [x23]
    cmp     w0, #':'
    b.eq    5f
    add     x23, x23, #1
    b       4b
5:  adrp    x0, mp_hdr_name
    add     x0, x0, :lo12:mp_hdr_name
    mov     w1, #64
    mov     x2, x19
    mov     x3, x23
    bl      mail_trim_copy
    cmp     x23, x22
    b.ge    6f
    add     x23, x23, #1
6:  adrp    x0, mp_hdr_val
    add     x0, x0, :lo12:mp_hdr_val
    mov     w1, #1024
    mov     x2, x23
    mov     x3, x22
    bl      mail_trim_copy
    mov     x19, x21
    b       mail_ph_loop
mail_ph_cont:
    // continuacao: juntar com espaco
    adrp    x0, mp_hdr_val
    add     x0, x0, :lo12:mp_hdr_val
    bl      mail_strlen
    mov     w24, w0
    cmp     w24, #1000
    b.ge    9f
    adrp    x0, mp_hdr_val
    add     x0, x0, :lo12:mp_hdr_val
    mov     w1, #' '
    strb    w1, [x0, x24]
    add     w24, w24, #1
    add     x0, x0, w24, uxtw
    mov     w1, #1024
    sub     w1, w1, w24
    mov     x2, x19
    mov     x3, x22
    bl      mail_trim_copy
9:  mov     x19, x21
    b       mail_ph_loop
mail_ph_done:
    bl      mail_ph_process
    mov     x0, x19
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// mail_ph_process: aplica mp_hdr_name/val (profundidade em
// [sp,#72] do chamador - passado via global mp_depth)
mail_ph_process:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    adrp    x0, mp_hdr_name
    add     x0, x0, :lo12:mp_hdr_name
    ldrb    w0, [x0]
    cbz     w0, mail_ph_ret
    adrp    x19, mp_hdr_name
    add     x19, x19, :lo12:mp_hdr_name
    adrp    x20, mp_hdr_val
    add     x20, x20, :lo12:mp_hdr_val
    mov     x0, x19
    adrp    x1, mail_hn_ctype
    add     x1, x1, :lo12:mail_hn_ctype
    bl      mail_streq_ci
    cbnz    w0, mail_ph_ctype
    mov     x0, x19
    adrp    x1, mail_hn_encoding
    add     x1, x1, :lo12:mail_hn_encoding
    bl      mail_streq_ci
    cbnz    w0, mail_ph_encoding
    mov     x0, x19
    adrp    x1, mail_hn_disposition
    add     x1, x1, :lo12:mail_hn_disposition
    bl      mail_streq_ci
    cbnz    w0, mail_ph_disposition
    mov     x0, x19
    adrp    x1, mail_hn_cid
    add     x1, x1, :lo12:mail_hn_cid
    bl      mail_streq_ci
    cbnz    w0, mail_ph_cid
    adrp    x0, mp_depth
    add     x0, x0, :lo12:mp_depth
    ldr     w0, [x0]
    cbnz    w0, mail_ph_ret
    mov     x0, x19
    adrp    x1, mail_hn_subject
    add     x1, x1, :lo12:mail_hn_subject
    bl      mail_streq_ci
    cbnz    w0, mail_ph_subject
    mov     x0, x19
    adrp    x1, mail_hn_from
    add     x1, x1, :lo12:mail_hn_from
    bl      mail_streq_ci
    cbnz    w0, mail_ph_from
    mov     x0, x19
    adrp    x1, mail_hn_to
    add     x1, x1, :lo12:mail_hn_to
    bl      mail_streq_ci
    cbnz    w0, mail_ph_to
    mov     x0, x19
    adrp    x1, mail_hn_date
    add     x1, x1, :lo12:mail_hn_date
    bl      mail_streq_ci
    cbnz    w0, mail_ph_date
    mov     x0, x19
    adrp    x1, mail_hn_msgid
    add     x1, x1, :lo12:mail_hn_msgid
    bl      mail_streq_ci
    cbnz    w0, mail_ph_msgid
    b       mail_ph_ret
mail_ph_ctype:
    // tipo ate ';' em minusculas
    adrp    x0, mp_ctype
    add     x0, x0, :lo12:mp_ctype
    mov     w1, #0
1:  ldrb    w2, [x20, x1]
    cbz     w2, 2f
    cmp     w2, #';'
    b.eq    2f
    cmp     w2, #' '
    b.eq    3f
    cmp     w1, #120
    b.ge    2f
    mov     w3, w2
    cmp     w3, #'A'
    b.lt    4f
    cmp     w3, #'Z'
    b.gt    4f
    add     w3, w3, #32
4:  strb    w3, [x0, x1]
3:  add     w1, w1, #1
    b       1b
2:  strb    wzr, [x0, x1]
    mov     x0, x20
    adrp    x1, mail_p_boundary
    add     x1, x1, :lo12:mail_p_boundary
    adrp    x2, mp_boundary
    add     x2, x2, :lo12:mp_boundary
    mov     w3, #96
    bl      mail_hdr_param
    mov     x0, x20
    adrp    x1, mail_p_charset
    add     x1, x1, :lo12:mail_p_charset
    adrp    x2, mp_charset
    add     x2, x2, :lo12:mp_charset
    mov     w3, #32
    bl      mail_hdr_param
    mov     x0, x20
    adrp    x1, mail_p_name
    add     x1, x1, :lo12:mail_p_name
    adrp    x2, mp_name
    add     x2, x2, :lo12:mp_name
    mov     w3, #96
    bl      mail_hdr_param
    b       mail_ph_ret
mail_ph_encoding:
    adrp    x0, mp_encoding
    add     x0, x0, :lo12:mp_encoding
    mov     x1, x20
    mov     w2, #32
    bl      mail_strcpy
    b       mail_ph_ret
mail_ph_disposition:
    adrp    x0, mp_disposition
    add     x0, x0, :lo12:mp_disposition
    mov     w1, #0
1:  ldrb    w2, [x20, x1]
    cbz     w2, 2f
    cmp     w2, #';'
    b.eq    2f
    cmp     w1, #60
    b.ge    2f
    cmp     w2, #'A'
    b.lt    3f
    cmp     w2, #'Z'
    b.gt    3f
    add     w2, w2, #32
3:  strb    w2, [x0, x1]
    add     w1, w1, #1
    b       1b
2:  strb    wzr, [x0, x1]
    mov     x0, x20
    adrp    x1, mail_p_filename
    add     x1, x1, :lo12:mail_p_filename
    adrp    x2, mp_filename
    add     x2, x2, :lo12:mp_filename
    mov     w3, #96
    bl      mail_hdr_param
    cbnz    w0, mail_ph_ret
    mov     x0, x20
    adrp    x1, mail_p_filename_star
    add     x1, x1, :lo12:mail_p_filename_star
    adrp    x2, mp_filename
    add     x2, x2, :lo12:mp_filename
    mov     w3, #96
    bl      mail_hdr_param
    b       mail_ph_ret
mail_ph_cid:
    adrp    x0, mp_cid
    add     x0, x0, :lo12:mp_cid
    mov     w1, #64
    mov     x2, x20
    mov     x0, x20
    bl      mail_strlen
    add     x3, x20, w0, uxtw
    adrp    x0, mp_cid
    add     x0, x0, :lo12:mp_cid
    mov     w1, #64
    mov     x2, x20
    bl      mail_trim_copy
    // tirar <> das pontas
    adrp    x0, mp_cid
    add     x0, x0, :lo12:mp_cid
    ldrb    w1, [x0]
    cmp     w1, #'<'
    b.ne    1f
    mov     w1, #0
2:  add     w2, w1, #1
    ldrb    w3, [x0, x2]
    strb    w3, [x0, x1]
    cbz     w3, 1f
    add     w1, w1, #1
    b       2b
1:  adrp    x0, mp_cid
    add     x0, x0, :lo12:mp_cid
    bl      mail_strlen
    cbz     w0, mail_ph_ret
    sub     w0, w0, #1
    adrp    x1, mp_cid
    add     x1, x1, :lo12:mp_cid
    ldrb    w2, [x1, x0]
    cmp     w2, #'>'
    b.ne    mail_ph_ret
    strb    wzr, [x1, x0]
    b       mail_ph_ret
mail_ph_subject:
    mov     x0, x20
    adrp    x1, mail_hdr_subject
    add     x1, x1, :lo12:mail_hdr_subject
    mov     w2, #256
    bl      mail_decode_word
    b       mail_ph_ret
mail_ph_from:
    mov     x0, x20
    adrp    x1, mail_hdr_from
    add     x1, x1, :lo12:mail_hdr_from
    mov     w2, #192
    bl      mail_decode_word
    b       mail_ph_ret
mail_ph_to:
    mov     x0, x20
    adrp    x1, mail_hdr_to
    add     x1, x1, :lo12:mail_hdr_to
    mov     w2, #192
    bl      mail_decode_word
    b       mail_ph_ret
mail_ph_date:
    adrp    x0, mail_hdr_date
    add     x0, x0, :lo12:mail_hdr_date
    mov     x1, x20
    mov     w2, #96
    bl      mail_strcpy
    b       mail_ph_ret
mail_ph_msgid:
    adrp    x0, mail_hdr_msgid
    add     x0, x0, :lo12:mail_hdr_msgid
    mov     x1, x20
    mov     w2, #128
    bl      mail_strcpy
mail_ph_ret:
    adrp    x0, mp_hdr_name
    add     x0, x0, :lo12:mp_hdr_name
    strb    wzr, [x0]
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_decode_body: x0=inicio x1=fim x2=dst w3=cap
// usa mp_encoding -> w0=len descodificado (sem charset)
mail_decode_body:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    sub     w20, w1, w0
    mov     x21, x2
    mov     w22, w3
    adrp    x0, mp_encoding
    add     x0, x0, :lo12:mp_encoding
    adrp    x1, mail_enc_base64
    add     x1, x1, :lo12:mail_enc_base64
    bl      mail_contains_ci
    cbnz    w0, 1f
    adrp    x0, mp_encoding
    add     x0, x0, :lo12:mp_encoding
    adrp    x1, mail_enc_qp
    add     x1, x1, :lo12:mail_enc_qp
    bl      mail_contains_ci
    cbnz    w0, 2f
    // 7bit/8bit/binary/sem: copiar (CRLF -> LF)
    mov     w0, #0
    str     w0, [sp, #40]
    str     w0, [sp, #44]
3:  ldr     w0, [sp, #40]
    cmp     w0, w20
    b.ge    9f
    ldrb    w1, [x19, x0]
    add     w0, w0, #1
    str     w0, [sp, #40]
    cmp     w1, #13
    b.eq    3b
    ldr     w0, [sp, #44]
    cmp     w0, w22
    b.ge    3b
    strb    w1, [x21, x0]
    add     w0, w0, #1
    str     w0, [sp, #44]
    b       3b
9:  ldr     w0, [sp, #44]
    b       10f
1:  mov     x0, x19
    mov     w1, w20
    mov     x2, x21
    mov     w3, w22
    bl      mail_b64_decode
    b       10f
2:  mov     x0, x19
    mov     w1, w20
    mov     x2, x21
    mov     w3, w22
    mov     w4, #0
    bl      mail_qp_decode
10: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mail_add_attachment: x0=inicio corpo x1=fim w2=inline
mail_add_attachment:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    str     w2, [sp, #56]
    adrp    x0, mail_att_n
    add     x0, x0, :lo12:mail_att_n
    ldr     w21, [x0]
    cmp     w21, #MAIL_ATT_MAX
    b.ge    mail_att_ret
    mov     w0, #MAIL_ATT_STRIDE
    mul     w0, w21, w0
    adrp    x22, mail_atts
    add     x22, x22, :lo12:mail_atts
    add     x22, x22, w0, uxtw
    mov     x0, x22
    mov     w1, #0
    mov     w2, #MAIL_ATT_STRIDE
    bl      mail_memset
    // nome: filename, name, cid, ou gerado
    adrp    x0, mp_filename
    add     x0, x0, :lo12:mp_filename
    ldrb    w0, [x0]
    cbnz    w0, 1f
    adrp    x0, mp_name
    add     x0, x0, :lo12:mp_name
    ldrb    w0, [x0]
    cbnz    w0, 2f
    adrp    x0, mp_cid
    add     x0, x0, :lo12:mp_cid
    ldrb    w0, [x0]
    cbnz    w0, 3f
    adrp    x1, mail_str_att_default
    add     x1, x1, :lo12:mail_str_att_default
    b       4f
1:  adrp    x0, mp_filename
    add     x0, x0, :lo12:mp_filename
    adrp    x1, mail_dw_scratch
    add     x1, x1, :lo12:mail_dw_scratch
    mov     w2, #256
    bl      mail_decode_word
    adrp    x1, mail_dw_scratch
    add     x1, x1, :lo12:mail_dw_scratch
    b       4f
2:  adrp    x0, mp_name
    add     x0, x0, :lo12:mp_name
    adrp    x1, mail_dw_scratch
    add     x1, x1, :lo12:mail_dw_scratch
    mov     w2, #256
    bl      mail_decode_word
    adrp    x1, mail_dw_scratch
    add     x1, x1, :lo12:mail_dw_scratch
    b       4f
3:  adrp    x1, mp_cid
    add     x1, x1, :lo12:mp_cid
4:  // basename (tirar caminho)
    mov     x23, x1
    mov     w0, #0
5:  ldrb    w1, [x23, x0]
    cbz     w1, 6f
    cmp     w1, #'/'
    b.eq    7f
    cmp     w1, #92
    b.ne    8f
7:  add     x23, x23, w0, uxtw
    add     x23, x23, #1
    mov     w0, #-1
8:  add     w0, w0, #1
    b       5b
6:  mov     x0, x22
    mov     x1, x23
    mov     w2, #96
    bl      mail_strcpy
    add     x0, x22, #96
    adrp    x1, mp_ctype
    add     x1, x1, :lo12:mp_ctype
    ldrb    w2, [x1]
    cbnz    w2, 9f
    adrp    x1, mail_mime_octet
    add     x1, x1, :lo12:mail_mime_octet
9:  mov     w2, #64
    bl      mail_strcpy
    add     x0, x22, #160
    adrp    x1, mp_cid
    add     x1, x1, :lo12:mp_cid
    mov     w2, #64
    bl      mail_strcpy
    ldr     w0, [sp, #56]
    str     w0, [x22, #232]
    // descodificar para a pool
    adrp    x0, mail_att_pool_len
    add     x0, x0, :lo12:mail_att_pool_len
    ldr     w23, [x0]
    str     w23, [x22, #224]
    mov     w0, #MAIL_ATT_POOL_MAX
    sub     w24, w0, w23
    cmp     w24, #0
    b.le    10f
    mov     x0, x19
    mov     x1, x20
    adrp    x2, mail_att_pool
    add     x2, x2, :lo12:mail_att_pool
    add     x2, x2, w23, uxtw
    mov     w3, w24
    bl      mail_decode_body
    str     w0, [x22, #228]
    add     w23, w23, w0
    adrp    x0, mail_att_pool_len
    add     x0, x0, :lo12:mail_att_pool_len
    str     w23, [x0]
    b       11f
10: str     wzr, [x22, #228]
11: add     w21, w21, #1
    adrp    x0, mail_att_n
    add     x0, x0, :lo12:mail_att_n
    str     w21, [x0]
mail_att_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// mail_parse_part: x0=inicio x1=fim w2=profundidade
mail_parse_part:
    stp     x19, x20, [sp, #-192]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    adrp    x0, mp_depth
    add     x0, x0, :lo12:mp_depth
    str     w21, [x0]
    mov     x0, x19
    mov     x1, x20
    mov     w2, w21
    bl      mail_parse_headers
    mov     x22, x0                 // corpo
    // multipart?
    adrp    x0, mp_ctype
    add     x0, x0, :lo12:mp_ctype
    adrp    x1, mail_mime_multipart
    add     x1, x1, :lo12:mail_mime_multipart
    bl      mail_contains_ci
    cbz     w0, mail_pp_leaf
    adrp    x0, mp_boundary
    add     x0, x0, :lo12:mp_boundary
    ldrb    w0, [x0]
    cbz     w0, mail_pp_leaf
    cmp     w21, #4
    b.ge    mail_pp_leaf
    // guardar boundary na pilha (96B em sp+80)
    add     x0, sp, #80
    adrp    x1, mp_boundary
    add     x1, x1, :lo12:mp_boundary
    mov     w2, #96
    bl      mail_strcpy
    mov     x23, x22                // cursor
    mov     x24, #0                 // inicio segmento
mail_pp_scan:
    cmp     x23, x20
    b.ge    mail_pp_multi_done
    mov     x0, x23
    mov     x1, x20
    bl      mail_line_end
    mov     x25, x0                 // proxima linha
    // linha e delimitador?
    ldrb    w0, [x23]
    cmp     w0, #'-'
    b.ne    mail_pp_next
    ldrb    w0, [x23, #1]
    cmp     w0, #'-'
    b.ne    mail_pp_next
    add     x0, x23, #2
    add     x1, sp, #80
    add     x1, x1, #0
    mov     x2, #0
    // comparar boundary
    str     x25, [sp, #72]
    mov     x26, x0
    add     x0, sp, #80
    bl      mail_strlen
    mov     w2, w0
    mov     x0, x26
    add     x1, sp, #80
    bl      mail_prefix_ci
    ldr     x25, [sp, #72]
    cbz     w0, mail_pp_next
    // delimitador: fechar segmento anterior
    cbz     x24, mail_pp_seg_start
    mov     x1, x23
    // tirar CRLF antes do delimitador
1:  cmp     x1, x24
    b.le    2f
    sub     x0, x1, #1
    ldrb    w0, [x0]
    cmp     w0, #10
    b.eq    3f
    cmp     w0, #13
    b.ne    2f
3:  sub     x1, x1, #1
    b       1b
2:  mov     x0, x24
    add     w2, w21, #1
    str     x23, [sp, #72]
    str     x25, [sp, #176]
    bl      mail_parse_part
    ldr     x23, [sp, #72]
    ldr     x25, [sp, #176]
mail_pp_seg_start:
    // fim? "--" apos boundary
    add     x0, sp, #80
    bl      mail_strlen
    add     x1, x23, #2
    add     x1, x1, w0, uxtw
    ldrb    w0, [x1]
    cmp     w0, #'-'
    b.ne    4f
    ldrb    w0, [x1, #1]
    cmp     w0, #'-'
    b.eq    mail_pp_multi_done
4:  mov     x24, x25
    mov     x23, x25
    b       mail_pp_scan
mail_pp_next:
    mov     x23, x25
    b       mail_pp_scan
mail_pp_multi_done:
    b       mail_pp_ret
mail_pp_leaf:
    // texto/html/anexo
    adrp    x0, mp_disposition
    add     x0, x0, :lo12:mp_disposition
    adrp    x1, mail_disp_attachment
    add     x1, x1, :lo12:mail_disp_attachment
    bl      mail_contains_ci
    cbnz    w0, mail_pp_att
    adrp    x0, mp_cid
    add     x0, x0, :lo12:mp_cid
    ldrb    w0, [x0]
    cbnz    w0, mail_pp_inline
    adrp    x0, mp_filename
    add     x0, x0, :lo12:mp_filename
    ldrb    w0, [x0]
    cbnz    w0, mail_pp_att
    adrp    x0, mp_ctype
    add     x0, x0, :lo12:mp_ctype
    adrp    x1, mail_mime_text_html
    add     x1, x1, :lo12:mail_mime_text_html
    bl      mail_streq_ci
    cbnz    w0, mail_pp_html
    adrp    x0, mp_ctype
    add     x0, x0, :lo12:mp_ctype
    ldrb    w0, [x0]
    cbz     w0, mail_pp_text
    adrp    x0, mp_ctype
    add     x0, x0, :lo12:mp_ctype
    adrp    x1, mail_mime_text_plain
    add     x1, x1, :lo12:mail_mime_text_plain
    bl      mail_streq_ci
    cbnz    w0, mail_pp_text
    adrp    x0, mp_cid
    add     x0, x0, :lo12:mp_cid
    ldrb    w0, [x0]
    cbnz    w0, mail_pp_inline
    adrp    x0, mp_ctype
    add     x0, x0, :lo12:mp_ctype
    adrp    x1, mail_mime_image
    add     x1, x1, :lo12:mail_mime_image
    bl      mail_contains_ci
    cbnz    w0, mail_pp_inline
    // outro tipo sem nome: anexo generico
    b       mail_pp_att
mail_pp_inline:
    mov     x0, x22
    mov     x1, x20
    mov     w2, #1
    bl      mail_add_attachment
    b       mail_pp_ret
mail_pp_att:
    mov     x0, x22
    mov     x1, x20
    mov     w2, #0
    bl      mail_add_attachment
    b       mail_pp_ret
mail_pp_html:
    adrp    x0, mail_html_len
    add     x0, x0, :lo12:mail_html_len
    ldr     w0, [x0]
    cbnz    w0, mail_pp_ret         // primeiro HTML vence
    mov     x0, x22
    mov     x1, x20
    adrp    x2, mail_part_scratch
    add     x2, x2, :lo12:mail_part_scratch
    mov     w3, #MAIL_HTML_MAX
    bl      mail_decode_body
    mov     w1, w0
    adrp    x0, mail_part_scratch
    add     x0, x0, :lo12:mail_part_scratch
    adrp    x2, mail_html_buf
    add     x2, x2, :lo12:mail_html_buf
    mov     w3, #MAIL_HTML_MAX
    adrp    x4, mp_charset
    add     x4, x4, :lo12:mp_charset
    bl      mail_charset_convert
    adrp    x1, mail_html_len
    add     x1, x1, :lo12:mail_html_len
    str     w0, [x1]
    adrp    x1, mail_html_buf
    add     x1, x1, :lo12:mail_html_buf
    strb    wzr, [x1, x0]
    b       mail_pp_ret
mail_pp_text:
    adrp    x0, mail_text_len
    add     x0, x0, :lo12:mail_text_len
    ldr     w0, [x0]
    cbnz    w0, mail_pp_ret
    mov     x0, x22
    mov     x1, x20
    adrp    x2, mail_part_scratch
    add     x2, x2, :lo12:mail_part_scratch
    mov     w3, #MAIL_TEXT_MAX
    bl      mail_decode_body
    mov     w1, w0
    adrp    x0, mail_part_scratch
    add     x0, x0, :lo12:mail_part_scratch
    adrp    x2, mail_text_buf
    add     x2, x2, :lo12:mail_text_buf
    mov     w3, #MAIL_TEXT_MAX
    adrp    x4, mp_charset
    add     x4, x4, :lo12:mp_charset
    bl      mail_charset_convert
    adrp    x1, mail_text_len
    add     x1, x1, :lo12:mail_text_len
    str     w0, [x1]
    adrp    x1, mail_text_buf
    add     x1, x1, :lo12:mail_text_buf
    strb    wzr, [x1, x0]
mail_pp_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #192
    ret

// mail_parse_raw: x0=raw w1=len -> w0=0
mail_parse_raw:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, mail_hdr_subject
    add     x0, x0, :lo12:mail_hdr_subject
    strb    wzr, [x0]
    adrp    x0, mail_hdr_from
    add     x0, x0, :lo12:mail_hdr_from
    strb    wzr, [x0]
    adrp    x0, mail_hdr_to
    add     x0, x0, :lo12:mail_hdr_to
    strb    wzr, [x0]
    adrp    x0, mail_hdr_date
    add     x0, x0, :lo12:mail_hdr_date
    strb    wzr, [x0]
    adrp    x0, mail_hdr_msgid
    add     x0, x0, :lo12:mail_hdr_msgid
    strb    wzr, [x0]
    adrp    x0, mail_text_len
    add     x0, x0, :lo12:mail_text_len
    str     wzr, [x0]
    adrp    x0, mail_html_len
    add     x0, x0, :lo12:mail_html_len
    str     wzr, [x0]
    adrp    x0, mail_att_n
    add     x0, x0, :lo12:mail_att_n
    str     wzr, [x0]
    adrp    x0, mail_att_pool_len
    add     x0, x0, :lo12:mail_att_pool_len
    str     wzr, [x0]
    adrp    x0, mail_text_buf
    add     x0, x0, :lo12:mail_text_buf
    strb    wzr, [x0]
    adrp    x0, mail_html_buf
    add     x0, x0, :lo12:mail_html_buf
    strb    wzr, [x0]
    mov     x0, x19
    add     x1, x19, w20, uxtw
    mov     w2, #0
    bl      mail_parse_part
    // sem HTML: sintetizar do texto (escape + paragrafos)
    adrp    x0, mail_html_len
    add     x0, x0, :lo12:mail_html_len
    ldr     w0, [x0]
    cbnz    w0, 1f
    bl      mail_text_to_html
1:  adrp    x0, mail_text_len
    add     x0, x0, :lo12:mail_text_len
    ldr     w0, [x0]
    cbnz    w0, 2f
    // sem texto: derivar do HTML
    adrp    x0, mail_html_buf
    add     x0, x0, :lo12:mail_html_buf
    adrp    x1, mail_html_len
    add     x1, x1, :lo12:mail_html_len
    ldr     w1, [x1]
    adrp    x2, mail_text_buf
    add     x2, x2, :lo12:mail_text_buf
    mov     w3, #MAIL_TEXT_MAX
    bl      html_to_text
    adrp    x1, mail_text_len
    add     x1, x1, :lo12:mail_text_len
    str     w0, [x1]
2:  mov     w0, #0
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_text_to_html: mail_text_buf -> mail_html_buf
mail_text_to_html:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x19, mail_text_buf
    add     x19, x19, :lo12:mail_text_buf
    adrp    x0, mail_text_len
    add     x0, x0, :lo12:mail_text_len
    ldr     w20, [x0]
    adrp    x21, mail_html_buf
    add     x21, x21, :lo12:mail_html_buf
    mov     w22, #0                 // escritos
    adrp    x0, mail_str_html_pre_open
    add     x0, x0, :lo12:mail_str_html_pre_open
    bl      mail_t2h_puts
    mov     w0, #0
    str     w0, [sp, #40]
1:  ldr     w0, [sp, #40]
    cmp     w0, w20
    b.ge    9f
    ldrb    w1, [x19, x0]
    add     w0, w0, #1
    str     w0, [sp, #40]
    cmp     w1, #'&'
    b.ne    2f
    adrp    x0, mail_str_ent_amp
    add     x0, x0, :lo12:mail_str_ent_amp
    bl      mail_t2h_puts
    b       1b
2:  cmp     w1, #'<'
    b.ne    3f
    adrp    x0, mail_str_ent_lt
    add     x0, x0, :lo12:mail_str_ent_lt
    bl      mail_t2h_puts
    b       1b
3:  cmp     w1, #'>'
    b.ne    4f
    adrp    x0, mail_str_ent_gt
    add     x0, x0, :lo12:mail_str_ent_gt
    bl      mail_t2h_puts
    b       1b
4:  movz    w3, #65472
    movk    w3, #1, lsl #16
    cmp     w22, w3
    b.ge    9f
    strb    w1, [x21, x22]
    add     w22, w22, #1
    b       1b
9:  adrp    x0, mail_str_html_pre_close
    add     x0, x0, :lo12:mail_str_html_pre_close
    bl      mail_t2h_puts
    strb    wzr, [x21, x22]
    adrp    x0, mail_html_len
    add     x0, x0, :lo12:mail_html_len
    str     w22, [x0]
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_t2h_puts: x0=str (usa x21/w22 do chamador)
mail_t2h_puts:
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    movz    w3, #65472
    movk    w3, #1, lsl #16
    cmp     w22, w3
    b.ge    2f
    strb    w2, [x21, x22]
    add     w22, w22, #1
    add     w1, w1, #1
    b       1b
2:  ret

// acessores de anexos recebidos
mail_att_entry:
    // w0=i -> x0=ptr ou 0
    adrp    x1, mail_att_n
    add     x1, x1, :lo12:mail_att_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    1f
    cmp     w0, #0
    b.lt    1f
    mov     w1, #MAIL_ATT_STRIDE
    mul     w0, w0, w1
    adrp    x1, mail_atts
    add     x1, x1, :lo12:mail_atts
    add     x0, x1, w0, uxtw
    ret
1:  mov     x0, #0
    ret

mail_att_count:
    adrp    x0, mail_att_n
    add     x0, x0, :lo12:mail_att_n
    ldr     w0, [x0]
    ret

mail_att_name:
    stp     x19, x30, [sp, #-16]!
    bl      mail_att_entry
    ldp     x19, x30, [sp], #16
    ret

mail_att_mime:
    stp     x19, x30, [sp, #-16]!
    bl      mail_att_entry
    cbz     x0, 1f
    add     x0, x0, #96
1:  ldp     x19, x30, [sp], #16
    ret

mail_att_cid:
    stp     x19, x30, [sp, #-16]!
    bl      mail_att_entry
    cbz     x0, 1f
    add     x0, x0, #160
1:  ldp     x19, x30, [sp], #16
    ret

// mail_att_data: w0=i -> x0=ptr w1=len
mail_att_data:
    stp     x19, x30, [sp, #-16]!
    bl      mail_att_entry
    cbz     x0, 1f
    ldr     w1, [x0, #228]
    ldr     w2, [x0, #224]
    adrp    x0, mail_att_pool
    add     x0, x0, :lo12:mail_att_pool
    add     x0, x0, w2, uxtw
    b       2f
1:  mov     w1, #0
2:  ldp     x19, x30, [sp], #16
    ret

// ---------- composicao: anexos + builder MIME ----------
// mail_mime_for_name: x0=nome -> x0=mime
mail_mime_for_name:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    bl      mail_strlen
    mov     w20, w0
    mov     w21, #-1                // posicao do ponto
    mov     w0, #0
1:  cmp     w0, w20
    b.ge    2f
    ldrb    w1, [x19, x0]
    cmp     w1, #'.'
    b.ne    3f
    mov     w21, w0
3:  add     w0, w0, #1
    b       1b
2:  cmp     w21, #0
    b.lt    mail_mime_default
    add     x19, x19, w21, uxtw
    add     x19, x19, #1            // extensao
    adrp    x0, mail_mime_table
    add     x0, x0, :lo12:mail_mime_table
4:  ldr     x1, [x0]
    cbz     x1, mail_mime_default
    str     x0, [sp, #32]
    mov     x0, x19
    bl      mail_streq_ci
    mov     w2, w0
    ldr     x0, [sp, #32]
    cbnz    w2, 5f
    add     x0, x0, #16
    b       4b
5:  ldr     x0, [x0, #8]
    b       6f
mail_mime_default:
    adrp    x0, mail_mime_octet
    add     x0, x0, :lo12:mail_mime_octet
6:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

mail_compose_att_count:
    adrp    x0, mail_cmp_att_n
    add     x0, x0, :lo12:mail_cmp_att_n
    ldr     w0, [x0]
    ret

// mail_compose_att_info: w0=i -> x0=nome w1=tamanho x2=caminho
mail_compose_att_info:
    adrp    x1, mail_cmp_att_n
    add     x1, x1, :lo12:mail_cmp_att_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    1f
    mov     w1, #MAIL_CMP_ATT_STRIDE
    mul     w0, w0, w1
    adrp    x1, mail_cmp_atts
    add     x1, x1, :lo12:mail_cmp_atts
    add     x0, x1, w0, uxtw
    ldr     w1, [x0, #224]
    add     x2, x0, #96
    ret
1:  mov     x0, #0
    mov     w1, #0
    mov     x2, #0
    ret

// mail_compose_add_attachment: x0=caminho
// -> w0=0 ok, -1 nao le, -2 cheio/grande
mail_compose_add_attachment:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    adrp    x0, mail_cmp_att_n
    add     x0, x0, :lo12:mail_cmp_att_n
    ldr     w20, [x0]
    cmp     w20, #MAIL_CMP_ATT_MAX
    b.ge    8f
    adrp    x0, mail_cmp_att_pool_len
    add     x0, x0, :lo12:mail_cmp_att_pool_len
    ldr     w21, [x0]
    mov     w0, #MAIL_ATT_POOL_MAX
    sub     w22, w0, w21
    cmp     w22, #MAIL_CMP_ATT_EACH
    b.le    1f
    mov     w22, #MAIL_CMP_ATT_EACH
1:  cmp     w22, #0
    b.le    8f
    mov     x0, x19
    adrp    x1, mail_cmp_att_pool
    add     x1, x1, :lo12:mail_cmp_att_pool
    add     x1, x1, w21, uxtw
    mov     w2, w22
    bl      fs_read_path
    cmp     w0, #0
    b.lt    7f
    str     w0, [sp, #40]           // tamanho
    mov     w0, #MAIL_CMP_ATT_STRIDE
    mul     w0, w20, w0
    adrp    x22, mail_cmp_atts
    add     x22, x22, :lo12:mail_cmp_atts
    add     x22, x22, w0, uxtw
    mov     x0, x22
    mov     w1, #0
    mov     w2, #MAIL_CMP_ATT_STRIDE
    bl      mail_memset
    // nome base
    mov     x0, x19
    bl      mail_strlen
    mov     w1, w0
2:  cbz     w1, 3f
    sub     w1, w1, #1
    ldrb    w2, [x19, x1]
    cmp     w2, #'/'
    b.ne    2b
    add     w1, w1, #1
3:  add     x1, x19, w1, uxtw
    mov     x0, x22
    mov     w2, #96
    bl      mail_strcpy
    add     x0, x22, #96
    mov     x1, x19
    mov     w2, #128
    bl      mail_strcpy
    ldr     w0, [sp, #40]
    str     w0, [x22, #224]
    str     w21, [x22, #228]
    add     w21, w21, w0
    adrp    x0, mail_cmp_att_pool_len
    add     x0, x0, :lo12:mail_cmp_att_pool_len
    str     w21, [x0]
    add     w20, w20, #1
    adrp    x0, mail_cmp_att_n
    add     x0, x0, :lo12:mail_cmp_att_n
    str     w20, [x0]
    mov     w0, #0
    b       9f
7:  mov     w0, #-1
    b       9f
8:  mov     w0, #-2
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mail_compose_remove_attachment: w0=i
mail_compose_remove_attachment:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    adrp    x0, mail_cmp_att_n
    add     x0, x0, :lo12:mail_cmp_att_n
    ldr     w20, [x0]
    cmp     w19, w20
    b.ge    9f
    cmp     w19, #0
    b.lt    9f
    mov     w0, #MAIL_CMP_ATT_STRIDE
    mul     w0, w19, w0
    adrp    x21, mail_cmp_atts
    add     x21, x21, :lo12:mail_cmp_atts
    add     x21, x21, w0, uxtw
    ldr     w22, [x21, #224]         // tamanho removido
    ldr     w0, [x21, #228]         // offset pool
    str     w0, [sp, #40]
    // compactar pool
    adrp    x1, mail_cmp_att_pool_len
    add     x1, x1, :lo12:mail_cmp_att_pool_len
    ldr     w1, [x1]
    sub     w2, w1, w0
    sub     w2, w2, w22
    adrp    x0, mail_cmp_att_pool
    add     x0, x0, :lo12:mail_cmp_att_pool
    ldr     w3, [sp, #40]
    add     x0, x0, w3, uxtw
    add     x1, x0, w22, uxtw
    bl      mail_memmove
    adrp    x0, mail_cmp_att_pool_len
    add     x0, x0, :lo12:mail_cmp_att_pool_len
    ldr     w1, [x0]
    sub     w1, w1, w22
    str     w1, [x0]
    // deslocar entradas seguintes e ajustar offsets
    add     w19, w19, #1
1:  cmp     w19, w20
    b.ge    2f
    mov     w0, #MAIL_CMP_ATT_STRIDE
    mul     w0, w19, w0
    adrp    x1, mail_cmp_atts
    add     x1, x1, :lo12:mail_cmp_atts
    add     x1, x1, w0, uxtw
    sub     x0, x1, #MAIL_CMP_ATT_STRIDE
    mov     w2, #MAIL_CMP_ATT_STRIDE
    bl      mail_memcpy
    sub     x0, x1, #MAIL_CMP_ATT_STRIDE
    ldr     w1, [x0, #228]
    sub     w1, w1, w22
    str     w1, [x0, #228]
    add     w19, w19, #1
    b       1b
2:  sub     w20, w20, #1
    adrp    x0, mail_cmp_att_n
    add     x0, x0, :lo12:mail_cmp_att_n
    str     w20, [x0]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

mail_compose_clear_attachments:
    adrp    x0, mail_cmp_att_n
    add     x0, x0, :lo12:mail_cmp_att_n
    str     wzr, [x0]
    adrp    x0, mail_cmp_att_pool_len
    add     x0, x0, :lo12:mail_cmp_att_pool_len
    str     wzr, [x0]
    ret

// ---------- builder ----------
// mb_putc/mb_puts/mb_put_mem sobre mail_build_buf
mb_putc:
    adrp    x1, mail_build_len
    add     x1, x1, :lo12:mail_build_len
    ldr     w2, [x1]
    mov     w3, #1048576
    sub     w3, w3, #1
    cmp     w2, w3
    b.ge    1f
    adrp    x3, mail_build_buf
    add     x3, x3, :lo12:mail_build_buf
    strb    w0, [x3, x2]
    add     w2, w2, #1
    str     w2, [x1]
1:  ret

mb_puts:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, #0
1:  ldrb    w0, [x19, x20]
    cbz     w0, 2f
    bl      mb_putc
    add     w20, w20, #1
    b       1b
2:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

mb_put_dec:
    // w0=numero
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x0, mail_num_buf
    add     x0, x0, :lo12:mail_num_buf
    mov     w1, #0
    cmp     w19, #0
    b.ne    1f
    mov     w2, #'0'
    strb    w2, [x0]
    mov     w1, #1
    b       3f
1:  cbz     w19, 2f
    mov     w2, #10
    udiv    w3, w19, w2
    msub    w4, w3, w2, w19
    add     w4, w4, #'0'
    strb    w4, [x0, x1]
    add     w1, w1, #1
    mov     w19, w3
    b       1b
2:  // inverter
    mov     w20, w1
    lsr     w1, w1, #1
    mov     w2, #0
4:  cmp     w2, w1
    b.ge    5f
    sub     w3, w20, w2
    sub     w3, w3, #1
    ldrb    w4, [x0, x2]
    ldrb    w5, [x0, x3]
    strb    w5, [x0, x2]
    strb    w4, [x0, x3]
    add     w2, w2, #1
    b       4b
5:  mov     w1, w20
3:  strb    wzr, [x0, x1]
    bl      mb_puts
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mb_put_dec2: w0=0..99 com zero a esquerda
mb_put_dec2:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cmp     w19, #10
    b.ge    1f
    mov     w0, #'0'
    bl      mb_putc
1:  mov     w0, w19
    bl      mb_put_dec
    ldp     x19, x30, [sp], #16
    ret

// mb_put_b64: x0=ptr w1=len (linhas de 76 + CRLF;
// mb_b64_oneline=1 suprime CRLF, p/ encoded-word)
mb_put_b64:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     w21, #0                 // i
    mov     w22, #0                 // coluna
1:  cmp     w21, w20
    b.ge    9f
    sub     w0, w20, w21
    cmp     w0, #3
    b.le    2f
    mov     w0, #3
2:  str     w0, [sp, #40]           // n bytes grupo
    ldrb    w1, [x19, x21]
    lsl     w1, w1, #16
    cmp     w0, #2
    b.lt    3f
    add     w2, w21, #1
    ldrb    w2, [x19, x2]
    lsl     w2, w2, #8
    orr     w1, w1, w2
3:  cmp     w0, #3
    b.lt    4f
    add     w2, w21, #2
    ldrb    w2, [x19, x2]
    orr     w1, w1, w2
4:  str     w1, [sp, #44]
    mov     w0, #0
    str     w0, [sp, #48]
5:  ldr     w0, [sp, #48]
    cmp     w0, #4
    b.ge    8f
    ldr     w1, [sp, #40]
    add     w2, w1, #1
    cmp     w0, w2
    b.lt    6f
    mov     w0, #'='
    bl      mb_putc
    b       7f
6:  mov     w2, #18
    ldr     w3, [sp, #48]
    mov     w4, #6
    mul     w3, w3, w4
    sub     w2, w2, w3
    ldr     w1, [sp, #44]
    lsr     w1, w1, w2
    and     w1, w1, #63
    adrp    x0, mail_b64_alphabet
    add     x0, x0, :lo12:mail_b64_alphabet
    ldrb    w0, [x0, x1]
    bl      mb_putc
7:  add     w22, w22, #1
    adrp    x0, mb_b64_oneline
    add     x0, x0, :lo12:mb_b64_oneline
    ldr     w0, [x0]
    cbnz    w0, 10f
    cmp     w22, #76
    b.lt    10f
    adrp    x0, mail_str_crlf
    add     x0, x0, :lo12:mail_str_crlf
    bl      mb_puts
    mov     w22, #0
10: ldr     w0, [sp, #48]
    add     w0, w0, #1
    str     w0, [sp, #48]
    b       5b
8:  ldr     w0, [sp, #40]
    add     w21, w21, w0
    b       1b
9:  adrp    x0, mb_b64_oneline
    add     x0, x0, :lo12:mb_b64_oneline
    ldr     w0, [x0]
    cbnz    w0, 11f
    cbz     w22, 11f
    adrp    x0, mail_str_crlf
    add     x0, x0, :lo12:mail_str_crlf
    bl      mb_puts
11: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mb_put_header_value: x0=valor (encoded-word se nao-ASCII)
mb_put_header_value:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     w20, #0
    mov     w21, #0                 // tem nao-ascii?
1:  ldrb    w0, [x19, x20]
    cbz     w0, 2f
    cmp     w0, #128
    b.lt    3f
    mov     w21, #1
3:  add     w20, w20, #1
    b       1b
2:  cbz     w21, 4f
    adrp    x0, mail_str_ew_open
    add     x0, x0, :lo12:mail_str_ew_open
    bl      mb_puts
    adrp    x0, mb_b64_oneline
    add     x0, x0, :lo12:mb_b64_oneline
    mov     w1, #1
    str     w1, [x0]
    mov     x0, x19
    mov     w1, w20
    bl      mb_put_b64
    adrp    x0, mb_b64_oneline
    add     x0, x0, :lo12:mb_b64_oneline
    str     wzr, [x0]
    adrp    x0, mail_str_ew_close
    add     x0, x0, :lo12:mail_str_ew_close
    bl      mb_puts
    b       5f
4:  mov     x0, x19
    bl      mb_puts
5:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_now_parts: -> w0=ano w1=mes w2=dia w3=hora w4=min w5=seg
// base cal_base_* + clock_offset + uptime (apps.S)
mail_now_parts:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    bl      uptime_seconds
    adrp    x1, clock_offset
    add     x1, x1, :lo12:clock_offset
    ldr     x1, [x1]
    add     x19, x0, x1             // segundos desde base 00:00
    movz    x1, #20864
    movk    x1, #1, lsl #16
    udiv    x20, x19, x1            // dias
    msub    x19, x20, x1, x19
    mov     x1, #3600
    udiv    x21, x19, x1
    msub    x19, x21, x1, x19
    mov     x1, #60
    udiv    x2, x19, x1
    msub    x3, x2, x1, x19
    str     w21, [sp, #32]
    str     w2, [sp, #36]
    str     w3, [sp, #40]
    adrp    x0, cal_base_year
    add     x0, x0, :lo12:cal_base_year
    ldr     w0, [x0]
    adrp    x1, cal_base_month
    add     x1, x1, :lo12:cal_base_month
    ldr     w1, [x1]
    adrp    x2, cal_base_day
    add     x2, x2, :lo12:cal_base_day
    ldr     w2, [x2]
    // avancar x20 dias (simples, meses de 30/31/fev 28)
1:  cbz     x20, 9f
    sub     x20, x20, #1
    add     w2, w2, #1
    // dias do mes w1
    mov     w3, #31
    cmp     w1, #4
    b.eq    2f
    cmp     w1, #6
    b.eq    2f
    cmp     w1, #9
    b.eq    2f
    cmp     w1, #11
    b.ne    3f
2:  mov     w3, #30
    b       4f
3:  cmp     w1, #2
    b.ne    4f
    mov     w3, #28
    and     w4, w0, #3
    cbnz    w4, 4f
    mov     w3, #29
4:  cmp     w2, w3
    b.le    1b
    mov     w2, #1
    add     w1, w1, #1
    cmp     w1, #12
    b.le    1b
    mov     w1, #1
    add     w0, w0, #1
    b       1b
9:  ldr     w3, [sp, #32]
    ldr     w4, [sp, #36]
    ldr     w5, [sp, #40]
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_date_sortable: x0=str Date -> x0=AAAAMMDDHHMMSS (u64)
mail_date_sortable:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    // ano: primeiro numero de 4 digitos
    mov     w20, #0
    mov     w21, #0                 // ano
    mov     w22, #1                 // mes
    mov     w23, #1                 // dia
1:  ldrb    w0, [x19, x20]
    cbz     w0, 2f
    cmp     w0, #'0'
    b.lt    3f
    cmp     w0, #'9'
    b.gt    3f
    // contar digitos seguidos
    mov     w1, #0
    mov     w2, #0
4:  add     w3, w20, w1
    ldrb    w4, [x19, x3]
    cmp     w4, #'0'
    b.lt    5f
    cmp     w4, #'9'
    b.gt    5f
    sub     w4, w4, #'0'
    mov     w5, #10
    mul     w2, w2, w5
    add     w2, w2, w4
    add     w1, w1, #1
    b       4b
5:  cmp     w1, #4
    b.ne    6f
    mov     w21, w2
    b       2f
6:  cmp     w1, #2
    b.gt    7f
    cmp     w23, #1
    b.ne    7f
    cmp     w2, #31
    b.gt    7f
    cmp     w2, #1
    b.lt    7f
    mov     w23, w2
7:  add     w20, w20, w1
    b       1b
3:  add     w20, w20, #1
    b       1b
2:  // mes pelo nome
    adrp    x0, mail_month_names
    add     x0, x0, :lo12:mail_month_names
    mov     w1, #1
8:  cmp     w1, #12
    b.gt    9f
    str     w1, [sp, #48]
    str     x0, [sp, #56]
    mov     x1, x0
    mov     x0, x19
    bl      mail_contains_ci
    ldr     w1, [sp, #48]
    ldr     x0, [sp, #56]
    cbnz    w0, 10f
    add     x0, x0, #4
    add     w1, w1, #1
    b       8b
10: mov     w22, w1
9:  cmp     w21, #0
    b.ne    11f
    mov     w21, #2026
11: mov     x0, #10000
    mul     x0, x21, x0
    mov     x1, #100
    mul     x1, x22, x1
    add     x0, x0, x1
    add     x0, x0, w23, uxtw
    movz    x1, #16960
    movk    x1, #15, lsl #16
    mul     x0, x0, x1
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mail_build_message: usa mail_cmp_to/subject + hdoc +
// anexos de composicao -> w0=len em mail_build_buf
mail_build_message:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adrp    x0, mail_build_len
    add     x0, x0, :lo12:mail_build_len
    str     wzr, [x0]
    // serializar corpos
    adrp    x0, mail_ser_text
    add     x0, x0, :lo12:mail_ser_text
    mov     w1, #16384
    bl      hdoc_serialize_text
    str     w0, [sp, #56]
    adrp    x0, mail_ser_html
    add     x0, x0, :lo12:mail_ser_html
    mov     w1, #24576
    bl      hdoc_serialize_html
    str     w0, [sp, #60]
    // fronteiras unicas por contador+tempo
    adrp    x0, mail_boundary_ctr
    add     x0, x0, :lo12:mail_boundary_ctr
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    bl      net_now_ms
    adrp    x1, mail_boundary_seed
    add     x1, x1, :lo12:mail_boundary_seed
    str     x0, [x1]
    // From
    adrp    x0, mail_str_hdr_from_sp
    add     x0, x0, :lo12:mail_str_hdr_from_sp
    bl      mb_puts
    mov     w0, #6
    bl      mail_cfg_field
    ldrb    w1, [x0]
    cbnz    w1, 1f
    mov     w0, #4
    bl      mail_cfg_field
1:  bl      mb_puts
    adrp    x0, mail_str_crlf
    add     x0, x0, :lo12:mail_str_crlf
    bl      mb_puts
    adrp    x0, mail_str_hdr_to_sp
    add     x0, x0, :lo12:mail_str_hdr_to_sp
    bl      mb_puts
    adrp    x0, mail_cmp_to
    add     x0, x0, :lo12:mail_cmp_to
    bl      mb_puts
    adrp    x0, mail_str_crlf
    add     x0, x0, :lo12:mail_str_crlf
    bl      mb_puts
    adrp    x0, mail_str_hdr_subject_sp
    add     x0, x0, :lo12:mail_str_hdr_subject_sp
    bl      mb_puts
    adrp    x0, mail_cmp_subject
    add     x0, x0, :lo12:mail_cmp_subject
    bl      mb_put_header_value
    adrp    x0, mail_str_crlf
    add     x0, x0, :lo12:mail_str_crlf
    bl      mb_puts
    // Date
    adrp    x0, mail_str_hdr_date
    add     x0, x0, :lo12:mail_str_hdr_date
    bl      mb_puts
    bl      mail_now_parts
    str     w0, [sp, #64]
    str     w1, [sp, #68]
    str     w2, [sp, #72]
    str     w3, [sp, #76]
    // dia mes ano
    mov     w0, w2
    bl      mb_put_dec
    mov     w0, #' '
    bl      mb_putc
    ldr     w1, [sp, #68]
    sub     w1, w1, #1
    adrp    x0, mail_month_names
    add     x0, x0, :lo12:mail_month_names
    add     x0, x0, w1, uxtw #2
    bl      mb_puts
    mov     w0, #' '
    bl      mb_putc
    ldr     w0, [sp, #64]
    bl      mb_put_dec
    mov     w0, #' '
    bl      mb_putc
    ldr     w0, [sp, #76]
    bl      mb_put_dec2
    mov     w0, #':'
    bl      mb_putc
    // minutos/segundos perdidos apos chamadas: reler
    bl      mail_now_parts
    mov     w0, w4
    bl      mb_put_dec2
    mov     w0, #':'
    bl      mb_putc
    bl      mail_now_parts
    mov     w0, w5
    bl      mb_put_dec2
    adrp    x0, mail_str_date_tz
    add     x0, x0, :lo12:mail_str_date_tz
    bl      mb_puts
    // Message-ID
    adrp    x0, mail_str_hdr_msgid
    add     x0, x0, :lo12:mail_str_hdr_msgid
    bl      mb_puts
    adrp    x0, mail_boundary_seed
    add     x0, x0, :lo12:mail_boundary_seed
    ldr     x0, [x0]
    mov     w0, w0
    bl      mb_put_dec
    adrp    x0, mail_str_msgid_domain
    add     x0, x0, :lo12:mail_str_msgid_domain
    bl      mb_puts
    adrp    x0, mail_str_mime_version
    add     x0, x0, :lo12:mail_str_mime_version
    bl      mb_puts
    // Content-Type principal
    adrp    x0, mail_cmp_att_n
    add     x0, x0, :lo12:mail_cmp_att_n
    ldr     w19, [x0]
    cbz     w19, mail_bm_alt_only
    adrp    x0, mail_str_ct_mixed
    add     x0, x0, :lo12:mail_str_ct_mixed
    bl      mb_puts
    mov     w0, #1
    bl      mb_put_boundary_name
    adrp    x0, mail_str_quote_crlf2
    add     x0, x0, :lo12:mail_str_quote_crlf2
    bl      mb_puts
    mov     w0, #1
    bl      mb_put_delimiter
mail_bm_alt_only:
    adrp    x0, mail_str_ct_alt
    add     x0, x0, :lo12:mail_str_ct_alt
    bl      mb_puts
    mov     w0, #2
    bl      mb_put_boundary_name
    adrp    x0, mail_str_quote_crlf2
    add     x0, x0, :lo12:mail_str_quote_crlf2
    bl      mb_puts
    // parte texto
    mov     w0, #2
    bl      mb_put_delimiter
    adrp    x0, mail_str_ct_text
    add     x0, x0, :lo12:mail_str_ct_text
    bl      mb_puts
    adrp    x0, mail_ser_text
    add     x0, x0, :lo12:mail_ser_text
    ldr     w1, [sp, #56]
    bl      mb_put_b64
    // parte html
    mov     w0, #2
    bl      mb_put_delimiter
    adrp    x0, mail_str_ct_html
    add     x0, x0, :lo12:mail_str_ct_html
    bl      mb_puts
    adrp    x0, mail_ser_html
    add     x0, x0, :lo12:mail_ser_html
    ldr     w1, [sp, #60]
    bl      mb_put_b64
    mov     w0, #2
    bl      mb_put_delimiter_end
    cbz     w19, mail_bm_done
    // anexos
    mov     w20, #0
mail_bm_att_loop:
    cmp     w20, w19
    b.ge    mail_bm_att_done
    mov     w0, #1
    bl      mb_put_delimiter
    mov     w0, #MAIL_CMP_ATT_STRIDE
    mul     w0, w20, w0
    adrp    x21, mail_cmp_atts
    add     x21, x21, :lo12:mail_cmp_atts
    add     x21, x21, w0, uxtw
    adrp    x0, mail_str_ct_att1
    add     x0, x0, :lo12:mail_str_ct_att1
    bl      mb_puts
    mov     x0, x21
    bl      mail_mime_for_name
    bl      mb_puts
    adrp    x0, mail_str_ct_att_name
    add     x0, x0, :lo12:mail_str_ct_att_name
    bl      mb_puts
    mov     x0, x21
    bl      mb_puts
    adrp    x0, mail_str_quote_crlf
    add     x0, x0, :lo12:mail_str_quote_crlf
    bl      mb_puts
    adrp    x0, mail_str_cte_b64
    add     x0, x0, :lo12:mail_str_cte_b64
    bl      mb_puts
    adrp    x0, mail_str_disp_att
    add     x0, x0, :lo12:mail_str_disp_att
    bl      mb_puts
    mov     x0, x21
    bl      mb_puts
    adrp    x0, mail_str_quote_crlf2
    add     x0, x0, :lo12:mail_str_quote_crlf2
    bl      mb_puts
    ldr     w0, [x21, #228]
    adrp    x1, mail_cmp_att_pool
    add     x1, x1, :lo12:mail_cmp_att_pool
    add     x0, x1, w0, uxtw
    ldr     w1, [x21, #224]
    bl      mb_put_b64
    add     w20, w20, #1
    b       mail_bm_att_loop
mail_bm_att_done:
    mov     w0, #1
    bl      mb_put_delimiter_end
mail_bm_done:
    adrp    x0, mail_build_len
    add     x0, x0, :lo12:mail_build_len
    ldr     w0, [x0]
    adrp    x1, mail_build_buf
    add     x1, x1, :lo12:mail_build_buf
    strb    wzr, [x1, x0]
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// mb_put_boundary_name: w0=1 mixed 2 alternative
mb_put_boundary_name:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x0, mail_str_boundary_prefix
    add     x0, x0, :lo12:mail_str_boundary_prefix
    bl      mb_puts
    mov     w0, w19
    bl      mb_put_dec
    mov     w0, #'-'
    bl      mb_putc
    adrp    x0, mail_boundary_ctr
    add     x0, x0, :lo12:mail_boundary_ctr
    ldr     w0, [x0]
    bl      mb_put_dec
    mov     w0, #'-'
    bl      mb_putc
    adrp    x0, mail_boundary_seed
    add     x0, x0, :lo12:mail_boundary_seed
    ldr     x0, [x0]
    mov     w0, w0
    bl      mb_put_dec
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

mb_put_delimiter:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x0, mail_str_dashdash
    add     x0, x0, :lo12:mail_str_dashdash
    bl      mb_puts
    mov     w0, w19
    bl      mb_put_boundary_name
    adrp    x0, mail_str_crlf
    add     x0, x0, :lo12:mail_str_crlf
    bl      mb_puts
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

mb_put_delimiter_end:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x0, mail_str_dashdash
    add     x0, x0, :lo12:mail_str_dashdash
    bl      mb_puts
    mov     w0, w19
    bl      mb_put_boundary_name
    adrp    x0, mail_str_dashdash_crlf
    add     x0, x0, :lo12:mail_str_dashdash_crlf
    bl      mb_puts
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ============================================================
// email.db - formato v1 (documentado para o README)
// Caminho: /Sistema/Aplicativos/dados/email.db
// Um unico arquivo; o app le/escreve mensagens so aqui
// (excepcoes: mail.cfg de configuracao e anexos guardados/
// abertos a pedido em /Usuario/Downloads (Downloads), e fontes de anexos a enviar).
// Limites: arquivo <= 1 MiB em RAM, <= 128 mensagens.
//
// Cabecalho (64 bytes, little-endian):
//   0  magic "PIOSMAIL" (8)
//   8  versao u32 = 1
//   12 header_len u32 = 64
//   16 msg_count u32 (registos vivos)
//   20 next_id u32
//   24 records_end u32 (fim dos registos/inicio do indice)
//   28 index_len u32
//   32 free_bytes u32 (tombstones por compactar)
//   36 header_crc u32 (crc32 dos bytes 0..35 e 40..63)
//   40 reservado (24 bytes a zero)
// Registos sequenciais a partir de 64, cada um:
//   0  magic "MSG1" (4)
//   4  total_len u32 (cabecalho+strings+raw, alinhado a 8)
//   8  id u32
//   12 pasta u8 (0 Entrada 1 Enviados 2 Rascunhos 3 Lixeira
//      255 apagado/tombstone)
//   13 flags u8 (bit0 lida, bit1 estrela)
//   14 reservado u16
//   16 data u64 ordenavel AAAAMMDDHHMMSS
//   24 subj_off u32 / 28 subj_len u32 (UTF-8, sem NUL)
//   32 from_off u32 / 36 from_len u32
//   40 to_off u32 / 44 to_len u32
//   48 raw_off u32 / 52 raw_len u32 (RFC822 completo:
//      cabecalhos + corpo texto/HTML + anexos embutidos)
//   56 payload_crc u32 (crc32 de strings+raw)
//   60 header_crc u32 (crc32 dos bytes 0..59 do registo)
//   64 strings e raw (offsets relativos ao inicio do registo)
// Indice no fim (records_end..records_end+index_len):
//   entradas de 32 bytes ordenadas por data descendente:
//   id u32, pasta u32, data u64, offset u32, total_len u32,
//   payload_crc u32, reservado u32
// Footer (16 bytes): magic "PIOSEND1" (8), index_crc u32,
//   total_len u32 do arquivo.
// Ao abrir: valida magic/versao/crc do cabecalho, varre os
// registos validando magic/crc; o indice e reconstruido em
// RAM a partir dos registos (se o indice gravado estiver
// mau, e reescrito na proxima gravacao). Apagar na Lixeira
// marca tombstone; compactar reescreve so registos vivos.
// Busca: assunto/remetente/destinatario + corpo descodificado
// (texto; HTML convertido a texto). Indices em RAM por
// pasta/data/remetente (ordenacao data desc, filtro pasta,
// busca por remetente/assunto/corpo).
// ============================================================

// mail_db_path_str etc. nos dados
mail_db_ensure_dirs:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, mail_str_dir_sistema
    add     x0, x0, :lo12:mail_str_dir_sistema
    bl      fs_mkdir
    adrp    x0, mail_str_dir_apps
    add     x0, x0, :lo12:mail_str_dir_apps
    bl      fs_mkdir
    adrp    x0, mail_str_dir_dados
    add     x0, x0, :lo12:mail_str_dir_dados
    bl      fs_mkdir
    ldp     x19, x30, [sp], #16
    ret

// mail_db_header_crc: -> w0 (sobre mail_db_buf)
mail_db_header_crc:
    stp     x19, x30, [sp, #-32]!
    str     x20, [sp, #16]
    adrp    x0, mail_db_buf
    add     x0, x0, :lo12:mail_db_buf
    mov     w1, #36
    bl      mail_crc32
    mov     w19, w0
    // combinar com bytes 40..63 via crc do conjunto copiado
    adrp    x0, mail_crc_scratch
    add     x0, x0, :lo12:mail_crc_scratch
    adrp    x1, mail_db_buf
    add     x1, x1, :lo12:mail_db_buf
    mov     w2, #36
    bl      mail_memcpy
    adrp    x0, mail_crc_scratch
    add     x0, x0, :lo12:mail_crc_scratch
    add     x0, x0, #36
    adrp    x1, mail_db_buf
    add     x1, x1, :lo12:mail_db_buf
    add     x1, x1, #40
    mov     w2, #24
    bl      mail_memcpy
    adrp    x0, mail_crc_scratch
    add     x0, x0, :lo12:mail_crc_scratch
    mov     w1, #60
    bl      mail_crc32
    ldr     x20, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// mail_db_write_header: atualiza campos + crc (usa globais)
mail_db_write_header:
    stp     x19, x30, [sp, #-16]!
    adrp    x19, mail_db_buf
    add     x19, x19, :lo12:mail_db_buf
    adrp    x0, mail_db_magic
    add     x0, x0, :lo12:mail_db_magic
    mov     x1, x19
    // magic 8 bytes
    adrp    x0, mail_db_magic
    add     x0, x0, :lo12:mail_db_magic
    ldr     x0, [x0]
    str     x0, [x19]
    mov     w0, #1
    str     w0, [x19, #8]
    mov     w0, #64
    str     w0, [x19, #12]
    adrp    x0, mail_db_n
    add     x0, x0, :lo12:mail_db_n
    ldr     w0, [x0]
    str     w0, [x19, #16]
    adrp    x0, mail_db_next_id
    add     x0, x0, :lo12:mail_db_next_id
    ldr     w0, [x0]
    str     w0, [x19, #20]
    adrp    x0, mail_db_records_end
    add     x0, x0, :lo12:mail_db_records_end
    ldr     w0, [x0]
    str     w0, [x19, #24]
    adrp    x0, mail_db_n
    add     x0, x0, :lo12:mail_db_n
    ldr     w0, [x0]
    lsl     w0, w0, #5
    str     w0, [x19, #28]
    adrp    x0, mail_db_free
    add     x0, x0, :lo12:mail_db_free
    ldr     w0, [x0]
    str     w0, [x19, #32]
    str     wzr, [x19, #36]
    mov     x0, x19
    add     x0, x0, #40
    mov     w1, #0
    mov     w2, #24
    bl      mail_memset
    bl      mail_db_header_crc
    str     w0, [x19, #36]
    ldp     x19, x30, [sp], #16
    ret

// mail_db_write_index_footer: indice ordenado + footer
// (pressupoe mail_db_idx RAM ordenado e records_end certo)
mail_db_write_index_footer:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, mail_db_records_end
    add     x0, x0, :lo12:mail_db_records_end
    ldr     w19, [x0]
    adrp    x0, mail_db_n
    add     x0, x0, :lo12:mail_db_n
    ldr     w20, [x0]
    mov     w21, #0
1:  cmp     w21, w20
    b.ge    2f
    mov     w0, #MAIL_DB_IDX_STRIDE
    mul     w0, w21, w0
    adrp    x1, mail_db_idx
    add     x1, x1, :lo12:mail_db_idx
    add     x1, x1, w0, uxtw        // entrada RAM
    adrp    x0, mail_db_buf
    add     x0, x0, :lo12:mail_db_buf
    add     x0, x0, w19, uxtw
    mov     w2, #32
    mul     w2, w21, w2
    add     x0, x0, w2, uxtw        // destino
    ldr     w2, [x1]
    str     w2, [x0]
    ldr     w2, [x1, #4]
    str     w2, [x0, #4]
    ldr     x2, [x1, #8]
    str     x2, [x0, #8]
    ldr     w2, [x1, #16]
    str     w2, [x0, #16]
    ldr     w2, [x1, #20]
    str     w2, [x0, #20]
    // payload crc do registo
    adrp    x2, mail_db_buf
    add     x2, x2, :lo12:mail_db_buf
    ldr     w3, [x1, #16]
    add     x2, x2, w3, uxtw
    ldr     w2, [x2, #56]
    str     w2, [x0, #24]
    str     wzr, [x0, #28]
    add     w21, w21, #1
    b       1b
2:  lsl     w21, w20, #5            // index_len
    add     w22, w19, w21           // footer off
    adrp    x0, mail_db_buf
    add     x0, x0, :lo12:mail_db_buf
    add     x0, x0, w19, uxtw
    mov     w1, w21
    bl      mail_crc32
    adrp    x1, mail_db_buf
    add     x1, x1, :lo12:mail_db_buf
    add     x1, x1, w22, uxtw
    adrp    x2, mail_db_footer_magic
    add     x2, x2, :lo12:mail_db_footer_magic
    ldr     x2, [x2]
    str     x2, [x1]
    str     w0, [x1, #8]
    add     w0, w22, #16
    str     w0, [x1, #12]
    adrp    x1, mail_db_len
    add     x1, x1, :lo12:mail_db_len
    str     w0, [x1]
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_db_save: escreve arquivo inteiro -> w0=0/-1
mail_db_save:
    stp     x19, x30, [sp, #-16]!
    bl      mail_db_write_header
    bl      mail_db_write_index_footer
    bl      mail_db_write_header
    adrp    x0, mail_db_path
    add     x0, x0, :lo12:mail_db_path
    adrp    x1, mail_db_buf
    add     x1, x1, :lo12:mail_db_buf
    adrp    x2, mail_db_len
    add     x2, x2, :lo12:mail_db_len
    ldr     w2, [x2]
    bl      fs_write_path
    cmp     w0, #0
    b.lt    1f
    mov     w0, #0
    b       2f
1:  mov     w0, #-1
2:  ldp     x19, x30, [sp], #16
    ret

// mail_db_sort: ordena mail_db_idx por data desc (bolha)
mail_db_sort:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, mail_db_n
    add     x0, x0, :lo12:mail_db_n
    ldr     w19, [x0]
    mov     w20, #0
1:  cmp     w20, w19
    b.ge    9f
    mov     w21, #0
2:  add     w0, w21, #1
    cmp     w0, w19
    b.ge    3f
    mov     w0, #MAIL_DB_IDX_STRIDE
    mul     w0, w21, w0
    adrp    x1, mail_db_idx
    add     x1, x1, :lo12:mail_db_idx
    add     x1, x1, w0, uxtw
    ldr     x2, [x1, #8]
    ldr     x3, [x1, #MAIL_DB_IDX_STRIDE + 8]
    cmp     x2, x3
    b.ge    4f
    // trocar entradas via scratch
    adrp    x0, mail_idx_scratch
    add     x0, x0, :lo12:mail_idx_scratch
    mov     w2, #MAIL_DB_IDX_STRIDE
    bl      mail_memcpy
    mov     x0, x1
    add     x1, x1, #MAIL_DB_IDX_STRIDE
    mov     w2, #MAIL_DB_IDX_STRIDE
    bl      mail_memcpy
    mov     w0, #MAIL_DB_IDX_STRIDE
    mul     w0, w21, w0
    adrp    x1, mail_db_idx
    add     x1, x1, :lo12:mail_db_idx
    add     x0, x1, w0, uxtw
    add     x0, x0, #MAIL_DB_IDX_STRIDE
    adrp    x1, mail_idx_scratch
    add     x1, x1, :lo12:mail_idx_scratch
    mov     w2, #MAIL_DB_IDX_STRIDE
    bl      mail_memcpy
4:  add     w21, w21, #1
    b       2b
3:  add     w20, w20, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_db_scan: varre registos em mail_db_buf (len global),
// reconstrói indice RAM. -> w0=erros
mail_db_scan:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, #0                 // erros
    adrp    x0, mail_db_n
    add     x0, x0, :lo12:mail_db_n
    str     wzr, [x0]
    adrp    x0, mail_db_free
    add     x0, x0, :lo12:mail_db_free
    str     wzr, [x0]
    mov     w20, #64                // offset
    adrp    x0, mail_db_records_end
    add     x0, x0, :lo12:mail_db_records_end
    ldr     w21, [x0]
    adrp    x0, mail_db_next_id
    add     x0, x0, :lo12:mail_db_next_id
    mov     w1, #1
    str     w1, [x0]
mail_db_scan_loop:
    cmp     w20, w21
    b.ge    mail_db_scan_done
    add     w0, w20, #64
    cmp     w0, w21
    b.gt    mail_db_scan_bad
    adrp    x22, mail_db_buf
    add     x22, x22, :lo12:mail_db_buf
    add     x22, x22, w20, uxtw
    ldr     w0, [x22]
    movz    w1, #21325         // "MSG1"
    movk    w1, #12615, lsl #16
    cmp     w0, w1
    b.ne    mail_db_scan_bad
    ldr     w23, [x22, #4]          // total_len
    cmp     w23, #64
    b.lt    mail_db_scan_bad
    add     w0, w20, w23
    cmp     w0, w21
    b.gt    mail_db_scan_bad
    // header crc
    mov     x0, x22
    mov     w1, #60
    bl      mail_crc32
    ldr     w1, [x22, #60]
    cmp     w0, w1
    b.eq    1f
    add     w19, w19, #1
1:  // payload crc
    add     x0, x22, #64
    sub     w1, w23, #64
    bl      mail_crc32
    ldr     w1, [x22, #56]
    cmp     w0, w1
    b.eq    2f
    add     w19, w19, #1
2:  ldrb    w0, [x22, #12]
    cmp     w0, #255
    b.ne    3f
    adrp    x0, mail_db_free
    add     x0, x0, :lo12:mail_db_free
    ldr     w1, [x0]
    add     w1, w1, w23
    str     w1, [x0]
    b       mail_db_scan_next
3:  adrp    x0, mail_db_n
    add     x0, x0, :lo12:mail_db_n
    ldr     w24, [x0]
    cmp     w24, #MAIL_DB_MAX_MSGS
    b.ge    mail_db_scan_next
    mov     w0, #MAIL_DB_IDX_STRIDE
    mul     w0, w24, w0
    adrp    x1, mail_db_idx
    add     x1, x1, :lo12:mail_db_idx
    add     x1, x1, w0, uxtw
    str     x1, [sp, #56]
    mov     x0, x1
    mov     w1, #0
    mov     w2, #MAIL_DB_IDX_STRIDE
    bl      mail_memset
    ldr     x1, [sp, #56]
    ldr     w0, [x22, #8]
    str     w0, [x1]
    ldrb    w0, [x22, #12]
    str     w0, [x1, #4]
    ldrb    w0, [x22, #13]
    str     w0, [x1, #8-4+4]
    // flags em +8? nao: data em +8 (u64); flags guardadas
    // em +28 da entrada RAM (ver mail_db_entry_flags)
    ldr     x0, [x22, #16]
    str     x0, [x1, #8]
    str     w20, [x1, #16]
    str     w23, [x1, #20]
    ldr     w0, [x22, #48]
    add     w0, w0, w20
    str     w0, [x1, #24]
    ldr     w0, [x22, #52]
    str     w0, [x1, #28]
    ldrb    w0, [x22, #13]
    str     w0, [sp, #64]
    // assunto/remetente/para
    add     x0, x1, #32
    ldr     w2, [x22, #24]
    add     x2, x22, w2, uxtw
    ldr     w3, [x22, #28]
    cmp     w3, #127
    b.le    4f
    mov     w3, #127
4:  mov     x1, x2
    mov     w2, w3
    bl      mail_memcpy
    ldr     x1, [sp, #56]
    add     x0, x1, #160
    ldr     w2, [x22, #32]
    add     x2, x22, w2, uxtw
    ldr     w3, [x22, #36]
    cmp     w3, #95
    b.le    5f
    mov     w3, #95
5:  mov     x1, x2
    mov     w2, w3
    bl      mail_memcpy
    ldr     x1, [sp, #56]
    add     x0, x1, #256
    ldr     w2, [x22, #40]
    add     x2, x22, w2, uxtw
    ldr     w3, [x22, #44]
    cmp     w3, #63
    b.le    6f
    mov     w3, #63
6:  mov     x1, x2
    mov     w2, w3
    bl      mail_memcpy
    ldr     x1, [sp, #56]
    ldr     w0, [sp, #64]
    str     w0, [x1, #316]
    adrp    x0, mail_db_n
    add     x0, x0, :lo12:mail_db_n
    add     w24, w24, #1
    str     w24, [x0]
    ldr     w0, [x22, #8]
    add     w0, w0, #1
    adrp    x1, mail_db_next_id
    add     x1, x1, :lo12:mail_db_next_id
    ldr     w2, [x1]
    cmp     w0, w2
    b.le    mail_db_scan_next
    str     w0, [x1]
mail_db_scan_next:
    add     w20, w20, w23
    b       mail_db_scan_loop
mail_db_scan_bad:
    add     w19, w19, #1
    adrp    x0, mail_db_records_end
    add     x0, x0, :lo12:mail_db_records_end
    str     w20, [x0]
    mov     w21, w20
mail_db_scan_done:
    bl      mail_db_sort
    mov     w0, w19
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// mail_db_open: -> w0=0/-1
mail_db_open:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    bl      mail_db_ensure_dirs
    adrp    x0, mail_db_path
    add     x0, x0, :lo12:mail_db_path
    adrp    x1, mail_db_buf
    add     x1, x1, :lo12:mail_db_buf
    mov     w2, #MAIL_DB_MAX
    bl      fs_read_path
    cmp     w0, #64
    b.lt    mail_db_create
    str     w0, [sp, #24]
    adrp    x19, mail_db_buf
    add     x19, x19, :lo12:mail_db_buf
    ldr     x0, [x19]
    adrp    x1, mail_db_magic
    add     x1, x1, :lo12:mail_db_magic
    ldr     x1, [x1]
    cmp     x0, x1
    b.ne    mail_db_create
    ldr     w0, [x19, #8]
    cmp     w0, #1
    b.ne    mail_db_create
    ldr     w0, [x19, #24]
    adrp    x1, mail_db_records_end
    add     x1, x1, :lo12:mail_db_records_end
    str     w0, [x1]
    ldr     w0, [x19, #20]
    adrp    x1, mail_db_next_id
    add     x1, x1, :lo12:mail_db_next_id
    str     w0, [x1]
    ldr     w0, [sp, #24]
    adrp    x1, mail_db_len
    add     x1, x1, :lo12:mail_db_len
    str     w0, [x1]
    // records_end dentro do arquivo?
    ldr     w0, [x19, #24]
    cmp     w0, #64
    b.lt    mail_db_create
    ldr     w1, [sp, #24]
    cmp     w0, w1
    b.gt    mail_db_create
    bl      mail_db_scan
    str     w0, [sp, #28]
    adrp    x0, mail_db_opened
    add     x0, x0, :lo12:mail_db_opened
    mov     w1, #1
    str     w1, [x0]
    bl      mail_db_refresh_list
    mov     w0, #0
    b       mail_db_open_ret
mail_db_create:
    adrp    x0, mail_db_n
    add     x0, x0, :lo12:mail_db_n
    str     wzr, [x0]
    adrp    x0, mail_db_next_id
    add     x0, x0, :lo12:mail_db_next_id
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, mail_db_records_end
    add     x0, x0, :lo12:mail_db_records_end
    mov     w1, #64
    str     w1, [x0]
    adrp    x0, mail_db_free
    add     x0, x0, :lo12:mail_db_free
    str     wzr, [x0]
    adrp    x0, mail_db_opened
    add     x0, x0, :lo12:mail_db_opened
    mov     w1, #1
    str     w1, [x0]
    bl      mail_db_save
    bl      mail_db_refresh_list
mail_db_open_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

mail_db_count:
    // w0=pasta ou -1
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, #0
    mov     w1, #0
1:  adrp    x0, mail_db_n
    add     x0, x0, :lo12:mail_db_n
    ldr     w0, [x0]
    cmp     w1, w0
    b.ge    9f
    cmp     w19, #0
    b.lt    2f
    mov     w0, #MAIL_DB_IDX_STRIDE
    mul     w0, w1, w0
    adrp    x2, mail_db_idx
    add     x2, x2, :lo12:mail_db_idx
    add     x2, x2, w0, uxtw
    ldr     w0, [x2, #4]
    cmp     w0, w19
    b.ne    3f
2:  add     w20, w20, #1
3:  add     w1, w1, #1
    b       1b
9:  mov     w0, w20
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mail_db_find: w0=id -> x0=entrada RAM ou 0, w1=indice
mail_db_find:
    mov     w1, #0
1:  adrp    x2, mail_db_n
    add     x2, x2, :lo12:mail_db_n
    ldr     w2, [x2]
    cmp     w1, w2
    b.ge    9f
    mov     w2, #MAIL_DB_IDX_STRIDE
    mul     w2, w1, w2
    adrp    x3, mail_db_idx
    add     x3, x3, :lo12:mail_db_idx
    add     x3, x3, w2, uxtw
    ldr     w2, [x3]
    cmp     w2, w0
    b.eq    8f
    add     w1, w1, #1
    b       1b
8:  mov     x0, x3
    ret
9:  mov     x0, #0
    mov     w1, #-1
    ret

// mail_db_add_raw: w0=pasta x1=raw w2=len -> w0=id/-1
mail_db_add_raw:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    cmp     w21, #MAIL_RAW_MAX
    b.le    1f
    mov     w21, #MAIL_RAW_MAX
1:  adrp    x0, mail_db_opened
    add     x0, x0, :lo12:mail_db_opened
    ldr     w0, [x0]
    cbnz    w0, 2f
    bl      mail_db_open
2:  adrp    x0, mail_db_n
    add     x0, x0, :lo12:mail_db_n
    ldr     w0, [x0]
    cmp     w0, #MAIL_DB_MAX_MSGS
    b.ge    mail_db_add_fail
    // parse para cabecalhos/data
    mov     x0, x20
    mov     w1, w21
    bl      mail_parse_raw
    // deduplicar por Message-ID (se existir na mesma pasta)
    adrp    x0, mail_hdr_msgid
    add     x0, x0, :lo12:mail_hdr_msgid
    ldrb    w0, [x0]
    cbz     w0, mail_db_add_go
    mov     w22, #0
3:  adrp    x0, mail_db_n
    add     x0, x0, :lo12:mail_db_n
    ldr     w0, [x0]
    cmp     w22, w0
    b.ge    mail_db_add_go
    mov     w0, #MAIL_DB_IDX_STRIDE
    mul     w0, w22, w0
    adrp    x1, mail_db_idx
    add     x1, x1, :lo12:mail_db_idx
    add     x1, x1, w0, uxtw
    ldr     w0, [x1, #4]
    cmp     w0, w19
    b.ne    4f
    // comparar msgid no raw guardado (procura substring)
    ldr     w0, [x1, #24]
    adrp    x2, mail_db_buf
    add     x2, x2, :lo12:mail_db_buf
    add     x2, x2, w0, uxtw
    ldr     w3, [x1, #28]
    str     x1, [sp, #72]
    // copiar raw p/ scratch NUL e procurar
    movz    w4, #8191
    cmp     w3, w4
    b.le    5f
    mov     w3, #8191
5:  adrp    x0, mail_search_scratch
    add     x0, x0, :lo12:mail_search_scratch
    mov     x1, x2
    mov     w2, w3
    str     w3, [sp, #80]
    bl      mail_memcpy
    ldr     w3, [sp, #80]
    adrp    x0, mail_search_scratch
    add     x0, x0, :lo12:mail_search_scratch
    strb    wzr, [x0, x3]
    adrp    x1, mail_hdr_msgid
    add     x1, x1, :lo12:mail_hdr_msgid
    bl      mail_contains_ci
    ldr     x1, [sp, #72]
    cbz     w0, 4f
    ldr     w0, [x1]
    b       mail_db_add_ret
4:  add     w22, w22, #1
    b       3b
mail_db_add_go:
    // tamanhos strings
    adrp    x0, mail_hdr_subject
    add     x0, x0, :lo12:mail_hdr_subject
    bl      mail_strlen
    str     w0, [sp, #72]
    adrp    x0, mail_hdr_from
    add     x0, x0, :lo12:mail_hdr_from
    bl      mail_strlen
    str     w0, [sp, #76]
    adrp    x0, mail_hdr_to
    add     x0, x0, :lo12:mail_hdr_to
    bl      mail_strlen
    str     w0, [sp, #80]
    mov     w22, #64
    ldr     w0, [sp, #72]
    add     w22, w22, w0
    ldr     w0, [sp, #76]
    add     w22, w22, w0
    ldr     w0, [sp, #80]
    add     w22, w22, w0
    add     w22, w22, w21
    add     w22, w22, #7
    and     w22, w22, #-8           // total_len
    adrp    x0, mail_db_records_end
    add     x0, x0, :lo12:mail_db_records_end
    ldr     w23, [x0]
    add     w0, w23, w22
    adrp    x1, mail_db_n
    add     x1, x1, :lo12:mail_db_n
    ldr     w1, [x1]
    add     w1, w1, #1
    lsl     w1, w1, #5
    add     w0, w0, w1
    add     w0, w0, #16
    mov     w1, #1048576
    cmp     w0, w1
    b.gt    mail_db_add_fail
    // deslocar indice+footer para a frente
    adrp    x0, mail_db_len
    add     x0, x0, :lo12:mail_db_len
    ldr     w0, [x0]
    sub     w2, w0, w23
    adrp    x0, mail_db_buf
    add     x0, x0, :lo12:mail_db_buf
    add     x0, x0, w23, uxtw
    add     x0, x0, w22, uxtw
    adrp    x1, mail_db_buf
    add     x1, x1, :lo12:mail_db_buf
    add     x1, x1, w23, uxtw
    bl      mail_memmove
    // escrever registo em w23
    adrp    x24, mail_db_buf
    add     x24, x24, :lo12:mail_db_buf
    add     x24, x24, w23, uxtw
    mov     x0, x24
    mov     w1, #0
    mov     w2, w22
    bl      mail_memset
    movz    w0, #21325
    movk    w0, #12615, lsl #16
    str     w0, [x24]
    str     w22, [x24, #4]
    adrp    x0, mail_db_next_id
    add     x0, x0, :lo12:mail_db_next_id
    ldr     w25, [x0]
    str     w25, [x24, #8]
    add     w1, w25, #1
    str     w1, [x0]
    strb    w19, [x24, #12]
    strb    wzr, [x24, #13]
    adrp    x0, mail_hdr_date
    add     x0, x0, :lo12:mail_hdr_date
    ldrb    w0, [x0]
    cbz     w0, 1f
    adrp    x0, mail_hdr_date
    add     x0, x0, :lo12:mail_hdr_date
    bl      mail_date_sortable
    b       2f
1:  // sem Date: agora (ano*10^10+mes*10^8+dia*10^6)
    bl      mail_now_parts
    movz    x6, #58368
    movk    x6, #21515, lsl #16
    movk    x6, #2, lsl #32
    mul     x0, x0, x6
    movz    x6, #57600
    movk    x6, #1525, lsl #16
    mul     x1, x1, x6
    add     x0, x0, x1
    movz    x6, #16960
    movk    x6, #15, lsl #16
    mul     x2, x2, x6
    add     x0, x0, x2
2:  str     x0, [x24, #16]
    mov     w26, #64
    str     w26, [x24, #24]
    ldr     w0, [sp, #72]
    str     w0, [x24, #28]
    add     x0, x24, w26, uxtw
    adrp    x1, mail_hdr_subject
    add     x1, x1, :lo12:mail_hdr_subject
    ldr     w2, [sp, #72]
    bl      mail_memcpy
    ldr     w0, [sp, #72]
    add     w26, w26, w0
    str     w26, [x24, #32]
    ldr     w0, [sp, #76]
    str     w0, [x24, #36]
    add     x0, x24, w26, uxtw
    adrp    x1, mail_hdr_from
    add     x1, x1, :lo12:mail_hdr_from
    ldr     w2, [sp, #76]
    bl      mail_memcpy
    ldr     w0, [sp, #76]
    add     w26, w26, w0
    str     w26, [x24, #40]
    ldr     w0, [sp, #80]
    str     w0, [x24, #44]
    add     x0, x24, w26, uxtw
    adrp    x1, mail_hdr_to
    add     x1, x1, :lo12:mail_hdr_to
    ldr     w2, [sp, #80]
    bl      mail_memcpy
    ldr     w0, [sp, #80]
    add     w26, w26, w0
    str     w26, [x24, #48]
    str     w21, [x24, #52]
    add     x0, x24, w26, uxtw
    mov     x1, x20
    mov     w2, w21
    bl      mail_memcpy
    add     x0, x24, #64
    sub     w1, w22, #64
    bl      mail_crc32
    str     w0, [x24, #56]
    mov     x0, x24
    mov     w1, #60
    bl      mail_crc32
    str     w0, [x24, #60]
    add     w23, w23, w22
    adrp    x0, mail_db_records_end
    add     x0, x0, :lo12:mail_db_records_end
    str     w23, [x0]
    bl      mail_db_scan
    bl      mail_db_save
    bl      mail_db_refresh_list
    mov     w0, w25
    b       mail_db_add_ret
mail_db_add_fail:
    mov     w0, #-1
mail_db_add_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// mail_db_update_record: w0=id w1=pasta(-1 manter) w2=flags(-1)
mail_db_update_record:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w1
    mov     w20, w2
    bl      mail_db_find
    cbz     x0, 9f
    mov     x21, x0
    ldr     w0, [x21, #16]
    adrp    x22, mail_db_buf
    add     x22, x22, :lo12:mail_db_buf
    add     x22, x22, w0, uxtw
    cmp     w19, #0
    b.lt    1f
    strb    w19, [x22, #12]
1:  cmp     w20, #0
    b.lt    2f
    strb    w20, [x22, #13]
2:  mov     x0, x22
    mov     w1, #60
    bl      mail_crc32
    str     w0, [x22, #60]
    bl      mail_db_scan
    bl      mail_db_save
    bl      mail_db_refresh_list
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

mail_db_move:
    // w0=id w1=pasta
    mov     w2, #-1
    b       mail_db_update_record

mail_db_delete:
    // w0=id: Lixeira, ou tombstone se ja na Lixeira
    stp     x19, x30, [sp, #-32]!
    str     x20, [sp, #16]
    mov     w19, w0
    bl      mail_db_find
    cbz     x0, 9f
    ldr     w0, [x0, #4]
    cmp     w0, #MAIL_FOLDER_TRASH
    b.eq    1f
    mov     w0, w19
    mov     w1, #MAIL_FOLDER_TRASH
    mov     w2, #-1
    bl      mail_db_update_record
    b       9f
1:  mov     w0, w19
    mov     w1, #255
    mov     w2, #-1
    bl      mail_db_update_record
9:  ldr     x20, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// mail_db_delete_permanent: w0=id (tombstone direto;
// p/ rascunho substituido/enviado, sem passar Lixeira)
mail_db_delete_permanent:
    mov     w1, #255
    mov     w2, #-1
    b       mail_db_update_record

// mail_db_compact: -> w0=novo tamanho arquivo
mail_db_compact:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, #64                // leitura
    mov     w20, #64                // escrita
    adrp    x0, mail_db_records_end
    add     x0, x0, :lo12:mail_db_records_end
    ldr     w21, [x0]
1:  cmp     w19, w21
    b.ge    9f
    adrp    x22, mail_db_buf
    add     x22, x22, :lo12:mail_db_buf
    add     x22, x22, w19, uxtw
    ldr     w0, [x22, #4]
    str     w0, [sp, #40]
    ldrb    w0, [x22, #12]
    cmp     w0, #255
    b.eq    2f
    cmp     w19, w20
    b.eq    2f
    adrp    x0, mail_db_buf
    add     x0, x0, :lo12:mail_db_buf
    add     x0, x0, w20, uxtw
    mov     x1, x22
    ldr     w2, [sp, #40]
    bl      mail_memmove
2:  ldrb    w0, [x22, #12]
    cmp     w0, #255
    b.eq    3f
    ldr     w0, [sp, #40]
    add     w20, w20, w0
3:  ldr     w0, [sp, #40]
    add     w19, w19, w0
    b       1b
9:  adrp    x0, mail_db_records_end
    add     x0, x0, :lo12:mail_db_records_end
    str     w20, [x0]
    bl      mail_db_scan
    bl      mail_db_save
    bl      mail_db_refresh_list
    adrp    x0, mail_db_len
    add     x0, x0, :lo12:mail_db_len
    ldr     w0, [x0]
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

mail_db_verify:
    stp     x19, x30, [sp, #-16]!
    bl      mail_db_scan
    mov     w19, w0
    // indice gravado confere?
    adrp    x0, mail_db_records_end
    add     x0, x0, :lo12:mail_db_records_end
    ldr     w0, [x0]
    adrp    x1, mail_db_n
    add     x1, x1, :lo12:mail_db_n
    ldr     w1, [x1]
    lsl     w1, w1, #5
    add     w0, w0, w1
    add     w0, w0, #16
    adrp    x1, mail_db_len
    add     x1, x1, :lo12:mail_db_len
    ldr     w1, [x1]
    cmp     w0, w1
    b.eq    1f
    add     w19, w19, #1
1:  mov     w0, w19
    ldp     x19, x30, [sp], #16
    ret

// mail_db_export_eml: w0=id x1=caminho -> w0=0/-1
mail_db_export_eml:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x19, x1
    bl      mail_db_find
    cbz     x0, 8f
    mov     x20, x0
    mov     x0, x19
    ldr     w1, [x20, #24]
    adrp    x2, mail_db_buf
    add     x2, x2, :lo12:mail_db_buf
    add     x1, x2, w1, uxtw
    ldr     w2, [x20, #28]
    bl      fs_write_path
    cmp     w0, #0
    b.lt    8f
    mov     w0, #0
    b       9f
8:  mov     w0, #-1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_db_import_eml: x0=caminho w1=pasta -> w0=id/-1
mail_db_import_eml:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    adrp    x1, mail_raw_buf
    add     x1, x1, :lo12:mail_raw_buf
    mov     w2, #MAIL_RAW_MAX
    bl      fs_read_path
    cmp     w0, #0
    b.le    8f
    mov     w2, w0
    mov     w0, w20
    adrp    x1, mail_raw_buf
    add     x1, x1, :lo12:mail_raw_buf
    bl      mail_db_add_raw
    b       9f
8:  mov     w0, #-1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_db_import_scan: importa .eml da raiz e /Documentos
// (nao apaga originais) -> w0=importados
mail_db_import_scan:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, #0
    adrp    x0, mail_str_root
    add     x0, x0, :lo12:mail_str_root
    bl      mail_import_dir
    add     w19, w19, w0
    adrp    x0, mail_str_dir_documentos
    add     x0, x0, :lo12:mail_str_dir_documentos
    bl      mail_import_dir
    add     w19, w19, w0
    mov     w0, w19
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mail_import_dir: x0=pasta fs -> w0=importados
mail_import_dir:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    adrp    x1, mail_dir_entries
    add     x1, x1, :lo12:mail_dir_entries
    mov     w2, #64
    bl      fs_list_path
    cmp     w0, #0
    b.le    9f
    mov     w20, w0
    mov     w21, #0
    mov     w22, #0
1:  cmp     w21, w20
    b.ge    9f
    mov     w0, #288
    mul     w0, w21, w0
    adrp    x23, mail_dir_entries
    add     x23, x23, :lo12:mail_dir_entries
    add     x23, x23, w0, uxtw
    ldr     w0, [x23, #268]
    cbnz    w0, 8f                  // pasta: saltar
    mov     x0, x23
    bl      mail_strlen
    cmp     w0, #4
    b.lt    8f
    sub     w0, w0, #4
    add     x0, x23, w0, uxtw
    adrp    x1, mail_str_dot_eml
    add     x1, x1, :lo12:mail_str_dot_eml
    bl      mail_streq_ci
    cbz     w0, 8f
    // caminho completo
    adrp    x0, mail_path_scratch
    add     x0, x0, :lo12:mail_path_scratch
    mov     x1, x19
    mov     w2, #256
    bl      mail_strcpy
    adrp    x0, mail_path_scratch
    add     x0, x0, :lo12:mail_path_scratch
    bl      mail_strlen
    cmp     w0, #1
    b.le    2f
    adrp    x1, mail_path_scratch
    add     x1, x1, :lo12:mail_path_scratch
    sub     w2, w0, #1
    ldrb    w2, [x1, x2]
    cmp     w2, #'/'
    b.eq    2f
    mov     w2, #'/'
    strb    w2, [x1, x0]
    add     w0, w0, #1
    strb    wzr, [x1, x0]
2:  adrp    x0, mail_path_scratch
    add     x0, x0, :lo12:mail_path_scratch
    bl      mail_strlen
    adrp    x1, mail_path_scratch
    add     x1, x1, :lo12:mail_path_scratch
    add     x0, x1, w0, uxtw
    mov     x1, x23
    mov     w2, #128
    bl      mail_strcpy
    adrp    x0, mail_path_scratch
    add     x0, x0, :lo12:mail_path_scratch
    mov     w1, #MAIL_FOLDER_INBOX
    bl      mail_db_import_eml
    cmp     w0, #0
    b.lt    8f
    add     w22, w22, #1
8:  add     w21, w21, #1
    b       1b
9:  mov     w0, w22
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// mail_db_refresh_list: lista visivel = pasta atual + busca
mail_db_refresh_list:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, #0                 // i indice
    mov     w20, #0                 // visiveis
1:  adrp    x0, mail_db_n
    add     x0, x0, :lo12:mail_db_n
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    9f
    mov     w0, #MAIL_DB_IDX_STRIDE
    mul     w0, w19, w0
    adrp    x21, mail_db_idx
    add     x21, x21, :lo12:mail_db_idx
    add     x21, x21, w0, uxtw
    ldr     w0, [x21, #4]
    adrp    x1, mail_folder
    add     x1, x1, :lo12:mail_folder
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    8f
    adrp    x0, mail_search_buf
    add     x0, x0, :lo12:mail_search_buf
    ldrb    w0, [x0]
    cbz     w0, 7f
    // busca assunto/remetente/para
    add     x0, x21, #32
    adrp    x1, mail_search_buf
    add     x1, x1, :lo12:mail_search_buf
    bl      mail_contains_ci
    cbnz    w0, 7f
    add     x0, x21, #160
    adrp    x1, mail_search_buf
    add     x1, x1, :lo12:mail_search_buf
    bl      mail_contains_ci
    cbnz    w0, 7f
    add     x0, x21, #256
    adrp    x1, mail_search_buf
    add     x1, x1, :lo12:mail_search_buf
    bl      mail_contains_ci
    cbnz    w0, 7f
    // corpo descodificado
    ldr     w0, [x21, #24]
    adrp    x1, mail_db_buf
    add     x1, x1, :lo12:mail_db_buf
    add     x0, x1, w0, uxtw
    ldr     w1, [x21, #28]
    str     w19, [sp, #40]
    str     w20, [sp, #44]
    bl      mail_parse_raw
    adrp    x0, mail_text_buf
    add     x0, x0, :lo12:mail_text_buf
    adrp    x1, mail_search_buf
    add     x1, x1, :lo12:mail_search_buf
    bl      mail_contains_ci
    ldr     w19, [sp, #40]
    ldr     w20, [sp, #44]
    cbz     w0, 8f
7:  adrp    x0, mail_list_view
    add     x0, x0, :lo12:mail_list_view
    strh    w19, [x0, x20, lsl #1]
    add     w20, w20, #1
8:  add     w19, w19, #1
    b       1b
9:  adrp    x0, mail_list_n
    add     x0, x0, :lo12:mail_list_n
    str     w20, [x0]
    adrp    x0, mail_count
    add     x0, x0, :lo12:mail_count
    str     w20, [x0]
    adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    ldr     w0, [x0]
    cmp     w0, w20
    b.lt    10f
    adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    str     wzr, [x0]
10: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mail_list_entry: w0=posicao visivel -> x0=entrada RAM/0
mail_list_entry:
    adrp    x1, mail_list_n
    add     x1, x1, :lo12:mail_list_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    1f
    cmp     w0, #0
    b.lt    1f
    adrp    x1, mail_list_view
    add     x1, x1, :lo12:mail_list_view
    ldrh    w0, [x1, x0, lsl #1]
    mov     w1, #MAIL_DB_IDX_STRIDE
    mul     w0, w0, w1
    adrp    x1, mail_db_idx
    add     x1, x1, :lo12:mail_db_idx
    add     x0, x1, w0, uxtw
    ret
1:  mov     x0, #0
    ret

// mail_open_message: w0=id -> w0=0/-1 (parse p/ leitura)
mail_open_message:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, w0
    bl      mail_db_find
    cbz     x0, 8f
    mov     x20, x0
    adrp    x0, mail_cur_id
    add     x0, x0, :lo12:mail_cur_id
    str     w19, [x0]
    ldr     w0, [x20, #24]
    adrp    x1, mail_db_buf
    add     x1, x1, :lo12:mail_db_buf
    add     x0, x1, w0, uxtw
    ldr     w1, [x20, #28]
    bl      mail_parse_raw
    bl      mail_images_prepare
    adrp    x0, mail_read_scroll
    add     x0, x0, :lo12:mail_read_scroll
    str     wzr, [x0]
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    mov     w1, #MAIL_MODE_READ
    str     w1, [x0]
    // marcar lida
    ldr     w0, [x20, #316]
    orr     w2, w0, #1
    mov     w0, w19
    mov     w1, #-1
    bl      mail_db_update_record
    mov     w0, #0
    b       9f
8:  mov     w0, #-1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- imagens do HTML (cid/data:/http/https) ----------
// Cache: 4 slots, cada um src[192] w@192 h@196 estado@200
// (0 vazio 1 ok 2 erro) msg_erro[96]@204; pixels XRGB32
// ate 288x216 por slot em mail_img_cache_px.
.equ MAIL_IMG_SLOTS, 4
.equ MAIL_IMG_W, 288
.equ MAIL_IMG_H, 216

mail_images_prepare:
    stp     x19, x30, [sp, #-16]!
    // limpar cache e registar gancho no motor HTML
    adrp    x0, mail_img_cache
    add     x0, x0, :lo12:mail_img_cache
    mov     w1, #0
    mov     w2, #(MAIL_IMG_SLOTS * 320)
    bl      mail_memset
    adrp    x0, html_img_hook
    add     x0, x0, :lo12:html_img_hook
    adrp    x1, mail_img_hook
    add     x1, x1, :lo12:mail_img_hook
    str     x1, [x0]
    ldr     x19, [sp, #16]
    ldp     x19, x30, [sp], #16
    ret

// mail_img_slot: x0=src -> x0=slot (existente ou novo)
mail_img_slot:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     w20, #0
1:  cmp     w20, #MAIL_IMG_SLOTS
    b.ge    3f
    mov     w0, #320
    mul     w0, w20, w0
    adrp    x21, mail_img_cache
    add     x21, x21, :lo12:mail_img_cache
    add     x21, x21, w0, uxtw
    ldr     w0, [x21, #200]
    cbz     w0, 2f
    mov     x0, x21
    mov     x1, x19
    bl      mail_streq
    cbnz    w0, 9f
    add     w20, w20, #1
    b       1b
2:  // slot livre: inicializar
    mov     x0, x21
    mov     x1, x19
    mov     w2, #192
    bl      mail_strcpy
    mov     w0, #3                  // a carregar
    str     w0, [x21, #200]
    b       9f
3:  // cheio: reutilizar slot 0
    adrp    x21, mail_img_cache
    add     x21, x21, :lo12:mail_img_cache
    mov     x0, x21
    mov     x1, x19
    mov     w2, #192
    bl      mail_strcpy
    mov     w0, #3
    str     w0, [x21, #200]
9:  mov     x0, x21
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_img_load: x0=slot -> carrega (cid/data/http/https)
mail_img_load:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    ldr     w0, [x19, #200]
    cmp     w0, #3
    b.ne    mail_img_load_ret
    mov     x20, x19                // src
    // https: mesmo caminho do http, com TLS verificado
    mov     x0, x20
    adrp    x1, mail_str_https
    add     x1, x1, :lo12:mail_str_https
    mov     w2, #8
    bl      mail_prefix_ci
    cbnz    w0, mail_img_http
    mov     x0, x20
    adrp    x1, mail_str_cid
    add     x1, x1, :lo12:mail_str_cid
    mov     w2, #4
    bl      mail_prefix_ci
    cbnz    w0, mail_img_cid
    mov     x0, x20
    adrp    x1, mail_str_data
    add     x1, x1, :lo12:mail_str_data
    mov     w2, #5
    bl      mail_prefix_ci
    cbnz    w0, mail_img_data
    mov     x0, x20
    adrp    x1, mail_str_http
    add     x1, x1, :lo12:mail_str_http
    mov     w2, #7
    bl      mail_prefix_ci
    cbnz    w0, mail_img_http
    b       mail_img_err_src
mail_img_err_src:
    adrp    x1, mail_str_img_src_err
    add     x1, x1, :lo12:mail_str_img_src_err
    b       mail_img_set_err
mail_img_set_err:
    add     x0, x19, #204
    mov     w2, #96
    bl      mail_strcpy
    mov     w0, #2
    str     w0, [x19, #200]
    mov     w0, #320
    str     w0, [x19, #192]
    mov     w0, #54
    str     w0, [x19, #196]
    b       mail_img_load_ret
mail_img_cid:
    add     x21, x20, #4            // cid pedido
    mov     w22, #0
1:  adrp    x0, mail_att_n
    add     x0, x0, :lo12:mail_att_n
    ldr     w0, [x0]
    cmp     w22, w0
    b.ge    mail_img_err_src
    mov     w0, w22
    bl      mail_att_cid
    cbz     x0, 2f
    mov     x1, x21
    bl      mail_streq_ci
    cbnz    w0, 3f
2:  add     w22, w22, #1
    b       1b
3:  mov     w0, w22
    bl      mail_att_data
    // x0=ptr w1=len -> copiar p/ md_file_buf
    cmp     w1, #0
    b.le    mail_img_err_src
    mov     x3, x0
    str     w1, [sp, #40]
    mov     w2, w1
    adrp    x0, md_file_buf
    add     x0, x0, :lo12:md_file_buf
    mov     x1, x3
    bl      mail_memcpy
    ldr     w0, [sp, #40]
    adrp    x1, md_file_len
    add     x1, x1, :lo12:md_file_len
    str     w0, [x1]
    b       mail_img_decode
mail_img_data:
    // data:[mime][;base64],dados
    mov     x21, x20
1:  ldrb    w0, [x21]
    cbz     w0, mail_img_err_src
    cmp     w0, #','
    b.eq    2f
    add     x21, x21, #1
    b       1b
2:  add     x21, x21, #1
    mov     x0, x20
    adrp    x1, mail_enc_base64
    add     x1, x1, :lo12:mail_enc_base64
    bl      mail_contains_ci
    mov     w22, w0
    mov     x0, x21
    bl      mail_strlen
    mov     w1, w0
    cbz     w22, 3f
    mov     x0, x21
    adrp    x2, md_file_buf
    add     x2, x2, :lo12:md_file_buf
    mov     w3, #1048576
    bl      mail_b64_decode
    b       4f
3:  mov     x0, x21
    adrp    x2, md_file_buf
    add     x2, x2, :lo12:md_file_buf
    mov     w3, #1048576
    mov     w4, #0
    bl      mail_qp_decode
4:  adrp    x1, md_file_len
    add     x1, x1, :lo12:md_file_len
    str     w0, [x1]
    cmp     w0, #0
    b.le    mail_img_err_src
    b       mail_img_decode
mail_img_http:
    mov     x0, x20
    adrp    x1, md_file_buf
    add     x1, x1, :lo12:md_file_buf
    mov     w2, #1048576
    mov     w3, #8000
    bl      pia_api_http_get
    cmp     w0, #0
    b.le    mail_img_err_http
    adrp    x1, md_file_len
    add     x1, x1, :lo12:md_file_len
    str     w0, [x1]
    b       mail_img_decode
mail_img_err_http:
    // w0 = erro .pia: certificado tem mensagem propria,
    // nunca imagem em silencio nem troca p/ http
    cmp     w0, #-29
    b.eq    mail_img_err_cert_validade
    cmp     w0, #-30
    b.eq    mail_img_err_cert_nome
    cmp     w0, #-31
    b.eq    mail_img_err_cert_confianca
    cmp     w0, #-32
    b.eq    mail_img_err_tls
    cmp     w0, #-33
    b.eq    mail_img_err_clock
    adrp    x1, mail_str_img_http_err
    add     x1, x1, :lo12:mail_str_img_http_err
    b       mail_img_set_err
mail_img_err_cert_validade:
    adrp    x1, mail_str_img_cert_validade
    add     x1, x1, :lo12:mail_str_img_cert_validade
    b       mail_img_set_err
mail_img_err_cert_nome:
    adrp    x1, mail_str_img_cert_nome
    add     x1, x1, :lo12:mail_str_img_cert_nome
    b       mail_img_set_err
mail_img_err_cert_confianca:
    adrp    x1, mail_str_img_cert_confianca
    add     x1, x1, :lo12:mail_str_img_cert_confianca
    b       mail_img_set_err
mail_img_err_tls:
    adrp    x1, mail_str_img_tls_err
    add     x1, x1, :lo12:mail_str_img_tls_err
    b       mail_img_set_err
mail_img_err_clock:
    adrp    x1, mail_str_img_clock_err
    add     x1, x1, :lo12:mail_str_img_clock_err
    b       mail_img_set_err
mail_img_decode:
    bl      md_decode_image
    cbnz    w0, mail_img_err_fmt
    // reduzir p/ cache (vizinho mais proximo)
    adrp    x0, md_img_w
    add     x0, x0, :lo12:md_img_w
    ldr     w20, [x0]
    adrp    x0, md_img_h
    add     x0, x0, :lo12:md_img_h
    ldr     w21, [x0]
    cmp     w20, #0
    b.le    mail_img_err_fmt
    cmp     w21, #0
    b.le    mail_img_err_fmt
    mov     w22, w20
    cmp     w22, #MAIL_IMG_W
    b.le    1f
    mov     w22, #MAIL_IMG_W
1:  // altura proporcional
    mul     w0, w21, w22
    udiv    w0, w0, w20
    cmp     w0, #MAIL_IMG_H
    b.le    2f
    mov     w0, #MAIL_IMG_H
    mul     w22, w20, w0
    udiv    w22, w22, w21
2:  cmp     w0, #1
    b.ge    3f
    mov     w0, #1
3:  str     w22, [x19, #192]
    str     w0, [x19, #196]
    str     w0, [sp, #40]
    // indice do slot
    adrp    x0, mail_img_cache
    add     x0, x0, :lo12:mail_img_cache
    sub     x0, x19, x0
    mov     w1, #320
    udiv    w0, w0, w1
    movz    w1, #52224
    movk    w1, #3, lsl #16
    mul     w0, w0, w1
    adrp    x1, mail_img_cache_px
    add     x1, x1, :lo12:mail_img_cache_px
    add     x1, x1, w0, uxtw
    str     x1, [sp, #48]
    mov     w2, #0                  // y destino
mail_img_scale_y:
    ldr     w0, [sp, #40]
    cmp     w2, w0
    b.ge    mail_img_scale_done
    mul     w3, w2, w21
    ldr     w0, [sp, #40]
    udiv    w3, w3, w0              // y origem
    mov     w4, #0                  // x destino
mail_img_scale_x:
    cmp     w4, w22
    b.ge    mail_img_scale_next
    mul     w5, w4, w20
    udiv    w5, w5, w22
    adrp    x6, md_img_buf
    add     x6, x6, :lo12:md_img_buf
    mul     w7, w3, w20
    add     w7, w7, w5
    ldr     w7, [x6, w7, uxtw #2]
    ldr     x6, [sp, #48]
    mov     w8, #MAIL_IMG_W
    mul     w8, w2, w8
    add     w8, w8, w4
    str     w7, [x6, w8, uxtw #2]
    add     w4, w4, #1
    b       mail_img_scale_x
mail_img_scale_next:
    add     w2, w2, #1
    b       mail_img_scale_y
mail_img_scale_done:
    mov     w0, #1
    str     w0, [x19, #200]
    b       mail_img_load_ret
mail_img_err_fmt:
    adrp    x1, mail_str_img_fmt_err
    add     x1, x1, :lo12:mail_str_img_fmt_err
    b       mail_img_set_err
mail_img_load_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mail_img_hook: contrato html.S
// medir w0=0 x1=src x2=alt -> w0=w w1=h
// desenhar w0=1 w1=x w2=y w3=w w4=h x5=src -> w0=0
mail_img_hook:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    cbnz    w0, mail_img_hook_draw
    mov     x0, x1
    bl      mail_img_slot
    mov     x19, x0
    bl      mail_img_load
    ldr     w0, [x19, #192]
    ldr     w1, [x19, #196]
    cmp     w0, #0
    b.gt    1f
    mov     w0, #160
    mov     w1, #90
1:  b       mail_img_hook_ret
mail_img_hook_draw:
    mov     w19, w1                 // x
    mov     w20, w2                 // y
    mov     w21, w3                 // w
    mov     w22, w4                 // h
    mov     x0, x5
    bl      mail_img_slot
    mov     x23, x0
    bl      mail_img_load
    ldr     w0, [x23, #200]
    cmp     w0, #1
    b.ne    mail_img_hook_err
    // blit com escala p/ w21xw22, clip simples via fb
    adrp    x0, mail_img_cache
    add     x0, x0, :lo12:mail_img_cache
    sub     x0, x23, x0
    mov     w1, #320
    udiv    w0, w0, w1
    movz    w1, #52224
    movk    w1, #3, lsl #16
    mul     w0, w0, w1
    adrp    x24, mail_img_cache_px
    add     x24, x24, :lo12:mail_img_cache_px
    add     x24, x24, w0, uxtw
    mov     w0, #0
    str     w0, [sp, #88]           // y destino
mail_img_blit_y:
    ldr     w0, [sp, #88]
    cmp     w0, w22
    b.ge    mail_img_hook_ok
    ldr     w1, [x23, #196]
    mul     w2, w0, w1
    udiv    w2, w2, w22
    str     w2, [sp, #92]           // y origem
    mov     w0, #0
    mov     w0, #0
    str     w0, [sp, #96]
mail_img_blit_x:
    ldr     w3, [sp, #96]
    cmp     w3, w21
    b.ge    mail_img_blit_next
    ldr     w4, [x23, #192]
    mul     w5, w3, w4
    udiv    w5, w5, w21
    ldr     w6, [sp, #92]
    mov     w7, #MAIL_IMG_W
    mul     w6, w6, w7
    add     w6, w6, w5
    ldr     w6, [x24, w6, uxtw #2]
    add     w0, w19, w3
    ldr     w1, [sp, #88]
    add     w1, w20, w1
    mov     w4, w6
    mov     w2, #1
    mov     w3, #1
    bl      fill_rect
    ldr     w3, [sp, #96]
    add     w3, w3, #1
    str     w3, [sp, #96]
    b       mail_img_blit_x
mail_img_blit_next:
    ldr     w0, [sp, #88]
    add     w0, w0, #1
    str     w0, [sp, #88]
    b       mail_img_blit_y
mail_img_hook_err:
    // caixa de erro com mensagem
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    movz    w4, #58072
    movk    w4, #243, lsl #16
    bl      fill_rect
    add     w0, w19, #8
    add     w1, w20, #8
    add     x2, x23, #204
    movz    w3, #14890
    movk    w3, #176, lsl #16
    mov     w4, #0
    mov     w5, #0
    bl      html_draw_text
mail_img_hook_ok:
    mov     w0, #0
mail_img_hook_ret:
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// ---------- guardar/abrir anexo recebido ----------
// Regra do utilizador: tudo o que e baixado vai para a
// pasta Downloads do utilizador: /Usuario/Downloads
// (nome com acento UTF-8 no PiOSFS). O navegador futuro
// deve seguir a mesma regra (ver relatorio/API).
// mail_attachment_save: w0=i -> w0=0/-1, caminho em
// mail_att_path
mail_attachment_save:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, w0
    bl      mail_att_entry
    cbz     x0, 8f
    mov     x20, x0
    adrp    x0, mail_str_dir_usuario
    add     x0, x0, :lo12:mail_str_dir_usuario
    bl      fs_mkdir
    adrp    x0, mail_str_dir_downloads
    add     x0, x0, :lo12:mail_str_dir_downloads
    bl      fs_mkdir
    adrp    x0, mail_att_path
    add     x0, x0, :lo12:mail_att_path
    adrp    x1, mail_str_dir_downloads
    add     x1, x1, :lo12:mail_str_dir_downloads
    mov     w2, #256
    bl      mail_strcpy
    adrp    x0, mail_att_path
    add     x0, x0, :lo12:mail_att_path
    bl      mail_strlen
    adrp    x1, mail_att_path
    add     x1, x1, :lo12:mail_att_path
    mov     w2, #'/'
    strb    w2, [x1, x0]
    add     w0, w0, #1
    strb    wzr, [x1, x0]
    add     x0, x1, w0, uxtw
    mov     x1, x20
    mov     w2, #96
    bl      mail_strcpy
    mov     w0, w19
    bl      mail_att_data
    mov     x2, x0
    mov     w3, w1
    adrp    x0, mail_att_path
    add     x0, x0, :lo12:mail_att_path
    mov     x1, x2
    mov     w2, w3
    bl      fs_write_path
    cmp     w0, #0
    b.lt    8f
    mov     w0, #0
    b       9f
8:  mov     w0, #-1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_attachment_open: w0=i -> w0=app/-1 (guarda em
// Downloads e abre pelo tipo, como o Gestor de Arquivos)
mail_attachment_open:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, w0
    bl      mail_attachment_save
    cbnz    w0, 8f
    adrp    x0, mail_att_path
    add     x0, x0, :lo12:mail_att_path
    bl      mail_open_path_by_type
    b       9f
8:  mov     w0, #-1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_open_path_by_type: x0=caminho -> w0=app/-1
// Despacho duplicado de files.S (fm_type/files_open_selected);
// integracao: fatorizar fm_open_path em files.S e chamar aqui.
mail_open_path_by_type:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    // extensao
    bl      mail_strlen
    mov     w20, w0
    mov     w21, #-1
    mov     w0, #0
1:  cmp     w0, w20
    b.ge    2f
    ldrb    w1, [x19, x0]
    cmp     w1, #'.'
    b.ne    3f
    mov     w21, w0
3:  add     w0, w0, #1
    b       1b
2:  cmp     w21, #0
    b.lt    mail_open_unknown
    add     x21, x19, w21, uxtw
    add     x21, x21, #1            // extensao
    // tabela extensao -> app
    adrp    x22, mail_open_table
    add     x22, x22, :lo12:mail_open_table
4:  ldr     x1, [x22]
    cbz     x1, mail_open_unknown
    mov     x0, x21
    str     x22, [sp, #40]
    bl      mail_streq_ci
    ldr     x22, [sp, #40]
    cbnz    w0, 5f
    add     x22, x22, #16
    b       4b
5:  ldr     w20, [x22, #8]          // app
    cmp     w20, #2
    b.eq    mail_open_editor
    cmp     w20, #11
    b.eq    mail_open_eml_app
    cmp     w20, #15
    b.eq    mail_open_sheet
    cmp     w20, #16
    b.eq    mail_open_slides
    // media: carregar e abrir
    mov     x0, x19
    bl      md_load_name
    mov     w0, w20
    bl      md_open_loaded
    mov     w0, w20
    bl      app_raise
    bl      app_on_open
    mov     w0, w20
    b       mail_open_ret
mail_open_editor:
    adrp    x0, ed_filename
    add     x0, x0, :lo12:ed_filename
    mov     x1, x19
    mov     w2, #128
    bl      mail_strcpy
    bl      editor_load
    mov     w0, #2
    bl      app_raise
    bl      app_on_open
    mov     w0, #2
    b       mail_open_ret
mail_open_eml_app:
    mov     x0, x19
    bl      mail_open_eml
    mov     w0, #11
    b       mail_open_ret
mail_open_sheet:
    mov     x0, x19
    bl      md_load_name
    bl      sh_load_csv
    mov     w0, #15
    bl      app_raise
    bl      app_on_open
    mov     w0, #15
    b       mail_open_ret
mail_open_slides:
    mov     x0, x19
    bl      md_load_name
    bl      sl_load_prs
    mov     w0, #16
    bl      app_raise
    bl      app_on_open
    mov     w0, #16
    b       mail_open_ret
mail_open_unknown:
    mov     w0, #-1
mail_open_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- compor: novo/responder/encaminhar/rascunho ----------
mail_compose_new:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, mail_cmp_to
    add     x0, x0, :lo12:mail_cmp_to
    strb    wzr, [x0]
    adrp    x0, mail_cmp_subject
    add     x0, x0, :lo12:mail_cmp_subject
    strb    wzr, [x0]
    bl      hdoc_clear
    bl      mail_compose_clear_attachments
    adrp    x0, mail_cmp_draft_id
    add     x0, x0, :lo12:mail_cmp_draft_id
    str     wzr, [x0]
    adrp    x0, mail_cmp_focus
    add     x0, x0, :lo12:mail_cmp_focus
    str     wzr, [x0]
    adrp    x0, mail_cmp_scroll
    add     x0, x0, :lo12:mail_cmp_scroll
    str     wzr, [x0]
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    mov     w1, #MAIL_MODE_COMPOSE
    str     w1, [x0]
    ldp     x19, x30, [sp], #16
    ret

// mail_extract_addr: x0=From -> mail_cmp_to (parte <..> ou tudo)
mail_extract_addr:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, #0
1:  ldrb    w0, [x19, x20]
    cbz     w0, 4f
    cmp     w0, #'<'
    b.eq    2f
    add     w20, w20, #1
    b       1b
2:  add     x19, x19, w20, uxtw
    add     x19, x19, #1
    adrp    x0, mail_cmp_to
    add     x0, x0, :lo12:mail_cmp_to
    mov     w1, #0
3:  ldrb    w2, [x19, x1]
    cbz     w2, 5f
    cmp     w2, #'>'
    b.eq    5f
    cmp     w1, #63
    b.ge    5f
    strb    w2, [x0, x1]
    add     w1, w1, #1
    b       3b
5:  strb    wzr, [x0, x1]
    b       9f
4:  adrp    x0, mail_cmp_to
    add     x0, x0, :lo12:mail_cmp_to
    mov     x1, x19
    mov     w2, #64
    bl      mail_strcpy
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

mail_compose_reply:
    stp     x19, x30, [sp, #-32]!
    str     x20, [sp, #16]
    adrp    x0, mail_hdr_from
    add     x0, x0, :lo12:mail_hdr_from
    bl      mail_extract_addr
    adrp    x0, mail_cmp_subject
    add     x0, x0, :lo12:mail_cmp_subject
    adrp    x1, mail_str_re
    add     x1, x1, :lo12:mail_str_re
    mov     w2, #96
    bl      mail_strcpy
    adrp    x0, mail_cmp_subject
    add     x0, x0, :lo12:mail_cmp_subject
    bl      mail_strlen
    adrp    x1, mail_cmp_subject
    add     x1, x1, :lo12:mail_cmp_subject
    add     x0, x1, w0, uxtw
    adrp    x1, mail_hdr_subject
    add     x1, x1, :lo12:mail_hdr_subject
    mov     w2, #80
    bl      mail_strcpy
    bl      mail_compose_clear_attachments
    // importar HTML original como citacao (bloco 9) e
    // por a introducao no inicio
    adrp    x0, mail_html_buf
    add     x0, x0, :lo12:mail_html_buf
    adrp    x1, mail_html_len
    add     x1, x1, :lo12:mail_html_len
    ldr     w1, [x1]
    bl      hdoc_load_html
    bl      hdoc_select_all
    mov     w0, #9
    bl      hdoc_set_block
    mov     w0, #0
    bl      hdoc_set_cursor
    adrp    x0, mail_str_quote_intro
    add     x0, x0, :lo12:mail_str_quote_intro
    bl      hdoc_insert_text
    adrp    x0, mail_hdr_from
    add     x0, x0, :lo12:mail_hdr_from
    bl      hdoc_insert_text
    adrp    x0, mail_str_quote_intro2
    add     x0, x0, :lo12:mail_str_quote_intro2
    bl      hdoc_insert_text
    mov     w0, #0
    bl      hdoc_set_cursor
    adrp    x0, mail_cmp_draft_id
    add     x0, x0, :lo12:mail_cmp_draft_id
    str     wzr, [x0]
    adrp    x0, mail_cmp_focus
    add     x0, x0, :lo12:mail_cmp_focus
    mov     w1, #2
    str     w1, [x0]
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    mov     w1, #MAIL_MODE_COMPOSE
    str     w1, [x0]
    ldr     x20, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// mail_compose_copy_received_attachments: anexos nao-inline
// da mensagem parseada -> lista de composicao (encaminhar/
// reabrir rascunho). Limpa a lista antes.
mail_compose_copy_received_attachments:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    bl      mail_compose_clear_attachments
    mov     w19, #0
1:  adrp    x0, mail_att_n
    add     x0, x0, :lo12:mail_att_n
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    9f
    adrp    x0, mail_cmp_att_n
    add     x0, x0, :lo12:mail_cmp_att_n
    ldr     w0, [x0]
    cmp     w0, #MAIL_CMP_ATT_MAX
    b.ge    9f
    mov     w0, w19
    bl      mail_att_entry
    mov     x20, x0
    ldr     w0, [x20, #232]
    cbnz    w0, 8f                  // inline nao copia
    adrp    x0, mail_cmp_att_n
    add     x0, x0, :lo12:mail_cmp_att_n
    ldr     w0, [x0]
    mov     w1, #MAIL_CMP_ATT_STRIDE
    mul     w0, w0, w1
    adrp    x1, mail_cmp_atts
    add     x1, x1, :lo12:mail_cmp_atts
    add     x1, x1, w0, uxtw
    str     x1, [sp, #24]
    mov     x0, x1
    mov     x1, x20
    mov     w2, #96
    bl      mail_strcpy
    ldr     w0, [x20, #228]
    cmp     w0, #MAIL_CMP_ATT_EACH
    b.le    2f
    mov     w0, #MAIL_CMP_ATT_EACH
2:  // pool tem espaco?
    adrp    x1, mail_cmp_att_pool_len
    add     x1, x1, :lo12:mail_cmp_att_pool_len
    ldr     w1, [x1]
    add     w2, w1, w0
    cmp     w2, #MAIL_ATT_POOL_MAX
    b.gt    8f
    str     w0, [sp, #32]
    ldr     x1, [sp, #24]
    str     w0, [x1, #224]
    adrp    x0, mail_cmp_att_pool_len
    add     x0, x0, :lo12:mail_cmp_att_pool_len
    ldr     w0, [x0]
    str     w0, [x1, #228]
    adrp    x1, mail_cmp_att_pool
    add     x1, x1, :lo12:mail_cmp_att_pool
    add     x0, x1, w0, uxtw
    ldr     w1, [x20, #224]
    adrp    x2, mail_att_pool
    add     x2, x2, :lo12:mail_att_pool
    add     x1, x2, w1, uxtw
    ldr     w2, [sp, #32]
    bl      mail_memcpy
    adrp    x0, mail_cmp_att_pool_len
    add     x0, x0, :lo12:mail_cmp_att_pool_len
    ldr     w1, [x0]
    ldr     w2, [sp, #32]
    add     w1, w1, w2
    str     w1, [x0]
    adrp    x0, mail_cmp_att_n
    add     x0, x0, :lo12:mail_cmp_att_n
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
8:  add     w19, w19, #1
    b       1b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

mail_compose_forward:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    adrp    x0, mail_cmp_to
    add     x0, x0, :lo12:mail_cmp_to
    strb    wzr, [x0]
    adrp    x0, mail_cmp_subject
    add     x0, x0, :lo12:mail_cmp_subject
    adrp    x1, mail_str_fwd
    add     x1, x1, :lo12:mail_str_fwd
    mov     w2, #96
    bl      mail_strcpy
    adrp    x0, mail_cmp_subject
    add     x0, x0, :lo12:mail_cmp_subject
    bl      mail_strlen
    adrp    x1, mail_cmp_subject
    add     x1, x1, :lo12:mail_cmp_subject
    add     x0, x1, w0, uxtw
    adrp    x1, mail_hdr_subject
    add     x1, x1, :lo12:mail_hdr_subject
    mov     w2, #80
    bl      mail_strcpy
    // corpo = original
    adrp    x0, mail_html_buf
    add     x0, x0, :lo12:mail_html_buf
    adrp    x1, mail_html_len
    add     x1, x1, :lo12:mail_html_len
    ldr     w1, [x1]
    bl      hdoc_load_html
    bl      mail_compose_copy_received_attachments
9:  adrp    x0, mail_cmp_draft_id
    add     x0, x0, :lo12:mail_cmp_draft_id
    str     wzr, [x0]
    adrp    x0, mail_cmp_focus
    add     x0, x0, :lo12:mail_cmp_focus
    str     wzr, [x0]
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    mov     w1, #MAIL_MODE_COMPOSE
    str     w1, [x0]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_draft_save: guarda composicao em Rascunhos
mail_draft_save:
    stp     x19, x30, [sp, #-32]!
    str     x20, [sp, #16]
    bl      mail_build_message
    mov     w2, w0
    mov     w0, #MAIL_FOLDER_DRAFTS
    adrp    x1, mail_build_buf
    add     x1, x1, :lo12:mail_build_buf
    bl      mail_db_add_raw
    mov     w19, w0
    cmp     w0, #0
    b.lt    1f
    adrp    x0, mail_cmp_draft_id
    add     x0, x0, :lo12:mail_cmp_draft_id
    ldr     w0, [x0]
    cbz     w0, 2f
    bl      mail_db_delete_permanent
2:  adrp    x0, mail_cmp_draft_id
    add     x0, x0, :lo12:mail_cmp_draft_id
    str     w19, [x0]
    adrp    x0, mail_str_draft_saved
    add     x0, x0, :lo12:mail_str_draft_saved
    bl      mail_set_status
    b       9f
1:  adrp    x0, mail_str_draft_err
    add     x0, x0, :lo12:mail_str_draft_err
    bl      mail_set_status
9:  ldr     x20, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// mail_draft_open: w0=id rascunho -> composicao
mail_draft_open:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, w0
    bl      mail_db_find
    cbz     x0, 8f
    mov     x20, x0
    ldr     w0, [x20, #24]
    adrp    x1, mail_db_buf
    add     x1, x1, :lo12:mail_db_buf
    add     x0, x1, w0, uxtw
    ldr     w1, [x20, #28]
    bl      mail_parse_raw
    adrp    x0, mail_cmp_to
    add     x0, x0, :lo12:mail_cmp_to
    adrp    x1, mail_hdr_to
    add     x1, x1, :lo12:mail_hdr_to
    mov     w2, #64
    bl      mail_strcpy
    adrp    x0, mail_cmp_subject
    add     x0, x0, :lo12:mail_cmp_subject
    adrp    x1, mail_hdr_subject
    add     x1, x1, :lo12:mail_hdr_subject
    mov     w2, #96
    bl      mail_strcpy
    adrp    x0, mail_html_buf
    add     x0, x0, :lo12:mail_html_buf
    adrp    x1, mail_html_len
    add     x1, x1, :lo12:mail_html_len
    ldr     w1, [x1]
    bl      hdoc_load_html
    bl      mail_compose_copy_received_attachments
    adrp    x0, mail_cmp_draft_id
    add     x0, x0, :lo12:mail_cmp_draft_id
    str     w19, [x0]
    adrp    x0, mail_cmp_focus
    add     x0, x0, :lo12:mail_cmp_focus
    mov     w1, #2
    str     w1, [x0]
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    mov     w1, #MAIL_MODE_COMPOSE
    str     w1, [x0]
    mov     w0, #0
    b       9f
8:  mov     w0, #-1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- UI rica ----------
// mail_format_size: w0=bytes -> mail_size_buf
mail_format_size:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x20, mail_size_buf
    add     x20, x20, :lo12:mail_size_buf
    cmp     w19, #1024
    b.ge    1f
    mov     w0, w19
    bl      mail_dec_to_buf
    b       4f
1:  cmp     w19, #1048576
    b.ge    2f
    lsr     w0, w19, #10
    bl      mail_dec_to_buf
    adrp    x0, mail_str_kb
    add     x0, x0, :lo12:mail_str_kb
    b       3f
2:  lsr     w0, w19, #20
    bl      mail_dec_to_buf
    adrp    x0, mail_str_mb
    add     x0, x0, :lo12:mail_str_mb
3:  mov     x1, x0
    adrp    x0, mail_size_buf
    add     x0, x0, :lo12:mail_size_buf
    bl      mail_strlen
    adrp    x2, mail_size_buf
    add     x2, x2, :lo12:mail_size_buf
    add     x0, x2, w0, uxtw
    mov     w2, #8
    bl      mail_strcpy
    b       9f
4:  adrp    x0, mail_size_buf
    add     x0, x0, :lo12:mail_size_buf
    bl      mail_strlen
    adrp    x1, mail_size_buf
    add     x1, x1, :lo12:mail_size_buf
    add     x0, x1, w0, uxtw
    adrp    x1, mail_str_bytes
    add     x1, x1, :lo12:mail_str_bytes
    mov     w2, #8
    bl      mail_strcpy
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mail_dec_to_buf: w0 -> mail_size_buf
mail_dec_to_buf:
    adrp    x1, mail_size_buf
    add     x1, x1, :lo12:mail_size_buf
    mov     w2, #0
    cmp     w0, #0
    b.ne    1f
    mov     w3, #'0'
    strb    w3, [x1]
    strb    wzr, [x1, #1]
    ret
1:  cbz     w0, 2f
    mov     w3, #10
    udiv    w4, w0, w3
    msub    w5, w4, w3, w0
    add     w5, w5, #'0'
    strb    w5, [x1, x2]
    add     w2, w2, #1
    mov     w0, w4
    b       1b
2:  strb    wzr, [x1, x2]
    mov     w3, #0
    lsr     w4, w2, #1
3:  cmp     w3, w4
    b.ge    9f
    sub     w5, w2, w3
    sub     w5, w5, #1
    ldrb    w6, [x1, x3]
    ldrb    w7, [x1, x5]
    strb    w7, [x1, x3]
    strb    w6, [x1, x5]
    add     w3, w3, #1
    b       3b
9:  ret

// mail_draw_list2: pastas + busca + mensagens do email.db
mail_draw_list2:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w19, [x0]
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w20, [x0]
    // separadores de pasta
    mov     w21, #0
    adrp    x0, mail_tab_i
    add     x0, x0, :lo12:mail_tab_i
    str     wzr, [x0]
mail_folder_tab_loop:
    cmp     w21, #4
    b.ge    mail_folder_tabs_done
    mov     w0, #118
    mul     w0, w21, w0
    add     w0, w0, w19
    add     w1, w20, #34
    mov     w2, #110
    mov     w3, #24
    adrp    x4, mail_folder_names
    add     x4, x4, :lo12:mail_folder_names
    ldr     x4, [x4, w21, uxtw #3]
    str     w21, [sp, #56]
    bl      draw_button
    ldr     w21, [sp, #56]
    adrp    x0, mail_folder
    add     x0, x0, :lo12:mail_folder
    ldr     w0, [x0]
    cmp     w0, w21
    b.ne    1f
    mov     w0, #118
    mul     w0, w21, w0
    add     w0, w0, w19
    add     w1, w20, #56
    mov     w2, #110
    mov     w3, #3
    movz    w4, #35642
    movk    w4, #232, lsl #16
    bl      fill_rect
1:  // contagem
    mov     w0, w21
    bl      mail_db_count
    str     w0, [sp, #60]
    mov     w0, #118
    mul     w0, w21, w0
    add     w0, w0, w19
    add     w0, w0, #88
    add     w1, w20, #38
    ldr     w2, [sp, #60]
    add     w2, w2, #'0'
    cmp     w2, #'9'
    b.le    2f
    mov     w2, #'+'
2:  strb    w2, [sp, #56]
    strb    wzr, [sp, #57]
    add     x2, sp, #56
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    ldr     w21, [sp, #56]
    // w21 foi sobrescrito pelo digito: recuperar do ciclo
    // (guardado em mail_tab_i)
    adrp    x0, mail_tab_i
    add     x0, x0, :lo12:mail_tab_i
    ldr     w21, [x0]
    add     w21, w21, #1
    str     w21, [x0]
    b       mail_folder_tab_loop
mail_folder_tabs_done:
    adrp    x0, mail_tab_i
    add     x0, x0, :lo12:mail_tab_i
    str     wzr, [x0]
    // busca
    mov     w0, w19
    add     w1, w20, #66
    adrp    x2, mail_str_lbl_search
    add     x2, x2, :lo12:mail_str_lbl_search
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w0, w19, #70
    add     w1, w20, #62
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
    ldr     w2, [x2]
    sub     w2, w2, #70
    mov     w3, #26
    adrp    x4, mail_search_buf
    add     x4, x4, :lo12:mail_search_buf
    adrp    x5, mail_search_focus
    add     x5, x5, :lo12:mail_search_focus
    ldr     w5, [x5]
    mov     w6, #0
    bl      mail_field_draw
    // mensagens
    add     w20, w20, #96
    adrp    x0, mail_list_n
    add     x0, x0, :lo12:mail_list_n
    ldr     w21, [x0]
    cbnz    w21, 1f
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_str_no_msgs_db
    add     x2, x2, :lo12:mail_str_no_msgs_db
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    b       mail_list2_ret
1:  mov     w22, #0
mail_list2_loop:
    cmp     w22, w21
    b.ge    mail_list2_ret
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w0, [x0]
    adrp    x1, mail_ch
    add     x1, x1, :lo12:mail_ch
    ldr     w1, [x1]
    add     w0, w0, w1
    sub     w0, w0, #60
    cmp     w20, w0
    b.ge    mail_list2_ret
    adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    ldr     w0, [x0]
    cmp     w0, w22
    b.ne    2f
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
    ldr     w2, [x2]
    mov     w3, #34
    movz    w4, #55720
    movk    w4, #243, lsl #16
    bl      fill_rect
2:  mov     w0, w22
    bl      mail_list_entry
    cbz     x0, mail_list2_ret
    mov     x23, x0
    // nao lida: ponto laranja
    ldr     w0, [x23, #316]
    tst     w0, #1
    b.ne    3f
    add     w0, w19, #2
    add     w1, w20, #6
    mov     w2, #6
    mov     w3, #6
    movz    w4, #35642
    movk    w4, #232, lsl #16
    bl      fill_rect
3:  add     x2, x23, #32
    ldrb    w3, [x2]
    cbnz    w3, 4f
    adrp    x2, mail_str_no_subject
    add     x2, x2, :lo12:mail_str_no_subject
4:  add     w0, w19, #12
    add     w1, w20, #2
    movz    w3, #12859
    movk    w3, #23, lsl #16
    adrp    x4, mail_cw
    add     x4, x4, :lo12:mail_cw
    ldr     w4, [x4]
    sub     w4, w4, #20
    lsr     w4, w4, #3
    bl      mail_text_trunc
    add     x2, x23, #160
    add     w0, w19, #12
    add     w1, w20, #18
    movz    w3, #29818
    movk    w3, #95, lsl #16
    adrp    x4, mail_cw
    add     x4, x4, :lo12:mail_cw
    ldr     w4, [x4]
    sub     w4, w4, #20
    lsr     w4, w4, #3
    bl      mail_text_trunc
    add     w20, w20, #36
    add     w22, w22, #1
    b       mail_list2_loop
mail_list2_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mail_att_visible_count: anexos nao-inline
mail_att_visible_count:
    mov     w0, #0
    mov     w1, #0
1:  adrp    x2, mail_att_n
    add     x2, x2, :lo12:mail_att_n
    ldr     w2, [x2]
    cmp     w1, w2
    b.ge    9f
    mov     w2, #MAIL_ATT_STRIDE
    mul     w2, w1, w2
    adrp    x3, mail_atts
    add     x3, x3, :lo12:mail_atts
    add     x3, x3, w2, uxtw
    ldr     w2, [x3, #232]
    cbnz    w2, 2f
    add     w0, w0, #1
2:  add     w1, w1, #1
    b       1b
9:  ret

// mail_draw_read2: cabecalho + anexos + HTML
mail_draw_read2:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w19, [x0]
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w20, [x0]
    add     w20, w20, #34
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_hdr_subject
    add     x2, x2, :lo12:mail_hdr_subject
    ldrb    w3, [x2]
    cbnz    w3, 1f
    adrp    x2, mail_str_no_subject
    add     x2, x2, :lo12:mail_str_no_subject
1:  movz    w3, #12859
    movk    w3, #23, lsl #16
    mov     w4, #2
    bl      draw_text_p
    add     w20, w20, #28
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_hdr_from
    add     x2, x2, :lo12:mail_hdr_from
    movz    w3, #29818
    movk    w3, #95, lsl #16
    mov     w4, #1
    bl      draw_text_p
    add     w20, w20, #20
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_hdr_date
    add     x2, x2, :lo12:mail_hdr_date
    movz    w3, #29818
    movk    w3, #95, lsl #16
    mov     w4, #0
    bl      draw_text_p
    add     w20, w20, #20
    // barra de anexos
    bl      mail_att_visible_count
    mov     w21, w0
    cbz     w21, mail_read_html
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_str_attachments
    add     x2, x2, :lo12:mail_str_attachments
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w20, w20, #18
    mov     w22, #0                 // indice anexo
    mov     w23, w19                // x chip
mail_read_chip_loop:
    adrp    x0, mail_att_n
    add     x0, x0, :lo12:mail_att_n
    ldr     w0, [x0]
    cmp     w22, w0
    b.ge    mail_read_chips_done
    mov     w0, w22
    bl      mail_att_entry
    mov     x24, x0
    ldr     w0, [x24, #232]
    cbnz    w0, mail_read_chip_next
    // chip 220x24
    mov     w0, w23
    mov     w1, w20
    mov     w2, #220
    mov     w3, #24
    movz    w4, #62422
    movk    w4, #255, lsl #16
    bl      fill_rect
    add     w0, w23, #6
    add     w1, w20, #4
    mov     x2, x24
    movz    w3, #12859
    movk    w3, #23, lsl #16
    mov     w4, #22
    bl      mail_text_trunc
    ldr     w0, [x24, #228]
    bl      mail_format_size
    add     w0, w23, #150
    add     w1, w20, #4
    adrp    x2, mail_size_buf
    add     x2, x2, :lo12:mail_size_buf
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w23, w23, #228
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w0, [x0]
    adrp    x1, mail_cw
    add     x1, x1, :lo12:mail_cw
    ldr     w1, [x1]
    add     w0, w0, w1
    sub     w0, w0, #228
    cmp     w23, w0
    b.le    mail_read_chip_next
    mov     w23, w19
    add     w20, w20, #28
mail_read_chip_next:
    add     w22, w22, #1
    b       mail_read_chip_loop
mail_read_chips_done:
    add     w20, w20, #30
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_str_att_hint
    add     x2, x2, :lo12:mail_str_att_hint
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w20, w20, #18
mail_read_html:
    // fundo branco da area HTML
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
    ldr     w2, [x2]
    adrp    x3, mail_cy
    add     x3, x3, :lo12:mail_cy
    ldr     w3, [x3]
    adrp    x4, mail_ch
    add     x4, x4, :lo12:mail_ch
    ldr     w4, [x4]
    add     w3, w3, w4
    sub     w3, w3, w20
    sub     w3, w3, #24
    str     w3, [sp, #72]
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      fill_rect
    adrp    x0, html_view_h
    add     x0, x0, :lo12:html_view_h
    ldr     w1, [sp, #72]
    str     w1, [x0]
    adrp    x0, mail_html_buf
    add     x0, x0, :lo12:mail_html_buf
    adrp    x1, mail_html_len
    add     x1, x1, :lo12:mail_html_len
    ldr     w1, [x1]
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
    ldr     w2, [x2]
    sub     w2, w2, #16
    add     w3, w19, #8
    add     w4, w20, #4
    adrp    x5, mail_read_scroll
    add     x5, x5, :lo12:mail_read_scroll
    ldr     w5, [x5]
    bl      html_draw
    adrp    x1, mail_read_h
    add     x1, x1, :lo12:mail_read_h
    str     w0, [x1]
    adrp    x1, mail_read_y
    add     x1, x1, :lo12:mail_read_y
    str     w20, [x1]
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// mail_draw_compose2: campos + formatacao + anexos + editor
mail_draw_compose2:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w19, [x0]
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w20, [x0]
    add     w20, w20, #34
    mov     w0, w19
    add     w1, w20, #6
    adrp    x2, mail_str_lbl_to
    add     x2, x2, :lo12:mail_str_lbl_to
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w0, w19, #80
    mov     w1, w20
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
    ldr     w2, [x2]
    sub     w2, w2, #80
    mov     w3, #28
    adrp    x4, mail_cmp_to
    add     x4, x4, :lo12:mail_cmp_to
    adrp    x5, mail_cmp_focus
    add     x5, x5, :lo12:mail_cmp_focus
    ldr     w5, [x5]
    cmp     w5, #0
    cset    w5, eq
    mov     w6, #0
    bl      mail_field_draw
    add     w20, w20, #36
    mov     w0, w19
    add     w1, w20, #6
    adrp    x2, mail_str_lbl_subject
    add     x2, x2, :lo12:mail_str_lbl_subject
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w0, w19, #80
    mov     w1, w20
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
    ldr     w2, [x2]
    sub     w2, w2, #80
    mov     w3, #28
    adrp    x4, mail_cmp_subject
    add     x4, x4, :lo12:mail_cmp_subject
    adrp    x5, mail_cmp_focus
    add     x5, x5, :lo12:mail_cmp_focus
    ldr     w5, [x5]
    cmp     w5, #1
    cset    w5, eq
    mov     w6, #0
    bl      mail_field_draw
    add     w20, w20, #38
    // barra de formatacao
    mov     w21, #0
mail_fmt_loop:
    cmp     w21, #11
    b.ge    mail_fmt_done
    mov     w0, #48
    mul     w0, w21, w0
    add     w0, w0, w19
    mov     w1, w20
    mov     w2, #44
    mov     w3, #24
    adrp    x4, mail_fmt_labels
    add     x4, x4, :lo12:mail_fmt_labels
    ldr     x4, [x4, w21, uxtw #3]
    str     w21, [sp, #56]
    bl      draw_button
    ldr     w21, [sp, #56]
    add     w21, w21, #1
    b       mail_fmt_loop
mail_fmt_done:
    add     w20, w20, #30
    // chips de anexos a enviar
    adrp    x0, mail_cmp_att_n
    add     x0, x0, :lo12:mail_cmp_att_n
    ldr     w21, [x0]
    cbz     w21, mail_cmp_editor
    mov     w22, #0
    mov     w23, w19
mail_cmp_chip_loop:
    cmp     w22, w21
    b.ge    mail_cmp_chips_done
    mov     w0, w22
    bl      mail_compose_att_info
    mov     x24, x0
    str     w1, [sp, #60]
    mov     w0, w23
    mov     w1, w20
    mov     w2, #240
    mov     w3, #24
    movz    w4, #61668
    movk    w4, #232, lsl #16
    bl      fill_rect
    add     w0, w23, #6
    add     w1, w20, #4
    mov     x2, x24
    movz    w3, #12859
    movk    w3, #23, lsl #16
    mov     w4, #20
    bl      mail_text_trunc
    ldr     w0, [sp, #60]
    bl      mail_format_size
    add     w0, w23, #160
    add     w1, w20, #4
    adrp    x2, mail_size_buf
    add     x2, x2, :lo12:mail_size_buf
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w0, w23, #222
    add     w1, w20, #4
    adrp    x2, mail_str_x
    add     x2, x2, :lo12:mail_str_x
    movz    w3, #14890
    movk    w3, #176, lsl #16
    bl      draw_text_t
    add     w23, w23, #248
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w0, [x0]
    adrp    x1, mail_cw
    add     x1, x1, :lo12:mail_cw
    ldr     w1, [x1]
    add     w0, w0, w1
    sub     w0, w0, #248
    cmp     w23, w0
    b.le    1f
    mov     w23, w19
    add     w20, w20, #28
1:  add     w22, w22, #1
    b       mail_cmp_chip_loop
mail_cmp_chips_done:
    add     w20, w20, #30
mail_cmp_editor:
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
    ldr     w2, [x2]
    adrp    x3, mail_cy
    add     x3, x3, :lo12:mail_cy
    ldr     w3, [x3]
    adrp    x4, mail_ch
    add     x4, x4, :lo12:mail_ch
    ldr     w4, [x4]
    add     w3, w3, w4
    sub     w3, w3, w20
    sub     w3, w3, #24
    str     w3, [sp, #72]
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      fill_rect
    adrp    x0, mail_cmp_editor_y
    add     x0, x0, :lo12:mail_cmp_editor_y
    str     w20, [x0]
    add     w0, w19, #8
    add     w1, w20, #4
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
    ldr     w2, [x2]
    sub     w2, w2, #16
    ldr     w3, [sp, #72]
    sub     w3, w3, #8
    adrp    x4, mail_cmp_scroll
    add     x4, x4, :lo12:mail_cmp_scroll
    ldr     w4, [x4]
    mov     w5, #0x10000
    cmp     w4, w5                 // scroll saneado
    b.le    1f
    mov     w4, #0
    adrp    x4, mail_cmp_scroll
    add     x4, x4, :lo12:mail_cmp_scroll
    str     w4, [x4]
1:  adrp    x4, mail_cmp_scroll
    add     x4, x4, :lo12:mail_cmp_scroll
    ldr     w4, [x4]
    bl      hdoc_draw
    adrp    x1, mail_cmp_h
    add     x1, x1, :lo12:mail_cmp_h
    str     w0, [x1]
    // seguir cursor (so com y saneado)
    mov     w2, #0x10000
    cmp     w1, w2
    b.gt    2f
    cmp     w1, #0
    b.lt    2f
    adrp    x0, mail_cmp_scroll
    add     x0, x0, :lo12:mail_cmp_scroll
    ldr     w0, [x0]
    cmp     w1, w0
    b.ge    1f
    adrp    x0, mail_cmp_scroll
    add     x0, x0, :lo12:mail_cmp_scroll
    str     w1, [x0]
    b       2f
1:  ldr     w2, [sp, #72]
    sub     w2, w2, #40
    add     w2, w0, w2
    cmp     w1, w2
    b.le    2f
    sub     w1, w1, w2
    add     w0, w0, w1
    adrp    x1, mail_cmp_scroll
    add     x1, x1, :lo12:mail_cmp_scroll
    str     w0, [x1]
2:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// mail_picker_refresh
mail_picker_refresh:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, mail_picker_path
    add     x0, x0, :lo12:mail_picker_path
    ldrb    w0, [x0]
    cbnz    w0, 1f
    adrp    x0, mail_picker_path
    add     x0, x0, :lo12:mail_picker_path
    adrp    x1, mail_str_dir_usuario
    add     x1, x1, :lo12:mail_str_dir_usuario
    mov     w2, #256
    bl      mail_strcpy
1:  adrp    x0, mail_picker_path
    add     x0, x0, :lo12:mail_picker_path
    adrp    x1, mail_dir_entries
    add     x1, x1, :lo12:mail_dir_entries
    mov     w2, #64
    bl      fs_list_path
    cmp     w0, #0
    b.ge    2f
    mov     w0, #0
2:  adrp    x1, mail_picker_n
    add     x1, x1, :lo12:mail_picker_n
    str     w0, [x1]
    ldp     x19, x30, [sp], #16
    ret

mail_draw_picker:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w19, [x0]
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w20, [x0]
    add     w20, w20, #34
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_str_picker_title
    add     x2, x2, :lo12:mail_str_picker_title
    movz    w3, #12859
    movk    w3, #23, lsl #16
    mov     w4, #1
    bl      draw_text_p
    add     w20, w20, #24
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_picker_path
    add     x2, x2, :lo12:mail_picker_path
    movz    w3, #29818
    movk    w3, #95, lsl #16
    mov     w4, #80
    bl      mail_text_trunc
    add     w20, w20, #26
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_str_picker_up
    add     x2, x2, :lo12:mail_str_picker_up
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w20, w20, #24
    adrp    x0, mail_picker_n
    add     x0, x0, :lo12:mail_picker_n
    ldr     w21, [x0]
    mov     w22, #0
1:  cmp     w22, w21
    b.ge    9f
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w0, [x0]
    adrp    x1, mail_ch
    add     x1, x1, :lo12:mail_ch
    ldr     w1, [x1]
    add     w0, w0, w1
    sub     w0, w0, #50
    cmp     w20, w0
    b.ge    9f
    mov     w0, #288
    mul     w0, w22, w0
    adrp    x1, mail_dir_entries
    add     x1, x1, :lo12:mail_dir_entries
    add     x1, x1, w0, uxtw
    str     x1, [sp, #40]
    ldr     w0, [x1, #268]
    cbz     w0, 2f
    mov     w0, w19
    mov     w1, w20
    adrp    x2, mail_str_folder_icon
    add     x2, x2, :lo12:mail_str_folder_icon
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
2:  add     w0, w19, #28
    mov     w1, w20
    ldr     x2, [sp, #40]
    movz    w3, #12859
    movk    w3, #23, lsl #16
    mov     w4, #60
    bl      mail_text_trunc
    ldr     x1, [sp, #40]
    ldr     w0, [x1, #268]
    cbnz    w0, 3f
    ldr     x0, [x1, #256]
    bl      mail_format_size
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w0, [x0]
    adrp    x1, mail_cw
    add     x1, x1, :lo12:mail_cw
    ldr     w1, [x1]
    add     w0, w0, w1
    sub     w0, w0, #90
    mov     w1, w20
    adrp    x2, mail_size_buf
    add     x2, x2, :lo12:mail_size_buf
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
3:  add     w20, w20, #24
    add     w22, w22, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mail_click_rich: w0=px w1=py (absolutos) -> trata conteudo
mail_click_rich:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_PICKER
    b.eq    mail_click_picker
    cmp     w0, #MAIL_MODE_READ
    b.eq    mail_click_read2
    cmp     w0, #MAIL_MODE_COMPOSE
    b.eq    mail_click_compose2
    cmp     w0, #MAIL_MODE_LIST
    b.ne    mail_click_rich_ret
    // lista: separadores
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w0, [x0]
    add     w0, w0, #34
    cmp     w20, w0
    b.lt    mail_click_rich_ret
    add     w0, w0, #24
    cmp     w20, w0
    b.ge    mail_click_list_search
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w0, [x0]
    sub     w1, w19, w0
    cmp     w1, #0
    b.lt    mail_click_rich_ret
    mov     w2, #118
    udiv    w1, w1, w2
    cmp     w1, #4
    b.ge    mail_click_rich_ret
    adrp    x0, mail_folder
    add     x0, x0, :lo12:mail_folder
    str     w1, [x0]
    adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    str     wzr, [x0]
    bl      mail_db_refresh_list
    b       mail_click_rich_ret
mail_click_list_search:
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w0, [x0]
    add     w0, w0, #62
    cmp     w20, w0
    b.lt    mail_click_rich_ret
    add     w0, w0, #26
    cmp     w20, w0
    b.ge    mail_click_list_rows
    adrp    x0, mail_search_focus
    add     x0, x0, :lo12:mail_search_focus
    mov     w1, #1
    str     w1, [x0]
    b       mail_click_rich_ret
mail_click_list_rows:
    adrp    x0, mail_search_focus
    add     x0, x0, :lo12:mail_search_focus
    str     wzr, [x0]
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w0, [x0]
    add     w0, w0, #96
    sub     w1, w20, w0
    cmp     w1, #0
    b.lt    mail_click_rich_ret
    mov     w2, #36
    udiv    w1, w1, w2
    adrp    x0, mail_list_n
    add     x0, x0, :lo12:mail_list_n
    ldr     w0, [x0]
    cmp     w1, w0
    b.ge    mail_click_rich_ret
    adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    str     w1, [x0]
    mov     w0, w1
    bl      mail_list_entry
    cbz     x0, mail_click_rich_ret
    ldr     w21, [x0]
    ldr     w0, [x0, #4]
    cmp     w0, #MAIL_FOLDER_DRAFTS
    b.eq    1f
    mov     w0, w21
    bl      mail_open_message
    b       mail_click_rich_ret
1:  mov     w0, w21
    bl      mail_draft_open
    b       mail_click_rich_ret
mail_click_read2:
    // chips de anexos: recalcular posicoes como no desenho
    bl      mail_att_visible_count
    cbz     w0, mail_click_read_html
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w21, [x0]
    add     w21, w21, #34+28+20+20+18
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w22, [x0]
    mov     w0, #0
    str     w0, [sp, #40]
mail_click_chip_loop:
    ldr     w0, [sp, #40]
    adrp    x1, mail_att_n
    add     x1, x1, :lo12:mail_att_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    mail_click_read_html
    bl      mail_att_entry
    ldr     w0, [x0, #232]
    cbnz    w0, mail_click_chip_next
    mov     w0, w19
    mov     w1, w20
    mov     w2, w22
    mov     w3, w21
    mov     w4, #220
    mov     w5, #24
    bl      mail_hit
    cbz     w0, mail_click_chip_adv
    ldr     w0, [sp, #40]
    bl      mail_attachment_open
    cmp     w0, #0
    b.lt    1f
    adrp    x0, mail_str_att_opened
    add     x0, x0, :lo12:mail_str_att_opened
    bl      mail_set_status
    b       mail_click_rich_ret
1:  adrp    x0, mail_str_att_saved_dl
    add     x0, x0, :lo12:mail_str_att_saved_dl
    bl      mail_set_status
    b       mail_click_rich_ret
mail_click_chip_adv:
    add     w22, w22, #228
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w0, [x0]
    adrp    x1, mail_cw
    add     x1, x1, :lo12:mail_cw
    ldr     w1, [x1]
    add     w0, w0, w1
    sub     w0, w0, #228
    cmp     w22, w0
    b.le    mail_click_chip_next
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w22, [x0]
    add     w21, w21, #28
mail_click_chip_next:
    ldr     w0, [sp, #40]
    add     w0, w0, #1
    str     w0, [sp, #40]
    b       mail_click_chip_loop
mail_click_read_html:
    mov     w0, w19
    mov     w1, w20
    bl      html_link_at
    cbz     x0, mail_click_rich_ret
    mov     x1, x0
    adrp    x0, mail_last_link
    add     x0, x0, :lo12:mail_last_link
    mov     w2, #256
    bl      mail_strcpy
    adrp    x0, mail_str_link_prefix
    add     x0, x0, :lo12:mail_str_link_prefix
    bl      mail_set_status
    // acrescentar URL ao estado se couber
    adrp    x0, mail_status_buf
    add     x0, x0, :lo12:mail_status_buf
    bl      mail_strlen
    adrp    x1, mail_status_buf
    add     x1, x1, :lo12:mail_status_buf
    add     x0, x1, w0, uxtw
    adrp    x1, mail_last_link
    add     x1, x1, :lo12:mail_last_link
    mov     w2, #60
    bl      mail_strcpy
    b       mail_click_rich_ret
mail_click_compose2:
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w0, [x0]
    add     w0, w0, #34
    sub     w1, w20, w0
    cmp     w1, #0
    b.lt    mail_click_rich_ret
    cmp     w1, #28
    b.lt    mail_cmp_focus0
    cmp     w1, #36
    b.lt    mail_click_rich_ret
    cmp     w1, #64
    b.lt    mail_cmp_focus1
    cmp     w1, #72
    b.lt    mail_click_rich_ret
    cmp     w1, #96
    b.lt    mail_click_fmt
    // chips/editor: posicao do editor guardada
    adrp    x0, mail_cmp_editor_y
    add     x0, x0, :lo12:mail_cmp_editor_y
    ldr     w0, [x0]
    cmp     w20, w0
    b.lt    mail_click_cmp_chips
    // clique no editor
    adrp    x0, mail_cmp_focus
    add     x0, x0, :lo12:mail_cmp_focus
    mov     w1, #2
    str     w1, [x0]
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w0, [x0]
    sub     w0, w19, w0
    sub     w0, w0, #8
    adrp    x1, mail_cmp_editor_y
    add     x1, x1, :lo12:mail_cmp_editor_y
    ldr     w1, [x1]
    sub     w1, w20, w1
    sub     w1, w1, #4
    adrp    x2, mail_cw
    add     x2, x2, :lo12:mail_cw
    ldr     w2, [x2]
    sub     w2, w2, #16
    adrp    x3, mail_cmp_scroll
    add     x3, x3, :lo12:mail_cmp_scroll
    ldr     w3, [x3]
    bl      hdoc_click
    b       mail_click_rich_ret
mail_cmp_focus0:
    adrp    x0, mail_cmp_focus
    add     x0, x0, :lo12:mail_cmp_focus
    str     wzr, [x0]
    b       mail_click_rich_ret
mail_cmp_focus1:
    adrp    x0, mail_cmp_focus
    add     x0, x0, :lo12:mail_cmp_focus
    mov     w1, #1
    str     w1, [x0]
    b       mail_click_rich_ret
mail_click_fmt:
    adrp    x0, mail_cmp_focus
    add     x0, x0, :lo12:mail_cmp_focus
    mov     w1, #2
    str     w1, [x0]
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w0, [x0]
    sub     w1, w19, w0
    cmp     w1, #0
    b.lt    mail_click_rich_ret
    mov     w2, #48
    udiv    w1, w1, w2
    cmp     w1, #11
    b.ge    mail_click_rich_ret
    mov     w0, w1
    bl      mail_fmt_action
    b       mail_click_rich_ret
mail_click_cmp_chips:
    // chips a partir de cy+34+36+38+30
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w21, [x0]
    add     w21, w21, #138
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w22, [x0]
    mov     w0, #0
    str     w0, [sp, #40]
1:  ldr     w0, [sp, #40]
    adrp    x1, mail_cmp_att_n
    add     x1, x1, :lo12:mail_cmp_att_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    mail_click_rich_ret
    mov     w0, w19
    mov     w1, w20
    mov     w2, w22
    mov     w3, w21
    mov     w4, #240
    mov     w5, #24
    bl      mail_hit
    cbz     w0, 2f
    // x no fim remove
    sub     w0, w19, w22
    cmp     w0, #210
    b.lt    mail_click_rich_ret
    ldr     w0, [sp, #40]
    bl      mail_compose_remove_attachment
    adrp    x0, mail_str_att_removed
    add     x0, x0, :lo12:mail_str_att_removed
    bl      mail_set_status
    b       mail_click_rich_ret
2:  add     w22, w22, #248
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w0, [x0]
    adrp    x1, mail_cw
    add     x1, x1, :lo12:mail_cw
    ldr     w1, [x1]
    add     w0, w0, w1
    sub     w0, w0, #248
    cmp     w22, w0
    b.le    3f
    adrp    x0, mail_cx
    add     x0, x0, :lo12:mail_cx
    ldr     w22, [x0]
    add     w21, w21, #28
3:  ldr     w0, [sp, #40]
    add     w0, w0, #1
    str     w0, [sp, #40]
    b       1b
mail_click_picker:
    adrp    x0, mail_cy
    add     x0, x0, :lo12:mail_cy
    ldr     w0, [x0]
    add     w0, w0, #34+24+26
    sub     w1, w20, w0
    cmp     w1, #0
    b.lt    mail_click_rich_ret
    mov     w2, #24
    udiv    w21, w1, w2
    cbz     w21, mail_picker_up
    sub     w21, w21, #1
    adrp    x0, mail_picker_n
    add     x0, x0, :lo12:mail_picker_n
    ldr     w0, [x0]
    cmp     w21, w0
    b.ge    mail_click_rich_ret
    mov     w0, #288
    mul     w0, w21, w0
    adrp    x1, mail_dir_entries
    add     x1, x1, :lo12:mail_dir_entries
    add     x21, x1, w0, uxtw
    // caminho completo
    adrp    x0, mail_path_scratch
    add     x0, x0, :lo12:mail_path_scratch
    adrp    x1, mail_picker_path
    add     x1, x1, :lo12:mail_picker_path
    mov     w2, #256
    bl      mail_strcpy
    adrp    x0, mail_path_scratch
    add     x0, x0, :lo12:mail_path_scratch
    bl      mail_strlen
    cmp     w0, #1
    b.le    1f
    adrp    x1, mail_path_scratch
    add     x1, x1, :lo12:mail_path_scratch
    sub     w2, w0, #1
    ldrb    w2, [x1, x2]
    cmp     w2, #'/'
    b.eq    1f
    mov     w2, #'/'
    strb    w2, [x1, x0]
    add     w0, w0, #1
    strb    wzr, [x1, x0]
1:  adrp    x0, mail_path_scratch
    add     x0, x0, :lo12:mail_path_scratch
    bl      mail_strlen
    adrp    x1, mail_path_scratch
    add     x1, x1, :lo12:mail_path_scratch
    add     x0, x1, w0, uxtw
    mov     x1, x21
    mov     w2, #96
    bl      mail_strcpy
    ldr     w0, [x21, #268]
    cbnz    w0, 2f
    adrp    x0, mail_path_scratch
    add     x0, x0, :lo12:mail_path_scratch
    bl      mail_compose_add_attachment
    cbnz    w0, 3f
    adrp    x0, mail_str_att_added
    add     x0, x0, :lo12:mail_str_att_added
    bl      mail_set_status
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    mov     w1, #MAIL_MODE_COMPOSE
    str     w1, [x0]
    b       mail_click_rich_ret
3:  adrp    x0, mail_str_att_add_err
    add     x0, x0, :lo12:mail_str_att_add_err
    bl      mail_set_status
    b       mail_click_rich_ret
2:  adrp    x0, mail_picker_path
    add     x0, x0, :lo12:mail_picker_path
    adrp    x1, mail_path_scratch
    add     x1, x1, :lo12:mail_path_scratch
    mov     w2, #256
    bl      mail_strcpy
    bl      mail_picker_refresh
    b       mail_click_rich_ret
mail_picker_up:
    adrp    x0, mail_picker_path
    add     x0, x0, :lo12:mail_picker_path
    bl      mail_strlen
    mov     w1, w0
1:  cbz     w1, 2f
    sub     w1, w1, #1
    adrp    x0, mail_picker_path
    add     x0, x0, :lo12:mail_picker_path
    ldrb    w2, [x0, x1]
    cmp     w2, #'/'
    b.ne    1b
    cbz     w1, 3f
    strb    wzr, [x0, x1]
    b       2f
3:  mov     w2, #'/'
    strb    w2, [x0]
    strb    wzr, [x0, #1]
2:  bl      mail_picker_refresh
mail_click_rich_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mail_fmt_action: w0=botao formatacao
mail_fmt_action:
    stp     x19, x30, [sp, #-32]!
    str     x20, [sp, #16]
    mov     w19, w0
    cmp     w19, #0
    b.ne    1f
    mov     w0, #1
    bl      hdoc_toggle
    b       9f
1:  cmp     w19, #1
    b.ne    2f
    mov     w0, #2
    bl      hdoc_toggle
    b       9f
2:  cmp     w19, #2
    b.ne    3f
    mov     w0, #4
    bl      hdoc_toggle
    b       9f
3:  cmp     w19, #3
    b.ne    4f
    mov     w0, #1
    bl      hdoc_set_block
    b       9f
4:  cmp     w19, #4
    b.ne    5f
    mov     w0, #2
    bl      hdoc_set_block
    b       9f
5:  cmp     w19, #5
    b.ne    6f
    mov     w0, #7
    bl      hdoc_set_block
    b       9f
6:  cmp     w19, #6
    b.ne    7f
    mov     w0, #8
    bl      hdoc_set_block
    b       9f
7:  cmp     w19, #7
    b.ne    8f
    mov     w0, #9
    bl      hdoc_set_block
    b       9f
8:  cmp     w19, #8
    b.ne    10f
    // Link: usa URL guardado ou exemplo editavel
    adrp    x0, mail_last_link
    add     x0, x0, :lo12:mail_last_link
    ldrb    w0, [x0]
    cbnz    w0, 11f
    adrp    x0, mail_str_https_example
    add     x0, x0, :lo12:mail_str_https_example
    bl      hdoc_insert_link
    b       9f
11: adrp    x0, mail_last_link
    add     x0, x0, :lo12:mail_last_link
    bl      hdoc_insert_link
    b       9f
10: cmp     w19, #9
    b.ne    12f
    mov     w0, #0
    bl      hdoc_set_block
    b       9f
12: // Cor: ciclar paleta
    adrp    x0, mail_color_idx
    add     x0, x0, :lo12:mail_color_idx
    ldr     w1, [x0]
    add     w1, w1, #1
    cmp     w1, #6
    b.lt    13f
    mov     w1, #0
13: str     w1, [x0]
    adrp    x0, mail_color_palette
    add     x0, x0, :lo12:mail_color_palette
    ldr     w0, [x0, w1, uxtw #2]
    bl      hdoc_set_color
9:  ldr     x20, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// mail_key_rich: w0=tecla (modos lista/leitura/compor)
// -> w0=1 tratado
mail_key_rich:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x0, mail_mode
    add     x0, x0, :lo12:mail_mode
    ldr     w0, [x0]
    cmp     w0, #MAIL_MODE_COMPOSE
    b.eq    mail_key_cmp2
    cmp     w0, #MAIL_MODE_READ
    b.eq    mail_key_read2
    cmp     w0, #MAIL_MODE_LIST
    b.ne    mail_key_rich_no
    adrp    x0, mail_search_focus
    add     x0, x0, :lo12:mail_search_focus
    ldr     w0, [x0]
    cbz     w0, mail_key_list2
    cmp     w19, #13
    b.eq    1f
    cmp     w19, #10
    b.ne    2f
1:  adrp    x0, mail_search_focus
    add     x0, x0, :lo12:mail_search_focus
    str     wzr, [x0]
    b       mail_key_rich_yes
2:  adrp    x0, mail_search_buf
    add     x0, x0, :lo12:mail_search_buf
    mov     w1, #64
    mov     w2, w19
    bl      mail_edit_key
    bl      mail_db_refresh_list
    b       mail_key_rich_yes
mail_key_list2:
    cmp     w19, #257
    b.eq    1f
    cmp     w19, #256
    b.eq    2f
    cmp     w19, #13
    b.eq    3f
    cmp     w19, #10
    b.eq    3f
    cmp     w19, #127
    b.eq    4f
    cmp     w19, #8
    b.ne    mail_key_rich_no
4:  // apagar: Lixeira/tombstone
    adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    ldr     w0, [x0]
    bl      mail_list_entry
    cbz     x0, mail_key_rich_yes
    ldr     w0, [x0]
    bl      mail_db_delete
    adrp    x0, mail_str_deleted
    add     x0, x0, :lo12:mail_str_deleted
    bl      mail_set_status
    b       mail_key_rich_yes
1:  adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    ldr     w1, [x0]
    add     w1, w1, #1
    adrp    x2, mail_list_n
    add     x2, x2, :lo12:mail_list_n
    ldr     w2, [x2]
    cmp     w1, w2
    b.ge    mail_key_rich_yes
    str     w1, [x0]
    b       mail_key_rich_yes
2:  adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    ldr     w1, [x0]
    cbz     w1, mail_key_rich_yes
    sub     w1, w1, #1
    str     w1, [x0]
    b       mail_key_rich_yes
3:  adrp    x0, mail_sel
    add     x0, x0, :lo12:mail_sel
    ldr     w0, [x0]
    bl      mail_list_entry
    cbz     x0, mail_key_rich_yes
    ldr     w19, [x0]
    ldr     w0, [x0, #4]
    cmp     w0, #MAIL_FOLDER_DRAFTS
    b.eq    5f
    mov     w0, w19
    bl      mail_open_message
    b       mail_key_rich_yes
5:  mov     w0, w19
    bl      mail_draft_open
    b       mail_key_rich_yes
mail_key_read2:
    cmp     w19, #257
    b.eq    1f
    cmp     w19, #256
    b.eq    2f
    cmp     w19, #'r'
    b.eq    3f
    cmp     w19, #'f'
    b.eq    4f
    b       mail_key_rich_no
1:  adrp    x0, mail_read_scroll
    add     x0, x0, :lo12:mail_read_scroll
    ldr     w1, [x0]
    add     w1, w1, #48
    adrp    x2, mail_read_h
    add     x2, x2, :lo12:mail_read_h
    ldr     w2, [x2]
    cmp     w1, w2
    b.le    5f
    mov     w1, w2
5:  str     w1, [x0]
    b       mail_key_rich_yes
2:  adrp    x0, mail_read_scroll
    add     x0, x0, :lo12:mail_read_scroll
    ldr     w1, [x0]
    sub     w1, w1, #48
    cmp     w1, #0
    b.ge    6f
    mov     w1, #0
6:  str     w1, [x0]
    b       mail_key_rich_yes
3:  bl      mail_compose_reply
    b       mail_key_rich_yes
4:  bl      mail_compose_forward
    b       mail_key_rich_yes
mail_key_cmp2:
    cmp     w19, #9
    b.eq    1f
    adrp    x0, mail_cmp_focus
    add     x0, x0, :lo12:mail_cmp_focus
    ldr     w0, [x0]
    cmp     w0, #2
    b.eq    2f
    cmp     w19, #13
    b.eq    1f
    cmp     w19, #10
    b.eq    1f
    cmp     w0, #0
    b.eq    3f
    adrp    x0, mail_cmp_subject
    add     x0, x0, :lo12:mail_cmp_subject
    mov     w1, #96
    b       4f
3:  adrp    x0, mail_cmp_to
    add     x0, x0, :lo12:mail_cmp_to
    mov     w1, #64
4:  mov     w2, w19
    bl      mail_edit_key
    b       mail_key_rich_yes
2:  mov     w0, w19
    bl      hdoc_key
    b       mail_key_rich_yes
1:  adrp    x0, mail_cmp_focus
    add     x0, x0, :lo12:mail_cmp_focus
    ldr     w1, [x0]
    add     w1, w1, #1
    cmp     w1, #3
    b.lt    5f
    mov     w1, #0
5:  str     w1, [x0]
mail_key_rich_yes:
    mov     w0, #1
    b       mail_key_rich_ret
mail_key_rich_no:
    mov     w0, #0
mail_key_rich_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- dados do motor rico ----------
.section .rodata,"a",@progbits
mail_db_magic:      .ascii "PIOSMAIL"
mail_db_footer_magic:.ascii "PIOSEND1"
mail_db_path:       .asciz "/Sistema/Aplicativos/dados/email.db"
mail_str_dir_sistema:.asciz "/Sistema"
mail_str_dir_apps:  .asciz "/Sistema/Aplicativos"
mail_str_dir_dados: .asciz "/Sistema/Aplicativos/dados"
mail_str_dir_usuario:.asciz "/Usu\303\241rio"
mail_str_dir_downloads:.asciz "/Usu\303\241rio/Downloads"
mail_str_dir_documentos:.asciz "/Documentos"
mail_str_root:      .asciz "/"
mail_str_dot_eml:   .asciz ".eml"
mail_cs_iso:        .asciz "iso-8859"
mail_cs_1252:       .asciz "1252"
mail_cs_latin:      .asciz "latin"
mail_enc_base64:    .asciz "base64"
mail_enc_qp:        .asciz "quoted-printable"
mail_hn_ctype:      .asciz "content-type"
mail_hn_encoding:   .asciz "content-transfer-encoding"
mail_hn_disposition:.asciz "content-disposition"
mail_hn_cid:        .asciz "content-id"
mail_hn_subject:    .asciz "subject"
mail_hn_from:       .asciz "from"
mail_hn_to:         .asciz "to"
mail_hn_date:       .asciz "date"
mail_hn_msgid:      .asciz "message-id"
mail_p_boundary:    .asciz "boundary"
mail_p_charset:     .asciz "charset"
mail_p_name:        .asciz "name"
mail_p_filename:    .asciz "filename"
mail_p_filename_star:.asciz "filename*"
mail_mime_multipart:.asciz "multipart/"
mail_mime_text_html:.asciz "text/html"
mail_mime_text_plain:.asciz "text/plain"
mail_mime_image:    .asciz "image/"
mail_mime_octet:    .asciz "application/octet-stream"
mail_disp_attachment:.asciz "attachment"
mail_str_att_default:.asciz "anexo"
mail_str_html_pre_open:.asciz "<html><body><pre>"
mail_str_html_pre_close:.asciz "</pre></body></html>"
mail_str_ent_amp:   .asciz "&amp;"
mail_str_ent_lt:    .asciz "&lt;"
mail_str_ent_gt:    .asciz "&gt;"
mail_b64_alphabet:  .asciz "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
mail_str_ew_open:   .asciz "=?utf-8?B?"
mail_str_ew_close:  .asciz "?="
mail_str_hdr_date:  .asciz "Date: "
mail_str_date_tz:   .asciz " +0000\r\n"
mail_str_hdr_msgid: .asciz "Message-ID: <pios-"
mail_str_msgid_domain:.asciz "@pios.local>\r\n"
mail_str_mime_version:.asciz "MIME-Version: 1.0\r\n"
mail_str_ct_mixed:  .asciz "Content-Type: multipart/mixed; boundary=\""
mail_str_ct_alt:    .asciz "Content-Type: multipart/alternative; boundary=\""
mail_str_quote_crlf2:.asciz "\"\r\n\r\n"
mail_str_quote_crlf:.asciz "\"\r\n"
mail_str_ct_text:   .asciz "Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n"
mail_str_ct_html:   .asciz "Content-Type: text/html; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n"
mail_str_ct_att1:   .asciz "Content-Type: "
mail_str_ct_att_name:.asciz "; name=\""
mail_str_cte_b64:   .asciz "Content-Transfer-Encoding: base64\r\n"
mail_str_disp_att:  .asciz "Content-Disposition: attachment; filename=\""
mail_str_boundary_prefix:.asciz "----=_PiOS_"
mail_str_dashdash:  .asciz "--"
mail_str_dashdash_crlf:.asciz "--\r\n"
mail_month_names:   .asciz "Jan\0Feb\0Mar\0Apr\0May\0Jun\0Jul\0Aug\0Sep\0Oct\0Nov\0Dec\0"
mail_str_https:     .asciz "https://"
mail_str_http:      .asciz "http://"
mail_str_cid:       .asciz "cid:"
mail_str_data:      .asciz "data:"
mail_str_img_cert_validade:.asciz "Imagem n\343o carregada: certificado expirado (data/hora?)."
mail_str_img_cert_nome:.asciz "Imagem n\343o carregada: certificado de outro servidor."
mail_str_img_cert_confianca:.asciz "Imagem n\343o carregada: certificado n\343o confi\341vel."
mail_str_img_tls_err:.asciz "Imagem n\343o carregada: falha na conex\343o segura."
mail_str_img_clock_err:.asciz "Imagem n\343o carregada: data/hora por acertar."
mail_str_img_src_err:.asciz "Imagem nao encontrada (cid/origem)."
mail_str_img_http_err:.asciz "Imagem remota n\343o carregada (rede/servidor)."
mail_str_img_fmt_err:.asciz "Formato de imagem nao descodificado."
mail_str_re:        .asciz "Re: "
mail_str_fwd:       .asciz "Fwd: "
mail_str_quote_intro:.asciz "Em "
mail_str_quote_intro2:.asciz " escreveu:\n"
mail_str_draft_saved:.asciz "Rascunho guardado em Rascunhos."
mail_str_draft_err: .asciz "Erro ao guardar rascunho."
mail_str_lbl_search:.asciz "Buscar"
mail_str_no_msgs_db:.asciz "Sem mensagens nesta pasta. Toque em Receber ou Escrever."
mail_str_attachments:.asciz "Anexos:"
mail_str_att_hint:  .asciz "Clique num anexo: guarda em Downloads e abre pelo tipo."
mail_str_att_opened:.asciz "Anexo guardado em Downloads e aberto."
mail_str_att_saved_dl:.asciz "Anexo guardado em Downloads (tipo sem app associada)."
mail_str_att_removed:.asciz "Anexo removido."
mail_str_att_added: .asciz "Anexo adicionado."
mail_str_att_add_err:.asciz "Nao foi possivel anexar (tamanho/limite?)."
mail_str_link_prefix:.asciz "Link: "
mail_str_deleted:   .asciz "Mensagem movida/apagada."
mail_menu_str_abrir: .asciz "Abrir"
mail_menu_str_resp:  .asciz "Responder"
mail_menu_str_enc:   .asciz "Encaminhar"
mail_menu_str_apagar:.asciz "Apagar"
.align 3
mail_menu_items:
    .quad mail_menu_str_abrir
    .word 1, 0
    .quad mail_menu_str_resp
    .word 2, 0
    .quad mail_menu_str_enc
    .word 3, 0
    .quad mail_menu_str_apagar
    .word 4, 0
mail_str_picker_title:.asciz "Anexar arquivo"
mail_str_picker_up: .asciz ".. (pasta acima)"
mail_str_folder_icon:.asciz "[pasta]"
mail_str_x:         .asciz "x"
mail_str_kb:        .asciz " KB"
mail_str_mb:        .asciz " MB"
mail_str_bytes:     .asciz " B"
mail_str_https_example:.asciz "https://exemplo.pt"
mail_str_btn_reply: .asciz "Responder"
mail_str_btn_forward:.asciz "Encaminhar"
mail_str_btn_delete:.asciz "Apagar"
mail_str_btn_attach:.asciz "Anexar"
mail_str_btn_draft: .asciz "Rascunho"
mail_str_btn_import:.asciz "Importar"
mail_str_imported:  .asciz "Arquivos .eml importados: "
mail_folder_names:
    .quad mail_folder_inbox, mail_folder_sent
    .quad mail_folder_drafts, mail_folder_trash
mail_folder_inbox:  .asciz "Entrada"
mail_folder_sent:   .asciz "Enviados"
mail_folder_drafts: .asciz "Rascunhos"
mail_folder_trash:  .asciz "Lixeira"
mail_fmt_labels:
    .quad mail_fmt_b, mail_fmt_i, mail_fmt_u, mail_fmt_h1
    .quad mail_fmt_h2, mail_fmt_ul, mail_fmt_ol, mail_fmt_quote
    .quad mail_fmt_link, mail_fmt_p, mail_fmt_color
mail_fmt_b:         .asciz "B"
mail_fmt_i:         .asciz "I"
mail_fmt_u:         .asciz "U"
mail_fmt_h1:       .asciz "H1"
mail_fmt_h2:       .asciz "H2"
mail_fmt_ul:       .asciz "Lista"
mail_fmt_ol:       .asciz "Num"
mail_fmt_quote:     .asciz "Cit"
mail_fmt_link:      .asciz "Link"
mail_fmt_p:         .asciz "Parag"
mail_fmt_color:     .asciz "Cor"
.align 2
mail_color_palette: .word 0x0017323B, 0x00C00000, 0x000E5A8A, 0x001E7A4F, 0x00E88B3A, 0x006B21A8
mail_mime_table:
    .quad mail_ext_txt, mail_mime_text_plain
    .quad mail_ext_html, mail_mime_text_html
    .quad mail_ext_png, mail_mime_png
    .quad mail_ext_jpg, mail_mime_jpeg
    .quad mail_ext_jpeg, mail_mime_jpeg
    .quad mail_ext_gif, mail_mime_gif
    .quad mail_ext_bmp, mail_mime_bmp
    .quad mail_ext_svg, mail_mime_svg
    .quad mail_ext_pdf, mail_mime_pdf
    .quad mail_ext_csv, mail_mime_csv
    .quad mail_ext_mp3, mail_mime_mp3
    .quad mail_ext_wav, mail_mime_wav
    .quad mail_ext_mp4, mail_mime_mp4
    .quad mail_ext_zip, mail_mime_zip
    .quad 0, 0
mail_ext_txt: .asciz "txt"
mail_ext_html:.asciz "html"
mail_ext_png: .asciz "png"
mail_ext_jpg: .asciz "jpg"
mail_ext_jpeg:.asciz "jpeg"
mail_ext_gif: .asciz "gif"
mail_ext_bmp: .asciz "bmp"
mail_ext_svg: .asciz "svg"
mail_ext_pdf: .asciz "pdf"
mail_ext_csv: .asciz "csv"
mail_ext_mp3: .asciz "mp3"
mail_ext_wav: .asciz "wav"
mail_ext_mp4: .asciz "mp4"
mail_ext_zip: .asciz "zip"
mail_mime_png:.asciz "image/png"
mail_mime_jpeg:.asciz "image/jpeg"
mail_mime_gif:.asciz "image/gif"
mail_mime_bmp:.asciz "image/bmp"
mail_mime_svg:.asciz "image/svg+xml"
mail_mime_pdf:.asciz "application/pdf"
mail_mime_csv:.asciz "text/csv"
mail_mime_mp3:.asciz "audio/mpeg"
mail_mime_wav:.asciz "audio/wav"
mail_mime_mp4:.asciz "video/mp4"
mail_mime_zip:.asciz "application/zip"
mail_open_table:
    .quad mail_ext_txt, 2
    .quad mail_ext_md, 2
    .quad mail_ext_log, 2
    .quad mail_ext_cfg, 2
    .quad mail_ext_csv, 15
    .quad mail_ext_prs, 16
    .quad mail_ext_jpg, 9
    .quad mail_ext_jpeg, 9
    .quad mail_ext_png, 9
    .quad mail_ext_gif, 9
    .quad mail_ext_bmp, 9
    .quad mail_ext_ppm, 9
    .quad mail_ext_svg, 9
    .quad mail_ext_psd, 9
    .quad mail_ext_wav, 10
    .quad mail_ext_mp3, 10
    .quad mail_ext_flac, 10
    .quad mail_ext_aac, 10
    .quad mail_ext_mid, 8
    .quad mail_ext_midi, 8
    .quad mail_ext_avi, 13
    .quad mail_ext_mjpeg, 13
    .quad mail_ext_mov, 13
    .quad mail_ext_mp4, 13
    .quad mail_ext_eml, 11
    .quad 0, 0
mail_ext_md:.asciz "md"
mail_ext_log:.asciz "log"
mail_ext_cfg:.asciz "cfg"
mail_ext_prs:.asciz "prs"
mail_ext_ppm:.asciz "ppm"
mail_ext_psd:.asciz "psd"
mail_ext_flac:.asciz "flac"
mail_ext_aac:.asciz "aac"
mail_ext_mid:.asciz "mid"
mail_ext_midi:.asciz "midi"
mail_ext_avi:.asciz "avi"
mail_ext_mjpeg:.asciz "mjpeg"
mail_ext_mov:.asciz "mov"
mail_ext_eml:.asciz "eml"

.section .bss,"aw",@nobits
.align 3
mail_folder:        .word 0
mail_search_focus:  .word 0
mail_list_n:        .word 0
mail_cur_id:        .word 0
mail_read_h:        .word 0
mail_read_y:        .word 0
mail_cmp_scroll:    .word 0
mail_cmp_h:         .word 0
mail_cmp_editor_y:  .word 0
mail_cmp_draft_id:  .word 0
mail_color_idx:     .word 0
mail_tab_i:         .word 0
mail_picker_n:      .word 0
mail_text_len:      .word 0
mail_html_len:      .word 0
mail_att_n:         .word 0
mail_att_pool_len:  .word 0
mail_cmp_att_n:     .word 0
mail_cmp_att_pool_len:.word 0
mb_b64_oneline:    .word 0
mail_build_len:     .word 0
mail_boundary_ctr:  .word 0
mail_db_opened:     .word 0
mail_db_n:          .word 0
mail_db_next_id:    .word 0
mail_db_records_end:.word 0
mail_db_len:        .word 0
mail_db_free:       .word 0
mail_send_pos:      .word 0
mail_send_active:   .word 0
mail_send_line_start:.word 0
mp_depth:           .word 0
.align 3
mail_boundary_seed: .quad 0
mail_search_buf:    .space 64
mail_last_link:     .space 256
mail_att_path:      .space 256
mail_picker_path:   .space 1024
mail_path_scratch:  .space 1024
mail_size_buf:      .space 32
mail_num_buf:       .space 32
mail_hdr_subject:   .space 256
mail_hdr_from:      .space 192
mail_hdr_to:        .space 192
mail_hdr_date:      .space 96
mail_hdr_msgid:     .space 128
mp_ctype:           .space 128
mp_boundary:        .space 96
mp_encoding:        .space 32
mp_charset:         .space 32
mp_filename:        .space 96
mp_name:            .space 96
mp_cid:             .space 64
mp_disposition:     .space 64
mp_hdr_name:        .space 64
mp_hdr_val:         .space 1024
mail_dw_charset:    .space 40
mail_dw_scratch:    .space 1024
mail_crc_scratch:   .space 64
mail_idx_scratch:   .space MAIL_DB_IDX_STRIDE
mail_list_view:     .space MAIL_DB_MAX_MSGS*2
mail_dir_entries:   .space 64*288
mail_search_scratch:.space 8192
mail_ser_text:      .space 16384
mail_ser_html:      .space 24576
.align 3
mail_db_idx:        .space MAIL_DB_MAX_MSGS*MAIL_DB_IDX_STRIDE
mail_atts:          .space MAIL_ATT_MAX*MAIL_ATT_STRIDE
mail_cmp_atts:      .space MAIL_CMP_ATT_MAX*MAIL_CMP_ATT_STRIDE
mail_img_cache:     .space MAIL_IMG_SLOTS*320
.align 3
mail_raw_buf:       .space MAIL_RAW_MAX
mail_text_buf:      .space MAIL_TEXT_MAX
mail_part_scratch:  .space MAIL_HTML_MAX
mail_html_buf:      .space MAIL_HTML_MAX
mail_att_pool:      .space MAIL_ATT_POOL_MAX
mail_cmp_att_pool:  .space MAIL_ATT_POOL_MAX
mail_img_cache_px:  .space MAIL_IMG_SLOTS*MAIL_IMG_W*MAIL_IMG_H*4
mail_build_buf:     .space MAIL_BUILD_MAX
mail_db_buf:        .space MAIL_DB_MAX
.section .text,"ax",@progbits

// Motor HTML reutilizavel (e-mail e futuro navegador).
.include "html.S"
