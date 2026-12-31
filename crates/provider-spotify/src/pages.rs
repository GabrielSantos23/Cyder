//! The signed-in user's library and the pages of Spotify's own app: browse, podcasts,
//! credits and concerts. Every call is one of the web player's stored queries.

use polyhrome_shared::ProviderError;
use serde_json::{json, Value};

use crate::{best_cover_url, id_ok, parse_catalog_item, parse_shelf, web_query, CatalogItem, Shelf};

type Auth<'a> = Option<(&'a str, &'a str)>;

const LIBRARY_HASH: &str = "83c39c86ce0bd2f045ba068154ef1bf7a75483951fa1c7f1bf28a77b9540f38c";
/// `addToLibrary` and `removeFromLibrary` share it.
const SAVE_HASH: &str = "896ebcb47815681340860d121cb5d494e157e2a78d3950385cd54e0393c67148";
const BROWSE_HASH: &str = "dbd8b55e09a58afc52eab438bc228ba28fd72ac2f2148c6c26354980e4579001";
const BROWSE_PAGE_HASH: &str = "b59fec47e2f28e739e0932e3213132c4feea2d7b0c931872d7d636e83f9d4796";
const SHOW_HASH: &str = "7bf63b90dd8f0390e0973bf9ad40ee340732153ee45d942d251183aaa35d4714";
const EPISODES_HASH: &str = "3539d746cf882f3909660de40b4ef472b3f5893a0761d617c282541de5d412c5";
const CHAPTERS_HASH: &str = "8f342d1c624755901657fa65cbb80dd3bacbcca2f6d802f570ae3269d59a403e";
const CREDITS_HASH: &str = "c5ac6204bd7548b8c191923166af82bd119ae3ac6d775354d56ed0dbe54bba3d";
const CONCERTS_HASH: &str = "ef53c43b865496b9890b7167eab1dc614a8949ef9451b3c41184ea888de8bd2b";
const WEB: &str = "INTEGRATION_WEB_PLAYER";

fn empty() -> ProviderError {
    ProviderError::Network("Spotify GQL: resposta vazia".to_string())
}

fn text(v: &Value, path: &str) -> String {
    v.pointer(path).and_then(Value::as_str).unwrap_or_default().to_string()
}

fn list<'a>(v: &'a Value, path: &str) -> &'a [Value] {
    v.pointer(path).and_then(Value::as_array).map(Vec::as_slice).unwrap_or_default()
}

fn cover(v: &Value) -> Option<String> {
    v.pointer("/coverArt/sources").and_then(Value::as_array).and_then(|a| best_cover_url(a))
}

/// Something in the user's library, in the order Spotify shows it.
#[derive(Debug, Clone, PartialEq)]
pub struct LibraryEntry {
    /// `kind` is also `folder` here, whose `id` is the whole address of the folder.
    pub item: CatalogItem,
    /// The folder it is in; empty at the top.
    pub folder: String,
    /// The user made it, so they can rename and delete it.
    pub own: bool,
}

async fn library_page(auth: Auth<'_>, folder: Option<&str>, offset: usize) -> Result<(Vec<Value>, usize), ProviderError> {
    let v = web_query(
        auth,
        "libraryV3",
        LIBRARY_HASH,
        json!({
            "filters": [], "order": null, "textFilter": "", "features": ["LIKED_SONGS"],
            "limit": LIBRARY_PAGE, "offset": offset, "flatten": false, "expandedFolders": [],
            "folderUri": folder, "includeFoldersWhenFlattening": true
        }),
    )
    .await?;
    let page = v.pointer("/data/me/libraryV3").filter(|p| p["__typename"] == "LibraryPage").ok_or_else(empty)?;
    let total = page["totalCount"].as_u64().unwrap_or(0) as usize;
    Ok((list(page, "/items").to_vec(), total))
}

const LIBRARY_PAGE: usize = 400;

/// Playlists, folders, albums, artists and shows the user saved. `user` tells their own
/// playlists apart.
pub async fn library(auth: Auth<'_>, user: &str) -> Result<Vec<LibraryEntry>, ProviderError> {
    let mut out = Vec::new();
    let mut folders = vec![String::new()];
    while let Some(folder) = folders.pop() {
        let mut offset = 0;
        loop {
            let (items, total) = library_page(auth, (!folder.is_empty()).then_some(folder.as_str()), offset).await?;
            offset += items.len();
            let done = items.is_empty() || offset >= total;
            for i in &items {
                let Some(e) = library_entry(i, &folder, user) else { continue };
                if e.item.kind == "folder" {
                    folders.push(e.item.id.clone());
                }
                out.push(e);
            }
            if done {
                break;
            }
        }
    }
    Ok(out)
}

fn library_entry(v: &Value, folder: &str, user: &str) -> Option<LibraryEntry> {
    let d = v.pointer("/item/data")?;
    let mut item = if d["__typename"] == "Folder" {
        CatalogItem {
            id: d["uri"].as_str()?.to_string(),
            kind: "folder".into(),
            name: text(d, "/name"),
            by: String::new(),
            artwork: None,
            year: None,
            can_edit: false,
        }
    } else {
        parse_catalog_item(d)?
    };
    item.can_edit = d.pointer("/currentUserCapabilities/canEditItems").and_then(Value::as_bool).unwrap_or(false);
    let own = item.kind == "playlist" && !user.is_empty() && text(d, "/ownerV2/data/username") == user;
    Some(LibraryEntry { item, folder: folder.into(), own })
}

/// Saves albums, artists, shows or playlists (by address) in the user's library, or takes them out.
pub async fn set_saved(auth: Auth<'_>, uris: &[String], saved: bool) -> Result<(), ProviderError> {
    let (op, vars) = if saved {
        ("addToLibrary", json!({"libraryItemUris": uris, "interactionId": null}))
    } else {
        ("removeFromLibrary", json!({"libraryItemUris": uris}))
    };
    let v = web_query(auth, op, SAVE_HASH, vars).await?;
    let done = v["data"].as_object().is_some_and(|d| {
        d.values().any(|r| r["__typename"].as_str().is_some_and(|t| t.ends_with("LibraryItemsResponse")))
    });
    done.then_some(()).ok_or_else(empty)
}

/// A genre, mood or chart of the browse page.
#[derive(Debug, Clone, PartialEq)]
pub struct Category {
    pub uri: String,
    pub title: String,
    pub artwork: Option<String>,
    /// `#rrggbb`
    pub color: String,
}

fn category(v: &Value) -> Option<Category> {
    let uri = v["uri"].as_str().filter(|u| u.starts_with("spotify:page:"))?;
    let card = v.pointer("/content/data/data/cardRepresentation")?;
    let title = text(card, "/title/transformedLabel");
    (!title.is_empty()).then(|| Category {
        uri: uri.into(),
        title,
        artwork: card.pointer("/artwork/sources").and_then(Value::as_array).and_then(|a| best_cover_url(a)),
        color: text(card, "/backgroundColor/hex"),
    })
}

/// A page of the browse area: rows of music and the categories below it.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct BrowsePage {
    pub title: String,
    pub shelves: Vec<Shelf>,
    pub categories: Vec<Category>,
}

/// The start of the browse area without `uri`, or one of its categories.
pub async fn browse(auth: Auth<'_>, uri: Option<&str>) -> Result<BrowsePage, ProviderError> {
    let (op, hash, root) = match uri {
        None => ("browseAll", BROWSE_HASH, "/data/browseStart"),
        Some(_) => ("browsePage", BROWSE_PAGE_HASH, "/data/browse"),
    };
    let mut vars = json!({
        "pagePagination": {"offset": 0, "limit": 20},
        "sectionPagination": {"offset": 0, "limit": if uri.is_some() { 20 } else { 99 }},
        "browseEndUserIntegration": WEB
    });
    if let Some(uri) = uri {
        vars["uri"] = uri.into();
        vars["includeEpisodeContentRatingsV2"] = false.into();
    }
    let v = web_query(auth, op, hash, vars).await?;
    parse_browse(v.pointer(root).ok_or_else(empty)?).ok_or_else(empty)
}

fn parse_browse(v: &Value) -> Option<BrowsePage> {
    let mut page = BrowsePage { title: text(v, "/header/title/transformedLabel"), ..Default::default() };
    for s in v.pointer("/sections/items")?.as_array()? {
        page.categories.extend(list(s, "/sectionItems/items").iter().filter_map(category));
        page.shelves.extend(parse_shelf(s));
    }
    let mut seen = std::collections::HashSet::new();
    page.categories.retain(|c| seen.insert(c.uri.clone()));
    Some(page)
}

/// An episode of a podcast, or a chapter of an audiobook.
#[derive(Debug, Clone, PartialEq)]
pub struct Episode {
    pub id: String,
    pub title: String,
    pub show: String,
    pub description: String,
    pub artwork: Option<String>,
    pub duration_sec: f64,
    /// `yyyy-mm-dd`; empty for a chapter.
    pub date: String,
    /// Where the user stopped, in seconds.
    pub resume_sec: f64,
    pub finished: bool,
    /// False for what the account must pay for.
    pub playable: bool,
}

/// A podcast or an audiobook.
#[derive(Debug, Clone, PartialEq)]
pub struct Show {
    pub id: String,
    pub title: String,
    pub by: String,
    pub description: String,
    pub artwork: Option<String>,
    pub audiobook: bool,
    pub saved: bool,
    pub episodes: Vec<Episode>,
    /// How many there are, loaded or not.
    pub total: usize,
}

pub async fn show(auth: Auth<'_>, id: &str) -> Result<Show, ProviderError> {
    let uri = format!("spotify:show:{id}");
    let v = web_query(
        auth,
        "queryShowMetadataV2",
        SHOW_HASH,
        json!({"uri": uri, "includeContentCapabilityTrait": false, "includeEpisodeContentRatingsV2": false}),
    )
    .await?;
    let mut show = parse_show(v.pointer("/data/podcastUnionV2").ok_or_else(empty)?).ok_or_else(empty)?;
    (show.episodes, show.total) = episodes(auth, id, show.audiobook, 0).await?;
    Ok(show)
}

fn parse_show(d: &Value) -> Option<Show> {
    let audiobook = d["__typename"] == "Audiobook";
    let id = d["id"].as_str().filter(|id| id_ok(id))?.to_string();
    let authors: Vec<_> = list(d, "/authorsV2").iter().map(|a| text(a, "/name")).collect();
    Some(Show {
        id,
        title: text(d, "/name"),
        by: if audiobook { authors.join(", ") } else { text(d, "/publisher/name") },
        description: text(d, "/description"),
        artwork: cover(d),
        audiobook,
        saved: d["saved"].as_bool().unwrap_or(false),
        episodes: Vec::new(),
        total: 0,
    })
}

/// Up to 50 episodes from `offset`, newest first (chapters in order), and how many exist.
pub async fn episodes(
    auth: Auth<'_>,
    show: &str,
    audiobook: bool,
    offset: usize,
) -> Result<(Vec<Episode>, usize), ProviderError> {
    let (op, hash, path) = if audiobook {
        ("queryBookChapters", CHAPTERS_HASH, "/data/podcastUnionV2/chaptersV2")
    } else {
        ("queryPodcastEpisodes", EPISODES_HASH, "/data/podcastUnionV2/episodesV2")
    };
    let v = web_query(
        auth,
        op,
        hash,
        json!({"uri": format!("spotify:show:{show}"), "offset": offset, "limit": 50, "includeEpisodeContentRatingsV2": false}),
    )
    .await?;
    let page = v.pointer(path).filter(|p| p.is_object()).ok_or_else(empty)?;
    let found: Vec<_> =
        list(page, "/items").iter().filter_map(|i| parse_episode(i.pointer("/entity/data")?)).collect();
    let total = page["totalCount"].as_u64().map_or(found.len(), |n| n as usize);
    Ok((found, total))
}

pub(crate) fn parse_episode(d: &Value) -> Option<Episode> {
    let id = d["id"]
        .as_str()
        .or_else(|| d["uri"].as_str()?.strip_prefix("spotify:episode:"))
        .filter(|id| id_ok(id))?
        .to_string();
    let title = text(d, "/name");
    let show = d.pointer("/podcastV2/data").or(d.pointer("/audiobookV2/data")).unwrap_or(&Value::Null);
    (!title.is_empty()).then(|| Episode {
        id,
        title,
        show: text(show, "/name"),
        description: text(d, "/description"),
        artwork: cover(d).or_else(|| cover(show)),
        duration_sec: d.pointer("/duration/totalMilliseconds").and_then(Value::as_f64).unwrap_or(0.0) / 1000.0,
        date: text(d, "/releaseDate/isoString").chars().take(10).collect(),
        resume_sec: d.pointer("/playedState/playPositionMilliseconds").and_then(Value::as_f64).unwrap_or(0.0) / 1000.0,
        finished: text(d, "/playedState/state") == "COMPLETED",
        playable: d.pointer("/playability/playable").and_then(Value::as_bool).unwrap_or(true),
    })
}

/// Someone who took part in a song.
#[derive(Debug, Clone, PartialEq)]
pub struct Credit {
    pub name: String,
    /// What they did, in the app's language.
    pub role: String,
    /// The heading Spotify puts them under.
    pub group: String,
    /// They have an artist page.
    pub artist: bool,
}

/// Who made a song, and the label that released it.
pub async fn credits(auth: Auth<'_>, track: &str) -> Result<(Vec<Credit>, Vec<String>), ProviderError> {
    let v = web_query(
        auth,
        "queryTrackCreditsGroupedModal",
        CREDITS_HASH,
        json!({"trackUri": format!("spotify:track:{track}"), "contributorsLimit": 100, "contributorsOffset": 0,
               "enableAiDisclosure": false}),
    )
    .await?;
    parse_credits(&v).ok_or_else(empty)
}

fn parse_credits(v: &Value) -> Option<(Vec<Credit>, Vec<String>)> {
    let t = v.pointer("/data/trackUnion/creditsTrait")?;
    let people = list(t, "/contributors/items")
        .iter()
        .map(|c| Credit {
            name: text(c, "/name"),
            role: text(c, "/role"),
            group: text(c, "/roleGroup/name"),
            artist: text(c, "/uri").starts_with("spotify:artist:"),
        })
        .filter(|c| !c.name.is_empty())
        .collect();
    Some((people, list(t, "/sources/items").iter().map(|s| text(s, "/name")).filter(|s| !s.is_empty()).collect()))
}

#[derive(Debug, Clone, PartialEq)]
pub struct Concert {
    /// Its page on Spotify's site.
    pub url: String,
    pub title: String,
    pub city: String,
    /// ISO time at the venue.
    pub date: String,
}

/// The artist's next concerts, soonest first.
pub async fn concerts(auth: Auth<'_>, artist: &str) -> Result<Vec<Concert>, ProviderError> {
    let v = web_query(
        auth,
        "ArtistConcerts",
        CONCERTS_HASH,
        json!({"artistUri": format!("spotify:artist:{artist}"), "geoHash": null, "includeNearby": false}),
    )
    .await?;
    let mut found: Vec<_> = list(&v, "/data/concerts/concerts/items")
        .iter()
        .filter_map(|i| parse_concert(i.get("data")?))
        .collect();
    found.sort_by(|a, b| a.date.cmp(&b.date));
    Ok(found)
}

fn parse_concert(d: &Value) -> Option<Concert> {
    let id = d["uri"].as_str()?.strip_prefix("spotify:concert:").filter(|id| id_ok(id))?;
    Some(Concert {
        url: format!("https://open.spotify.com/concert/{id}"),
        title: text(d, "/title"),
        city: text(d, "/location/city"),
        date: text(d, "/startDateIsoString"),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const ID: &str = "6ZG5lRT77aJ3btmArcykra";

    #[test]
    fn library_keeps_folders_and_tells_own_playlists() {
        let folder = json!({"item": {"data": {"__typename": "Folder", "name": "Treino", "uri": "spotify:user:ana:folder:1"}}});
        let e = library_entry(&folder, "", "ana").unwrap();
        assert_eq!((e.item.kind.as_str(), e.item.id.as_str(), e.own), ("folder", "spotify:user:ana:folder:1", false));
        let list = json!({"item": {"data": {"uri": format!("spotify:playlist:{ID}"), "name": "Mix",
            "currentUserCapabilities": {"canEditItems": true}, "ownerV2": {"data": {"name": "Ana", "username": "ana"}}}}});
        let e = library_entry(&list, "f", "ana").unwrap();
        assert_eq!((e.folder.as_str(), e.own, e.item.can_edit), ("f", true, true));
        assert!(!library_entry(&list, "", "bia").unwrap().own);
        assert!(library_entry(&json!({"item": {"data": {"__typename": "PseudoPlaylist", "uri": "spotify:collection:tracks"}}}), "", "").is_none());
    }

    #[test]
    fn browse_splits_rows_from_categories() {
        let card = json!({"uri": "spotify:page:p1", "content": {"data": {"data": {"cardRepresentation": {
            "title": {"transformedLabel": "Rock"}, "backgroundColor": {"hex": "#dc148c"}, "artwork": {"sources": [{"url": "https://i.scdn.co/a"}]}}}}}});
        let v = json!({"header": {"title": {"transformedLabel": "Música"}}, "sections": {"items": [
            {"data": {"__typename": "BrowseGenericSectionData", "title": {"transformedLabel": "Novas"}},
             "sectionItems": {"items": [{"content": {"data": {"uri": format!("spotify:playlist:{ID}"), "name": "Mix"}}}]}},
            {"data": {"__typename": "BrowseGridSectionData", "title": {"transformedLabel": "Tudo"}},
             "sectionItems": {"items": [card, card, {"uri": "spotify:xlink:x"}]}}]}});
        let p = parse_browse(&v).unwrap();
        assert_eq!((p.title.as_str(), p.shelves.len(), p.categories.len()), ("Música", 1, 1));
        assert_eq!(p.categories[0].color, "#dc148c");
    }

    #[test]
    fn reads_episodes_credits_and_concerts() {
        let e = parse_episode(&json!({"id": ID, "name": "Ep", "duration": {"totalMilliseconds": 61000},
            "releaseDate": {"isoString": "2026-12-30T03:00:00Z"}, "podcastV2": {"data": {"name": "Show"}},
            "playedState": {"playPositionMilliseconds": 5000, "state": "IN_PROGRESS"}})).unwrap();
        assert_eq!((e.show.as_str(), e.duration_sec, e.resume_sec, e.date.as_str()), ("Show", 61.0, 5.0, "2026-12-30"));
        assert!(e.playable && !e.finished);
        let (people, labels) = parse_credits(&json!({"data": {"trackUnion": {"creditsTrait": {
            "contributors": {"items": [{"name": "Ana", "role": "Compositora", "roleGroup": {"name": "Composição"}, "uri": null}]},
            "sources": {"items": [{"name": "Selo"}]}}}}})).unwrap();
        assert_eq!((people[0].role.as_str(), people[0].artist, labels[0].as_str()), ("Compositora", false, "Selo"));
        let c = parse_concert(&json!({"uri": format!("spotify:concert:{ID}"), "title": "Tour", "location": {"city": "Recife"},
            "startDateIsoString": "2027-04-14T18:30-03:00"})).unwrap();
        assert_eq!(c.city, "Recife");
        assert!(c.url.ends_with(ID));
    }
}
