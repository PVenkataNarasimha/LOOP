# LOOP for Windows

A music player for Windows in LOOP's look: home, search, albums, artists,
charts, synced lyrics and your phone's liked songs and playlists. It also
shows and controls what LOOP plays on your phone, and plays it on the PC
when you want, like Spotify Connect. No account and no
internet service: phone and PC talk directly on the same Wi-Fi.

## Use

1. Run `LOOP.exe`. Allow it on private networks if Windows asks.
2. On the phone: Settings, Computer, Scan QR code, and scan the code the PC
   shows (device button at the bottom right, "Pair another phone"). This is
   done once.
3. From then on, whenever LOOP runs on both and they share a Wi-Fi, the PC
   shows the phone's song, queue and position, and its buttons control the
   phone.
4. **Play on this PC** moves the music to the PC from the same place; the
   phone pauses. **Play on (phone)** moves it back. On the phone, the bar
   "Playing on (PC)" has play/pause, next and "play on this phone".
5. With the phone away, the PC shows the last song played on it; play
   continues it on the PC.

Closing the window keeps LOOP in the tray. Quit from the tray icon. Settings
has "Start LOOP with Windows".

To play on the PC, LOOP needs music sources: Settings, **Get music sources**
(the same bloom-factory plugins as the phone, run by LOOP's own plugin host).
Songs saved on the phone, or from a source not installed on the PC, are
found in an installed source by title, artist and length.

## Look

The design follows the LiquidMusic theme and the Liquid Lyrics extension,
redrawn by LOOP's own code (Liquid Lyrics is AGPL and LiquidMusic has no
licence, so nothing was copied):

- The playing song's cover, blurred, fills the window; in Now Playing it
  flows slowly while music plays. Pages sit in one rounded glass panel under
  a slim toolbar: the phone's "l∞p" wordmark, back/forward, Home and Library
  in a glass capsule, one search field in the middle (click it or Ctrl+K;
  Enter searches at once; a chosen source shows in it), a status capsule
  (music sources and phone), Settings. No sidebar, no separate Search tab.
- The player is a floating glass capsule: buttons, an LCD-style display
  with the cover and the song tinted by the cover's colour, then lyrics,
  Up Next, devices, volume and Now Playing; progress runs along its bottom.
  Extras drop away on narrow windows. Settings can make it full width.
- Now Playing (click the song, or Ctrl+L, or F11 for full screen) has three
  views: Artwork, Lyrics and Up next, with a media card beside the lyrics.
  Lyrics fill word by word when the source has word timing, glide to the
  sung line, fade at the edges, show dots in breaks, seek on click and can
  show romanized lines (Hindi, Telugu, Tamil and other Indian scripts,
  Korean, kana, Russian, Greek). In full screen the controls and cursor fade
  after the mouse rests; Esc leaves.
- Settings is organised like the phone's, in modules: Appearance, Playback,
  Music sources (switch each on or off), Downloads (they live on the
  phone), Recommendations (autoplay), Performance and storage (artwork
  cache, memory), Devices (play here or on the phone, pairing) and About
  (updates, licences, diagnostics). Every setting is saved at once.
- Settings, Appearance: Mode (Automatic follows Windows, Dark, Light), Glass
  (Frosted, Liquid, Clear), Background (Fluid, Blur), Motion (Automatic
  follows Windows' animation effects, Full, Reduced), Player (Pill, Wide).
  Lyrics: Word by word, Lines or Calm; left or centre. With Windows
  transparency effects off, surfaces are solid.
- The accent comes from the cover and is darkened or lightened until it
  reads at 4.5:1 on the panels; panels thicken over bright covers so grey
  text stays readable.
- LOOP Wrapped comes from the phone (time, plays, top songs, artists,
  albums, months).

## Playback speed

The song after the one playing is opened ahead (link, first megabyte and
header) a few seconds after a song starts, so Next, Windows' media keys and
the end of a song start it in about a tenth of a second. A prepared song
fetches only what its decoder reads until it plays, so it never takes
bandwidth from the song playing now. Links found lately are remembered for
15 minutes (Previous needs no new request to the source), one HTTP client
reuses connections, and presses in quick succession fetch only the last
song. Settings, Playback can turn preparing off.

## Windows integration

LOOP registers one media session (`src/media.rs`) on a hidden window of its
own, so it works while LOOP lives in the tray: the media flyout shows the
song, artist, cover and position, and its buttons, the media keys and
headset buttons play, pause, skip and seek on whichever device plays now
(this PC or the connected phone). With nothing playing, or the phone away,
the session is switched off so the keys go to other apps. Windows knows
LOOP by the app id `LOOP.Desktop` (name and icon registered under
`HKCU\Software\Classes\AppUserModelId`), and LOOP.exe carries version
details naming it "LOOP".

## Handover between devices

The device receiving the music starts first; the other one stops only when
it says its audio started (`started`), so a song that cannot play there
simply goes on where it was (`notstarted`, or after 25-30 s without an
answer). A phone that keeps playing during the handover is joined at its
current position. Phones and PCs from before 0.5 keep the old order.

## Memory

Covers are kept on disk (`art/` in the data folder, up to 120 MB, oldest
removed first), fetched once per link whatever size is drawn, the playing
song's first.

The window is drawn on the CPU (`src/soft.rs`) through GDI, so no graphics
driver is loaded, and only the changed part of the window is repainted.
With the window open and plugins loaded: about 70-90 MB private at
1440x900 (album art and plugins). Plugins unload after two idle minutes and
when the window closes (music sources stay while the PC plays); in the tray
about 16 MB private.

## How it works

| Part | File |
|---|---|
| Pairing, finding the phone, messages | `src/link.rs` (WebSocket on TCP 47631, UDP 47632) |
| What plays where, buttons, handover | `src/core.rs` |
| Fetching in 1 MB ranges and playing | `src/audio.rs` (rodio + Symphonia: AAC/MP4, MP3, FLAC, Vorbis) |
| Music sources | `src/sources.rs` (links `../native`, LOOP's plugin host) |
| Home, search, albums, charts, lyrics | `src/browse.rs` |
| Window and tray | `src/window.rs`, `src/soft.rs` |
| Screen, navigation, toolbar, keys | `src/ui.rs` (egui) |
| Colours, glass, appearance settings, contrast | `src/ui/theme.rs` |
| Cover art, the flowing cover background | `src/ui/art.rs` |
| Icons, buttons, capsules, sliders, segmented controls | `src/ui/kit.rs` |
| Home, Search, Library, song lists, Wrapped, Settings, pairing | `src/ui/pages.rs` |
| Floating player, Up Next, devices | `src/ui/player.rs` |
| Now Playing and lyrics (word by word) | `src/ui/stage.rs` |
| Romanized lyrics | `src/roman.rs` |
| Icons (Lucide, ISC licence; `src/ui/icons/`) | `src/ui/icons.rs` |
| Wordmark (read from the phone's `lib/ui/logo_path.dart`) | `src/ui/brand.rs` |
| Infinity app icon (window, tray, .exe via `build.rs`) | `src/mark.rs` |
| Windows media session (flyout, media keys), app identity | `src/media.rs` |
| Phone side | `lib/core/pc_link.dart`, `lib/ui/computer_page.dart` |

The QR code holds the PC's id, its address and a random 32-byte key. On
every connection the PC sends a random challenge and the phone answers with
HMAC-SHA256(key, challenge); the key never crosses the network.
"Forget phones" makes a new key.

## Build and test

```
bash scripts/build-desktop.sh              # build/windows/LOOP.exe
cd desktop && cargo test                   # unit tests
LOOP_BEX=D:/Projects/MUSIC/tools/cache/bex13 cargo test live -- --nocapture
```

The phone and the real PC program together (`--headless` runs the PC
program without window or tray, driven through stdin):

```
LOOP_DESKTOP=desktop/target/x86_64-pc-windows-msvc/debug/loop-desktop.exe \
LOOP_BEX=D:/Projects/MUSIC/tools/cache/bex13 flutter test test/pc_link_test.dart
```

To test beside a running copy, set `LOOP_PORT`, `LOOP_FIND_PORT` (other
ports) and `LOOP_HOME` (another data folder). `LOOP_OPEN=settings:3` (or
`home`, `library`, `search`, `pair`) opens a page at start,
`LOOP_SIZE=1366x768` sets the window size, and `LOOP_TRACE=1` prints
timings (song fetched, prepared, media buttons) to stderr. Headless
`play_search <words>` plays search results here, for timing Next.
