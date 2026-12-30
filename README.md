# Waveform

A modern music player for **Windows**, built with **Flutter + Rust**.

Music listening with offline caching, synchronized lyrics, and playlist transfers.

![Waveform home screen with the player and the queue](docs/screenshots/desktop.jpg)

| Flow Paper theme | Equalizer |
| --- | --- |
| ![Home screen in the light Flow Paper theme](docs/screenshots/light-theme.jpg) | ![Equalizer with six presets and three bands](docs/screenshots/equalizer.jpg) |

## Features

- **Flow Matrix and Flow Paper themes:** Pure OLED black and clean light paper aesthetics.
- **Native Rust core:** Local audio proxy, WASAPI output, volume normalization, caching, and search.
- **Windows integration:** Configurable local and global shortcuts, system tray, and System Media Transport Controls (SMTC).
- **Music sources:** SoundCloud, YouTube Music, Spotify, Bandcamp, and local audio files, with a customizable search provider.
- **Playlist transfers:** Yandex Music, VK Music, Spotify, Apple Music, YouTube Music, and SoundCloud.
- **Lyrics and albums:** Synchronized lyrics (LRC) and artist pages with discographies.

## Project Structure

```text
├── crates/                 # Rust libraries: audio, database, lyrics, and providers
├── flutter_app/
│   ├── lib/                # Flutter user interface
│   ├── rust/               # FFI bridge and local audio proxy
│   ├── windows/            # Windows project and EXE packaging
│   └── test/               # Automated tests
├── LICENSE                 # MIT License
└── SECURITY.md             # Security policy
```

## Building and Testing

### Requirements

- Flutter SDK
- Rust and Cargo
- Visual Studio with Desktop development with C++

### Build

```bash
cd flutter_app

flutter pub get
flutter analyze lib test
flutter test

flutter build windows --release
```

The executable will be generated at:

```text
build/windows/x64/runner/Release/cyder.exe
```

### Rust Tests

```bash
cd flutter_app/rust
cargo test --lib
```

## License

Waveform is open-source software licensed under the **MIT License**.

You are free to use, copy, modify, merge, publish, distribute, sublicense, and sell copies of the software, subject to the terms of the MIT License.

See [LICENSE](LICENSE) for the complete license text.