//! Plays one song at a time through the default speakers.
//!
//! A song is fetched in 1 MB byte ranges (YouTube throttles single
//! whole-file requests to playback speed, but answers ranges at full speed).
//! The piece being read is always fetched first, so seeking works before
//! the download ends. Only the current song (and the next one, prepared
//! ahead) is kept in memory, and the sound device is closed when nothing
//! plays here.
//!
//! A song prepared ahead fetches only what its decoder reads (the first
//! piece and the header) until it starts, so it does not take bandwidth
//! from the song playing now.
use crate::sources::Link;
use rodio::{Decoder, DeviceSinkBuilder, MixerDeviceSink, Player, Source};
use std::io::{Read, Seek, SeekFrom};
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, Condvar, Mutex, OnceLock};
use std::time::Duration;

const PIECE: u64 = 1 << 20;
const MAX_SONG: u64 = 300 << 20;

struct Inner {
    buf: Vec<u8>,
    have: Vec<bool>,
    want: usize,
    /// Pieces after `want` that may be fetched; none while prepared ahead.
    ahead: usize,
    error: Option<String>,
    closed: bool,
}

struct Remote {
    len: u64,
    data: Mutex<Inner>,
    ready: Condvar,
}

/// Reads a song from the network, blocking until the bytes it needs arrive.
pub struct Stream {
    remote: Arc<Remote>,
    pos: u64,
}

impl Drop for Stream {
    fn drop(&mut self) {
        if let Ok(mut d) = self.remote.data.lock() {
            d.closed = true;
        }
        self.remote.ready.notify_all();
    }
}

/// One client for every song, so connections (and TLS sessions) to a
/// source's servers are reused from piece to piece and song to song.
pub fn client() -> reqwest::blocking::Client {
    static C: OnceLock<reqwest::blocking::Client> = OnceLock::new();
    C.get_or_init(|| {
        reqwest::blocking::Client::builder()
            .connect_timeout(Duration::from_secs(15))
            .timeout(Duration::from_secs(40))
            .pool_idle_timeout(Duration::from_secs(90))
            .build()
            .expect("http client")
    })
    .clone()
}

/// Starts or holds back the fetching of a song after it was opened.
#[derive(Clone)]
pub struct Handle(Arc<Remote>);

impl Handle {
    /// Lets the song fetch everything: it is the one playing now.
    pub fn start(&self) {
        if let Ok(mut d) = self.0.data.lock() {
            d.ahead = usize::MAX;
        }
        self.0.ready.notify_all();
    }

    /// Whether the song failed while it waited.
    pub fn failed(&self) -> bool {
        self.0.data.lock().map_or(true, |d| d.error.is_some())
    }
}

fn get(
    c: &reqwest::blocking::Client,
    link: &Link,
    from: u64,
    to: u64,
) -> Result<reqwest::blocking::Response, String> {
    let mut r = c
        .get(&link.url)
        .header("Range", format!("bytes={from}-{to}"));
    for (k, v) in &link.headers {
        r = r.header(k.as_str(), v.as_str());
    }
    let resp = r.send().map_err(|e| e.to_string())?;
    if !resp.status().is_success() {
        return Err(format!("The source answered {}", resp.status().as_u16()));
    }
    Ok(resp)
}

impl Stream {
    /// Starts fetching `link`; returns once its size is known.
    pub fn open(link: &Link) -> Result<Stream, String> {
        Self::open_with(link, usize::MAX)
    }

    /// Opens a song to play later: only what is read is fetched until
    /// [`Handle::start`].
    pub fn prepare(link: &Link) -> Result<Stream, String> {
        Self::open_with(link, 0)
    }

    pub fn handle(&self) -> Handle {
        Handle(self.remote.clone())
    }

    fn open_with(link: &Link, ahead: usize) -> Result<Stream, String> {
        let c = client();
        let first = get(&c, link, 0, PIECE - 1)?;
        let kind = first
            .headers()
            .get("content-type")
            .and_then(|v| v.to_str().ok())
            .unwrap_or("")
            .to_lowercase();
        if kind.starts_with("text/") || kind.contains("json") || kind.contains("mpegurl") {
            return Err("The source sent a web page instead of a song".into());
        }
        let ranged = first.status().as_u16() == 206;
        let total = first
            .headers()
            .get("content-range")
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.rsplit('/').next())
            .and_then(|v| v.parse::<u64>().ok());
        let body_len = first.content_length();
        let bytes = first.bytes().map_err(|e| e.to_string())?;
        // A server that ignores ranges sends the whole song at once.
        let len = if ranged {
            total
        } else {
            body_len.or(Some(bytes.len() as u64))
        }
        .unwrap_or(bytes.len() as u64);
        if len == 0 || len > MAX_SONG {
            return Err("The song is empty or too large".into());
        }
        let pieces = len.div_ceil(PIECE) as usize;
        let mut inner = Inner {
            buf: vec![0; len as usize],
            have: vec![false; pieces],
            want: 0,
            ahead,
            error: None,
            closed: false,
        };
        let n = bytes.len().min(len as usize);
        inner.buf[..n].copy_from_slice(&bytes[..n]);
        for (i, h) in inner.have.iter_mut().enumerate() {
            *h = ((i as u64 + 1) * PIECE).min(len) <= n as u64;
        }
        let remote = Arc::new(Remote {
            len,
            data: Mutex::new(inner),
            ready: Condvar::new(),
        });
        if !ranged && (n as u64) < len {
            return Err("The source sent part of the song".into());
        }
        let r = remote.clone();
        let link = link.clone();
        std::thread::Builder::new()
            .name("fetch".into())
            .spawn(move || fetch(c, link, r))
            .map_err(|e| e.to_string())?;
        Ok(Stream { remote, pos: 0 })
    }

    pub fn len(&self) -> u64 {
        self.remote.len
    }
}

/// Fetches missing pieces, the one being read first, then the ones after it.
fn fetch(c: reqwest::blocking::Client, link: Link, r: Arc<Remote>) {
    let mut fails = 0;
    loop {
        let next = {
            let mut d = r.data.lock().unwrap();
            loop {
                if d.closed {
                    return;
                }
                let n = d.have.len();
                let Some(k) = (0..n).find(|&k| !d.have[(d.want + k) % n]) else {
                    return;
                };
                if k <= d.ahead {
                    break (d.want + k) % n;
                }
                // Prepared ahead: wait until the decoder reads further or
                // the song starts.
                d = r.ready.wait_timeout(d, Duration::from_millis(500)).unwrap().0;
            }
        };
        let from = next as u64 * PIECE;
        let to = (from + PIECE).min(r.len) - 1;
        let got = get(&c, &link, from, to).and_then(|resp| {
            if resp.status().as_u16() != 206 {
                return Err("The source stopped answering byte ranges".into());
            }
            resp.bytes().map_err(|e| e.to_string())
        });
        let mut d = r.data.lock().unwrap();
        match got {
            Ok(b) if b.len() as u64 == to - from + 1 => {
                d.buf[from as usize..=to as usize].copy_from_slice(&b);
                d.have[next] = true;
                fails = 0;
            }
            Ok(_) | Err(_) if fails < 3 => {
                fails += 1;
                drop(d);
                std::thread::sleep(Duration::from_millis(500 * fails));
                continue;
            }
            Ok(_) => d.error = Some("The song was cut short".into()),
            Err(e) => d.error = Some(e),
        }
        let stop = d.error.is_some();
        drop(d);
        r.ready.notify_all();
        if stop {
            return;
        }
    }
}

impl Read for Stream {
    fn read(&mut self, out: &mut [u8]) -> std::io::Result<usize> {
        let len = self.remote.len;
        if self.pos >= len || out.is_empty() {
            return Ok(0);
        }
        let piece = (self.pos / PIECE) as usize;
        let mut d = self.remote.data.lock().unwrap();
        if d.want != piece {
            d.want = piece;
            // A fetcher holding back may now fetch this piece.
            if !d.have[piece] {
                self.remote.ready.notify_all();
            }
        }
        while !d.have[piece] {
            if let Some(e) = &d.error {
                return Err(std::io::Error::other(e.clone()));
            }
            if d.closed {
                return Err(std::io::Error::other("stopped"));
            }
            d = self
                .remote
                .ready
                .wait_timeout(d, Duration::from_millis(500))
                .unwrap()
                .0;
        }
        let end = ((piece as u64 + 1) * PIECE).min(len);
        let n = ((end - self.pos) as usize).min(out.len());
        out[..n].copy_from_slice(&d.buf[self.pos as usize..self.pos as usize + n]);
        self.pos += n as u64;
        Ok(n)
    }
}

impl Seek for Stream {
    fn seek(&mut self, to: SeekFrom) -> std::io::Result<u64> {
        let len = self.remote.len as i64;
        let p = match to {
            SeekFrom::Start(p) => p as i64,
            SeekFrom::End(o) => len + o,
            SeekFrom::Current(o) => self.pos as i64 + o,
        };
        if p < 0 {
            return Err(std::io::Error::other("seek before start"));
        }
        self.pos = p as u64;
        Ok(self.pos)
    }
}

/// Builds a decoder; reads the song's header, so it may wait for the network.
pub fn decode(s: Stream, format: &str) -> Result<Decoder<Stream>, String> {
    let len = s.len();
    let hint = match format {
        "aac" | "mp4" | "m4a" => "m4a",
        "mp3" => "mp3",
        "flac" => "flac",
        "ogg" | "vorbis" => "ogg",
        _ => "m4a",
    };
    Decoder::builder()
        .with_data(s)
        .with_byte_len(len)
        .with_seekable(true)
        .with_hint(hint)
        .build()
        .map_err(|e| format!("This song's audio could not be read: {e}"))
}

pub enum Cmd {
    Load {
        song: Decoder<Stream>,
        at_ms: u64,
        play: bool,
        gen: u64,
    },
    Play,
    Pause,
    Seek(u64),
    Volume(f32),
    /// Stops and closes the sound device.
    Stop,
}

#[derive(Clone, Debug, Default)]
pub struct Status {
    pub gen: u64,
    pub loaded: bool,
    pub playing: bool,
    pub pos_ms: u64,
    pub dur_ms: Option<u64>,
    pub ended: bool,
    pub error: Option<String>,
}

pub struct Audio {
    tx: Mutex<Sender<Cmd>>,
    pub status: Arc<Mutex<Status>>,
}

impl Audio {
    /// `on_change` runs when playing or stopping changes; `on_end` with the
    /// song's number when a song plays to its end.
    pub fn start(
        volume: f32,
        on_change: impl Fn() + Send + 'static,
        on_end: impl Fn(u64) + Send + 'static,
    ) -> Audio {
        let (tx, rx) = channel();
        let status = Arc::new(Mutex::new(Status::default()));
        let s = status.clone();
        std::thread::Builder::new()
            .name("audio".into())
            .spawn(move || run(rx, s, volume, on_change, on_end))
            .expect("audio thread");
        Audio {
            tx: Mutex::new(tx),
            status,
        }
    }

    pub fn send(&self, c: Cmd) {
        let _ = self.tx.lock().unwrap().send(c);
    }

    pub fn status(&self) -> Status {
        self.status.lock().unwrap().clone()
    }

    /// An error from the sound device, reported once.
    pub fn take_error(&self) -> Option<String> {
        self.status.lock().unwrap().error.take()
    }
}

fn run(
    rx: Receiver<Cmd>,
    status: Arc<Mutex<Status>>,
    mut volume: f32,
    on_change: impl Fn(),
    on_end: impl Fn(u64),
) {
    let mut device: Option<MixerDeviceSink> = None;
    let mut player: Option<Player> = None;
    loop {
        // Short while playing, so the end of a song is noticed at once.
        let wait = if player.is_some() { 100 } else { 5_000 };
        match rx.recv_timeout(Duration::from_millis(wait)) {
            Ok(Cmd::Load {
                song,
                at_ms,
                play,
                gen,
            }) => {
                if device.is_none() {
                    match DeviceSinkBuilder::open_default_sink() {
                        Ok(mut d) => {
                            d.log_on_drop(false);
                            device = Some(d);
                        }
                        Err(e) => {
                            let mut st = status.lock().unwrap();
                            *st = Status {
                                gen,
                                error: Some(format!("No sound device: {e}")),
                                ..Default::default()
                            };
                            drop(st);
                            on_change();
                            continue;
                        }
                    }
                }
                if let Some(p) = player.take() {
                    p.stop();
                }
                let dur = song.total_duration().map(|d| d.as_millis() as u64);
                let p = Player::connect_new(device.as_ref().unwrap().mixer());
                p.set_volume(volume);
                p.pause();
                p.append(song);
                if at_ms > 0 {
                    let _ = p.try_seek(Duration::from_millis(at_ms));
                }
                if play {
                    p.play();
                }
                *status.lock().unwrap() = Status {
                    gen,
                    loaded: true,
                    playing: play,
                    pos_ms: at_ms,
                    dur_ms: dur,
                    ended: false,
                    error: None,
                };
                player = Some(p);
                on_change();
            }
            Ok(Cmd::Play) => {
                if let Some(p) = &player {
                    p.play();
                }
            }
            Ok(Cmd::Pause) => {
                if let Some(p) = &player {
                    p.pause();
                }
            }
            Ok(Cmd::Seek(ms)) => {
                if let Some(p) = &player {
                    let _ = p.try_seek(Duration::from_millis(ms));
                    // Known at once, so a second press reads the new place.
                    status.lock().unwrap().pos_ms = ms;
                }
            }
            Ok(Cmd::Volume(v)) => {
                volume = v;
                if let Some(p) = &player {
                    p.set_volume(v);
                }
            }
            Ok(Cmd::Stop) => {
                if let Some(p) = player.take() {
                    p.stop();
                }
                device = None;
                let mut st = status.lock().unwrap();
                st.loaded = false;
                st.playing = false;
                drop(st);
                on_change();
            }
            Err(RecvTimeoutError::Timeout) => {}
            Err(RecvTimeoutError::Disconnected) => return,
        }
        if let Some(p) = &player {
            let mut st = status.lock().unwrap();
            let before = (st.playing, st.ended);
            st.pos_ms = p.get_pos().as_millis() as u64;
            st.playing = !p.is_paused() && !p.empty();
            st.ended = p.empty();
            let changed = before != (st.playing, st.ended);
            let ended = st.ended && !before.1;
            let gen = st.gen;
            drop(st);
            if changed {
                on_change();
            }
            if ended {
                on_end(gen);
            }
        }
    }
}
