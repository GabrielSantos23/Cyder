//! Where the optional local `yt-music-api` service lives:
//! `POLYHROME_API_URL` → `DEFAULT_API_BASE`.

pub const DEFAULT_API_BASE: &str = "http://127.0.0.1:8000";

/// Service root, never with a trailing slash.
pub fn api_base() -> String {
    std::env::var("POLYHROME_API_URL")
        .ok()
        .map(|v| v.trim().trim_end_matches('/').to_string())
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| DEFAULT_API_BASE.to_string())
}
