//! Spotify catalogue and library through librespot (metadata only: Soloist plays).

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{LazyLock, Mutex};
use std::time::{Duration, Instant};

use anyhow::{anyhow, bail};
use futures_util::{stream, StreamExt, TryStreamExt};
use librespot_core::{
    authentication::Credentials, cache::Cache, config::SessionConfig, Session, SpotifyId, SpotifyUri,
};
use librespot_protocol as proto;
use polyhrome_provider_spotify::{self as catalog, accept_language, artist_playlists as playlists_of, normalize_cover_url, home as home_shelves, search_all, CatalogItem, LibraryEntry, SearchAll, Shelf};
use proto::connect::{
    Capabilities, Cluster, ClusterUpdate, Device, DeviceInfo, MemberType, PutStateReason, PutStateRequest,
};
use proto::devices::DeviceType;
use proto::extended_metadata::{BatchedEntityRequest, EntityRequest, ExtensionQuery};
use proto::extension_kind::ExtensionKind;
use proto::playlist4_external::{op, Add, Delta, Item, ListChanges, Op, SelectedListContent};
use protobuf::Message;

use crate::api::core::{make_spotify_track, Track};
use crate::api::library::{LyricLine, SongLyrics};
use crate::api::spotify::{SpotifyDevice, SpotifyPlayback};

/// The address librespot's own program signs in with.
const REDIRECT_PORT: u16 = 5588;
const LOGIN_TIMEOUT: Duration = Duration::from_secs(300);
const CACHE_TTL: Duration = Duration::from_secs(180);
/// "Top 50 – Global", kept by Spotify.
const TOP_50: &str = "37i9dQZEVXbMDoHDwVN2tF";
/// A device's volume at 100%.
const MAX_VOLUME: f64 = 65535.0;
/// Id of the pseudo-playlist with the songs the user liked.
pub(crate) const LIKED: &str = "collection";

static DIR: Mutex<Option<PathBuf>> = Mutex::new(None);
static ACTIVE: AtomicBool = AtomicBool::new(false);
static SESSION: LazyLock<tokio::sync::Mutex<Option<Session>>> = LazyLock::new(Default::default);
static SEARCHES: LazyLock<Mutex<HashMap<String, (Instant, SearchAll)>>> = LazyLock::new(Default::default);
/// One search at a time, so the screens that ask for the same words share one request.
static SEARCHING: LazyLock<tokio::sync::Mutex<()>> = LazyLock::new(Default::default);
/// `source:id` of another service → the same song's Spotify id (`None`: not there).
/// The connection of `watch`, apart from `SESSION` because a session can listen only once.
static WATCHING: Mutex<Option<Session>> = Mutex::new(None);
static MATCHES: LazyLock<Mutex<HashMap<String, Option<String>>>> = LazyLock::new(Default::default);

/// Playlist id → the cover taken from its first song.
static COVERS: LazyLock<Mutex<HashMap<String, String>>> = LazyLock::new(Default::default);
static LIKES: Mutex<Option<(Instant, Vec<Track>)>> = Mutex::new(None);

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|p| p.into_inner())
}

/// Whether searches, artists and radios must come from Spotify only.
pub(crate) fn active() -> bool {
    ACTIVE.load(Ordering::Relaxed)
}

pub(crate) fn set_active(on: bool) {
    ACTIVE.store(on, Ordering::Relaxed);
}

/// Sets the language of the names Spotify writes itself.
pub(crate) fn set_english(on: bool) {
    polyhrome_provider_spotify::set_english(on);
    lock(&SEARCHES).clear();
}

fn cache() -> anyhow::Result<Cache> {
    let dir = lock(&DIR).clone().ok_or_else(|| anyhow!("Spotify: pasta não definida"))?;
    Ok(Cache::new(Some(dir), None, None, None)?)
}

/// Sets where the login is kept and returns the signed-in user, without connecting.
pub(crate) fn init(dir: String) -> Option<String> {
    *lock(&DIR) = Some(dir.into());
    cache().ok()?.credentials()?.username
}

async fn connect(creds: Credentials) -> anyhow::Result<Session> {
    let session = Session::new(SessionConfig::default(), Some(cache()?));
    tokio::time::timeout(Duration::from_secs(20), session.connect(creds, true))
        .await
        .map_err(|_| anyhow!("Spotify: tempo de conexão esgotado"))??;
    Ok(session)
}

pub(crate) async fn session() -> anyhow::Result<Session> {
    let mut slot = SESSION.lock().await;
    if let Some(s) = slot.as_ref().filter(|s| !s.is_invalid()) {
        return Ok(s.clone());
    }
    let creds = cache()?.credentials().ok_or_else(|| anyhow!("Spotify: entre na conta"))?;
    let s = connect(creds).await?;
    *slot = Some(s.clone());
    Ok(s)
}

/// Ends a login that still waits for the browser: librespot's listener has no timeout.
async fn cancel_pending_login() {
    use tokio::io::AsyncWriteExt;
    let addr = ("127.0.0.1", REDIRECT_PORT);
    if let Ok(Ok(mut s)) =
        tokio::time::timeout(Duration::from_secs(1), tokio::net::TcpStream::connect(addr)).await
    {
        let _ = s.write_all(b"GET /cancel HTTP/1.1\r\n\r\n").await;
        tokio::time::sleep(Duration::from_millis(300)).await;
    }
}

/// Signs in on Spotify's own page in the browser and returns the user name.
pub(crate) async fn login() -> anyhow::Result<String> {
    cancel_pending_login().await;
    let (tx, rx) = tokio::sync::oneshot::channel();
    // librespot's flow blocks, so it gets a thread outside the async runtime.
    std::thread::spawn(move || {
        let token = librespot_oauth::OAuthClientBuilder::new(
            &SessionConfig::default().client_id,
            &format!("http://127.0.0.1:{REDIRECT_PORT}/login"),
            vec!["streaming", "playlist-read", "playlist-read-private", "playlist-read-collaborative",
                 "user-library-read", "user-follow-read", "user-read-private"],
        )
        .open_in_browser()
        .with_custom_message("Waveform: login feito. Volte para o aplicativo.")
        .build()
        .and_then(|c| c.get_access_token());
        let _ = tx.send(token);
    });
    let token = match tokio::time::timeout(LOGIN_TIMEOUT, rx).await {
        Ok(r) => r??,
        Err(_) => {
            cancel_pending_login().await;
            bail!("Spotify: tempo de login esgotado");
        }
    };
    let s = connect(Credentials::with_access_token(token.access_token)).await?;
    let user = s.username();
    *SESSION.lock().await = Some(s);
    Ok(user)
}

pub(crate) async fn logout() {
    if let Some(s) = SESSION.lock().await.take() {
        s.shutdown();
    }
    if let Some(s) = lock(&WATCHING).take() {
        s.shutdown();
    }
    if let Some(dir) = lock(&DIR).as_ref() {
        let _ = std::fs::remove_file(dir.join("credentials.json"));
    }
    lock(&SEARCHES).clear();
    lock(&MATCHES).clear();
    *lock(&LIKES) = None;
}

/// What the account plays; `own` is this observer, which no list should show.
fn playback(c: &Cluster, own: &str) -> SpotifyPlayback {
    let mut devices: Vec<_> = c
        .device
        .iter()
        .filter(|(id, d)| id.as_str() != own && d.can_play && !d.capabilities.hidden && !d.is_offline)
        .map(|(id, d)| SpotifyDevice {
            id: id.clone(),
            name: d.name.clone(),
            kind: match d.device_type.enum_value_or_default() {
                DeviceType::COMPUTER | DeviceType::CHROMEBOOK => "computer",
                DeviceType::SMARTPHONE | DeviceType::TABLET | DeviceType::SMARTWATCH => "phone",
                DeviceType::TV | DeviceType::CAST_VIDEO | DeviceType::STB | DeviceType::GAME_CONSOLE => "tv",
                _ => "speaker",
            }
            .into(),
            active: *id == c.active_device_id,
            volume: (!d.capabilities.disable_volume).then(|| f64::from(d.volume) / MAX_VOLUME),
        })
        .collect();
    devices.sort_by(|a, b| (&a.name, &a.id).cmp(&(&b.name, &b.id)));
    let p = &c.player_state;
    let meta = |k: &str| p.track.metadata.get(k).cloned().unwrap_or_default();
    let playing = p.is_playing && !p.is_paused && devices.iter().any(|d| d.active);
    let since = if playing { (c.server_timestamp_ms - p.timestamp).max(0) } else { 0 };
    let position = p.position_as_of_timestamp + since;
    SpotifyPlayback {
        playing,
        devices,
        uri: p.track.uri.clone(),
        title: meta("title"),
        artist: meta("artist_name"),
        artwork: None,
        duration_sec: p.duration as f64 / 1000.0,
        shuffle: p.options.shuffling_context,
        repeat: p.options.repeating_context,
        repeat_one: p.options.repeating_track,
        position_sec: (if p.duration > 0 { position.min(p.duration) } else { position }) as f64 / 1000.0,
    }
}

/// Joins the account's devices as a hidden observer and reports what they play.
/// Ends when `report` returns false or the connection drops.
pub(crate) async fn watch(report: impl Fn(SpotifyPlayback) -> bool + Send + 'static) -> anyhow::Result<()> {
    let creds = cache()?.credentials().ok_or_else(|| anyhow!("Spotify: entre na conta"))?;
    let s = connect(creds).await?;
    if let Some(old) = lock(&WATCHING).replace(s.clone()) {
        old.shutdown();
    }
    let result = observe(&s, report).await;
    s.dealer().close().await;
    s.shutdown();
    result
}

async fn observe(s: &Session, report: impl Fn(SpotifyPlayback) -> bool) -> anyhow::Result<()> {
    let mut connections = s.dealer().listen_for("hm://pusher/v1/connections/", |m| {
        Ok(m.headers.get("Spotify-Connection-Id").cloned().unwrap_or_default())
    })?;
    let mut updates =
        s.dealer().listen_for("hm://connect-state/v1/cluster", librespot_core::dealer::protocol::Message::from_raw::<ClusterUpdate>)?;
    s.dealer().start().await?;
    let mut alive = tokio::time::interval(Duration::from_secs(5));
    let mut known: HashMap<String, Track> = HashMap::new();
    let mut last = None;
    loop {
        let cluster = tokio::select! {
            // The first one, and another after each reconnection.
            id = connections.next() => {
                s.set_connection_id(&id.ok_or_else(|| anyhow!("Spotify: conexão encerrada"))??);
                let bytes = s.spclient().put_connect_state_request(&observer(s)).await?;
                Cluster::parse_from_bytes(&bytes)?
            }
            update = updates.next() => {
                match update.ok_or_else(|| anyhow!("Spotify: conexão encerrada"))?.map(|u| u.cluster.into_option()) {
                    Ok(Some(c)) => c,
                    _ => continue,
                }
            }
            _ = alive.tick() => {
                if s.is_invalid() {
                    bail!("Spotify: conexão encerrada");
                }
                continue;
            }
        };
        let mut now = playback(&cluster, s.device_id());
        // The device may leave out the title, and names only the first artist.
        if now.devices.iter().any(|d| d.active) && now.uri.starts_with("spotify:track:") {
            if !known.contains_key(&now.uri) {
                if let Some(t) = tracks(s, vec![now.uri.clone()]).await.ok().and_then(|mut l| l.pop()) {
                    known.insert(now.uri.clone(), t);
                }
            }
            if let Some(t) = known.get(&now.uri).cloned() {
                (now.title, now.artist, now.artwork) = (t.title, t.artist, t.artwork);
                if now.duration_sec <= 0.0 {
                    now.duration_sec = t.duration_sec;
                }
            }
        }
        if last.as_ref() != Some(&now) {
            if !report(now.clone()) {
                return Ok(());
            }
            last = Some(now);
        }
    }
}

fn observer(s: &Session) -> PutStateRequest {
    PutStateRequest {
        member_type: MemberType::CONNECT_STATE.into(),
        put_state_reason: PutStateReason::NEW_DEVICE.into(),
        device: Some(Device {
            device_info: Some(DeviceInfo {
                device_id: s.device_id().into(),
                name: "Waveform".into(),
                client_id: s.client_id(),
                device_type: DeviceType::OBSERVER.into(),
                capabilities: Some(Capabilities {
                    hidden: true,
                    needs_full_player_state: true,
                    supports_gzip_pushes: true,
                    ..Default::default()
                })
                .into(),
                ..Default::default()
            })
            .into(),
            ..Default::default()
        })
        .into(),
        ..Default::default()
    }
}

pub(crate) async fn transfer(to: &str) -> anyhow::Result<()> {
    let s = session().await?;
    // The same id twice means "from whichever device is active".
    s.spclient().transfer(to, to, None).await?;
    Ok(())
}

/// Sends a playback command (`pause`, `resume`, `skip_next`, `skip_prev`, `seek_to` with
/// milliseconds, `set_shuffling_context`, `set_repeating_context` and `set_repeating_track`
/// with 0 or 1) to another device of the account.
pub(crate) async fn control(to: &str, command: &str, value: Option<i64>) -> anyhow::Result<()> {
    let mut c = serde_json::json!({"endpoint": command});
    if let Some(v) = value {
        // `set_shuffling_context` and the like are switches.
        c["value"] = if command.starts_with("set_") { (v != 0).into() } else { v.into() };
    }
    let body = serde_json::json!({"command": c});
    send_to(to, reqwest::Method::POST, "player/command", body).await
}

pub(crate) async fn set_volume(to: &str, volume: f64) -> anyhow::Result<()> {
    let body = serde_json::json!({"volume": (volume.clamp(0.0, 1.0) * MAX_VOLUME).round() as u32});
    send_to(to, reqwest::Method::PUT, "connect/volume", body).await
}

async fn send_to(to: &str, method: reqwest::Method, what: &str, body: serde_json::Value) -> anyhow::Result<()> {
    // Spotify takes commands only from a device it knows: the observer.
    let s = lock(&WATCHING).clone().ok_or_else(|| anyhow!("Spotify: sem conexão"))?;
    let path = format!("/connect-state/v1/{what}/from/{}/to/{to}", s.device_id());
    s.spclient().request(&method, &path, None, Some(body.to_string().as_bytes())).await?;
    Ok(())
}

async fn web_tokens(s: &Session) -> anyhow::Result<(String, String)> {
    Ok((s.login5().auth_token().await?.access_token, s.spclient().client_token().await?))
}

/// The rows Spotify recommends to the user.
pub(crate) async fn home(time_zone: &str) -> anyhow::Result<Vec<Shelf>> {
    let (token, client_token) = web_tokens(&session().await?).await?;
    Ok(home_shelves(Some((&token, &client_token)), time_zone).await?)
}

pub(crate) async fn search(query: &str) -> anyhow::Result<SearchAll> {
    let key = query.trim().to_lowercase();
    let cached = || lock(&SEARCHES).get(&key).filter(|(at, _)| at.elapsed() < CACHE_TTL).map(|(_, s)| s.clone());
    if let Some(hit) = cached() {
        return Ok(hit);
    }
    let _one = SEARCHING.lock().await;
    if let Some(hit) = cached() {
        return Ok(hit);
    }
    let s = session().await?;
    let (token, client_token) = web_tokens(&s).await?;
    let found = match search_all(Some((&token, &client_token)), query).await {
        Ok(f) => f,
        // The search query is a private one that Spotify may retire; librespot's own
        // search still gives the songs.
        Err(_) => SearchAll {
            tracks: {
                let words = query.split_whitespace().collect::<Vec<_>>().join("+");
                let uris = context_uris(&s, &format!("spotify:search:{words}")).await?;
                candidates(&tracks(&s, uris).await?)
            },
            ..Default::default()
        },
    };
    let mut cache = lock(&SEARCHES);
    cache.retain(|_, (at, _)| at.elapsed() < CACHE_TTL);
    cache.insert(key, (Instant::now(), found.clone()));
    Ok(found)
}

fn candidates(tracks: &[Track]) -> Vec<polyhrome_shared::SearchCandidate> {
    tracks
        .iter()
        .map(|t| polyhrome_shared::SearchCandidate {
            external_id: t.id.clone(),
            provider_id: "spotify".into(),
            title: t.title.clone(),
            artist: Some(t.artist.clone()),
            duration_sec: Some(t.duration_sec),
            channel_or_uploader: None,
            is_live: false,
            thumbnail_url: t.artwork.clone(),
            bitrate_kbps: None,
            codec: None,
            description: None,
        })
        .collect()
}

fn image_url(hex: String) -> String {
    normalize_cover_url(&format!("https://i.scdn.co/image/{hex}"))
}

fn cover(images: &[proto::metadata::Image]) -> Option<String> {
    let id = images.iter().max_by_key(|i| i.width())?.file_id();
    Some(image_url(id.iter().map(|b| format!("{b:02x}")).collect()))
}

fn names(artists: &[proto::metadata::Artist]) -> String {
    artists.iter().map(|a| a.name()).collect::<Vec<_>>().join(", ")
}

/// Metadata of many tracks or albums at once, in the order asked, without the missing ones.
async fn batch<M: Message>(s: &Session, kind: ExtensionKind, uris: &[String]) -> anyhow::Result<Vec<(String, M)>> {
    let pages: Vec<HashMap<String, M>> = stream::iter(uris.chunks(200).map(<[String]>::to_vec))
        .map(|chunk| async move {
            let request = BatchedEntityRequest {
                entity_request: chunk
                    .into_iter()
                    .map(|entity_uri| EntityRequest {
                        entity_uri,
                        query: vec![ExtensionQuery { extension_kind: kind.into(), ..Default::default() }],
                        ..Default::default()
                    })
                    .collect(),
                ..Default::default()
            };
            let res = s.spclient().get_extended_metadata(request).await?;
            anyhow::Ok(
                res.extended_metadata
                    .into_iter()
                    .flat_map(|a| a.extension_data)
                    .filter_map(|mut d| {
                        let m = M::parse_from_bytes(&d.extension_data.take()?.value).ok()?;
                        Some((d.entity_uri, m))
                    })
                    .collect(),
            )
        })
        .buffered(4)
        .try_collect()
        .await?;
    let mut found: HashMap<String, M> = pages.into_iter().flatten().collect();
    Ok(uris.iter().filter_map(|u| found.remove_entry(u)).collect())
}

async fn tracks(s: &Session, mut uris: Vec<String>) -> anyhow::Result<Vec<Track>> {
    let mut seen = HashSet::new();
    uris.retain(|u| u.starts_with("spotify:track:") && seen.insert(u.clone()));
    let found = batch::<proto::metadata::Track>(s, ExtensionKind::TRACK_V4, &uris).await?;
    Ok(found
        .into_iter()
        .filter(|(_, t)| !t.name().is_empty())
        .map(|(uri, t)| {
            make_spotify_track(
                uri.trim_start_matches("spotify:track:").to_string(),
                t.name().to_string(),
                names(&t.artist),
                cover(&t.album.cover_group.image),
                f64::from(t.duration()) / 1000.0,
            )
        })
        .collect())
}

fn album_item(id: String, a: &proto::metadata::Album) -> CatalogItem {
    use proto::metadata::album::Type;
    CatalogItem {
        id,
        kind: match a.type_() {
            Type::SINGLE => "single",
            Type::EP => "ep",
            _ => "album",
        }
        .into(),
        name: a.name().into(),
        by: names(&a.artist),
        artwork: cover(&a.cover_group.image),
        year: a.date.as_ref().map(|d| d.year()),
        can_edit: false,
    }
}

fn uri(kind: &str, gid: &[u8]) -> Option<String> {
    Some(format!("spotify:{kind}:{}", SpotifyId::from_raw(gid).ok()?.to_base62()))
}

async fn album(s: &Session, id: &str) -> anyhow::Result<(CatalogItem, Vec<Track>)> {
    let bytes = s.spclient().get_album_metadata(&SpotifyUri::from_uri(&format!("spotify:album:{id}"))?).await?;
    let a = proto::metadata::Album::parse_from_bytes(&bytes)?;
    let uris = a.disc.iter().flat_map(|d| &d.track).filter_map(|t| uri("track", t.gid())).collect();
    Ok((album_item(id.into(), &a), tracks(s, uris).await?))
}

/// Every track URI of a context: liked songs, a search.
async fn context_uris(s: &Session, context: &str) -> anyhow::Result<Vec<String>> {
    let mut uris = Vec::new();
    let mut next = Vec::new();
    for page in s.spclient().get_context(context).await?.pages {
        uris.extend(page.tracks.iter().map(|t| t.uri().to_string()));
        next.extend(page.next_page_url.filter(|u| !u.is_empty()));
    }
    let mut seen = HashSet::new();
    while let Some(url) = next.pop().filter(|u| seen.insert(u.clone())) {
        let page: serde_json::Value = serde_json::from_slice(&s.spclient().get_next_page(&url).await?)?;
        uris.extend(
            page["tracks"].as_array().into_iter().flatten().filter_map(|t| Some(t["uri"].as_str()?.to_string())),
        );
        next.extend(page["next_page_url"].as_str().filter(|u| !u.is_empty()).map(String::from));
    }
    Ok(uris)
}

fn playlist_item(id: &str, a: &proto::playlist4_external::ListAttributes, owner: &str) -> CatalogItem {
    let artwork = a
        .picture_size
        .iter()
        .find(|p| p.target_name() == "large")
        .or(a.picture_size.last())
        .map(|p| normalize_cover_url(p.url()))
        .or_else(|| {
            let hex: String = a.picture().iter().map(|b| format!("{b:02x}")).collect();
            (!hex.is_empty()).then(|| image_url(hex))
        });
    CatalogItem {
        id: id.into(),
        kind: "playlist".into(),
        name: a.name().into(),
        by: owner.into(),
        artwork,
        year: None,
        can_edit: false,
    }
}

/// A list with its names in the app's language, which librespot's own calls do not ask for.
async fn list_content(s: &Session, path: &str) -> anyhow::Result<SelectedListContent> {
    use reqwest::header::{HeaderMap, HeaderValue, ACCEPT_LANGUAGE};
    let headers = HeaderMap::from_iter([(ACCEPT_LANGUAGE, HeaderValue::from_static(accept_language()))]);
    let bytes =
        s.spclient().request(&reqwest::Method::GET, &format!("/playlist/v2/{path}"), Some(headers), None).await?;
    Ok(SelectedListContent::parse_from_bytes(&bytes)?)
}

/// Part of the user's own list of playlists, starting at `from`.
pub(crate) async fn rootlist(s: &Session, from: usize) -> anyhow::Result<SelectedListContent> {
    let user = s.username();
    let decorate = "revision,attributes,length,owner,capabilities,status_code";
    list_content(s, &format!("user/{user}/rootlist?decorate={decorate}&from={from}&length=120")).await
}

async fn playlist(s: &Session, id: &str) -> anyhow::Result<(CatalogItem, Vec<Track>)> {
    let list = list_content(s, &format!("playlist/{}", SpotifyId::from_base62(id)?.to_base62())).await?;
    let uris = list.contents.items.iter().map(|i| i.uri().to_string()).collect();
    let found = tracks(s, uris).await?;
    let mut item = playlist_item(id, &list.attributes, list.owner_username());
    if item.artwork.is_none() {
        item.artwork = found.iter().find_map(|t| t.artwork.clone());
    }
    Ok((item, found))
}

/// An album or a playlist with its tracks.
pub(crate) async fn open(kind: &str, id: &str) -> anyhow::Result<(CatalogItem, Vec<Track>)> {
    let s = session().await?;
    if id == LIKED {
        let uris = context_uris(&s, &format!("spotify:user:{}:collection", s.username())).await?;
        return Ok((liked_item(), tracks(&s, uris).await?));
    }
    if kind == "playlist" {
        playlist(&s, id).await
    } else {
        album(&s, id).await
    }
}

fn liked_item() -> CatalogItem {
    CatalogItem {
        id: LIKED.into(),
        kind: "playlist".into(),
        name: String::new(),
        by: String::new(),
        artwork: None,
        year: None,
        can_edit: false,
    }
}

/// The user's liked songs, then all they saved, in the order Spotify shows it.
pub(crate) async fn library() -> anyhow::Result<Vec<LibraryEntry>> {
    let s = session().await?;
    let (token, client_token) = web_tokens(&s).await?;
    let mut out = vec![LibraryEntry { item: liked_item(), folder: String::new(), own: false }];
    out.extend(catalog::library(Some((&token, &client_token)), &s.username()).await?);
    add_covers(&s, &mut out).await;
    Ok(out)
}

/// Saves albums, artists, shows or playlists (by address) in the library, or takes them out.
/// Taking out a playlist of the user's own deletes it.
pub(crate) async fn set_saved(uris: &[String], saved: bool) -> anyhow::Result<()> {
    let (playlists, others): (Vec<_>, Vec<_>) =
        uris.iter().cloned().partition(|u| u.starts_with("spotify:playlist:"));
    if !playlists.is_empty() {
        crate::spotify_account::save_playlists(&playlists, saved).await?;
    }
    if !others.is_empty() {
        let (token, client_token) = web_tokens(&session().await?).await?;
        catalog::set_saved(Some((&token, &client_token)), &others, saved).await?;
    }
    Ok(())
}

/// Runs one of the catalogue's signed-in calls.
macro_rules! signed_in {
    ($call:ident $(, $arg:expr)*) => {{
        let (token, client_token) = web_tokens(&session().await?).await?;
        Ok(catalog::$call(Some((&token, &client_token)) $(, $arg)*).await?)
    }};
}

pub(crate) async fn browse(uri: Option<&str>) -> anyhow::Result<catalog::BrowsePage> {
    signed_in!(browse, uri)
}

pub(crate) async fn show(id: &str) -> anyhow::Result<catalog::Show> {
    signed_in!(show, id)
}

pub(crate) async fn episodes(show: &str, audiobook: bool, offset: usize) -> anyhow::Result<(Vec<catalog::Episode>, usize)> {
    signed_in!(episodes, show, audiobook, offset)
}

pub(crate) async fn credits(track: &str) -> anyhow::Result<(Vec<catalog::Credit>, Vec<String>)> {
    signed_in!(credits, track)
}

pub(crate) async fn concerts(artist: &str) -> anyhow::Result<Vec<catalog::Concert>> {
    let id = artist_id(artist).await?.id;
    signed_in!(concerts, &id)
}

/// Playlists without a picture of their own get the cover of their first song.
async fn add_covers(s: &Session, list: &mut [LibraryEntry]) {
    let known = lock(&COVERS).clone();
    let missing: Vec<String> = list
        .iter()
        .map(|e| &e.item)
        .filter(|p| p.kind == "playlist" && p.artwork.is_none() && p.id != LIKED && !known.contains_key(&p.id))
        .map(|p| p.id.clone())
        .collect();
    let first_song = |id: String| async move {
        let bytes = s.spclient().get_playlist(&SpotifyId::from_base62(&id).ok()?).await.ok()?;
        let list = SelectedListContent::parse_from_bytes(&bytes).ok()?;
        let uri = list.contents.items.iter().map(|i| i.uri()).find(|u| u.starts_with("spotify:track:"))?.to_string();
        Some((id, uri))
    };
    let firsts: Vec<(String, String)> =
        stream::iter(missing).map(first_song).buffered(8).filter_map(|f| async move { f }).collect().await;
    // Without them the playlists still show, only with the plain icon.
    let songs = tracks(s, firsts.iter().map(|(_, uri)| uri.clone()).collect()).await.unwrap_or_default();
    let art: HashMap<String, String> =
        songs.into_iter().filter_map(|t| Some((format!("spotify:track:{}", t.id), t.artwork?))).collect();
    let mut covers = lock(&COVERS);
    covers.extend(firsts.into_iter().filter_map(|(id, uri)| Some((id, art.get(&uri)?.clone()))));
    for p in list.iter_mut().map(|e| &mut e.item).filter(|p| p.artwork.is_none()) {
        p.artwork = covers.get(&p.id).cloned();
    }
}

/// The user's liked songs, kept for a while: they seed every wave.
pub(crate) async fn liked() -> anyhow::Result<Vec<Track>> {
    if let Some((_, l)) = lock(&LIKES).as_ref().filter(|(at, _)| at.elapsed() < CACHE_TTL) {
        return Ok(l.clone());
    }
    let list = open("playlist", LIKED).await?.1;
    *lock(&LIKES) = Some((Instant::now(), list.clone()));
    Ok(list)
}

/// Ids of the user's liked songs.
pub(crate) async fn liked_ids() -> anyhow::Result<Vec<String>> {
    let s = session().await?;
    let uris = context_uris(&s, &format!("spotify:user:{}:collection", s.username())).await?;
    Ok(uris.iter().filter_map(|u| u.strip_prefix("spotify:track:")).map(str::to_string).collect())
}

/// Adds songs to the liked ones of the account, or takes them out.
pub(crate) async fn set_liked(ids: &[String], liked: bool) -> anyhow::Result<()> {
    use reqwest::header::{HeaderMap, HeaderValue, ACCEPT, CONTENT_TYPE};
    const TYPE: HeaderValue = HeaderValue::from_static("application/vnd.collection-v2.spotify.proto");
    anyhow::ensure!(ids.iter().all(|id| SpotifyId::from_base62(id).is_ok()), "Spotify: faixa inválida");
    let s = session().await?;
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_secs();
    for ids in ids.chunks(100) {
        let body = like_request(&s.username(), ids, liked, now)?;
        let headers = HeaderMap::from_iter([(CONTENT_TYPE, TYPE), (ACCEPT, TYPE)]);
        s.spclient().request(&reqwest::Method::POST, "/collection/v2/write", Some(headers), Some(&body)).await?;
    }
    *lock(&LIKES) = None;
    Ok(())
}

/// Puts songs at the end of a playlist, except those already in it; returns how many went in.
pub(crate) async fn add_to_playlist(id: &str, tracks: &[String]) -> anyhow::Result<usize> {
    anyhow::ensure!(tracks.iter().all(|id| SpotifyId::from_base62(id).is_ok()), "Spotify: faixa inválida");
    let s = session().await?;
    let bytes = s.spclient().get_playlist(&SpotifyId::from_base62(id)?).await?;
    let list = SelectedListContent::parse_from_bytes(&bytes)?;
    let uris = missing_uris(&list, tracks);
    if !uris.is_empty() {
        change_playlist(&s, id, &add_request(&list, &uris)).await?;
    }
    Ok(uris.len())
}

async fn change_playlist(s: &Session, id: &str, changes: &ListChanges) -> anyhow::Result<()> {
    let path = format!("/playlist/v2/playlist/{id}/changes");
    s.spclient().request_with_protobuf(&reqwest::Method::POST, &path, None, changes).await?;
    Ok(())
}

fn missing_uris(list: &SelectedListContent, tracks: &[String]) -> Vec<String> {
    let mut seen: HashSet<String> = list.contents.items.iter().map(|i| i.uri().to_string()).collect();
    tracks.iter().map(|id| format!("spotify:track:{id}")).filter(|u| seen.insert(u.clone())).collect()
}

fn add_request(list: &SelectedListContent, uris: &[String]) -> ListChanges {
    let items = uris.iter().map(|u| Item { uri: Some(u.clone()), ..Default::default() }).collect();
    let add = Op {
        kind: Some(op::Kind::ADD.into()),
        add: Some(Add { items, add_last: Some(true), ..Default::default() }).into(),
        ..Default::default()
    };
    ListChanges {
        base_revision: list.revision.clone(),
        deltas: vec![Delta { base_version: list.revision.clone(), ops: vec![add], ..Default::default() }],
        ..Default::default()
    }
}

/// `collection2v2.proto`'s WriteRequest, which librespot does not compile.
fn like_request(user: &str, ids: &[String], liked: bool, now: u64) -> anyhow::Result<Vec<u8>> {
    let mut out = Vec::new();
    {
        let mut w = protobuf::CodedOutputStream::vec(&mut out);
        w.write_string(1, user)?;
        w.write_string(2, "collection")?;
        for id in ids {
            let mut item = Vec::new();
            {
                let mut i = protobuf::CodedOutputStream::vec(&mut item);
                i.write_string(1, &format!("spotify:track:{id}"))?;
                if liked {
                    i.write_int32(2, i32::try_from(now)?)?;
                } else {
                    i.write_bool(3, true)?;
                }
                i.flush()?;
            }
            w.write_bytes(3, &item)?;
        }
        w.flush()?;
    }
    Ok(out)
}

async fn artist_id(name: &str) -> anyhow::Result<CatalogItem> {
    // A track names all its artists; the page is about the first one.
    let first = name.split(", ").next().unwrap_or(name);
    for wanted in [name, first] {
        let found = search(wanted).await?.artists;
        if let Some(a) = found.iter().find(|a| a.name.to_lowercase() == wanted.trim().to_lowercase()) {
            return Ok(a.clone());
        }
    }
    search(first).await?.artists.into_iter().next().ok_or_else(|| anyhow!("Spotify: artista não encontrado"))
}

async fn artist_proto(s: &Session, id: &str) -> anyhow::Result<proto::metadata::Artist> {
    let uri = SpotifyUri::from_uri(&format!("spotify:artist:{id}"))?;
    Ok(proto::metadata::Artist::parse_from_bytes(&s.spclient().get_artist_metadata(&uri).await?)?)
}

/// The artist with their most played songs in the user's country.
pub(crate) async fn artist(name: &str) -> anyhow::Result<(CatalogItem, Vec<Track>)> {
    let item = artist_id(name).await?;
    let s = session().await?;
    let a = artist_proto(&s, &item.id).await?;
    let country = s.country();
    let top = a.top_track.iter().find(|t| t.country() == country).or(a.top_track.first());
    let uris: Vec<String> =
        top.map(|t| t.track.iter().filter_map(|t| uri("track", t.gid())).collect()).unwrap_or_default();
    let mut found = tracks(&s, uris).await?;
    if found.is_empty() {
        // Spotify leaves the top list out for many artists; the search ranks by plays too.
        let by = item.name.to_lowercase();
        found = search(&item.name).await?.tracks.into_iter().map(crate::api::core::to_track).collect();
        found.retain(|t| t.artist.to_lowercase().contains(&by));
    }
    Ok((item, found))
}

/// The artist's albums, then EPs and singles, newest first as Spotify orders them.
pub(crate) async fn artist_albums(name: &str) -> anyhow::Result<Vec<CatalogItem>> {
    let id = artist_id(name).await?.id;
    let s = session().await?;
    let a = artist_proto(&s, &id).await?;
    let uris: Vec<String> = a
        .album_group
        .iter()
        .chain(&a.single_group)
        // A group holds re-releases of one record; the first is the current one.
        .filter_map(|g| uri("album", g.album.first()?.gid()))
        .take(100)
        .collect();
    let found = batch::<proto::metadata::Album>(&s, ExtensionKind::ALBUM_V4, &uris).await?;
    Ok(found.iter().map(|(u, a)| album_item(u.trim_start_matches("spotify:album:").into(), a)).collect())
}

/// The playlists Spotify shows on the artist's page.
pub(crate) async fn artist_playlists(name: &str) -> anyhow::Result<Vec<CatalogItem>> {
    let id = artist_id(name).await?.id;
    let (token, client_token) = web_tokens(&session().await?).await?;
    let mut found = playlists_of(Some((&token, &client_token)), &id).await?;
    if accept_language() == "en" {
        // This query names the artist's radio in the account's language, whatever is asked.
        for p in &mut found {
            if let Some(artist) = p.name.strip_prefix("Rádio de ").filter(|_| p.by == "Spotify") {
                p.name = format!("{artist} Radio");
            }
        }
    }
    Ok(found)
}

/// Spotify's radio of a track.
pub(crate) async fn radio(id: &str) -> anyhow::Result<Vec<Track>> {
    let s = session().await?;
    let seed = SpotifyUri::from_uri(&format!("spotify:track:{id}"))?;
    let v: serde_json::Value = serde_json::from_slice(&s.spclient().get_radio_for_track(&seed).await?)?;
    let list = v["mediaItems"][0]["uri"]
        .as_str()
        .and_then(|u| u.strip_prefix("spotify:playlist:"))
        .ok_or_else(|| anyhow!("Spotify: sem rádio para esta faixa"))?;
    let mut found = playlist(&s, list).await?.1;
    found.retain(|t| t.id != id);
    Ok(found)
}

pub(crate) async fn trending() -> anyhow::Result<Vec<Track>> {
    Ok(playlist(&session().await?, TOP_50).await?.1)
}

async fn track_proto(s: &Session, id: &str) -> anyhow::Result<proto::metadata::Track> {
    let bytes = s.spclient().get_track_metadata(&SpotifyUri::from_uri(&format!("spotify:track:{id}"))?).await?;
    Ok(proto::metadata::Track::parse_from_bytes(&bytes)?)
}

pub(crate) async fn isrc(id: &str) -> anyhow::Result<Option<String>> {
    let t = track_proto(&session().await?, id).await?;
    Ok(t.external_id.iter().find(|e| e.type_().eq_ignore_ascii_case("isrc")).map(|e| e.id().to_string()))
}

pub(crate) async fn lyrics(id: &str) -> anyhow::Result<SongLyrics> {
    let body = session().await?.spclient().get_lyrics(&SpotifyId::from_base62(id)?).await?;
    Ok(parse_lyrics(&serde_json::from_slice(&body)?))
}

/// "♪" marks a stretch without voice.
fn parse_lyrics(v: &serde_json::Value) -> SongLyrics {
    let l = &v["lyrics"];
    let lines: Vec<LyricLine> = l["lines"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|x| {
            Some(LyricLine {
                time_sec: x["startTimeMs"].as_str()?.parse::<f64>().ok()? / 1000.0,
                text: x["words"].as_str()?.replace('♪', "").trim().to_string(),
            })
        })
        .collect();
    let plain = lines.iter().map(|l| l.text.as_str()).filter(|t| !t.is_empty()).collect::<Vec<_>>().join("\n");
    let synced = if l["syncType"] == "LINE_SYNCED" && !plain.is_empty() { lines } else { Vec::new() };
    SongLyrics { plain, synced, instrumental: false }
}

/// The album a track belongs to.
pub(crate) async fn track_album(id: &str) -> anyhow::Result<(CatalogItem, Vec<Track>)> {
    let s = session().await?;
    let t = track_proto(&s, id).await?;
    let album_id = SpotifyId::from_raw(t.album.gid())?.to_base62();
    album(&s, &album_id).await
}

/// The Spotify id of a song from any service. `None` when it is clearly not there.
pub(crate) async fn match_id(key: &str, title: &str, artist: &str, duration_sec: f64) -> anyhow::Result<Option<String>> {
    if let Some(hit) = lock(&MATCHES).get(key) {
        return Ok(hit.clone());
    }
    let found = search(&format!("{title} {artist}")).await?.tracks;
    let found = found.into_iter().map(crate::api::core::to_track).collect();
    let best = crate::api::import::ranked_scored(found, title, artist, duration_sec).into_iter().next();
    let id = best.map(|(_, t)| t.id);
    let mut cache = lock(&MATCHES);
    if cache.len() >= 4000 {
        cache.clear();
    }
    cache.insert(key.to_string(), id.clone());
    Ok(id)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_spotify_lyrics() {
        let mut v = serde_json::json!({"lyrics": {"syncType": "LINE_SYNCED", "lines": [
            {"startTimeMs": "1000", "words": "oi"}, {"startTimeMs": "2500", "words": "♪"}, {"startTimeMs": "x", "words": "ruim"}]}});
        let l = parse_lyrics(&v);
        let lines: Vec<_> = l.synced.iter().map(|l| (l.time_sec, l.text.as_str())).collect();
        assert_eq!((l.plain.as_str(), lines), ("oi", vec![(1.0, "oi"), (2.5, "")]));
        v["lyrics"]["syncType"] = "UNSYNCED".into();
        assert!(parse_lyrics(&v).synced.is_empty());
        assert_eq!(parse_lyrics(&serde_json::json!({})).plain, "");
    }

    #[test]
    fn like_request_follows_the_proto() {
        let id = ["3AJwUDP919kvQ9QcozQPxg".to_string()];
        let uri = b"\x0a\x24spotify:track:3AJwUDP919kvQ9QcozQPxg";
        let head = b"\x0a\x01u\x12\x0acollection\x1a";
        let like = [&head[..], &[uri.len() as u8 + 3], uri, b"\x10\xac\x02"].concat();
        assert_eq!(like_request("u", &id, true, 300).unwrap(), like);
        let unlike = [&head[..], &[uri.len() as u8 + 2], uri, b"\x18\x01"].concat();
        assert_eq!(like_request("u", &id, false, 300).unwrap(), unlike);
    }

    #[test]
    fn adds_only_the_songs_a_playlist_lacks() {
        let mut list = SelectedListContent { revision: Some(vec![7]), ..Default::default() };
        list.contents.mut_or_insert_default().items =
            vec![Item { uri: Some("spotify:track:a".into()), ..Default::default() }];
        let uris = missing_uris(&list, &["a", "b", "b"].map(String::from));
        assert_eq!(uris, ["spotify:track:b"]);
        let sent = ListChanges::parse_from_bytes(&add_request(&list, &uris).write_to_bytes().unwrap()).unwrap();
        assert_eq!(sent.base_revision(), [7]);
        let op = &sent.deltas[0].ops[0];
        assert_eq!((op.kind(), op.add.add_last(), op.add.items[0].uri()), (op::Kind::ADD, true, "spotify:track:b"));
    }

    /// Asks Spotify to change a playlist of the account by nothing, and one of
    /// Spotify's own, which it must refuse. No song is added.
    #[test]
    #[ignore = "network and login"]
    fn live_playlist_change_is_accepted() {
        crate::api::core::RT.block_on(async {
            init(std::env::var("POLY_SPOTIFY_DIR").unwrap());
            let all = library().await.unwrap();
            let mine: Vec<_> = all.iter().map(|e| &e.item).filter(|p| p.can_edit).collect();
            println!("editable {} of {}", mine.len(), all.len());
            let s = session().await.unwrap();
            let read = |id: String| {
                let s = s.clone();
                async move {
                    let bytes = s.spclient().get_playlist(&SpotifyId::from_base62(&id).unwrap()).await.unwrap();
                    SelectedListContent::parse_from_bytes(&bytes).unwrap()
                }
            };
            let id = &mine[0].id;
            let before = read(id.clone()).await;
            let mut nothing = add_request(&before, &[]);
            nothing.deltas[0].ops.clear();
            println!("own, no change: {:?}", change_playlist(&s, id, &nothing).await);
            let after = read(id.clone()).await;
            assert_eq!(before.length(), after.length());
            let top = read(TOP_50.into()).await;
            let mut nothing = add_request(&top, &[]);
            nothing.deltas[0].ops.clear();
            println!("Spotify's: {:?}", change_playlist(&s, TOP_50, &nothing).await);
        });
    }

    #[test]
    fn playback_names_the_active_device_and_hides_the_observer() {
        let info = |name: &str, hidden| DeviceInfo {
            name: name.into(),
            can_play: true,
            device_type: DeviceType::SMARTPHONE.into(),
            capabilities: Some(Capabilities { hidden, ..Default::default() }).into(),
            ..Default::default()
        };
        let mut c = Cluster { active_device_id: "p".into(), ..Default::default() };
        c.device.insert("p".into(), info("Celular", false));
        c.device.insert("me".into(), info("Waveform", false));
        c.device.insert("h".into(), info("Outro", true));
        let state = c.player_state.mut_or_insert_default();
        state.is_playing = true;
        state.track.mut_or_insert_default().metadata.insert("title".into(), "Yellow".into());
        (state.timestamp, state.position_as_of_timestamp, state.duration) = (1_000, 30_000, 200_000);
        c.server_timestamp_ms = 6_000;
        let p = playback(&c, "me");
        assert_eq!((p.playing, p.title.as_str()), (true, "Yellow"));
        assert_eq!((p.position_sec, p.duration_sec), (35.0, 200.0));
        assert_eq!(
            p.devices,
            [SpotifyDevice { id: "p".into(), name: "Celular".into(), kind: "phone".into(), active: true, volume: Some(0.0) }]
        );
        // Spotify keeps `is_playing` on while paused.
        c.player_state.mut_or_insert_default().is_paused = true;
        let p = playback(&c, "me");
        assert_eq!((p.playing, p.position_sec), (false, 30.0));
        assert!(!playback(&Cluster::new(), "me").playing);
    }

    /// Prints the account's devices for `POLY_WATCH_SECS` seconds; only reads.
    #[test]
    #[ignore = "network and login"]
    fn live_watch() {
        crate::api::core::RT.block_on(async {
            init(std::env::var("POLY_SPOTIFY_DIR").unwrap());
            let secs = std::env::var("POLY_WATCH_SECS").ok().and_then(|s| s.parse().ok()).unwrap_or(20);
            let seen = std::sync::Arc::new(AtomicBool::new(false));
            let flag = seen.clone();
            let end = tokio::time::timeout(
                Duration::from_secs(secs),
                watch(move |p| {
                    println!("{p:?}");
                    flag.store(true, Ordering::Relaxed);
                    true
                }),
            )
            .await;
            println!("{end:?}");
            assert!(seen.load(Ordering::Relaxed));
        });
    }

    /// Repeats to a device the state it already has, so nothing is heard.
    #[test]
    #[ignore = "network and login; needs a device online"]
    fn live_control() {
        crate::api::core::RT.block_on(async {
            init(std::env::var("POLY_SPOTIFY_DIR").unwrap());
            let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
            tokio::spawn(watch(move |p| tx.send(p).is_ok()));
            let first = async {
                loop {
                    let p = rx.recv().await.unwrap();
                    if let Some(d) = p.devices.iter().find(|d| d.active).or(p.devices.first()).cloned() {
                        return (p, d);
                    }
                }
            };
            let (p, d) = tokio::time::timeout(Duration::from_secs(25), first).await.expect("no device");
            println!("{p:?}");
            // Only this one is accepted in every state: a second "pause" is a 403.
            control(&d.id, "seek_to", Some((p.position_sec * 1000.0) as i64)).await.unwrap();
            if let Some(v) = d.volume {
                set_volume(&d.id, v).await.unwrap();
            }
        });
    }

    #[test]
    #[ignore = "network and login"]
    fn live_language() {
        crate::api::core::RT.block_on(async {
            init(std::env::var("POLY_SPOTIFY_DIR").unwrap());
            let mut seen = Vec::new();
            for english in [false, true] {
                set_english(english);
                let home = home("America/Sao_Paulo").await.unwrap();
                println!("{:?}", home.iter().map(|s| &s.title).collect::<Vec<_>>());
                println!("{:?}", home.iter().flat_map(|s| &s.items).map(|i| &i.name).take(16).collect::<Vec<_>>());
                let artist = artist_playlists("Djavan").await.unwrap();
                println!("{:?}", artist.iter().map(|i| &i.name).take(3).collect::<Vec<_>>());
                seen.push((home, library().await.unwrap().into_iter().map(|e| e.item).collect::<Vec<_>>()));
            }
            let changed: Vec<_> = seen[0].1.iter().zip(&seen[1].1).filter(|(a, b)| a.name != b.name).collect();
            println!("in the library: {:?}", changed.iter().map(|(a, b)| (&a.name, &b.name)).collect::<Vec<_>>());
            assert_ne!(seen[0].0, seen[1].0);
        });
    }

    #[test]
    #[ignore = "network and login"]
    fn live_artist_playlists() {
        crate::api::core::RT.block_on(async {
            init(std::env::var("POLY_SPOTIFY_DIR").unwrap());
            for name in ["Djavan", "Stevie Wonder", "Tyler, The Creator"] {
                let l = artist_playlists(name).await.unwrap();
                println!("{name}: {:?}", l.iter().map(|p| &p.name).collect::<Vec<_>>());
                assert!(!l.is_empty());
            }
        });
    }

    /// Likes a song the account does not have and takes it out again.
    #[test]
    #[ignore = "network and login; writes to the account"]
    fn live_like_and_undo() {
        crate::api::core::RT.block_on(async {
            init(std::env::var("POLY_SPOTIFY_DIR").unwrap());
            let before = liked_ids().await.unwrap();
            let top = trending().await.unwrap();
            let id = top.iter().rev().map(|t| t.id.clone()).find(|id| !before.contains(id)).unwrap();
            let one = [id.clone()];
            set_liked(&one, true).await.unwrap();
            let during = liked_ids().await;
            set_liked(&one, false).await.unwrap();
            let after = liked_ids().await.unwrap();
            println!("{} -> {} -> {}", before.len(), during.as_ref().unwrap().len(), after.len());
            assert_eq!(during.unwrap().first(), Some(&id));
            assert_eq!(before, after);
        });
    }

    /// Everything the screens ask of the core, with the Spotify mode off and on.
    #[test]
    #[ignore = "network and login"]
    fn live_both_modes() {
        use crate::api::{core::*, library, spotify::*};
        let tmp = std::env::temp_dir().join(format!("poly_modes_{}", std::process::id()));
        std::fs::create_dir_all(&tmp).unwrap();
        let dir = |s: &str| tmp.join(s).to_string_lossy().into_owned();
        library::init_library(dir("library")).unwrap();
        start().unwrap();
        set_offline_dir(dir("offline")).unwrap();
        init(std::env::var("POLY_SPOTIFY_DIR").unwrap());
        fn n<T, E: std::fmt::Display>(r: Result<Vec<T>, E>) -> String {
            r.map(|l| l.len().to_string()).unwrap_or_else(|e| format!("ERR {e}"))
        }
        fn from(l: &[Track]) -> String {
            let mut s: Vec<_> = l.iter().map(|t| t.source.clone()).collect();
            s.sort();
            s.dedup();
            s.join("+")
        }
        RT.block_on(async {
            for on in [false, true] {
                set_active(on);
                println!("--- spotify {on}");
                let at = Instant::now();
                let found = search_in("coldplay yellow".into(), "all".into()).await.unwrap();
                println!("search {} {} in {:?}", found.len(), from(&found), at.elapsed());
                let t = found[0].clone();
                println!("suggest {}", n(suggest("coldp".into()).await));
                println!("trending {}", n(trending().await));
                println!("related {}", n(related(t.source.clone(), t.id.clone()).await));
                match artist(t.source.clone(), "Coldplay".into(), None).await {
                    Ok(a) => println!("artist {} {} avatar {}", a.name, a.tracks.len(), a.avatar.is_some()),
                    Err(e) => println!("artist ERR {e}"),
                }
                let at = Instant::now();
                match library::my_wave().await {
                    Ok(w) => println!("wave {} {} in {:?}", w.len(), from(&w), at.elapsed()),
                    Err(e) => println!("wave ERR {e}"),
                }
                let l = library::lyrics(t.title.clone(), t.artist.clone(), t.duration_sec).await;
                println!("lyrics {:?}", l.map(|l| l.map(|l| l.synced.len())));
                println!("snippet {}", snippet(t.source.clone(), t.id.clone(), t.duration_sec).await.is_some());
                let at = Instant::now();
                let d = download(t.source.clone(), t.id.clone()).await;
                println!("download {:?} (files, MB) {:?} in {:?}", d.map_err(|e| e.to_string()), downloads_size(), at.elapsed());
                clear_downloads();
            }
            let all: Vec<_> = spotify_library().await.unwrap().into_iter().filter(|p| p.kind == "playlist").collect();
            println!("playlists without a cover {} of {}", all.iter().filter(|p| p.artwork.is_none()).count(), all.len());
            let s = session().await.unwrap();
            for p in all.iter().skip(1).take(25) {
                let bytes = s.spclient().get_playlist(&SpotifyId::from_base62(&p.id).unwrap()).await.unwrap();
                let list = SelectedListContent::parse_from_bytes(&bytes).unwrap();
                let shown = open("playlist", &p.id).await.unwrap().1.len();
                println!("playlist says {} sent {} shown {shown}", list.length(), list.contents.items.len());
            }
        });
        let _ = std::fs::remove_dir_all(tmp);
    }

    /// Needs a login: POLY_SPOTIFY_DIR=<folder with credentials.json> cargo test -- --ignored
    #[test]
    #[ignore = "network and login"]
    fn live_catalogue() {
        crate::api::core::RT.block_on(async {
            println!("user {:?}", init(std::env::var("POLY_SPOTIFY_DIR").unwrap()));
            let s = search("coldplay").await.unwrap();
            assert!(!s.tracks.is_empty() && !s.albums.is_empty());
            let (al, t) = open("album", &s.albums[0].id).await.unwrap();
            println!("album {} {}", al.name, t.len());
            assert!(!t.is_empty());
            let (pl, t) = open("playlist", &s.playlists[0].id).await.unwrap();
            println!("playlist {} {}", pl.name, t.len());
            let (ar, t) = artist("Coldplay").await.unwrap();
            println!("artist {} {}", ar.name, t.len());
            println!("albums {}", artist_albums("Coldplay").await.unwrap().len());
            println!("radio {}", radio(&t[0].id).await.unwrap().len());
            println!("album of track {}", track_album(&t[0].id).await.unwrap().0.name);
            println!("top 50 {}", trending().await.unwrap().len());
            println!("library {}", library().await.unwrap().len());
            println!("liked {}", open("playlist", LIKED).await.unwrap().1.len());
            for shelf in home("Etc/GMT+3").await.unwrap() {
                println!("home row with {}", shelf.items.len());
            }
            println!("match {:?}", match_id("youtube:x", "Yellow", "Coldplay", 267.0).await.unwrap());
        });
    }
}
