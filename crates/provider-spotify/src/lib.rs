//! `provider-spotify` — fast, keyless Spotify catalog & metadata source.
//!
//! Model (Spotube-style):
//! * **Catalog & Search**: anonymous token extracted from Spotify's public embed
//!   page + Pathfinder GraphQL (`searchTracks`), with automatic 401 token refresh,
//!   in-memory TTL search cache (<1 ms repeat hits), short circuit breaker for
//!   blocked networks, and optional `SPOTIFY_CLIENT_ID`/`SPOTIFY_CLIENT_SECRET`
//!   REST v1 fallback.
//! * **Full-length playback**: handled by the player's `substitute()` via native
//!   YouTube / SoundCloud / Bandcamp; `stream_source()` remains available for
//!   explicit 30-second embed preview inspection only.

use std::collections::{HashMap, HashSet, VecDeque};
use std::net::IpAddr;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering as AtomicOrdering};
use std::sync::{LazyLock, Mutex as StdMutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

mod pages;
pub use pages::*;

use polyhrome_shared::{ArtistProfile, ProviderError, SearchCandidate};
use serde_json::Value;

const UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) \
                  Chrome/131.0.0.0 Safari/537.36";
const EMBED_TRACK: &str = "11dFghVXANMlKmJXsNCbNl";
const GQL_ENDPOINT: &str = "https://api-partner.spotify.com/pathfinder/v2/query";
const SEARCH_TRACKS_HASH: &str =
    "bc1ca2fcd0ba1013a0fc88e6cc4f190af501851e3dafd3e1ef85840297694428";

const SEARCH_CACHE_MAX: usize = 64;
const SEARCH_CACHE_TTL: Duration = Duration::from_secs(180);
const ARTIST_CACHE_MAX: usize = 32;
const ARTIST_CACHE_TTL: Duration = Duration::from_secs(300);
const CIRCUIT_BREAK_FOR: Duration = Duration::from_secs(60);
const POLITE_PAGE_DELAY: Duration = Duration::from_millis(150);
const MAX_ARTIST_EXTRA_PAGES: usize = 3;

fn sp_redirect_policy() -> reqwest::redirect::Policy {
    reqwest::redirect::Policy::custom(|attempt| {
        if attempt.previous().len() >= 5 {
            return attempt.error("too many redirects");
        }
        let u = attempt.url();
        if u.scheme() != "https" || !u.username().is_empty() || u.password().is_some() || u.port().is_some() {
            return attempt.error("blocked redirect scheme or port");
        }
        let Some(host) = u.host_str() else {
            return attempt.error("missing redirect host");
        };
        let h = host.to_ascii_lowercase();
        let allowed = h == "spotify.com"
            || h.ends_with(".spotify.com")
            || h == "scdn.co"
            || h.ends_with(".scdn.co")
            || h == "spotifycdn.com"
            || h.ends_with(".spotifycdn.com");
        if !allowed || h.starts_with('[') || h.parse::<IpAddr>().is_ok() {
            return attempt.error("blocked Spotify redirect host");
        }
        attempt.follow()
    })
}

static CLIENT: LazyLock<reqwest::Client> = LazyLock::new(|| {
    reqwest::Client::builder()
        .connect_timeout(Duration::from_secs(6))
        .timeout(Duration::from_secs(12))
        .pool_idle_timeout(Duration::from_secs(90))
        .tcp_nodelay(true)
        .redirect(sp_redirect_policy())
        .user_agent(UA)
        .build()
        .expect("provider-spotify HTTP client")
});

#[derive(Clone)]
struct CachedToken {
    value: String,
    expires_at: Instant,
}

/// Cached anonymous embed token (works with Pathfinder GQL).
static ANON_TOKEN: LazyLock<StdMutex<Option<CachedToken>>> =
    LazyLock::new(|| StdMutex::new(None));
/// Cached dev-app `client_credentials` token (works with REST v1 `/v1/search`).
static REST_TOKEN: LazyLock<StdMutex<Option<CachedToken>>> =
    LazyLock::new(|| StdMutex::new(None));
type SearchCacheEntry = (String, Vec<SearchCandidate>, Instant);
type ArtistCacheEntry = (String, ArtistProfile, Instant);

/// Bounded TTL cache for search queries so repeated queries & chip switches are instant (<1 ms).
static SEARCH_CACHE: LazyLock<StdMutex<VecDeque<SearchCacheEntry>>> =
    LazyLock::new(|| StdMutex::new(VecDeque::new()));
/// Bounded TTL cache for full Spotify artist profiles.
static ARTIST_CACHE: LazyLock<StdMutex<VecDeque<ArtistCacheEntry>>> =
    LazyLock::new(|| StdMutex::new(VecDeque::new()));

/// Short circuit breaker for `search_tracks_fast` (used in `"all"` search mode) so
/// networks where Spotify is geo-blocked never stall SoundCloud/YouTube results.
static CONSEC_NET_FAILS: AtomicU32 = AtomicU32::new(0);
static SKIP_UNTIL: LazyLock<StdMutex<Option<Instant>>> =
    LazyLock::new(|| StdMutex::new(None));
/// Explicit 60s cooldown after HTTP 429 so we stop hammering Spotify immediately.
static RATE_LIMIT_UNTIL: LazyLock<StdMutex<Option<Instant>>> =
    LazyLock::new(|| StdMutex::new(None));

fn net(e: impl std::fmt::Display) -> ProviderError {
    ProviderError::Network(format!("Spotify: {e}"))
}

fn note_success() {
    CONSEC_NET_FAILS.store(0, AtomicOrdering::Relaxed);
    *SKIP_UNTIL.lock().unwrap_or_else(|p| p.into_inner()) = None;
    *RATE_LIMIT_UNTIL.lock().unwrap_or_else(|p| p.into_inner()) = None;
}

fn note_network_failure() {
    let fails = CONSEC_NET_FAILS.fetch_add(1, AtomicOrdering::Relaxed) + 1;
    if fails >= 2 {
        *SKIP_UNTIL.lock().unwrap_or_else(|p| p.into_inner()) =
            Some(Instant::now() + CIRCUIT_BREAK_FOR);
    }
}

fn open_circuit_breaker_for_rate_limit() {
    let until = Instant::now() + CIRCUIT_BREAK_FOR;
    CONSEC_NET_FAILS.store(2, AtomicOrdering::Relaxed);
    *SKIP_UNTIL.lock().unwrap_or_else(|p| p.into_inner()) = Some(until);
    *RATE_LIMIT_UNTIL.lock().unwrap_or_else(|p| p.into_inner()) = Some(until);
}

fn is_rate_limited() -> bool {
    let mut g = RATE_LIMIT_UNTIL.lock().unwrap_or_else(|p| p.into_inner());
    match *g {
        Some(until) if Instant::now() < until => true,
        Some(_) => {
            *g = None;
            false
        }
        None => false,
    }
}

fn is_circuit_open() -> bool {
    let mut g = SKIP_UNTIL.lock().unwrap_or_else(|p| p.into_inner());
    match *g {
        Some(until) if Instant::now() < until => true,
        Some(_) => {
            *g = None;
            CONSEC_NET_FAILS.store(0, AtomicOrdering::Relaxed);
            false
        }
        None => false,
    }
}

fn classify_http_status(status: u16) -> Option<ProviderError> {
    match status {
        429 => {
            open_circuit_breaker_for_rate_limit();
            Some(ProviderError::Network(
                "Spotify: muitas solicitações (429)".to_string(),
            ))
        }
        403 | 451 => Some(ProviderError::Network(
            "Spotify: indisponível na sua rede (bloqueio geográfico/VPN)".to_string(),
        )),
        _ => None,
    }
}

fn should_fetch_followup_page(page0_len: usize, next_offset: Option<u32>) -> bool {
    next_offset.is_some() && page0_len >= 45
}

fn cache_key(query: &str) -> String {
    query
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase()
}

fn cache_get(key: &str) -> Option<Vec<SearchCandidate>> {
    let mut q = SEARCH_CACHE.lock().unwrap_or_else(|p| p.into_inner());
    let now = Instant::now();
    q.retain(|(_, _, at)| now.duration_since(*at) < SEARCH_CACHE_TTL);
    let pos = q.iter().position(|(k, _, _)| k == key)?;
    let entry = q.remove(pos)?;
    let res = entry.1.clone();
    q.push_back(entry);
    Some(res)
}

fn cache_put(key: String, list: Vec<SearchCandidate>) {
    if key.is_empty() || list.is_empty() {
        return;
    }
    let mut q = SEARCH_CACHE.lock().unwrap_or_else(|p| p.into_inner());
    if let Some(pos) = q.iter().position(|(k, _, _)| k == &key) {
        q.remove(pos);
    }
    while q.len() >= SEARCH_CACHE_MAX {
        q.pop_front();
    }
    q.push_back((key, list, Instant::now()));
}

fn artist_cache_get(key: &str) -> Option<ArtistProfile> {
    let mut q = ARTIST_CACHE.lock().unwrap_or_else(|p| p.into_inner());
    let now = Instant::now();
    q.retain(|(_, _, at)| now.duration_since(*at) < ARTIST_CACHE_TTL);
    let pos = q.iter().position(|(k, _, _)| k == key)?;
    let entry = q.remove(pos)?;
    let res = entry.1.clone();
    q.push_back(entry);
    Some(res)
}

fn artist_cache_put(key: String, profile: ArtistProfile) {
    if key.is_empty() || profile.tracks.is_empty() {
        return;
    }
    let mut q = ARTIST_CACHE.lock().unwrap_or_else(|p| p.into_inner());
    if let Some(pos) = q.iter().position(|(k, _, _)| k == &key) {
        q.remove(pos);
    }
    while q.len() >= ARTIST_CACHE_MAX {
        q.pop_front();
    }
    q.push_back((key, profile, Instant::now()));
}

/// Free dev-app credentials from the environment
/// (developer.spotify.com → Create app → Client ID / Secret).
fn client_creds() -> Option<(String, String)> {
    let id = std::env::var("SPOTIFY_CLIENT_ID").ok()?;
    let secret = std::env::var("SPOTIFY_CLIENT_SECRET").ok()?;
    (!id.is_empty() && !secret.is_empty()).then_some((id, secret))
}

fn get_cached_token(slot: &StdMutex<Option<CachedToken>>) -> Option<String> {
    let guard = slot.lock().unwrap_or_else(|p| p.into_inner());
    guard
        .as_ref()
        .filter(|c| c.expires_at > Instant::now())
        .map(|c| c.value.clone())
}

fn put_cached_token(slot: &StdMutex<Option<CachedToken>>, value: String, ttl: Duration) {
    if let Ok(mut g) = slot.lock() {
        *g = Some(CachedToken {
            value,
            expires_at: Instant::now() + ttl,
        });
    }
}

fn invalidate_token(slot: &StdMutex<Option<CachedToken>>) {
    if let Ok(mut g) = slot.lock() {
        *g = None;
    }
}

/// Anonymous token from a public embed page. No login, API key, or Premium needed.
async fn fetch_anonymous_token() -> Result<(String, Duration), ProviderError> {
    let url = format!("https://open.spotify.com/embed/track/{EMBED_TRACK}");
    let resp = CLIENT
        .get(&url)
        .header("Referer", "https://open.spotify.com/")
        .header("Accept-Language", accept_language())
        .send()
        .await
        .map_err(net)?;
    let status = resp.status();
    if let Some(err) = classify_http_status(status.as_u16()) {
        return Err(err);
    }
    if !status.is_success() {
        return Err(ProviderError::Network(format!(
            "Spotify: embed HTTP {status}"
        )));
    }
    let html = resp.text().await.map_err(net)?;
    embed_session(&html).ok_or_else(|| {
        ProviderError::Network(
            "Spotify: não foi possível obter o token anônimo do embed".to_string(),
        )
    })
}

async fn anonymous_token(force_refresh: bool) -> Result<String, ProviderError> {
    if !force_refresh {
        if let Some(tok) = get_cached_token(&ANON_TOKEN) {
            return Ok(tok);
        }
    } else {
        invalidate_token(&ANON_TOKEN);
    }
    let (tok, ttl) = fetch_anonymous_token().await?;
    let safe_ttl = ttl.max(Duration::from_secs(60));
    put_cached_token(&ANON_TOKEN, tok.clone(), safe_ttl);
    Ok(tok)
}

async fn client_credentials_token(force_refresh: bool) -> Option<String> {
    if !force_refresh {
        if let Some(tok) = get_cached_token(&REST_TOKEN) {
            return Some(tok);
        }
    } else {
        invalidate_token(&REST_TOKEN);
    }
    let (id, secret) = client_creds()?;
    let resp = CLIENT
        .post("https://accounts.spotify.com/api/token")
        .basic_auth(id, Some(secret))
        .form(&[("grant_type", "client_credentials")])
        .send()
        .await
        .ok()?;
    if !resp.status().is_success() {
        return None;
    }
    let v: Value = resp.json().await.ok()?;
    let tok = v.get("access_token")?.as_str()?.to_string();
    let ttl = Duration::from_secs(
        v.get("expires_in")
            .and_then(Value::as_u64)
            .unwrap_or(3600)
            .saturating_sub(120)
            .max(60),
    );
    put_cached_token(&REST_TOKEN, tok.clone(), ttl);
    Some(tok)
}

/// Pre-warms the anonymous embed token and TLS connection pool in the background
/// so the user's very first Spotify search responds in one single RTT (~250-500 ms).
pub async fn prewarm() {
    if get_cached_token(&ANON_TOKEN).is_none() && !is_circuit_open() {
        let _ = anonymous_token(false).await;
    }
}

/// Fast search variant intended for `"all"` multi-provider searches:
/// respects the short circuit breaker, caps total wait to `budget`, and fetches
/// one fast page (up to 35 tracks) so multi-source search stays instant.
pub async fn search_tracks_fast(
    query: &str,
    budget: Duration,
) -> Result<Vec<SearchCandidate>, ProviderError> {
    let key = format!("fast:{}", cache_key(query));
    if query.trim().is_empty() {
        return Ok(Vec::new());
    }
    if let Some(hit) = cache_get(&key) {
        return Ok(hit);
    }
    if let Some(hit) = cache_get(&cache_key(query)) {
        return Ok(hit);
    }
    if is_rate_limited() {
        return Err(ProviderError::Network(
            "Spotify: muitas solicitações (429)".to_string(),
        ));
    }
    if is_circuit_open() {
        return Err(ProviderError::Network(
            "Spotify: ignorado temporariamente (sem rede)".to_string(),
        ));
    }
    match tokio::time::timeout(budget, search_tracks_pages(query, false)).await {
        Ok(Ok(list)) => {
            cache_put(key, list.clone());
            Ok(list)
        }
        Ok(Err(e)) => Err(e),
        Err(_) => {
            note_network_failure();
            Err(ProviderError::Network("Spotify: tempo esgotado na busca".to_string()))
        }
    }
}

/// Full Spotify catalog search (used when the user explicitly selects Spotify):
/// fetches page 0 (`limit = 50`) first, then politely expands with either a single
/// follow-up page (`offset = 50, limit = 50`) or up to 3 spaced artist catalog pages
/// when the query targets an artist (including Cyrillic transliterations like
/// `"лил пип"` → `"Lil Peep"`).
pub async fn search_tracks(query: &str) -> Result<Vec<SearchCandidate>, ProviderError> {
    let key = cache_key(query);
    if key.is_empty() {
        return Ok(Vec::new());
    }
    if let Some(hit) = cache_get(&key) {
        return Ok(hit);
    }
    if is_rate_limited() {
        return Err(ProviderError::Network(
            "Spotify: muitas solicitações (429)".to_string(),
        ));
    }
    let list = search_tracks_pages(query, true).await?;
    cache_put(key, list.clone());
    Ok(list)
}

/// Checks whether `canonical_lc` is one of the exact artists on a Spotify track
/// (Spotify joins artists with `", "`, so `"Lil Peepo"` will NOT match `"lil peep"`).
pub(crate) fn artist_matches_exact(track_artists: Option<&str>, canonical_lc: &str) -> bool {
    let Some(artists) = track_artists else {
        return false;
    };
    artists
        .split(", ")
        .map(|part| part.trim().to_lowercase())
        .any(|part| part == canonical_lc)
}

fn norm_word(s: &str) -> String {
    s.to_lowercase().replace('ё', "е")
}

/// Detects when a search query is an artist query (including Cyrillic transliterations
/// like `"лил пип"` → `"Lil Peep"`, `"нирвана"` → `"Nirvana"`) rather than a specific song.
/// Returns `(canonical_artist_name, optional_spotify_artist_id)`.
fn detect_dominant_artist(
    page: &GqlPage,
    query: &str,
    min_share_of_25: usize,
    reject_song_title_hits: bool,
) -> Option<(String, Option<String>)> {
    let sample_len = page.tracks.len().min(25);
    if sample_len < 6 {
        return None;
    }
    // Track (total_appearances, primary_artist_appearances, first_seen_rank, display_name)
    // so ties always favor the primary (first-listed) artist in top tracks.
    let mut counts: HashMap<String, (usize, usize, usize, String)> = HashMap::new();
    for (track_idx, t) in page.tracks.iter().take(sample_len).enumerate() {
        let Some(arts) = t.artist.as_deref() else {
            continue;
        };
        let mut seen_in_track = HashSet::new();
        for (art_pos, raw) in arts.split(", ").enumerate() {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                continue;
            }
            let lc = trimmed.to_lowercase();
            let is_primary = usize::from(art_pos == 0);
            if seen_in_track.insert(lc.clone()) {
                counts
                    .entry(lc)
                    .and_modify(|(c, p, _, _)| {
                        *c += 1;
                        *p += is_primary;
                    })
                    .or_insert_with(|| (1, is_primary, track_idx, trimmed.to_string()));
            }
        }
    }
    let (best_lc, (best_cnt, _, _, best_name)) = counts
        .into_iter()
        .max_by_key(|(_, (c, p, first, _))| (*c, *p, std::cmp::Reverse(*first)))?;
    let threshold = (min_share_of_25 * sample_len).div_ceil(25);
    if best_cnt < threshold {
        return None;
    }

    if reject_song_title_hits {
        let best_norm = norm_word(&best_name);
        let q_tokens: Vec<String> = query
            .split(|c: char| !c.is_alphanumeric())
            .filter(|w| w.chars().count() >= 2)
            .map(norm_word)
            .collect();
        // If any query word that is NOT part of the artist's own name appears in one of
        // the top 3 track titles, the user is searching for a specific song (e.g.
        // "Кино Группа крови" or "Radiohead Creep"), not the whole discography.
        let top_titles: Vec<String> = page
            .tracks
            .iter()
            .take(3)
            .map(|t| norm_word(&t.title))
            .collect();
        let has_song_word = q_tokens.iter().any(|tok| {
            !best_norm.contains(tok.as_str())
                && top_titles.iter().any(|title| title.contains(tok.as_str()))
        });
        if has_song_word {
            return None;
        }
    }

    let artist_id = page
        .artist_ids
        .iter()
        .find(|(n, _)| n.to_lowercase() == best_lc)
        .map(|(_, id)| id.clone());
    Some((best_name, artist_id))
}

/// Executes a single Pathfinder GQL search page, refreshing the anonymous token
/// once (`force_refresh = true`) and retrying on HTTP 401 so `*tok` stays valid
/// for all subsequent calls in the same operation.
async fn search_gql_page_with_refresh(
    tok: &mut String,
    query: &str,
    offset: u32,
    limit: u32,
) -> Result<GqlPage, ProviderError> {
    match search_gql_page(tok, query, offset, limit).await {
        Ok(page) => {
            note_success();
            Ok(page)
        }
        Err(GqlError::Unauthorized) => {
            let fresh = anonymous_token(true).await?;
            *tok = fresh;
            match search_gql_page(tok, query, offset, limit).await {
                Ok(page) => {
                    note_success();
                    Ok(page)
                }
                Err(GqlError::Unauthorized) => Err(ProviderError::Network(
                    "Spotify GQL: 401 Unauthorized".to_string(),
                )),
                Err(GqlError::Other(e)) => Err(e),
            }
        }
        Err(GqlError::Other(e)) => Err(e),
    }
}

/// Fetches up to `max_pages` pages (`limit = 100`) sequentially with a polite
/// `150ms` delay between requests, refreshing the token once on HTTP 401 and
/// stopping immediately when Spotify reports no `nextOffset`, returns an empty
/// page, or rejects with an error (e.g. 429/403).
async fn fetch_gql_polite_pages(
    tok: &mut String,
    query: &str,
    start_offset: u32,
    max_pages: usize,
) -> Result<Vec<SearchCandidate>, GqlError> {
    let mut out = Vec::new();
    let mut seen = HashSet::new();
    let mut refreshed = false;
    for page_idx in 0..max_pages {
        if is_rate_limited() {
            break;
        }
        tokio::time::sleep(POLITE_PAGE_DELAY).await;
        let offset = start_offset + (page_idx as u32) * 100;
        let page_res = match search_gql_page(tok, query, offset, 100).await {
            Err(GqlError::Unauthorized) if !refreshed => {
                refreshed = true;
                match anonymous_token(true).await {
                    Ok(fresh) => {
                        *tok = fresh;
                        search_gql_page(tok, query, offset, 100).await
                    }
                    Err(e) => Err(GqlError::Other(e)),
                }
            }
            other => other,
        };
        match page_res {
            Ok(page) => {
                note_success();
                let has_more = page.next_offset.is_some() && !page.tracks.is_empty();
                for t in page.tracks {
                    if seen.insert(t.external_id.clone()) {
                        out.push(t);
                    }
                }
                if !has_more {
                    break;
                }
            }
            Err(GqlError::Unauthorized) if out.is_empty() => {
                return Err(GqlError::Unauthorized);
            }
            Err(e) if out.is_empty() => return Err(e),
            Err(_) => break,
        }
    }
    Ok(out)
}

async fn search_tracks_pages(
    query: &str,
    full_catalog: bool,
) -> Result<Vec<SearchCandidate>, ProviderError> {
    let mut gql_err: Option<ProviderError> = None;
    for attempt in 0..2 {
        let mut tok = match anonymous_token(attempt > 0).await {
            Ok(t) => t,
            Err(e) => {
                gql_err = Some(e);
                break;
            }
        };
        let res: Result<Vec<SearchCandidate>, GqlError> = if full_catalog {
            match search_gql_page(&tok, query, 0, 50).await {
                Ok(page0) => {
                    let dominant = detect_dominant_artist(&page0, query, 16, true);
                    let next_offset = page0.next_offset;
                    let page0_len = page0.tracks.len();
                    let mut base_tracks = Vec::with_capacity(page0_len);
                    let mut seen_base = HashSet::new();
                    for t in page0.tracks {
                        if seen_base.insert(t.external_id.clone()) {
                            base_tracks.push(t);
                        }
                    }
                    if next_offset.is_some() {
                        if let Some((canonical, _)) = dominant {
                            let artist_q = format!("artist:\"{}\"", canonical.replace('"', ""));
                            let canonical_lc = canonical.to_lowercase();
                            let extra = fetch_gql_polite_pages(
                                &mut tok,
                                &artist_q,
                                0,
                                MAX_ARTIST_EXTRA_PAGES,
                            )
                            .await
                            .unwrap_or_default();
                            let mut merged =
                                Vec::with_capacity(base_tracks.len() + extra.len());
                            let mut seen = HashSet::new();
                            // 1. Top hits by the exact artist in Spotify's primary search order.
                            for t in &base_tracks {
                                if artist_matches_exact(t.artist.as_deref(), &canonical_lc)
                                    && seen.insert(t.external_id.clone())
                                {
                                    merged.push(t.clone());
                                }
                            }
                            // 2. Artist catalog pages from `artist:"<canonical>"` (polite, <= 3 pages).
                            for t in extra {
                                if artist_matches_exact(t.artist.as_deref(), &canonical_lc)
                                    && seen.insert(t.external_id.clone())
                                {
                                    merged.push(t);
                                }
                            }
                            // 3. Remaining non-artist hits (remixes, covers, tributes, related).
                            for t in base_tracks {
                                if seen.insert(t.external_id.clone()) {
                                    merged.push(t);
                                }
                            }
                            Ok(merged)
                        } else if should_fetch_followup_page(page0_len, next_offset) {
                            tokio::time::sleep(POLITE_PAGE_DELAY).await;
                            if let Ok(page1) = search_gql_page(&tok, query, 50, 50).await {
                                for t in page1.tracks {
                                    if seen_base.insert(t.external_id.clone()) {
                                        base_tracks.push(t);
                                    }
                                }
                            }
                            Ok(base_tracks)
                        } else {
                            Ok(base_tracks)
                        }
                    } else {
                        Ok(base_tracks)
                    }
                }
                Err(e) => Err(e),
            }
        } else {
            search_gql_page(&tok, query, 0, 50)
                .await
                .map(|p| p.tracks)
        };
        match res {
            Ok(list) => {
                note_success();
                return Ok(list);
            }
            Err(GqlError::Unauthorized) if attempt == 0 => {
                invalidate_token(&ANON_TOKEN);
                continue;
            }
            Err(GqlError::Unauthorized) => {
                gql_err = Some(ProviderError::Network(
                    "Spotify GQL: 401 Unauthorized".to_string(),
                ));
                break;
            }
            Err(GqlError::Other(e)) => {
                gql_err = Some(e);
                break;
            }
        }
    }

    // Genuine REST v1 fallback using its own `client_credentials` token (never reuses
    // the anonymous embed token which REST v1 rejects).
    if let Some(rest_tok) = client_credentials_token(false).await {
        match search_rest(&rest_tok, query).await {
            Ok(list) => {
                note_success();
                return Ok(list);
            }
            Err(e) => {
                invalidate_token(&REST_TOKEN);
                note_network_failure();
                return Err(ProviderError::Network(format!(
                    "Spotify: GQL: {}; REST: {e}",
                    gql_err
                        .map(|x| x.to_string())
                        .unwrap_or_else(|| "unavailable".into())
                )));
            }
        }
    }

    note_network_failure();
    Err(gql_err.unwrap_or_else(|| {
        ProviderError::Network("Spotify: busca temporariamente indisponível".to_string())
    }))
}

/// Fetches the artist's portrait avatar from Spotify's public embed page (best-effort).
async fn fetch_artist_embed_avatar(artist_id: &str) -> Option<String> {
    if !id_ok(artist_id) {
        return None;
    }
    let url = format!("https://open.spotify.com/embed/artist/{artist_id}");
    let resp = tokio::time::timeout(
        Duration::from_secs(3),
        CLIENT
            .get(&url)
            .header("Referer", "https://open.spotify.com/")
            .send(),
    )
    .await
    .ok()?
    .ok()?;
    if !resp.status().is_success() {
        return None;
    }
    let html = resp.text().await.ok()?;
    let v = next_data(&html)?;
    let images = v
        .pointer("/props/pageProps/state/data/entity/visualIdentity/image")
        .and_then(Value::as_array)?;
    images
        .iter()
        .filter_map(|s| {
            let u = s.get("url").and_then(Value::as_str)?;
            let w = s.get("maxWidth").and_then(Value::as_u64).unwrap_or(0);
            Some((w, u))
        })
        .max_by_key(|(w, _)| *w)
        .map(|(_, u)| normalize_cover_url(u))
}

/// Spotify artist catalog page: resolves the canonical artist name (including Cyrillic
/// queries like `"лил пип"` → `"Lil Peep"`), fetches the artist's complete Spotify
/// catalog (up to Spotify's 1000-track GQL ceiling), filters strictly to exact artist
/// matches, and loads the artist portrait avatar.
pub async fn artist_profile(name: &str) -> Result<ArtistProfile, ProviderError> {
    let clean = name.trim();
    if clean.is_empty() {
        return Err(ProviderError::NotFound("Nome do artista vazio".to_string()));
    }
    let ckey = cache_key(clean);
    if let Some(hit) = artist_cache_get(&ckey) {
        return Ok(hit);
    }

    if is_rate_limited() {
        return Err(ProviderError::Network(
            "Spotify: muitas solicitações (429)".to_string(),
        ));
    }

    let mut tok = anonymous_token(false).await?;

    let direct_q = format!("artist:\"{}\"", clean.replace('"', ""));
    let mut initial_err: Option<ProviderError> = None;
    let scoped_p0 = match search_gql_page_with_refresh(&mut tok, &direct_q, 0, 100).await {
        Ok(p) => Some(p),
        Err(e) => {
            initial_err = Some(e);
            None
        }
    };
    let broad_p0 = if is_rate_limited() {
        None
    } else {
        tokio::time::sleep(POLITE_PAGE_DELAY).await;
        match search_gql_page_with_refresh(&mut tok, clean, 0, 50).await {
            Ok(p) => Some(p),
            Err(e) => {
                initial_err.get_or_insert(e);
                None
            }
        }
    };
    if scoped_p0.is_none() && broad_p0.is_none() {
        if let Some(err) = initial_err {
            return Err(err);
        }
    }

    let clean_lc = clean.to_lowercase();
    let mut canonical = clean.to_string();
    let mut artist_id: Option<String> = None;
    let mut used_direct_p0 = false;

    // 1. Check if `artist:"<clean>"` already directly matched `<clean>`.
    if let Some(ref p0) = scoped_p0 {
        let exact_cnt = p0
            .tracks
            .iter()
            .filter(|t| artist_matches_exact(t.artist.as_deref(), &clean_lc))
            .count();
        if exact_cnt > 0 {
            used_direct_p0 = true;
            if let Some((n, id)) = p0.artist_ids.iter().find(|(n, _)| n.to_lowercase() == clean_lc)
            {
                canonical = n.clone();
                artist_id = Some(id.clone());
            }
        }
    }
    // 2. Otherwise resolve canonical artist from broad search (e.g. "лил пип" -> "Lil Peep").
    if !used_direct_p0 {
        if let Some(ref bp0) = broad_p0 {
            if let Some((dom_name, dom_id)) = detect_dominant_artist(bp0, clean, 12, false) {
                canonical = dom_name;
                artist_id = dom_id;
            }
        }
    }

    let canonical_q = format!("artist:\"{}\"", canonical.replace('"', ""));
    let canonical_lc = canonical.to_lowercase();

    let avatar_fut = async {
        match artist_id.as_deref() {
            Some(id) => fetch_artist_embed_avatar(id).await,
            None => None,
        }
    };

    let catalog_fut = async {
        if used_direct_p0 {
            let mut all = Vec::new();
            let mut seen = HashSet::new();
            let p0_has_more = scoped_p0
                .as_ref()
                .is_some_and(|p| p.next_offset.is_some() && !p.tracks.is_empty());
            if let Some(ref p0) = scoped_p0 {
                for t in &p0.tracks {
                    if seen.insert(t.external_id.clone()) {
                        all.push(t.clone());
                    }
                }
            }
            if p0_has_more && !is_rate_limited() {
                if let Ok(extra) =
                    fetch_gql_polite_pages(&mut tok, &canonical_q, 100, MAX_ARTIST_EXTRA_PAGES).await
                {
                    for t in extra {
                        if seen.insert(t.external_id.clone()) {
                            all.push(t);
                        }
                    }
                }
            }
            all
        } else if is_rate_limited() {
            Vec::new()
        } else {
            fetch_gql_polite_pages(&mut tok, &canonical_q, 0, MAX_ARTIST_EXTRA_PAGES)
                .await
                .unwrap_or_default()
        }
    };

    let (embed_avatar, catalog_tracks) = tokio::join!(avatar_fut, catalog_fut);

    let mut exact = Vec::new();
    let mut partial = Vec::new();
    let mut seen = HashSet::new();

    // Prioritize top hits from broad search first (popularity order), then full artist catalog.
    let broad_iter = broad_p0
        .map(|p| p.tracks)
        .unwrap_or_default()
        .into_iter();
    for t in broad_iter.chain(catalog_tracks) {
        if !seen.insert(t.external_id.clone()) {
            continue;
        }
        if artist_matches_exact(t.artist.as_deref(), &canonical_lc) {
            exact.push(t);
        } else {
            partial.push(t);
        }
    }

    let tracks = if !exact.is_empty() { exact } else { partial };
    if tracks.is_empty() {
        return Err(ProviderError::NotFound(format!(
            "Spotify: artista «{clean}» não encontrado"
        )));
    }

    let avatar_url = embed_avatar.or_else(|| tracks.iter().find_map(|t| t.thumbnail_url.clone()));
    let profile = ArtistProfile {
        name: canonical.clone(),
        avatar_url,
        subtitle: None,
        tracks,
    };
    artist_cache_put(ckey, profile.clone());
    let canon_key = cache_key(&canonical);
    if canon_key != cache_key(clean) {
        artist_cache_put(canon_key, profile.clone());
    }
    Ok(profile)
}

enum GqlError {
    Unauthorized,
    Other(ProviderError),
}

struct GqlPage {
    tracks: Vec<SearchCandidate>,
    next_offset: Option<u32>,
    artist_ids: Vec<(String, String)>,
}

async fn search_gql_page(
    tok: &str,
    query: &str,
    offset: u32,
    limit: u32,
) -> Result<GqlPage, GqlError> {
    if offset + limit > 1000 {
        return Ok(GqlPage {
            tracks: Vec::new(),
            next_offset: None,
            artist_ids: Vec::new(),
        });
    }
    let body = serde_json::json!({
        "variables": {
            "searchTerm": query,
            "offset": offset,
            "limit": limit,
            "includePreReleases": true,
            "numberOfTopResults": 20,
            "includeAudiobooks": true,
            "includeAuthors": false
        },
        "operationName": "searchTracks",
        "extensions": {
            "persistedQuery": {
                "version": 1,
                "sha256Hash": SEARCH_TRACKS_HASH
            }
        }
    });
    let resp = CLIENT
        .post(GQL_ENDPOINT)
        .bearer_auth(tok)
        .header("Accept-Language", accept_language())
        .header("app-platform", "WebPlayer")
        .header("Origin", "https://open.spotify.com")
        .header("Referer", "https://open.spotify.com/")
        .json(&body)
        .send()
        .await
        .map_err(|e| GqlError::Other(net(e)))?;
    let status = resp.status();
    if status.as_u16() == 401 {
        return Err(GqlError::Unauthorized);
    }
    if let Some(err) = classify_http_status(status.as_u16()) {
        return Err(GqlError::Other(err));
    }
    if !status.is_success() {
        return Err(GqlError::Other(ProviderError::Network(format!(
            "Spotify GQL {status}"
        ))));
    }
    let v: Value = resp.json().await.map_err(|e| GqlError::Other(net(e)))?;
    if v.get("data").is_none() || v.get("data").is_some_and(Value::is_null) {
        if offset > 0 {
            return Ok(GqlPage {
                tracks: Vec::new(),
                next_offset: None,
                artist_ids: Vec::new(),
            });
        }
        return Err(GqlError::Other(ProviderError::Network(
            "Spotify GQL: resposta vazia".to_string(),
        )));
    }
    Ok(parse_gql_page(&v))
}

async fn search_rest(tok: &str, query: &str) -> Result<Vec<SearchCandidate>, ProviderError> {
    let resp = CLIENT
        .get("https://api.spotify.com/v1/search")
        .query(&[("q", query), ("type", "track"), ("limit", "50")])
        .header("Accept-Language", accept_language())
        .bearer_auth(tok)
        .send()
        .await
        .map_err(net)?;
    let status = resp.status();
    if let Some(err) = classify_http_status(status.as_u16()) {
        return Err(err);
    }
    if !status.is_success() {
        return Err(ProviderError::Network(format!(
            "Spotify API {}: {}",
            status,
            query
        )));
    }
    let v: Value = resp.json().await.map_err(net)?;
    let items = v
        .pointer("/tracks/items")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    let mut out = Vec::new();
    for it in &items {
        let Some(id) = it.get("id").and_then(Value::as_str) else {
            continue;
        };
        let Some(title) = it.get("name").and_then(Value::as_str) else {
            continue;
        };
        let artist = it
            .get("artists")
            .and_then(Value::as_array)
            .map(|a| {
                a.iter()
                    .filter_map(|x| x.get("name").and_then(Value::as_str))
                    .collect::<Vec<_>>()
                    .join(", ")
            })
            .filter(|s| !s.is_empty());
        let duration_sec = it
            .get("duration_ms")
            .and_then(Value::as_u64)
            .map(|ms| ms as f64 / 1000.0);
        let thumbnail_url = it
            .pointer("/album/images")
            .and_then(Value::as_array)
            .and_then(|arr| best_cover_url(arr));
        out.push(SearchCandidate {
            external_id: id.to_string(),
            provider_id: "spotify".to_string(),
            title: title.to_string(),
            artist,
            duration_sec,
            channel_or_uploader: None,
            is_live: false,
            thumbnail_url,
            bitrate_kbps: None,
            codec: None,
            description: None,
        });
    }
    Ok(out)
}

/// Rewrites `i.scdn.co/image/...` (which is TLS-blocked/throttled on many Russian ISPs)
/// to Spotify's official Akamai image CDN mirror `image-cdn-ak.spotifycdn.com/image/...`.
pub fn normalize_cover_url(url: &str) -> String {
    if let Some(rest) = url.strip_prefix("https://i.scdn.co/image/") {
        return format!("https://image-cdn-ak.spotifycdn.com/image/{rest}");
    }
    url.to_string()
}

/// Picks the highest-resolution cover image (typically 640×640 instead of 64×64 or 300×300)
/// and rewrites `i.scdn.co` to the fast, globally reachable `image-cdn-ak.spotifycdn.com` host.
fn best_cover_url(sources: &[Value]) -> Option<String> {
    sources
        .iter()
        .filter_map(|s| {
            let url = s.get("url").and_then(Value::as_str)?;
            let w = s.get("width").and_then(Value::as_u64).unwrap_or(0);
            Some((w, url))
        })
        .max_by_key(|(w, _)| *w)
        .map(|(_, url)| normalize_cover_url(url))
}

fn parse_gql_page(v: &Value) -> GqlPage {
    let next_offset = v
        .pointer("/data/searchV2/tracksV2/pagingInfo/nextOffset")
        .and_then(Value::as_u64)
        .map(|n| n as u32);
    let Some(items) = v
        .pointer("/data/searchV2/tracksV2/items")
        .and_then(Value::as_array)
    else {
        return GqlPage {
            tracks: Vec::new(),
            next_offset: None,
            artist_ids: Vec::new(),
        };
    };
    let mut out = Vec::with_capacity(items.len());
    let mut artist_ids: Vec<(String, String)> = Vec::new();
    let mut seen_artist_ids: HashSet<String> = HashSet::new();
    for item in items {
        let Some(track) = item.pointer("/item/data") else {
            continue;
        };
        let Some(id) = track.get("id").and_then(Value::as_str) else {
            continue;
        };
        let Some(title) = track.get("name").and_then(Value::as_str) else {
            continue;
        };
        let artist = track
            .get("artists")
            .and_then(Value::as_object)
            .and_then(|a| a.get("items"))
            .and_then(Value::as_array)
            .map(|a| {
                a.iter()
                    .filter_map(|x| {
                        let name = x.pointer("/profile/name").and_then(Value::as_str)?;
                        if let Some(aid) = x
                            .get("uri")
                            .and_then(Value::as_str)
                            .and_then(|u| u.strip_prefix("spotify:artist:"))
                        {
                            if seen_artist_ids.insert(aid.to_string()) {
                                artist_ids.push((name.to_string(), aid.to_string()));
                            }
                        }
                        Some(name)
                    })
                    .collect::<Vec<_>>()
                    .join(", ")
            })
            .filter(|s| !s.is_empty());
        let duration_sec = track
            .pointer("/duration/totalMilliseconds")
            .and_then(Value::as_u64)
            .map(|ms| ms as f64 / 1000.0);
        let thumbnail_url = track
            .pointer("/albumOfTrack/coverArt/sources")
            .and_then(Value::as_array)
            .and_then(|arr| best_cover_url(arr));
        out.push(SearchCandidate {
            external_id: id.to_string(),
            provider_id: "spotify".to_string(),
            title: title.to_string(),
            artist,
            duration_sec,
            channel_or_uploader: None,
            is_live: false,
            thumbnail_url,
            bitrate_kbps: None,
            codec: None,
            description: None,
        });
    }
    GqlPage {
        tracks: out,
        next_offset,
        artist_ids,
    }
}

#[cfg(test)]
fn parse_gql_tracks(v: &Value) -> Vec<SearchCandidate> {
    parse_gql_page(v).tracks
}

/// Fetches `(title, artist, duration_sec)` from a track's public embed page when
/// a caller holds only the 22-char Spotify track id (e.g. cold playback / link).
pub async fn track_meta(id: &str) -> Option<(String, String, f64)> {
    if !id_ok(id) {
        return None;
    }
    let url = format!("https://open.spotify.com/embed/track/{id}");
    let resp = CLIENT
        .get(&url)
        .header("Referer", "https://open.spotify.com/")
        .header("Accept-Language", accept_language())
        .send()
        .await
        .ok()?;
    if !resp.status().is_success() {
        return None;
    }
    let html = resp.text().await.ok()?;
    parse_embed_track_meta(&html)
}

fn parse_embed_track_meta(html: &str) -> Option<(String, String, f64)> {
    let v = next_data(html)?;
    let ent = v.pointer("/props/pageProps/state/data/entity")?;
    let title = ent
        .get("name")
        .or_else(|| ent.get("title"))
        .and_then(Value::as_str)?
        .trim()
        .to_string();
    if title.is_empty() {
        return None;
    }
    let artist = ent
        .get("artists")
        .and_then(Value::as_array)
        .map(|a| {
            a.iter()
                .filter_map(|x| x.get("name").and_then(Value::as_str))
                .collect::<Vec<_>>()
                .join(", ")
        })
        .filter(|s| !s.is_empty())
        .or_else(|| {
            ent.get("subtitle")
                .and_then(Value::as_str)
                .map(str::trim)
                .map(str::to_string)
        })
        .unwrap_or_default();
    let dur = ent
        .get("duration")
        .and_then(Value::as_f64)
        .map(|ms| ms / 1000.0)
        .unwrap_or(0.0);
    Some((title, artist, dur))
}

/// The 30-second preview from the keyless embed page — `(url, hls = false)`.
/// Not used for full playback (the player substitutes a full copy instead).
pub async fn stream_source(id: &str) -> Result<(String, bool), ProviderError> {
    if !id_ok(id) {
        return Err(ProviderError::NotFound(format!("bad spotify id: {id}")));
    }
    let url = format!("https://open.spotify.com/embed/track/{id}");
    let resp = CLIENT
        .get(&url)
        .header("Referer", "https://open.spotify.com/")
        .send()
        .await
        .map_err(net)?;
    let status = resp.status().as_u16();
    let html = resp.text().await.map_err(net)?;
    if status == 404 {
        return Err(ProviderError::NotFound(
            "faixa não encontrada no Spotify".to_string(),
        ));
    }
    match embed_preview_url(&html) {
        Some(u) => Ok((u, false)),
        None => Err(ProviderError::NotFound(
            "a faixa não tem prévia de 30 s — procurando a cópia completa em outras plataformas".to_string(),
        )),
    }
}

/// Spotify track ids are 22-char base62 tokens (same alphabet as YouTube's).
pub fn id_ok(id: &str) -> bool {
    !id.is_empty() && id.len() <= 40 && id.chars().all(|c| c.is_ascii_alphanumeric())
}

fn next_data(html: &str) -> Option<Value> {
    let marker = html.find("__NEXT_DATA__")?;
    let open = html[marker..].find('>')? + marker + 1;
    let close = html[open..].find("</script>")? + open;
    serde_json::from_str(html[open..close].trim()).ok()
}

/// Anonymous session token and its remaining lifetime from the embed page.
fn embed_session(html: &str) -> Option<(String, Duration)> {
    let v = next_data(html)?;
    let session = v.pointer("/props/pageProps/state/settings/session")?;
    let token = session.get("accessToken")?.as_str()?.to_string();
    let expires = session.get("accessTokenExpirationTimestampMs")?.as_u64()?;
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .ok()?
        .as_millis() as u64;
    let ttl = expires.saturating_sub(now).saturating_sub(120_000);
    Some((token, Duration::from_millis(ttl)))
}

/// Pulls `audioPreview.url` out of the embed page's `__NEXT_DATA__` JSON,
/// falling back to a direct string scan when the JSON shape differs.
fn embed_preview_url(html: &str) -> Option<String> {
    if let Some(u) = preview_from_next_data(html) {
        return Some(u);
    }
    preview_from_scan(html)
}

fn preview_from_next_data(html: &str) -> Option<String> {
    next_data(html)?
        .pointer("/props/pageProps/state/data/entity/audioPreview/url")
        .and_then(Value::as_str)
        .map(str::to_string)
}

fn preview_from_scan(html: &str) -> Option<String> {
    let key = "\"audioPreview\":{\"url\":\"";
    let i = html.find(key)? + key.len();
    let j = html[i..].find('"')? + i;
    let u = &html[i..j];
    u.starts_with("https://").then(|| u.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_preview_from_next_data() {
        let html = r#"<script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"state":{"data":{"entity":{"audioPreview":{"url":"https://p.scdn.co/mp3-preview/abc123"}}}}}}}</script>"#;
        assert_eq!(
            embed_preview_url(html).as_deref(),
            Some("https://p.scdn.co/mp3-preview/abc123")
        );
    }

    #[test]
    fn parses_preview_via_string_fallback() {
        let html = r#"garbage "audioPreview":{"url":"https://p.scdn.co/mp3-preview/xyz789"} more"#;
        assert_eq!(
            embed_preview_url(html).as_deref(),
            Some("https://p.scdn.co/mp3-preview/xyz789")
        );
    }

    #[test]
    fn no_preview_returns_none() {
        assert_eq!(embed_preview_url("<html>no preview here</html>"), None);
    }

    #[test]
    fn parses_gql_track_search_and_picks_highest_resolution_cover() {
        let v = serde_json::json!({
            "data": {"searchV2": {"tracksV2": {"items": [{
                "item": {"data": {
                    "id": "4jvjzW7Hm0yK4LvvE0Paz9",
                    "name": "Falling Down - Bonus Track",
                    "artists": {"items": [{"profile": {"name": "Lil Peep"}}, {"profile": {"name": "XXXTENTACION"}}]},
                    "duration": {"totalMilliseconds": 196400},
                    "albumOfTrack": {"coverArt": {"sources": [
                        {"url": "https://i.scdn.co/image/small64", "width": 64},
                        {"url": "https://i.scdn.co/image/large640", "width": 640},
                        {"url": "https://i.scdn.co/image/med300", "width": 300}
                    ]}}
                }}
            }]}}
        }});
        let list = parse_gql_tracks(&v);
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].external_id, "4jvjzW7Hm0yK4LvvE0Paz9");
        assert_eq!(list[0].title, "Falling Down - Bonus Track");
        assert_eq!(list[0].artist.as_deref(), Some("Lil Peep, XXXTENTACION"));
        assert_eq!(list[0].duration_sec, Some(196.4));
        assert_eq!(
            list[0].thumbnail_url.as_deref(),
            Some("https://image-cdn-ak.spotifycdn.com/image/large640")
        );
    }

    #[test]
    fn parses_embed_track_meta_for_cold_substitution() {
        let html = r#"<script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"state":{"data":{"entity":{"name":"Bohemian Rhapsody","artists":[{"name":"Queen"}],"duration":354947}}}}}}</script>"#;
        let (title, artist, dur) = parse_embed_track_meta(html).expect("meta");
        assert_eq!(title, "Bohemian Rhapsody");
        assert_eq!(artist, "Queen");
        assert!((dur - 354.947).abs() < 0.01);
    }

    #[test]
    fn id_guard_accepts_base62_and_rejects_junk() {
        assert!(id_ok("11dFghVXANMlKmJXsNCbNl"));
        assert!(id_ok("0KZi2EIPlUGzm75Mcp9MGo"));
        assert!(!id_ok(""));
        assert!(!id_ok("../../etc/passwd"));
        assert!(!id_ok("has space"));
        assert!(!id_ok(&"x".repeat(41)));
    }

    #[test]
    fn exact_artist_matcher_excludes_lookalikes() {
        assert!(artist_matches_exact(Some("Lil Peep"), "lil peep"));
        assert!(artist_matches_exact(
            Some("Lil Peep, XXXTENTACION"),
            "lil peep"
        ));
        assert!(artist_matches_exact(
            Some("rainy bear, Lil Peep"),
            "lil peep"
        ));
        assert!(!artist_matches_exact(Some("Lil Peepo"), "lil peep"));
        assert!(!artist_matches_exact(Some("Lil Bo Peep"), "lil peep"));
        assert!(!artist_matches_exact(Some("Lil Javi Peep"), "lil peep"));
    }

    #[test]
    fn dominant_artist_detects_cyrillic_artist_and_skips_song_queries() {
        let make_track = |id: usize, title: &str, artist: &str| SearchCandidate {
            external_id: format!("id{id}"),
            provider_id: "spotify".into(),
            title: title.into(),
            artist: Some(artist.into()),
            duration_sec: Some(180.0),
            channel_or_uploader: None,
            is_live: false,
            thumbnail_url: None,
            bitrate_kbps: None,
            codec: None,
            description: None,
        };
        let peep_page = GqlPage {
            tracks: (0..25)
                .map(|i| make_track(i, &format!("Track {i}"), "Lil Peep, Lil Tracy"))
                .collect(),
            next_offset: Some(100),
            artist_ids: vec![("Lil Peep".into(), "2kCcBybjl3SAtIcwdWpUe3".into())],
        };
        let detected = detect_dominant_artist(&peep_page, "лил пип", 16, true);
        assert_eq!(
            detected,
            Some(("Lil Peep".into(), Some("2kCcBybjl3SAtIcwdWpUe3".into())))
        );

        let kino_song_page = GqlPage {
            tracks: (0..25)
                .map(|i| {
                    make_track(
                        i,
                        if i == 0 { "Группа крови" } else { "Звезда" },
                        "Кино",
                    )
                })
                .collect(),
            next_offset: Some(100),
            artist_ids: vec![("Кино".into(), "2jkl2xJVm71azWAgZKyf42".into())],
        };
        // Song query must NOT trigger full artist expansion.
        assert_eq!(
            detect_dominant_artist(&kino_song_page, "Кино Группа крови", 16, true),
            None
        );
        // Pure artist query MUST trigger full artist expansion.
        assert_eq!(
            detect_dominant_artist(&kino_song_page, "Кино", 16, true),
            Some(("Кино".into(), Some("2jkl2xJVm71azWAgZKyf42".into())))
        );
    }

    #[test]
    fn classifies_429_and_403_451_and_trips_circuit_breaker() {
        note_success();
        assert!(!is_circuit_open());
        assert!(!is_rate_limited());

        let err403 = classify_http_status(403).expect("403 classified");
        assert!(err403
            .to_string()
            .contains("Spotify: indisponível na sua rede (bloqueio geográfico/VPN)"));
        let err451 = classify_http_status(451).expect("451 classified");
        assert!(err451
            .to_string()
            .contains("Spotify: indisponível na sua rede (bloqueio geográfico/VPN)"));
        assert!(classify_http_status(200).is_none());
        assert!(classify_http_status(500).is_none());

        let err429 = classify_http_status(429).expect("429 classified");
        assert!(err429
            .to_string()
            .contains("Spotify: muitas solicitações (429)"));
        assert!(is_circuit_open());
        assert!(is_rate_limited());

        // Reset shared circuit breaker state after test.
        note_success();
        assert!(!is_circuit_open());
        assert!(!is_rate_limited());
    }

    #[test]
    fn polite_followup_page_only_runs_when_page0_is_full_and_has_next() {
        assert!(!should_fetch_followup_page(44, Some(50)));
        assert!(!should_fetch_followup_page(50, None));
        assert!(should_fetch_followup_page(45, Some(50)));
        assert!(should_fetch_followup_page(50, Some(50)));
    }

    #[test]
    fn circuit_breaker_resets_consec_fails_on_expiry() {
        note_success();
        note_network_failure();
        note_network_failure();
        assert!(is_circuit_open());
        assert!(CONSEC_NET_FAILS.load(AtomicOrdering::Relaxed) >= 2);
        // Simulate cooldown expiry: next `is_circuit_open()` must clear SKIP_UNTIL and reset fails to 0.
        *SKIP_UNTIL.lock().unwrap_or_else(|p| p.into_inner()) =
            Some(Instant::now() - Duration::from_secs(1));
        assert!(!is_circuit_open());
        assert_eq!(CONSEC_NET_FAILS.load(AtomicOrdering::Relaxed), 0);
        // One subsequent failure must NOT immediately re-trip the breaker.
        note_network_failure();
        assert!(!is_circuit_open());
        note_success();
    }

    /// Network stress test:
    /// `cargo test --manifest-path P:\crates\provider-spotify\Cargo.toml live_spotify_30_queries -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn live_spotify_30_queries() {
        let rt = tokio::runtime::Runtime::new().unwrap();
        let queries = [
            "loser tame impala",
            "Tame Impala",
            "Скриптонит Цепи",
            "OG Buda Пассивка",
            "Lil Peep",
            "$uicideboy$ Antarctica",
            "Кино Группа крови",
            "MORGENSHTERN",
            "ЛСП Монетка",
            "Miyagi Captain",
            "Twenty One Pilots Stressed Out",
            "Radiohead Creep",
            "Linkin Park Numb",
            "Три дня дождя Отпускай",
            "Pharaoh Black Siemens",
            "zhanulka кискис",
            "Daft Punk Instant Crush",
            "Arctic Monkeys 505",
            "The Weeknd Blinding Lights",
            "Macan ASPHALT 8",
            "Баста Сансара",
            "Nirvana Lithium",
            "Juice WRLD Lucid Dreams",
            "Travis Scott 90210",
            "Playboi Carti Sky",
            "Kendrick Lamar HUMBLE",
            "Billie Eilish bad guy",
            "Eminem Lose Yourself",
            "Kanye West Flashing Lights",
            "Король и Шут Лесник",
        ];
        assert_eq!(queries.len(), 30);

        rt.block_on(async {
            note_success();
            let t_all = Instant::now();
            let mut hits = 0usize;
            let mut err_429 = 0usize;
            let mut failed: Vec<String> = Vec::new();
            for (idx, q) in queries.iter().enumerate() {
                if idx > 0 {
                    tokio::time::sleep(Duration::from_millis(200)).await;
                }
                let t0 = Instant::now();
                match search_tracks(q).await {
                    Ok(list) if !list.is_empty() => {
                        hits += 1;
                        let top = &list[0];
                        println!(
                            "SPOTIFY [{:02}/30] OK   ({:3} hits, {:4}ms) {:?} -> {} — {}",
                            idx + 1,
                            list.len(),
                            t0.elapsed().as_millis(),
                            q,
                            top.artist.as_deref().unwrap_or("?"),
                            top.title
                        );
                    }
                    Ok(_) => {
                        println!(
                            "SPOTIFY [{:02}/30] ZERO ({:4}ms) {:?}",
                            idx + 1,
                            t0.elapsed().as_millis(),
                            q
                        );
                        failed.push(format!("{q} (0 hits)"));
                    }
                    Err(e) => {
                        let msg = e.to_string();
                        if msg.contains("429") {
                            err_429 += 1;
                        }
                        println!(
                            "SPOTIFY [{:02}/30] ERR  ({:4}ms) {:?} -> {msg}",
                            idx + 1,
                            t0.elapsed().as_millis(),
                            q
                        );
                        failed.push(format!("{q} ({msg})"));
                    }
                }
            }
            println!(
                "=== SPOTIFY SUMMARY: {hits}/30 hits, {err_429} x 429, elapsed {:.1}s ===",
                t_all.elapsed().as_secs_f64()
            );
            assert_eq!(err_429, 0, "got {err_429} HTTP 429 rate limits! Failed: {failed:?}");
            assert_eq!(hits, 30, "only {hits}/30 Spotify queries succeeded! Failed: {failed:?}");
        });
    }
}

const SEARCH_ALL_HASH: &str =
    "d9f785900f0710b31c07818d617f4f7600c1e21217e80f5b043d1e78d74e6026";

/// An album, playlist or artist from the catalogue.
#[derive(Debug, Clone, PartialEq)]
pub struct CatalogItem {
    pub id: String,
    /// `album` | `single` | `ep` | `playlist` | `artist` | `show` | `audiobook`
    pub kind: String,
    pub name: String,
    /// The artists of an album, the owner of a playlist.
    pub by: String,
    pub artwork: Option<String>,
    pub year: Option<i32>,
    /// The user may add songs to this playlist (only known in their library).
    pub can_edit: bool,
}

#[derive(Debug, Clone, Default)]
pub struct SearchAll {
    pub tracks: Vec<SearchCandidate>,
    pub artists: Vec<CatalogItem>,
    pub albums: Vec<CatalogItem>,
    pub playlists: Vec<CatalogItem>,
    pub shows: Vec<CatalogItem>,
    pub episodes: Vec<Episode>,
}

/// Tracks, artists, albums and playlists in one request. `auth` is a signed-in
/// `(access token, client token)`; without it the public embed token is used.
pub async fn search_all(auth: Option<(&str, &str)>, query: &str) -> Result<SearchAll, ProviderError> {
    let v = web_query(
        auth,
        "searchDesktop",
        SEARCH_ALL_HASH,
        serde_json::json!({
            "searchTerm": query,
            "offset": 0,
            "limit": 30,
            "numberOfTopResults": 5,
            "includeAudiobooks": false,
            "includeArtistHasConcertsField": false,
            "includePreReleases": false,
            "includeAuthors": false
        }),
    )
    .await?;
    parse_search_all(&v)
        .ok_or_else(|| ProviderError::Network("Spotify GQL: resposta vazia".to_string()))
}

static ENGLISH: AtomicBool = AtomicBool::new(false);

/// The language of the names Spotify writes itself (its playlists, the home's rows).
pub fn set_english(on: bool) {
    ENGLISH.store(on, AtomicOrdering::Relaxed);
}

pub fn accept_language() -> &'static str {
    if ENGLISH.load(AtomicOrdering::Relaxed) {
        "en"
    } else {
        "pt-BR,pt;q=0.9,en;q=0.8"
    }
}

/// Hashes read from the web player after Spotify retired the built-in ones.
static NEW_HASHES: LazyLock<StdMutex<HashMap<String, String>>> = LazyLock::new(Default::default);

/// Runs one of the web player's stored queries, following Spotify when it changes the hash.
async fn web_query(
    auth: Option<(&str, &str)>,
    operation: &str,
    hash: &str,
    variables: Value,
) -> Result<Value, ProviderError> {
    let known = NEW_HASHES.lock().unwrap_or_else(|p| p.into_inner()).get(operation).cloned();
    let hash = known.as_deref().unwrap_or(hash);
    let (status, v) = post_query(auth, operation, hash, &variables).await?;
    // Spotify answers "Invalid query hash".
    let (status, v) = if status == reqwest::StatusCode::PRECONDITION_FAILED {
        let new = web_player_hash(operation).await?;
        let answer = post_query(auth, operation, &new, &variables).await?;
        NEW_HASHES.lock().unwrap_or_else(|p| p.into_inner()).insert(operation.to_string(), new);
        answer
    } else {
        (status, v)
    };
    if !status.is_success() {
        return Err(ProviderError::Network(format!("Spotify GQL {status}")));
    }
    Ok(v)
}

/// The scripts of the web player that hold the queries its main one does not.
const LAZY_SCRIPTS: [&str; 4] = ["browse-v2", "xpui-routes-search", "xpui-routes-artist", "xpui-root-dialogs"];

/// The current hash of a query, from the scripts of open.spotify.com.
async fn web_player_hash(operation: &str) -> Result<String, ProviderError> {
    let missing = || ProviderError::Network(format!("Spotify: consulta {operation} indisponível"));
    let get = |url: String| async move {
        let r = CLIENT.get(url).timeout(Duration::from_secs(30)).send().await.map_err(net)?;
        r.text().await.map_err(net)
    };
    let html = get("https://open.spotify.com/".to_string()).await?;
    const SCRIPTS: &str = "https://open.spotifycdn.com/cdn/build/web-player/";
    let main = format!("{SCRIPTS}web-player.");
    let url = html.split('"').find(|s| s.starts_with(&main) && s.ends_with(".js")).ok_or_else(missing)?;
    let js = get(url.to_string()).await?;
    if let Some(hash) = hash_in(&js, operation) {
        return Ok(hash);
    }
    for name in LAZY_SCRIPTS {
        let Some(file) = lazy_script(&js, name) else { continue };
        if let Some(hash) = hash_in(&get(format!("{SCRIPTS}{file}")).await?, operation) {
            return Ok(hash);
        }
    }
    Err(missing())
}

fn hash_in(js: &str, operation: &str) -> Option<String> {
    ["query", "mutation"]
        .iter()
        .find_map(|kind| js.split(&format!("\"{operation}\",\"{kind}\",\"")).nth(1)?.get(..64))
        .filter(|h| h.bytes().all(|b| b.is_ascii_hexdigit()))
        .map(str::to_string)
}

/// `name.<hash>.js`: the main script maps numbers to names, then the same numbers to hashes.
fn lazy_script(js: &str, name: &str) -> Option<String> {
    let (before, after) = js.split_once(&format!(":\"{name}\""))?;
    let digits = before.bytes().rev().take_while(u8::is_ascii_digit).count();
    let id = &before[before.len() - digits..];
    let hash = after.match_indices(&format!("{id}:\"")).find_map(|(i, m)| {
        let own = !after[..i].ends_with(|c: char| c.is_ascii_digit());
        let value = after[i + m.len()..].split('"').next()?;
        (own && value.len() == 8 && value.bytes().all(|b| b.is_ascii_hexdigit())).then_some(value)
    })?;
    Some(format!("{name}.{hash}.js"))
}

async fn post_query(
    auth: Option<(&str, &str)>,
    operation: &str,
    hash: &str,
    variables: &Value,
) -> Result<(reqwest::StatusCode, Value), ProviderError> {
    let anonymous;
    let token = match auth {
        Some((t, _)) => t,
        None => {
            anonymous = anonymous_token(false).await?;
            &anonymous
        }
    };
    let body = serde_json::json!({
        "variables": variables,
        "operationName": operation,
        "extensions": {"persistedQuery": {"version": 1, "sha256Hash": hash}}
    });
    let mut req = CLIENT
        .post(GQL_ENDPOINT)
        .bearer_auth(token)
        .header("Accept-Language", accept_language())
        .header("app-platform", "WebPlayer")
        .header("Origin", "https://open.spotify.com")
        .header("Referer", "https://open.spotify.com/")
        .json(&body);
    if let Some((_, client_token)) = auth {
        req = req.header("client-token", client_token);
    }
    let resp = req.send().await.map_err(net)?;
    let status = resp.status();
    // Error pages are not always JSON; the status says enough.
    Ok((status, resp.json().await.unwrap_or(Value::Null)))
}

const HOME_HASH: &str = "b15801631eddd11480e2ffff75f2e7e68678c3f2fa4e9893829ee6b7dff1ff0b";
/// Spotify's voice DJ, which only its own apps can play.
const DJ: &str = "37i9dQZF1EYkqdzj48dyYq";

/// A titled row of the user's Spotify home ("Made for you", "Your top mixes"...).
#[derive(Debug, Clone, PartialEq)]
pub struct Shelf {
    pub title: String,
    pub items: Vec<CatalogItem>,
}

/// The home of the signed-in user, or the public one without `auth`.
/// `time_zone` is an IANA name; Spotify picks some rows by the hour.
pub async fn home(auth: Option<(&str, &str)>, time_zone: &str) -> Result<Vec<Shelf>, ProviderError> {
    let v = web_query(
        auth,
        "home",
        HOME_HASH,
        serde_json::json!({
            "homeEndUserIntegration": "INTEGRATION_WEB_PLAYER",
            "timeZone": time_zone,
            "sp_t": "",
            "facet": "",
            "sectionItemsLimit": 12,
            "includeEpisodeContentRatingsV2": false,
            "includeHomeChapterVideoCards": false
        }),
    )
    .await?;
    parse_home(&v).ok_or_else(|| ProviderError::Network("Spotify GQL: resposta vazia".to_string()))
}

fn parse_home(v: &Value) -> Option<Vec<Shelf>> {
    let sections = v.pointer("/data/home/sectionContainer/sections/items")?.as_array()?;
    Some(sections.iter().filter_map(parse_shelf).collect())
}

/// A titled row of the home or of a browse page.
fn parse_shelf(s: &Value) -> Option<Shelf> {
    let kind = s.pointer("/data/__typename")?.as_str()?;
    if !matches!(kind, "HomeGenericSectionData" | "BrowseGenericSectionData") {
        return None;
    }
    let title = s.pointer("/data/title/transformedLabel")?.as_str()?.trim().to_string();
    let items: Vec<_> = s
        .pointer("/sectionItems/items")?
        .as_array()?
        .iter()
        .filter_map(|i| parse_catalog_item(i.pointer("/content/data")?))
        .filter(|i| i.id != DJ)
        .collect();
    (!title.is_empty() && !items.is_empty()).then_some(Shelf { title, items })
}

const ARTIST_HASH: &str = "eafb1620d783ece118e72fbfede2b0064483e029d3c1aafafa1c2de0e25a89e7";

/// The playlists on an artist's page: Spotify's about them, their own, then the ones they
/// are found on.
pub async fn artist_playlists(auth: Option<(&str, &str)>, id: &str) -> Result<Vec<CatalogItem>, ProviderError> {
    let v = web_query(
        auth,
        "queryArtistOverview",
        ARTIST_HASH,
        serde_json::json!({"uri": format!("spotify:artist:{id}"), "locale": "", "preReleaseV2": false}),
    )
    .await?;
    parse_artist_playlists(&v)
        .ok_or_else(|| ProviderError::Network("Spotify GQL: resposta vazia".to_string()))
}

fn parse_artist_playlists(v: &Value) -> Option<Vec<CatalogItem>> {
    let artist = v.pointer("/data/artistUnion").filter(|a| a.is_object())?;
    let mut seen = HashSet::new();
    Some(
        ["/relatedContent/featuringV2/items", "/profile/playlistsV2/items", "/relatedContent/discoveredOnV2/items"]
            .iter()
            .filter_map(|p| artist.pointer(p)?.as_array())
            .flatten()
            .filter_map(|i| parse_catalog_item(i.get("data")?))
            .filter(|i| i.kind == "playlist" && seen.insert(i.id.clone()))
            .collect(),
    )
}

fn parse_search_all(v: &Value) -> Option<SearchAll> {
    let root = v.pointer("/data/searchV2").filter(|r| r.is_object())?;
    let items = |key: &str| -> Vec<CatalogItem> {
        root.pointer(&format!("/{key}/items"))
            .and_then(Value::as_array)
            .map(|l| l.iter().filter_map(|i| parse_catalog_item(i.get("data")?)).collect())
            .unwrap_or_default()
    };
    Some(SearchAll {
        tracks: parse_gql_page(v).tracks,
        artists: items("artists"),
        albums: items("albumsV2"),
        playlists: items("playlists"),
        shows: [items("podcasts"), items("audiobooks")].concat(),
        episodes: root
            .pointer("/episodes/items")
            .and_then(Value::as_array)
            .map(|l| l.iter().filter_map(|i| parse_episode(i.get("data")?)).collect())
            .unwrap_or_default(),
    })
}

fn parse_catalog_item(d: &Value) -> Option<CatalogItem> {
    let mut uri = d.get("uri")?.as_str()?.split(':').skip(1);
    let (uri_kind, id) = (uri.next()?, uri.next().filter(|id| id_ok(id))?);
    let text = |p: &str| d.pointer(p).and_then(Value::as_str).unwrap_or_default().to_string();
    let art = |p: &str| d.pointer(p).and_then(Value::as_array).and_then(|a| best_cover_url(a));
    let (kind, name, by, artwork) = match uri_kind {
        "artist" => (
            "artist".to_string(),
            text("/profile/name"),
            String::new(),
            art("/visuals/avatarImage/sources"),
        ),
        "album" => {
            let by = d
                .pointer("/artists/items")
                .and_then(Value::as_array)
                .map(|a| {
                    a.iter()
                        .filter_map(|x| x.pointer("/profile/name").and_then(Value::as_str))
                        .collect::<Vec<_>>()
                        .join(", ")
                })
                .unwrap_or_default();
            let kind = match text("/type").as_str() {
                "SINGLE" => "single",
                "EP" => "ep",
                _ => "album",
            };
            (kind.to_string(), text("/name"), by, art("/coverArt/sources"))
        }
        "playlist" => (
            "playlist".to_string(),
            text("/name"),
            text("/ownerV2/data/name"),
            art("/images/items/0/sources"),
        ),
        "show" => {
            let book = d.get("__typename").and_then(Value::as_str) == Some("Audiobook");
            let by = if book { text("/authorsV2/0/name") } else { text("/publisher/name") };
            (if book { "audiobook" } else { "show" }.to_string(), text("/name"), by, art("/coverArt/sources"))
        }
        _ => return None,
    };
    (!name.is_empty()).then(|| CatalogItem {
        id: id.to_string(),
        kind,
        name,
        by,
        artwork,
        year: d.pointer("/date/year").and_then(Value::as_i64).map(|y| y as i32),
        can_edit: false,
    })
}

#[cfg(test)]
mod search_all_tests {
    use super::*;

    #[test]
    fn reads_every_kind_and_skips_what_it_cannot_open() {
        let v = serde_json::json!({"data": {"searchV2": {
            "tracksV2": {"items": []},
            "albumsV2": {"items": [
                {"data": {"uri": "spotify:album:6ZG5lRT77aJ3btmArcykra", "name": "Parachutes", "type": "ALBUM",
                          "date": {"year": 2000}, "artists": {"items": [{"profile": {"name": "Coldplay"}}]},
                          "coverArt": {"sources": [{"url": "https://i.scdn.co/image/a", "width": 64},
                                                   {"url": "https://i.scdn.co/image/b", "width": 640}]}}},
                {"data": {"uri": "spotify:prerelease:6ZG5lRT77aJ3btmArcykra", "name": "Soon"}},
                {"data": {"__typename": "NotFound"}}
            ]},
            "artists": {"items": [{"data": {"uri": "spotify:artist:4gzpq5DPGxSnKTe4SA8HAU", "profile": {"name": "Coldplay"}}}]},
            "playlists": {"items": [{"data": {"uri": "spotify:playlist:5zRQ7JxTWtkSP1GSJ6UWi1", "name": "Mix",
                                               "ownerV2": {"data": {"name": "Ana"}}}}]}
        }}});
        let s = parse_search_all(&v).unwrap();
        assert_eq!(s.albums.len(), 1);
        assert_eq!((s.albums[0].by.as_str(), s.albums[0].year), ("Coldplay", Some(2000)));
        assert!(s.albums[0].artwork.as_deref().unwrap().ends_with("/b"));
        assert_eq!(s.artists[0].kind, "artist");
        assert_eq!(s.playlists[0].by, "Ana");
        assert!(parse_search_all(&serde_json::json!({"data": null})).is_none());
    }

    #[test]
    fn home_keeps_titled_rows_with_something_to_open() {
        let playlist = |id: &str, name: &str| {
            serde_json::json!({"content": {"data": {"uri": format!("spotify:playlist:{id}"), "name": name}}})
        };
        let row = |kind: &str, title: &str, items: Vec<Value>| {
            serde_json::json!({"data": {"__typename": kind, "title": {"transformedLabel": title}},
                               "sectionItems": {"items": items}})
        };
        let mix = || playlist("37i9dQZF1E35uV8SvyzPLm", "Daily Mix 1");
        let v = serde_json::json!({"data": {"home": {"sectionContainer": {"sections": {"items": [
            row("HomeGenericSectionData", "Feito para você", vec![mix(), playlist(DJ, "DJ"),
                serde_json::json!({"content": {"data": {"uri": "spotify:track:6ZG5lRT77aJ3btmArcykra", "name": "x"}}}),
                serde_json::json!({"content": {"__typename": "UnknownType"}})]),
            row("HomeShortsSectionData", "", vec![mix()]),
            row("HomeGenericSectionData", "Só DJ", vec![playlist(DJ, "DJ")]),
        ]}}}}});
        let shelves = parse_home(&v).unwrap();
        assert_eq!(shelves.len(), 1);
        assert_eq!(shelves[0].title, "Feito para você");
        assert_eq!(shelves[0].items.iter().map(|i| i.name.as_str()).collect::<Vec<_>>(), ["Daily Mix 1"]);
        assert!(parse_home(&serde_json::json!({"data": {"home": null}})).is_none());
    }

    #[test]
    fn finds_a_lazy_script_and_its_hashes() {
        let js = r#"{12:"other",512:"browse-v2",7:"x"}[e]+"."+{12:"aaaaaaaa",1512:"bbbbbbbb",512:"da402321"}[e]"#;
        assert_eq!(lazy_script(js, "browse-v2").as_deref(), Some("browse-v2.da402321.js"));
        assert_eq!(lazy_script(js, "none"), None);
        let h = "a".repeat(64);
        assert_eq!(hash_in(&format!(r#"l("addX","mutation","{h}")"#), "addX"), Some(h));
    }

    #[tokio::test]
    #[ignore = "network"]
    async fn live_lazy_hash() {
        let v = web_query(None, "browseAll", &"0".repeat(64), serde_json::json!({
            "pagePagination": {"offset": 0, "limit": 10}, "sectionPagination": {"offset": 0, "limit": 99},
            "browseEndUserIntegration": "INTEGRATION_WEB_PLAYER"})).await.unwrap();
        assert!(v.pointer("/data/browseStart").is_some());
        assert!(!browse(None, None).await.unwrap().categories.is_empty());
    }

    #[tokio::test]
    #[ignore = "network"]
    async fn live_home() {
        for s in home(None, "America/Sao_Paulo").await.unwrap() {
            println!("{} ({})", s.title, s.items.len());
        }
        // A retired hash must lead to the current one.
        let vars = serde_json::json!({"homeEndUserIntegration": "INTEGRATION_WEB_PLAYER", "timeZone": "UTC",
            "sp_t": "", "facet": "", "sectionItemsLimit": 2, "includeEpisodeContentRatingsV2": false});
        let v = web_query(None, "home", &"0".repeat(64), vars).await.unwrap();
        assert!(!parse_home(&v).unwrap().is_empty());
    }

    #[tokio::test]
    #[ignore = "network"]
    async fn live_artist_playlists() {
        // Coldplay
        let l = artist_playlists(None, "4gzpq5DPGxSnKTe4SA8HAU").await.unwrap();
        for p in &l {
            println!("{} | {} | {:?}", p.name, p.by, p.artwork);
        }
        assert!(NEW_HASHES.lock().unwrap().is_empty(), "ARTIST_HASH is old");
        assert!(!l.is_empty());
    }

    #[tokio::test]
    #[ignore = "network"]
    async fn live_search() {
        let s = search_all(None, "coldplay").await.unwrap();
        println!("{} {} {} {}", s.tracks.len(), s.artists.len(), s.albums.len(), s.playlists.len());
        assert!(!s.tracks.is_empty() && !s.artists.is_empty() && !s.albums.is_empty() && !s.playlists.is_empty());
    }
}
