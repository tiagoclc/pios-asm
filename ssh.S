.section .text,"ax",@progbits
// ============================================================
// ssh.S - Configuracao do futuro servidor SSH (SEM servidor
// ainda). Decisao do utilizador: o servidor SSH entra DEPOIS
// da fase TLS. Nesta fase existe so:
//   - a seccao SSH nas Configuracoes (settings.S): ativar/
//     desativar (toggle em pilula), porta validada, tudo
//     guardado nas preferencias e DESLIGADO por padrao;
//   - este modulo: variaveis de configuracao, validacao da
//     porta e a politica de autenticacao ja pronta a ligar.
// Nao afirmar servidor a funcionar: nada escuta em porta
// nenhuma, mesmo com o toggle ligado - a interface diz isso
// («O servidor entra apos a fase TLS»).
//
// Autenticacao decidida: usuario e senha, so guard (papel 2)
// e administradores (papel 1). Usuario comum (papel 0) nao
// entra, mesmo com a senha certa. Nao ha autenticacao por
// chave do cliente (nada de chave RSA do cliente). A chave
// de anfitriao (identidade do servidor, ex. Ed25519) e outra
// coisa: gera-se e guarda-se no servidor na fase do servidor.
//
// API:
//   cfg_ssh_on    word, 0 por padrao (desligado)
//   cfg_ssh_port  word, 22 por padrao
//   ssh_port_valid  w0=porta -> w0=1 se 1..65535
//   ssh_port_parse  x0=texto -> w0=porta ou -1 (so digitos,
//                   1..5, sem sinal/espacos; valor validado)
//   ssh_set_port    w0=porta -> w0=0 ok / -1 invalida (nao
//                   muda nada se invalida)
//   ssh_set_enabled w0=0/!=0 -> guarda 0/1 em cfg_ssh_on
//   ssh_role_allowed w0=papel -> w0=1 se guard/admin
//   ssh_auth_check  x0=nome x1=senha w2=len -> w0=0 aceita,
//                   1 recusa (sem utilizador, comum, senha
//                   errada ou conta por definir senha - sem
//                   distinguir, para nao enumerar contas).
//                   Verifica contra hash+sal existentes
//                   (users.S/fs4.S) e NAO mexe na sessao da
//                   interface (session_uid fica intacto).
//
// Persistencia (settings.S): chaves "ssh=" e "ssh_porta=" no
// settings.cfg (set_save_new_prefs/set_load_new_prefs, com
// intervalos 0..1 e 1..65535). Acoes da seccao: 490 toggle,
// 491 campo da porta (foco/teclado), 492 Aplicar.
//
// GANCHOS para a fase do servidor (depois do TLS), por ordem:
//   1. Entropia real primeiro: RNG do BCM2837 (+ temporizador)
//      a alimentar chaves efemeras e a chave de anfitriao.
//      Sem isso nao gerar chaves. (users.S ja espera o mesmo
//      gancho para o sal das senhas.)
//   2. Chave de anfitriao Ed25519: gerar uma vez, guardar a
//      semente em /Sistema/SSH/ssh_host_ed25519_key com modo
//      600 e flag de sistema (fs4_perm_check), dono guard.
//      Precisa de Ed25519 (assinatura) sobre o campo 25519
//      de crypto.S + crypto_sha512 - ainda nao escrito.
//   3. Transporte SSH-2 sobre tcp_listen(cfg_ssh_port)/
//      tcp_accept/tcp_conn_* (net.S, multi-ligacao ja provado
//      em Unicorn), so se cfg_ssh_on=1; desligar o toggle ou
//      mudar a porta fecha/reabre o listen. Uma sessao de
//      cada vez no inicio; limite de tentativas de senha.
//   4. Troca de chaves curve25519-sha256 (crypto_x25519 +
//      fs4_sha256) e cifra chacha20-poly1305@openssh.com
//      (crypto_chacha20_xor + Poly1305 de crypto.S; variante
//      OpenSSH difere do AEAD RFC 8439 no enquadramento).
//      HMAC/HKDF-SHA256 de crypto.S servem a fase TLS.
//   5. Autenticacao "password" via ssh_auth_check; canal de
//      sessao com terminal/comandos; SFTP/SCP so se couber.
//   6. Prova obrigatoria antes de anunciar: cliente OpenSSH
//      real contra o servidor (harness TCP/Unicorn ou QEMU):
//      guard/admin entram, comum e recusado, comando executa
//      e a saida confere. Sem isso, nao esta provado.
// Creditos do sistema: Desenvolvido por tiagoclc
// ============================================================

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
    mov     w1, #0                  // valor
    mov     w2, #0                  // digitos
1:  ldrb    w3, [x0, x2]
    cbz     w3, 2f
    cmp     w3, #'0'
    b.lt    9f
    cmp     w3, #'9'
    b.gt    9f
    cmp     w2, #5
    b.ge    9f                      // mais de 5 digitos
    sub     w3, w3, #'0'
    mov     w4, #10
    mul     w1, w1, w4
    add     w1, w1, w3
    add     w2, w2, #1
    b       1b
2:  cbz     w2, 9f                  // vazio
    mov     w0, w1
    stp     x19, x30, [sp, #-16]!
    mov     w19, w1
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
    ldr     x0, =cfg_ssh_port
    str     w19, [x0]
    mov     w0, #0
    b       8f
9:  mov     w0, #-1
8:  ldp     x19, x30, [sp], #16
    ret

ssh_set_enabled:
    cmp     w0, #0
    cset    w0, ne
    ldr     x1, =cfg_ssh_on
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

// ssh_auth_check: ver cabecalho. Para conta inexistente ou
// comum faz na mesma um hash (sal fixo) para nao encurtar
// visivelmente a resposta; nao e tempo constante perfeito.
ssh_auth_check:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x1                 // senha
    mov     w20, w2                 // len
    cmp     w20, #128
    b.hi    auth_recusa             // fs4_pass_hash: len<=128
    bl      users_find              // x0=nome -> indice/-1
    cmp     w0, #0
    b.lt    auth_dummy
    bl      us_rec
    mov     x21, x0                 // registo
    ldrb    w0, [x21, #2]           // papel
    bl      ssh_role_allowed
    cbz     w0, auth_dummy          // comum nao entra
    ldrb    w0, [x21, #3]           // flags: definir senha?
    tbz     w0, #0, 1f
    b       auth_dummy
1:  mov     x0, x19
    mov     w1, w20
    add     x2, x21, #76            // sal
    ldr     w3, [x21, #124]         // iteracoes
    add     x4, sp, #48             // hash calculado
    bl      fs4_pass_hash
    add     x0, sp, #48
    add     x1, x21, #92             // hash guardado
    mov     w2, #32
    bl      fs4_ct_equal
    cbz     w0, auth_recusa
    mov     w0, #0
    b       auth_ret
auth_dummy:
    mov     x0, x19
    mov     w1, w20
    ldr     x2, =ssh_dummy_salt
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

.section .rodata,"a",@progbits
ssh_dummy_salt: .ascii "PiOS-SSH-dummy!!"   // 16 B, so p/ tempo
.section .data,"aw",@progbits
.align 2
cfg_ssh_on:     .word 0             // desligado por padrao
cfg_ssh_port:   .word 22
