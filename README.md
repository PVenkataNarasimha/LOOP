# LOOP

An open source Android music player with a glass interface, synced lyrics and
WebAssembly plugins. Built with Flutter and Rust.

- Music sources, charts, lyrics and importers come from third-party `.bex`
  plugins that you install inside the app. No plugins are included here.
- Plays your own audio files, with playlists, liked songs and a queue.
- Checks GitHub Releases for updates and installs them from inside the app.

LOOP is not affiliated with any music service. You are responsible for using
plugins in line with the terms of the services they connect to.

## Building
The scripts in `scripts/` assume the project lives in `D:/Projects/MUSIC`, with
Flutter, JDK 17, Rust and the Android SDK/NDK in `D:/Projects/MUSIC/tools`.

1. `scripts/build-native.sh` builds the plugin host for arm64 Android.
2. `scripts/build-apk.ps1` builds the APK.

## Licence
GPL-2.0. The plugin host is derived from
[BloomeeTunes](https://github.com/HemantKArya/BloomeeTunes); see
[native/NOTICE.md](native/NOTICE.md).
