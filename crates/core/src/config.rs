use crate::{i18n::t, tr};
use std::path::PathBuf;

use serde::{Deserialize, Serialize};

#[derive(Deserialize, Serialize)]
pub struct Config {
    /// Client ID do app que o próprio usuário cria no dashboard do Spotify (BYO, doc 02).
    pub client_id: String,
}

pub fn config_dir() -> PathBuf {
    dirs::config_dir().unwrap_or_else(std::env::temp_dir).join("cyder")
}

pub fn cache_dir() -> PathBuf {
    dirs::cache_dir().unwrap_or_else(std::env::temp_dir).join("cyder")
}

/// Registro desta execução; o da anterior fica em `cyder.old.log`.
pub fn log_path() -> PathBuf {
    cache_dir().join("cyder.log")
}

pub fn config_path() -> PathBuf {
    config_dir().join("config.json")
}

/// Id do Cyder no Spotify Connect, o mesmo a cada abertura. O librespot sorteia um novo por sessão, e aí o "Cyder"
/// da execução anterior ainda aparecia como ativo e tocando: o app novo o seguia como outro aparelho.
pub fn device_id(fresh: impl FnOnce() -> String) -> String {
    let path = config_dir().join("device-id");
    match std::fs::read_to_string(&path) {
        Ok(id) if !id.trim().is_empty() => id.trim().to_string(),
        _ => {
            let id = fresh();
            if let Err(e) = std::fs::create_dir_all(config_dir()).and_then(|_| std::fs::write(&path, &id)) {
                log::warn!("device-id: {e}");
            }
            id
        }
    }
}

/// Playlists fixadas no topo da sidebar. Ficam na pasta de configuração, não no cache: são escolha do usuário.
fn load_list(file: &str) -> Vec<String> {
    std::fs::read_to_string(config_dir().join(file)).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
}

fn save_list(file: &str, list: &[String]) {
    let text = serde_json::to_string_pretty(list).unwrap_or_default();
    if let Err(e) = std::fs::create_dir_all(config_dir()).and_then(|_| std::fs::write(config_dir().join(file), text)) {
        log::warn!("{file}: {e}");
    }
}

pub fn pins() -> Vec<String> {
    load_list("pins.json")
}

pub fn save_pins(pins: &[String]) {
    save_list("pins.json", pins);
}

/// Faixas ocultas num álbum ou playlist ("contexto|faixa"): pulam quando tocam ali. Só neste computador.
pub fn hidden() -> Vec<String> {
    load_list("hidden.json")
}

pub fn save_hidden(list: &[String]) {
    save_list("hidden.json", list);
}

/// Ordem da lista da sidebar arrastada à mão (URIs). Só neste computador: a Web API não reordena a biblioteca.
pub fn library_order() -> Vec<String> {
    load_list("library-order.json")
}

pub fn save_library_order(order: &[String]) {
    save_list("library-order.json", order);
}

/// Onde a janela estava: posição e tamanho em pixels lógicos (de quando não está maximizada) e se estava maximizada.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct WindowPlace {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
    pub maximized: bool,
}

pub fn window_place() -> Option<WindowPlace> {
    std::fs::read_to_string(config_dir().join("window.json")).ok().and_then(|t| serde_json::from_str(&t).ok())
}

pub fn save_window_place(p: &WindowPlace) {
    let text = serde_json::to_string_pretty(p).unwrap_or_default();
    if let Err(e) = std::fs::create_dir_all(config_dir()).and_then(|_| std::fs::write(config_dir().join("window.json"), text)) {
        log::warn!("window.json: {e}");
    }
}

/// Últimas buscas, a mais recente primeiro.
pub fn recent_searches() -> Vec<String> {
    load_list("recent-searches.json")
}

pub fn save_recent_searches(list: &[String]) {
    save_list("recent-searches.json", list);
}

/// Qualidade do streaming: 96, 160 e 320 kbps, e sem perdas (FLAC, nas contas que têm).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum Quality {
    Normal,
    High,
    VeryHigh,
    Lossless,
}

/// Tema das cores: escuro, claro ou o do sistema.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum Theme {
    #[default]
    Dark,
    Light,
    System,
}

/// Idioma dos textos do app.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum Language {
    #[default]
    Portuguese,
    English,
}

impl Language {
    /// O da primeira abertura: português num Windows em português, inglês nos outros.
    pub fn system() -> Language {
        #[cfg(windows)]
        {
            // SAFETY: só lê o idioma da interface do Windows.
            let id = unsafe { windows_sys::Win32::Globalization::GetUserDefaultUILanguage() };
            if id & 0x3ff != 0x16 {
                return Language::English;
            }
        }
        Language::Portuguese
    }
}

/// Cor de destaque: o verde do Spotify ou a do Windows (ajustada para o contraste).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum Accent {
    #[default]
    Green,
    System,
}

/// Configurações da tela de configurações. Campos que faltam no arquivo ficam no padrão.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    /// Nome do Cyder no Spotify Connect.
    pub device_name: String,
    pub quality: Quality,
    pub normalize: bool,
    pub autoplay: bool,
    pub gapless: bool,
    /// Fechar a janela só minimiza: a música continua.
    pub keep_playing_on_close: bool,
    /// Abrir com o Windows (escondido na bandeja). O app grava no registro do Windows quando muda.
    pub open_at_login: bool,
    /// Links `spotify:` abrem no Cyder mesmo com o app oficial do Spotify instalado (sem ele, abrem de qualquer jeito).
    pub spotify_links: bool,
    pub audio_cache: bool,
    pub audio_cache_mb: u32,
    /// Cores da capa nas páginas e no destaque.
    pub cover_colors: bool,
    pub theme: Theme,
    pub accent: Accent,
    pub language: Language,
    /// A capa da música tocando, borrada, na moldura em volta do painel (barra lateral e botões da janela).
    pub cover_frame: bool,
    /// Canvas (o vídeo curto de algumas músicas) no fundo do modo imersivo.
    pub canvas: bool,
    /// Equalizador: ligado e o ganho de cada faixa em dB (`fx::BANDS`).
    pub eq_on: bool,
    pub eq: [f32; 6],
    /// Transição suave entre músicas, em segundos; 0 desliga.
    pub fade_secs: u32,
    /// Mostra no Discord o que está tocando, pelo app que o usuário criou no Discord.
    pub discord: bool,
    pub discord_app_id: String,
    /// Notificação do Windows ao trocar de faixa, com a janela fora de foco.
    pub toasts: bool,
    /// Aleatório lembrado por tipo de lista, como no Spotify: ligar numa playlist (ou nas curtidas) liga para
    /// as próximas playlists; álbuns têm o deles.
    pub shuffle_playlists: bool,
    pub shuffle_albums: bool,
    /// Relatórios de erro ao desenvolvedor: None enquanto a pessoa não respondeu.
    pub send_errors: Option<bool>,
    /// Atalhos globais (Windows), que valem com o Cyder escondido: tocar/pausar, próxima, anterior, volume +/− e curtir.
    /// Cada um no formato do GPUI ("ctrl-alt-space").
    pub global_hotkeys: bool,
    pub hotkeys: [String; 6],
    /// Tocar a fila pelo Apple Music em vez do librespot (doc 13).
    pub apple_music: bool,
    /// Com o Apple Music ligado: biblioteca, tela inicial e busca do Apple Music em vez das do Spotify.
    pub apple_catalog: bool,
    /// Last.fm só com a saída Apple Music: o que toca pelo Spotify já vai ao Last.fm pela ligação do próprio Spotify.
    pub lastfm_apple_only: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            device_name: "Cyder".into(),
            quality: Quality::VeryHigh,
            normalize: false,
            autoplay: true,
            gapless: true,
            keep_playing_on_close: false,
            open_at_login: false,
            spotify_links: false,
            audio_cache: true,
            audio_cache_mb: 1024,
            cover_colors: true,
            theme: Theme::Dark,
            accent: Accent::Green,
            language: Language::system(),
            cover_frame: false,
            canvas: true,
            eq_on: false,
            eq: [0.; 6],
            fade_secs: 0,
            discord: false,
            discord_app_id: String::new(),
            toasts: false,
            shuffle_playlists: false,
            shuffle_albums: false,
            send_errors: None,
            global_hotkeys: false,
            hotkeys: ["ctrl-alt-space", "ctrl-alt-right", "ctrl-alt-left", "ctrl-alt-up", "ctrl-alt-down", "ctrl-alt-l"].map(String::from),
            apple_music: false,
            apple_catalog: false,
            lastfm_apple_only: false,
        }
    }
}

impl Settings {
    /// Nome no Connect; vazio vira "Cyder".
    pub fn device_name(&self) -> String {
        let name = self.device_name.trim();
        if name.is_empty() { "Cyder".into() } else { name.chars().take(40).collect() }
    }
}

fn settings_path() -> PathBuf {
    config_dir().join("settings.json")
}

pub fn settings() -> Settings {
    std::fs::read_to_string(settings_path()).ok().and_then(|t| serde_json::from_str(t.trim_start_matches('\u{feff}')).ok()).unwrap_or_default()
}

/// Biblioteca, tela inicial e busca vêm do Apple Music (ligado e escolhido nas configurações).
pub fn apple_catalog() -> bool {
    let s = settings();
    s.apple_music && s.apple_catalog
}

pub fn save_settings(s: &Settings) {
    let text = serde_json::to_string_pretty(s).unwrap_or_default();
    if let Err(e) = std::fs::create_dir_all(config_dir()).and_then(|_| std::fs::write(settings_path(), text)) {
        log::warn!("configurações: {e}");
    }
}

pub fn credentials_dir() -> PathBuf {
    cache_dir().join("credentials")
}

pub enum ConfigError {
    /// Arquivo ausente ou campo vazio: primeira execução.
    Missing,
    /// Preenchido, mas errado; a mensagem diz o que corrigir.
    Invalid(String),
}

/// O Client ID do Spotify tem 32 caracteres hexadecimais.
pub fn check_client_id(id: &str) -> Result<(), String> {
    match id.len() {
        0 => Err(t("Cole o Client ID do seu app.").into()),
        32 if id.chars().all(|c| c.is_ascii_hexdigit()) => Ok(()),
        32 => Err(t("O Client ID só tem letras de a a f e números. Confira se copiou o campo certo.").into()),
        n => Err(tr!("Esse texto tem {n} caracteres; o Client ID tem 32.", "That text has {n} characters; the Client ID has 32.")),
    }
}

/// Grava o Client ID digitado na tela de configuração.
pub fn save(client_id: &str) -> Result<(), String> {
    let id = client_id.trim();
    check_client_id(id)?;
    let text = serde_json::to_string_pretty(&Config { client_id: id.to_string() }).map_err(|e| e.to_string())?;
    std::fs::create_dir_all(config_dir())
        .and_then(|_| std::fs::write(config_path(), text))
        .map_err(|e| tr!("Não deu para salvar a configuração: {e}", "Couldn't save the settings: {e}"))
}

pub fn load() -> Result<Config, ConfigError> {
    let path = config_path();
    let Ok(text) = std::fs::read_to_string(&path) else {
        let _ = std::fs::create_dir_all(config_dir());
        let template = serde_json::to_string_pretty(&Config { client_id: String::new() }).unwrap_or_default();
        let _ = std::fs::write(&path, template);
        return Err(ConfigError::Missing);
    };
    // Editores no Windows (Bloco de Notas, PowerShell) costumam salvar com BOM, que o serde_json recusa.
    let cfg: Config = serde_json::from_str(text.trim_start_matches('\u{feff}')).map_err(|_| {
        ConfigError::Invalid(t("A configuração salva está corrompida. Cole o Client ID de novo.").into())
    })?;
    if cfg.client_id.trim().is_empty() {
        return Err(ConfigError::Missing);
    }
    check_client_id(cfg.client_id.trim()).map_err(ConfigError::Invalid)?;
    Ok(cfg)
}

#[cfg(test)]
mod tests {
    #[test]
    fn accepts_bom() {
        let text = "\u{feff}{ \"client_id\": \"x\" }";
        let cfg: super::Config = serde_json::from_str(text.trim_start_matches('\u{feff}')).unwrap();
        assert_eq!(cfg.client_id, "x");
    }

    #[test]
    fn settings_fill_missing_fields() {
        let s: super::Settings = serde_json::from_str("{ \"normalize\": true }").unwrap();
        assert!(s.normalize && s.autoplay && s.audio_cache_mb == 1024);
        assert_eq!(super::Settings { device_name: "  ".into(), ..Default::default() }.device_name(), "Cyder");
    }

    #[test]
    fn checks_client_id() {
        assert!(super::check_client_id("2c38327a19a54c4f88c2b89af901246d").is_ok());
        assert!(super::check_client_id("2c38327a19a54c4f88c2b89af901246").is_err());
        assert!(super::check_client_id("zc38327a19a54c4f88c2b89af901246d").is_err());
        assert!(super::check_client_id("").is_err());
    }
}
