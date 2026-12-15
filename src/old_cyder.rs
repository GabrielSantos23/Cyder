//! One-time import from the earlier Cyder app, which updates itself into this one: its
//! Spotify Client ID, Spotify sign-in, Soloist key, Soloist install and error-report
//! choice move over on the first launch, so nothing has to be set up again.
//!
//! The earlier app kept its settings in `<config>/cyder` (Roaming on Windows), its
//! sign-in token in the credential store (service `cyder`, user `web-refresh-token`)
//! and its caches in `<cache>/cyder` (Local on Windows).

use std::path::Path;

pub struct Imported {
    pub client_id: String,
    pub send_errors: Option<bool>,
    /// Lists pinned to the top of the sidebar.
    pub pinned: Vec<String>,
}

/// What the earlier app had set up, copied into `data_dir`; `None` without one.
pub fn import(data_dir: &Path) -> Option<Imported> {
    let base = directories::BaseDirs::new()?;
    let (config, cache) = (base.config_dir().join("cyder"), base.cache_dir().join("cyder"));
    let client_id = read_json(&config.join("config.json"))?["client_id"].as_str()?.trim().to_owned();
    if crate::spotify::check_client_id(&client_id).is_err() {
        return None;
    }
    if let Ok(key) = std::fs::read_to_string(config.join("soloist-key"))
        && !key.trim().is_empty()
        && let Err(e) = crate::vault::set(crate::soloist::VAULT, data_dir, key.trim().as_bytes())
    {
        log::warn!("old cyder: soloist key: {e}");
    }
    if let Ok(token) = keyring::Entry::new("cyder", "web-refresh-token").and_then(|e| e.get_password())
        && let Err(e) = crate::vault::set(crate::spotify::VAULT, data_dir, token.as_bytes())
    {
        log::warn!("old cyder: spotify sign-in: {e}");
    }
    let creds = data_dir.join("spotify-session").join("credentials.json");
    if !creds.exists() {
        let _ = std::fs::create_dir_all(data_dir.join("spotify-session"));
        let _ = std::fs::copy(cache.join("credentials").join("credentials.json"), creds);
    }
    if !data_dir.join("soloist").join("soloist.exe").exists() {
        copy_dir(&cache.join("soloist"), &data_dir.join("soloist"));
    }
    let send_errors = read_json(&config.join("settings.json")).and_then(|s| s["send_errors"].as_bool());
    let pinned = read_json(&config.join("pins.json")).and_then(|p| serde_json::from_value(p).ok()).unwrap_or_default();
    log::info!("imported the earlier Cyder's setup");
    Some(Imported { client_id, send_errors, pinned })
}

fn read_json(path: &Path) -> Option<serde_json::Value> {
    serde_json::from_str(std::fs::read_to_string(path).ok()?.trim_start_matches('\u{feff}')).ok()
}

fn copy_dir(from: &Path, to: &Path) {
    let Ok(entries) = std::fs::read_dir(from) else { return };
    let _ = std::fs::create_dir_all(to);
    for entry in entries.flatten() {
        let (src, dest) = (entry.path(), to.join(entry.file_name()));
        if entry.file_type().is_ok_and(|t| t.is_dir()) {
            copy_dir(&src, &dest);
        } else {
            let _ = std::fs::copy(&src, &dest);
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn copies_a_folder_tree() {
        let dir = std::env::temp_dir().join(format!("cyder-old-{}", std::process::id()));
        std::fs::create_dir_all(dir.join("a/b")).unwrap();
        std::fs::write(dir.join("a/b/x.txt"), "hi").unwrap();
        super::copy_dir(&dir.join("a"), &dir.join("c"));
        assert_eq!(std::fs::read_to_string(dir.join("c/b/x.txt")).unwrap(), "hi");
        let _ = std::fs::remove_dir_all(dir);
    }
}
