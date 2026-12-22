//! Spotify as the music service (Settings › Account › Music service), after Cyder's
//! `auth.rs`: the Web API with the listener's own Client ID, signed in with PKCE in the
//! browser. The refresh token stays in the vault; the Client ID, which isn't a secret,
//! in the settings.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use librespot_oauth::{OAuthClient, OAuthClientBuilder, OAuthToken};

const SCOPES: &[&str] = &[
    "user-library-read", "user-library-modify", "user-read-private", "user-top-read",
    "user-read-recently-played", "user-read-playback-state", "user-modify-playback-state",
    "playlist-read-private", "playlist-read-collaborative", "playlist-modify-private",
    "playlist-modify-public", "user-follow-read", "user-follow-modify",
];
/// Must be added to the listener's app in Spotify's dashboard.
pub const REDIRECT: &str = "http://127.0.0.1:5589/callback";
/// Where each listener makes their own app, and so their Client ID.
pub const DASHBOARD: &str = "https://developer.spotify.com/dashboard";
pub const VAULT: &str = "spotify-web";
const DONE_PAGE: &str = "<html><body style=\"font-family:sans-serif;background:#0b0b0e;color:#fff;padding:40px\">Done. You can go back to cyder.</body></html>";

#[derive(Clone, Debug, Default, PartialEq)]
pub enum Status {
    #[default]
    Out,
    Busy,
    /// Signed in, as this name.
    In(String),
    Failed(String),
}

struct Auth {
    client: OAuthClient,
    token: OAuthToken,
}

/// A list in the library: a playlist, an album, or the liked songs.
#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct List {
    pub name: String,
    /// What plays it, e.g. `spotify:playlist:…`.
    pub uri: String,
    pub owner: String,
    pub cover: Option<String>,
}

/// A song in a list.
#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct Song {
    pub name: String,
    pub uri: String,
    pub artist: String,
    pub album: String,
    pub duration_ms: u32,
    pub cover: Option<String>,
    /// Each artist's name and uri, so its name opens its page.
    #[serde(default)]
    pub artists: Vec<(String, String)>,
    #[serde(default)]
    pub album_uri: String,
    #[serde(default)]
    pub explicit: bool,
}

impl Song {
    /// As any song in a list here, so it shows in the same rows and menus.
    pub fn track(&self) -> crate::model::Track {
        use crate::model::Link;
        let artists = if self.artists.is_empty() {
            self.artist.split(", ").filter(|a| !a.is_empty()).map(|a| Link { name: a.to_owned(), id: None }).collect()
        } else {
            self.artists.iter().map(|(name, uri)| Link { name: name.clone(), id: Some(uri.clone()) }).collect()
        };
        crate::model::Track {
            id: self.uri.clone(),
            title: self.name.clone(),
            artists,
            album: (!self.album.is_empty()).then(|| Link { name: self.album.clone(), id: (!self.album_uri.is_empty()).then(|| self.album_uri.clone()) }),
            duration: Some(self.duration_ms / 1000),
            thumbs: self.cover.iter().map(|url| crate::model::Thumb { url: url.clone(), width: 300, height: 300 }).collect(),
            explicit: self.explicit,
            ..Default::default()
        }
    }
}

/// A list's uri, and its songs once they came.
pub type Opened = (String, Option<Vec<Song>>);

/// A shelf of Home: its title and its playlists.
pub type Shelf = (String, Vec<List>);

/// The artist opened: its uri, and its page once it came.
pub type OpenedArtist = (String, Option<ArtistPage>);

/// An artist's page: name, picture, most played songs and albums.
#[derive(Clone, Debug, Default, serde::Serialize, serde::Deserialize)]
pub struct ArtistPage {
    pub uri: String,
    pub name: String,
    pub picture: Option<String>,
    pub top: Vec<Song>,
    pub albums: Vec<List>,
    #[serde(default)]
    pub related: Vec<List>,
    #[serde(default)]
    pub playlists: Vec<List>,
    #[serde(default)]
    pub monthly: Option<u64>,
    /// The picture is the wide header, not the square portrait.
    #[serde(default)]
    pub wide: bool,
}

/// Lists and pages kept on disk at most; past that the oldest go. Each is a few KB.
const MAX_PAGES: usize = 300;
/// A Spotify playlist's name and cover change seldom: asked again after a week.
const EMBED_FRESH: Duration = Duration::from_secs(7 * 86_400);
/// Playlists a shelf shows.
const SHELF_LEN: usize = 10;

/// No library comes close; a page more stops there.
const LIBRARY_MAX: usize = 1000;

#[derive(Clone)]
pub struct Spotify {
    status: Arc<Mutex<Status>>,
    user_id: Arc<Mutex<String>>,
    library: Arc<Mutex<Option<Vec<List>>>>,
    /// The list opened and its songs, None while they load.
    opened: Arc<Mutex<Option<Opened>>>,
    /// The last search and the songs it found.
    found: Arc<Mutex<Option<Opened>>>,
    /// The search's artists, albums and playlists, by query.
    found_lists: Arc<Mutex<(String, [Vec<List>; 3])>>,
    /// The artist opened: its uri, and its page once it came.
    artist: Arc<Mutex<Option<OpenedArtist>>>,
    /// The songs played lately, newest first, once without repeats.
    recent: Arc<Mutex<Option<Vec<Song>>>>,
    /// Songs known to be liked or not, by uri.
    liked: Arc<Mutex<std::collections::HashMap<String, bool>>>,
    /// Home's shelves of Spotify's own playlists.
    shelves: Arc<Mutex<Option<Vec<Shelf>>>>,
    /// The librespot session for what the Web API doesn't give (see `spotify_internal`).
    session: Arc<Mutex<Option<librespot_core::Session>>>,
    /// Why the session didn't connect, and whether it's on its way.
    session_error: Arc<Mutex<Option<String>>>,
    connecting: Arc<std::sync::atomic::AtomicBool>,
    auth: Arc<tokio::sync::Mutex<Option<Auth>>>,
    data_dir: PathBuf,
}

impl Spotify {
    pub fn new(data_dir: &Path) -> Self {
        let me = Self { status: Arc::default(), user_id: Arc::default(), library: Arc::default(), opened: Arc::default(), found: Arc::default(), found_lists: Arc::default(), artist: Arc::default(), liked: Arc::default(), recent: Arc::default(), shelves: Arc::default(), session: Arc::default(), session_error: Arc::default(), connecting: Arc::default(), auth: Arc::default(), data_dir: data_dir.to_owned() };
        // What was there last time shows at once, and is brought up to date behind it.
        *me.library.lock().unwrap() = me.cache_load("library");
        *me.recent.lock().unwrap() = me.cache_load("recent");
        *me.shelves.lock().unwrap() = me.cache_load("home");
        me
    }

    fn cache_path(&self, name: &str) -> PathBuf {
        self.data_dir.join("spotify-cache").join(format!("{}.json", name.replace(':', "_")))
    }

    fn cache_load<T: serde::de::DeserializeOwned>(&self, name: &str) -> Option<T> {
        serde_json::from_slice(&std::fs::read(self.cache_path(name)).ok()?).ok()
    }

    /// Written aside and renamed: a cache is never read half written.
    fn cache_save<T: serde::Serialize>(&self, name: &str, value: &T) {
        let to = self.cache_path(name);
        let tmp = to.with_extension("part");
        let ok = serde_json::to_vec(value).map_err(std::io::Error::other).and_then(|bytes| {
            std::fs::create_dir_all(to.parent().unwrap_or(&self.data_dir))?;
            std::fs::write(&tmp, bytes)?;
            std::fs::rename(&tmp, &to)
        });
        if let Err(e) = ok {
            log::warn!("spotify cache {name}: {e}");
        }
    }

    /// Saved less than `max` ago.
    fn cache_fresh(&self, name: &str, max: Duration) -> bool {
        std::fs::metadata(self.cache_path(name)).and_then(|m| m.modified()).ok().and_then(|at| at.elapsed().ok()).is_some_and(|age| age < max)
    }

    /// The oldest pages go once there are more than `MAX_PAGES`.
    fn prune_pages(&self) {
        let Ok(entries) = std::fs::read_dir(self.data_dir.join("spotify-cache")) else { return };
        let mut pages: Vec<_> = entries
            .flatten()
            .filter(|e| e.file_name().to_string_lossy().starts_with("page-"))
            .filter_map(|e| Some((e.metadata().ok()?.modified().ok()?, e.path())))
            .collect();
        if pages.len() > MAX_PAGES {
            pages.sort_by_key(|(at, _)| *at);
            for (_, p) in &pages[..pages.len() - MAX_PAGES] {
                let _ = std::fs::remove_file(p);
            }
        }
    }

    pub fn status(&self) -> Status {
        self.status.lock().unwrap().clone()
    }

    /// Whether a sign-in was saved, to resume at launch without the browser.
    pub fn saved(&self) -> bool {
        crate::vault::get(VAULT, &self.data_dir).is_some()
    }

    /// Signs in with the saved refresh token, else in the browser. `wake` redraws the app.
    pub fn sign_in(&self, backend: &crate::backend::Backend, client_id: String) {
        *self.status.lock().unwrap() = Status::Busy;
        let me = self.clone();
        let wake = backend.clone();
        backend.spawn(async move {
            let status = match me.login(&client_id).await {
                Ok(name) => Status::In(name),
                Err(e) => {
                    log::warn!("spotify sign-in: {e}");
                    Status::Failed(e)
                }
            };
            let signed_in = matches!(status, Status::In(_));
            *me.status.lock().unwrap() = status;
            wake.wake();
            if !signed_in {
                return;
            }
            // Ready for the library page, whenever it opens.
            match me.fetch_library().await {
                Ok(list) => *me.library.lock().unwrap() = Some(list),
                Err(e) => log::warn!("spotify library: {e}"),
            }
            me.fetch_recent().await;
            wake.wake();
            me.connect_session(&wake).await;
        });
    }

    /// The session's state for Settings: connected, waiting on the browser, or why not.
    pub fn session_state(&self) -> (bool, bool, Option<String>) {
        (self.session().is_some(), self.connecting.load(std::sync::atomic::Ordering::Relaxed), self.session_error.lock().unwrap().clone())
    }

    /// Settings' "try again".
    pub fn retry_session(&self, backend: &crate::backend::Backend) {
        let me = self.clone();
        let wake = backend.clone();
        backend.spawn(async move { me.connect_session(&wake).await });
    }

    /// As Cyder: the session reads the library and Spotify's own playlists. The first
    /// time it waits on the browser; the Web API serves meanwhile.
    async fn connect_session(&self, wake: &crate::backend::Backend) {
        use std::sync::atomic::Ordering::Relaxed;
        let result = match self.live_session().await {
            Some(s) => Ok(s),
            None => {
                if self.connecting.swap(true, Relaxed) {
                    return;
                }
                *self.session_error.lock().unwrap() = None;
                wake.wake();
                let result = crate::spotify_internal::connect(&self.data_dir).await;
                self.connecting.store(false, Relaxed);
                result
            }
        };
        match result {
            Ok(s) => {
                *self.session.lock().unwrap() = Some(s);
                *self.session_error.lock().unwrap() = None;
                match self.fetch_library().await {
                    Ok(list) => *self.library.lock().unwrap() = Some(list),
                    Err(e) => log::warn!("spotify library: {e}"),
                }
                self.fetch_home(wake).await;
            }
            Err(e) => {
                log::warn!("spotify session: {e}");
                *self.session_error.lock().unwrap() = Some(e);
            }
        }
        wake.wake();
    }

    pub fn sign_out(&self) {
        crate::vault::delete(VAULT, &self.data_dir);
        *self.status.lock().unwrap() = Status::Out;
        if let Ok(mut auth) = self.auth.try_lock() {
            *auth = None;
        }
        if let Some(s) = self.session.lock().unwrap().take() {
            s.shutdown();
        }
        let _ = std::fs::remove_dir_all(self.data_dir.join("spotify-session"));
        *self.library.lock().unwrap() = None;
    }

    async fn login(&self, client_id: &str) -> Result<String, String> {
        check_client_id(client_id)?;
        let client = OAuthClientBuilder::new(client_id, REDIRECT, SCOPES.to_vec())
            .open_in_browser()
            .with_custom_message(DONE_PAGE)
            .build()
            .map_err(err)?;
        let saved = crate::vault::get(VAULT, &self.data_dir).and_then(|r| String::from_utf8(r).ok()).filter(|r| !r.is_empty());
        let token = match saved {
            Some(refresh) => match client.refresh_token_async(&refresh).await {
                Ok(t) => keep_refresh(t, &refresh),
                Err(e) => {
                    log::warn!("spotify refresh token refused, signing in again: {e}");
                    client.get_access_token_async().await.map_err(err)?
                }
            },
            None => client.get_access_token_async().await.map_err(err)?,
        };
        self.save_refresh(&token.refresh_token);
        *self.auth.lock().await = Some(Auth { client, token });
        let me = self.get("me").await?;
        *self.user_id.lock().unwrap() = me["id"].as_str().unwrap_or_default().to_owned();
        Ok(me["display_name"].as_str().or(me["id"].as_str()).unwrap_or("Spotify").to_owned())
    }

    /// A valid access token, renewed a minute before it runs out.
    pub async fn access_token(&self) -> Result<String, String> {
        let mut guard = self.auth.lock().await;
        let auth = guard.as_mut().ok_or("not signed in to Spotify")?;
        if auth.token.expires_at <= Instant::now() + Duration::from_secs(60) {
            let old = auth.token.refresh_token.clone();
            let fresh = auth.client.refresh_token_async(&old).await.map_err(err)?;
            auth.token = keep_refresh(fresh, &old);
            self.save_refresh(&auth.token.refresh_token);
        }
        Ok(auth.token.access_token.clone())
    }

    /// GET on the Web API, e.g. `me` or `me/playlists`.
    pub async fn get(&self, path: &str) -> Result<serde_json::Value, String> {
        let token = self.access_token().await?;
        self.get_with(&token, path).await
    }

    async fn get_with(&self, token: &str, path: &str) -> Result<serde_json::Value, String> {
        // Spotify's servers now and then answer 5xx for a moment: twice more, a little apart.
        for wait in [1, 3, 0] {
            let resp = crate::proxy::http().get(format!("https://api.spotify.com/v1/{path}")).bearer_auth(token).send().await.map_err(err)?;
            let status = resp.status();
            if status.is_success() {
                return resp.json().await.map_err(err);
            }
            if !status.is_server_error() || wait == 0 {
                return Err(format!("Spotify answered {status} for {path}"));
            }
            tokio::time::sleep(std::time::Duration::from_secs(wait)).await;
        }
        unreachable!("the last try returns")
    }

    /// The library as last loaded: None before it came.
    pub fn library(&self) -> Option<Vec<List>> {
        self.library.lock().unwrap().clone()
    }

    /// Loads the liked songs' entry and the playlists, a page of 50 at a time.
    pub fn load_library(&self, backend: &crate::backend::Backend) {
        let me = self.clone();
        let wake = backend.clone();
        backend.spawn(async move {
            match me.fetch_library().await {
                Ok(list) => *me.library.lock().unwrap() = Some(list),
                Err(e) => log::warn!("spotify library: {e}"),
            }
            wake.wake();
        });
    }

    /// The session, while it's connected.
    fn session(&self) -> Option<librespot_core::Session> {
        self.session.lock().unwrap().clone().filter(crate::spotify_internal::connected)
    }

    /// The session, connected again with the saved credentials when Spotify closed it
    /// (it does after a while): playlists, covers and artists come through it.
    async fn live_session(&self) -> Option<librespot_core::Session> {
        use std::sync::atomic::Ordering::Relaxed;
        if let Some(s) = self.session() {
            return Some(s);
        }
        // Without credentials, connecting would open the browser: that's `connect_session`'s.
        if !self.data_dir.join("spotify-session").join("credentials.json").exists() {
            return None;
        }
        if self.connecting.swap(true, Relaxed) {
            // Another page is connecting it: the same session serves this one.
            for _ in 0..100 {
                tokio::time::sleep(Duration::from_millis(100)).await;
                if !self.connecting.load(Relaxed) {
                    break;
                }
            }
            return self.session();
        }
        log::info!("spotify session: connecting");
        let got = crate::spotify_internal::connect(&self.data_dir).await.inspect_err(|e| log::warn!("spotify session: {e}")).ok();
        if got.is_some() {
            *self.session.lock().unwrap() = got.clone();
        }
        // After the session is there: whoever waits on this looks for it.
        self.connecting.store(false, Relaxed);
        got
    }

    /// The playlists in the library's order, Spotify's own among them, by the session;
    /// their headers a few at a time.
    async fn session_playlists(&self, session: &librespot_core::Session) -> Result<Vec<List>, String> {
        use futures_util::StreamExt;
        let uris = crate::spotify_internal::rootlist(session).await?;
        let ids: Vec<String> = uris.iter().filter_map(|u| u.strip_prefix("spotify:playlist:")).map(str::to_owned).collect();
        let headers: Vec<_> = futures_util::stream::iter(ids)
            .map(|id| {
                let session = session.clone();
                async move { crate::spotify_internal::playlist_header(&session, &id).await }
            })
            .buffered(16)
            .collect()
            .await;
        Ok(headers.into_iter().filter_map(Result::ok).collect())
    }

    async fn fetch_library(&self) -> Result<Vec<List>, String> {
        let user = self.user_id.lock().unwrap().clone();
        let mut out = vec![List { name: crate::tr!("spotify-liked-songs").to_owned(), uri: format!("spotify:user:{user}:collection"), owner: String::new(), cover: Some("https://misc.scdn.co/liked-songs/liked-songs-640.png".into()) }];
        let by_session = match self.live_session().await {
            Some(s) => match self.session_playlists(&s).await {
                Ok(lists) => Some(lists),
                Err(e) => {
                    log::warn!("spotify rootlist: {e}");
                    None
                }
            },
            None => None,
        };
        let has_session = by_session.is_some();
        out.extend(by_session.into_iter().flatten());
        let mut path = (!has_session).then(|| "me/playlists?limit=50".to_owned());
        while let Some(p) = path.take().filter(|_| out.len() < LIBRARY_MAX) {
            let page = self.get(&p).await?;
            out.extend(page["items"].as_array().into_iter().flatten().filter_map(list));
            path = page["next"].as_str().and_then(|n| n.strip_prefix("https://api.spotify.com/v1/")).map(str::to_owned);
        }
        let mut path = Some("me/albums?limit=50".to_owned());
        while let Some(p) = path.take().filter(|_| out.len() < LIBRARY_MAX) {
            let page = self.get(&p).await?;
            out.extend(page["items"].as_array().into_iter().flatten().filter_map(|i| album(&i["album"])));
            path = page["next"].as_str().and_then(|n| n.strip_prefix("https://api.spotify.com/v1/")).map(str::to_owned);
        }
        // Followed artists: a cursor, not pages.
        let mut path = Some("me/following?type=artist&limit=50".to_owned());
        while let Some(p) = path.take().filter(|_| out.len() < LIBRARY_MAX) {
            let Ok(page) = self.get(&p).await.inspect_err(|e| log::warn!("spotify followed artists: {e}")) else { break };
            let artists = &page["artists"];
            out.extend(artists["items"].as_array().into_iter().flatten().filter_map(|a| Some(List { owner: "spotify-artist".into(), ..list(a)? })));
            path = artists["next"].as_str().and_then(|n| n.strip_prefix("https://api.spotify.com/v1/")).map(str::to_owned);
        }
        self.cache_save("library", &out);
        Ok(out)
    }

    /// The list opened, and its songs once they came.
    pub fn opened(&self) -> Option<Opened> {
        self.opened.lock().unwrap().clone()
    }

    /// Asks for a list again, showing it loading meanwhile, and its newest name and cover.
    pub fn reload(&self, backend: &crate::backend::Backend, uri: String) {
        self.open_showing(backend, uri, None);
    }

    /// Opens a list (`spotify:playlist:…` or the liked songs), loading its songs.
    pub fn open(&self, backend: &crate::backend::Backend, uri: String) {
        // Opened before: shown as it was, while it's asked again.
        let kept = self.cache_load(&format!("page-{uri}"));
        self.open_showing(backend, uri, kept);
    }

    fn open_showing(&self, backend: &crate::backend::Backend, uri: String, songs: Option<Vec<Song>>) {
        let page = format!("page-{uri}");
        *self.opened.lock().unwrap() = Some((uri.clone(), songs));
        let me = self.clone();
        let wake = backend.clone();
        backend.spawn(async move {
            // Its newest name and cover too: a daylist's change through the day, and the
            // library and Home keep theirs from when they loaded.
            if let (Some(id), Some(session)) = (uri.strip_prefix("spotify:playlist:"), me.live_session().await)
                && let Ok(head) = crate::spotify_internal::playlist_header(&session, id).await
            {
                me.cache_save(&format!("embed-{id}"), &head);
                let fresh = |l: &mut List| {
                    if l.uri == head.uri {
                        l.name = head.name.clone();
                        l.cover = head.cover.clone().or(l.cover.take());
                    }
                };
                me.library.lock().unwrap().iter_mut().flatten().for_each(fresh);
                me.shelves.lock().unwrap().iter_mut().flatten().flat_map(|(_, ls)| ls).for_each(fresh);
                wake.wake();
            }
            match me.fetch_songs(&uri).await {
                Ok(songs) => {
                    me.fetch_liked(songs.iter().map(|s| s.uri.clone()).collect()).await;
                    me.cache_save(&page, &songs);
                    me.prune_pages();
                    let mut opened = me.opened.lock().unwrap();
                    // Unless another was opened meanwhile.
                    if opened.as_ref().is_some_and(|(u, _)| *u == uri) {
                        *opened = Some((uri, Some(songs)));
                    }
                }
                Err(e) => {
                    log::warn!("spotify songs: {e}");
                    // What was kept stays; nothing kept, empty rather than loading for ever.
                    let mut opened = me.opened.lock().unwrap();
                    if let Some((_, songs)) = opened.as_mut().filter(|(u, _)| *u == uri) {
                        songs.get_or_insert_with(|| me.cache_load(&page).unwrap_or_default());
                    }
                }
            }
            wake.wake();
        });
    }

    pub fn recent(&self) -> Option<Vec<Song>> {
        self.recent.lock().unwrap().clone()
    }

    pub fn load_recent(&self, backend: &crate::backend::Backend) {
        let me = self.clone();
        let wake = backend.clone();
        backend.spawn(async move {
            me.fetch_recent().await;
            wake.wake();
        });
    }

    async fn fetch_recent(&self) {
        match self.get("me/player/recently-played?limit=50").await {
            Ok(page) => {
                let mut seen = std::collections::HashSet::new();
                let songs: Vec<Song> = page["items"].as_array().into_iter().flatten().filter_map(|i| song(&i["track"])).filter(|s| seen.insert(s.uri.clone())).collect();
                self.cache_save("recent", &songs);
                *self.recent.lock().unwrap() = Some(songs);
            }
            Err(e) => {
                log::warn!("spotify recent: {e}");
                self.recent.lock().unwrap().get_or_insert_default();
            }
        }
    }

    /// The last search, and its songs once they came.
    pub fn found(&self) -> Option<Opened> {
        self.found.lock().unwrap().clone()
    }

    /// The search's artists, albums and playlists, once `query`'s came.
    pub fn found_lists(&self, query: &str) -> Option<[Vec<List>; 3]> {
        let f = self.found_lists.lock().unwrap();
        (f.0 == query).then(|| f.1.clone())
    }

    pub fn search(&self, backend: &crate::backend::Backend, query: String) {
        *self.found.lock().unwrap() = Some((query.clone(), None));
        let me = self.clone();
        let wake = backend.clone();
        backend.spawn(async move {
            let q: String = url::form_urlencoded::byte_serialize(query.as_bytes()).collect();
            match me.get(&format!("search?type=track,artist,album,playlist&limit=10&q={q}")).await {
                Ok(page) => {
                    let songs = page["tracks"]["items"].as_array().into_iter().flatten().filter_map(song).collect();
                    let items = |k: &str| page[k]["items"].as_array().cloned().unwrap_or_default();
                    let artists = items("artists").iter().filter_map(|a| Some(List { owner: "spotify-artist".into(), ..list(a)? })).collect();
                    let albums = items("albums").iter().filter_map(album).collect();
                    let playlists = items("playlists").iter().filter_map(list).collect();
                    *me.found_lists.lock().unwrap() = (query.clone(), [artists, albums, playlists]);
                    let mut found = me.found.lock().unwrap();
                    if found.as_ref().is_some_and(|(q, _)| *q == query) {
                        *found = Some((query, Some(songs)));
                    }
                }
                Err(e) => {
                    log::warn!("spotify search: {e}");
                    let mut found = me.found.lock().unwrap();
                    if found.as_ref().is_some_and(|(q, _)| *q == query) {
                        *found = Some((query, Some(Vec::new())));
                    }
                }
            }
            wake.wake();
        });
    }


    async fn fetch_songs(&self, uri: &str) -> Result<Vec<Song>, String> {
        if let Some(id) = uri.strip_prefix("spotify:album:") {
            return self.album_songs(id).await;
        }
        if let (Some(id), Some(session)) = (uri.strip_prefix("spotify:playlist:"), self.live_session().await) {
            match crate::spotify_internal::playlist(&session, id).await {
                Ok((_, songs)) => return Ok(songs),
                Err(e) => log::warn!("spotify playlist {id} by the session: {e}"),
            }
        }
        let first = match uri.strip_prefix("spotify:playlist:") {
            Some(id) => format!("playlists/{id}/tracks?limit=100"),
            None => "me/tracks?limit=50".to_owned(),
        };
        let mut out = Vec::new();
        let mut path = Some(first);
        while let Some(p) = path.take().filter(|_| out.len() < LIBRARY_MAX) {
            let page = match self.get(&p).await {
                Ok(page) => page,
                // Spotify's own playlists aren't for apps like this one: their embed page has them.
                Err(e) if out.is_empty() && let Some(id) = uri.strip_prefix("spotify:playlist:") => {
                    log::info!("spotify: {e}; reading the embed page");
                    // A daylist's is empty there: not what the list has.
                    return embed(id).await.and_then(|(_, songs)| if songs.is_empty() { Err("the embed page has no songs".into()) } else { Ok(songs) });
                }
                Err(e) => return Err(e),
            };
            out.extend(page["items"].as_array().into_iter().flatten().filter_map(|i| song(&i["track"])));
            path = page["next"].as_str().and_then(|n| n.strip_prefix("https://api.spotify.com/v1/")).map(str::to_owned);
        }
        Ok(out)
    }

    /// An album's songs, which come without the album: its name and cover are added.
    async fn album_songs(&self, id: &str) -> Result<Vec<Song>, String> {
        let a = self.get(&format!("albums/{id}")).await?;
        let cover = a["images"].as_array().and_then(|i| i.first()).and_then(|i| i["url"].as_str()).map(str::to_owned);
        let name = a["name"].as_str().unwrap_or_default().to_owned();
        let mut items: Vec<serde_json::Value> = a["tracks"]["items"].as_array().cloned().unwrap_or_default();
        let mut path = a["tracks"]["next"].as_str().and_then(|n| n.strip_prefix("https://api.spotify.com/v1/")).map(str::to_owned);
        while let Some(p) = path.take().filter(|_| items.len() < LIBRARY_MAX) {
            let page = self.get(&p).await?;
            items.extend(page["items"].as_array().cloned().unwrap_or_default());
            path = page["next"].as_str().and_then(|n| n.strip_prefix("https://api.spotify.com/v1/")).map(str::to_owned);
        }
        Ok(items.iter().filter_map(song).map(|s| Song { album: name.clone(), cover: cover.clone(), album_uri: format!("spotify:album:{id}"), ..s }).collect())
    }

    /// The artist opened, and its page once it came.
    pub fn artist(&self) -> Option<OpenedArtist> {
        self.artist.lock().unwrap().clone()
    }

    /// Opens an artist (`spotify:artist:…`): shown as kept, while it's asked again.
    pub fn open_artist(&self, backend: &crate::backend::Backend, uri: String) {
        let page = format!("page-{uri}");
        *self.artist.lock().unwrap() = Some((uri.clone(), self.cache_load(&page)));
        let me = self.clone();
        let wake = backend.clone();
        backend.spawn(async move {
            let got = me.fetch_artist(&uri).await;
            if let Ok(a) = &got {
                me.fetch_liked(a.top.iter().map(|s| s.uri.clone()).collect()).await;
            }
            let mut artist = me.artist.lock().unwrap();
            if let Some((_, kept)) = artist.as_mut().filter(|(u, _)| *u == uri) {
                match got {
                    // Without the session it comes without songs: a fuller one kept stays.
                    Ok(a) if a.top.is_empty() && kept.as_ref().is_some_and(|k| !k.top.is_empty()) => {}
                    Ok(a) => {
                        me.cache_save(&page, &a);
                        *kept = Some(a);
                    }
                    Err(e) => {
                        log::warn!("spotify artist: {e}");
                        kept.get_or_insert_with(|| ArtistPage { uri: uri.clone(), ..Default::default() });
                    }
                }
            }
            drop(artist);
            me.prune_pages();
            wake.wake();
        });
    }

    async fn fetch_artist(&self, uri: &str) -> Result<ArtistPage, String> {
        let id = uri.strip_prefix("spotify:artist:").ok_or("not an artist")?;
        let mut page = match self.live_session().await {
            Some(session) => {
                let (name, picture, top, albums, related) = crate::spotify_internal::artist(&session, id).await?;
                let extras = crate::spotify_pathfinder::artist(&session, &self.data_dir.join("spotify-cache"), uri).await.inspect_err(|e| log::warn!("spotify artist extras: {e}")).unwrap_or_default();
                return Ok(ArtistPage {
                    uri: uri.to_owned(),
                    name,
                    wide: extras.header.is_some(),
                    picture: extras.header.or(picture),
                    top,
                    albums,
                    related: if extras.related.is_empty() { related } else { extras.related },
                    playlists: extras.playlists,
                    monthly: extras.monthly,
                });
            }
            // Without the session, only what the Web API still gives apps.
            None => {
                let a = self.get(&format!("artists/{id}")).await?;
                ArtistPage {
                    uri: uri.to_owned(),
                    name: a["name"].as_str().unwrap_or_default().to_owned(),
                    picture: a["images"].as_array().and_then(|i| i.first()).and_then(|i| i["url"].as_str()).map(str::to_owned),
                    ..Default::default()
                }
            }
        };
        let albums = self.get(&format!("artists/{id}/albums?include_groups=album,single&limit=50")).await;
        page.albums = albums.map(|a| a["items"].as_array().into_iter().flatten().filter_map(album).collect()).unwrap_or_default();
        Ok(page)
    }

    /// Home's shelves, once they came.
    pub fn shelves(&self) -> Option<Vec<Shelf>> {
        self.shelves.lock().unwrap().clone()
    }

    /// Home's shelves, as Cyder: Spotify's own Home by Pathfinder with the session; without
    /// it, or when that fails, now's shelves of Spotify's playlists by the hour.
    pub fn load_home(&self, backend: &crate::backend::Backend) {
        let me = self.clone();
        let wake = backend.clone();
        backend.spawn(async move { me.fetch_home(&wake).await });
    }

    async fn fetch_home(&self, wake: &crate::backend::Backend) {
        if let Some(session) = self.live_session().await {
            match crate::spotify_pathfinder::home(&session, &self.data_dir.join("spotify-cache")).await {
                Ok(shelves) => {
                    self.cache_save("home", &shelves);
                    *self.shelves.lock().unwrap() = Some(shelves);
                    wake.wake();
                    return;
                }
                Err(e) => log::warn!("spotify home: {e}"),
            }
        }
        // What Spotify made last stays rather than the hour's.
        if self.shelves.lock().unwrap().is_some() {
            return;
        }
        let now = crate::spotify_moods::local_secs();
        let mut shelves = Vec::new();
        for mood in crate::spotify_moods::Moods::bundled().for_now(now) {
            let ids = crate::spotify_moods::of_day(&mood.playlists, now);
            let lists = futures_util::future::join_all(ids.iter().take(SHELF_LEN).map(|id| self.embed_list(id))).await;
            shelves.push((mood.title, lists.into_iter().flatten().collect()));
            // Each shelf as it comes.
            *self.shelves.lock().unwrap() = Some(shelves.clone());
            wake.wake();
        }
    }

    /// A Spotify playlist's name and cover, kept; its songs kept as its page too.
    async fn embed_list(&self, id: &str) -> Option<List> {
        let name = format!("embed-{id}");
        if self.cache_fresh(&name, EMBED_FRESH)
            && let Some(l) = self.cache_load(&name)
        {
            return Some(l);
        }
        // As Cyder, by the session when it's there.
        if let Some(session) = self.live_session().await {
            match crate::spotify_internal::playlist_header(&session, id).await {
                Ok(list) => {
                    self.cache_save(&name, &list);
                    return Some(list);
                }
                Err(e) => log::warn!("spotify playlist {id}: {e}"),
            }
        }
        match embed(id).await {
            Ok((list, songs)) => {
                self.cache_save(&name, &list);
                self.cache_save(&format!("page-{}", list.uri), &songs);
                Some(list)
            }
            Err(e) => {
                log::warn!("spotify embed {id}: {e}");
                self.cache_load(&name)
            }
        }
    }

    /// Plays `context` (a playlist, album, the liked songs) on the Soloist, found among
    /// the account's devices by its name; from the song `from` when given.
    pub fn play(&self, backend: &crate::backend::Backend, context: String, from: Option<String>) {
        let me = self.clone();
        backend.spawn(async move {
            if let Err(e) = me.play_on_soloist(&context, from).await {
                log::warn!("spotify play: {e}");
            }
        });
    }

    async fn play_on_soloist(&self, context: &str, from: Option<String>) -> Result<(), String> {
        let devices = self.get("me/player/devices").await?;
        let id = devices["devices"].as_array().into_iter().flatten().find(|d| d["name"] == crate::soloist::DEVICE_NAME).and_then(|d| d["id"].as_str()).ok_or("the Soloist isn't among this account's devices")?.to_owned();
        let body = match from {
            Some(uri) => serde_json::json!({ "context_uri": context, "offset": { "uri": uri } }),
            None => serde_json::json!({ "context_uri": context }),
        };
        self.write(reqwest::Method::PUT, &format!("me/player/play?device_id={id}"), body).await
    }

    /// Plays one song on the Soloist from `position_ms`.
    pub fn resume(&self, backend: &crate::backend::Backend, uri: String, position_ms: u32) {
        let me = self.clone();
        backend.spawn(async move {
            let result = async {
                let devices = me.get("me/player/devices").await?;
                let id = devices["devices"].as_array().into_iter().flatten().find(|d| d["name"] == crate::soloist::DEVICE_NAME).and_then(|d| d["id"].as_str()).ok_or("the Soloist isn't among this account's devices")?.to_owned();
                me.write(reqwest::Method::PUT, &format!("me/player/play?device_id={id}"), serde_json::json!({ "uris": [uri], "position_ms": position_ms })).await
            }
            .await;
            if let Err(e) = result {
                log::warn!("spotify resume: {e}");
            }
        });
    }

    /// Puts a song in Spotify's queue, after the songs already queued.
    pub fn enqueue(&self, backend: &crate::backend::Backend, uri: String) {
        let me = self.clone();
        backend.spawn(async move {
            let result = async {
                let devices = me.get("me/player/devices").await?;
                let id = devices["devices"].as_array().into_iter().flatten().find(|d| d["name"] == crate::soloist::DEVICE_NAME).and_then(|d| d["id"].as_str()).ok_or("the Soloist isn't among this account's devices")?.to_owned();
                me.write(reqwest::Method::POST, &format!("me/player/queue?uri={uri}&device_id={id}"), serde_json::Value::Null).await
            }
            .await;
            if let Err(e) = result {
                log::warn!("spotify queue: {e}");
            }
        });
    }

    /// A song seen in a list here (opened, found, played lately, an artist's), for what the
    /// player doesn't say: its artists' and album's uris.
    pub fn known_song(&self, uri: &str) -> Option<Song> {
        let opened = self.opened().and_then(|(_, s)| s).unwrap_or_default();
        let found = self.found().and_then(|(_, s)| s).unwrap_or_default();
        let top = self.artist().and_then(|(_, a)| a).map(|a| a.top).unwrap_or_default();
        let recent = self.recent().unwrap_or_default();
        [opened, found, top, recent].into_iter().flatten().find(|s| s.uri == uri && !s.artists.is_empty())
    }

    /// The account's player (`me/player`): None with nothing playing anywhere (204) or on an error.
    pub async fn player(&self) -> Option<serde_json::Value> {
        let token = self.access_token().await.ok()?;
        let resp = crate::proxy::http().get("https://api.spotify.com/v1/me/player").bearer_auth(token).send().await.ok()?;
        if resp.status() != reqwest::StatusCode::OK {
            return None;
        }
        resp.json().await.ok()
    }

    /// Plays, pauses or skips on whichever device is playing: `play`, `pause`, `next`, `previous`.
    pub fn control(&self, backend: &crate::backend::Backend, what: &'static str) {
        let me = self.clone();
        backend.spawn(async move {
            let method = if matches!(what, "next" | "previous") { reqwest::Method::POST } else { reqwest::Method::PUT };
            if let Err(e) = me.write(method, &format!("me/player/{what}"), serde_json::Value::Null).await {
                log::warn!("spotify {what}: {e}");
            }
        });
    }

    /// PUT, POST or DELETE on the Web API, with a JSON body.
    async fn write(&self, method: reqwest::Method, path: &str, body: serde_json::Value) -> Result<(), String> {
        let token = self.access_token().await?;
        let resp = crate::proxy::http().request(method, format!("https://api.spotify.com/v1/{path}")).bearer_auth(token).json(&body).send().await.map_err(err)?;
        if resp.status().is_success() { Ok(()) } else { Err(format!("Spotify answered {} for {path}", resp.status())) }
    }

    /// Whether the song is liked, once known (see `check_liked`).
    pub fn is_liked(&self, uri: &str) -> Option<bool> {
        self.liked.lock().unwrap().get(uri).copied()
    }

    /// Finds out whether the song is liked, unless that's known.
    pub fn check_liked(&self, backend: &crate::backend::Backend, uri: String) {
        if self.is_liked(&uri).is_some() {
            return;
        }
        let me = self.clone();
        let wake = backend.clone();
        backend.spawn(async move {
            match me.get(&format!("me/library/contains?uris={uri}")).await {
                Ok(v) => {
                    me.liked.lock().unwrap().insert(uri, v[0].as_bool().unwrap_or(false));
                    wake.wake();
                }
                Err(e) => log::warn!("spotify liked: {e}"),
            }
        });
    }

    /// Whether each of these songs is liked, asked 40 at a time, for the hearts in a list.
    async fn fetch_liked(&self, uris: Vec<String>) {
        let unknown: Vec<String> = uris.into_iter().filter(|u| self.is_liked(u).is_none()).collect();
        for chunk in unknown.chunks(40) {
            match self.get(&format!("me/library/contains?uris={}", chunk.join(","))).await {
                Ok(v) => {
                    let mut liked = self.liked.lock().unwrap();
                    for (u, on) in chunk.iter().zip(v.as_array().into_iter().flatten()) {
                        liked.insert(u.clone(), on.as_bool().unwrap_or(false));
                    }
                }
                Err(e) => return log::warn!("spotify liked: {e}"),
            }
        }
    }

    /// Likes or unlikes the song: shown at once, put back if Spotify refuses.
    pub fn set_liked(&self, backend: &crate::backend::Backend, uri: String, like: bool) {
        let before = self.liked.lock().unwrap().insert(uri.clone(), like);
        let me = self.clone();
        let wake = backend.clone();
        backend.spawn(async move {
            let method = if like { reqwest::Method::PUT } else { reqwest::Method::DELETE };
            if let Err(e) = me.write(method, &format!("me/library?uris={uri}"), serde_json::json!({})).await {
                log::warn!("spotify like: {e}");
                let mut liked = me.liked.lock().unwrap();
                match before {
                    Some(b) => liked.insert(uri, b),
                    None => liked.remove(&uri),
                };
            }
            wake.wake();
        });
    }

    fn save_refresh(&self, refresh: &str) {
        // An empty one would delete the saved sign-in.
        if !refresh.is_empty()
            && let Err(e) = crate::vault::set(VAULT, &self.data_dir, refresh.as_bytes())
        {
            log::warn!("spotify sign-in not saved: {e}");
        }
    }
}

/// A saved album, as `me/albums` gives it: its artists where a playlist has its owner.
fn album(a: &serde_json::Value) -> Option<List> {
    Some(List {
        name: a["name"].as_str()?.to_owned(),
        uri: a["uri"].as_str()?.to_owned(),
        owner: a["artists"].as_array().into_iter().flatten().filter_map(|x| x["name"].as_str()).collect::<Vec<_>>().join(", "),
        cover: a["images"].as_array().and_then(|i| i.first()).and_then(|i| i["url"].as_str()).map(str::to_owned),
    })
}

/// A playlist's embed page (`open.spotify.com/embed/playlist/…`), read without signing
/// in: its name, cover and first songs, in the page's `__NEXT_DATA__`.
async fn embed(id: &str) -> Result<(List, Vec<Song>), String> {
    let html = crate::proxy::http()
        .get(format!("https://open.spotify.com/embed/playlist/{id}"))
        .header("user-agent", "Mozilla/5.0")
        .send()
        .await
        .and_then(reqwest::Response::error_for_status)
        .map_err(err)?
        .text()
        .await
        .map_err(err)?;
    parse_embed(&html).ok_or_else(|| "no data in the embed page".to_owned())
}

fn parse_embed(html: &str) -> Option<(List, Vec<Song>)> {
    let start = html.find(r#"<script id="__NEXT_DATA__" type="application/json">"#)?;
    let rest = &html[start..];
    let json = &rest[rest.find('>')? + 1..rest.find("</script>")?];
    let v: serde_json::Value = serde_json::from_str(json).ok()?;
    let e = &v["props"]["pageProps"]["state"]["data"]["entity"];
    let list = List {
        name: e["name"].as_str().or(e["title"].as_str())?.to_owned(),
        uri: e["uri"].as_str()?.to_owned(),
        owner: "Spotify".to_owned(),
        cover: e["coverArt"]["sources"].as_array().and_then(|s| s.first()).and_then(|s| s["url"].as_str()).map(str::to_owned),
    };
    let songs = e["trackList"].as_array().into_iter().flatten().filter_map(|t| Some(Song {
        name: t["title"].as_str()?.to_owned(),
        uri: t["uri"].as_str().filter(|u| u.starts_with("spotify:track:"))?.to_owned(),
        // The artists come apart with a no-break space.
        artist: t["subtitle"].as_str().unwrap_or_default().replace('\u{a0}', " "),
        album: String::new(),
        duration_ms: t["duration"].as_u64().unwrap_or(0) as u32,
        cover: None,
        artists: Vec::new(),
        album_uri: String::new(),
        explicit: t["isExplicit"].as_bool().unwrap_or(false),
    })).collect();
    Some((list, songs))
}

/// A playlist as `me/playlists` gives it; null entries come for ones since removed.
fn list(p: &serde_json::Value) -> Option<List> {
    Some(List {
        name: p["name"].as_str()?.to_owned(),
        uri: p["uri"].as_str()?.to_owned(),
        owner: p["owner"]["display_name"].as_str().unwrap_or_default().to_owned(),
        // The first is the biggest.
        cover: p["images"].as_array().and_then(|i| i.first()).and_then(|i| i["url"].as_str()).map(str::to_owned),
    })
}

/// A song as a list's items give it; local files and episodes have no `spotify:track:` and are left out.
fn song(t: &serde_json::Value) -> Option<Song> {
    let uri = t["uri"].as_str().filter(|u| u.starts_with("spotify:track:"))?;
    Some(Song {
        name: t["name"].as_str()?.to_owned(),
        uri: uri.to_owned(),
        artist: t["artists"].as_array().into_iter().flatten().filter_map(|a| a["name"].as_str()).collect::<Vec<_>>().join(", "),
        album: t["album"]["name"].as_str().unwrap_or_default().to_owned(),
        duration_ms: t["duration_ms"].as_u64().unwrap_or(0) as u32,
        cover: t["album"]["images"].as_array().and_then(|i| i.first()).and_then(|i| i["url"].as_str()).map(str::to_owned),
        artists: t["artists"].as_array().into_iter().flatten().filter_map(|a| Some((a["name"].as_str()?.to_owned(), a["uri"].as_str()?.to_owned()))).collect(),
        album_uri: t["album"]["uri"].as_str().unwrap_or_default().to_owned(),
        explicit: t["explicit"].as_bool().unwrap_or(false),
    })
}

fn err(e: impl std::fmt::Display) -> String {
    e.to_string()
}

/// Not every renewal brings a new refresh token: librespot gives "" then, and the old one still works.
fn keep_refresh(mut token: OAuthToken, previous: &str) -> OAuthToken {
    if token.refresh_token.is_empty() {
        token.refresh_token = previous.to_owned();
    }
    token
}

/// A Spotify Client ID is 32 hex digits.
pub fn check_client_id(id: &str) -> Result<(), String> {
    match id.len() {
        0 => Err(crate::tr!("spotify-client-id-empty").to_owned()),
        32 if id.chars().all(|c| c.is_ascii_hexdigit()) => Ok(()),
        32 => Err(crate::tr!("spotify-client-id-not-hex").to_owned()),
        n => Err(crate::tr!("spotify-client-id-length", count = n as i64)),
    }
}

#[cfg(test)]
mod tests {
    use librespot_oauth::OAuthToken;
    use std::time::Instant;

    /// `CYDER_LIVE=<data dir with spotify-session> cargo test spotify_session_comes_back -- --ignored --nocapture`
    #[tokio::test]
    #[ignore = "needs a Spotify account"]
    async fn spotify_session_comes_back() {
        let me = super::Spotify::new(std::path::Path::new(&std::env::var("CYDER_LIVE").unwrap()));
        let first = me.live_session().await.expect("connects with the saved credentials");
        first.shutdown();
        assert!(me.session().is_none());
        // Two pages at once, as clicking around does.
        let (songs, artist) = tokio::join!(me.fetch_songs("spotify:playlist:37i9dQZF1EP6YuccBxUcC1"), me.fetch_artist("spotify:artist:2ziB7fzrXBoh1HUPS6sVFn"));
        let (songs, artist) = (songs.unwrap(), artist.unwrap());
        println!("daylist: {} songs; {}: {} top, {} albums", songs.len(), artist.name, artist.top.len(), artist.albums.len());
        assert!(!songs.is_empty() && songs.iter().all(|s| !s.artists.is_empty()) && !artist.top.is_empty() && !artist.albums.is_empty());
    }

    #[test]
    fn empty_refresh_keeps_previous() {
        let token = |r: &str| OAuthToken { access_token: "a".into(), refresh_token: r.into(), expires_at: Instant::now(), token_type: String::new(), scopes: vec![] };
        assert_eq!(super::keep_refresh(token(""), "old").refresh_token, "old");
        assert_eq!(super::keep_refresh(token("new"), "old").refresh_token, "new");
    }

    #[test]
    fn reads_a_playlist_and_skips_a_removed_one() {
        let p = serde_json::json!({"name": "Mix", "uri": "spotify:playlist:x", "owner": {"display_name": "gabs"}, "images": [{"url": "big"}, {"url": "small"}]});
        let l = super::list(&p).unwrap();
        assert_eq!((l.name.as_str(), l.uri.as_str(), l.owner.as_str(), l.cover.as_deref()), ("Mix", "spotify:playlist:x", "gabs", Some("big")));
        assert!(super::list(&serde_json::Value::Null).is_none());
    }

    #[test]
    fn reads_a_song_and_leaves_out_local_files() {
        let t = serde_json::json!({"name": "S", "uri": "spotify:track:1", "duration_ms": 61000, "artists": [{"name": "A"}, {"name": "B"}], "album": {"name": "Al", "images": [{"url": "big"}, {"url": "small"}]}});
        let s = super::song(&t).unwrap();
        assert_eq!((s.artist.as_str(), s.album.as_str(), s.cover.as_deref(), s.duration_ms), ("A, B", "Al", Some("big"), 61000));
        assert!(super::song(&serde_json::json!({"name": "x", "uri": "spotify:local:a:b:c:1"})).is_none());
    }

    #[test]
    fn reads_an_embed_page() {
        let html = r#"<html><script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"state":{"data":{"entity":{"name":"Festa","uri":"spotify:playlist:p","coverArt":{"sources":[{"url":"c"}]},"trackList":[{"title":"S","uri":"spotify:track:t","subtitle":"A,\u00a0B","duration":160000}]}}}}}}</script></html>"#;
        let (list, songs) = super::parse_embed(html).unwrap();
        assert_eq!((list.name.as_str(), list.uri.as_str(), list.cover.as_deref()), ("Festa", "spotify:playlist:p", Some("c")));
        assert_eq!((songs[0].artist.as_str(), songs[0].duration_ms), ("A, B", 160000));
        assert!(super::parse_embed("<html></html>").is_none());
    }

    #[test]
    fn checks_client_id() {
        assert!(super::check_client_id("2c38327a19a54c4f88c2b89af901246d").is_ok());
        assert!(super::check_client_id("2c38327a19a54c4f88c2b89af901246").is_err());
        assert!(super::check_client_id("zc38327a19a54c4f88c2b89af901246d").is_err());
        assert!(super::check_client_id("").is_err());
    }
}
