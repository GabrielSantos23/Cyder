# Security & Privacy Policy — Waveform

## Transparency

Waveform publishes its complete **client source code** (`flutter_app/` and `crates/`) so users and security researchers can independently verify the application's behavior on Windows.

### Network Destinations

The client communicates only with the following services:

| Destination | Purpose | Required? |
|---|---|---|
| `music.polyhrome.online` | Optional account login, library sync, Smart Wave, shared rooms, curated album catalog, and OTA update checks | Optional (local playback & search work standalone) |
| `soundcloud.com` / `api-v2.soundcloud.com` | Track search and audio streaming | Only when using SoundCloud |
| `youtube.com` / `music.youtube.com` / `googlevideo.com` | Track search and audio streaming | Only when using YouTube Music |
| `bandcamp.com` | Track search and audio streaming | Only when using Bandcamp |
| `api.deezer.com` / `itunes.apple.com` | Public album tracklists and cover art metadata | Only when viewing albums / artist discographies |
| `lrclib.net` / `genius.com` | Song lyrics lookup | Only when opening lyrics |
| `open.spotify.com` / `api.music.yandex.net` | Reading public playlist track names | Only when the user explicitly imports a playlist link |

### Local Storage & Data

- All downloaded tracks, playlists, favorites, and settings are stored locally on your device.
- Authentication tokens are stored using platform secure storage (`flutter_secure_storage`).
- The local audio proxy listens exclusively on `127.0.0.1` (loopback only), protected by a per-launch random 128-bit session token (`PROXY_TOKEN`).

### Official Release Hardening

Official binaries distributed through `music.polyhrome.online` and GitHub Releases are compiled from this client codebase using:

- Flutter Dart AOT obfuscation (`--obfuscate --split-debug-info`).
- Stripped Rust native libraries (`strip = "symbols"`, `lto = "thin"`, `--remap-path-prefix`).

## Reporting a Vulnerability

If you discover a security vulnerability in Waveform (client or backend), please do **not** open a public issue containing exploit details.

Instead, report it through:

- **GitHub Security Advisories** (Private Vulnerability Reporting) in this repository.
- In-app Feedback or Telegram, by contacting the project author directly.

Security reports are reviewed promptly. Contributors who wish to be acknowledged will receive credit.

## License

Waveform is licensed under the **MIT License**.

You are free to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the software, subject to the conditions of the MIT License.

See the [LICENSE](LICENSE) file for the full license text.