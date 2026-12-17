//! Songs and the saved settings of this PC.
use rand::RngCore;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

/// A song, in the same JSON shape the phone uses (`Track.toJson`).
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Track {
    pub id: String,
    pub title: String,
    #[serde(default)]
    pub artist: String,
    #[serde(default)]
    pub album: Option<String>,
    #[serde(default)]
    pub art: Option<String>,
    #[serde(default)]
    pub duration_ms: Option<u64>,
}

impl Track {
    /// The plugin a song comes from: "pluginId", "local" or "match".
    pub fn source(&self) -> &str {
        self.id.split("::").next().unwrap_or("")
    }

    /// Reads a song from the phone, keeping only what is safe to show.
    pub fn from_phone(v: &serde_json::Value) -> Option<Track> {
        let text = |k: &str, max: usize| {
            v.get(k)
                .and_then(|s| s.as_str())
                .filter(|s| s.len() <= max)
                .map(|s| s.chars().filter(|c| !c.is_control()).collect::<String>())
        };
        let id = text("id", 1000)?;
        let title = text("title", 400)?;
        if !id.contains("::") {
            return None;
        }
        Some(Track {
            id,
            title,
            artist: text("artist", 400).unwrap_or_default(),
            album: text("album", 400),
            art: text("art", 1500)
                .filter(|a| a.starts_with("https://") || a.starts_with("http://")),
            duration_ms: v
                .get("durationMs")
                .and_then(|d| d.as_u64())
                .filter(|d| *d < 86_400_000),
        })
    }

    pub fn list_from_phone(v: Option<&serde_json::Value>) -> Option<Vec<Track>> {
        let items = v?.as_array()?;
        Some(
            items
                .iter()
                .take(500)
                .filter_map(Track::from_phone)
                .collect(),
        )
    }
}

/// A phone that has scanned this PC's QR code.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Phone {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub last_seen: u64,
}

/// The last queue seen from the phone, kept so it shows after a restart.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Last {
    pub phone: String,
    pub tracks: Vec<Track>,
    pub index: usize,
    pub pos_ms: u64,
    /// Unix milliseconds when the phone last told us.
    pub at: u64,
    /// True when the last song was played on this PC.
    #[serde(default)]
    pub here: bool,
}

/// A playlist made on the phone.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Playlist {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub art: Option<String>,
    pub tracks: Vec<Track>,
}

/// The phone's library: what the home and library pages show.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Library {
    pub liked: Vec<Track>,
    pub recent: Vec<Track>,
    pub most: Vec<Track>,
    pub playlists: Vec<Playlist>,
    /// LOOP Wrapped: listening counted on the phone. Older phones send none.
    #[serde(default)]
    pub stats: Option<Stats>,
}

/// The phone's listening summary, the same numbers as its Wrapped page.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Stats {
    pub total_ms: u64,
    pub plays: u64,
    pub songs: u64,
    pub artists: u64,
    /// Time listened per month, oldest first: ("2026-12", ms).
    pub months: Vec<(String, u64)>,
    /// Top songs with their plays.
    pub top_songs: Vec<(Track, u64)>,
    /// Top artists and albums: name, plays, a cover.
    pub top_artists: Vec<Ranked>,
    pub top_albums: Vec<Ranked>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Ranked {
    pub name: String,
    pub plays: u64,
    pub art: Option<String>,
}

impl Stats {
    fn from_phone(v: &serde_json::Value) -> Option<Stats> {
        let text = |x: &serde_json::Value| -> Option<String> {
            Some(x.as_str()?.chars().filter(|c| !c.is_control()).take(200).collect())
        };
        let art = |x: &serde_json::Value| {
            x.as_str()
                .filter(|a| a.len() < 1500 && (a.starts_with("https://") || a.starts_with("http://")))
                .map(String::from)
        };
        let ranked = |k: &str| -> Vec<Ranked> {
            v[k].as_array()
                .into_iter()
                .flatten()
                .take(10)
                .filter_map(|r| Some(Ranked { name: text(&r["name"])?, plays: r["plays"].as_u64()?, art: art(&r["art"]) }))
                .collect()
        };
        Some(Stats {
            total_ms: v["totalMs"].as_u64()?,
            plays: v["plays"].as_u64().unwrap_or(0),
            songs: v["songs"].as_u64().unwrap_or(0),
            artists: v["artists"].as_u64().unwrap_or(0),
            months: v["months"]
                .as_array()
                .into_iter()
                .flatten()
                .take(24)
                .filter_map(|m| Some((text(&m[0])?.chars().take(7).collect(), m[1].as_u64()?)))
                .collect(),
            top_songs: v["topSongs"]
                .as_array()
                .into_iter()
                .flatten()
                .take(10)
                .filter_map(|s| Some((Track::from_phone(&s["track"])?, s["plays"].as_u64()?)))
                .collect(),
            top_artists: ranked("topArtists"),
            top_albums: ranked("topAlbums"),
        })
    }
}

impl Library {
    /// Reads the `library` message, with the same checks as songs.
    pub fn from_phone(v: &serde_json::Value) -> Option<Library> {
        let list = |k: &str, max: usize| -> Vec<Track> {
            v.get(k)
                .and_then(|l| l.as_array())
                .into_iter()
                .flatten()
                .take(max)
                .filter_map(Track::from_phone)
                .collect()
        };
        let playlists = v
            .get("playlists")?
            .as_array()?
            .iter()
            .take(200)
            .filter_map(|p| {
                let name: String = p["name"].as_str()?.chars().filter(|c| !c.is_control()).take(200).collect();
                Some(Playlist {
                    id: p["id"].as_str()?.chars().take(100).collect(),
                    name,
                    art: p["art"]
                        .as_str()
                        .filter(|a| a.len() < 1500 && (a.starts_with("https://") || a.starts_with("http://")))
                        .map(String::from),
                    tracks: p["tracks"]
                        .as_array()
                        .into_iter()
                        .flatten()
                        .take(1000)
                        .filter_map(Track::from_phone)
                        .collect(),
                })
            })
            .collect();
        Some(Library {
            liked: list("liked", 2000),
            recent: list("recent", 200),
            most: list("most", 100),
            playlists,
            stats: v.get("stats").and_then(Stats::from_phone),
        })
    }

    pub fn is_liked(&self, id: &str) -> bool {
        self.liked.iter().any(|t| t.id == id)
    }
}

impl Last {
    pub fn current(&self) -> Option<&Track> {
        self.tracks.get(self.index)
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Store {
    pub pc_id: String,
    /// Shared with phones through the QR code; proves a phone was paired.
    pub key: String,
    #[serde(default)]
    pub phones: Vec<Phone>,
    #[serde(default)]
    pub last: Option<Last>,
    #[serde(default = "full_volume")]
    pub volume: f32,
    /// The phone's liked songs, playlists and history, as it last sent them.
    /// Kept in its own file, written only when it changes.
    #[serde(skip)]
    pub library: std::sync::Arc<Library>,
    /// Likes changed here while the phone was away: (song, liked).
    #[serde(default)]
    pub pending_likes: Vec<(Track, bool)>,
    /// How the window looks.
    #[serde(default)]
    pub look: Look,
    /// Searches typed on this PC, newest first.
    #[serde(default)]
    pub searches: Vec<String>,
    /// Playback and music-source settings.
    #[serde(default)]
    pub prefs: Prefs,
}

/// Playback and music-source settings, chosen in Settings and saved at once.
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct Prefs {
    /// "best" or "saver" (the lowest quality a source offers).
    pub quality: String,
    /// Opens the next song ahead, so Next and the end of a song start at once.
    pub preload: bool,
    /// When the queue ends here, similar songs keep playing.
    pub autoplay: bool,
    /// Music sources switched off on this PC (by id).
    pub disabled: Vec<String>,
}

impl Default for Prefs {
    fn default() -> Self {
        Prefs {
            quality: "best".into(),
            preload: true,
            autoplay: false,
            disabled: vec![],
        }
    }
}

/// The appearance settings, chosen in Settings and saved at once.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Look {
    /// "auto" (follows Windows), "dark" or "light".
    pub mode: String,
    /// "frosted", "liquid" or "clear".
    pub glass: String,
    /// "fluid" (the cover, flowing) or "blur" (the cover, still).
    pub background: String,
    /// "full", "reduced" or "auto" (follows Windows' animation setting).
    pub motion: String,
    /// "pill" or "wide".
    pub player: String,
    /// Lyrics: "left" or "center".
    pub lyrics_align: String,
    /// Lyrics: "words" (word by word when timed so), "lines" or "calm".
    pub lyrics_style: String,
    /// Romanized lyrics shown under lines in other scripts.
    pub romanize: bool,
}

impl Default for Look {
    fn default() -> Self {
        Look {
            mode: "dark".into(),
            glass: "liquid".into(),
            background: "fluid".into(),
            motion: "auto".into(),
            player: "pill".into(),
            lyrics_align: "left".into(),
            lyrics_style: "words".into(),
            romanize: false,
        }
    }
}

fn full_volume() -> f32 {
    1.0
}

pub fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

pub fn random_hex(bytes: usize) -> String {
    let mut b = vec![0u8; bytes];
    rand::thread_rng().fill_bytes(&mut b);
    b.iter().map(|x| format!("{x:02x}")).collect()
}

/// `%APPDATA%\LOOP`, where settings and plugins live.
pub fn home() -> PathBuf {
    // Tests keep their files apart.
    if let Some(dir) = std::env::var_os("LOOP_HOME") {
        let dir = PathBuf::from(dir);
        let _ = std::fs::create_dir_all(&dir);
        return dir;
    }
    let base = std::env::var_os("APPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."));
    let dir = base.join("LOOP");
    let _ = std::fs::create_dir_all(&dir);
    dir
}

pub fn pc_name() -> String {
    std::env::var("COMPUTERNAME")
        .ok()
        .filter(|n| !n.is_empty())
        .map(|n| {
            let mut c = n.to_lowercase().chars().collect::<Vec<_>>();
            if let Some(f) = c.first_mut() {
                *f = f.to_ascii_uppercase();
            }
            c.into_iter().collect()
        })
        .unwrap_or_else(|| "This PC".into())
}

impl Store {
    fn path() -> PathBuf {
        home().join("desktop.json")
    }

    pub fn load() -> Store {
        let raw = std::fs::read(Self::path()).ok();
        let saved = raw
            .as_deref()
            // Notepad and PowerShell may add a byte-order mark.
            .map(|b| b.strip_prefix(b"\xEF\xBB\xBF").unwrap_or(b))
            .and_then(|b| serde_json::from_slice::<Store>(b).ok())
            .filter(|s| s.key.len() == 64 && !s.pc_id.is_empty());
        if saved.is_none() && raw.is_some() {
            // Never lose the pairing silently: keep the unreadable file.
            let _ = std::fs::rename(Self::path(), Self::path().with_extension("json.bad"));
        }
        let mut store = saved.unwrap_or_else(|| {
            let s = Store {
                pc_id: random_hex(8),
                key: random_hex(32),
                phones: vec![],
                last: None,
                volume: 1.0,
                library: Default::default(),
                pending_likes: vec![],
                look: Look::default(),
                searches: vec![],
                prefs: Prefs::default(),
            };
            s.save();
            s
        });
        store.library = std::sync::Arc::new(
            std::fs::read(Self::library_path())
                .ok()
                .and_then(|b| serde_json::from_slice(&b).ok())
                .unwrap_or_default(),
        );
        store
    }

    fn library_path() -> PathBuf {
        home().join("library.json")
    }

    /// Saves the phone's library; it changes far less often than the rest.
    pub fn save_library(&self) {
        if let Ok(b) = serde_json::to_vec(&*self.library) {
            write_safely(&Self::library_path(), &b);
        }
    }

    /// Writes through a temporary file so a crash never leaves half a file.
    pub fn save(&self) {
        if let Ok(b) = serde_json::to_vec_pretty(self) {
            write_safely(&Self::path(), &b);
        }
    }

    /// A new key: every phone has to scan the QR code again.
    pub fn forget_phones(&mut self) {
        self.key = random_hex(32);
        self.phones.clear();
        self.save();
    }
}

fn write_safely(path: &std::path::Path, bytes: &[u8]) {
    let tmp = path.with_extension("tmp");
    if std::fs::write(&tmp, bytes).is_ok() {
        let _ = std::fs::rename(&tmp, path);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn reads_phone_tracks_safely() {
        let t = Track::from_phone(&json!({
            "id": "a.b::1", "title": "Song\u{0007}", "artist": "X",
            "art": "file:///data/x.jpg", "durationMs": 1000
        }))
        .unwrap();
        assert_eq!(t.title, "Song");
        assert_eq!(t.art, None);
        assert_eq!(t.duration_ms, Some(1000));
        assert!(Track::from_phone(&json!({"id": "nocolon", "title": "x"})).is_none());
        assert!(Track::from_phone(&json!({"id": "a::b"})).is_none());
    }

    #[test]
    fn settings_survive_a_restart() {
        // An older settings file, without the new playback settings.
        let old: Store = serde_json::from_value(json!({
            "pc_id": "0123456789abcdef", "key": "k", "volume": 0.5
        }))
        .unwrap();
        assert_eq!(old.prefs, Prefs::default());
        assert!(old.prefs.preload);
        // Changed settings come back as they were saved.
        let mut s = old.clone();
        s.prefs = Prefs { quality: "saver".into(), preload: false, autoplay: true, disabled: vec!["a.b".into()] };
        s.look.mode = "light".into();
        s.look.romanize = true;
        let back: Store = serde_json::from_slice(&serde_json::to_vec_pretty(&s).unwrap()).unwrap();
        assert_eq!(back.prefs, s.prefs);
        assert_eq!(back.look, s.look);
        assert_eq!(back.volume, 0.5);
    }

    #[test]
    fn round_trips_phone_json() {
        let t = Track {
            id: "local::/x.mp3".into(),
            title: "T".into(),
            duration_ms: Some(5),
            ..Default::default()
        };
        let v = serde_json::to_value(&t).unwrap();
        assert_eq!(v["durationMs"], 5);
        assert_eq!(Track::from_phone(&v).unwrap(), t);
    }
}
