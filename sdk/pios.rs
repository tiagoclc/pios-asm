//! pios.rs - SDK Rust (no_std) para aplicativos .pia do
//! PiOS-ASM (v0.7). Mesmas chamadas de sdk/pios.h; o
//! `unsafe` fica encapsulado atras de `Api`.
//!
//! Um app .pia nao cria janela: o sistema da a janela e
//! chama os callbacks registados na entrada. O app so
//! desenha na area de conteudo (coordenadas relativas).
//!
//! Uso:
//! ```ignore
//! #![no_std]
//! #![no_main]
//! #[path = "../sdk/pios.rs"] mod pios;
//! use pios::*;
//! extern "C" fn desenhar(api: &Api, w: i32, h: i32) -> i32 {
//!     api.limpar(COR_PAPEL);
//!     api.texto(24, 24, b"Ola, PiOS!\0", COR_TINTA, TEXTO_TITULO);
//!     1
//! }
//! #[no_mangle]
//! pub extern "C" fn pia_entrada(api: &Api, _base: *mut u8,
//!         _tam: u32, desc: &mut Desc) -> i32 {
//!     desc.largura_inicial = 480;
//!     desc.altura_inicial = 360;
//!     desc.desenhar = Some(desenhar);
//!     0
//! }
//! #[panic_handler] fn panic(_: &core::panic::PanicInfo) -> ! { loop {} }
//! ```
//! Compilar (freestanding; #![no_main] e obrigatorio -
//! sem ele o rustc pede uma funcao main):
//!   rustup target add aarch64-unknown-none
//!   rustc --edition 2021 --target aarch64-unknown-none \
//!     -C panic=abort -C opt-level=2 \
//!     -C link-arg=-T -C link-arg=sdk/pia.ld app.rs -o app.elf
//!   python3 tools/make_pia.py --elf app.elf --nome "Meu App" \
//!     --versao 1.0 --autor "Eu" --saida meu-app.pia
//! Nao precisa de linker do sistema: o rustc liga com o
//! rust-lld que vem com o toolchain. Receita completa e
//! provada (compilar + empacotar + abrir): sdk/COMPILAR.md
//! e tools/test_sdk.py. Textos desenhados: Latin-1 com
//! NUL final (b"...\0").
//! Desenvolvido por tiagoclc

#![allow(dead_code)]

pub const API_VERSAO: u32 = 1;
pub const BASE: u32 = 0x0800_0000;
pub const FECHAR: i32 = 2;
pub const FLAG_TICK: u32 = 1;
pub const TECLA_CIMA: i32 = 256;
pub const TECLA_BAIXO: i32 = 257;
pub const TECLA_ESQUERDA: i32 = 258;
pub const TECLA_DIREITA: i32 = 259;
pub const TECLA_ESC: i32 = 27;
pub const BOTAO_PRIMARIO: i32 = 0;
pub const BOTAO_SECUNDARIO: i32 = 1;
pub const BOTAO_DESTRUTIVO: i32 = 2;
pub const BOTAO_DESTAQUE: i32 = 3;
pub const TEXTO_PEQUENO: i32 = 0;
pub const TEXTO_CORPO: i32 = 1;
pub const TEXTO_TITULO: i32 = 2;
pub const COR_TINTA: u32 = 0x0017_323B;
pub const COR_SUAVE: u32 = 0x005F_747A;
pub const COR_PAPEL: u32 = 0x00F2_EDE3;
pub const COR_BRANCO: u32 = 0x00FF_FFFF;
pub const COR_PETROLEO: u32 = 0x000E_4A5A;
pub const COR_AMBAR: u32 = 0x00E8_8B3A;
pub const COR_VERDE: u32 = 0x001E_7A4F;
pub const COR_CORAL: u32 = 0x00D9_4F3D;
pub const ERRO_NAO_SUPORTADO: i32 = -20;
/// Antigo "HTTPS indisponivel"; ja nao e devolvido (v0.10).
pub const ERRO_TLS_LEGADO: i32 = -21;
pub const ERRO_SEM_REDE: i32 = -22;
pub const ERRO_TEMPO: i32 = -23;
pub const ERRO_PEDIDO: i32 = -24;
pub const ERRO_OCUPADO: i32 = -25;
pub const ERRO_DNS: i32 = -26;
pub const ERRO_LIGACAO: i32 = -27;
pub const ERRO_HTTP: i32 = -28;
/// Certificado expirado ou ainda nao valido.
pub const ERRO_CERT_VALIDADE: i32 = -29;
/// Certificado nao corresponde ao servidor.
pub const ERRO_CERT_NOME: i32 = -30;
/// Cadeia/assinatura nao confiavel.
pub const ERRO_CERT_CONFIANCA: i32 = -31;
/// Falha generica da conexao segura (TLS).
pub const ERRO_CONEXAO_SEGURA: i32 = -32;
/// Data/hora por acertar: sem NTP nao ha verificacao de validade.
pub const ERRO_SEM_DATA: i32 = -33;

pub type Desenhar = extern "C" fn(&Api, i32, i32) -> i32;
pub type Clique = extern "C" fn(&Api, i32, i32, i32, i32) -> i32;
pub type Tecla = extern "C" fn(&Api, i32) -> i32;
pub type Redimensionar = extern "C" fn(&Api, i32, i32) -> i32;
pub type Fechar = extern "C" fn(&Api) -> i32;
pub type Tick = extern "C" fn(&Api, i32) -> i32;
/// Roda do mouse: x/y no conteudo, delta>0 = p/ cima.
/// Sem callback, a roda chega como setas cima/baixo.
pub type Roda = extern "C" fn(&Api, i32, i32, i32) -> i32;

#[repr(C)]
pub struct Desc {
    pub tamanho: u32,
    pub largura_inicial: u32,
    pub altura_inicial: u32,
    pub largura_minima: u32,
    pub altura_minima: u32,
    pub flags: u32,
    pub reservado: u32,
    pub desenhar: Option<Desenhar>,
    pub clique: Option<Clique>,
    pub tecla: Option<Tecla>,
    pub redimensionar: Option<Redimensionar>,
    pub fechar: Option<Fechar>,
    pub tick: Option<Tick>,
    pub roda: Option<Roda>, // @80 (v0.8)
    pub reservado2: [u64; 5],
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Dirent {
    pub nome: [u8; 256],
    pub tamanho: u64,
    pub id: u32,
    pub tipo: u32,
    pub pai: i32,
    pub dono: u16,
    pub modo: u16,
    pub flags: u32,
    pub reservado: u32,
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
pub struct Relogio {
    pub hora: u32,
    pub minuto: u32,
    pub segundo: u32,
    pub tem_data: u32, // sempre 0: sem relogio de data
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
pub struct RedeEstado {
    pub pronto: u32,
    pub ligacao: u32,
    pub velocidade: u32,
    pub dhcp_estado: u32,
    pub ip: [u8; 4],
    pub mascara: [u8; 4],
    pub gateway: [u8; 4],
    pub dns: [u8; 4],
    pub mac: [u8; 6],
    pub reservado: u16,
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
pub struct TcpEstado {
    pub estado: u32,
    pub fim_do_par: u32,
    pub erro: u32,
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
pub struct BluetoothEstado {
    pub presente: u32,
    pub energia: u32,
    pub hci_versao: u32,
    pub hci_rev: u32,
    pub lmp_versao: u32,
    pub fabricante: u32,
    pub endereco: [u8; 6],
    pub reservado: u16,
    pub suporte: u32, // 0 = esqueleto HCI apenas
    pub reservado2: u32,
}

type FnSair = extern "C" fn(i32);
type FnVoid = extern "C" fn();
type FnRetangulo = extern "C" fn(i32, i32, i32, i32, u32);
type FnPixel = extern "C" fn(i32, i32, u32);
type FnTexto = extern "C" fn(i32, i32, *const u8, u32, i32);
type FnLimpar = extern "C" fn(u32);
type FnBotao = extern "C" fn(i32, i32, i32, i32, *const u8, i32);
type FnAlternador = extern "C" fn(i32, i32, i32);
type FnDeslizante = extern "C" fn(i32, i32, i32, i32);
type FnProgresso = extern "C" fn(i32, i32, i32, i32, i32);
type FnPainel = extern "C" fn(i32, i32, i32, i32);
type FnLarguraTexto = extern "C" fn(*const u8, i32) -> i32;
type FnLerTecla = extern "C" fn() -> i32;
type FnLerRato = extern "C" fn(*mut i32);
type FnArquivoLer = extern "C" fn(*const u8, *mut u8, i32) -> i32;
type FnArquivoGravar = extern "C" fn(*const u8, *const u8, i32) -> i32;
type FnCaminho = extern "C" fn(*const u8) -> i32;
type FnListar = extern "C" fn(*const u8, *mut Dirent, i32) -> i32;
type FnInfo = extern "C" fn(*const u8, *mut Dirent) -> i32;
type FnTom = extern "C" fn(i32, i32) -> i32;
type FnVolume = extern "C" fn(i32);
type FnVolumeObter = extern "C" fn() -> i32;
type FnNota = extern "C" fn(i32, i32, i32) -> i32;
type FnNotaOff = extern "C" fn(i32);
type FnAmostras = extern "C" fn(*const u8, i32, i32, i32, i32) -> i32;
type FnTempo = extern "C" fn() -> u64;
type FnDormir = extern "C" fn(i32);
type FnRelogio = extern "C" fn(*mut Relogio);
type FnRedeEstado = extern "C" fn(*mut RedeEstado) -> i32;
type FnResolver = extern "C" fn(*const u8, *mut u8) -> i32;
type FnTcpConectar = extern "C" fn(*const u8, i32) -> i32;
type FnTcpEnviar = extern "C" fn(*const u8, i32) -> i32;
type FnTcpReceber = extern "C" fn(*mut u8, i32) -> i32;
type FnTcpEstado = extern "C" fn(*mut TcpEstado) -> i32;
type FnHttpGet = extern "C" fn(*const u8, *mut u8, i32, i32) -> i32;
type FnBtEstado = extern "C" fn(*mut BluetoothEstado) -> i32;
type FnBtSondar = extern "C" fn() -> i32;
type FnBtProcurar = extern "C" fn(*mut u8, i32) -> i32;
type FnNotificacao = extern "C" fn(*const u8) -> i32;
type FnJanelaOrigem = extern "C" fn(*mut i32);
type FnRelogioAjustar = extern "C" fn(i32);
type FnDataObter = extern "C" fn(*mut i32);
type FnDataBase = extern "C" fn(i32, i32, i32);
type FnMenuContextual = extern "C" fn(*const u8, i32) -> i32;
type FnCopiar = extern "C" fn(*const u8);
type FnColar = extern "C" fn(*mut u8, i32) -> i32;
type FnBarraMenus = extern "C" fn(i32, i32, *const u8, i32);
type FnRetI32 = extern "C" fn() -> i32;

/// Tabela API v1 (448 bytes na v0.8), layout identico a pios.h.
#[repr(C)]
pub struct Api {
    pub api_versao: u32,
    pub tamanho_tabela: u32,
    pub tela_largura: u32,
    pub tela_altura: u32,
    sair_: FnSair,
    pedir_redesenho_: FnVoid,
    retangulo_: FnRetangulo,
    pixel_: FnPixel,
    texto_: FnTexto,
    limpar_: FnLimpar,
    widget_botao_: FnBotao,
    widget_alternador_: FnAlternador,
    widget_deslizante_: FnDeslizante,
    widget_progresso_: FnProgresso,
    widget_painel_: FnPainel,
    largura_texto_: FnLarguraTexto,
    ler_tecla_: FnLerTecla,
    ler_rato_: FnLerRato,
    arquivo_ler_: FnArquivoLer,
    arquivo_gravar_: FnArquivoGravar,
    arquivo_apagar_: FnCaminho,
    pasta_criar_: FnCaminho,
    listar_pasta_: FnListar,
    arquivo_info_: FnInfo,
    som_tom_: FnTom,
    som_clique_: FnVoid,
    som_volume_definir_: FnVolume,
    som_volume_obter_: FnVolumeObter,
    som_nota_ligar_: FnNota,
    som_nota_desligar_: FnNotaOff,
    som_amostras_: FnAmostras,
    som_parar_: FnVoid,
    tempo_ms_: FnTempo,
    dormir_ms_: FnDormir,
    relogio_: FnRelogio,
    rede_estado_: FnRedeEstado,
    rede_resolver_: FnResolver,
    rede_tcp_conectar_: FnTcpConectar,
    rede_tcp_enviar_: FnTcpEnviar,
    rede_tcp_receber_: FnTcpReceber,
    rede_tcp_estado_: FnTcpEstado,
    rede_tcp_fechar_: FnVoid,
    rede_http_get_: FnHttpGet,
    bluetooth_estado_: FnBtEstado,
    bluetooth_sondar_: FnBtSondar,
    bluetooth_procurar_: FnBtProcurar,
    notificacao_: FnNotificacao,
    janela_origem_: FnJanelaOrigem,   // @360
    relogio_ajustar_: FnRelogioAjustar, // @368
    data_obter_: FnDataObter,         // @376
    data_definir_base_: FnDataBase,   // @384
    menu_contextual_: FnMenuContextual, // @392
    copiar_texto_: FnCopiar,          // @400
    colar_texto_: FnColar,            // @408
    barra_menus_: FnBarraMenus,       // @416
    idioma_: FnRetI32,                // @424
    hora12_: FnRetI32,                // @432
    ler_roda_: FnRetI32,              // @440
}

impl Api {
    pub fn sair(&self, codigo: i32) { (self.sair_)(codigo) }
    pub fn pedir_redesenho(&self) { (self.pedir_redesenho_)() }
    pub fn retangulo(&self, x: i32, y: i32, w: i32, h: i32, cor: u32) {
        (self.retangulo_)(x, y, w, h, cor)
    }
    pub fn pixel(&self, x: i32, y: i32, cor: u32) { (self.pixel_)(x, y, cor) }
    /// str: Latin-1 com NUL final, ex. b"Ola\0".
    pub fn texto(&self, x: i32, y: i32, s: &[u8], cor: u32, tamanho: i32) {
        (self.texto_)(x, y, s.as_ptr(), cor, tamanho)
    }
    pub fn limpar(&self, cor: u32) { (self.limpar_)(cor) }
    pub fn widget_botao(&self, x: i32, y: i32, w: i32, h: i32,
                        rotulo: &[u8], estilo: i32) {
        (self.widget_botao_)(x, y, w, h, rotulo.as_ptr(), estilo)
    }
    pub fn widget_alternador(&self, x: i32, y: i32, ligado: bool) {
        (self.widget_alternador_)(x, y, ligado as i32)
    }
    pub fn widget_deslizante(&self, x: i32, y: i32, largura: i32, valor: i32) {
        (self.widget_deslizante_)(x, y, largura, valor)
    }
    pub fn widget_progresso(&self, x: i32, y: i32, w: i32, h: i32, pct: i32) {
        (self.widget_progresso_)(x, y, w, h, pct)
    }
    pub fn widget_painel(&self, x: i32, y: i32, w: i32, h: i32) {
        (self.widget_painel_)(x, y, w, h)
    }
    pub fn largura_texto(&self, s: &[u8], tamanho: i32) -> i32 {
        (self.largura_texto_)(s.as_ptr(), tamanho)
    }
    pub fn ler_tecla(&self) -> i32 { (self.ler_tecla_)() }
    pub fn ler_rato(&self) -> (i32, i32, i32) {
        let mut out = [0i32; 3];
        (self.ler_rato_)(out.as_mut_ptr());
        (out[0], out[1], out[2])
    }
    pub fn arquivo_ler(&self, caminho: &[u8], buf: &mut [u8]) -> i32 {
        (self.arquivo_ler_)(caminho.as_ptr(), buf.as_mut_ptr(), buf.len() as i32)
    }
    pub fn arquivo_gravar(&self, caminho: &[u8], dados: &[u8]) -> i32 {
        (self.arquivo_gravar_)(caminho.as_ptr(), dados.as_ptr(), dados.len() as i32)
    }
    pub fn arquivo_apagar(&self, caminho: &[u8]) -> i32 {
        (self.arquivo_apagar_)(caminho.as_ptr())
    }
    pub fn pasta_criar(&self, caminho: &[u8]) -> i32 {
        (self.pasta_criar_)(caminho.as_ptr())
    }
    pub fn listar_pasta(&self, caminho: &[u8], out: &mut [Dirent]) -> i32 {
        (self.listar_pasta_)(caminho.as_ptr(), out.as_mut_ptr(), out.len() as i32)
    }
    pub fn arquivo_info(&self, caminho: &[u8]) -> Option<Dirent> {
        let mut d = Dirent { nome: [0; 256], tamanho: 0, id: 0, tipo: 0, pai: 0, dono: 0, modo: 0, flags: 0, reservado: 0 };
        if (self.arquivo_info_)(caminho.as_ptr(), &mut d) == 0 { Some(d) } else { None }
    }
    pub fn som_tom(&self, freq_hz: i32, duracao_ms: i32) -> i32 {
        (self.som_tom_)(freq_hz, duracao_ms)
    }
    pub fn som_clique(&self) { (self.som_clique_)() }
    pub fn som_volume_definir(&self, volume: i32) { (self.som_volume_definir_)(volume) }
    pub fn som_volume_obter(&self) -> i32 { (self.som_volume_obter_)() }
    pub fn som_nota_ligar(&self, nota: i32, velocidade: i32, onda: i32) -> i32 {
        (self.som_nota_ligar_)(nota, velocidade, onda)
    }
    pub fn som_nota_desligar(&self, nota: i32) { (self.som_nota_desligar_)(nota) }
    pub fn som_amostras(&self, dados: &[u8], frames: i32, taxa: i32,
                        bits: i32, canais: i32) -> i32 {
        (self.som_amostras_)(dados.as_ptr(), frames, taxa, bits, canais)
    }
    pub fn som_parar(&self) { (self.som_parar_)() }
    pub fn tempo_ms(&self) -> u64 { (self.tempo_ms_)() }
    pub fn dormir_ms(&self, ms: i32) { (self.dormir_ms_)(ms) }
    pub fn relogio(&self) -> Relogio {
        let mut r = Relogio::default();
        (self.relogio_)(&mut r);
        r
    }
    pub fn rede_estado(&self) -> RedeEstado {
        let mut e = RedeEstado::default();
        (self.rede_estado_)(&mut e);
        e
    }
    pub fn rede_resolver(&self, nome: &[u8]) -> Result<[u8; 4], i32> {
        let mut ip = [0u8; 4];
        let r = (self.rede_resolver_)(nome.as_ptr(), ip.as_mut_ptr());
        if r == 0 { Ok(ip) } else { Err(r) }
    }
    pub fn rede_tcp_conectar(&self, ip: [u8; 4], porta: i32) -> i32 {
        (self.rede_tcp_conectar_)(ip.as_ptr(), porta)
    }
    pub fn rede_tcp_enviar(&self, dados: &[u8]) -> i32 {
        (self.rede_tcp_enviar_)(dados.as_ptr(), dados.len() as i32)
    }
    pub fn rede_tcp_receber(&self, buf: &mut [u8]) -> i32 {
        (self.rede_tcp_receber_)(buf.as_mut_ptr(), buf.len() as i32)
    }
    pub fn rede_tcp_estado(&self) -> TcpEstado {
        let mut e = TcpEstado::default();
        (self.rede_tcp_estado_)(&mut e);
        e
    }
    pub fn rede_tcp_fechar(&self) { (self.rede_tcp_fechar_)() }
    /// Corpo da resposta ou erro negativo. https:// usa
    /// TLS 1.3 com verificacao de certificado; certificado
    /// invalido devolve ERRO_CERT_* (-29/-30/-31), falha TLS
    /// ERRO_CONEXAO_SEGURA (-32) e falta de data ERRO_SEM_DATA
    /// (-33) - nunca cai para http://.
    pub fn rede_http_get(&self, url: &[u8], buf: &mut [u8], timeout_ms: i32) -> i32 {
        (self.rede_http_get_)(url.as_ptr(), buf.as_mut_ptr(),
                              buf.len() as i32, timeout_ms)
    }
    pub fn bluetooth_estado(&self) -> BluetoothEstado {
        let mut e = BluetoothEstado::default();
        (self.bluetooth_estado_)(&mut e);
        e
    }
    pub fn bluetooth_sondar(&self) -> i32 { (self.bluetooth_sondar_)() }
    /// Esqueleto HCI: devolve ERRO_NAO_SUPORTADO.
    pub fn bluetooth_procurar(&self) -> i32 {
        (self.bluetooth_procurar_)(core::ptr::null_mut(), 0)
    }
    pub fn notificacao(&self, texto: &[u8]) -> i32 {
        (self.notificacao_)(texto.as_ptr())
    }
    pub fn janela_origem(&self) -> (i32, i32) {
        let mut out = [0i32; 2];
        (self.janela_origem_)(out.as_mut_ptr());
        (out[0], out[1])
    }
    pub fn relogio_ajustar(&self, segundos: i32) {
        (self.relogio_ajustar_)(segundos)
    }
    /// ano, mes, dia, hora, minuto, segundo (sem RTC: base+NTP).
    pub fn data_obter(&self) -> [i32; 6] {
        let mut out = [0i32; 6];
        (self.data_obter_)(out.as_mut_ptr());
        out
    }
    pub fn data_definir_base(&self, ano: i32, mes: i32, dia: i32) {
        (self.data_definir_base_)(ano, mes, dia)
    }
    /// itens: registos de 16B {rotulo, id, flags}; a escolha
    /// chega ao clique com x=id, y=-2.
    pub fn menu_contextual(&self, itens: *const u8, n: i32) -> i32 {
        (self.menu_contextual_)(itens, n)
    }
    pub fn copiar_texto(&self, s: &[u8]) {
        (self.copiar_texto_)(s.as_ptr())
    }
    pub fn colar_texto(&self, buf: &mut [u8]) -> i32 {
        (self.colar_texto_)(buf.as_mut_ptr(), buf.len() as i32)
    }
    /// menus: registos de 24B {rotulo, itens, n_itens}.
    pub fn barra_menus(&self, x: i32, y: i32, menus: *const u8, n: i32) {
        (self.barra_menus_)(x, y, menus, n)
    }
    /// 0 = pt-BR, 1 = English.
    pub fn idioma(&self) -> i32 { (self.idioma_)() }
    /// 0 = 24h, 1 = 12h.
    pub fn hora12(&self) -> i32 { (self.hora12_)() }
    /// Delta acumulado da roda do mouse desde a ultima leitura.
    pub fn ler_roda(&self) -> i32 { (self.ler_roda_)() }
}
