//! Spotify's own personalised Home ("Made For you", Daily Mix, Discover Weekly, radios…),
//! after Cyder's `pathfinder.rs`: the GraphQL the web player uses
//! (`api-partner.spotify.com`), with the session's first-party token. None of it is in
//! the Web API. The queries are persisted: their sha256 changes with each web player
//! build, so they're read from its bundle (kept 12 h) and read again when Pathfinder
//! doesn't know one. Internal, and can change without notice.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::time::Duration;

use librespot_core::Session;
use serde_json::{Value, json};

use crate::spotify::{List, Shelf};

const ENDPOINT: &str = "https://api-partner.spotify.com/pathfinder/v2/query";
const WEB_PLAYER: &str = "https://open.spotify.com/";
const BUNDLE_PREFIX: &str = "https://open.spotifycdn.com/cdn/build/web-player/";
/// What the web player sends; Pathfinder picks the answer's shape by it.
const APP_VERSION: &str = "896000000";
const UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0 Safari/537.36";
const HASH_TTL: Duration = Duration::from_secs(12 * 3600);
/// The last `home` hash known (web player of September 2026), for when the bundle can't be read.
const HOME_FALLBACK: &str = "76243c78b0e20ecdbe41b794dec8cbe73f75e585b0a7201b8d2e84578412847a";

/// Every `"<op>","query|mutation","<sha256>"` in the bundle: how the web player declares its queries.
pub(crate) fn extract_hashes(js: &str) -> HashMap<String, String> {
    let mut out = HashMap::new();
    for marker in ["\",\"query\",\"", "\",\"mutation\",\""] {
        let mut from = 0;
        while let Some(pos) = js[from..].find(marker) {
            let at = from + pos;
            from = at + marker.len();
            let Some(hash) = js.get(from..from + 64) else { continue };
            if !hash.bytes().all(|b| b.is_ascii_hexdigit()) {
                continue;
            }
            let Some(start) = js[..at].rfind('"') else { continue };
            let name = &js[start + 1..at];
            if !name.is_empty() && name.len() < 80 && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_') {
                out.entry(name.to_string()).or_insert_with(|| hash.to_string());
            }
        }
    }
    out
}

async fn scrape_hashes(http: &reqwest::Client) -> Result<HashMap<String, String>, String> {
    let html = http.get(WEB_PLAYER).header("user-agent", UA).send().await.map_err(|e| e.to_string())?.text().await.map_err(|e| e.to_string())?;
    let mut hashes = HashMap::new();
    let mut from = 0;
    while let Some(pos) = html[from..].find(BUNDLE_PREFIX) {
        let at = from + pos;
        let end = html[at..].find(|c: char| c == '"' || c == '\'' || c.is_whitespace()).map_or(html.len(), |e| at + e);
        from = end.max(at + 1);
        let url = &html[at..end];
        // The main bundle has nearly every query; vendor's and encore's have none.
        if !(url.ends_with(".js") && url.contains("/web-player.")) {
            continue;
        }
        if let Ok(r) = http.get(url).header("user-agent", UA).send().await
            && let Ok(js) = r.text().await
        {
            hashes.extend(extract_hashes(&js));
        }
    }
    if hashes.is_empty() { Err("no query in the web player's bundle".into()) } else { Ok(hashes) }
}

fn hashes_path(cache: &Path) -> PathBuf {
    cache.join("pathfinder-hashes.json")
}

fn saved_hash(cache: &Path, op: &str) -> Option<String> {
    let map: HashMap<String, String> = serde_json::from_slice(&std::fs::read(hashes_path(cache)).ok()?).ok()?;
    map.get(op).cloned()
}

async fn hash_for(http: &reqwest::Client, cache: &Path, op: &str, refresh: bool) -> String {
    let fresh = std::fs::metadata(hashes_path(cache)).and_then(|m| m.modified()).ok().and_then(|t| t.elapsed().ok()).is_some_and(|age| age < HASH_TTL);
    if !refresh && fresh && let Some(h) = saved_hash(cache, op) {
        return h;
    }
    match scrape_hashes(http).await {
        Ok(map) => {
            let _ = std::fs::create_dir_all(cache).and_then(|()| std::fs::write(hashes_path(cache), serde_json::to_vec(&map).unwrap_or_default()));
            map.get(op).cloned().unwrap_or_else(|| HOME_FALLBACK.into())
        }
        Err(e) => {
            log::warn!("pathfinder: the web player's hashes: {e}");
            saved_hash(cache, op).unwrap_or_else(|| HOME_FALLBACK.into())
        }
    }
}

/// The session's first-party token (its login5's) and client token: the pair the official client sends.
async fn first_party_tokens(session: &Session) -> Result<(String, String), String> {
    let token = session.login5().auth_token().await.map_err(|e| e.to_string())?;
    let client = session.spclient().client_token().await.map_err(|e| e.to_string())?;
    Ok((token.access_token, client))
}

async fn post(http: &reqwest::Client, token: &str, client_token: &str, op: &str, hash: &str, vars: &Value) -> Result<(u16, Value), String> {
    let body = json!({ "variables": vars, "operationName": op, "extensions": { "persistedQuery": { "version": 1, "sha256Hash": hash } } });
    let r = http
        .post(ENDPOINT)
        .bearer_auth(token)
        .header("client-token", client_token)
        .header("app-platform", "WebPlayer")
        .header("spotify-app-version", APP_VERSION)
        .header("accept", "application/json")
        // Shelf titles in the app's language.
        .header("accept-language", crate::i18n::current())
        .header("user-agent", UA)
        .json(&body)
        .send()
        .await
        .map_err(|e| e.to_string())?;
    let status = r.status().as_u16();
    Ok((status, r.json().await.unwrap_or(Value::Null)))
}

fn unknown_hash(v: &Value) -> bool {
    v["errors"].as_array().is_some_and(|e| e.iter().any(|e| e["message"].as_str().is_some_and(|m| m.contains("PersistedQueryNotFound") || m.contains("persisted query"))))
}

fn get<'a>(v: &'a Value, path: &[&str]) -> &'a Value {
    path.iter().fold(v, |cur, k| match k.parse::<usize>() {
        Ok(i) if cur.is_array() => &cur[i],
        _ => &cur[*k],
    })
}

fn get_str<'a>(v: &'a Value, path: &[&str]) -> Option<&'a str> {
    get(v, path).as_str().filter(|s| !s.is_empty())
}

/// The picture of about 300 px (the 640 one is too big for a card).
fn image(d: &Value) -> Option<String> {
    let spots: [&[&str]; 5] = [
        &["images", "items", "0", "sources"],
        &["coverArt", "sources"],
        &["visuals", "avatarImage", "sources"],
        &["podcastV2", "data", "coverArt", "sources"],
        &["albumOfTrack", "coverArt", "sources"],
    ];
    spots.iter().find_map(|p| {
        get(d, p).as_array()?.iter()
            .filter_map(|s| Some((s["url"].as_str()?, s["width"].as_i64().unwrap_or(0))))
            .min_by_key(|(_, w)| (w - 300).abs())
            .map(|(u, _)| u.to_string())
    })
}

/// Spotify's playlist descriptions without their HTML tags ("<a href=…>Drake</a>, …").
fn plain(text: &str) -> String {
    let mut out = String::new();
    let mut inside = false;
    for c in text.chars() {
        match c {
            '<' => inside = true,
            '>' => inside = false,
            c if !inside => out.push(c),
            _ => {}
        }
    }
    out.replace("&amp;", "&").replace("&#x27;", "'").replace("&#39;", "'").replace("&quot;", "\"").replace('\n', " ")
}

fn artists_line(d: &Value) -> Option<String> {
    let names: Vec<&str> = d["artists"]["items"].as_array()?.iter().filter_map(|a| get_str(a, &["profile", "name"])).collect();
    (!names.is_empty()).then(|| names.join(", "))
}

/// An item of Home as a list; songs and episodes alone (no page here) are left out.
fn card(v: &Value) -> Option<List> {
    let d = [get(v, &["content", "data"]), get(v, &["itemV2", "data"])].into_iter().find(|d| !d.is_null()).unwrap_or(v);
    let uri = get_str(d, &["uri"]).or_else(|| get_str(v, &["uri"]))?;
    // The DJ is a context only Spotify's apps play.
    if uri == "spotify:playlist:37i9dQZF1EYkqdzj48dyYq" {
        return None;
    }
    let kind = uri.split(':').nth(1)?;
    let name = get_str(d, &["name"]).or_else(|| get_str(d, &["profile", "name"]))?.to_owned();
    let owner = match kind {
        "playlist" => get_str(d, &["description"]).map(plain).filter(|s| !s.trim().is_empty()).or_else(|| get_str(d, &["ownerV2", "data", "name"]).map(str::to_owned)),
        "album" => artists_line(d),
        "artist" => Some(crate::tr!("spotify-artist").to_owned()),
        _ => return None,
    };
    Some(List { name, uri: uri.to_owned(), owner: owner.unwrap_or_default(), cover: image(d) })
}

/// Home's sections, in Spotify's order, without the empty ones.
fn shelves(data: &Value) -> Vec<Shelf> {
    get(data, &["home", "sectionContainer", "sections", "items"])
        .as_array()
        .map(|secs| {
            // Real shelves only: the "baseline" ones are a feed of single cards, and "Recents" has one item.
            secs.iter()
                .filter(|s| s["data"]["__typename"] == "HomeGenericSectionData")
                .filter_map(|s| {
                    let title = ["transformedLabel", "text", "originalLabel"].iter().find_map(|k| get_str(s, &["data", "title", k]))?.to_owned();
                    let lists: Vec<List> = s["sectionItems"]["items"].as_array()?.iter().filter_map(card).collect();
                    (!lists.is_empty()).then_some((title, lists))
                })
                .collect()
        })
        .unwrap_or_default()
}

/// The time zone as Pathfinder takes it: by the offset ("Etc/GMT+3" is UTC-3, the sign turned round).
fn time_zone() -> String {
    match crate::ytmapi::utc_offset_minutes() / 60 {
        0 => "UTC".into(),
        h if h > 0 => format!("Etc/GMT-{h}"),
        h => format!("Etc/GMT+{}", -h),
    }
}

/// Spotify's personalised Home. `cache`: where the query hashes are kept.
pub async fn home(session: &Session, cache: &Path) -> Result<Vec<Shelf>, String> {
    let http = crate::proxy::http();
    let (token, client_token) = first_party_tokens(session).await?;
    let vars = json!({
        "homeEndUserIntegration": "INTEGRATION_WEB_PLAYER",
        "timeZone": time_zone(),
        "sp_t": "",
        "facet": "",
        "sectionItemsLimit": 12,
        "includeEpisodeContentRatingsV2": false,
    });
    let mut hash = hash_for(&http, cache, "home", false).await;
    let mut refreshed = false;
    loop {
        let (status, v) = post(&http, &token, &client_token, "home", &hash, &vars).await?;
        if (200..300).contains(&status) && !v["data"].is_null() {
            let shelves = shelves(&v["data"]);
            return if shelves.is_empty() { Err("Pathfinder's Home came empty".into()) } else { Ok(shelves) };
        }
        // A hash it doesn't know: the web player is read again, once.
        if unknown_hash(&v) && !refreshed {
            refreshed = true;
            hash = hash_for(&http, cache, "home", true).await;
            continue;
        }
        return Err(format!("pathfinder home ({status}): {}", v["errors"][0]["message"].as_str().unwrap_or("no data")));
    }
}

/// What an artist's page adds to what the session has: fans also like, the playlists it's
/// on, its monthly listeners and its wide header picture.
#[derive(Default)]
pub struct ArtistExtras {
    pub related: Vec<List>,
    pub playlists: Vec<List>,
    pub monthly: Option<u64>,
    pub header: Option<String>,
}

pub async fn artist(session: &Session, cache: &Path, uri: &str) -> Result<ArtistExtras, String> {
    let http = crate::proxy::http();
    let (token, client_token) = first_party_tokens(session).await?;
    let vars = json!({ "uri": uri, "locale": "", "includePrerelease": true });
    let op = "queryArtistOverview";
    let mut hash = hash_for(&http, cache, op, false).await;
    let mut refreshed = false;
    loop {
        let (status, v) = post(&http, &token, &client_token, op, &hash, &vars).await?;
        if (200..300).contains(&status) && !v["data"]["artistUnion"].is_null() {
            return Ok(artist_extras(&v["data"]["artistUnion"]));
        }
        if unknown_hash(&v) && !refreshed {
            refreshed = true;
            hash = hash_for(&http, cache, op, true).await;
            continue;
        }
        return Err(format!("pathfinder artist ({status}): {}", v["errors"][0]["message"].as_str().unwrap_or("no data")));
    }
}

fn artist_extras(a: &Value) -> ArtistExtras {
    let items = |path: &[&str]| get(a, path).as_array().cloned().unwrap_or_default();
    let unwrap = |i: &Value| if i["data"].is_null() { i.clone() } else { i["data"].clone() };
    let related = items(&["relatedContent", "relatedArtists", "items"]).iter().map(unwrap).filter_map(|d| card(&d)).collect();
    let mut playlists: Vec<List> = Vec::new();
    for path in [["relatedContent", "featuringV2", "items"], ["relatedContent", "discoveredOnV2", "items"]] {
        for l in items(&path).iter().map(unwrap).filter_map(|d| card(&d)) {
            if !playlists.iter().any(|p| p.uri == l.uri) {
                playlists.push(l);
            }
        }
    }
    let header = get(a, &["visuals", "headerImage", "sources"]).as_array().and_then(|s| s.iter().max_by_key(|x| x["maxWidth"].as_u64().or(x["width"].as_u64()).unwrap_or(0))).and_then(|x| x["url"].as_str()).map(str::to_owned);
    ArtistExtras { related, playlists, monthly: get(a, &["stats", "monthlyListeners"]).as_u64(), header }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_an_artist_overview() {
        let a = json!({"stats": {"monthlyListeners": 42}, "visuals": {"headerImage": {"sources": [{"url": "small", "maxWidth": 640}, {"url": "wide", "maxWidth": 2660}]}},
            "relatedContent": {"relatedArtists": {"items": [{"uri": "spotify:artist:r", "profile": {"name": "R"}}]},
            "featuringV2": {"items": [{"data": {"uri": "spotify:playlist:p", "name": "This Is X"}}]},
            "discoveredOnV2": {"items": [{"data": {"uri": "spotify:playlist:p", "name": "This Is X"}}, {"data": {"uri": "spotify:playlist:q", "name": "Mix"}}]}}});
        let e = artist_extras(&a);
        assert_eq!((e.monthly, e.header.as_deref(), e.related.len(), e.playlists.len()), (Some(42), Some("wide"), 1, 2));
    }

    #[test]
    fn reads_hashes_from_a_bundle() {
        let js = r#"new i.l("home","query","76243c78b0e20ecdbe41b794dec8cbe73f75e585b0a7201b8d2e84578412847a",null);
            x("bad name!","query","76243c78b0e20ecdbe41b794dec8cbe73f75e585b0a7201b8d2e84578412847a"); y("short","query","abc");"#;
        let h = extract_hashes(js);
        assert_eq!(h.get("home").map(String::as_str), Some(HOME_FALLBACK));
        assert_eq!(h.len(), 1);
    }

    #[test]
    fn parses_home_sections() {
        let data = json!({"home": {"sectionContainer": {"sections": {"items": [
            {"data": {"__typename": "HomeFeedBaselineSectionData", "title": {"text": "Loose"}}, "sectionItems": {"items": [{"content": {"data": {"uri": "spotify:playlist:x", "name": "x"}}}]}},
            {"data": {"__typename": "HomeGenericSectionData", "title": {"transformedLabel": "Made For gabs"}}, "sectionItems": {"items": [
                {"content": {"data": {"uri": "spotify:playlist:37i9", "name": "Daily Mix 1", "description": "<a href=\"x\">Drake</a>, A$AP Rocky",
                    "images": {"items": [{"sources": [{"url": "big", "width": 640}, {"url": "mid", "width": 300}]}]}}}},
                {"content": {"data": {"uri": "spotify:album:a", "name": "Disco", "artists": {"items": [{"profile": {"name": "Band"}}]}, "coverArt": {"sources": [{"url": "c"}]}}}},
                {"content": {"data": {"uri": "spotify:episode:e", "name": "Episode"}}},
                {"content": {"data": {"uri": "spotify:playlist:37i9dQZF1EYkqdzj48dyYq", "name": "DJ"}}}
            ]}},
            {"data": {"__typename": "HomeGenericSectionData", "title": {"text": "Empty"}}, "sectionItems": {"items": []}}
        ]}}}});
        let s = shelves(&data);
        assert_eq!(s.len(), 1);
        assert_eq!(s[0].0, "Made For gabs");
        assert_eq!(s[0].1.len(), 2);
        assert_eq!(s[0].1[0].owner, "Drake, A$AP Rocky");
        assert_eq!(s[0].1[0].cover.as_deref(), Some("mid"));
        assert_eq!(s[0].1[1].owner, "Band");
    }
}
