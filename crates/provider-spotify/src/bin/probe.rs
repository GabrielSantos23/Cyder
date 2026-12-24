//! Live probe: proves what Spotify hands out without a server or a key.
//!
//! Run from the crate folder:
//!   cargo run --bin probe
//!
//! Expected:
//!   • old track  → preview URL           (keyless, works)
//!   • new track  → "no preview" error     (substitute() will swap in a copy)
//!   • search     → anonymous GQL results  (no API key or login)

use polyhrome_provider_spotify::{search_tracks, stream_source};

#[tokio::main]
async fn main() {
    // 1. Keyless playback: an old track that HAS a 30-second preview.
    //    "Never Gonna Give You Up" — Rick Astley.
    let old = "11dFghVXANMlKmJXsNCbNl";
    match stream_source(old).await {
        Ok((url, _)) => println!("✅ faixa antiga — há prévia: {url}"),
        Err(e) => println!("❌ faixa antiga — prévia: {e}"),
    }

    // 2. A recent release that usually ships WITHOUT a preview → substitute().
    //    "VOGUE" — Don Toliver (Top 50 Global).
    let fresh = "0KZi2EIPlUGzm75Mcp9MGo";
    match stream_source(fresh).await {
        Ok((url, _)) => println!("✅ faixa nova — há prévia: {url}"),
        Err(e) => println!("⚠️  faixa nova — sem prévia (tocará a cópia de outra plataforma): {e}"),
    }

    // 3. Search: anonymous embed token + GQL, no API key or login.
    match search_tracks("lil peep").await {
        Ok(list) => {
            println!("✅ busca: {} resultados", list.len());
            for c in list.iter().take(5) {
                println!(
                    "   • {} — {} ({}s)",
                    c.title,
                    c.artist.as_deref().unwrap_or("?"),
                    c.duration_sec.unwrap_or(0.0) as u32
                );
            }
        }
        Err(e) => println!("⚠️  busca: {e}"),
    }
}
