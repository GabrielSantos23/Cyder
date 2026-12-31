//! Changes to the user's Spotify library, and what they share with friends.

use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::{anyhow, ensure};
use librespot_core::{Session, SpotifyId};
use librespot_protocol::playlist4_external::{
    op, Add, CreateListReply, Delta, Item, ItemAttributes, ListAttributes, ListAttributesPartialState,
    ListChanges, ListUpdateRequest, Mov, Op, Rem, SelectedListContent, UpdateListAttributes,
};
use protobuf::Message;
use reqwest::header::{HeaderMap, HeaderValue, ACCEPT, CONTENT_TYPE};
use reqwest::Method;
use serde_json::{json, Value};

use crate::api::core::make_spotify_track;
use crate::api::spotify::{SpotifyFriend, SpotifyJam};
use crate::spotify_session::{rootlist, session};

async fn json_request(s: &Session, method: Method, path: &str, body: Option<Value>) -> anyhow::Result<Value> {
    const JSON: HeaderValue = HeaderValue::from_static("application/json");
    let mut headers = HeaderMap::from_iter([(ACCEPT, JSON)]);
    if body.is_some() {
        headers.insert(CONTENT_TYPE, JSON);
    }
    let body = body.map(|b| b.to_string());
    let bytes = s.spclient().request(&method, path, Some(headers), body.as_deref().map(str::as_bytes)).await?;
    // A deletion answers with nothing.
    Ok(if bytes.is_empty() { Value::Null } else { serde_json::from_slice(&bytes)? })
}

fn playlist_id(id: &str) -> anyhow::Result<SpotifyId> {
    SpotifyId::from_base62(id).map_err(|_| anyhow!("Spotify: playlist inválida"))
}

fn item(uri: &str) -> Item {
    Item { uri: Some(uri.into()), ..Default::default() }
}

fn changes(list: &SelectedListContent, ops: Vec<Op>) -> ListChanges {
    ListChanges {
        base_revision: list.revision.clone(),
        deltas: vec![Delta { base_version: list.revision.clone(), ops, ..Default::default() }],
        ..Default::default()
    }
}

async fn change(s: &Session, id: &str, ops: impl FnOnce(&SelectedListContent) -> Vec<Op>) -> anyhow::Result<()> {
    let list = SelectedListContent::parse_from_bytes(&s.spclient().get_playlist(&playlist_id(id)?).await?)?;
    let ops = ops(&list);
    if !ops.is_empty() {
        let path = format!("/playlist/v2/playlist/{id}/changes");
        s.spclient().request_with_protobuf(&Method::POST, &path, None, &changes(&list, ops)).await?;
    }
    Ok(())
}

/// Changes the user's own list of playlists and folders.
async fn change_rootlist(s: &Session, ops: impl FnOnce(&SelectedListContent) -> Vec<Op>) -> anyhow::Result<()> {
    // Positions count from the start of the whole list, so it is read to the end.
    let mut list = rootlist(s, 0).await?;
    loop {
        let have = list.contents.items.len();
        if have >= list.length() as usize {
            break;
        }
        let mut next = rootlist(s, have).await?;
        ensure!(!next.contents.items.is_empty() && next.revision == list.revision, "Spotify: a biblioteca mudou");
        list.contents.mut_or_insert_default().items.append(&mut next.contents.mut_or_insert_default().items);
    }
    let ops = ops(&list);
    if !ops.is_empty() {
        let path = format!("/playlist/v2/user/{}/rootlist/changes", s.username());
        s.spclient().request_with_protobuf(&Method::POST, &path, None, &changes(&list, ops)).await?;
    }
    Ok(())
}

fn now_ms() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_millis() as i64)
}

fn add_first(uris: &[String]) -> Op {
    let attributes = ItemAttributes { timestamp: Some(now_ms()), ..Default::default() };
    let items = uris.iter().map(|u| Item { attributes: Some(attributes.clone()).into(), ..item(u) }).collect();
    Op {
        kind: Some(op::Kind::ADD.into()),
        add: Some(Add { items, add_first: Some(true), ..Default::default() }).into(),
        ..Default::default()
    }
}

fn remove(uris: &[String]) -> Op {
    let items = uris.iter().map(|u| item(u)).collect();
    Op {
        kind: Some(op::Kind::REM.into()),
        rem: Some(Rem { items, items_as_key: Some(true), ..Default::default() }).into(),
        ..Default::default()
    }
}

/// Moves the item at `from` so that it ends up at `to`.
fn move_op(from: usize, to: usize) -> Op {
    // Spotify counts the target before the item leaves its place.
    let to = if to > from { to + 1 } else { to };
    Op {
        kind: Some(op::Kind::MOV.into()),
        mov: Some(Mov {
            from_index: Some(from as i32),
            length: Some(1),
            to_index: Some(to as i32),
            ..Default::default()
        })
        .into(),
        ..Default::default()
    }
}

/// Creates a playlist at the top of the user's library and returns its id.
pub(crate) async fn create_playlist(name: &str) -> anyhow::Result<String> {
    let s = session().await?;
    let request = ListUpdateRequest {
        attributes: Some(ListAttributes { name: Some(name.into()), ..Default::default() }).into(),
        ..Default::default()
    };
    let bytes = s.spclient().request_with_protobuf(&Method::POST, "/playlist/v2/playlist", None, &request).await?;
    let uri = CreateListReply::parse_from_bytes(&bytes)?.uri().to_string();
    let id = uri.strip_prefix("spotify:playlist:").ok_or_else(|| anyhow!("Spotify: playlist não criada"))?;
    change_rootlist(&s, |_| vec![add_first(std::slice::from_ref(&uri))]).await?;
    Ok(id.to_string())
}

/// Puts playlists in the user's library or takes them out, which deletes their own ones.
pub(crate) async fn save_playlists(uris: &[String], saved: bool) -> anyhow::Result<()> {
    change_rootlist(&session().await?, |list| {
        let there = |u: &&String| list.contents.items.iter().any(|i| i.uri() == u.as_str());
        let change: Vec<_> = uris.iter().filter(|u| there(u) != saved).cloned().collect();
        match change.is_empty() {
            true => Vec::new(),
            false if saved => vec![add_first(&change)],
            false => vec![remove(&change)],
        }
    })
    .await
}

pub(crate) async fn rename_playlist(id: &str, name: &str) -> anyhow::Result<()> {
    let s = session().await?;
    let values = ListAttributes { name: Some(name.into()), ..Default::default() };
    let update = UpdateListAttributes {
        new_attributes: Some(ListAttributesPartialState { values: Some(values).into(), ..Default::default() }).into(),
        ..Default::default()
    };
    change(&s, id, |_| {
        vec![Op {
            kind: Some(op::Kind::UPDATE_LIST_ATTRIBUTES.into()),
            update_list_attributes: Some(update).into(),
            ..Default::default()
        }]
    })
    .await
}

/// Takes songs out of a playlist, by their Spotify ids.
pub(crate) async fn remove_from_playlist(id: &str, tracks: &[String]) -> anyhow::Result<()> {
    let uris: Vec<_> = tracks.iter().map(|t| format!("spotify:track:{t}")).collect();
    change(&session().await?, id, |list| {
        let there: Vec<_> =
            uris.into_iter().filter(|u| list.contents.items.iter().any(|i| i.uri() == u)).collect();
        if there.is_empty() { Vec::new() } else { vec![remove(&there)] }
    })
    .await
}

/// Puts the song `track` where the song `target` is, pushing that one aside. Songs are named
/// instead of counted because the app may hide some that it cannot play.
pub(crate) async fn move_in_playlist(id: &str, track: &str, target: &str) -> anyhow::Result<()> {
    change(&session().await?, id, |list| {
        let at = |t: &str| list.contents.items.iter().position(|i| i.uri() == format!("spotify:track:{t}"));
        match (at(track), at(target)) {
            (Some(from), Some(to)) if from != to => vec![move_op(from, to)],
            _ => Vec::new(),
        }
    })
    .await
}

/// A new folder at the top of the library.
pub(crate) async fn create_folder(name: &str) -> anyhow::Result<()> {
    let s = session().await?;
    let id = format!("{:016x}", rand::random::<u64>());
    let name: String = url_name(name);
    change_rootlist(&s, |_| {
        vec![add_first(&[format!("spotify:start-group:{id}:{name}"), format!("spotify:end-group:{id}")])]
    })
    .await
}

/// Folder names travel inside an address, where a space is a "+".
fn url_name(name: &str) -> String {
    name.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' => (b as char).to_string(),
            b' ' => "+".into(),
            _ => format!("%{b:02X}"),
        })
        .collect()
}

/// The last part of `spotify:user:<name>:folder:<id>`.
fn folder_id(uri: &str) -> &str {
    uri.rsplit(':').next().unwrap_or(uri)
}

/// Removes a folder; its playlists stay in the library.
pub(crate) async fn delete_folder(folder: &str) -> anyhow::Result<()> {
    let id = folder_id(folder).to_string();
    change_rootlist(&session().await?, |list| {
        let marks: Vec<_> = list
            .contents
            .items
            .iter()
            .map(|i| i.uri().to_string())
            .filter(|u| is_group(u, "start", &id) || is_group(u, "end", &id))
            .collect();
        if marks.is_empty() { Vec::new() } else { vec![remove(&marks)] }
    })
    .await
}

fn is_group(uri: &str, side: &str, id: &str) -> bool {
    uri.strip_prefix(&format!("spotify:{side}-group:")).is_some_and(|r| r.split(':').next() == Some(id))
}

/// Puts a playlist in a folder, or at the top of the library when `folder` is empty.
pub(crate) async fn move_to_folder(playlist: &str, folder: &str) -> anyhow::Result<()> {
    let uri = format!("spotify:playlist:{playlist}");
    let id = folder_id(folder).to_string();
    change_rootlist(&session().await?, |list| folder_move(list, &uri, &id)).await
}

fn folder_move(list: &SelectedListContent, uri: &str, folder: &str) -> Vec<Op> {
    let items = &list.contents.items;
    let Some(from) = items.iter().position(|i| i.uri() == uri) else { return Vec::new() };
    let to = if folder.is_empty() {
        0
    } else {
        match items.iter().position(|i| is_group(i.uri(), "start", folder)) {
            Some(start) if start > from => start,
            Some(start) => start + 1,
            None => return Vec::new(),
        }
    };
    if from == to { Vec::new() } else { vec![move_op(from, to)] }
}

/// A link that lets who opens it add songs to the playlist; it works for a week.
pub(crate) async fn collaborate_link(id: &str) -> anyhow::Result<String> {
    playlist_id(id)?;
    let body = json!({"permission": {"permissionLevel": "CONTRIBUTOR"}, "ttlMs": "604800000"});
    let path = format!("/playlist-permission/v1/playlist/{id}/permission-grant");
    let v = json_request(&session().await?, Method::POST, &path, Some(body)).await?;
    let token = v["token"].as_str().ok_or_else(|| anyhow!("Spotify: convite não criado"))?;
    Ok(format!("https://open.spotify.com/playlist/{id}?pt={token}"))
}

/// The link that starts a Blend with who opens it.
pub(crate) async fn blend_link() -> anyhow::Result<String> {
    let v = json_request(&session().await?, Method::POST, "/blend-invitation/v1/generate", None).await?;
    v["invite"]
        .as_str()
        .filter(|u| u.starts_with("https://open.spotify.com/"))
        .map(str::to_string)
        .ok_or_else(|| anyhow!("Spotify: convite não criado"))
}

/// What the user's friends heard last.
pub(crate) async fn friends() -> anyhow::Result<Vec<SpotifyFriend>> {
    let v = json_request(&session().await?, Method::GET, "/presence-view/v1/buddylist", None).await?;
    let mut found: Vec<_> = v["friends"].as_array().into_iter().flatten().filter_map(friend).collect();
    found.sort_by_key(|f| std::cmp::Reverse(f.at_ms));
    Ok(found)
}

fn friend(f: &Value) -> Option<SpotifyFriend> {
    let text = |p: &str| f.pointer(p).and_then(Value::as_str).unwrap_or_default().to_string();
    let id = text("/track/uri").strip_prefix("spotify:track:")?.to_string();
    Some(SpotifyFriend {
        name: text("/user/name"),
        image: f.pointer("/user/imageUrl").and_then(Value::as_str).filter(|u| !u.is_empty()).map(str::to_string),
        track: make_spotify_track(
            id,
            text("/track/name"),
            text("/track/artist/name"),
            f.pointer("/track/imageUrl").and_then(Value::as_str).map(str::to_string),
            0.0,
        ),
        at_ms: f["timestamp"].as_i64()?,
    })
}

fn jam(v: &Value) -> Option<SpotifyJam> {
    let token = v["join_session_token"].as_str().filter(|t| t.bytes().all(|b| b.is_ascii_alphanumeric()))?;
    Some(SpotifyJam {
        id: v["session_id"].as_str()?.to_string(),
        link: format!("https://open.spotify.com/socialsession/{token}"),
        members: v["session_members"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|m| m["display_name"].as_str().map(str::to_string))
            .collect(),
        host: v["is_session_owner"].as_bool().unwrap_or(false),
    })
}

/// The Jam the user is in.
pub(crate) async fn jam_now() -> anyhow::Result<Option<SpotifyJam>> {
    match json_request(&session().await?, Method::GET, "/social-connect/v2/sessions/current", None).await {
        Ok(v) => Ok(jam(&v)),
        // Spotify answers 404 outside a Jam.
        Err(e) if e.to_string().contains("404") => Ok(None),
        Err(e) => Err(e),
    }
}

pub(crate) async fn jam_start() -> anyhow::Result<SpotifyJam> {
    let path = "/social-connect/v2/sessions/current_or_new?type=REMOTE";
    let v = json_request(&session().await?, Method::GET, path, None).await?;
    jam(&v).ok_or_else(|| anyhow!("Spotify: Jam não criada"))
}

/// Joins the Jam of an invitation link.
pub(crate) async fn jam_join(link: &str) -> anyhow::Result<SpotifyJam> {
    let token = jam_token(link).ok_or_else(|| anyhow!("Spotify: convite inválido"))?;
    let path = format!("/social-connect/v2/sessions/join/{token}");
    let v = json_request(&session().await?, Method::POST, &path, None).await?;
    jam(&v).ok_or_else(|| anyhow!("Spotify: não foi possível entrar na Jam"))
}

/// The code at the end of `https://open.spotify.com/socialsession/<code>?si=…`.
fn jam_token(link: &str) -> Option<&str> {
    let rest = link.trim().split_once("socialsession/").or_else(|| link.trim().split_once("socialsession:"))?.1;
    let token = rest.split(['?', '/', '#']).next()?;
    (!token.is_empty() && token.bytes().all(|b| b.is_ascii_alphanumeric())).then_some(token)
}

/// Leaves the Jam, or ends it for everyone when the user started it.
pub(crate) async fn jam_leave(id: &str, host: bool) -> anyhow::Result<()> {
    ensure!(!id.is_empty() && id.bytes().all(|b| b.is_ascii_alphanumeric()), "Spotify: Jam inválida");
    let s = session().await?;
    let path = format!("/social-connect/v3/sessions/{id}");
    if host {
        json_request(&s, Method::DELETE, &path, None).await?;
    } else {
        json_request(&s, Method::PUT, &format!("{path}/leave"), None).await?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::core::Track;

    fn list(uris: &[&str]) -> SelectedListContent {
        let mut l = SelectedListContent { revision: Some(vec![7]), ..Default::default() };
        l.contents.mut_or_insert_default().items = uris.iter().map(|u| item(u)).collect();
        l
    }

    /// What Spotify does with a move: the target is counted before the item leaves.
    fn applied(uris: &[&str], op: &Op) -> Vec<String> {
        let mut l: Vec<String> = uris.iter().map(|u| u.to_string()).collect();
        let (from, to) = (op.mov.from_index() as usize, op.mov.to_index() as usize);
        let x = l.remove(from);
        l.insert(if to > from { to - 1 } else { to }, x);
        l
    }

    #[test]
    fn moves_land_where_asked() {
        assert_eq!(applied(&["a", "b", "c"], &move_op(0, 2)), ["b", "c", "a"]);
        assert_eq!(applied(&["a", "b", "c"], &move_op(2, 0)), ["c", "a", "b"]);
    }

    #[test]
    fn playlists_go_in_and_out_of_folders() {
        let (a, b) = ("spotify:playlist:a", "spotify:playlist:b");
        let (start, end) = ("spotify:start-group:f1:Treino", "spotify:end-group:f1");
        let all = [a, start, b, end];
        let into = folder_move(&list(&all), a, "f1");
        assert_eq!(applied(&all, &into[0]), [start, a, b, end]);
        let out = folder_move(&list(&all), b, "");
        assert_eq!(applied(&all, &out[0]), [b, a, start, end]);
        let after = [start, b, end, a];
        assert_eq!(applied(&after, &folder_move(&list(&after), a, "f1")[0]), [start, a, b, end]);
        assert!(folder_move(&list(&all), a, "gone").is_empty());
        assert_eq!(folder_id("spotify:user:ana:folder:f1"), "f1");
        assert_eq!(url_name("Mês 1"), "M%C3%AAs+1");
    }

    #[test]
    fn reads_jams_and_friends() {
        for l in ["https://open.spotify.com/socialsession/1LZN?si=x", "spotify:socialsession:1LZN"] {
            assert_eq!(jam_token(l), Some("1LZN"));
        }
        assert_eq!(jam_token("https://open.spotify.com/socialsession/../x"), None);
        let f = friend(&json!({"timestamp": 5, "user": {"name": "Ana", "imageUrl": ""},
            "track": {"uri": "spotify:track:t", "name": "Yellow", "artist": {"name": "Coldplay"}}})).unwrap();
        assert_eq!((f.name.as_str(), f.image, f.track.artist.as_str()), ("Ana", None, "Coldplay"));
    }

    /// Makes a playlist and a folder, changes both and removes them.
    #[test]
    #[ignore = "network and login; writes to the account"]
    fn live_playlist_life() {
        use crate::spotify_session::{add_to_playlist, init, library, open, set_saved};
        crate::api::core::RT.block_on(async {
            init(std::env::var("POLY_SPOTIFY_DIR").unwrap());
            let before = library().await.unwrap().len();
            let id = create_playlist("Waveform teste").await.unwrap();
            let work = async {
                let t = ["3AJwUDP919kvQ9QcozQPxg", "4PTG3Z6ehGkBFwjybzWkR8", "0VjIjW4GlUZAMYd2vXMi3b"].map(String::from);
                add_to_playlist(&id, &t).await?;
                move_in_playlist(&id, &t[0], &t[2]).await?;
                let ids = |l: Vec<Track>| l.into_iter().map(|t| t.id).collect::<Vec<_>>();
                ensure!(ids(open("playlist", &id).await?.1) == [&t[1], &t[2], &t[0]].map(Clone::clone), "order");
                move_in_playlist(&id, &t[0], &t[1]).await?;
                ensure!(ids(open("playlist", &id).await?.1) == t, "order back");
                remove_from_playlist(&id, &t[..1]).await?;
                ensure!(ids(open("playlist", &id).await?.1) == t[1..], "removed");
                rename_playlist(&id, "Waveform teste 2").await?;
                ensure!(open("playlist", &id).await?.0.name == "Waveform teste 2", "name");
                create_folder("Pasta de teste ç").await?;
                let all = library().await?;
                let f = all.iter().find(|e| e.item.name == "Pasta de teste ç").ok_or_else(|| anyhow!("folder"))?.item.id.clone();
                move_to_folder(&id, &f).await?;
                let inside = library().await?.iter().any(|e| e.item.id == id && e.folder == f && e.own);
                move_to_folder(&id, "").await?;
                let outside = library().await?.iter().any(|e| e.item.id == id && e.folder.is_empty());
                delete_folder(&f).await?;
                ensure!(inside && outside, "folder move {inside} {outside}");
                anyhow::Ok(())
            }
            .await;
            set_saved(&[format!("spotify:playlist:{id}")], false).await.unwrap();
            work.unwrap();
            assert_eq!(library().await.unwrap().len(), before);
        });
    }

    #[test]
    #[ignore = "network and login"]
    fn live_social() {
        use crate::spotify_session::init;
        crate::api::core::RT.block_on(async {
            init(std::env::var("POLY_SPOTIFY_DIR").unwrap());
            println!("friends {}", friends().await.unwrap().len());
            println!("jam {:?}", jam_now().await.unwrap());
            let jam = jam_start().await.unwrap();
            println!("started {jam:?}");
            assert!(jam.host && jam_now().await.unwrap().is_some());
            jam_leave(&jam.id, jam.host).await.unwrap();
            assert!(jam_now().await.unwrap().is_none());
        });
    }
}
