<div align="center">
  <img src="assets/icon/icon.png" alt="Cyder app icon" width="96">
  <h1>Cyder</h1>
  <p><strong>YouTube Music and Spotify in one fast, native desktop app.</strong></p>
  <p>Built in Rust with egui. Spotify plays through Spotify's own Soloist player; YouTube Music plays in the app.</p>
</div>

## Features

- Pick YouTube Music or Spotify on first launch, and switch any time in Settings.
- Spotify: your library, Spotify's own playlists (Daily Mix, daylist…), Home, search, artist pages and a queue, played on the Soloist.
- Synced, word-by-word lyrics for both services.
- English and Brazilian Portuguese.

## Setting up Spotify

The first launch walks you through it:

1. Make an app in Spotify's [developer dashboard](https://developer.spotify.com/dashboard), add `http://127.0.0.1:5589/callback` as its redirect URI, and paste its Client ID.
2. Sign in once more in the browser page that opens, for Spotify's own playlists.
3. Paste your Soloist key (needs Spotify Premium).

## Building

```sh
cargo build --release
```

## Credits

Cyder is a modified version of [ytm-rs](https://github.com/grapedjuice/ytm-rs) by grapedjuice and its contributors,
with Spotify support adapted from the original Cyder. Both are free software under the GPL.

## License

GPL-3.0-only. See [LICENSE](LICENSE).
