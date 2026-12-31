//! The user's Spotify account, for the screens (see `spotify_session`).

use flutter_rust_bridge::frb;
use polyhrome_provider_spotify::{CatalogItem, Episode};

use super::core::{make_spotify_track, to_track, Track, META, RT};
use super::library::SongLyrics;
use crate::frb_generated::StreamSink;
use crate::{spotify_account as account, spotify_session as session};

/// An album, playlist, artist, podcast or audiobook of Spotify.
#[frb]
#[derive(Debug, Clone)]
pub struct SpotifyItem {
    pub id: String,
    /// `album` | `single` | `ep` | `playlist` | `artist` | `show` | `audiobook`, and `folder`
    /// in the library.
    pub kind: String,
    /// Empty for the liked songs (id `collection`).
    pub name: String,
    pub by: String,
    pub artwork: Option<String>,
    pub year: Option<i32>,
    /// The user may add songs to this playlist (only known in their library).
    #[frb(default = false)]
    pub can_edit: bool,
    /// The user made this playlist (only known in their library).
    #[frb(default = false)]
    pub own: bool,
    /// Id of the folder it is in; empty at the top of the library.
    #[frb(default = "")]
    pub folder: String,
}

#[derive(Debug, Clone)]
pub struct SpotifySearch {
    pub tracks: Vec<Track>,
    pub artists: Vec<SpotifyItem>,
    pub albums: Vec<SpotifyItem>,
    pub playlists: Vec<SpotifyItem>,
    pub shows: Vec<SpotifyItem>,
    pub episodes: Vec<SpotifyEpisode>,
}

/// An episode of a podcast, or a chapter of an audiobook.
#[derive(Debug, Clone)]
pub struct SpotifyEpisode {
    /// Plays like any song; its id starts with `episode:`.
    pub track: Track,
    pub description: String,
    /// `yyyy-mm-dd`; empty for a chapter.
    pub date: String,
    /// Where the user stopped.
    pub resume_sec: f64,
    pub finished: bool,
    /// False for what the account must pay for.
    pub playable: bool,
}

/// A podcast or an audiobook.
#[derive(Debug, Clone)]
pub struct SpotifyShow {
    pub item: SpotifyItem,
    pub description: String,
    pub saved: bool,
    pub episodes: Vec<SpotifyEpisode>,
    /// How many there are, loaded or not.
    pub total: u32,
}

/// A genre, mood or chart to browse.
#[derive(Debug, Clone)]
pub struct SpotifyCategory {
    pub uri: String,
    pub title: String,
    pub artwork: Option<String>,
    /// `#rrggbb`
    pub color: String,
}

#[derive(Debug, Clone)]
pub struct SpotifyBrowsePage {
    pub title: String,
    pub shelves: Vec<SpotifyShelf>,
    pub categories: Vec<SpotifyCategory>,
}

/// Someone who took part in a song.
#[derive(Debug, Clone)]
pub struct SpotifyCredit {
    pub name: String,
    pub role: String,
    /// The heading they go under.
    pub group: String,
    /// They have an artist page.
    pub artist: bool,
}

#[derive(Debug, Clone)]
pub struct SpotifyCredits {
    pub people: Vec<SpotifyCredit>,
    /// The labels that released it.
    pub sources: Vec<String>,
}

#[derive(Debug, Clone)]
pub struct SpotifyConcert {
    /// Its page on Spotify's site.
    pub url: String,
    pub title: String,
    pub city: String,
    /// ISO time at the venue.
    pub date: String,
}

/// What a friend heard last.
#[derive(Debug, Clone)]
pub struct SpotifyFriend {
    pub name: String,
    pub image: Option<String>,
    pub track: Track,
    pub at_ms: i64,
}

/// A session where friends hear and choose the music together.
#[derive(Debug, Clone)]
pub struct SpotifyJam {
    pub id: String,
    pub link: String,
    pub members: Vec<String>,
    /// The user started it.
    pub host: bool,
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
    pub shuffle: bool,
    pub repeat: bool,
    pub repeat_one: bool,
}

fn item(c: CatalogItem) -> SpotifyItem {
    SpotifyItem { id: c.id, kind: c.kind, name: c.name, by: c.by, artwork: c.artwork, year: c.year, can_edit: c.can_edit, own: false, folder: String::new() }
}

fn items(l: Vec<CatalogItem>) -> Vec<SpotifyItem> {
    l.into_iter().map(item).collect()
}

fn episode(e: Episode) -> SpotifyEpisode {
    SpotifyEpisode {
        track: make_spotify_track(format!("episode:{}", e.id), e.title, e.show, e.artwork, e.duration_sec),
        description: e.description,
        date: e.date,
        resume_sec: e.resume_sec,
        finished: e.finished,
        playable: e.playable,
    }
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
        shows: items(s.shows),
        episodes: s.episodes.into_iter().map(episode).collect(),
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

/// The liked songs, then every playlist, folder, album, artist and show the user saved.
pub async fn spotify_library() -> anyhow::Result<Vec<SpotifyItem>> {
    let all = RT.spawn(session::library()).await??;
    Ok(all.into_iter().map(|e| SpotifyItem { own: e.own, folder: e.folder, ..item(e.item) }).collect())
}

/// Saves albums, artists, shows or playlists (`spotify:album:…`) in the library, or takes
/// them out. Taking out a playlist of the user's own deletes it.
pub async fn spotify_set_saved(uris: Vec<String>, saved: bool) -> anyhow::Result<()> {
    RT.spawn(async move { session::set_saved(&uris, saved).await }).await?
}

/// Returns the id of the new playlist.
pub async fn spotify_create_playlist(name: String) -> anyhow::Result<String> {
    RT.spawn(async move { account::create_playlist(&name).await }).await?
}

pub async fn spotify_rename_playlist(playlist: String, name: String) -> anyhow::Result<()> {
    RT.spawn(async move { account::rename_playlist(&playlist, &name).await }).await?
}

pub async fn spotify_remove_from_playlist(playlist: String, ids: Vec<String>) -> anyhow::Result<()> {
    RT.spawn(async move { account::remove_from_playlist(&playlist, &ids).await }).await?
}

/// Puts the song `id` where the song `target` is.
pub async fn spotify_move_in_playlist(playlist: String, id: String, target: String) -> anyhow::Result<()> {
    RT.spawn(async move { account::move_in_playlist(&playlist, &id, &target).await }).await?
}

pub async fn spotify_create_folder(name: String) -> anyhow::Result<()> {
    RT.spawn(async move { account::create_folder(&name).await }).await?
}

/// The playlists inside stay in the library.
pub async fn spotify_delete_folder(folder: String) -> anyhow::Result<()> {
    RT.spawn(async move { account::delete_folder(&folder).await }).await?
}

/// An empty `folder` takes the playlist out of the one it is in.
pub async fn spotify_move_to_folder(playlist: String, folder: String) -> anyhow::Result<()> {
    RT.spawn(async move { account::move_to_folder(&playlist, &folder).await }).await?
}

/// A link that lets who opens it change the playlist; it works for a week.
pub async fn spotify_collaborate_link(playlist: String) -> anyhow::Result<String> {
    RT.spawn(async move { account::collaborate_link(&playlist).await }).await?
}

/// The start of the browse area without `uri`, or one of its categories.
pub async fn spotify_browse(uri: Option<String>) -> anyhow::Result<SpotifyBrowsePage> {
    let p = RT.spawn(async move { session::browse(uri.as_deref()).await }).await??;
    Ok(SpotifyBrowsePage {
        title: p.title,
        shelves: p.shelves.into_iter().map(|s| SpotifyShelf { title: s.title, items: items(s.items) }).collect(),
        categories: p
            .categories
            .into_iter()
            .map(|c| SpotifyCategory { uri: c.uri, title: c.title, artwork: c.artwork, color: c.color })
            .collect(),
    })
}

/// A podcast or audiobook with its first episodes.
pub async fn spotify_show(id: String) -> anyhow::Result<SpotifyShow> {
    let s = RT.spawn(async move { session::show(&id).await }).await??;
    let kind = if s.audiobook { "audiobook" } else { "show" };
    Ok(SpotifyShow {
        item: item(CatalogItem {
            id: s.id,
            kind: kind.into(),
            name: s.title,
            by: s.by,
            artwork: s.artwork,
            year: None,
            can_edit: false,
        }),
        description: s.description,
        saved: s.saved,
        episodes: s.episodes.into_iter().map(episode).collect(),
        total: s.total as u32,
    })
}

/// The next episodes of a show, from the one at `offset`.
pub async fn spotify_episodes(show: String, audiobook: bool, offset: u32) -> anyhow::Result<Vec<SpotifyEpisode>> {
    let found = RT.spawn(async move { session::episodes(&show, audiobook, offset as usize).await }).await??.0;
    Ok(found.into_iter().map(episode).collect())
}

pub async fn spotify_credits(id: String) -> anyhow::Result<SpotifyCredits> {
    let (people, sources) = RT.spawn(async move { session::credits(&id).await }).await??;
    Ok(SpotifyCredits {
        people: people
            .into_iter()
            .map(|c| SpotifyCredit { name: c.name, role: c.role, group: c.group, artist: c.artist })
            .collect(),
        sources,
    })
}

/// The artist's next concerts, soonest first.
pub async fn spotify_concerts(name: String) -> anyhow::Result<Vec<SpotifyConcert>> {
    let found = RT.spawn(async move { session::concerts(&name).await }).await??;
    Ok(found.into_iter().map(|c| SpotifyConcert { url: c.url, title: c.title, city: c.city, date: c.date }).collect())
}

/// What the user's friends heard last, newest first.
pub async fn spotify_friends() -> anyhow::Result<Vec<SpotifyFriend>> {
    RT.spawn(account::friends()).await?
}

/// The link that starts a Blend with who opens it.
pub async fn spotify_blend_link() -> anyhow::Result<String> {
    RT.spawn(account::blend_link()).await?
}

/// The Jam the user is in.
pub async fn spotify_jam() -> anyhow::Result<Option<SpotifyJam>> {
    RT.spawn(account::jam_now()).await?
}

pub async fn spotify_jam_start() -> anyhow::Result<SpotifyJam> {
    RT.spawn(account::jam_start()).await?
}

pub async fn spotify_jam_join(link: String) -> anyhow::Result<SpotifyJam> {
    RT.spawn(async move { account::jam_join(&link).await }).await?
}

/// Ends the Jam when the user is its `host`.
pub async fn spotify_jam_leave(id: String, host: bool) -> anyhow::Result<()> {
    RT.spawn(async move { account::jam_leave(&id, host).await }).await?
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

/// Sends `pause`, `resume`, `skip_next`, `skip_prev`, `seek_to` (`value` in milliseconds),
/// `set_shuffling_context`, `set_repeating_context` or `set_repeating_track` (`value` 0 or 1)
/// to another device of the account.
pub async fn spotify_control(device_id: String, command: String, value: Option<i64>) -> anyhow::Result<()> {
    RT.spawn(async move { session::control(&device_id, &command, value).await }).await?
}

/// Sets the volume (0 to 1) of another device of the account.
pub async fn spotify_set_volume(device_id: String, volume: f64) -> anyhow::Result<()> {
    RT.spawn(async move { session::set_volume(&device_id, volume).await }).await?
}
