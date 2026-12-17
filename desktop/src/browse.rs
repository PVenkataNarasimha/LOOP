//! Home shelves, search, albums, artists, playlists, charts and lyrics from
//! the plugins on this PC. Every call blocks, so the window runs them on
//! worker threads (see `ui::Jobs`).
use crate::model::Track;
use crate::sources::{self, of_type, op, resolver, track_of};
use serde_json::{json, Value};

#[derive(Clone, Debug, PartialEq)]
pub enum Kind {
    Track,
    Album,
    Artist,
    Playlist,
    /// A chart: `id` is "provider|chart id".
    Chart,
}

/// Something on a shelf.
#[derive(Clone, Debug)]
pub struct Item {
    pub kind: Kind,
    pub id: String,
    pub title: String,
    pub subtitle: String,
    pub art: Option<String>,
    pub track: Option<Track>,
}

#[derive(Clone, Debug)]
pub struct Shelf {
    pub title: String,
    pub items: Vec<Item>,
}

/// An album, playlist or chart opened as a page; an artist has `more`.
#[derive(Clone, Debug, Default)]
pub struct Collection {
    pub title: String,
    pub subtitle: String,
    pub art: Option<String>,
    pub tracks: Vec<Track>,
    /// Albums of an artist.
    pub more: Vec<Item>,
}

fn art_of(v: &Value) -> Option<String> {
    let t = &v["thumbnail"];
    t["url_high"]
        .as_str()
        .or(t["url"].as_str())
        .filter(|u| u.starts_with("https://") || u.starts_with("http://"))
        .map(String::from)
}

fn names(v: &Value) -> String {
    v.as_array()
        .into_iter()
        .flatten()
        .filter_map(|a| a["name"].as_str())
        .collect::<Vec<_>>()
        .join(", ")
}

/// Reads a `MediaItem` ({"type": "Album", "data": {…}}).
pub fn item_of(v: &Value) -> Option<Item> {
    let d = &v["data"];
    let kind = match v["type"].as_str()? {
        "Track" => {
            let t = track_of(v)?;
            return Some(Item {
                kind: Kind::Track,
                id: t.id.clone(),
                title: t.title.clone(),
                subtitle: t.artist.clone(),
                art: t.art.clone(),
                track: Some(t),
            });
        }
        "Album" => Kind::Album,
        "Artist" => Kind::Artist,
        "Playlist" => Kind::Playlist,
        _ => return None,
    };
    let title = clean(d["title"].as_str().or(d["name"].as_str())?);
    let subtitle = match kind {
        Kind::Album => {
            let by = names(&d["artists"]);
            match d["year"].as_u64() {
                Some(y) if !by.is_empty() => format!("{y} · {by}"),
                _ if !by.is_empty() => by,
                _ => "Album".into(),
            }
        }
        Kind::Artist => d["subtitle"].as_str().unwrap_or("Artist").to_string(),
        _ => d["owner"]
            .as_str()
            .map(|o| format!("Playlist · {o}"))
            .unwrap_or_else(|| "Playlist".into()),
    };
    Some(Item {
        kind,
        id: d["id"].as_str()?.to_string(),
        title,
        subtitle,
        art: art_of(d),
        track: None,
    })
}

/// Titles from sources may carry tabs, new lines or spaces at the ends.
fn clean(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn items(v: &Value) -> Vec<Item> {
    v.as_array()
        .into_iter()
        .flatten()
        .filter_map(item_of)
        .collect()
}

fn source_of(id: &str) -> &str {
    id.split("::").next().unwrap_or("")
}

/// The home shelves of the first music source that has them.
pub fn home() -> Result<Vec<Shelf>, String> {
    let mut last = String::from("No music sources on this PC yet");
    for id in sources::ensure_loaded() {
        match resolver(&id, json!("GetHomeSections")) {
            Ok(d) => {
                let shelves: Vec<Shelf> = d
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(|s| {
                        let title = s["title"].as_str()?.to_string();
                        let lower = title.to_lowercase();
                        // Browse pages (moods, genres) open nothing playable here.
                        if ["brows", "categor", "mood", "genre"]
                            .iter()
                            .any(|w| lower.contains(w))
                        {
                            return None;
                        }
                        let items = items(&s["items"]);
                        (!items.is_empty()).then_some(Shelf { title, items })
                    })
                    .collect();
                if !shelves.is_empty() {
                    return Ok(shelves);
                }
            }
            Err(e) => last = e,
        }
    }
    Err(last)
}

/// Searches every music source and puts the results together by kind.
/// Searches every music source, or only `only` (a source id).
pub fn search(query: &str, only: Option<&str>) -> Result<Vec<Shelf>, String> {
    let mut ids = sources::ensure_loaded();
    if let Some(o) = only {
        ids.retain(|i| i == o);
    }
    if ids.is_empty() {
        return Err("No music sources on this PC yet".into());
    }
    let mut songs = vec![];
    let mut albums = vec![];
    let mut artists = vec![];
    let mut playlists = vec![];
    let mut error = None;
    // Every source is asked at the same time; results keep the sources' order.
    let answers: Vec<Result<Value, String>> = std::thread::scope(|sc| {
        let jobs: Vec<_> = ids
            .iter()
            .map(|id| {
                sc.spawn(move || {
                    resolver(
                        id,
                        json!({"Search": {"query": query, "filter": "All", "page_token": null}}),
                    )
                })
            })
            .collect();
        jobs.into_iter()
            .map(|j| j.join().unwrap_or_else(|_| Err("A source stopped".into())))
            .collect()
    });
    for answer in answers {
        match answer {
            Ok(d) => {
                for it in items(&d["items"]) {
                    match it.kind {
                        Kind::Track => songs.push(it),
                        Kind::Album => albums.push(it),
                        Kind::Artist => artists.push(it),
                        _ => playlists.push(it),
                    }
                }
            }
            Err(e) => error = Some(e),
        }
    }
    let shelves: Vec<Shelf> = [
        ("Songs", songs),
        ("Artists", artists),
        ("Albums", albums),
        ("Playlists", playlists),
    ]
    .into_iter()
    .filter(|(_, v)| !v.is_empty())
    .map(|(t, v)| Shelf {
        title: t.into(),
        items: v,
    })
    .collect();
    if shelves.is_empty() {
        if let Some(e) = error {
            return Err(e);
        }
    }
    Ok(shelves)
}

fn tracks(v: &Value) -> Vec<Track> {
    v.as_array()
        .into_iter()
        .flatten()
        .filter_map(track_of)
        .collect()
}

/// Opens an album, artist, playlist or chart.
pub fn open(kind: &Kind, id: &str) -> Result<Collection, String> {
    if *kind == Kind::Chart {
        let (provider, chart) = id.split_once('|').ok_or("Bad chart")?;
        let r = op(json!({"op": "call", "id": provider,
            "request": {"ChartProvider": {"GetChartDetails": {"id": chart}}}}))?;
        let rows = r["data"].as_array().cloned().unwrap_or_default();
        let tracks: Vec<Track> = rows.iter().filter_map(|c| track_of(&c["item"])).collect();
        return Ok(Collection {
            art: tracks.first().and_then(|t| t.art.clone()),
            tracks,
            ..Default::default()
        });
    }
    let source = source_of(id);
    let (cmd, kind_name) = match kind {
        Kind::Album => ("GetAlbumDetails", "Album"),
        Kind::Artist => ("GetArtistDetails", "Artist"),
        Kind::Playlist => ("GetPlaylistDetails", "Playlist"),
        _ => return Err("Nothing to open".into()),
    };
    // Loading the plugins first: a page opened from a phone song may be the first call.
    sources::ensure_loaded();
    let d = resolver(source, json!({cmd: {"id": id}}))?;
    let s = &d["summary"];
    let mut c = Collection {
        title: s["title"]
            .as_str()
            .or(s["name"].as_str())
            .unwrap_or("")
            .to_string(),
        art: art_of(s),
        ..Default::default()
    };
    match kind {
        Kind::Artist => {
            c.subtitle = "Artist".into();
            c.tracks = tracks(&d["top_tracks"]);
            c.more = d["albums"]["items"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|a| item_of(&json!({"type": "Album", "data": a})))
                .collect();
        }
        _ => {
            let by = names(&s["artists"]);
            c.subtitle = match (by.is_empty(), s["owner"].as_str()) {
                (false, _) => format!("{kind_name} · {by}"),
                (true, Some(o)) => format!("{kind_name} · {o}"),
                _ => kind_name.into(),
            };
            c.tracks = tracks(&d["tracks"]["items"]);
        }
    }
    Ok(c)
}

/// Charts from the chart plugins.
pub fn charts() -> Vec<Item> {
    let mut out = vec![];
    for p in of_type("chart-provider") {
        let Ok(r) = op(json!({"op": "call", "id": p, "request": {"ChartProvider": "GetCharts"}}))
        else {
            continue;
        };
        for c in r["data"].as_array().into_iter().flatten() {
            let (Some(id), Some(title)) = (c["id"].as_str(), c["title"].as_str()) else {
                continue;
            };
            out.push(Item {
                kind: Kind::Chart,
                id: format!("{p}|{id}"),
                title: title.into(),
                subtitle: c["description"].as_str().unwrap_or("Chart").into(),
                art: art_of(c),
                track: None,
            });
        }
    }
    out
}

/// One line of lyrics; `at_ms` is None for lyrics without timing.
#[derive(Clone, Debug, Default)]
pub struct Line {
    pub at_ms: Option<u64>,
    pub text: String,
    /// Word timings when the source has them (word-by-word lyrics). Each
    /// word keeps its own spacing, so joined they give `text` back.
    pub words: Vec<Word>,
}

/// A word (or syllable) of a line and when it starts being sung.
#[derive(Clone, Debug)]
pub struct Word {
    pub at_ms: u64,
    pub text: String,
}

fn stamp(s: &str) -> Option<u64> {
    // mm:ss(.xx)
    let (m, rest) = s.split_once(':')?;
    let (sec, frac) = rest.split_once(['.', ':']).unwrap_or((rest, "0"));
    let frac: String = frac.chars().take(3).collect();
    let frac_ms = format!("{frac:0<3}").parse::<u64>().ok()?;
    Some(m.trim().parse::<u64>().ok()? * 60_000 + sec.parse::<u64>().ok()? * 1000 + frac_ms)
}

/// Reads LRC text: "[01:02.30]words".
pub fn parse_lrc(lrc: &str) -> Vec<Line> {
    let mut out = vec![];
    for raw in lrc.lines() {
        let mut rest = raw.trim();
        let mut times = vec![];
        while let Some(r) = rest.strip_prefix('[') {
            let Some((tag, after)) = r.split_once(']') else { break };
            match stamp(tag) {
                Some(t) => times.push(t),
                None => break,
            }
            rest = after;
        }
        // Word stamps of enhanced LRC: "<mm:ss.xx>word", kept as timings.
        let mut text = String::new();
        let mut words: Vec<Word> = vec![];
        let mut cur: Option<Word> = None;
        let mut s = rest;
        while let Some(ch) = s.chars().next() {
            if ch == '<' {
                if let Some((tag, after)) = s[1..].split_once('>') {
                    if let Some(t) = stamp(tag) {
                        words.extend(cur.take().filter(|w| !w.text.trim().is_empty()));
                        cur = Some(Word { at_ms: t, text: String::new() });
                        s = after;
                        continue;
                    }
                }
            }
            text.push(ch);
            if let Some(w) = cur.as_mut() {
                w.text.push(ch);
            }
            s = &s[ch.len_utf8()..];
        }
        words.extend(cur.take().filter(|w| !w.text.trim().is_empty()));
        let text = text.trim().to_string();
        let first = times.first().copied().unwrap_or(0);
        for t in times {
            // A line repeated at other times takes the same word timing, shifted.
            let words = words
                .iter()
                .map(|w| Word { at_ms: (w.at_ms + t).saturating_sub(first), text: w.text.clone() })
                .collect();
            out.push(Line { at_ms: Some(t), text: text.clone(), words });
        }
    }
    out.sort_by_key(|l| l.at_ms);
    out
}

/// Reads a plugin's lyrics: timed lines, LRC text, or plain text.
fn lines_of(l: &Value) -> Vec<Line> {
    let mut lines: Vec<Line> = l["lines"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|x| {
            let start = x["start_ms"].as_u64()?;
            let tokens: Vec<(u64, String)> = x["tokens"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|t| Some((t["offset_ms"].as_u64()?, t["text"].as_str()?.to_string())))
                .filter(|t| !t.1.is_empty())
                .collect();
            // Offsets may be absolute or relative to the line, as on the phone.
            let relative = tokens.first().is_some_and(|t| t.0 < start);
            let words = tokens
                .into_iter()
                .map(|(o, text)| Word { at_ms: o + if relative { start } else { 0 }, text })
                .collect();
            Some(Line {
                at_ms: Some(start),
                text: x["content"].as_str()?.trim().to_string(),
                words,
            })
        })
        .collect();
    if lines.is_empty() {
        if let Some(lrc) = l["lrc"].as_str() {
            lines = parse_lrc(lrc);
        }
    }
    if lines.is_empty() {
        if let Some(plain) = l["plain"].as_str() {
            lines = plain
                .lines()
                .map(|x| Line {
                    at_ms: None,
                    text: x.trim().to_string(),
                    words: vec![],
                })
                .collect();
        }
    }
    if l["is_instrumental"] == true && lines.is_empty() {
        lines.push(Line {
            at_ms: None,
            text: "Instrumental".into(),
            words: vec![],
        });
    }
    lines
}

fn lyrics_call(p: &str, req: Value) -> Result<Value, String> {
    op(json!({"op": "call", "id": p, "request": {"LyricsProvider": req}})).map(|r| r["data"].clone())
}

/// Lyrics of a song from the lyrics plugins; empty when none has them.
/// Asks by title, artist and length first; without a match, searches.
pub fn lyrics(t: &Track) -> Result<Vec<Line>, String> {
    let providers = of_type("lyrics-provider");
    if providers.is_empty() {
        return Err("No lyrics source on this PC yet".into());
    }
    let mut error = None;
    for p in &providers {
        let req = json!({"GetLyrics": {"metadata": {
            "title": t.title, "artist": t.artist, "album": t.album, "duration_ms": t.duration_ms,
        }}});
        match lyrics_call(p, req) {
            Ok(d) => {
                if let Some(l) = d.get(0).filter(|l| l.is_object()) {
                    let lines = lines_of(l);
                    if !lines.is_empty() {
                        return Ok(lines);
                    }
                }
            }
            Err(e) => error = Some(e),
        }
        // Search, and take the match closest in length.
        let artist = t.artist.split([',', '&']).next().unwrap_or("").trim();
        let query = format!("{} {artist}", t.title);
        let Ok(found) = lyrics_call(p, json!({"Search": {"query": query.trim()}})) else {
            continue;
        };
        let mut matches: Vec<&Value> = found.as_array().into_iter().flatten().collect();
        if let Some(d) = t.duration_ms {
            matches.sort_by_key(|m| m["duration_ms"].as_u64().map_or(u64::MAX, |x| x.abs_diff(d)));
        }
        for m in matches.into_iter().take(2) {
            let Some(id) = m["id"].as_str() else { continue };
            if let Ok(d) = lyrics_call(p, json!({"GetLyricsById": {"id": id}})) {
                if let Some(l) = d.get(0).filter(|l| l.is_object()) {
                    let lines = lines_of(l);
                    if !lines.is_empty() {
                        return Ok(lines);
                    }
                }
            }
        }
    }
    match error {
        Some(e) if !e.contains("400") && !e.contains("404") => Err(e),
        _ => Ok(vec![]),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_lrc() {
        let l = parse_lrc("[ar:x]\n[00:01.50]One\n[00:03.00][00:10.00]Two <00:03.50>words\n");
        let texts: Vec<_> = l.iter().map(|x| (x.at_ms.unwrap(), x.text.as_str())).collect();
        assert_eq!(
            texts,
            vec![(1500, "One"), (3000, "Two words"), (10_000, "Two words")]
        );
        let w: Vec<_> = l[2].words.iter().map(|w| (w.at_ms, w.text.as_str())).collect();
        assert_eq!(w, vec![(10_500, "words")]);
        let e = parse_lrc("[00:01.00]<00:01.00>Hel<00:01.40>lo <00:02.00>you\n");
        let w: Vec<_> = e[0].words.iter().map(|w| (w.at_ms, w.text.as_str())).collect();
        assert_eq!(w, vec![(1000, "Hel"), (1400, "lo "), (2000, "you")]);
        assert_eq!(e[0].text, "Hello you");
    }

    #[test]
    fn reads_word_timing_from_plugins() {
        let p = lines_of(&json!({"lines": [{"start_ms": 5000, "content": "a b",
            "tokens": [{"offset_ms": 0, "text": "a "}, {"offset_ms": 300, "text": "b"}]}]}));
        assert_eq!(p[0].words[1].at_ms, 5300);
        let abs = lines_of(&json!({"lines": [{"start_ms": 5000, "content": "a",
            "tokens": [{"offset_ms": 5100, "text": "a"}]}]}));
        assert_eq!(abs[0].words[0].at_ms, 5100);
    }

    #[test]
    fn reads_media_items() {
        let a = item_of(&json!({"type": "Album", "data": {
            "id": "p::1", "title": "Moon", "artists": [{"id": "a", "name": "Ann"}],
            "thumbnail": {"url": "https://x/a.jpg", "layout": "Square"}, "year": 2020}}))
        .unwrap();
        assert_eq!(a.kind, Kind::Album);
        assert_eq!(a.subtitle, "2020 · Ann");
        assert_eq!(a.art.as_deref(), Some("https://x/a.jpg"));
        let t = item_of(&json!({"type": "Track", "data": {
            "id": "p::2", "title": "Song", "artists": [{"name": "B"}],
            "thumbnail": {"url": "javascript:x"}}}))
        .unwrap();
        assert_eq!(t.kind, Kind::Track);
        assert!(t.art.is_none());
    }
}
