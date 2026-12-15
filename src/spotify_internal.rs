//! Reads through a librespot session, in the official clients' protocol, after Cyder's
//! `internal.rs`. They reach what the Web API doesn't since 2026: other people's
//! playlists and Spotify's own playlists saved in the library (daylist, Daily Mix, mixes).
//! It's internal and can change without notice.

use std::path::Path;

use librespot_core::authentication::Credentials;
use librespot_core::cache::Cache;
use librespot_core::config::SessionConfig;
use librespot_core::Session;
use librespot_protocol::extended_metadata::{BatchedEntityRequest, EntityRequest, ExtensionQuery};
use librespot_protocol::extension_kind::ExtensionKind;
use librespot_protocol::playlist4_external::SelectedListContent;
use protobuf::{EnumOrUnknown, Message};

use crate::spotify::{List, Song};

const IMAGE_HOST: &str = "https://i.scdn.co/image/";
const PAGE: usize = 100;
/// No playlist here comes close: the rest of a bigger one isn't read.
const MAX_TRACKS: usize = 1000;
/// The DJ is a special context the Soloist doesn't play from a list.
const DJ_URI: &str = "spotify:playlist:37i9dQZF1EYkqdzj48dyYq";
const DONE_PAGE: &str = "<html><body style=\"font-family:sans-serif;background:#0b0b0e;color:#fff;padding:40px\">Done. You can go back to cyder.</body></html>";

fn err(e: impl std::fmt::Display) -> String {
    e.to_string()
}

/// A connected session. Reuses the saved credentials; the first time, opens the browser
/// to sign in with librespot's own app (no Client ID of the listener's).
pub async fn connect(data_dir: &Path) -> Result<Session, String> {
    let cache = Cache::new(Some(data_dir.join("spotify-session")), None, None, None).map_err(err)?;
    let config = SessionConfig::default();
    let credentials = match cache.credentials() {
        Some(c) => c,
        None => {
            Credentials::with_access_token(browser_token(&config.client_id).await?)
        }
    };
    let session = Session::new(config, Some(cache));
    session.connect(credentials, true).await.map_err(err)?;
    Ok(session)
}

/// librespot's own redirect, registered for its client ID.
const REDIRECT: &str = "http://127.0.0.1:5588/login";
const SCOPES: &str = "streaming user-read-private playlist-read-private playlist-read-collaborative user-library-read";
/// The sign-in page waits this long for the browser.
const SIGN_IN_WAIT: std::time::Duration = std::time::Duration::from_secs(600);

static SIGN_IN_URL: std::sync::Mutex<Option<String>> = std::sync::Mutex::new(None);

/// The sign-in page while it waits for the browser, to open it again from Settings.
pub fn sign_in_url() -> Option<String> {
    SIGN_IN_URL.lock().unwrap().clone()
}

/// A token with librespot's client ID: PKCE in the browser, the answer caught on
/// `REDIRECT`. Done here rather than by librespot-oauth, so the page can be opened again
/// and the wait ends.
async fn browser_token(client_id: &str) -> Result<String, String> {
    use base64::Engine;
    use base64::engine::general_purpose::URL_SAFE_NO_PAD;
    use sha2::Digest;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let random = |n: usize| -> Result<String, String> {
        let mut raw = vec![0u8; n];
        getrandom::fill(&mut raw).map_err(err)?;
        Ok(URL_SAFE_NO_PAD.encode(raw))
    };
    let (verifier, state) = (random(48)?, random(12)?);
    let challenge = URL_SAFE_NO_PAD.encode(sha2::Sha256::digest(verifier.as_bytes()));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:5588").await.map_err(err)?;
    let enc = |s: &str| url::form_urlencoded::byte_serialize(s.as_bytes()).collect::<String>();
    let page = format!(
        "https://accounts.spotify.com/authorize?response_type=code&client_id={client_id}&redirect_uri={}&code_challenge_method=S256&code_challenge={challenge}&state={state}&scope={}",
        enc(REDIRECT),
        enc(SCOPES)
    );
    *SIGN_IN_URL.lock().unwrap() = Some(page.clone());
    crate::lastfm::open_browser(&page);
    let wait = async {
        loop {
            let (mut sock, _) = listener.accept().await.map_err(err)?;
            let mut buf = vec![0u8; 8192];
            let n = sock.read(&mut buf).await.map_err(err)?;
            let head = String::from_utf8_lossy(&buf[..n]);
            let path = head.split_whitespace().nth(1).unwrap_or_default().to_owned();
            let Ok(asked) = url::Url::parse(&format!("http://127.0.0.1{path}")) else { continue };
            let get = |k: &str| asked.query_pairs().find(|(q, _)| q == k).map(|(_, v)| v.into_owned());
            if get("state").as_deref() != Some(state.as_str()) {
                continue;
            }
            let answer = format!("HTTP/1.1 200 OK\r\ncontent-type: text/html; charset=utf-8\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{DONE_PAGE}", DONE_PAGE.len());
            let _ = sock.write_all(answer.as_bytes()).await;
            return get("code").ok_or_else(|| get("error").unwrap_or_else(|| "no code".into()));
        }
    };
    let code = tokio::time::timeout(SIGN_IN_WAIT, wait).await;
    *SIGN_IN_URL.lock().unwrap() = None;
    let code = code.map_err(|_| "the browser sign-in wasn't finished".to_owned())??;
    let resp: serde_json::Value = crate::proxy::http()
        .post("https://accounts.spotify.com/api/token")
        .form(&[("grant_type", "authorization_code"), ("code", &code), ("redirect_uri", REDIRECT), ("client_id", client_id), ("code_verifier", &verifier)])
        .send()
        .await
        .map_err(err)?
        .json()
        .await
        .map_err(err)?;
    resp["access_token"].as_str().map(str::to_owned).ok_or_else(|| format!("no token: {resp}"))
}

/// Connected to Spotify: before that, or with the connection lost, nothing can be asked.
pub fn connected(session: &Session) -> bool {
    !session.is_invalid() && !session.username().is_empty()
}

fn spclient(session: &Session) -> Result<&librespot_core::spclient::SpClient, String> {
    if connected(session) { Ok(session.spclient()) } else { Err("not connected to Spotify".into()) }
}

async fn list(session: &Session, endpoint: &str) -> Result<SelectedListContent, String> {
    let bytes = spclient(session)?.request(&http::Method::GET, endpoint, None, None).await.map_err(err)?;
    SelectedListContent::parse_from_bytes(&bytes).map_err(err)
}

/// The account's playlists, in its library's order, Spotify's own among them. Folders
/// are flattened.
pub async fn rootlist(session: &Session) -> Result<Vec<String>, String> {
    let mut uris = Vec::new();
    // Folder marks count in the paging too.
    let mut from = 0;
    loop {
        let bytes = spclient(session)?.get_rootlist(from, Some(500)).await.map_err(err)?;
        let content = SelectedListContent::parse_from_bytes(&bytes).map_err(err)?;
        let items = &content.contents.items;
        uris.extend(items.iter().map(|i| i.uri()).filter(|u| u.starts_with("spotify:playlist:") && *u != DJ_URI).map(str::to_owned));
        from += items.len();
        if items.is_empty() || from >= content.length() as usize || uris.len() >= 1000 {
            return Ok(uris);
        }
    }
}

/// A playlist's name, owner and cover, without its songs.
pub async fn playlist_header(session: &Session, id: &str) -> Result<List, String> {
    let content = list(session, &format!("/playlist/v2/playlist/{id}?from=0&length=0")).await?;
    Ok(playlist_card(id, &content))
}

/// A playlist of anyone's (Spotify's too): its header and its songs.
pub async fn playlist(session: &Session, id: &str) -> Result<(List, Vec<Song>), String> {
    let mut uris = Vec::new();
    let mut header = None;
    loop {
        let content = list(session, &format!("/playlist/v2/playlist/{id}?from={}&length={PAGE}", uris.len())).await?;
        let total = (content.length() as usize).min(MAX_TRACKS);
        let count = content.contents.items.len();
        uris.extend(content.contents.items.iter().map(|i| i.uri().to_owned()));
        header.get_or_insert_with(|| playlist_card(id, &content));
        if count == 0 || uris.len() >= total {
            break;
        }
    }
    // Songs only: podcast episodes and local files are left out for now.
    let uris: Vec<String> = uris.into_iter().filter(|u| u.starts_with("spotify:track:")).collect();
    let mut songs = Vec::with_capacity(uris.len());
    for chunk in uris.chunks(PAGE) {
        songs.extend(track_metadata(session, chunk).await?);
    }
    let header = header.unwrap_or_else(|| List { name: String::new(), uri: format!("spotify:playlist:{id}"), owner: String::new(), cover: None });
    Ok((header, songs))
}

fn playlist_card(id: &str, content: &SelectedListContent) -> List {
    let attrs = &content.attributes;
    // The cover comes as a URL (Spotify's playlists) or as a file id (one uploaded, or a mosaic).
    let cover = attrs
        .picture_size
        .iter()
        .find(|p| p.target_name() == "default")
        .or(attrs.picture_size.first())
        .map(|p| p.url().to_owned())
        .filter(|u| !u.is_empty())
        .or_else(|| (!attrs.picture().is_empty()).then(|| format!("{IMAGE_HOST}{}", hex(attrs.picture()))));
    let owner = content.owner_username();
    List {
        name: attrs.name().to_owned(),
        uri: format!("spotify:playlist:{id}"),
        owner: if owner == "spotify" { "Spotify".into() } else { owner.to_owned() },
        cover,
    }
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Several songs' details in one request, in the order asked.
async fn track_metadata(session: &Session, uris: &[String]) -> Result<Vec<Song>, String> {
    let mut request = BatchedEntityRequest::new();
    for uri in uris {
        request.entity_request.push(EntityRequest {
            entity_uri: uri.clone(),
            query: vec![ExtensionQuery { extension_kind: EnumOrUnknown::new(ExtensionKind::TRACK_V4), ..Default::default() }],
            ..Default::default()
        });
    }
    let response = spclient(session)?.get_extended_metadata(request).await.map_err(err)?;
    let mut by_uri = std::collections::HashMap::new();
    for array in response.extended_metadata {
        for data in array.extension_data {
            if !matches!(data.header.status_code, 0 | 200) {
                continue;
            }
            let Some(any) = data.extension_data.as_ref() else { continue };
            let Ok(msg) = librespot_protocol::metadata::Track::parse_from_bytes(&any.value) else { continue };
            let Ok(t) = librespot_metadata::Track::try_from(&msg) else { continue };
            if let Some(song) = convert(t) {
                by_uri.insert(data.entity_uri, song);
            }
        }
    }
    Ok(uris.iter().filter_map(|u| by_uri.remove(u)).collect())
}

fn convert(t: librespot_metadata::Track) -> Option<Song> {
    let mut covers: Vec<_> = t.album.covers.iter().collect();
    covers.sort_by_key(|c| c.width);
    Some(Song {
        uri: t.id.to_uri().ok()?,
        name: t.name,
        artist: t.artists.iter().map(|a| a.name.clone()).collect::<Vec<_>>().join(", "),
        album: t.album.name.clone(),
        duration_ms: t.duration.max(0) as u32,
        cover: covers.last().and_then(|c| c.id.to_base16().ok()).map(|h| format!("{IMAGE_HOST}{h}")),
        artists: t.artists.iter().filter_map(|a| Some((a.name.clone(), a.id.to_uri().ok()?))).collect(),
        album_uri: t.album.id.to_uri().unwrap_or_default(),
        explicit: t.is_explicit,
    })
}

/// Extended metadata of one kind for several uris: each one's raw message.
async fn batch(session: &Session, uris: &[String], kind: ExtensionKind) -> Result<std::collections::HashMap<String, Vec<u8>>, String> {
    let mut request = BatchedEntityRequest::new();
    for uri in uris {
        request.entity_request.push(EntityRequest {
            entity_uri: uri.clone(),
            query: vec![ExtensionQuery { extension_kind: EnumOrUnknown::new(kind), ..Default::default() }],
            ..Default::default()
        });
    }
    let response = spclient(session)?.get_extended_metadata(request).await.map_err(err)?;
    let mut out = std::collections::HashMap::new();
    for array in response.extended_metadata {
        for data in array.extension_data {
            if matches!(data.header.status_code, 0 | 200)
                && let Some(any) = data.extension_data.into_option()
            {
                out.insert(data.entity_uri, any.value);
            }
        }
    }
    Ok(out)
}

/// The largest picture, as a link.
fn largest<'a>(images: impl Iterator<Item = &'a librespot_metadata::image::Image>) -> Option<String> {
    images.max_by_key(|p| p.width).and_then(|p| p.id.to_base16().ok()).map(|h| format!("{IMAGE_HOST}{h}"))
}

/// Most of an artist's releases shown.
const RELEASES_MAX: usize = 40;

/// An artist's name, picture, most played songs where this account is, and releases
/// (albums, then singles). The full artist comes by extended metadata: the plain one has no picture.
pub async fn artist(session: &Session, id: &str) -> Result<(String, Option<String>, Vec<Song>, Vec<List>, Vec<List>), String> {
    let uri = format!("spotify:artist:{id}");
    let raw = batch(session, std::slice::from_ref(&uri), ExtensionKind::ARTIST_V4).await?.remove(&uri).ok_or("no such artist")?;
    let msg = librespot_protocol::metadata::Artist::parse_from_bytes(&raw).map_err(err)?;
    let a = librespot_metadata::Artist::try_from(&msg).map_err(err)?;
    let picture = largest(a.portraits.iter().chain(a.portrait_group.iter()));
    let top: Vec<String> = a.top_tracks.for_country(&session.country()).iter().take(10).filter_map(|t| t.to_uri().ok()).collect();
    let songs = if top.is_empty() { Vec::new() } else { track_metadata(session, &top).await? };
    let releases: Vec<String> = a.albums_current().chain(a.singles_current()).filter_map(|u| u.to_uri().ok()).take(RELEASES_MAX).collect();
    let mut by_uri = if releases.is_empty() { Default::default() } else { batch(session, &releases, ExtensionKind::ALBUM_V4).await? };
    let albums = releases.iter().filter_map(|u| {
        let msg = librespot_protocol::metadata::Album::parse_from_bytes(&by_uri.remove(u)?).ok()?;
        let al = librespot_metadata::Album::try_from(&msg).ok()?;
        Some(List { name: al.name.clone(), uri: u.clone(), owner: al.date.year().to_string(), cover: largest(al.covers.iter()) })
    }).collect();
    // Fans also like: the related artists, each with its picture.
    let related: Vec<String> = a.related.iter().take(12).filter_map(|r| r.id.to_uri().ok()).collect();
    let mut by_uri = if related.is_empty() { Default::default() } else { batch(session, &related, ExtensionKind::ARTIST_V4).await.unwrap_or_default() };
    let related = related.iter().filter_map(|u| {
        let msg = librespot_protocol::metadata::Artist::parse_from_bytes(&by_uri.remove(u)?).ok()?;
        let r = librespot_metadata::Artist::try_from(&msg).ok()?;
        Some(List { name: r.name.clone(), uri: u.clone(), owner: "spotify-artist".into(), cover: largest(r.portraits.iter().chain(r.portrait_group.iter())) })
    }).collect();
    Ok((a.name, picture, songs, albums, related))
}
