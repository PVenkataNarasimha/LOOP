//! Cover art, and the artwork behind the window.
//!
//! Covers are fetched on four worker threads and dropped when not shown for
//! a while. The backdrop is the cover of the song playing, either blurred
//! (a tiny blurred copy stretched over the window) or flowing: the cover is
//! warped by a slowly moving field, blurred and graded, in the spirit of
//! Kawarp, which Liquid Lyrics uses. All of it is computed on the CPU at
//! 112 x 70 pixels and stretched, so it costs almost nothing.
use super::theme::{th, TEAL};
use crate::core;
use egui::{pos2, vec2, Color32, ColorImage, Rect, TextureHandle, TextureId, TextureOptions};
use crate::{audio, model};
use std::collections::{HashMap, VecDeque};
use std::path::PathBuf;
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

/// Small pictures for cards and rows; big ones for headers and Now Playing.
const SMALL: u32 = 220;
const BIG: u32 = 600;

/// A small copy of a cover kept in memory for the flowing background.
pub struct Raw {
    w: usize,
    h: usize,
    px: Vec<[f32; 3]>,
}

enum Img {
    Loading,
    Ready(TextureHandle, Color32, Option<(Arc<Raw>, Color32)>),
    Failed,
}

type Done = (String, Option<(ColorImage, Color32, Option<(Arc<Raw>, Color32)>)>);

/// Pictures waiting to be fetched. Big covers and the backdrop (the song
/// playing) go first; among the small ones the latest asked goes first, so
/// what is on screen now comes before what was scrolled past.
#[derive(Default)]
struct Jobs {
    urgent: VecDeque<String>,
    normal: Vec<String>,
    closed: bool,
}

type Queue = Arc<(Mutex<Jobs>, Condvar)>;

pub struct Images {
    map: HashMap<String, (Img, u64)>,
    jobs: Queue,
    done: Receiver<Done>,
    frame: u64,
}

impl Drop for Images {
    fn drop(&mut self) {
        self.jobs.0.lock().unwrap().closed = true;
        self.jobs.1.notify_all();
    }
}

// ---- Covers kept on disk ------------------------------------------------------

/// Covers are kept on disk between runs, up to this size.
const CACHE_MAX: u64 = 120 << 20;

fn cache_dir() -> PathBuf {
    model::home().join("art")
}

fn cache_file(url: &str) -> PathBuf {
    // FNV-1a: a stable file name for a link.
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for b in url.bytes() {
        h ^= b as u64;
        h = h.wrapping_mul(0x0100_0000_01b3);
    }
    cache_dir().join(format!("{h:016x}"))
}

/// The bytes of the picture at `url`: from disk when fetched before, else
/// from the network (then kept). Only real pictures are kept.
fn bytes(url: &str) -> Option<Vec<u8>> {
    let file = cache_file(url);
    if let Ok(b) = std::fs::read(&file) {
        return Some(b);
    }
    let b = audio::client()
        .get(url)
        .timeout(Duration::from_secs(20))
        .send()
        .ok()
        .filter(|r| r.status().is_success())?
        .bytes()
        .ok()?
        .to_vec();
    image::guess_format(&b).ok()?;
    let _ = std::fs::create_dir_all(cache_dir());
    let tmp = file.with_extension("part");
    if std::fs::write(&tmp, &b).is_ok() {
        let _ = std::fs::rename(&tmp, &file);
    }
    Some(b)
}

/// Fetches a cover ahead of time (the next song's), so it shows at once.
pub fn warm(url: Option<&str>) {
    if let Some(u) = url.filter(|u| u.starts_with("https://") || u.starts_with("http://")) {
        let _ = bytes(u);
    }
}

/// Removes the oldest covers when the folder grows past [`CACHE_MAX`].
pub fn trim_cache() {
    let Ok(dir) = std::fs::read_dir(cache_dir()) else { return };
    let mut files: Vec<(std::time::SystemTime, u64, PathBuf)> = dir
        .flatten()
        .filter_map(|e| {
            let m = e.metadata().ok()?;
            Some((m.modified().ok()?, m.len(), e.path()))
        })
        .collect();
    let mut total: u64 = files.iter().map(|f| f.1).sum();
    if total <= CACHE_MAX {
        return;
    }
    files.sort();
    for (_, len, path) in files {
        if total <= CACHE_MAX * 2 / 3 {
            break;
        }
        if std::fs::remove_file(path).is_ok() {
            total -= len;
        }
    }
}

/// Size of the covers kept on disk, in bytes.
pub fn cache_size() -> u64 {
    std::fs::read_dir(cache_dir())
        .map(|d| d.flatten().filter_map(|e| e.metadata().ok()).map(|m| m.len()).sum())
        .unwrap_or(0)
}

/// Deletes every cover kept on disk.
pub fn clear_cache() {
    let _ = std::fs::remove_dir_all(cache_dir());
}

/// Covers are drawn square. Video thumbnails are wider, often with black
/// bars: the bars are cut off and the middle kept, never stretched.
fn square(i: image::DynamicImage) -> image::DynamicImage {
    let (w, h) = (i.width(), i.height());
    if w == h || w == 0 || h == 0 {
        return i;
    }
    let rgb = i.to_rgb8();
    let dark_row = |y: u32| (0..w).step_by(4).all(|x| rgb.get_pixel(x, y).0.iter().all(|&c| c < 20));
    let (mut top, mut bottom) = (0, h);
    while top < h / 3 && dark_row(top) {
        top += 1;
    }
    while bottom > h * 2 / 3 && dark_row(bottom - 1) {
        bottom -= 1;
    }
    let ih = bottom - top;
    let side = w.min(ih);
    i.crop_imm((w - side) / 2, top + (ih - side) / 2, side, side)
}

fn worker(jobs: Queue, tx: Sender<Done>) {
    loop {
        let key = {
            let mut j = jobs.0.lock().unwrap();
            loop {
                if j.closed {
                    return;
                }
                if let Some(k) = j.urgent.pop_front().or_else(|| j.normal.pop()) {
                    break k;
                }
                j = jobs.1.wait(j).unwrap();
            }
        };
        let (size, url) = if let Some(u) = key.strip_prefix("big|") {
            (BIG, u)
        } else if let Some(u) = key.strip_prefix("blur|") {
            (0, u)
        } else {
            (SMALL, key.as_str())
        };
        let img = bytes(url).and_then(|b| image::load_from_memory(&b).ok()).map(|i| {
            let i = square(i);
            if size == 0 {
                return backdrop_of(&i);
            }
            let i = i.thumbnail(size, size).to_rgba8();
            let tone = tone_of(i.as_raw());
            let dims = [i.width() as usize, i.height() as usize];
            (ColorImage::from_rgba_unmultiplied(dims, i.as_raw()), tone, None)
        });
        if tx.send((key, img)).is_err() {
            return;
        }
        core::poke();
    }
}

impl Images {
    pub fn new() -> Self {
        let (tx, done) = channel();
        let jobs: Queue = Default::default();
        for _ in 0..4 {
            let (jobs, tx) = (jobs.clone(), tx.clone());
            std::thread::spawn(move || worker(jobs, tx));
        }
        std::thread::spawn(trim_cache);
        Images { map: HashMap::new(), jobs, done, frame: 0 }
    }

    fn ask(&self, key: String) {
        let mut j = self.jobs.0.lock().unwrap();
        if key.starts_with("big|") || key.starts_with("blur|") {
            j.urgent.push_back(key);
        } else {
            j.normal.push(key);
        }
        drop(j);
        self.jobs.1.notify_one();
    }

    /// Takes finished pictures and lets go of ones not shown for a while.
    pub fn poll(&mut self, ctx: &egui::Context) {
        self.frame += 1;
        while let Ok((key, img)) = self.done.try_recv() {
            let state = match img {
                Some((i, tone, raw)) => Img::Ready(ctx.load_texture(&key, i, TextureOptions::LINEAR), tone, raw),
                None => Img::Failed,
            };
            let used = self.map.get(&key).map_or(self.frame, |e| e.1);
            self.map.insert(key, (state, used));
        }
        if self.map.len() > 110 {
            let mut old: Vec<(u64, String)> = self
                .map
                .iter()
                .filter(|(_, (s, _))| !matches!(s, Img::Loading))
                .map(|(k, (_, u))| (*u, k.clone()))
                .collect();
            old.sort();
            for (used, key) in old.into_iter().take(self.map.len() - 80) {
                if used + 2 < self.frame {
                    self.map.remove(&key);
                }
            }
        }
    }

    /// The picture at `url` and its lively colour, when loaded.
    pub fn get(&mut self, url: Option<&str>, big: bool) -> Option<(TextureId, Color32)> {
        let url = url.filter(|u| u.starts_with("https://") || u.starts_with("http://"))?;
        let key = if big { format!("big|{url}") } else { url.to_string() };
        self.get_key(key).map(|(t, c, _)| (t, c))
    }

    /// The lively colour of a cover, from whichever copy is loaded.
    pub fn tone(&mut self, url: Option<&str>) -> Option<Color32> {
        let u = url?;
        for key in [format!("big|{u}"), u.to_string()] {
            if let Some((Img::Ready(_, c, _), used)) = self.map.get_mut(&key) {
                *used = self.frame;
                return Some(*c);
            }
        }
        self.get(url, false).map(|t| t.1)
    }

    /// The blurred cover for behind the window, its pixels and average colour.
    pub fn backdrop(&mut self, url: &str) -> Option<(TextureId, Arc<Raw>, Color32)> {
        let (t, _, raw) = self.get_key(format!("blur|{url}"))?;
        let (raw, avg) = raw?;
        Some((t, raw, avg))
    }

    #[allow(clippy::type_complexity)]
    fn get_key(&mut self, key: String) -> Option<(TextureId, Color32, Option<(Arc<Raw>, Color32)>)> {
        let frame = self.frame;
        match self.map.get_mut(&key) {
            Some((Img::Ready(t, tone, raw), used)) => {
                *used = frame;
                Some((t.id(), *tone, raw.clone()))
            }
            Some((_, used)) => {
                *used = frame;
                None
            }
            None => {
                self.ask(key.clone());
                self.map.insert(key, (Img::Loading, frame));
                None
            }
        }
    }
}

/// A lively colour from a picture, like the phone's colour from cover art.
pub fn tone_of(rgba: &[u8]) -> Color32 {
    let (mut r, mut g, mut b, mut n) = (0u64, 0u64, 0u64, 0u64);
    for p in rgba.as_chunks::<4>().0.iter().step_by(7) {
        let (pr, pg, pb) = (p[0] as i32, p[1] as i32, p[2] as i32);
        let max = pr.max(pg).max(pb);
        let min = pr.min(pg).min(pb);
        // Colourful, not too dark or washed out.
        let weight = ((max - min) as u64).pow(2) * (max > 40 && max < 250) as u64;
        r += pr as u64 * weight;
        g += pg as u64 * weight;
        b += pb as u64 * weight;
        n += weight;
    }
    if n == 0 {
        return TEAL;
    }
    Color32::from_rgb((r / n) as u8, (g / n) as u8, (b / n) as u8)
}

/// A tiny blurred, more colourful copy of a cover for the blurred
/// backdrop, and a small sharp one for the flowing backdrop.
fn backdrop_of(i: &image::DynamicImage) -> (ColorImage, Color32, Option<(Arc<Raw>, Color32)>) {
    let small = i.resize_to_fill(36, 36, image::imageops::FilterType::Triangle).to_rgba8();
    let mut out = image::imageops::blur(&small, 3.5);
    let (mut sr, mut sg, mut sb) = (0u32, 0u32, 0u32);
    for px in out.pixels_mut() {
        let [r, g, b, _] = px.0;
        sr += r as u32;
        sg += g as u32;
        sb += b as u32;
        let grey = 0.3 * r as f32 + 0.59 * g as f32 + 0.11 * b as f32;
        let f = |c: u8| (grey + (c as f32 - grey) * 1.6).clamp(0.0, 255.0) as u8;
        px.0 = [f(r), f(g), f(b), 255];
    }
    let n = (out.width() * out.height()).max(1);
    let avg = Color32::from_rgb((sr / n) as u8, (sg / n) as u8, (sb / n) as u8);
    let flow = i.resize_to_fill(48, 48, image::imageops::FilterType::Triangle).to_rgba8();
    let px = flow.pixels().map(|p| [p.0[0] as f32, p.0[1] as f32, p.0[2] as f32]).collect();
    let raw = Arc::new(Raw { w: 48, h: 48, px });
    let dims = [out.width() as usize, out.height() as usize];
    (ColorImage::from_rgba_unmultiplied(dims, out.as_raw()), avg, Some((raw, avg)))
}

// ---- The backdrop ---------------------------------------------------------------

const FW: usize = 112;
const FH: usize = 70;

/// The artwork behind the window: blurred or flowing, fading over in 0.6 s
/// when the song changes.
pub struct Backdrop {
    shown: Option<String>,
    prev: Option<String>,
    since: Instant,
    flow: Option<TextureHandle>,
    /// Time in the flow, advanced only while it moves.
    t: f32,
    last: Instant,
    /// What the flow texture shows: (cover, previous, fade, t, dark).
    drawn: Option<(String, Option<String>, u8, u32, bool)>,
    pub avg: Option<Color32>,
}

impl Backdrop {
    pub fn new() -> Self {
        Backdrop {
            shown: None,
            prev: None,
            since: Instant::now(),
            flow: None,
            t: 0.0,
            last: Instant::now(),
            drawn: None,
            avg: None,
        }
    }

    /// Paints the backdrop over the whole window. `fluid` chooses the
    /// flowing look; `moving` lets it move (Now Playing while playing).
    pub fn paint(&mut self, ctx: &egui::Context, images: &mut Images, art: Option<&str>, fluid: bool, moving: bool) {
        let t = th();
        let screen = ctx.content_rect();
        let p = ctx.layer_painter(egui::LayerId::background());
        p.rect_filled(screen, 0.0, t.window);
        let want = art.filter(|u| u.starts_with("http")).map(String::from);
        if let Some(u) = &want {
            if self.shown.as_ref() != Some(u) && images.backdrop(u).is_some() {
                self.prev = self.shown.replace(u.clone());
                self.since = Instant::now();
            }
        }
        if want.is_none() && self.shown.is_some() {
            self.prev = self.shown.take();
            self.since = Instant::now();
        }
        let k = (self.since.elapsed().as_secs_f32() / 0.6).min(1.0);
        let k = k * k * (3.0 - 2.0 * k);
        if k < 1.0 {
            ctx.request_repaint_after(Duration::from_millis(16));
        }
        let cur = self.shown.clone().and_then(|u| images.backdrop(&u));
        let old = if k < 1.0 { self.prev.clone().and_then(|u| images.backdrop(&u)) } else { None };
        self.avg = match (&cur, &old) {
            (Some(c), Some(o)) => Some(super::theme::mix(o.2, c.2, k)),
            (Some(c), None) => Some(c.2),
            (None, Some(o)) => Some(o.2),
            _ => None,
        };

        if fluid && (cur.is_some() || old.is_some()) {
            // Move at about 20 frames a second while allowed.
            if moving && t.motion {
                let dt = self.last.elapsed().as_secs_f32().min(0.2);
                self.t += dt;
                ctx.request_repaint_after(Duration::from_millis(50));
            }
            self.last = Instant::now();
            let key = (
                self.shown.clone().unwrap_or_default(),
                self.prev.clone().filter(|_| k < 1.0),
                (k * 40.0) as u8,
                (self.t * 20.0) as u32,
                t.dark,
            );
            if self.drawn.as_ref() != Some(&key) || self.flow.is_none() {
                let img = render_flow(cur.as_ref().map(|c| &*c.1), old.as_ref().map(|o| &*o.1), k, self.t, t.dark);
                match &mut self.flow {
                    Some(h) => h.set(img, TextureOptions::LINEAR),
                    None => self.flow = Some(ctx.load_texture("flow", img, TextureOptions::LINEAR)),
                }
                self.drawn = Some(key);
            }
            if let Some(h) = &self.flow {
                let uv = Rect::from_min_max(pos2(0.0, 0.0), pos2(1.0, 1.0));
                p.image(h.id(), screen, uv, Color32::WHITE);
            }
            // A light scrim: the flow is already darkened.
            p.rect_filled(screen, 0.0, super::theme::fade(t.scrim, 0.35));
            return;
        }
        self.flow = None;
        self.drawn = None;
        // Blurred: fill the window, cut to its shape and zoomed in a little.
        let a = screen.width() / screen.height().max(1.0);
        let (uw, uh) = if a > 1.0 { (1.0, 1.0 / a) } else { (a, 1.0) };
        let uv = Rect::from_center_size(pos2(0.5, 0.5), vec2(uw, uh) / 1.3);
        if let Some(o) = old {
            p.image(o.0, screen, uv, Color32::WHITE);
        }
        if let Some(c) = cur {
            p.image(c.0, screen, uv, Color32::from_white_alpha((k * 255.0) as u8));
        }
        p.rect_filled(screen, 0.0, t.scrim);
    }
}

/// One frame of the flowing cover: `cur` warped by a field that moves with
/// `t`, mixed over `old` by `k`, blurred and graded.
fn render_flow(cur: Option<&Raw>, old: Option<&Raw>, k: f32, t: f32, dark: bool) -> ColorImage {
    let mut buf = vec![[0f32; 3]; FW * FH];
    let aspect = FW as f32 / FH as f32;
    for y in 0..FH {
        for x in 0..FW {
            let u = (x as f32 / (FW - 1) as f32 - 0.5) * aspect;
            let v = y as f32 / (FH - 1) as f32 - 0.5;
            // Slow rotation and two octaves of warp.
            let (s, c) = (t * 0.045).sin_cos();
            let (ru, rv) = (u * c - v * s, u * s + v * c);
            let wu = ru + 0.22 * (2.1 * rv + t * 0.33).sin() + 0.09 * (4.3 * rv - t * 0.21 + 1.7).sin();
            let wv = rv + 0.22 * (1.9 * ru - t * 0.29 + 0.6).sin() + 0.09 * (3.7 * ru + t * 0.25).sin();
            let (su, sv) = (wu * 0.62 + 0.5, wv * 0.62 + 0.5);
            let mut px = match cur {
                Some(r) => sample(r, su, sv),
                None => [0.0; 3],
            };
            if let (Some(o), true) = (old, k < 1.0) {
                let q = sample(o, su, sv);
                let kk = if cur.is_some() { k } else { 0.0 };
                for i in 0..3 {
                    px[i] = q[i] + (px[i] - q[i]) * kk;
                }
            }
            buf[y * FW + x] = px;
        }
    }
    blur(&mut buf);
    blur(&mut buf);
    let pixels = buf
        .iter()
        .map(|p| {
            let grey = 0.3 * p[0] + 0.59 * p[1] + 0.11 * p[2];
            let sat = |c: f32| grey + (c - grey) * 1.5;
            let grade = |c: f32| {
                let c = sat(c).clamp(0.0, 255.0);
                if dark {
                    c * 0.62
                } else {
                    c * 0.55 + 255.0 * 0.45
                }
            };
            Color32::from_rgb(grade(p[0]) as u8, grade(p[1]) as u8, grade(p[2]) as u8)
        })
        .collect();
    ColorImage::new([FW, FH], pixels)
}

/// Bilinear sample, mirrored at the edges.
fn sample(r: &Raw, u: f32, v: f32) -> [f32; 3] {
    let mirror = |x: f32| {
        let m = x.rem_euclid(2.0);
        if m > 1.0 { 2.0 - m } else { m }
    };
    let fx = mirror(u) * (r.w - 1) as f32;
    let fy = mirror(v) * (r.h - 1) as f32;
    let (x0, y0) = (fx as usize, fy as usize);
    let (x1, y1) = ((x0 + 1).min(r.w - 1), (y0 + 1).min(r.h - 1));
    let (ax, ay) = (fx - x0 as f32, fy - y0 as f32);
    let p = |x: usize, y: usize| r.px[y * r.w + x];
    let (a, b, c, d) = (p(x0, y0), p(x1, y0), p(x0, y1), p(x1, y1));
    let mut out = [0.0; 3];
    for i in 0..3 {
        let top = a[i] + (b[i] - a[i]) * ax;
        let bot = c[i] + (d[i] - c[i]) * ax;
        out[i] = top + (bot - top) * ay;
    }
    out
}

/// A 5 x 5 box blur, in two passes.
fn blur(buf: &mut [[f32; 3]]) {
    let mut tmp = vec![[0f32; 3]; buf.len()];
    for y in 0..FH {
        for x in 0..FW {
            let mut s = [0f32; 3];
            for dx in -2i32..=2 {
                let xx = (x as i32 + dx).clamp(0, FW as i32 - 1) as usize;
                let p = buf[y * FW + xx];
                s[0] += p[0];
                s[1] += p[1];
                s[2] += p[2];
            }
            tmp[y * FW + x] = s.map(|v| v / 5.0);
        }
    }
    for y in 0..FH {
        for x in 0..FW {
            let mut s = [0f32; 3];
            for dy in -2i32..=2 {
                let yy = (y as i32 + dy).clamp(0, FH as i32 - 1) as usize;
                let p = tmp[yy * FW + x];
                s[0] += p[0];
                s[1] += p[1];
                s[2] += p[2];
            }
            buf[y * FW + x] = s.map(|v| v / 5.0);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn video_thumbnails_are_cropped_square_not_stretched() {
        // 480 x 360 with black bars above and below a 480 x 270 picture.
        let mut img = image::RgbImage::new(480, 360);
        for (_, y, px) in img.enumerate_pixels_mut() {
            *px = if (45..315).contains(&y) { image::Rgb([200, 60, 40]) } else { image::Rgb([0, 0, 0]) };
        }
        let out = super::square(image::DynamicImage::ImageRgb8(img));
        assert_eq!((out.width(), out.height()), (270, 270));
        // No bar is left in the picture.
        let rgb = out.to_rgb8();
        assert_eq!(rgb.get_pixel(135, 0).0, [200, 60, 40]);
        assert_eq!(rgb.get_pixel(135, 269).0, [200, 60, 40]);
        // Square covers are untouched.
        let sq = super::square(image::DynamicImage::new_rgb8(300, 300));
        assert_eq!((sq.width(), sq.height()), (300, 300));
    }

    #[test]
    fn flow_frame_is_cheap_and_moves() {
        let px = (0..48 * 48).map(|i| [(i % 48) as f32 * 5.0, (i / 48) as f32 * 5.0, 90.0]).collect();
        let raw = Raw { w: 48, h: 48, px };
        let start = Instant::now();
        let a = render_flow(Some(&raw), None, 1.0, 0.0, true);
        let b = render_flow(Some(&raw), None, 1.0, 3.0, true);
        assert!(start.elapsed() < Duration::from_millis(200));
        assert_eq!(a.size(), [FW, FH]);
        assert_ne!(a.pixels(), b.pixels());
    }
}
