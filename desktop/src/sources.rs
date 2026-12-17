//! Music sources (`.bex` plugins) on this PC, run by LOOP's own plugin host.
//!
//! Nothing is loaded until a song plays here, so showing and controlling the
//! phone costs no plugin memory at all.
use crate::model::{home, Track};
use loop_native::host::call;
use serde_json::{json, Value};
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::{Duration, Instant};

const CATALOGUE: &str =
    "https://github.com/kojima-ui/bloom-factory/releases/latest/download/bex-factory.json";

/// Plugins that are loaded now: (id, type).
static LOADED: Mutex<Vec<(String, String)>> = Mutex::new(Vec::new());

/// When a plugin was last used; idle ones are unloaded to save memory.
static USED: Mutex<Option<Instant>> = Mutex::new(None);

/// Music sources switched off in Settings; never loaded or asked.
static OFF: Mutex<Vec<String>> = Mutex::new(Vec::new());
/// Whether the lowest stream quality is preferred (Settings, Data saver).
static SAVER: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// Applies the music-source settings. Remembered links are forgotten, as
/// they were picked with the old settings.
pub fn configure(p: &crate::model::Prefs) {
    let off_changed = *OFF.lock().unwrap() != p.disabled;
    *OFF.lock().unwrap() = p.disabled.clone();
    SAVER.store(p.quality == "saver", std::sync::atomic::Ordering::Relaxed);
    LINKS.lock().unwrap().clear();
    if off_changed {
        // Turned-off sources leave memory now.
        let off = p.disabled.clone();
        let gone: Vec<String> = LOADED.lock().unwrap().iter().filter(|l| off.contains(&l.0)).map(|l| l.0.clone()).collect();
        LOADED.lock().unwrap().retain(|l| !off.contains(&l.0));
        for id in gone {
            let _ = op(json!({"op": "unload", "id": id}));
        }
    }
}

/// Whether a music source is switched off in Settings.
pub fn is_off(id: &str) -> bool {
    OFF.lock().unwrap().iter().any(|o| o == id)
}

/// A key for the same song from any source: title and first artist.
pub fn norm_key(t: &Track) -> String {
    format!("{}|{}", norm(&t.title), norm(t.artist.split(',').next().unwrap_or("")))
}

/// Ids of the plugins loaded now.
pub fn loaded_ids() -> Vec<String> {
    LOADED.try_lock().map(|l| l.iter().map(|p| p.0.clone()).collect()).unwrap_or_default()
}

/// Size of the installed plugins on disk, in bytes.
pub fn disk_size() -> u64 {
    fn walk(p: &std::path::Path) -> u64 {
        std::fs::read_dir(p)
            .map(|d| {
                d.flatten()
                    .map(|e| match e.metadata() {
                        Ok(m) if m.is_dir() => walk(&e.path()),
                        Ok(m) => m.len(),
                        Err(_) => 0,
                    })
                    .sum()
            })
            .unwrap_or(0)
    }
    walk(&dir())
}

/// The plugin types this PC uses.
const TYPES: [&str; 3] = ["content-resolver", "lyrics-provider", "chart-provider"];

pub fn dir() -> PathBuf {
    let d = home().join("plugins");
    let _ = std::fs::create_dir_all(&d);
    d
}

pub(crate) fn op(v: Value) -> Result<Value, String> {
    if v["op"] == "call" {
        *USED.lock().unwrap() = Some(Instant::now());
    }
    let out: Value = serde_json::from_str(&call(&v.to_string())).map_err(|e| e.to_string())?;
    match out.get("error") {
        Some(e) => Err(e.as_str().unwrap_or("Plugin error").to_string()),
        None => Ok(out.get("ok").cloned().unwrap_or(Value::Null)),
    }
}

pub(crate) fn resolver(id: &str, command: Value) -> Result<Value, String> {
    let r = op(json!({"op": "call", "id": id, "request": {"ContentResolver": command}}))?;
    Ok(r.get("data").cloned().unwrap_or(Value::Null))
}

/// Names of installed music sources, without loading them.
pub fn installed() -> Vec<String> {
    all_sources().into_iter().map(|s| s.1).collect()
}

/// Music sources switched on, as (id, name), without loading them.
pub fn catalogue() -> Vec<(String, String)> {
    all_sources().into_iter().filter(|s| !is_off(&s.0)).collect()
}

/// Every installed music source as (id, name), switched off or not.
pub fn all_sources() -> Vec<(String, String)> {
    let d = dir().to_string_lossy().into_owned();
    op(json!({"op": "list", "dir": d}))
        .ok()
        .and_then(|v| v.as_array().cloned())
        .unwrap_or_default()
        .iter()
        .filter(|m| m["type"] == "content-resolver")
        .filter_map(|m| Some((m["id"].as_str()?.to_string(), m["name"].as_str()?.to_string())))
        .collect()
}

/// Ids of the plugins of one type, loading them when they are not loaded.
pub(crate) fn of_type(kind: &str) -> Vec<String> {
    let mut loaded = LOADED.lock().unwrap();
    let have: Vec<String> = loaded
        .iter()
        .filter(|p| p.1 == kind && !is_off(&p.0))
        .map(|p| p.0.clone())
        .collect();
    if !have.is_empty() {
        return have;
    }
    let d = dir().to_string_lossy().into_owned();
    let list = op(json!({"op": "list", "dir": d})).unwrap_or(Value::Null);
    let mut ids = vec![];
    for m in list.as_array().into_iter().flatten() {
        let (Some(id), Some(k)) = (m["id"].as_str(), m["type"].as_str()) else {
            continue;
        };
        if k != kind || !TYPES.contains(&k) || is_off(id) {
            continue;
        }
        if op(json!({"op": "load", "id": id, "dir": d})).is_ok() {
            loaded.push((id.to_string(), k.to_string()));
            ids.push(id.to_string());
        }
    }
    *USED.lock().unwrap() = Some(Instant::now());
    ids
}

/// Unloads plugins; with `keep`, those of that type stay. They load again
/// when next needed.
pub fn unload(keep: Option<&str>) {
    let gone: Vec<(String, String)> = {
        let mut loaded = LOADED.lock().unwrap();
        let (stay, gone) = loaded.drain(..).partition(|p| Some(p.1.as_str()) == keep);
        *loaded = stay;
        gone
    };
    for (id, _) in gone {
        let _ = op(json!({"op": "unload", "id": id}));
    }
}

pub fn unload_all() {
    unload(None);
}

/// How long no plugin has been used; None when none is loaded.
pub fn idle() -> Option<Duration> {
    // Never wait here: plugins may be loading right now.
    if LOADED.try_lock().map_or(true, |l| l.is_empty()) {
        return None;
    }
    USED.lock().unwrap().map(|t| t.elapsed())
}

/// Ids of the music sources, loading them the first time.
pub fn ensure_loaded() -> Vec<String> {
    of_type("content-resolver")
}

fn http() -> reqwest::blocking::Client {
    reqwest::blocking::Client::builder()
        .timeout(Duration::from_secs(60))
        .build()
        .expect("http client")
}

/// Downloads and installs the music sources from LOOP's default repository.
/// Returns how many were installed.
pub fn install_defaults(progress: &dyn Fn(String)) -> Result<usize, String> {
    // Plugins are replaced on disk; none may be running meanwhile.
    unload_all();
    progress("Reading the plugin list…".into());
    let c = http();
    let cat: Value = c
        .get(CATALOGUE)
        .send()
        .and_then(|r| r.error_for_status())
        .and_then(|r| r.bytes())
        .map_err(|e| e.to_string())
        .and_then(|b| serde_json::from_slice::<Value>(&b).map_err(|e| e.to_string()))
        .map_err(|e| format!("Could not read the plugin list: {e}"))?;
    let d = dir();
    let mut done = 0;
    for p in cat["plugins"].as_array().into_iter().flatten() {
        if !p["type"].as_str().is_some_and(|t| TYPES.contains(&t)) {
            continue;
        }
        let (Some(url), Some(name)) = (p["download_url"].as_str(), p["name"].as_str()) else {
            continue;
        };
        if !url.starts_with("https://") {
            continue;
        }
        progress(format!("Downloading {name}…"));
        let bytes = c
            .get(url)
            .send()
            .and_then(|r| r.error_for_status())
            .and_then(|r| r.bytes())
            .map_err(|e| format!("Could not download {name}: {e}"))?;
        let file = d.join(format!(".download-{done}.bex"));
        std::fs::write(&file, &bytes).map_err(|e| e.to_string())?;
        let r = op(
            json!({"op": "install", "file": file.to_string_lossy(), "dir": d.to_string_lossy()}),
        );
        let _ = std::fs::remove_file(&file);
        r?;
        done += 1;
    }
    // New versions load the next time they are needed.
    unload_all();
    if done == 0 {
        return Err("The plugin list has no music sources".into());
    }
    Ok(done)
}

/// What the player needs to fetch a song.
#[derive(Clone, Debug)]
pub struct Link {
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub format: String,
}

/// Picks the best stream this PC can decode (AAC/MP4, MP3, FLAC, Vorbis).
pub fn pick(streams: &Value) -> Option<Link> {
    let rank = |q: &str| match q {
        "High" | "Lossless" => 0,
        "Medium" => 1,
        "Low" => 2,
        _ => 3,
    };
    let mut ok: Vec<&Value> = streams
        .as_array()?
        .iter()
        .filter(|s| {
            let u = s["url"].as_str().unwrap_or("");
            let f = s["format"].as_str().unwrap_or("").to_lowercase();
            (u.starts_with("https://") || u.starts_with("http://"))
                && !matches!(f.as_str(), "opus" | "webm" | "hls" | "dash" | "m3u8")
        })
        .collect();
    ok.sort_by_key(|s| rank(s["quality"].as_str().unwrap_or("")));
    // Data saver: the lowest quality offered first.
    if SAVER.load(std::sync::atomic::Ordering::Relaxed) {
        ok.reverse();
    }
    let s = ok.first()?;
    Some(Link {
        url: s["url"].as_str()?.to_string(),
        headers: s["headers"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|h| Some((h[0].as_str()?.to_string(), h[1].as_str()?.to_string())))
            .collect(),
        format: s["format"].as_str().unwrap_or("").to_lowercase(),
    })
}

fn norm(s: &str) -> String {
    let s = s.to_lowercase();
    // "Song (Official Video)" and "Song - From Film" match "Song".
    let cut = s.find(['(', '[', '|']).unwrap_or(s.len());
    s[..cut].chars().filter(|c| c.is_alphanumeric()).collect()
}

/// How sure we are that `found` is the same song as `want`.
pub fn score(want: &Track, found: &Track) -> i32 {
    let (a, b) = (norm(&want.title), norm(&found.title));
    let mut s = 0;
    if !a.is_empty() && a == b {
        s += 3;
    } else if !a.is_empty() && !b.is_empty() && (a.contains(&b) || b.contains(&a)) {
        s += 2;
    }
    let artist = norm(want.artist.split([',', '&']).next().unwrap_or(""));
    if !artist.is_empty() && norm(&found.artist).contains(&artist) {
        s += 1;
    }
    if let (Some(x), Some(y)) = (want.duration_ms, found.duration_ms) {
        if x.abs_diff(y) <= 4000 {
            s += 1;
        } else if x.abs_diff(y) > 30_000 {
            s -= 2;
        }
    }
    s
}

pub(crate) fn track_of(item: &Value) -> Option<Track> {
    let d = item.get("data").unwrap_or(item);
    let artists = d["artists"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|a| a["name"].as_str())
        .collect::<Vec<_>>()
        .join(", ");
    Some(Track {
        id: d["id"].as_str()?.to_string(),
        title: d["title"].as_str()?.to_string(),
        artist: artists,
        album: d["album"]["title"].as_str().map(String::from),
        art: d["thumbnail"]["url_high"]
            .as_str()
            .or(d["thumbnail"]["url"].as_str())
            .filter(|u| u.starts_with("https://") || u.starts_with("http://"))
            .map(String::from),
        duration_ms: d["duration_ms"].as_u64(),
    })
}

fn search(id: &str, query: &str) -> Vec<Track> {
    resolver(
        id,
        json!({"Search": {"query": query, "filter": "Track", "page_token": null}}),
    )
    .ok()
    .and_then(|d| d["items"].as_array().cloned())
    .unwrap_or_default()
    .iter()
    .filter_map(track_of)
    .collect()
}

/// Whether `found` is the same recording as `want`: the title matches, an
/// artist is shared (when the song names one) and the lengths agree (when
/// both are known). Checked before a song or a cover from another source
/// is used, so a different song (or its cover) never stands in.
pub fn same_song(want: &Track, found: &Track) -> bool {
    let (a, b) = (norm(&want.title), norm(&found.title));
    let short = a.chars().count().min(b.chars().count());
    let title = !a.is_empty() && (a == b || (short >= 4 && (a.contains(&b) || b.contains(&a))));
    if !title {
        return false;
    }
    let names = |s: &str| -> Vec<String> {
        s.split([',', '&'])
            .map(norm)
            .filter(|n| !n.is_empty() && n != "unknown" && n != "unknownartist")
            .collect()
    };
    let (wa, fa) = (names(&want.artist), names(&found.artist));
    // Video titles often carry the artist ("Artist - Song").
    let found_all = format!("{}{}", norm(&found.artist), norm(found.title.split(['(', '[']).next().unwrap_or("")));
    let artist = wa.is_empty() || wa.iter().any(|w| fa.iter().any(|f| f.contains(w.as_str()) || w.contains(f.as_str())) || found_all.contains(w.as_str()));
    if !artist {
        return false;
    }
    match (want.duration_ms, found.duration_ms) {
        (Some(x), Some(y)) if x > 0 && y > 0 => x.abs_diff(y) <= 15_000,
        _ => true,
    }
}

/// The same song from another source, when its own cannot play here.
fn find_elsewhere(t: &Track, skip: &str) -> Option<Track> {
    let query = format!("{} {}", t.title, t.artist.split(',').next().unwrap_or(""));
    for id in ensure_loaded() {
        if id == skip {
            continue;
        }
        let mut found: Vec<Track> = search(&id, query.trim()).into_iter().filter(|c| same_song(t, c)).collect();
        found.sort_by_key(|c| -score(t, c));
        if let Some(best) = found.into_iter().next() {
            return Some(best);
        }
    }
    None
}

/// A cover for a song that came without one: the same song's cover from
/// another installed source, checked with [`same_song`]. None rather than
/// a guess.
pub fn art_elsewhere(t: &Track) -> Option<String> {
    let query = format!("{} {}", t.title, t.artist.split(',').next().unwrap_or(""));
    for id in ensure_loaded() {
        if id == t.source() {
            continue;
        }
        let mut found: Vec<Track> = search(&id, query.trim())
            .into_iter()
            .filter(|c| c.art.is_some() && same_song(t, c))
            .collect();
        found.sort_by_key(|c| -score(t, c));
        if let Some(art) = found.into_iter().next().and_then(|c| c.art) {
            return Some(art);
        }
    }
    None
}

fn streams(t: &Track) -> Result<Link, String> {
    let d = resolver(t.source(), json!({"GetStreams": {"id": t.id}}))?;
    pick(&d).ok_or_else(|| "No audio this PC can play".to_string())
}

/// Links found lately, by song id, so a song played again (Previous) or
/// prepared ahead does not ask its source again. Links expire at the
/// source, so they are kept for a short while only.
static LINKS: Mutex<Vec<(String, Link, Instant)>> = Mutex::new(Vec::new());
const LINK_LIFE: Duration = Duration::from_secs(15 * 60);

/// A playable link for `t`, and whether it was remembered.
pub fn link_cached(t: &Track) -> Result<(Link, bool), String> {
    {
        let mut links = LINKS.lock().unwrap();
        links.retain(|l| l.2.elapsed() < LINK_LIFE);
        if let Some(l) = links.iter().find(|l| l.0 == t.id) {
            return Ok((l.1.clone(), true));
        }
    }
    let l = link_for(t)?;
    let mut links = LINKS.lock().unwrap();
    links.retain(|x| x.0 != t.id);
    links.push((t.id.clone(), l.clone(), Instant::now()));
    if links.len() > 64 {
        links.remove(0);
    }
    Ok((l, false))
}

/// Forgets a remembered link that stopped working.
pub fn forget_link(id: &str) {
    LINKS.lock().unwrap().retain(|l| l.0 != id);
}

/// A playable link for `t`. Songs saved on the phone, from imported lists or
/// from a source not installed here are found in another source.
pub fn link_for(t: &Track) -> Result<Link, String> {
    let loaded = ensure_loaded();
    if loaded.is_empty() {
        if !OFF.lock().unwrap().is_empty() && !all_sources().is_empty() {
            return Err("Every music source is switched off in Settings".into());
        }
        return Err("No music sources on this PC yet".into());
    }
    if loaded.iter().any(|id| id == t.source()) {
        match streams(t) {
            Ok(l) => return Ok(l),
            Err(e) => {
                if let Some(other) = find_elsewhere(t, t.source()) {
                    return streams(&other);
                }
                return Err(e);
            }
        }
    }
    let other = find_elsewhere(t, "").ok_or_else(|| format!("Could not find \"{}\"", t.title))?;
    streams(&other)
}

/// Whether a kind of plugin this PC uses (music, lyrics, charts) is not
/// installed; older versions of LOOP fetched only the music sources.
pub fn missing_kind() -> bool {
    let d = dir().to_string_lossy().into_owned();
    let list = op(json!({"op": "list", "dir": d})).unwrap_or(Value::Null);
    let have: Vec<&str> = list
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|m| m["type"].as_str())
        .collect();
    TYPES.iter().any(|t| !have.contains(t))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn picks_a_format_this_pc_decodes() {
        let s = json!([
            {"url": "https://a/opus", "format": "opus", "quality": "High", "headers": null},
            {"url": "https://a/low", "format": "aac", "quality": "Low", "headers": null},
            {"url": "https://a/med", "format": "aac", "quality": "Medium",
             "headers": [["User-Agent", "x"]]},
        ]);
        let l = pick(&s).unwrap();
        assert_eq!(l.url, "https://a/med");
        assert_eq!(l.headers, vec![("User-Agent".into(), "x".into())]);
        assert!(pick(&json!([{"url": "https://a", "format": "opus"}])).is_none());
        assert!(pick(&json!([{"url": "file:///x", "format": "mp4"}])).is_none());
    }

    #[test]
    fn a_cover_or_song_from_another_source_must_be_the_same_song() {
        let t = |title: &str, artist: &str, ms: Option<u64>| Track {
            title: title.into(),
            artist: artist.into(),
            duration_ms: ms,
            ..Default::default()
        };
        let want = t("Tum Hi Ho", "Arijit Singh, Mithoon", Some(262_000));
        // The same recording, as other sources name it.
        assert!(same_song(&want, &t("Tum Hi Ho (From \"Aashiqui 2\")", "Arijit Singh", Some(261_000))));
        assert!(same_song(&want, &t("Arijit Singh - Tum Hi Ho (Official Video)", "T-Series", Some(270_000))));
        // Same artist, another song: never (this used to pass for covers on the phone).
        assert!(!same_song(&want, &t("Channa Mereya", "Arijit Singh", Some(289_000))));
        // Same title, another artist.
        assert!(!same_song(&want, &t("Tum Hi Ho", "Some Cover Band", Some(262_000))));
        // Same title and artist, but a different length (a remix or live take).
        assert!(!same_song(&want, &t("Tum Hi Ho", "Arijit Singh", Some(330_000))));
        // A short title does not match inside a longer one.
        assert!(!same_song(&t("Ho", "X", None), &t("Tum Hi Ho", "X", None)));
    }

    #[test]
    fn matches_the_same_song_only() {
        let want = Track {
            title: "Tum Hi Ho".into(),
            artist: "Arijit Singh, Mithoon".into(),
            duration_ms: Some(262_000),
            ..Default::default()
        };
        let same = Track {
            title: "Tum Hi Ho (From \"Aashiqui 2\")".into(),
            artist: "Arijit Singh".into(),
            duration_ms: Some(261_000),
            ..Default::default()
        };
        let other = Track {
            title: "Chahun Main Ya Naa".into(),
            artist: "Arijit Singh".into(),
            duration_ms: Some(304_000),
            ..Default::default()
        };
        assert!(score(&want, &same) >= 3);
        assert!(score(&want, &other) < 3);
    }
}
