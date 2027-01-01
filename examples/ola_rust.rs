//! ola_rust.rs - exemplo .pia em Rust no_std (sdk/pios.rs).
//! Janela e widgets do sistema; zero codigo de janela.
//! Receita de compilacao em sdk/COMPILAR.md (seccao Rust);
//! compilado, empacotado e aberto na prova
//! tools/test_sdk.py (v0.8).
//! Desenvolvido por tiagoclc
#![no_std]
#![no_main]

#[path = "../sdk/pios.rs"]
mod pios;
use pios::*;

static mut LIGADO: bool = true;
static mut VOLUME: i32 = 80;
static mut CLIQUES: i32 = 0;

extern "C" fn desenhar(api: &Api, _largura: i32, _altura: i32) -> i32 {
    let (ligado, volume) = unsafe { (LIGADO, VOLUME) };
    api.limpar(COR_PAPEL);
    api.texto(24, 20, b"Ol\xe1, PiOS! (Rust)\0", COR_TINTA, TEXTO_TITULO);
    api.texto(24, 54, b"Janela e widgets do sistema.\0", COR_SUAVE, TEXTO_CORPO);
    api.widget_painel(24, 84, 472, 120);
    api.widget_botao(44, 104, 180, 40, b"Tocar som\0", BOTAO_DESTAQUE);
    api.widget_alternador(44, 160, ligado);
    api.texto(108, 166, b"Som ligado\0", COR_TINTA, TEXTO_CORPO);
    api.widget_deslizante(44, 224, 300, volume);
    api.texto(24, 344, b"Tecla q sai.\0", COR_SUAVE, TEXTO_PEQUENO);
    1
}

fn dentro(x: i32, y: i32, rx: i32, ry: i32, rw: i32, rh: i32) -> bool {
    x >= rx && x < rx + rw && y >= ry && y < ry + rh
}

extern "C" fn clique(api: &Api, x: i32, y: i32, botao: i32, pressionado: i32) -> i32 {
    if botao != 0 || pressionado == 0 {
        return 0;
    }
    unsafe {
        if dentro(x, y, 44, 104, 180, 40) {
            CLIQUES += 1;
            if LIGADO {
                api.som_tom(880, 150);
            }
            return 1;
        }
        if dentro(x, y, 44, 160, 52, 30) {
            LIGADO = !LIGADO;
            return 1;
        }
        if dentro(x, y, 44, 224, 300, 30) {
            VOLUME = ((x - 44) * 100 / 300).min(100);
            api.som_volume_definir(VOLUME);
            return 1;
        }
    }
    0
}

extern "C" fn tecla(api: &Api, t: i32) -> i32 {
    if t == b'q' as i32 || t == TECLA_ESC {
        api.sair(0);
    }
    0
}

extern "C" fn fechar(api: &Api) -> i32 {
    api.som_parar();
    1
}

#[no_mangle]
pub extern "C" fn pia_entrada(
    _api: &Api,
    _base: *mut u8,
    _tamanho_codigo: u32,
    desc: &mut Desc,
) -> i32 {
    desc.largura_inicial = 520;
    desc.altura_inicial = 380;
    desc.largura_minima = 420;
    desc.altura_minima = 320;
    desc.desenhar = Some(desenhar);
    desc.clique = Some(clique);
    desc.tecla = Some(tecla);
    desc.fechar = Some(fechar);
    0
}

#[panic_handler]
fn panic(_info: &core::panic::PanicInfo) -> ! {
    loop {}
}
