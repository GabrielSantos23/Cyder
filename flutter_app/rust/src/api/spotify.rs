//! The user's Spotify account, for the screens (see `spotify_session`).

use flutter_rust_bridge::frb;
use polyhrome_provider_spotify::CatalogItem;

use super::core::{to_track, Track, META, RT};
use super::library::SongLyrics;
use crate::frb_generated::StreamSink;
use crate::spotify_session as session;

/// An album, playlist or artist of Spotify.
#[frb]
#[derive(Debug, Clone)]
pub struct SpotifyItem {
    pub id: String,
    /// `album` | `single` | `ep` | `playlist` | `artist`
    pub kind: String,
    /// Empty for the liked songs (id `collection`).
    pub name: String,
    pub by: String,
    pub artwork: Option<String>,
    pub year: Option<i32>,
    /// The user may add songs to this playlist (only known in their library).
    #[frb(default = false)]
    pub can_edit: bool,
}

#[derive(Debug, Clone)]
pub struct SpotifySearch {
    pub tracks: Vec<Track>,
    pub artists: Vec<SpotifyItem>,
    pub albums: Vec<SpotifyItem>,
    pub playlists: Vec<SpotifyItem>,
}

#[derive(Debug, Clone)]
pub struct SpotifyCollection {
    pub item: SpotifyItem,
    pub tracks: Vec<Track>,
}

/// A titled row of the user's Spotify home.
#[derive(Debug, Clone)]
pub struct SpotifyShelf {
    pub title: String,
    pub items: Vec<SpotifyItem>,
}

/// A Spotify app or speaker of the account that is online now.
#[derive(Debug, Clone, PartialEq)]
pub struct SpotifyDevice {
    pub id: String,
    pub name: String,
    /// `computer` | `phone` | `tv` | `speaker`
    pub kind: String,
    /// Playback belongs to it, playing or paused.
    pub active: bool,
    /// 0 to 1; `None` when it cannot be changed from here.
    pub volume: Option<f64>,
}

/// What the account plays, on any of its devices.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct SpotifyPlayback {
    pub devices: Vec<SpotifyDevice>,
    pub playing: bool,
    pub uri: String,
    pub title: String,
    pub artist: String,
    pub artwork: Option<String>,
    pub duration_sec: f64,
    /// Where the song was when this was reported.
    pub position_sec: f64,
}

fn item(c: CatalogItem) -> SpotifyItem {
    SpotifyItem { id: c.id, kind: c.kind, name: c.name, by: c.by, artwork: c.artwork, year: c.year, can_edit: c.can_edit }
}

fn items(l: Vec<CatalogItem>) -> Vec<SpotifyItem> {
    l.into_iter().map(item).collect()
}

/// Where the login is kept; returns the user already signed in.
pub fn spotify_init(dir: String) -> Option<String> {
    session::init(dir)
}

/// Opens Spotify's sign-in page in the browser and waits for it.
pub async fn spotify_login() -> anyhow::Result<String> {
    RT.spawn(session::login()).await?
}

pub async fn spotify_logout() -> anyhow::Result<()> {
    RT.spawn(session::logout()).await?;
    Ok(())
}

/// Makes search, artists, radios and charts come from Spotify only.
#[flutter_rust_bridge::frb(sync)]
pub fn spotify_set_active(active: bool) {
    session::set_active(active);
}

/// Sets the language of the names Spotify writes itself: English, or Portuguese.
#[flutter_rust_bridge::frb(sync)]
pub fn spotify_set_english(english: bool) {
    session::set_english(english);
}

pub async fn spotify_search(query: String) -> anyhow::Result<SpotifySearch> {
    let s = RT.spawn(async move { session::search(&query).await }).await??;
    Ok(SpotifySearch {
        tracks: s.tracks.into_iter().map(to_track).collect(),
        artists: items(s.artists),
        albums: items(s.albums),
        playlists: items(s.playlists),
    })
}

/// What Spotify recommends to the user, as in the home of its own app.
pub async fn spotify_home(time_zone: String) -> anyhow::Result<Vec<SpotifyShelf>> {
    let shelves = RT.spawn(async move { session::home(&time_zone).await }).await??;
    Ok(shelves.into_iter().map(|s| SpotifyShelf { title: s.title, items: items(s.items) }).collect())
}

/// An album or playlist with its tracks.
pub async fn spotify_open(kind: String, id: String) -> anyhow::Result<SpotifyCollection> {
    let (i, tracks) = RT.spawn(async move { session::open(&kind, &id).await }).await??;
    Ok(SpotifyCollection { item: item(i), tracks })
}

pub async fn spotify_playlists() -> anyhow::Result<Vec<SpotifyItem>> {
    Ok(items(RT.spawn(session::playlists()).await??))
}

pub async fn spotify_artist_albums(name: String) -> anyhow::Result<Vec<SpotifyItem>> {
    Ok(items(RT.spawn(async move { session::artist_albums(&name).await }).await??))
}

/// The playlists Spotify recommends on the artist's page.
pub async fn spotify_artist_playlists(name: String) -> anyhow::Result<Vec<SpotifyItem>> {
    Ok(items(RT.spawn(async move { session::artist_playlists(&name).await }).await??))
}

/// Ids of the liked songs of the account.
pub async fn spotify_liked_ids() -> anyhow::Result<Vec<String>> {
    RT.spawn(session::liked_ids()).await?
}

/// Likes songs on the account, or takes the likes back.
pub async fn spotify_set_liked(ids: Vec<String>, liked: bool) -> anyhow::Result<()> {
    RT.spawn(async move { session::set_liked(&ids, liked).await }).await?
}

/// Puts songs at the end of a playlist of the account, except those already in it;
/// returns how many went in.
pub async fn spotify_add_to_playlist(playlist: String, ids: Vec<String>) -> anyhow::Result<u32> {
    Ok(RT.spawn(async move { session::add_to_playlist(&playlist, &ids).await }).await?? as u32)
}

/// The Spotify track id of any song the app knows, or `None` when Spotify lacks it.
pub async fn spotify_match(source: String, id: String) -> anyhow::Result<Option<String>> {
    if source == "spotify" {
        return Ok(Some(id));
    }
    let key = format!("{source}:{id}");
    let meta = META.lock().unwrap_or_else(|p| p.into_inner()).get(&key).cloned();
    let Some((title, artist, dur)) = meta else { return Ok(None) };
    RT.spawn(async move { session::match_id(&key, &title, &artist, dur).await }).await?
}

/// The code of the recording, to find the same one in other services.
pub async fn spotify_isrc(id: String) -> anyhow::Result<Option<String>> {
    RT.spawn(async move { session::isrc(&id).await }).await?
}

/// The lyrics Spotify itself shows; fails when it has none.
pub async fn spotify_lyrics(id: String) -> anyhow::Result<SongLyrics> {
    RT.spawn(async move { session::lyrics(&id).await }).await?
}

/// The album of a song from any service.
pub async fn spotify_track_album(source: String, id: String, title: String, artist: String, duration_sec: f64) -> anyhow::Result<Option<SpotifyCollection>> {
    let found = RT
        .spawn(async move {
            let id = if source == "spotify" {
                Some(id)
            } else {
                session::match_id(&format!("{source}:{id}"), &title, &artist, duration_sec).await?
            };
            match id {
                Some(id) => session::track_album(&id).await.map(Some),
                None => Ok(None),
            }
        })
        .await??;
    Ok(found.map(|(i, tracks)| SpotifyCollection { item: item(i), tracks }))
}

/// Reports the account's devices and playback at once and on every change, until the
/// login or the connection ends.
pub async fn spotify_watch(sink: StreamSink<SpotifyPlayback>) {
    // An error of a stream function would be uncaught in Dart; there the end is enough.
    if let Ok(Err(e)) = RT.spawn(session::watch(move |p| sink.add(p).is_ok())).await {
        eprintln!("spotify watch: {e}");
    }
}

/// Moves what the account plays to another of its devices.
pub async fn spotify_transfer(device_id: String) -> anyhow::Result<()> {
    RT.spawn(async move { session::transfer(&device_id).await }).await?
}

/// Sends `pause`, `resume`, `skip_next`, `skip_prev` or `seek_to` (`value` in milliseconds)
/// to another device of the account.
pub async fn spotify_control(device_id: String, command: String, value: Option<i64>) -> anyhow::Result<()> {
    RT.spawn(async move { session::control(&device_id, &command, value).await }).await?
}

/// Sets the volume (0 to 1) of another device of the account.
pub async fn spotify_set_volume(device_id: String, volume: f64) -> anyhow::Result<()> {
    RT.spawn(async move { session::set_volume(&device_id, volume).await }).await?
}
