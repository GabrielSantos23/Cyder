//! Spotify Soloist: o player oficial do Spotify, sem tela, rodando como aparelho Connect neste computador.
//! Serve às contas em que o Spotify recusa a chave de áudio ao librespot (librespot #1649): o Cyder manda o play
//! para ele pela Web API e o segue como segue qualquer outro aparelho.
//! Cada pessoa usa a própria chave (painel do Spotify, com Premium). O executável não pode ser redistribuído:
//! vem sempre do CDN do Spotify, e cada versão vence 90 dias depois de feita.
use crate::{i18n::t, tr};
use std::{path::{Path, PathBuf}, process::Stdio, time::{Duration, Instant}};

use futures_util::{SinkExt, StreamExt};
use tokio::{io::AsyncBufReadExt, process::Command, sync::mpsc::UnboundedSender};
use tokio_tungstenite::tungstenite::Message;

use crate::config;

/// Como ele aparece no Spotify Connect (e como o Cyder o acha na lista de aparelhos).
pub const DEVICE_NAME: &str = "Cyder (Soloist)";
/// Onde cada pessoa gera a própria chave.
pub const KEY_PAGE: &str = "https://developer.spotify.com/dashboard/soloist";
const DOWNLOAD: &str = "https://soloist-builds.spotifycdn.com/soloist_release_windows_x86_64.zip";
const DAY: u64 = 86_400;
/// Cada versão vence 90 dias depois de feita (a data vem do `--version`, não de quando foi baixada).
const LIFETIME: u64 = 90 * DAY;
/// Nos últimos 30 dias, procura versão nova uma vez por dia, com o Soloist tocando.
const UPDATE_FROM: u64 = 60 * DAY;
/// Uma versão nova está em teste até tocar ou ficar aberta este tempo; duas quedas antes disso, volta à anterior.
const TRIAL: Duration = Duration::from_secs(5 * 60);
const TRIAL_CRASHES: u32 = 2;
/// Código de saída de uma versão vencida.
const EXPIRED: i32 = 10;
const CREATE_NO_WINDOW: u32 = 0x0800_0000;

#[derive(Clone, Debug, PartialEq)]
pub enum Status {
    /// Sem chave: o Cyder toca pelo próprio player.
    Off,
    /// Baixando ou abrindo; o texto diz qual.
    Starting(String),
    /// Rodando, esperando ser escolhido uma vez no app do Spotify.
    Pairing,
    Ready,
    Failed(String),
}

/// O que o Soloist conta ao engine pela API local dele (sem a Web API, sem ida e volta pela internet).
pub enum Update {
    Status(Status),
    /// Estado do player, no mesmo formato da Web API: o engine trata como trata o de qualquer aparelho.
    State(crate::api::PlayerState),
    /// As próximas da fila, na ordem real. Só as primeiras vêm com nome; as outras só com a URI (Track None).
    Queue(Vec<(String, Option<crate::Track>)>),
}

fn dir() -> PathBuf {
    config::cache_dir().join("soloist")
}

fn exe() -> PathBuf {
    dir().join("soloist.exe")
}

fn key_path() -> PathBuf {
    config::config_dir().join("soloist-key")
}

pub fn key() -> Option<String> {
    std::fs::read_to_string(key_path()).ok().map(|k| k.trim().to_string()).filter(|k| !k.is_empty())
}

/// Grava a chave (só neste computador, na pasta de configuração) ou a apaga com None.
pub fn save_key(key: Option<&str>) -> Result<(), String> {
    match key {
        Some(k) => std::fs::create_dir_all(config::config_dir()).and_then(|_| std::fs::write(key_path(), k.trim())).map_err(|e| e.to_string()),
        None => match std::fs::remove_file(key_path()) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e.to_string()),
            _ => Ok(()),
        },
    }
}

/// O formato da chave não é documentado; só pega cópia com espaço ou quebra de linha no meio.
pub fn check_key(key: &str) -> Result<(), String> {
    let key = key.trim();
    if key.is_empty() {
        Err(t("Cole a chave do Soloist.").into())
    } else if key.chars().any(char::is_whitespace) {
        Err(t("A chave não tem espaços. Confira se copiou só ela.").into())
    } else {
        Ok(())
    }
}

/// O Soloist aberto; soltar fecha ele.
pub struct Running(tokio::task::JoinHandle<()>);

impl Drop for Running {
    fn drop(&mut self) {
        self.0.abort();
    }
}

/// Abre o Soloist com esta chave e o mantém aberto (baixando a versão nova quando precisa) até soltar o `Running`.
pub fn start(http: reqwest::Client, key: String, tx: UnboundedSender<Update>) -> Running {
    Running(tokio::spawn(run(http, key, tx)))
}

async fn run(http: reqwest::Client, key: String, tx: UnboundedSender<Update>) {
    if !cfg!(windows) {
        let _ = tx.send(Update::Status(Status::Failed(t("Por enquanto o Cyder só usa o Soloist no Windows.").into())));
        return;
    }
    // Procura a versão nova em segundo plano, sem parar a música; fecha junto com esta tarefa.
    let _updater = Abort(tokio::spawn(updater(http.clone())));
    loop {
        if install_staged() {
            log::info!("soloist: versão nova instalada (em teste)");
        }
        let mut fresh = false;
        let built = match exe().exists() {
            true => built(&exe()).await,
            false => None,
        };
        if built.is_none_or(|b| now_secs() >= b + LIFETIME) {
            let _ = tx.send(Update::Status(Status::Starting(t("Baixando o Soloist do Spotify…").into())));
            if let Err(e) = fetch(&http, &exe()).await {
                log::error!("soloist: download: {e}");
                let _ = tx.send(Update::Status(Status::Failed(tr!("Não deu para baixar o Soloist: {e}", "Couldn't download Soloist: {e}"))));
                tokio::time::sleep(Duration::from_secs(60)).await;
                continue;
            }
            fresh = true;
        }
        let _ = tx.send(Update::Status(Status::Starting(t("Abrindo o Soloist…").into())));
        write_prefs(&dir().join("data"));
        PLAYED.store(false, Relaxed);
        let started = Instant::now();
        let result = session(&key, &tx).await;
        // Tocou ou ficou aberta um tempo: a versão funciona neste computador.
        let proven = PLAYED.load(Relaxed) || started.elapsed() >= TRIAL;
        if proven {
            let _ = std::fs::remove_file(trial_path());
        }
        let wait = match result {
            Ok(Exit::Update) => continue,
            Ok(Exit::Code(EXPIRED)) if !fresh => {
                // Versão vencida: a próxima volta baixa a atual.
                log::info!("soloist: versão vencida; baixando a nova");
                let _ = std::fs::remove_file(exe());
                continue;
            }
            Ok(Exit::Code(EXPIRED)) => {
                let _ = std::fs::remove_file(exe());
                let _ = tx.send(Update::Status(Status::Failed(t("A versão do Soloist no site do Spotify está vencida. O Cyder tenta de novo em uma hora.").into())));
                3600
            }
            Ok(Exit::Code(code)) => {
                log::error!("soloist: fechou com código {code}");
                if !proven && code != 0 {
                    crashed_on_trial(built).await;
                }
                let _ = tx.send(Update::Status(Status::Failed(tr!("O Soloist fechou (código {code}). Confira a chave; o Cyder tenta de novo em instantes.", "Soloist closed (code {code}). Check the key; Cyder tries again in a moment."))));
                15
            }
            Err(e) => {
                log::error!("soloist: {e}");
                if !proven {
                    crashed_on_trial(built).await;
                }
                let _ = tx.send(Update::Status(Status::Failed(tr!("O Soloist não abriu: {e}", "Soloist didn't open: {e}"))));
                15
            }
        };
        tokio::time::sleep(Duration::from_secs(wait)).await;
    }
}

/// Tarefa que é abortada quando o dono a solta.
struct Abort(tokio::task::JoinHandle<()>);

impl Drop for Abort {
    fn drop(&mut self) {
        self.0.abort();
    }
}

/// Como o Soloist fechou: com um código, ou porque o Cyder o fechou para trocar pela versão nova.
enum Exit {
    Code(i32),
    Update,
}

/// A versão nova baixada, esperando o Soloist ficar parado para entrar.
fn next_exe() -> PathBuf {
    dir().join("soloist-next.exe")
}

/// A versão de antes da atual, para voltar se a nova cair.
fn prev_exe() -> PathBuf {
    dir().join("soloist-prev.exe")
}

/// Existe com a versão em teste: quantas vezes ela caiu antes de provar que funciona.
fn trial_path() -> PathBuf {
    dir().join("trial")
}

/// Data da versão que caiu em teste: o Cyder não a usa de novo.
fn bad_path() -> PathBuf {
    dir().join("bad-build")
}

fn now_secs() -> u64 {
    now_ms() / 1000
}

/// Há uma versão nova baixada esperando (o Soloist sai quando ficar parado).
static STAGED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
/// O Soloist chegou a tocar nesta abertura.
static PLAYED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// Põe a versão baixada no lugar da atual, guardando a atual como anterior. Só com o Soloist fechado.
fn install_staged() -> bool {
    let next = next_exe();
    if !next.exists() {
        return false;
    }
    STAGED.store(false, Relaxed);
    if exe().exists() {
        let _ = std::fs::remove_file(prev_exe());
        if let Err(e) = std::fs::rename(exe(), prev_exe()) {
            log::warn!("soloist: guardar a versão anterior: {e}");
            return false;
        }
    }
    if let Err(e) = std::fs::rename(&next, exe()) {
        log::warn!("soloist: instalar a versão nova: {e}");
        let _ = std::fs::rename(prev_exe(), exe());
        return false;
    }
    let _ = std::fs::write(trial_path(), "0");
    true
}

/// A versão em teste caiu antes de tocar: na segunda vez, volta à anterior e não usa mais esta.
async fn crashed_on_trial(built: Option<u64>) {
    let Ok(text) = std::fs::read_to_string(trial_path()) else { return };
    let crashes = text.trim().parse::<u32>().unwrap_or(0) + 1;
    if crashes < TRIAL_CRASHES || !prev_exe().exists() {
        let _ = std::fs::write(trial_path(), crashes.to_string());
        return;
    }
    log::warn!("soloist: a versão nova caiu {crashes} vezes antes de tocar; voltando à anterior");
    if let Some(b) = built {
        let _ = std::fs::write(bad_path(), b.to_string());
    }
    let _ = std::fs::remove_file(exe());
    if std::fs::rename(prev_exe(), exe()).is_ok() {
        let _ = std::fs::remove_file(trial_path());
    }
}

/// Nos últimos 30 dias da versão, procura uma nova uma vez por dia e a deixa esperando o Soloist parar.
async fn updater(http: reqwest::Client) {
    let mut checked = 0;
    loop {
        tokio::time::sleep(Duration::from_secs(if checked == 0 { 120 } else { 6 * 3600 })).await;
        if next_exe().exists() {
            STAGED.store(true, Relaxed);
            continue;
        }
        let now = now_secs();
        let Some(current) = built(&exe()).await else { continue };
        if now < current + UPDATE_FROM || now < checked + DAY {
            continue;
        }
        checked = now;
        let new = dir().join("soloist-new.exe");
        if let Err(e) = fetch(&http, &new).await {
            log::warn!("soloist: procurar versão nova: {e}");
            continue;
        }
        let bad = std::fs::read_to_string(bad_path()).ok().and_then(|b| b.trim().parse::<u64>().ok());
        match version(&new).await {
            Some((v, b)) if b > current && Some(b) != bad && now < b + LIFETIME => {
                if std::fs::rename(&new, next_exe()).is_ok() {
                    log::info!("soloist: versão {v} baixada; entra quando o Soloist estiver parado");
                    STAGED.store(true, Relaxed);
                }
            }
            _ => {
                log::info!("soloist: o Spotify ainda não tem versão mais nova");
                let _ = std::fs::remove_file(&new);
            }
        }
    }
}

/// Data da versão (segundos Unix): pelo `--version`, ou pela data do arquivo se ele não disser.
async fn built(exe: &Path) -> Option<u64> {
    if let Some((_, b)) = version(exe).await {
        return Some(b);
    }
    let modified = std::fs::metadata(exe).and_then(|m| m.modified()).ok()?;
    modified.duration_since(std::time::UNIX_EPOCH).ok().map(|d| d.as_secs())
}

/// Versão e data da versão que o executável diz: "soloist 1.3.10.31 build 1765000000 (...)".
async fn version(exe: &Path) -> Option<(String, u64)> {
    let mut cmd = Command::new(exe);
    cmd.arg("--version").stdin(Stdio::null()).kill_on_drop(true);
    #[cfg(windows)]
    cmd.creation_flags(CREATE_NO_WINDOW);
    let out = tokio::time::timeout(Duration::from_secs(10), cmd.output()).await.ok()?.ok()?;
    parse_version(&String::from_utf8_lossy(&out.stdout))
}

fn parse_version(text: &str) -> Option<(String, u64)> {
    let words: Vec<&str> = text.split_whitespace().collect();
    if words.first() != Some(&"soloist") {
        return None;
    }
    let at = words.iter().position(|w| *w == "build")?;
    Some((words.get(1)?.to_string(), words.get(at + 1)?.parse().ok()?))
}

/// Baixa o Soloist do CDN do Spotify para `dest`, passando por uma pasta própria (duas descargas não se misturam).
async fn fetch(http: &reqwest::Client, dest: &Path) -> Result<(), String> {
    let bytes = http.get(DOWNLOAD).send().await.and_then(|r| r.error_for_status()).map_err(|e| e.to_string())?.bytes().await.map_err(|e| e.to_string())?;
    let stage = dest.with_extension("stage");
    let _ = std::fs::remove_dir_all(&stage);
    let zip = stage.join("soloist.zip");
    std::fs::create_dir_all(&stage).and_then(|_| std::fs::write(&zip, &bytes)).map_err(|e| e.to_string())?;
    // O Windows 10 e 11 trazem o tar (bsdtar), que abre .zip.
    let tar = PathBuf::from(std::env::var_os("SystemRoot").unwrap_or_else(|| "C:\\Windows".into())).join("System32").join("tar.exe");
    let mut cmd = Command::new(tar);
    cmd.arg("-xf").arg(&zip).arg("-C").arg(&stage).arg("soloist.exe");
    #[cfg(windows)]
    cmd.creation_flags(CREATE_NO_WINDOW);
    let out = cmd.output().await.map_err(|e| e.to_string())?;
    let moved = match out.status.success() {
        true => std::fs::rename(stage.join("soloist.exe"), dest).map_err(|e| e.to_string()),
        false => Err(format!("não deu para abrir o arquivo baixado: {}", String::from_utf8_lossy(&out.stderr).trim())),
    };
    let _ = std::fs::remove_dir_all(&stage);
    moved?;
    log::info!("soloist: baixado ({} KB)", bytes.len() / 1024);
    Ok(())
}

/// Preferências de áudio do Cyder no arquivo que o Soloist lê ao abrir (a API dele não tem como mudar): qualidade e
/// normalização, no `settings/prefs` e no de cada conta, mantendo as outras linhas.
fn write_prefs(data: &Path) {
    let settings = data.join("settings");
    if std::fs::create_dir_all(&settings).is_err() {
        return;
    }
    let s = config::settings();
    let users = std::fs::read_dir(settings.join("Users")).into_iter().flatten().flatten().map(|u| u.path().join("prefs")).filter(|p| p.is_file());
    for path in std::iter::once(settings.join("prefs")).chain(users) {
        let text = match std::fs::read_to_string(&path) {
            Ok(text) => text,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => String::new(),
            Err(_) => continue,
        };
        let updated = with_prefs(&text, s.quality, s.normalize);
        if updated != text {
            // Grava ao lado e troca: o Soloist nunca lê um arquivo pela metade.
            let staged = path.with_extension("cyder");
            if let Err(e) = std::fs::write(&staged, updated).and_then(|()| std::fs::rename(&staged, &path)) {
                log::warn!("soloist: preferências de áudio: {e}");
            }
        }
    }
}

fn with_prefs(text: &str, quality: config::Quality, normalize: bool) -> String {
    use config::Quality;
    // Os níveis do Spotify: 2 normal, 3 alta, 4 muito alta, 5 sem perdas.
    let level = match quality {
        Quality::Normal => 2,
        Quality::High => 3,
        Quality::VeryHigh => 4,
        Quality::Lossless => 5,
    };
    let entries = [
        ("audio.play_bitrate_enumeration", level.to_string()),
        ("audio.play_bitrate_non_metered_enumeration", level.to_string()),
        ("audio.normalize_v2", normalize.to_string()),
    ];
    let ours = |line: &str| entries.iter().any(|(k, _)| line.strip_prefix(k).is_some_and(|r| r.starts_with('=')));
    let mut out: String = text.lines().filter(|l| !ours(l)).flat_map(|l| [l, "\n"]).collect();
    for (k, v) in entries {
        out.push_str(&format!("{k}={v}\n"));
    }
    out
}

/// Roda o Soloist até ele fechar, contando o pareamento pela API local. Devolve o código de saída.
async fn session(key: &str, tx: &UnboundedSender<Update>) -> Result<Exit, String> {
    let data = dir().join("data");
    let port_file = data.join("ws.port");
    let _ = std::fs::remove_file(&port_file);
    let mut cmd = Command::new(exe());
    cmd.arg("--device-name").arg(DEVICE_NAME).arg("--api-key").arg(key).arg("--data-dir").arg(&data).arg("--cache-dir").arg(dir().join("cache"))
        // Sem limite o cache do Soloist cresce sem parar: 1 GB, como era o do player antigo.
        .arg("--cache-size").arg("1024")
        .arg("--ws").arg("127.0.0.1:0")
        .stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::piped())
        .kill_on_drop(true);
    #[cfg(windows)]
    cmd.creation_flags(CREATE_NO_WINDOW);
    let mut child = cmd.spawn().map_err(|e| e.to_string())?;
    #[cfg(windows)]
    close_with_cyder(&child);
    if let Some(err) = child.stderr.take() {
        tokio::spawn(async move {
            let mut lines = tokio::io::BufReader::new(err).lines();
            while let Ok(Some(line)) = lines.next_line().await {
                log::info!("soloist: {line}");
            }
        });
    }
    let code = |s: std::process::ExitStatus| s.code().unwrap_or(-1);
    // A porta escolhida pelo sistema aparece num arquivo logo depois de abrir.
    let mut port = None;
    for _ in 0..80 {
        if let Some(s) = child.try_wait().map_err(|e| e.to_string())? {
            return Ok(Exit::Code(code(s)));
        }
        port = std::fs::read_to_string(&port_file).ok().and_then(|p| p.trim().parse::<u16>().ok());
        if port.is_some() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(250)).await;
    }
    let mut port = port.ok_or("a API local não respondeu")?;
    // O arquivo sai um pouco antes de a porta aceitar conexão, e a porta pode mudar logo depois: tenta de novo
    // relendo o arquivo. Sem isto, o Soloist fechava e reabria 15 s depois (ou insistia na porta velha).
    let mut tries = 0;
    let mut ws = loop {
        port = std::fs::read_to_string(&port_file).ok().and_then(|p| p.trim().parse::<u16>().ok()).unwrap_or(port);
        match tokio_tungstenite::connect_async(format!("ws://127.0.0.1:{port}")).await {
            Ok((ws, _)) => break ws,
            Err(e) if tries < 20 => {
                tries += 1;
                log::debug!("soloist: API local ainda fechada ({e})");
                tokio::time::sleep(Duration::from_millis(250)).await;
            }
            Err(e) => return Err(e.to_string()),
        }
    };
    PORT.store(port, Relaxed);
    let result = events(&mut child, &mut ws, port, tx).await;
    PORT.store(0, Relaxed);
    ACTIVE.store(false, Relaxed);
    PLAYING.store(false, Relaxed);
    // Aberto de novo, ele pode voltar com outro id na lista de aparelhos.
    set_device_id(None);
    result.map(|e| match e {
        Ok(status) => Exit::Code(code(status)),
        Err(()) => Exit::Update,
    })
}

/// Segue os avisos do Soloist. Uma mudança (faixa, contexto, modos, fila) pede o estado e a fila de novo, juntando as
/// que chegam em rajada; a posição já vem nos `position_sync` e não pede nada.
/// `Ok(Err(()))`: fechou o Soloist para entrar a versão nova.
async fn events(child: &mut tokio::process::Child, ws: &mut Socket, port: u16, tx: &UnboundedSender<Update>) -> Result<Result<std::process::ExitStatus, ()>, String> {
    let mut logged_in = false;
    // Quando a API local caiu por último: uma queda reconecta; a segunda logo depois reabre o Soloist.
    let mut dropped: Option<Instant> = None;
    let mut update_tick = tokio::time::interval(Duration::from_secs(30));
    let (mut want_state, mut want_queue) = (false, false);
    let mut settle = tokio::time::interval(Duration::from_millis(250));
    settle.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let _ = ws.send(command(serde_json::json!({ "command": "get_auth_state" }))).await;
    loop {
        tokio::select! {
            s = child.wait() => return s.map(Ok).map_err(|e| e.to_string()),
            // Versão nova esperando: entra com o Soloist parado (sem música e sem sessão do Spotify nele).
            _ = update_tick.tick(), if STAGED.load(Relaxed) && !ACTIVE.load(Relaxed) => {
                log::info!("soloist: fechando para entrar a versão nova");
                let _ = child.kill().await;
                return Ok(Err(()));
            }
            _ = settle.tick(), if logged_in && (want_state || want_queue) => {
                if std::mem::take(&mut want_state) {
                    let _ = ws.send(command(serde_json::json!({ "command": "get_state" }))).await;
                }
                if std::mem::take(&mut want_queue) {
                    let _ = ws.send(command(serde_json::json!({ "command": "get_queue", "limit": 0 }))).await;
                }
            }
            msg = ws.next() => match msg {
                Some(Ok(Message::Text(text))) => {
                    note_position(&text);
                    let Ok(v) = serde_json::from_str::<serde_json::Value>(&text) else { continue };
                    if let Some(on) = v["is_active"].as_bool() {
                        ACTIVE.store(on, Relaxed);
                    }
                    match v["type"].as_str().unwrap_or_default() {
                        "auth_state" => {
                            logged_in = v["logged_in"].as_bool().unwrap_or(false);
                            log::info!("soloist: {}", if logged_in { "pareado" } else { "esperando ser escolhido no app do Spotify" });
                            let _ = tx.send(Update::Status(if logged_in { Status::Ready } else { Status::Pairing }));
                            (want_state, want_queue) = (logged_in, logged_in);
                        }
                        // Inativo, o Spotify soltou o Soloist (ou outro aparelho toca): não é o estado da conta.
                        "playback_state" if v["is_active"] == true => {
                            if v["status"] == "playing" {
                                PLAYED.store(true, Relaxed);
                            }
                            drop(tx.send(Update::State(player_state(&v))));
                        }
                        "queue_changed" => match v["upcoming"].as_array() {
                            Some(list) => drop(tx.send(Update::Queue(list.iter().filter_map(queued).collect()))),
                            None => want_queue = true,
                        },
                        "track_changed" | "context_changed" | "options_changed" => (want_state, want_queue) = (true, true),
                        "playback_changed" | "device_changed" | "volume_changed" => want_state = true,
                        _ => {}
                    }
                }
                Some(Ok(_)) => {}
                // A API caiu com o processo aberto: reconecta (os avisos param de chegar sem isto). Caindo de novo
                // logo em seguida, o Soloist não segura a conexão: fecha, e a volta de fora o abre de novo.
                Some(Err(_)) | None => {
                    if dropped.is_some_and(|at| at.elapsed() < Duration::from_secs(30)) {
                        let _ = child.kill().await;
                        return Err("a API local do Soloist caiu duas vezes seguidas; reabrindo".into());
                    }
                    dropped = Some(Instant::now());
                    log::warn!("soloist: a API local caiu; reconectando");
                    match tokio::time::timeout(Duration::from_secs(5), tokio_tungstenite::connect_async(format!("ws://127.0.0.1:{port}"))).await {
                        Ok(Ok((fresh, _))) => {
                            *ws = fresh;
                            let _ = ws.send(command(serde_json::json!({ "command": "get_auth_state" }))).await;
                            (want_state, want_queue) = (logged_in, logged_in);
                        }
                        _ => {
                            let _ = child.kill().await;
                            return Err("a API local do Soloist não voltou; reabrindo".into());
                        }
                    }
                }
            },
        }
    }
}

type Socket = tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;
use std::sync::atomic::Ordering::Relaxed;

/// Porta da API local (0: fechada) e se o Spotify tem o Soloist como aparelho ativo.
static PORT: std::sync::atomic::AtomicU16 = std::sync::atomic::AtomicU16::new(0);
static ACTIVE: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
/// Id do Soloist na lista de aparelhos da Web API: achado uma vez, não a cada play.
static DEVICE_ID: std::sync::Mutex<Option<String>> = std::sync::Mutex::new(None);

static PLAYING: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// O Soloist está tocando (ou carregando), pelo último aviso dele: o tocar/pausar decide por aqui, não pela tela.
pub fn playing() -> bool {
    PLAYING.load(Relaxed)
}

/// O Soloist é o aparelho que o Spotify está usando (tocando ou pausado com a sessão viva).
pub fn active() -> bool {
    PORT.load(Relaxed) != 0 && ACTIVE.load(Relaxed)
}

/// A API local está aberta e o Soloist pareado: os comandos podem ir direto para ele.
pub fn listening() -> bool {
    PORT.load(Relaxed) != 0
}

pub fn device_id() -> Option<String> {
    DEVICE_ID.lock().unwrap().clone()
}

pub fn set_device_id(id: Option<String>) {
    *DEVICE_ID.lock().unwrap() = id;
}

fn command(mut body: serde_json::Value) -> Message {
    body["type"] = "command".into();
    Message::Text(body.to_string().into())
}

/// Manda os comandos ao Soloist pela API local, em ordem, cada um esperando a confirmação dele. Os comandos vão um
/// de cada vez no app inteiro: um "aleatório" e um "tocar" seguidos não se atropelam.
pub async fn call(cmds: &[serde_json::Value]) -> Result<(), String> {
    static SERIAL: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());
    let _guard = SERIAL.lock().await;
    let port = PORT.load(Relaxed);
    if port == 0 {
        return Err("o Soloist não está aberto".into());
    }
    tokio::time::timeout(Duration::from_secs(5), async {
        let (mut ws, _) = tokio_tungstenite::connect_async(format!("ws://127.0.0.1:{port}")).await.map_err(|e| e.to_string())?;
        for body in cmds {
            ws.send(command(body.clone())).await.map_err(|e| e.to_string())?;
            loop {
                let Some(msg) = ws.next().await else { return Err("o Soloist fechou a conexão".to_string()) };
                let Message::Text(text) = msg.map_err(|e| e.to_string())? else { continue };
                let Ok(v) = serde_json::from_str::<serde_json::Value>(&text) else { continue };
                match v["type"].as_str() {
                    Some("error") => return Err(format!("o Soloist recusou {}: {}", body["command"], v["message"].as_str().unwrap_or_default())),
                    Some("command_result") if v["command"] == body["command"] => break,
                    _ => {}
                }
            }
        }
        let _ = ws.close(None).await;
        Ok(())
    })
    .await
    .map_err(|_| "o Soloist não respondeu a tempo".to_string())?
}

/// Os comandos do repetir: um liga, o outro desliga (repetir a faixa não liga o do contexto junto).
pub fn repeat_cmds(repeat: crate::player::Repeat) -> [serde_json::Value; 2] {
    use crate::player::Repeat;
    [
        serde_json::json!({ "command": "set_repeat_track", "enabled": repeat == Repeat::One }),
        serde_json::json!({ "command": "set_repeat_context", "enabled": repeat == Repeat::All }),
    ]
}

/// Faixa (ou episódio) como o Soloist descreve: nome e artistas em `decorations`.
fn track(item: &serde_json::Value) -> Option<crate::Track> {
    let uri = item["uri"].as_str().filter(|u| !u.is_empty())?;
    let d = &item["decorations"];
    let name = d["identity"]["name"].as_str().filter(|n| !n.is_empty())?;
    let id_of = |u: &str| u.rsplit(':').next().unwrap_or_default().to_string();
    let artists: Vec<(String, String)> = d["creators"].as_array().into_iter().flatten()
        .filter_map(|c| Some((id_of(c["entity"]["uri"].as_str()?), c["entity"]["decorations"]["identity"]["name"].as_str()?.to_string())))
        .collect();
    let parent = &d["parent"]["entity"];
    let covers = d["visual_identity"]["cover"].as_array();
    let cover = |size: &str| covers.into_iter().flatten().find(|c| c["size"] == size).and_then(|c| c["url"].as_str()).map(String::from);
    let any_cover = covers.and_then(|c| c.first()).and_then(|c| c["url"].as_str()).map(String::from);
    Some(crate::Track {
        id: id_of(uri),
        uri: uri.to_string(),
        name: name.to_string(),
        artist: artists.iter().map(|(_, n)| n.as_str()).collect::<Vec<_>>().join(", "),
        album: parent["decorations"]["identity"]["name"].as_str().unwrap_or_default().to_string(),
        album_id: parent["uri"].as_str().map(id_of).unwrap_or_default(),
        artists,
        duration_ms: d["playback"]["duration_ms"].as_u64().unwrap_or(0) as u32,
        cover_small: cover("small").or_else(|| any_cover.clone()),
        cover_large: cover("large").or(cover("default")).or(any_cover),
    })
}

/// Uma entrada da fila: a URI e, quando o Soloist mandou, o nome e o resto.
fn queued(entry: &serde_json::Value) -> Option<(String, Option<crate::Track>)> {
    let item = if entry["item"].is_null() { entry } else { &entry["item"] };
    let uri = item["uri"].as_str().or(item.as_str())?.to_string();
    Some((uri, track(item)))
}

/// O `playback_state` do Soloist no formato do estado da Web API.
fn player_state(v: &serde_json::Value) -> crate::api::PlayerState {
    use crate::player::Repeat;
    let p = &v["position"];
    let synced = Synced { uri: String::new(), position_ms: p["position_ms"].as_u64().unwrap_or(0) as u32, at_ms: p["timestamp_ms"].as_u64().unwrap_or(0), speed: p["speed"].as_f64().unwrap_or(0.) };
    let position_ms = if synced.at_ms == 0 { synced.position_ms } else { extrapolate(&synced, now_ms()) };
    crate::api::PlayerState {
        device_id: device_id().unwrap_or_else(|| DEVICE_NAME.to_string()),
        device: DEVICE_NAME.to_string(),
        volume_percent: v["volume"].as_u64(),
        // Carregando conta como tocando, como na Web API (a tela mostra o spinner).
        playing: matches!(v["status"].as_str(), Some("playing" | "buffering")),
        position_ms,
        shuffle: v["options"]["shuffle"].as_bool().unwrap_or(false),
        repeat: match v["options"]["repeat"].as_str() {
            Some("track") => Repeat::One,
            Some("context") => Repeat::All,
            _ => Repeat::Off,
        },
        track: track(&v["item"]),
        context: v["context"]["uri"].as_str().filter(|c| !c.is_empty()).map(String::from),
    }
}

/// Fila do Spotify sem o enchimento: com a lista curta e sem repetir, ele completa a fila voltando ao começo dela
/// (a música da busca aparecia várias vezes). Corta onde a fila volta a ser igual ao próprio começo.
pub fn drop_padding(current: &str, upcoming: &mut Vec<String>) {
    let order: Vec<&str> = std::iter::once(current).chain(upcoming.iter().map(String::as_str)).collect();
    if let Some(at) = (1..order.len()).find(|&at| order[at..] == order[..order.len() - at]) {
        upcoming.truncate(at - 1);
    }
}

/// A última posição que o Soloist mediu: a faixa, a posição, quando (ms desde 1970) e a velocidade (0 pausado).
#[derive(Clone, Debug, Default, PartialEq)]
struct Synced {
    uri: String,
    position_ms: u32,
    at_ms: u64,
    speed: f64,
}

static SYNCED: std::sync::Mutex<Option<Synced>> = std::sync::Mutex::new(None);
/// Faixa do último `playback_state` (o `position_sync` não diz de qual faixa é).
static PLAYING_URI: std::sync::Mutex<String> = std::sync::Mutex::new(String::new());
/// O último `playback_state` era "buffering": carregando a faixa (no começo e na troca), com a posição parada.
static BUFFERING: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// Carregando: a posição chega com velocidade 0, mas não é pausa (a tela mostra o spinner, não o "tocar").
pub fn buffering() -> bool {
    BUFFERING.load(std::sync::atomic::Ordering::Relaxed)
}

/// A faixa que o Soloist diz estar tocando (vazia antes do primeiro aviso).
pub fn current_uri() -> String {
    PLAYING_URI.lock().unwrap().clone()
}

/// Avisa quando o Soloist mede uma posição nova (play, pausa, seek, troca de faixa).
pub fn synced() -> &'static tokio::sync::Notify {
    static N: std::sync::OnceLock<tokio::sync::Notify> = std::sync::OnceLock::new();
    N.get_or_init(tokio::sync::Notify::new)
}

fn now_ms() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_millis() as u64)
}

/// Guarda `playback_state` (qual faixa) e `position_sync` (`{"position_ms", "timestamp_ms", "speed"}`).
fn note_position(text: &str) {
    let Ok(v) = serde_json::from_str::<serde_json::Value>(text) else { return };
    if let Some(status) = v["status"].as_str().filter(|_| matches!(v["type"].as_str(), Some("playback_state" | "playback_changed"))) {
        PLAYING.store(matches!(status, "playing" | "buffering"), std::sync::atomic::Ordering::Relaxed);
    }
    match v["type"].as_str() {
        Some("playback_state") => {
            BUFFERING.store(v["status"] == "buffering", std::sync::atomic::Ordering::Relaxed);
            if let Some(uri) = v["item"]["uri"].as_str() {
                *PLAYING_URI.lock().unwrap() = uri.to_string();
            }
        }
        Some("position_sync") => {
            let p = &v["position"];
            let (Some(position_ms), Some(at_ms)) = (p["position_ms"].as_u64(), p["timestamp_ms"].as_u64()) else { return };
            let uri = PLAYING_URI.lock().unwrap().clone();
            *SYNCED.lock().unwrap() = Some(Synced { uri, position_ms: position_ms as u32, at_ms, speed: p["speed"].as_f64().unwrap_or(0.) });
            synced().notify_one();
        }
        _ => {}
    }
}

/// Onde o Soloist está agora em `uri` e se está tocando, contado da última posição que ele mediu. Bem mais exato
/// que o `progress_ms` da Web API, que chega atrasado pela ida e volta do pedido (a letra ficava para trás).
/// None quando a última medida é de outra faixa.
pub fn position(uri: &str) -> Option<(u32, bool)> {
    let s = SYNCED.lock().unwrap().clone().filter(|s| s.uri == uri)?;
    Some((extrapolate(&s, now_ms()), s.speed > 0.))
}

fn extrapolate(s: &Synced, now_ms: u64) -> u32 {
    (s.position_ms as f64 + now_ms.saturating_sub(s.at_ms) as f64 * s.speed).round() as u32
}

/// Põe o Soloist num job do Windows que morre com o Cyder: fechar ou derrubar o app não deixa música tocando.
#[cfg(windows)]
fn close_with_cyder(child: &tokio::process::Child) {
    use std::sync::OnceLock;

    use windows_sys::Win32::System::JobObjects::{
        AssignProcessToJobObject, CreateJobObjectW, JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE, JOBOBJECT_EXTENDED_LIMIT_INFORMATION,
        JobObjectExtendedLimitInformation, SetInformationJobObject,
    };
    // O job nunca é fechado aqui: o Windows fecha quando o Cyder sai, e aí fecha o Soloist.
    static JOB: OnceLock<usize> = OnceLock::new();
    let job = *JOB.get_or_init(|| {
        // SAFETY: cria e configura um job novo, sem nome; a estrutura vai zerada com só o limite ligado.
        unsafe {
            let job = CreateJobObjectW(std::ptr::null(), std::ptr::null());
            let mut info: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
            info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            SetInformationJobObject(job, JobObjectExtendedLimitInformation, &info as *const _ as *const std::ffi::c_void, size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>() as u32);
            job as usize
        }
    });
    if let Some(process) = child.raw_handle() {
        // SAFETY: o handle é do processo filho vivo; o job é o de cima.
        if unsafe { AssignProcessToJobObject(job as _, process as _) } == 0 {
            log::warn!("soloist: não deu para prender ao Cyder; ele pode ficar aberto se o Cyder cair");
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn follows_the_position_the_soloist_measured() {
        super::note_position(r#"{"type":"playback_state","status":"playing","item":{"uri":"spotify:track:a"}}"#);
        super::note_position(r#"{"type":"position_sync","position":{"position_ms":1000,"timestamp_ms":5000,"speed":1}}"#);
        let s = super::SYNCED.lock().unwrap().clone().unwrap();
        assert_eq!(s.uri, "spotify:track:a");
        // Tocando, anda junto com o relógio; pausado (speed 0), fica parado.
        assert_eq!(super::extrapolate(&s, 5250), 1250);
        assert_eq!(super::extrapolate(&super::Synced { speed: 0., ..s.clone() }, 9000), 1000);
        assert!(super::position("spotify:track:outra").is_none());
        assert!(super::position("spotify:track:a").is_some_and(|(_, on)| on));
    }

    #[test]
    fn reads_version_and_build_date() {
        assert_eq!(super::parse_version("soloist 1.3.10.31 build 1765000000 (2025-12-06)\n"), Some(("1.3.10.31".into(), 1_765_000_000)));
        assert_eq!(super::parse_version("soloist 1.3 build nonsense"), None);
        assert_eq!(super::parse_version("something else"), None);
    }

    #[test]
    fn writes_audio_prefs_keeping_the_rest() {
        use crate::config::Quality;
        let old = "app.locale=\"pt\"\naudio.play_bitrate_enumeration=2\naudio.normalize_v2=true\n";
        let new = super::with_prefs(old, Quality::Lossless, false);
        assert!(new.contains("app.locale=\"pt\"\n"));
        assert!(new.contains("audio.play_bitrate_enumeration=5\n") && new.contains("audio.play_bitrate_non_metered_enumeration=5\n"));
        assert!(new.contains("audio.normalize_v2=false\n") && !new.contains("=true"));
        // De novo com o mesmo: não muda nada (não regrava o arquivo).
        assert_eq!(super::with_prefs(&new, Quality::Lossless, false), new);
    }

    #[test]
    fn checks_key() {
        assert!(super::check_key("abc123").is_ok());
        assert!(super::check_key("abc 123").is_err());
        assert!(super::check_key("  ").is_err());
    }

    #[test]
    fn queue_without_spotify_padding() {
        let cut = |cur: &str, list: &[&str]| {
            let mut l: Vec<String> = list.iter().map(|s| s.to_string()).collect();
            super::drop_padding(cur, &mut l);
            l
        };
        // Uma música só (a da busca): o Spotify repete ela para encher a fila.
        assert!(cut("a", &["a", "a", "a"]).is_empty());
        // Lista curta que volta ao começo.
        assert_eq!(cut("a", &["b", "c", "a", "b", "c"]), ["b", "c"]);
        // Fila de verdade, com uma música repetida no meio, fica inteira.
        assert_eq!(cut("a", &["b", "a", "c", "d"]), ["b", "a", "c", "d"]);
    }

    #[test]
    fn reads_state_like_the_web_api() {
        let v: serde_json::Value = serde_json::from_str(r#"{"type":"playback_state","is_active":true,"status":"buffering","volume":40,
            "position":{"position_ms":2300,"speed":0},"context":{"uri":"spotify:playlist:p"},"options":{"shuffle":true,"repeat":"track"},
            "item":{"uri":"spotify:track:t","entity_type":"track","decorations":{"identity":{"name":"Song"},"playback":{"duration_ms":123000},
            "parent":{"entity":{"uri":"spotify:album:al","decorations":{"identity":{"name":"Album"}}}},
            "visual_identity":{"cover":[{"url":"s","size":"small"},{"url":"l","size":"large"}]},
            "creators":[{"entity":{"uri":"spotify:artist:a","decorations":{"identity":{"name":"Artist"}}}}]}}}"#).unwrap();
        let st = super::player_state(&v);
        assert!(st.playing && st.shuffle && st.repeat == crate::player::Repeat::One);
        assert_eq!((st.position_ms, st.context.as_deref()), (2300, Some("spotify:playlist:p")));
        let t = st.track.unwrap();
        assert_eq!((t.name.as_str(), t.artist.as_str(), t.album.as_str(), t.album_id.as_str()), ("Song", "Artist", "Album", "al"));
        assert_eq!((t.cover_small.as_deref(), t.cover_large.as_deref(), t.duration_ms), (Some("s"), Some("l"), 123000));
        // Entrada da fila só com a URI: sem faixa, o engine busca o resto.
        let (uri, t) = super::queued(&serde_json::json!({"item":{"uri":"spotify:track:x"}})).unwrap();
        assert!(uri == "spotify:track:x" && t.is_none());
    }
}
