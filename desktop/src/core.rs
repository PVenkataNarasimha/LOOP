//! What is playing, where, and what the buttons do.
//!
//! Music plays either on the phone (this PC shows it and sends button
//! presses) or here (this PC plays it and tells the phone). Moving between
//! the two hands over the queue and the position, like Spotify Connect.
use crate::audio::{self, Audio, Cmd};
use crate::model::{now_ms, Last, Library, Phone, Store, Track};
use crate::sources;
use serde_json::{json, Value};
use std::sync::mpsc::Sender;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Place {
    Phone,
    Here,
}

/// The phone that is connected now.
pub struct Link {
    #[allow(dead_code)]
    pub id: String,
    pub name: String,
    pub tx: Sender<String>,
    pub session: u64,
}

/// What the phone last said it is playing.
#[derive(Clone, Debug)]
pub struct PhoneNow {
    pub tracks: Vec<Track>,
    pub index: usize,
    pub playing: bool,
    pub pos_ms: u64,
    pub at: Instant,
    /// A button pressed here, by number, that the phone has not handled yet.
    /// Until it has (or 3 s pass), older messages do not undo it on screen.
    pub hold: Option<(Instant, Expect, u64)>,
    /// The phone's name for its song list; a message without the list must
    /// carry the same name, or the list here is out of date.
    pub qkey: String,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Expect {
    Playing(bool),
    Pos(u64),
    Track(String),
}

impl PhoneNow {
    pub fn position(&self) -> u64 {
        let late = if self.playing {
            self.at.elapsed().as_millis() as u64
        } else {
            0
        };
        let pos = self.pos_ms + late;
        match self.tracks.get(self.index).and_then(|t| t.duration_ms) {
            Some(d) => pos.min(d),
            None => pos,
        }
    }

    /// Whether a message from the phone was sent after it handled the button
    /// pressed here. `ack` is the number of the last command it handled;
    /// phones that do not send it are judged by what they report.
    fn agrees(&self, m: &PhoneNow, ack: Option<u64>) -> bool {
        match (&self.hold, ack) {
            (None, _) => true,
            (Some((at, ..)), _) if at.elapsed() > Duration::from_secs(3) => true,
            (Some((_, _, seq)), Some(a)) => a >= *seq,
            (Some((_, Expect::Playing(p), _)), None) => m.playing == *p,
            (Some((_, Expect::Pos(ms), _)), None) => m.pos_ms.abs_diff(*ms) < 3000,
            (Some((_, Expect::Track(id), _)), None) => {
                m.tracks.get(m.index).is_some_and(|t| &t.id == id)
            }
        }
    }

    fn expect(&mut self, e: Expect, seq: u64) {
        self.hold = Some((Instant::now(), e, seq));
    }
}

#[derive(Default)]
pub struct Sources {
    pub names: Vec<String>,
    /// The same sources as (id, name), for "Search in".
    pub ids: Vec<(String, String)>,
    pub busy: Option<String>,
    pub error: Option<String>,
}

pub struct State {
    pub store: Store,
    pub link: Option<Link>,
    pub phone: Option<PhoneNow>,
    pub place: Place,
    /// The queue played here.
    pub queue: Vec<Track>,
    pub index: usize,
    /// True while the next song's link is fetched here.
    pub loading: bool,
    pub gen: u64,
    pub failures: u32,
    pub note: Option<(String, Instant)>,
    pub sources: Sources,
    pub show_pairing: bool,
    /// Waiting for the phone to hand over its queue.
    pub taking: Option<Instant>,
    /// Number of the last command sent to the phone.
    seq: u64,
    saved: Instant,
    /// The next song in the queue, opened ahead so Next starts at once.
    next: Option<Prepared>,
    /// The id of the song being prepared now.
    preparing: Option<String>,
    /// When a song was last asked for here.
    pressed: Instant,
    /// Songs without a cover already looked up in other sources.
    art_tried: std::collections::HashSet<String>,
    /// Music being moved here from the phone, which keeps playing until
    /// this PC's audio starts: (since when, whether the phone was playing).
    handoff: Option<(Instant, bool)>,
    /// Music being moved to the phone, which this PC keeps playing until
    /// the phone says its audio started.
    giving: Option<Instant>,
}

/// A song opened and decoded ahead of time; only its first piece is fetched
/// until it plays.
pub struct Prepared {
    id: String,
    song: rodio::Decoder<audio::Stream>,
    handle: audio::Handle,
}

/// Prints how long things take when LOOP_TRACE is set (for measuring).
pub fn trace(what: impl FnOnce() -> String) {
    static ON: OnceLock<bool> = OnceLock::new();
    static START: OnceLock<Instant> = OnceLock::new();
    let start = *START.get_or_init(Instant::now);
    if *ON.get_or_init(|| std::env::var_os("LOOP_TRACE").is_some()) {
        eprintln!("[{:>8.1} ms] {}", start.elapsed().as_secs_f64() * 1000.0, what());
    }
}

pub struct App {
    pub state: Mutex<State>,
    pub audio: Audio,
    pub version: u64,
}

static APP: OnceLock<App> = OnceLock::new();

pub fn app() -> &'static App {
    APP.get().expect("core::init")
}

static WAKE: OnceLock<Box<dyn Fn() + Send + Sync>> = OnceLock::new();

/// Set once by the window code: how to ask for a redraw from any thread.
pub fn set_wake(f: impl Fn() + Send + Sync + 'static) {
    let _ = WAKE.set(Box::new(f));
}

/// Redraws the window, if it is open.
pub fn poke() {
    if let Some(w) = WAKE.get() {
        w();
    }
}

pub fn init() {
    let store = Store::load();
    sources::configure(&store.prefs);
    let volume = store.volume;
    let show_pairing = store.phones.is_empty();
    let place = if store.last.as_ref().is_some_and(|l| l.here) {
        Place::Here
    } else {
        Place::Phone
    };
    let (queue, index) = match &store.last {
        Some(l) if l.here => (l.tracks.clone(), l.index),
        _ => (vec![], 0),
    };
    let state = State {
        store,
        link: None,
        phone: None,
        place,
        queue,
        index,
        loading: false,
        gen: 0,
        failures: 0,
        note: None,
        sources: Sources {
            names: sources::installed(),
            ids: sources::catalogue(),
            ..Default::default()
        },
        show_pairing,
        taking: None,
        saved: Instant::now(),
        seq: 0,
        next: None,
        preparing: None,
        pressed: Instant::now().checked_sub(Duration::from_secs(5)).unwrap_or_else(Instant::now),
        art_tried: Default::default(),
        handoff: None,
        giving: None,
    };
    let _ = APP.set(App {
        state: Mutex::new(state),
        audio: Audio::start(volume, poke, ended),
        version: 2,
    });
    std::thread::Builder::new()
        .name("tick".into())
        .spawn(tick)
        .expect("tick thread");
}

pub fn say(s: &mut State, text: impl Into<String>) {
    s.note = Some((text.into(), Instant::now()));
}

// ---- What the window shows -------------------------------------------------

pub struct View {
    pub track: Option<Track>,
    pub playing: bool,
    pub pos_ms: u64,
    pub dur_ms: u64,
    pub place: Place,
    /// The whole queue and the place of the song playing now in it.
    pub queue: Vec<Track>,
    pub index: usize,
    /// "Last played on Pixel · 2 h ago" when the phone is away.
    pub stale: Option<String>,
    pub loading: bool,
}

impl View {
    pub fn up_next(&self) -> impl Iterator<Item = (usize, &Track)> {
        self.queue.iter().enumerate().skip(self.index + 1)
    }
}

fn ago(ms: u64) -> String {
    let s = now_ms().saturating_sub(ms) / 1000;
    match s {
        0..=59 => "just now".into(),
        60..=3599 => format!("{} min ago", s / 60),
        3600..=86_399 => format!("{} h ago", s / 3600),
        _ => format!("{} days ago", s / 86_400),
    }
}

pub fn view() -> View {
    let a = app();
    let s = a.state.lock().unwrap();
    if s.place == Place::Here {
        let st = a.audio.status();
        let t = s.queue.get(s.index).cloned();
        let live = st.loaded && st.gen == s.gen;
        let saved = s.store.last.as_ref().filter(|l| l.here);
        return View {
            dur_ms: st
                .dur_ms
                .filter(|_| live)
                .or(t.as_ref().and_then(|t| t.duration_ms))
                .unwrap_or(0),
            track: t,
            playing: live && st.playing,
            pos_ms: if live {
                st.pos_ms
            } else {
                saved.map_or(0, |l| l.pos_ms)
            },
            place: Place::Here,
            queue: s.queue.clone(),
            index: s.index,
            stale: None,
            loading: s.loading,
        };
    }
    if let (Some(p), Some(_)) = (&s.phone, &s.link) {
        let t = p.tracks.get(p.index).cloned();
        return View {
            dur_ms: t.as_ref().and_then(|t| t.duration_ms).unwrap_or(0),
            track: t,
            playing: p.playing,
            pos_ms: p.position(),
            place: Place::Phone,
            queue: p.tracks.clone(),
            index: p.index,
            stale: None,
            loading: false,
        };
    }
    let last = s.store.last.clone().unwrap_or_default();
    let t = last.current().cloned();
    View {
        dur_ms: t.as_ref().and_then(|t| t.duration_ms).unwrap_or(0),
        track: t,
        playing: false,
        pos_ms: last.pos_ms,
        place: Place::Phone,
        stale: (!last.tracks.is_empty())
            .then(|| format!("Last played on {} · {}", last.phone, ago(last.at))),
        queue: last.tracks,
        index: last.index,
        loading: false,
    }
}

// ---- Buttons ---------------------------------------------------------------

#[derive(Clone, Debug)]
pub enum Action {
    Toggle,
    Next,
    Previous,
    Seek(u64),
    Jump(usize),
    /// Moves the music to this PC.
    PlayHere,
    /// Moves the music back to the phone.
    SendToPhone,
    Volume(f32),
    /// Plays a list from a song, on whichever device plays now.
    PlayList(Vec<Track>, usize),
    /// Likes or unlikes a song in the phone's library.
    Like(Track, bool),
}

/// Numbers a command, so the phone can say which ones it has handled.
fn next_seq(s: &mut State) -> u64 {
    s.seq += 1;
    s.seq
}

fn send(s: &State, m: Value) -> bool {
    match &s.link {
        Some(l) => l.tx.send(m.to_string()).is_ok(),
        None => false,
    }
}

pub fn act(a: Action) {
    let app = app();
    let mut s = app.state.lock().unwrap();
    match a {
        Action::Volume(v) => {
            s.store.volume = v;
            app.audio.send(Cmd::Volume(v));
            return;
        }
        Action::Like(t, on) => {
            like(&mut s, t, on);
            drop(s);
            poke();
            return;
        }
        Action::PlayList(list, i) => {
            play_list(&mut s, list, i);
            drop(s);
            poke();
            return;
        }
        _ => {}
    }
    if s.place == Place::Here {
        local(&mut s, a);
        drop(s);
        poke();
        return;
    }
    // Music is on the phone.
    let connected = s.link.is_some();
    let cmd = |op: &str, data: Value, seq: u64| json!({"type": "cmd", "op": op, "data": data, "seq": seq});
    let seq = next_seq(&mut s);
    match a {
        Action::PlayHere => take(&mut s),
        Action::SendToPhone => {}
        _ if !connected => {
            // The phone is away: continue here from where it stopped.
            if matches!(a, Action::Toggle) {
                take(&mut s);
            } else {
                say(&mut s, "Your phone is not connected");
            }
        }
        Action::Toggle => {
            let playing = s.phone.as_ref().is_some_and(|p| p.playing);
            if let Some(p) = s.phone.as_mut() {
                p.pos_ms = p.position();
                p.at = Instant::now();
                p.playing = !playing;
                p.expect(Expect::Playing(!playing), seq);
            }
            send(&s, cmd(if playing { "pause" } else { "play" }, json!({}), seq));
        }
        Action::Next => {
            if let Some(p) = s.phone.as_mut() {
                if let Some(t) = p.tracks.get(p.index + 1) {
                    let id = t.id.clone();
                    p.index += 1;
                    p.pos_ms = 0;
                    p.at = Instant::now();
                    p.expect(Expect::Track(id), seq);
                }
            }
            send(&s, cmd("next", json!({}), seq));
        }
        Action::Previous => {
            send(&s, cmd("previous", json!({}), seq));
        }
        Action::Seek(ms) => {
            if let Some(p) = s.phone.as_mut() {
                p.pos_ms = ms;
                p.at = Instant::now();
                p.expect(Expect::Pos(ms), seq);
            }
            send(&s, cmd("seek", json!({"ms": ms}), seq));
        }
        Action::Jump(i) => {
            let id = s
                .phone
                .as_ref()
                .and_then(|p| p.tracks.get(i))
                .map(|t| t.id.clone());
            if let Some(id) = id {
                if let Some(p) = s.phone.as_mut() {
                    p.index = i;
                    p.pos_ms = 0;
                    p.at = Instant::now();
                    p.playing = true;
                    p.expect(Expect::Track(id.clone()), seq);
                }
                send(&s, cmd("jump", json!({"id": id}), seq));
            }
        }
        Action::Volume(_) | Action::Like(..) | Action::PlayList(..) => {}
    }
    drop(s);
    poke();
}

/// Likes or unlikes a song: shown at once, sent to the phone now or when it connects.
fn like(s: &mut State, t: Track, on: bool) {
    let lib = std::sync::Arc::make_mut(&mut s.store.library);
    lib.liked.retain(|x| x.id != t.id);
    if on {
        lib.liked.insert(0, t.clone());
    }
    s.store.save_library();
    let m = json!({"type": "cmd", "op": "like", "data": {"track": t, "on": on}});
    if !send(s, m) {
        s.store.pending_likes.retain(|x| x.0.id != t.id);
        s.store.pending_likes.push((t, on));
        s.store.save();
    }
}

/// Plays `list` from `i` where the music is now: on the phone when it is
/// connected and the music is there, else here.
fn play_list(s: &mut State, list: Vec<Track>, i: usize) {
    if list.is_empty() {
        return;
    }
    let i = i.min(list.len() - 1);
    if s.place == Place::Phone && s.link.is_some() {
        let from = i.saturating_sub(20);
        let tracks: Vec<Track> = list.iter().skip(from).take(500).cloned().collect();
        let id = list[i].id.clone();
        let seq = next_seq(s);
        send(
            s,
            json!({"type": "give", "tracks": tracks, "index": i - from, "pos": 0, "seq": seq}),
        );
        let mut p = PhoneNow {
            tracks,
            index: i - from,
            playing: true,
            pos_ms: 0,
            at: Instant::now(),
            hold: None,
            qkey: String::new(),
        };
        p.expect(Expect::Track(id), seq);
        s.phone = Some(p);
        return;
    }
    if s.sources.names.is_empty() {
        say(s, "Getting music sources for this PC… try again in a moment");
        start_getting_sources(s);
        return;
    }
    start_here(s, list, i, 0);
}

/// Moves the music here: asks the phone for its queue, or uses the last one.
fn take(s: &mut State) {
    if s.sources.names.is_empty() {
        say(s, "Getting music sources for this PC… try again in a moment");
        start_getting_sources(s);
        return;
    }
    if s.link.is_some() {
        s.taking = Some(Instant::now());
        send(s, json!({"type": "take", "confirm": true}));
        return;
    }
    let Some(last) = s.store.last.clone().filter(|l| !l.tracks.is_empty()) else {
        say(s, "Nothing has played on your phone yet");
        return;
    };
    start_here(s, last.tracks, last.index, last.pos_ms);
}

/// Plays `tracks` here from `index`, whatever plays now (for scripts).
pub fn start_here_now(tracks: Vec<Track>, index: usize) {
    let mut s = app().state.lock().unwrap();
    start_here(&mut s, tracks, index, 0);
    drop(s);
    poke();
}

/// Starts playing `tracks` here from `index` at `pos_ms`.
pub fn start_here(s: &mut State, tracks: Vec<Track>, index: usize, pos_ms: u64) {
    if tracks.is_empty() {
        return;
    }
    s.place = Place::Here;
    s.index = index.min(tracks.len() - 1);
    s.queue = tracks;
    s.failures = 0;
    s.taking = None;
    load(s, pos_ms, true);
}

fn local(s: &mut State, a: Action) {
    let app = app();
    let st = app.audio.status();
    let live = st.loaded && st.gen == s.gen;
    match a {
        Action::Toggle => {
            if !live {
                if !s.loading {
                    let at = s
                        .store
                        .last
                        .as_ref()
                        .filter(|l| l.here)
                        .map_or(0, |l| l.pos_ms);
                    load(s, at, true);
                }
            } else if st.playing {
                app.audio.send(Cmd::Pause);
            } else {
                app.audio.send(Cmd::Play);
            }
        }
        Action::Next => skip(s, 1),
        Action::Previous => {
            if live && st.pos_ms > 4000 || s.index == 0 {
                app.audio.send(Cmd::Seek(0));
            } else {
                skip(s, -1);
            }
        }
        Action::Seek(ms) => {
            if live {
                app.audio.send(Cmd::Seek(ms));
            }
        }
        Action::Jump(i) => {
            if i < s.queue.len() {
                s.index = i;
                load(s, 0, true);
            }
        }
        Action::SendToPhone => give(s),
        Action::PlayHere | Action::Volume(_) | Action::Like(..) | Action::PlayList(..) => {}
    }
}

fn skip(s: &mut State, by: i64) {
    let i = s.index as i64 + by;
    if i < 0 || i as usize >= s.queue.len() {
        app().audio.send(Cmd::Pause);
        return;
    }
    s.index = i as usize;
    load(s, 0, true);
}

/// Hands the music back to the phone, from where it is now.
pub fn give(s: &mut State) {
    if s.link.is_none() {
        say(s, "Your phone is not connected");
        return;
    }
    let app = app();
    let st = app.audio.status();
    let pos = if st.gen == s.gen && st.loaded {
        st.pos_ms
    } else {
        0
    };
    let from = s.index.saturating_sub(20);
    let tracks: Vec<Track> = s.queue.iter().skip(from).take(500).cloned().collect();
    let index = s.index - from;
    let seq = next_seq(s);
    send(
        s,
        json!({"type": "give", "tracks": tracks, "index": index, "pos": pos, "seq": seq}),
    );
    // This PC keeps playing until the phone's audio starts ("started"); a
    // song the phone cannot play then simply goes on here.
    s.giving = Some(Instant::now());
    let name = s.link.as_ref().map(|l| l.name.clone()).unwrap_or_default();
    say(s, format!("Starting on {name}…"));
    trace(|| format!("handing over to the phone at {pos} ms"));
}

/// The phone's audio started after a handover: this PC stops.
fn gave(s: &mut State) {
    s.giving = None;
    if s.place != Place::Here {
        return;
    }
    let app = app();
    let st = app.audio.status();
    let pos = if st.gen == s.gen && st.loaded { st.pos_ms } else { 0 };
    let from = s.index.saturating_sub(20);
    let tracks: Vec<Track> = s.queue.iter().skip(from).take(500).cloned().collect();
    let index = s.index - from;
    let seq = s.seq;
    app.audio.send(Cmd::Stop);
    s.gen += 1;
    s.place = Place::Phone;
    s.next = None;
    s.loading = false;
    // Show the phone playing straight away; its own messages follow.
    let id = tracks.get(index).map(|t| t.id.clone());
    let mut p = PhoneNow {
        tracks,
        index,
        playing: true,
        pos_ms: pos,
        at: Instant::now(),
        hold: None,
        qkey: String::new(),
    };
    if let Some(id) = id {
        p.expect(Expect::Track(id), seq);
    }
    s.phone = Some(p);
    if let Some(l) = s.store.last.as_mut() {
        l.here = false;
    }
    s.store.save();
    let name = s.link.as_ref().map(|l| l.name.clone()).unwrap_or_default();
    say(s, format!("Playing on {name}"));
}

/// A song played to its end here: the next one starts at once.
fn ended(gen: u64) {
    let app = app();
    let mut s = app.state.lock().unwrap();
    if s.place != Place::Here || s.gen != gen || s.loading {
        return;
    }
    if s.index + 1 < s.queue.len() {
        s.index += 1;
        load(&mut s, 0, true);
    } else if s.store.prefs.autoplay {
        keep_going(&mut s);
    } else {
        app.audio.send(Cmd::Stop);
    }
    drop(s);
    poke();
}

/// The queue ended with "Keep the music going" on: songs by the same
/// artists, found in the music sources and not played in this queue, are
/// added and the first of them plays.
fn keep_going(s: &mut State) {
    let Some(last) = s.queue.last().cloned() else {
        return;
    };
    let gen = s.gen;
    s.loading = true;
    std::thread::spawn(move || {
        let artist = last.artist.split(',').next().unwrap_or("").trim().to_string();
        let query = if artist.is_empty() { last.title.clone() } else { artist };
        let found: Vec<Track> = crate::browse::search(&query, None)
            .unwrap_or_default()
            .into_iter()
            .flat_map(|sh| sh.items)
            .filter_map(|i| i.track)
            .collect();
        let mut s = app().state.lock().unwrap();
        if s.gen != gen {
            return;
        }
        s.loading = false;
        let mut seen: std::collections::HashSet<String> =
            s.queue.iter().map(sources::norm_key).collect();
        let more: Vec<Track> = found
            .into_iter()
            .filter(|t| seen.insert(sources::norm_key(t)))
            .take(15)
            .collect();
        if more.is_empty() {
            app().audio.send(Cmd::Stop);
            say(&mut s, "The queue has ended");
        } else {
            say(&mut s, format!("Keeping the music going: {} songs added", more.len()));
            s.queue.extend(more);
            s.index += 1;
            load(&mut s, 0, true);
        }
        drop(s);
        poke();
    });
}

/// Applies changed playback settings and saves them.
pub fn set_prefs(p: crate::model::Prefs) {
    let mut s = app().state.lock().unwrap();
    if s.store.prefs == p {
        return;
    }
    sources::configure(&p);
    let names_changed = s.store.prefs.disabled != p.disabled;
    s.store.prefs = p;
    if !s.store.prefs.preload {
        s.next = None;
    } else {
        s.next = None;
        if s.place == Place::Here && !s.loading {
            prepare_next(&mut s);
        }
    }
    if names_changed {
        // Names: every installed source (so none switched on is not "none
        // installed"); ids: the ones switched on, for "Search in".
        s.sources.ids = sources::catalogue();
        s.sources.names = sources::all_sources().into_iter().map(|x| x.1).collect();
    }
    s.store.save();
    drop(s);
    poke();
}

/// Whether `gen` is still the song wanted here.
fn current(gen: u64) -> bool {
    app().state.lock().unwrap().gen == gen
}

/// Opens and decodes `t`. A remembered link that no longer works is
/// asked for again once.
fn open(t: &Track, gen: u64, prepare: bool) -> Result<(rodio::Decoder<audio::Stream>, audio::Handle), String> {
    let mut fresh = false;
    loop {
        let (link, cached) = sources::link_cached(t)?;
        if gen != 0 && !current(gen) {
            return Err(String::new());
        }
        let stream = if prepare {
            audio::Stream::prepare(&link)
        } else {
            audio::Stream::open(&link)
        };
        let r = stream.and_then(|st| {
            let h = st.handle();
            audio::decode(st, &link.format).map(|d| (d, h))
        });
        match r {
            Err(_) if cached && !fresh => {
                sources::forget_link(&t.id);
                fresh = true;
            }
            r => return r,
        }
    }
}

/// A song playing here without a cover gets the same song's cover from
/// another installed source (checked title, artist and length), or keeps
/// LOOP's plain placeholder. Runs after the song started.
fn fill_art(s: &mut State) {
    let Some(t) = s.queue.get(s.index).filter(|t| t.art.is_none()).cloned() else {
        return;
    };
    if !s.art_tried.insert(t.id.clone()) {
        return;
    }
    std::thread::spawn(move || {
        let Some(art) = sources::art_elsewhere(&t) else {
            return;
        };
        let mut s = app().state.lock().unwrap();
        for q in s.queue.iter_mut().filter(|q| q.id == t.id) {
            q.art = Some(art.clone());
        }
        drop(s);
        poke();
    });
}

/// Opens the song after the one playing now, a little after it started,
/// so Next (or the end of the song) needs no network at all.
fn prepare_next(s: &mut State) {
    let gen = s.gen;
    let Some(t) = s.queue.get(s.index + 1).cloned() else {
        return;
    };
    if !s.store.prefs.preload {
        s.next = None;
        return;
    }
    if s.next.as_ref().is_some_and(|n| n.id == t.id) || s.preparing.as_ref() == Some(&t.id) {
        return;
    }
    s.next = None;
    s.preparing = Some(t.id.clone());
    std::thread::Builder::new()
        .name("prepare".into())
        .spawn(move || {
            // The song starting now gets the network first.
            std::thread::sleep(Duration::from_millis(2500));
            let clock = Instant::now();
            let r = if current(gen) {
                open(&t, gen, true)
            } else {
                Err(String::new())
            };
            let mut s = app().state.lock().unwrap();
            if s.preparing.as_ref() == Some(&t.id) {
                s.preparing = None;
            }
            match r {
                Ok((song, handle))
                    if s.gen == gen && s.queue.get(s.index + 1).is_some_and(|n| n.id == t.id) =>
                {
                    trace(|| format!("prepared \"{}\" in {:?}", t.title, clock.elapsed()));
                    // Its cover too, so it shows the moment the song starts.
                    let art = t.art.clone();
                    std::thread::spawn(move || crate::ui::warm_art(art.as_deref()));
                    s.next = Some(Prepared {
                        id: t.id.clone(),
                        song,
                        handle,
                    });
                }
                Ok(_) => {}
                // A failed preparation never touches the song playing now;
                // the song is tried again, normally, when it is reached.
                Err(e) => trace(|| format!("could not prepare \"{}\": {e}", t.title)),
            }
        })
        .expect("prepare thread");
}

/// Fetches and starts the current song here, on another thread.
fn load(s: &mut State, at_ms: u64, play: bool) {
    let Some(t) = s.queue.get(s.index).cloned() else {
        return;
    };
    s.gen += 1;
    let gen = s.gen;
    remember_here(s, at_ms);
    let player = &app().audio;
    // The song playing now stops at once, so the press is heard.
    player.send(Cmd::Pause);
    let clock = Instant::now();
    if let Some(p) = s.next.take() {
        if p.id == t.id && !p.handle.failed() {
            p.handle.start();
            s.loading = false;
            s.failures = 0;
            player.send(Cmd::Load {
                song: p.song,
                at_ms,
                play,
                gen,
            });
            trace(|| format!("\"{}\" started from the prepared copy", t.title));
            prepare_next(s);
            fill_art(s);
            return;
        }
    }
    // Presses in quick succession: only the last one is fetched.
    let quick = s.loading || s.pressed.elapsed() < Duration::from_millis(400);
    s.pressed = Instant::now();
    s.loading = true;
    std::thread::Builder::new()
        .name("load".into())
        .spawn(move || {
            std::thread::sleep(Duration::from_millis(if quick { 250 } else { 20 }));
            if !current(gen) {
                return;
            }
            let r = open(&t, gen, false).map(|(song, _)| song);
            let app = app();
            let mut s = app.state.lock().unwrap();
            if s.gen != gen {
                return;
            }
            s.loading = false;
            match r {
                Ok(song) => {
                    s.failures = 0;
                    // Moved from a phone that kept playing meanwhile: start
                    // where it is now, not where it was when asked.
                    let at_ms = match s.handoff.take() {
                        Some((since, playing)) => {
                            send(&s, json!({"type": "started"}));
                            say(&mut s, "Playing on this PC");
                            if playing {
                                at_ms + since.elapsed().as_millis() as u64
                            } else {
                                at_ms
                            }
                        }
                        None => at_ms,
                    };
                    app.audio.send(Cmd::Load {
                        song,
                        at_ms,
                        play,
                        gen,
                    });
                    trace(|| format!("\"{}\" fetched and started in {:?}", t.title, clock.elapsed()));
                    prepare_next(&mut s);
                    fill_art(&mut s);
                }
                Err(e) if s.handoff.is_some() => {
                    // Moving here failed: the phone, still playing, keeps it.
                    not_here(&mut s, &format!("Could not play \"{}\" on this PC: {e}", t.title));
                }
                Err(e) => {
                    s.failures += 1;
                    say(&mut s, format!("Skipped \"{}\": {e}", t.title));
                    if s.failures < 4 && s.index + 1 < s.queue.len() {
                        s.index += 1;
                        load(&mut s, 0, true);
                    }
                }
            }
            drop(s);
            poke();
        })
        .expect("load thread");
}

/// A handover to this PC that did not start: the phone keeps the music.
fn not_here(s: &mut State, why: &str) {
    let still_playing = s.handoff.take().is_some_and(|h| h.1);
    send(s, json!({"type": "notstarted"}));
    app().audio.send(Cmd::Stop);
    s.gen += 1;
    s.loading = false;
    s.place = Place::Phone;
    s.next = None;
    if let Some(l) = s.store.last.as_mut() {
        l.here = false;
    }
    let tail = if still_playing { "; it keeps playing on your phone" } else { "" };
    say(s, format!("{why}{tail}"));
}

fn remember_here(s: &mut State, pos_ms: u64) {
    let phone = s
        .store
        .last
        .as_ref()
        .map(|l| l.phone.clone())
        .unwrap_or_default();
    s.store.last = Some(Last {
        phone,
        tracks: s.queue.clone(),
        index: s.index,
        pos_ms,
        at: now_ms(),
        here: true,
    });
}

/// Every half second: next song at the end, state to the phone, saving.
fn tick() {
    let mut beat = 0u32;
    loop {
        std::thread::sleep(Duration::from_millis(500));
        beat += 1;
        let app = app();
        let mut s = app.state.lock().unwrap();
        if s.taking
            .is_some_and(|t| t.elapsed() > Duration::from_secs(8))
        {
            s.taking = None;
            say(&mut s, "The phone did not answer");
        }
        if s.handoff.is_some_and(|h| h.0.elapsed() > Duration::from_secs(30)) {
            not_here(&mut s, "The song did not start on this PC");
        }
        if s.giving.is_some_and(|g| g.elapsed() > Duration::from_secs(25)) {
            s.giving = None;
            say(&mut s, "Your phone did not start the song, so it goes on here");
        }
        if s.note
            .as_ref()
            .is_some_and(|n| n.1.elapsed() > Duration::from_secs(6))
        {
            s.note = None;
            drop(s);
            poke();
            s = app.state.lock().unwrap();
        }
        if s.place == Place::Here {
            let st = app.audio.status();
            if let Some(e) = app.audio.take_error() {
                say(&mut s, e);
            }
            let live = st.loaded && st.gen == s.gen;
            if live && st.ended && !s.loading {
                if s.index + 1 < s.queue.len() {
                    s.index += 1;
                    load(&mut s, 0, true);
                } else {
                    app.audio.send(Cmd::Stop);
                }
                drop(s);
                poke();
                continue;
            }
            if live {
                if let Some(l) = s.store.last.as_mut() {
                    l.pos_ms = st.pos_ms;
                }
            }
            // Tell the phone what plays here, every second.
            if beat.is_multiple_of(2) && s.link.is_some() {
                let t = s.queue.get(s.index).cloned();
                let m = json!({
                    "type": "pcstate",
                    "track": t,
                    "playing": live && st.playing,
                    "loading": s.loading,
                    "pos": if live { st.pos_ms } else { 0 },
                    "dur": st.dur_ms.filter(|_| live),
                });
                send(&s, m);
            }
        }
        // Plugins unused for two minutes are let go; music sources stay
        // while music plays here, so the next song starts at once.
        if beat.is_multiple_of(20)
            && !s.loading
            && sources::idle().is_some_and(|d| d > Duration::from_secs(120))
        {
            let keep = (s.place == Place::Here).then_some("content-resolver");
            std::thread::spawn(move || sources::unload(keep));
        }
        if s.saved.elapsed() > Duration::from_secs(15) {
            s.saved = Instant::now();
            s.store.save();
        }
        let playing = s.place == Place::Here || s.phone.as_ref().is_some_and(|p| p.playing);
        drop(s);
        if playing && beat.is_multiple_of(2) {
            poke();
        }
    }
}

// ---- Messages from the phone ----------------------------------------------

/// A phone proved it was paired; it becomes the connected phone.
pub fn connected(id: &str, name: &str, tx: Sender<String>, session: u64) {
    let mut s = app().state.lock().unwrap();
    let now = now_ms();
    match s.store.phones.iter_mut().find(|p| p.id == id) {
        Some(p) => {
            p.name = name.into();
            p.last_seen = now;
        }
        None => s.store.phones.push(Phone {
            id: id.into(),
            name: name.into(),
            last_seen: now,
        }),
    }
    s.link = Some(Link {
        id: id.into(),
        name: name.into(),
        tx,
        session,
    });
    s.show_pairing = false;
    // Likes made here while the phone was away.
    for (t, on) in std::mem::take(&mut s.store.pending_likes) {
        send(
            &s,
            json!({"type": "cmd", "op": "like", "data": {"track": t, "on": on}}),
        );
    }
    s.store.save();
    say(&mut s, format!("{name} connected"));
    drop(s);
    poke();
}

pub fn disconnected(session: u64) {
    let mut s = app().state.lock().unwrap();
    if s.link.as_ref().is_some_and(|l| l.session == session) {
        s.link = None;
        s.phone = None;
        s.taking = None;
        s.store.save();
    }
    drop(s);
    poke();
}

pub fn from_phone(session: u64, m: &Value) {
    let app = app();
    let mut s = app.state.lock().unwrap();
    let Some(name) = s
        .link
        .as_ref()
        .filter(|l| l.session == session)
        .map(|l| l.name.clone())
    else {
        return;
    };
    match m["type"].as_str() {
        Some("state") => {
            let index = m["index"].as_u64().unwrap_or(0) as usize;
            let ack = m["ack"].as_u64();
            let qkey = m["qkey"].as_str().unwrap_or("").to_string();
            let tracks = match Track::list_from_phone(m.get("tracks")) {
                Some(t) => t,
                // Without the list: only if ours is the one the phone means.
                None => match &s.phone {
                    Some(p) if qkey.is_empty() || p.qkey == qkey => p.tracks.clone(),
                    _ => {
                        if !qkey.is_empty() {
                            send(&s, json!({"type": "resync"}));
                        }
                        return;
                    }
                },
            };
            let now = PhoneNow {
                index: index.min(tracks.len().saturating_sub(1)),
                tracks,
                playing: m["playing"].as_bool().unwrap_or(false),
                pos_ms: m["pos"].as_u64().unwrap_or(0),
                at: Instant::now(),
                hold: None,
                qkey,
            };
            // Sent before the phone handled a button pressed here: keep what we show.
            if s.phone.as_ref().is_some_and(|p| !p.agrees(&now, ack)) {
                return;
            }
            // The phone took the music back on its own (pressed play there),
            // or (phones before 0.5) confirmed a handover by playing.
            if now.playing && s.place == Place::Here && s.handoff.is_none() {
                s.giving = None;
                app.audio.send(Cmd::Stop);
                s.gen += 1;
                s.loading = false;
                s.place = Place::Phone;
                s.next = None;
            }
            if s.place == Place::Phone && !now.tracks.is_empty() {
                s.store.last = Some(Last {
                    phone: name,
                    tracks: now.tracks.clone(),
                    index: now.index,
                    pos_ms: now.pos_ms,
                    at: now_ms(),
                    here: false,
                });
            }
            s.phone = Some(now);
        }
        Some("handoff") => {
            if s.taking.take().is_none() {
                return;
            }
            let Some(tracks) = Track::list_from_phone(m.get("tracks")) else {
                return;
            };
            if tracks.is_empty() {
                say(&mut s, "Nothing is playing on your phone");
                return;
            }
            let i = m["index"].as_u64().unwrap_or(0) as usize;
            let pos = m["pos"].as_u64().unwrap_or(0);
            // A phone that still plays (0.5 and later) stops when this PC's
            // audio starts; older phones have already paused.
            let still_playing = m["playing"].as_bool().unwrap_or(false);
            if !still_playing {
                if let Some(p) = s.phone.as_mut() {
                    p.playing = false;
                }
            }
            s.handoff = Some((Instant::now(), still_playing));
            trace(|| format!("handover from the phone at {pos} ms"));
            start_here(&mut s, tracks, i, pos);
            say(&mut s, "Starting on this PC…");
        }
        // The phone's audio started after this PC handed the music over.
        Some("started") if s.giving.is_some() => {
            trace(|| "the phone confirmed it plays".to_string());
            gave(&mut s);
        }
        Some("notstarted") if s.giving.is_some() => {
            s.giving = None;
            say(&mut s, format!("{name} could not play it, so it goes on here"));
        }
        // Buttons pressed on the phone while the music plays here.
        Some("pccmd") if s.place == Place::Here => {
            let a = match m["op"].as_str() {
                Some("toggle") => Action::Toggle,
                Some("play") if !app.audio.status().playing => Action::Toggle,
                Some("pause") if app.audio.status().playing => Action::Toggle,
                Some("next") => Action::Next,
                Some("previous") => Action::Previous,
                Some("seek") => Action::Seek(m["ms"].as_u64().unwrap_or(0)),
                _ => return,
            };
            local(&mut s, a);
        }
        Some("pull") if s.place == Place::Here => give(&mut s),
        // The phone asks this PC to play (its "Play on PC" button): the same
        // handover as pressing "Play on this PC" here, PC starts first.
        Some("push") if s.place != Place::Here => take(&mut s),
        Some("library") => {
            let Some(mut lib) = Library::from_phone(m) else {
                return;
            };
            // Likes made here that the phone has not applied yet stay visible.
            for (t, on) in &s.store.pending_likes {
                lib.liked.retain(|x| x.id != t.id);
                if *on {
                    lib.liked.insert(0, t.clone());
                }
            }
            s.store.library = std::sync::Arc::new(lib);
            s.store.save_library();
        }
        _ => return,
    }
    drop(s);
    poke();
}

// ---- Music sources ---------------------------------------------------------

pub fn get_sources() {
    let mut s = app().state.lock().unwrap();
    start_getting_sources(&mut s);
    drop(s);
    poke();
}

/// Downloads the music, lyrics and chart sources, unless that is under way.
fn start_getting_sources(s: &mut State) {
    if s.sources.busy.is_some() {
        return;
    }
    s.sources.busy = Some("Starting…".into());
    s.sources.error = None;
    std::thread::spawn(|| {
        let r = sources::install_defaults(&|msg| {
            app().state.lock().unwrap().sources.busy = Some(msg);
            poke();
        });
        let mut s = app().state.lock().unwrap();
        s.sources.busy = None;
        s.sources.names = sources::installed();
        s.sources.ids = sources::catalogue();
        match r {
            Ok(n) => say(&mut s, format!("{n} sources ready")),
            Err(e) => s.sources.error = Some(e),
        }
        drop(s);
        poke();
    });
}
