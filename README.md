# LOOP

An open source Android music player with a glass interface, synced lyrics and
sandboxed WebAssembly plugins. Built with Flutter and Rust.

LOOP is not affiliated with any music service. Music sources, charts, lyrics
and importers come from third-party `.bex` plugins that you choose to install;
none are included here. You are responsible for using plugins in line with the
terms of the services they connect to.

## Features

**Playback**
- Background playback through an Android foreground media service, with a
  media notification and lock-screen, headset and Bluetooth controls
- Pauses when headphones are unplugged and for calls or other apps' sound
- Queue, shuffle, repeat, and radio that keeps itself going from a song
- The queue and position are restored when LOOP is reopened
- When a song will not play, LOOP retries once for passing network errors,
  then tries the same song from another installed source (checked by title,
  artist and length), then skips; it stops after four failures in a row and
  says why. A stalled stream is caught after 25 seconds
- When the connection drops, the music waits up to 10 minutes for it and goes
  on from the same second, also with the phone locked
- Keep the music going: when the queue is nearly over LOOP adds similar
  songs, ordered by what you play, like and skip (can be turned off)
- Queues and radio follow the last few songs you heard, not only the current
  one. A slider sets how many new artists they bring, "Don't suggest this" in
  a song's menu keeps a song away, and the taste profile can be reset
- Swipe a song in the queue right to add it to a playlist, or left to remove
  it; in search results, right adds to a playlist and left plays it next
- Sleep timer: after a set time or at the end of the song
- Equalizer using Android's built-in effect: per-band gains, built-in presets
  (Flat, Bass boost, Treble boost, Vocal, Loudness) and your own presets
- Optional spectrum visualizer (off by default)
- Now Playing leads with previous, play and next; shuffle and repeat are
  smaller; Lyrics, Queue and More (sleep timer, playback settings, LAN) sit
  below, and the layout adapts to small and large screens

**Library**
- Your own audio files, liked songs and playlists; import playlists from links
- One Collection card: Liked songs, On this phone, Downloads, Songs, Albums,
  Artists, Recently played, Most played and LOOP Wrapped, then playlists as
  cards with sorting
- A play counts after 30 seconds (or half of a short song); leaving sooner
  counts as a skip. The same song from two sources counts as one
- LOOP Wrapped: listening time, plays, unique songs, top songs, artists and
  albums with artwork, and a monthly chart that crosses years correctly;
  counted on the phone only, and no genres because sources do not report
  them reliably

**Downloads**
- Download from the song menu or Now Playing, with progress, size and time
  left; pause, resume (continues where it stopped), cancel and retry
- Downloads play offline, keep their artwork, and have their own page and
  Library section. Removing a download keeps the song in your library
- Works with every installed music source: songs are saved through the
  plugin that plays them (its own download links if it has them, otherwise
  its playback audio). If a source's server refuses, the same song is saved
  from another installed source and plays for the original too. LOOP never
  bypasses DRM, and refuses stream playlists and web pages instead of saving
  them as songs
- Smart downloads (off by default): keeps songs you play often offline
  within a space limit, Wi-Fi only by default, keeps liked songs, removes
  songs you stopped playing, and pauses when the phone runs low on space
- Backup and restore

**Now Playing and lyrics**
- Large artwork with colours taken from it (can be turned off)
- Synced lyrics that follow the song, with word-by-word highlighting when the
  lyrics have word timings (from a plugin, or enhanced LRC `<mm:ss.xx>` stamps)
- Timing adjustment per song, and full-screen lyrics

**Search**
- One search field and a small source selector: All sources, This phone, or
  one music source. Results come once you stop typing, in one list where
  every song shows a small label for its source, its length, a play button
  and a menu; the same song from several sources is shown once
- Result type (songs, albums, artists, playlists) and "Only songs I can
  download" are in the filter sheet. A source that fails gets a Retry
- The default source, on/off switches and an install link are under
  Settings → Search sources; the first search asks where to look
- Typing waits briefly before searching online, late answers are dropped,
  and recent results are kept for five minutes
- Music sources come only from installed plugins; LOOP has no built-in
  online service

**Performance**
- Settings → Performance: High quality, Balanced or Battery saver. On first
  run LOOP suggests one from the phone's memory, processors and screen
  refresh rate
- Glass panels on a screen share one blur pass, the moving backdrop runs at
  30 fps and stops when hidden or in the background, and Balanced and
  Battery saver keep 90/120 Hz screens at 60 Hz
- Separate settings for animations (Full, Reduced, Off) and artwork quality
- Optional diagnostics on that page: start-up time, frame times, slow
  frames, memory and last search time, measured only while the page is open
- Plugins load after the first screen appears

**Plugins**
- Install from plugin repositories or from a `.bex` file; updates, versions,
  on/off switch, error messages and a log of recent activity per plugin
- Installed plugins update themselves (checked once a day). A `.bex` file you
  installed yourself is replaced only by a newer version
- Checksums are verified for plugins published as GitHub release files

**Home and first run**
- Home: greeting, Recently played, Recommended for you,
  Because you played, More from your top artist, Your most played, and a few
  new discoveries from the music source (browse-by-category lists removed)
- A short first-run setup: welcome, music sources (each installed only after
  you confirm, or skipped), performance mode, and listening choices

**LOOP for Windows**
- A full music player for the PC (`desktop/`), using the same music sources,
  that pairs with the phone by QR code: see and control what plays on either
  device, and move the music between them (the receiving device starts first)
- Next and Previous start in about a tenth of a second (the next song is
  prepared ahead); Windows media keys and the media flyout control LOOP
- Settings in modules like the phone's; covers cached on disk; small memory
  use (about 50 MB)

**Other**
- LAN listening sessions, themes and layout customization
- Checks GitHub Releases for updates and installs them from inside the app,
  after verifying size and SHA-256; Android then checks the signature

## Installing
Download the APK from the
[latest release](https://github.com/PVenkataNarasimha/LOOP/releases/latest)
and open it on an arm64 Android phone (Android 7 or newer). Later updates are
offered inside LOOP under Settings.

For Windows (10 or 11, 64-bit), download `LOOP.exe` from the same release and
run it; it needs no installer. Pair it with the phone from the phone's
Settings → Computer. Details: [desktop/README.md](desktop/README.md).

## Building
You need Flutter (stable), JDK 17, Rust with the `aarch64-linux-android`
target, and the Android SDK and NDK. The scripts find the app from their own
folder; set `LOOP_ENV` to a shell script that puts those tools on `PATH` if they
are not there already (by default `../tools/env.sh` beside the app is used when
it exists).

1. `scripts/build-native.sh` builds the plugin host (`native/`) for arm64 and
   copies it into `android/app/src/main/jniLibs`. `native/.cargo/config.toml`
   holds the NDK linker path for the author's machine; change it to your NDK.
2. `scripts/build-apk.sh` (or `scripts/build-apk.ps1` on Windows, which also
   stops the build if drive C: runs low on space) builds
   `build/app/outputs/flutter-apk/app-release.apk`.

Release builds are signed with the key described by `LOOP_KEY_PROPERTIES`
(default `../../keys/key.properties` beside the repository). Without it the
debug key is used, and such an APK cannot update an installed release.

### Development
- `flutter test` runs the Dart tests; `cargo test` in `native/` and `desktop/`
  the Rust ones. `scripts/build-desktop.sh` builds `build/windows/LOOP.exe`.
- `dart format lib test` (the width is set to 100 in `analysis_options.yaml`)
  and `flutter analyze` before sending changes.

## Architecture
```
lib/
  main.dart            start-up: library, player service, plugins, updater
  core/
    player.dart        LoopPlayer: the one audio player (just_audio) and the
                       audio_service handler behind the notification
    library.dart       liked songs, playlists, history, play counts (JSON file)
    plugins.dart       plugin manager; calls the Rust host on a background isolate
    equalizer.dart     equalizer settings applied to the player
    jam.dart           LAN listening sessions
    updater.dart       GitHub Releases check, download and verification
  ui/                  screens; state is ChangeNotifier/ValueNotifier based
native/                Rust plugin host (WebAssembly components via wasmi)
android/               manifest, MainActivity (updates, Wi-Fi lock, visualizer)
```
Plugin calls go Dart → FFI (`loop_call`, JSON in and out) → Rust host →
WebAssembly. See [docs/PLUGINS.md](docs/PLUGINS.md).

## Troubleshooting
- **Music stops on a locked phone.** LOOP keeps a foreground service and wake
  lock while playing. Some phone makers stop background apps regardless: set
  LOOP's battery use to "Unrestricted" in Android's app settings.
- **No equalizer bands.** Android creates the equalizer with the player; play
  a song first.
- **The visualizer asks for the microphone.** Android guards reading any audio
  output with that permission. LOOP only reads its own sound, only while the
  visualizer is on screen. It is off by default.
- **An update will not install.** It must be signed with the same key as the
  installed app; builds signed with a debug key cannot update a release.
- **Scrolling or animations stutter.** Choose Balanced or Battery saver under
  Settings → Performance; they use lighter blur, smaller artwork and fewer
  animations. Playback is the same in every mode.
- **A source in Search says "Unavailable" or "Turned off".** Turn it on under
  Settings → Search sources, or check its error under Settings → Plugins.
- **A song says "streaming only".** Its plugin's manifest turns downloads
  off. Use "Find it on another source" or import the file.
- **A download failed.** Open Settings → Downloads, then Failed, to see why
  and retry. Downloads need 200 MB free beyond the song itself.
- **Smart downloads does nothing.** It waits for Wi-Fi (unless turned off),
  needs songs played three or more times, and only uses sources that allow
  offline copies. Its history is on its settings page.
- **A plugin fails.** Open it under Settings → Plugins to see its error and
  recent activity, turn it off, or update it.

## Contributing
Issues and pull requests are welcome. Keep changes focused, match the existing
style, add tests for logic in `lib/core` and `native/`, and describe how you
checked the change on a phone when it touches playback.

## Licence
GPL-2.0 (see [LICENSE](LICENSE)). The plugin host is derived from
[BloomeeTunes](https://github.com/HemantKArya/BloomeeTunes); see
[native/NOTICE.md](native/NOTICE.md).
