//! Spotify's Soloist, after Cyder's `soloist.rs`: Spotify's own headless player, run as
//! a Connect device on this computer. Each listener uses their own key (Spotify's
//! dashboard, with Premium). It can't be shipped: it always comes from Spotify's CDN,
//! and each build stops working 90 days after it was made.

use crate::model::{Link, Track};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::Mutex;
use std::sync::atomic::{AtomicU16, Ordering::Relaxed};
use std::time::{Duration, Instant};

use futures_util::{SinkExt, StreamExt};
use tokio::io::AsyncBufReadExt;
use tokio::process::Command;
use tokio_tungstenite::tungstenite::Message;

/// How it shows in Spotify Connect.
pub const DEVICE_NAME: &str = "Cyder (Soloist)";
/// Where each listener makes their own key.
pub const KEY_PAGE: &str = "https://developer.spotify.com/dashboard/soloist";
const DOWNLOAD: &str = "https://soloist-builds.spotifycdn.com/soloist_release_windows_x86_64.zip";
/// Each build stops 90 days after it was made (the date `--version` gives).
const LIFETIME: u64 = 90 * 86_400;
/// The exit code of an expired build.
const EXPIRED: i32 = 10;
pub const VAULT: &str = "soloist-key";

#[derive(Clone, Debug, Default, PartialEq)]
pub enum Status {
    #[default]
    Off,
    /// Downloading or opening.
    Starting,
    /// Running, waiting to be picked once in a Spotify app.
    Pairing,
    Ready,
    Failed(String),
}

static STATUS: Mutex<Status> = Mutex::new(Status::Off);
/// The local API's port; 0 while closed.
static PORT: AtomicU16 = AtomicU16::new(0);

pub fn status() -> Status {
    STATUS.lock().unwrap().clone()
}

fn set_status(s: Status, wake: &crate::backend::Backend) {
    *STATUS.lock().unwrap() = s;
    wake.wake();
}

/// The key's format isn't documented; this only catches a copy with spaces in it.
pub fn check_key(key: &str) -> Result<(), String> {
    if key.is_empty() {
        Err(crate::tr!("soloist-key-empty").to_owned())
    } else if key.chars().any(char::is_whitespace) {
        Err(crate::tr!("soloist-key-spaces").to_owned())
    } else {
        Ok(())
    }
}

/// The open Soloist; dropping it closes it.
pub struct Running(#[allow(dead_code)] tokio::sync::oneshot::Sender<()>);

/// Opens the Soloist with this key and keeps it open (downloading a new build when the
/// one here expired) until the `Running` is dropped.
pub fn start(backend: &crate::backend::Backend, key: String, web: crate::spotify::Spotify) -> Running {
    let (stop, stopped) = tokio::sync::oneshot::channel();
    let b = backend.clone();
    let dir = backend.data_dir().join("soloist");
    backend.spawn(async move {
        tokio::select! {
            () = run(&dir, &key, &b) => {}
            () = follow_elsewhere(&web, &b) => {}
            _ = stopped => {}
        }
        PORT.store(0, Relaxed);
        *NOW.lock().unwrap() = None;
        *ELSEWHERE.lock().unwrap() = None;
        QUEUE.lock().unwrap().clear();
        set_status(Status::Off, &b);
    });
    Running(stop)
}

async fn run(dir: &Path, key: &str, b: &crate::backend::Backend) {
    if !cfg!(windows) {
        set_status(Status::Failed(crate::tr!("soloist-windows-only").to_owned()), b);
        return;
    }
    let exe = dir.join("soloist.exe");
    loop {
        set_status(Status::Starting, b);
        let built = if exe.exists() { built(&exe).await } else { None };
        let mut fresh = false;
        if built.is_none_or(|t| now_secs() >= t + LIFETIME) {
            if let Err(e) = fetch(&exe).await {
                log::error!("soloist: download: {e}");
                set_status(Status::Failed(crate::tr!("soloist-download-failed", error = e)), b);
                tokio::time::sleep(Duration::from_secs(60)).await;
                continue;
            }
            fresh = true;
        }
        let wait = match session(dir, &exe, key, b).await {
            Ok(EXPIRED) if !fresh => {
                let _ = std::fs::remove_file(&exe);
                continue;
            }
            Ok(code) => {
                log::error!("soloist: closed with code {code}");
                set_status(Status::Failed(crate::tr!("soloist-closed", code = code as i64)), b);
                if code == EXPIRED { 3600 } else { 15 }
            }
            Err(e) => {
                log::error!("soloist: {e}");
                set_status(Status::Failed(crate::tr!("soloist-not-open", error = e)), b);
                15
            }
        };
        PORT.store(0, Relaxed);
        tokio::time::sleep(Duration::from_secs(wait)).await;
    }
}

fn now_secs() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs())
}

fn no_window(cmd: &mut Command) {
    #[cfg(windows)]
    cmd.creation_flags(0x0800_0000);
    #[cfg(not(windows))]
    let _ = cmd;
}

/// When the build was made (Unix seconds): from `--version`, else the file's date.
async fn built(exe: &Path) -> Option<u64> {
    let mut cmd = Command::new(exe);
    cmd.arg("--version").stdin(Stdio::null()).kill_on_drop(true);
    no_window(&mut cmd);
    if let Ok(Ok(out)) = tokio::time::timeout(Duration::from_secs(10), cmd.output()).await
        && let Some((_, t)) = parse_version(&String::from_utf8_lossy(&out.stdout))
    {
        return Some(t);
    }
    let modified = std::fs::metadata(exe).and_then(|m| m.modified()).ok()?;
    modified.duration_since(std::time::UNIX_EPOCH).ok().map(|d| d.as_secs())
}

/// "soloist 1.3.10.31 build 1765000000 (...)" → the version and its build date.
fn parse_version(text: &str) -> Option<(String, u64)> {
    let words: Vec<&str> = text.split_whitespace().collect();
    if words.first() != Some(&"soloist") {
        return None;
    }
    let at = words.iter().position(|w| *w == "build")?;
    Some((words.get(1)?.to_string(), words.get(at + 1)?.parse().ok()?))
}

/// Downloads the Soloist from Spotify's CDN to `dest`, through a folder of its own.
async fn fetch(dest: &Path) -> Result<(), String> {
    let bytes = crate::proxy::http().get(DOWNLOAD).send().await.and_then(|r| r.error_for_status()).map_err(|e| e.to_string())?.bytes().await.map_err(|e| e.to_string())?;
    let stage = dest.with_extension("stage");
    let _ = std::fs::remove_dir_all(&stage);
    let zip = stage.join("soloist.zip");
    std::fs::create_dir_all(&stage).and_then(|_| std::fs::write(&zip, &bytes)).map_err(|e| e.to_string())?;
    // Windows 10 and 11 come with bsdtar, which opens a .zip.
    let tar = PathBuf::from(std::env::var_os("SystemRoot").unwrap_or_else(|| "C:\\Windows".into())).join("System32").join("tar.exe");
    let mut cmd = Command::new(tar);
    cmd.arg("-xf").arg(&zip).arg("-C").arg(&stage).arg("soloist.exe");
    no_window(&mut cmd);
    let out = cmd.output().await.map_err(|e| e.to_string())?;
    let moved = if out.status.success() {
        std::fs::rename(stage.join("soloist.exe"), dest).map_err(|e| e.to_string())
    } else {
        Err(String::from_utf8_lossy(&out.stderr).trim().to_owned())
    };
    let _ = std::fs::remove_dir_all(&stage);
    moved?;
    log::info!("soloist: downloaded ({} KB)", bytes.len() / 1024);
    Ok(())
}

/// Runs the Soloist until it closes, following its pairing on its local API. Its exit code.
async fn session(dir: &Path, exe: &Path, key: &str, b: &crate::backend::Backend) -> Result<i32, String> {
    let data = dir.join("data");
    let port_file = data.join("ws.port");
    let _ = std::fs::remove_file(&port_file);
    let mut cmd = Command::new(exe);
    cmd.arg("--device-name").arg(DEVICE_NAME).arg("--api-key").arg(key).arg("--data-dir").arg(&data).arg("--cache-dir").arg(dir.join("cache"))
        // Unlimited, its cache only grows.
        .arg("--cache-size").arg("1024")
        .arg("--ws").arg("127.0.0.1:0")
        .stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::piped())
        .kill_on_drop(true);
    no_window(&mut cmd);
    let mut child = cmd.spawn().map_err(|e| e.to_string())?;
    #[cfg(windows)]
    close_with_app(&child);
    if let Some(err) = child.stderr.take() {
        tokio::spawn(async move {
            let mut lines = tokio::io::BufReader::new(err).lines();
            while let Ok(Some(line)) = lines.next_line().await {
                log::info!("soloist: {line}");
            }
        });
    }
    let code = |s: std::process::ExitStatus| s.code().unwrap_or(-1);
    let read_port = || std::fs::read_to_string(&port_file).ok().and_then(|p| p.trim().parse::<u16>().ok());
    // The port the system picked shows in a file soon after it opens.
    let mut port = None;
    for _ in 0..80 {
        if let Some(s) = child.try_wait().map_err(|e| e.to_string())? {
            return Ok(code(s));
        }
        port = read_port();
        if port.is_some() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(250)).await;
    }
    let mut port = port.ok_or("its local API didn't answer")?;
    // The file comes a little before the port takes connections, and the port can change.
    let mut tries = 0;
    let mut ws = loop {
        port = read_port().unwrap_or(port);
        match tokio_tungstenite::connect_async(format!("ws://127.0.0.1:{port}")).await {
            Ok((ws, _)) => break ws,
            Err(_) if tries < 20 => {
                tries += 1;
                tokio::time::sleep(Duration::from_millis(250)).await;
            }
            Err(e) => return Err(e.to_string()),
        }
    };
    PORT.store(port, Relaxed);
    let _ = ws.send(command(serde_json::json!({ "command": "get_auth_state" }))).await;
    let mut dropped: Option<Instant> = None;
    loop {
        tokio::select! {
            s = child.wait() => return s.map(code).map_err(|e| e.to_string()),
            msg = ws.next() => match msg {
                Some(Ok(Message::Text(text))) => {
                    let Ok(v) = serde_json::from_str::<serde_json::Value>(&text) else { continue };
                    match v["type"].as_str().unwrap_or_default() {
                        "auth_state" => {
                            let paired = v["logged_in"].as_bool().unwrap_or(false);
                            set_status(if paired { Status::Ready } else { Status::Pairing }, b);
                            if paired {
                                let _ = ws.send(command(serde_json::json!({ "command": "get_state" }))).await;
                                let _ = ws.send(command(serde_json::json!({ "command": "get_queue", "limit": 0 }))).await;
                            }
                        }
                        // Inactive, Spotify let go of it (another device plays): not the account's state.
                        "playback_state" if v["is_active"] == true => {
                            *NOW.lock().unwrap() = Some(now_playing(&v));
                            b.wake();
                        }
                        "playback_state" => {
                            *NOW.lock().unwrap() = None;
                            b.wake();
                        }
                        "position_sync" => {
                            if let Some(now) = NOW.lock().unwrap().as_mut() {
                                now.synced(&v["position"]);
                            }
                            b.wake();
                        }
                        // shortcut: one get_state per change, where Cyder gathers bursts; gather them if it floods.
                        "queue_changed" => match v["upcoming"].as_array() {
                            Some(list) => {
                                *QUEUE.lock().unwrap() = list.iter().filter_map(queued).collect();
                                b.wake();
                            }
                            None => drop(ws.send(command(serde_json::json!({ "command": "get_queue", "limit": 0 }))).await),
                        },
                        "track_changed" | "context_changed" | "options_changed" => {
                            let _ = ws.send(command(serde_json::json!({ "command": "get_state" }))).await;
                            let _ = ws.send(command(serde_json::json!({ "command": "get_queue", "limit": 0 }))).await;
                        }
                        // Back from another device, whose queue was shown.
                        "device_changed" => {
                            let _ = ws.send(command(serde_json::json!({ "command": "get_state" }))).await;
                            let _ = ws.send(command(serde_json::json!({ "command": "get_queue", "limit": 0 }))).await;
                        }
                        "playback_changed" | "volume_changed" => {
                            let _ = ws.send(command(serde_json::json!({ "command": "get_state" }))).await;
                        }
                        _ => {}
                    }
                }
                Some(Ok(_)) => {}
                // The API dropped with the process open: reconnect once; twice in a row reopens it.
                Some(Err(_)) | None => {
                    if dropped.is_some_and(|at| at.elapsed() < Duration::from_secs(30)) {
                        let _ = child.kill().await;
                        return Err("its local API dropped twice in a row".into());
                    }
                    dropped = Some(Instant::now());
                    match tokio::time::timeout(Duration::from_secs(5), tokio_tungstenite::connect_async(format!("ws://127.0.0.1:{port}"))).await {
                        Ok(Ok((fresh, _))) => {
                            ws = fresh;
                            let _ = ws.send(command(serde_json::json!({ "command": "get_auth_state" }))).await;
                        }
                        _ => {
                            let _ = child.kill().await;
                            return Err("its local API didn't come back".into());
                        }
                    }
                }
            },
        }
    }
}

/// What the Soloist plays, from its last `playback_state` and `position_sync`.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Now {
    pub uri: String,
    pub name: String,
    /// With their uris, so a name opens its page.
    pub artists: Vec<Link>,
    pub album: Option<Link>,
    pub explicit: bool,
    pub cover: Option<String>,
    pub duration_ms: u32,
    /// Loading counts as playing, as in the Web API.
    pub playing: bool,
    pub shuffle: bool,
    /// "track", "context" or "off".
    pub repeat: String,
    /// 0 to 100.
    pub volume: u32,
    /// Playing on another of the account's devices (a phone), not the Soloist.
    pub elsewhere: bool,
    position_ms: u32,
    /// When it measured `position_ms` (ms since 1970), and its speed then (0 paused).
    at_ms: u64,
    speed: f64,
}

impl Now {
    /// As any song here, so it shows in the same rows and menus.
    pub fn track(self) -> Track {
        Track {
            id: self.uri,
            title: self.name,
            artists: self.artists,
            album: self.album,
            duration: (self.duration_ms > 0).then_some(self.duration_ms / 1000),
            thumbs: self.cover.into_iter().map(|url| crate::model::Thumb { url, width: 300, height: 300 }).collect(),
            explicit: self.explicit,
            ..Track::default()
        }
    }

    fn synced(&mut self, p: &serde_json::Value) {
        self.position_ms = p["position_ms"].as_u64().unwrap_or(0) as u32;
        self.at_ms = p["timestamp_ms"].as_u64().unwrap_or(0);
        self.speed = p["speed"].as_f64().unwrap_or(0.0);
    }

    /// Where it is now, counted on from where it last measured.
    pub fn position_ms(&self) -> u32 {
        self.position_at(now_ms())
    }

    fn position_at(&self, now_ms: u64) -> u32 {
        if self.at_ms == 0 {
            return self.position_ms;
        }
        ((self.position_ms as f64 + now_ms.saturating_sub(self.at_ms) as f64 * self.speed).round() as u32).min(self.duration_ms.max(self.position_ms))
    }
}

static NOW: Mutex<Option<Now>> = Mutex::new(None);
static ELSEWHERE: Mutex<Option<Now>> = Mutex::new(None);

/// What the Soloist plays, while Spotify has it as the active device; else what another
/// of the account's devices plays.
pub fn now() -> Option<Now> {
    NOW.lock().unwrap().clone().or_else(|| ELSEWHERE.lock().unwrap().clone())
}

/// The Soloist hears of other devices only that they took over: what they play comes
/// from the Web API, asked every few seconds while the Soloist isn't the one playing.
async fn follow_elsewhere(web: &crate::spotify::Spotify, b: &crate::backend::Backend) {
    let mut queued_at: Option<(String, Instant)> = None;
    loop {
        let found = if NOW.lock().unwrap().is_some() { None } else { web.player().await.as_ref().and_then(elsewhere) };
        let changed = {
            let mut e = ELSEWHERE.lock().unwrap();
            let changed = e.as_ref().map(|n| (&n.uri, n.playing)) != found.as_ref().map(|n| (&n.uri, n.playing));
            *e = found;
            changed
        };
        if changed {
            b.wake();
        }
        // Its queue too, for each song and now and then in case it was changed there.
        let uri = ELSEWHERE.lock().unwrap().as_ref().map(|n| n.uri.clone());
        if let Some(uri) = uri
            && queued_at.as_ref().is_none_or(|(u, at)| *u != uri || at.elapsed() >= Duration::from_secs(30))
            && let Ok(v) = web.get("me/player/queue").await
            && NOW.lock().unwrap().is_none()
        {
            *QUEUE.lock().unwrap() = v["queue"].as_array().into_iter().flatten().filter_map(web_song).map(Now::track).collect();
            queued_at = Some((uri, Instant::now()));
            b.wake();
        }
        // Often while another device plays; seldom while nothing does, to spare the API.
        let playing = ELSEWHERE.lock().unwrap().as_ref().is_some_and(|n| n.playing);
        tokio::time::sleep(std::time::Duration::from_secs(if playing { 5 } else { 30 })).await;
    }
}

/// The Web API's `me/player`, as a [`Now`]: None with nothing there.
fn elsewhere(v: &serde_json::Value) -> Option<Now> {
    Some(Now {
        playing: v["is_playing"].as_bool().unwrap_or(false),
        shuffle: v["shuffle_state"].as_bool().unwrap_or(false),
        repeat: v["repeat_state"].as_str().unwrap_or("off").to_owned(),
        volume: v["device"]["volume_percent"].as_u64().unwrap_or(100).min(100) as u32,
        elsewhere: true,
        position_ms: v["progress_ms"].as_u64().unwrap_or(0) as u32,
        // Its own timestamp is when the state last changed, not when it measured.
        at_ms: now_ms(),
        speed: if v["is_playing"] == true { 1.0 } else { 0.0 },
        ..web_song(&v["item"])?
    })
}

/// A song as the Web API gives it.
fn web_song(item: &serde_json::Value) -> Option<Now> {
    Some(Now {
        uri: item["uri"].as_str()?.to_owned(),
        name: item["name"].as_str().unwrap_or_default().to_owned(),
        artists: item["artists"].as_array().into_iter().flatten().filter_map(|a| link(&a["name"], &a["uri"])).collect(),
        album: link(&item["album"]["name"], &item["album"]["uri"]),
        explicit: item["explicit"] == true,
        cover: item["album"]["images"].get(0).and_then(|i| i["url"].as_str()).map(String::from),
        duration_ms: item["duration_ms"].as_u64().unwrap_or(0) as u32,
        ..Now::default()
    })
}

fn now_ms() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_millis() as u64)
}

fn link(name: &serde_json::Value, uri: &serde_json::Value) -> Option<Link> {
    Some(Link { name: name.as_str()?.to_owned(), id: uri.as_str().map(str::to_owned) })
}

/// A `playback_state`: names and covers in the item's `decorations`.
fn now_playing(v: &serde_json::Value) -> Now {
    let d = &v["item"]["decorations"];
    let covers = d["visual_identity"]["cover"].as_array();
    let cover = |size: &str| covers.into_iter().flatten().find(|c| c["size"] == size).and_then(|c| c["url"].as_str()).map(String::from);
    let mut now = Now {
        uri: v["item"]["uri"].as_str().unwrap_or_default().to_owned(),
        name: d["identity"]["name"].as_str().unwrap_or_default().to_owned(),
        artists: d["creators"].as_array().into_iter().flatten().filter_map(|c| link(&c["entity"]["decorations"]["identity"]["name"], &c["entity"]["uri"])).collect(),
        album: link(&d["parent"]["entity"]["decorations"]["identity"]["name"], &d["parent"]["entity"]["uri"]),
        explicit: d["playback"]["content_ratings"].as_array().is_some_and(|r| r.iter().any(|r| r.to_string().to_lowercase().contains("explicit"))),
        // The biggest it gives: the full screen and the page's colours are drawn from it.
        cover: ["xlarge", "large", "medium", "small"].into_iter().find_map(cover).or_else(|| covers.and_then(|c| c.first()).and_then(|c| c["url"].as_str()).map(String::from)),
        duration_ms: d["playback"]["duration_ms"].as_u64().unwrap_or(0) as u32,
        playing: matches!(v["status"].as_str(), Some("playing" | "buffering")),
        shuffle: v["options"]["shuffle"].as_bool().unwrap_or(false),
        repeat: v["options"]["repeat"].as_str().unwrap_or("off").to_owned(),
        volume: v["volume"].as_u64().unwrap_or(100).min(100) as u32,
        ..Now::default()
    };
    now.synced(&v["position"]);
    now
}

static QUEUE: Mutex<Vec<Track>> = Mutex::new(Vec::new());

/// What plays next, in Spotify's order, on the Soloist or wherever it plays.
pub fn queue() -> Vec<Track> {
    QUEUE.lock().unwrap().clone()
}

/// An entry of `queue_changed`'s `upcoming`: the item itself, or under `item`.
/// A song coming up next; None for the far ones that come without a name.
fn queued(entry: &serde_json::Value) -> Option<Track> {
    let item = if entry["item"].is_null() { entry } else { &entry["item"] };
    Some(now_playing(&serde_json::json!({ "item": item })).track()).filter(|t| !t.id.is_empty() && !t.title.is_empty())
}

/// Sends commands to the Soloist's local API in order, each waiting for its answer,
/// one at a time in the whole app: a "shuffle" and a "play" in a row don't trip.
pub async fn call(cmds: &[serde_json::Value]) -> Result<(), String> {
    static SERIAL: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());
    let _guard = SERIAL.lock().await;
    let port = PORT.load(Relaxed);
    if port == 0 {
        return Err("the Soloist isn't open".into());
    }
    tokio::time::timeout(Duration::from_secs(5), async {
        let (mut ws, _) = tokio_tungstenite::connect_async(format!("ws://127.0.0.1:{port}")).await.map_err(|e| e.to_string())?;
        for body in cmds {
            ws.send(command(body.clone())).await.map_err(|e| e.to_string())?;
            loop {
                let Some(msg) = ws.next().await else { return Err("the Soloist closed the connection".to_owned()) };
                let Message::Text(text) = msg.map_err(|e| e.to_string())? else { continue };
                let Ok(v) = serde_json::from_str::<serde_json::Value>(&text) else { continue };
                match v["type"].as_str() {
                    Some("error") => return Err(format!("the Soloist refused {}: {}", body["command"], v["message"].as_str().unwrap_or_default())),
                    Some("command_result") if v["command"] == body["command"] => break,
                    _ => {}
                }
            }
        }
        let _ = ws.close(None).await;
        Ok(())
    })
    .await
    .map_err(|_| "the Soloist didn't answer in time".to_owned())?
}

/// Sends one command (`pause`, `play`, `skip_next`, …) without waiting on it.
pub fn send(backend: &crate::backend::Backend, body: serde_json::Value) {
    backend.spawn(async move {
        if let Err(e) = call(&[body]).await {
            log::warn!("soloist: {e}");
        }
    });
}

/// Puts the Soloist in a Windows job that dies with cyder: even a crash leaves no music playing.
#[cfg(windows)]
fn close_with_app(child: &tokio::process::Child) {
    use windows::Win32::Foundation::HANDLE;
    use windows::Win32::System::JobObjects::{
        AssignProcessToJobObject, CreateJobObjectW, JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE, JOBOBJECT_EXTENDED_LIMIT_INFORMATION, JobObjectExtendedLimitInformation,
        SetInformationJobObject,
    };
    // Never closed here: Windows closes it as cyder goes, and that closes the Soloist.
    static JOB: std::sync::OnceLock<Option<usize>> = std::sync::OnceLock::new();
    let job = JOB.get_or_init(|| {
        // SAFETY: a new unnamed job, set up from a zeroed struct with only the one limit on.
        unsafe {
            let job = CreateJobObjectW(None, None).ok()?;
            let mut info = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
            info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            SetInformationJobObject(job, JobObjectExtendedLimitInformation, std::ptr::from_ref(&info).cast(), size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>() as u32).ok()?;
            Some(job.0 as usize)
        }
    });
    let (Some(job), Some(process)) = (job, child.raw_handle()) else { return };
    // SAFETY: the handle is the live child's; the job is the one above.
    if unsafe { AssignProcessToJobObject(HANDLE(*job as _), HANDLE(process)) }.is_err() {
        log::warn!("soloist: not tied to cyder; it may stay open if cyder crashes");
    }
}

fn command(mut body: serde_json::Value) -> Message {
    body["type"] = "command".into();
    Message::Text(body.to_string().into())
}

#[cfg(test)]
mod tests {
    #[test]
    fn reads_version_and_build_date() {
        assert_eq!(super::parse_version("soloist 1.3.10.31 build 1765000000 (2025-12-06)\n"), Some(("1.3.10.31".into(), 1_765_000_000)));
        assert_eq!(super::parse_version("soloist 1.3 build nonsense"), None);
        assert_eq!(super::parse_version("something else"), None);
    }

    #[test]
    fn reads_what_plays_and_counts_on_from_its_position() {
        let v: serde_json::Value = serde_json::from_str(r#"{"type":"playback_state","is_active":true,"status":"playing",
            "position":{"position_ms":1000,"timestamp_ms":5000,"speed":1},
            "item":{"uri":"spotify:track:t","decorations":{"identity":{"name":"Song"},"playback":{"duration_ms":123000},
            "visual_identity":{"cover":[{"url":"s","size":"small"},{"url":"l","size":"large"}]},
            "creators":[{"entity":{"uri":"spotify:artist:a","decorations":{"identity":{"name":"A"}}}},{"entity":{"decorations":{"identity":{"name":"B"}}}}]}}}"#).unwrap();
        let now = super::now_playing(&v);
        assert_eq!((now.name.as_str(), now.cover.as_deref(), now.duration_ms), ("Song", Some("l"), 123000));
        assert_eq!(now.artists.iter().map(|a| (a.name.as_str(), a.id.as_deref())).collect::<Vec<_>>(), [("A", Some("spotify:artist:a")), ("B", None)]);
        assert!(now.playing);
        assert_eq!(now.position_at(5250), 1250);
        // Paused (speed 0), it stays.
        let paused = super::Now { speed: 0.0, ..now };
        assert_eq!(paused.position_at(9000), 1000);
    }

    #[test]
    fn reads_what_another_device_plays() {
        let v: serde_json::Value = serde_json::from_str(r#"{"is_playing":true,"progress_ms":1000,"shuffle_state":false,"repeat_state":"off","device":{"volume_percent":50},
            "item":{"uri":"spotify:track:x","name":"Song","duration_ms":200000,"artists":[{"name":"A","uri":"spotify:artist:a"}],"album":{"images":[{"url":"big"}]}}}"#).unwrap();
        let n = super::elsewhere(&v).unwrap();
        assert_eq!((n.name.as_str(), n.artists[0].id.as_deref(), n.cover.as_deref(), n.playing, n.elsewhere, n.volume), ("Song", Some("spotify:artist:a"), Some("big"), true, true, 50));
        assert!(n.position_ms() >= 1000);
        assert!(super::elsewhere(&serde_json::Value::Null).is_none());
    }

    #[test]
    fn reads_the_queue_named_or_not() {
        let named = super::queued(&serde_json::json!({"item": {"uri": "spotify:track:a", "decorations": {"identity": {"name": "A song"}}}})).unwrap();
        assert_eq!((named.id.as_str(), named.title.as_str()), ("spotify:track:a", "A song"));
        assert!(super::queued(&serde_json::json!("spotify:track:b")).is_none());
    }

    #[test]
    fn checks_key() {
        assert!(super::check_key("abc123").is_ok());
        assert!(super::check_key("abc 123").is_err());
        assert!(super::check_key("").is_err());
    }
}
