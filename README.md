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
You need Flutter, JDK 17, Rust with the `aarch64-linux-android` target, and the
Android SDK and NDK on `PATH`. The scripts find the app from their own folder;
set `LOOP_ENV` to a shell script that sets up those tools if they are not
already on `PATH` (by default `../tools/env.sh` next to the app is used when it
exists).

1. `scripts/build-native.sh` builds the plugin host for arm64 Android.
   `native/.cargo/config.toml` holds the NDK linker path for the author's
   machine; change it to match your NDK.
2. `scripts/build-apk.sh` (or `scripts/build-apk.ps1` on Windows, which also
   stops the build if drive C: runs low on space) builds the APK.

Release builds are signed with the key described by `LOOP_KEY_PROPERTIES`
(default `../../keys/key.properties` beside the repository). Without it, the
debug key is used, and such an APK cannot update an installed release.

## Background playback
LOOP plays through an Android foreground service (`audio_service`) with a
media notification and lock-screen controls. Between songs, while the next
link is fetched, the service stays in the foreground and keeps its wake lock;
streams also hold a Wi-Fi lock. If music still stops on a locked phone, check
the phone's own battery settings for LOOP (some makers stop background apps
regardless of Android's rules): set LOOP's battery use to "Unrestricted".

## Licence
GPL-2.0. The plugin host is derived from
[BloomeeTunes](https://github.com/HemantKArya/BloomeeTunes); see
[native/NOTICE.md](native/NOTICE.md).
