//! LOOP's icons: the Lucide set (ISC licence, `icons/LICENSE`), read from
//! its SVG files once and drawn as 2-unit strokes on a 24-unit grid, the
//! way Lucide is meant to look. Every icon in the app comes from here, so
//! they share one stroke, one corner style and one size grid.
//!
//! Only what Lucide uses is read: `path` (all commands, arcs included),
//! `circle`, `rect` (rounded) and `line`.
use egui::epaint::{Mesh, PathShape, PathStroke};
use egui::{pos2, Color32, Painter, Pos2, Rect, Shape};
use std::sync::OnceLock;

/// One stroke of an icon, in Lucide's 24-unit grid.
struct Stroke {
    pts: Vec<Pos2>,
    closed: bool,
    /// Triangles that fill it, for closed strokes (filled icons).
    tris: Vec<u32>,
}

macro_rules! icons {
    ($($name:ident = $file:literal),* $(,)?) => {
        /// The icons LOOP uses.
        #[derive(Clone, Copy, PartialEq, Eq, Debug, Hash)]
        pub enum Icon { $($name),* }
        const SOURCES: &[&str] = &[$(include_str!(concat!("icons/", $file, ".svg"))),*];
        impl Icon {
            fn index(self) -> usize { self as usize }
        }
    };
}

icons! {
    Home = "house",
    Search = "search",
    Library = "library",
    Heart = "heart",
    Play = "play",
    Pause = "pause",
    Previous = "skip-back",
    Next = "skip-forward",
    Shuffle = "shuffle",
    Lyrics = "mic-vocal",
    Queue = "list-music",
    Devices = "monitor-speaker",
    Volume = "volume-2",
    Mute = "volume-x",
    Settings = "settings",
    Back = "chevron-left",
    Forward = "chevron-right",
    Phone = "smartphone",
    Computer = "monitor",
    Note = "music",
    Bars = "audio-lines",
    Minimize = "minus",
    Maximize = "square",
    Restore = "copy",
    Close = "x",
    ChevronDown = "chevron-down",
    Fullscreen = "maximize",
    ExitFullscreen = "minimize",
    Expand = "chevron-up",
    Sparkle = "sparkles",
    Clock = "clock",
    Chart = "trending-up",
    Translate = "languages",
    Disc = "disc-3",
    Plug = "plug",
    Palette = "palette",
    Download = "download",
    Gauge = "gauge",
    Info = "info",
    PlayCircle = "circle-play",
}

fn all() -> &'static Vec<Vec<Stroke>> {
    static ALL: OnceLock<Vec<Vec<Stroke>>> = OnceLock::new();
    ALL.get_or_init(|| SOURCES.iter().map(|s| parse(s)).collect())
}

/// Draws `icon` to fit `rect` in colour `c`; `fill` fills its closed
/// shapes too (a liked heart, the play and skip buttons).
pub fn draw(p: &Painter, icon: Icon, rect: Rect, c: Color32, fill: bool) {
    let side = rect.width().min(rect.height());
    let k = side / 24.0;
    let o = rect.center() - egui::vec2(12.0 * k, 12.0 * k);
    let at = |q: Pos2| pos2(o.x + q.x * k, o.y + q.y * k);
    // Lucide's 2 units, never thinner than a pixel.
    let width = (2.0 * k).max(1.0);
    let stroke = PathStroke::new(width, c);
    for s in &all()[icon.index()] {
        let pts: Vec<Pos2> = s.pts.iter().map(|q| at(*q)).collect();
        if fill && s.closed && !s.tris.is_empty() {
            let mut mesh = Mesh::default();
            for q in &pts {
                mesh.colored_vertex(*q, c);
            }
            mesh.indices = s.tris.clone();
            p.add(Shape::mesh(mesh));
        }
        if s.closed {
            p.add(PathShape::closed_line(pts, stroke.clone()));
        } else {
            // Round ends, as Lucide's stroke-linecap.
            if width > 1.2 {
                p.circle_filled(pts[0], width / 2.0, c);
                p.circle_filled(*pts.last().unwrap(), width / 2.0, c);
            }
            p.add(PathShape::line(pts, stroke.clone()));
        }
    }
}

// ---- Reading the SVG ------------------------------------------------------------------

fn parse(svg: &str) -> Vec<Stroke> {
    let mut out = vec![];
    let mut rest = svg;
    while let Some(i) = rest.find('<') {
        rest = &rest[i + 1..];
        let end = rest.find('>').unwrap_or(rest.len());
        let tag = &rest[..end];
        let name = tag.split_whitespace().next().unwrap_or("");
        let num = |a: &str| attr(tag, a).and_then(|v| v.parse::<f32>().ok()).unwrap_or(0.0);
        match name {
            "path" => {
                if let Some(d) = attr(tag, "d") {
                    for (pts, closed) in path(d) {
                        push(&mut out, pts, closed);
                    }
                }
            }
            "circle" => {
                let (cx, cy, r) = (num("cx"), num("cy"), num("r"));
                let n = ((r * 6.0) as usize).clamp(12, 40);
                let pts = (0..n).map(|i| {
                    let a = i as f32 / n as f32 * std::f32::consts::TAU;
                    pos2(cx + r * a.cos(), cy + r * a.sin())
                });
                push(&mut out, pts.collect(), true);
            }
            "rect" => {
                let (x, y, w, h) = (num("x"), num("y"), num("width"), num("height"));
                let rx = attr(tag, "rx").or(attr(tag, "ry")).and_then(|v| v.parse::<f32>().ok()).unwrap_or(0.0).min(w / 2.0).min(h / 2.0);
                push(&mut out, round_rect(x, y, w, h, rx), true);
            }
            "line" => push(&mut out, vec![pos2(num("x1"), num("y1")), pos2(num("x2"), num("y2"))], false),
            _ => {}
        }
        rest = &rest[end..];
    }
    out
}

fn attr<'a>(tag: &'a str, name: &str) -> Option<&'a str> {
    let mut from = 0;
    while let Some(i) = tag[from..].find(name) {
        let at = from + i;
        let before_ok = at == 0 || tag.as_bytes()[at - 1].is_ascii_whitespace();
        let after = &tag[at + name.len()..];
        if before_ok {
            if let Some(v) = after.strip_prefix("=\"") {
                return v.split('"').next();
            }
        }
        from = at + name.len();
    }
    None
}

fn push(out: &mut Vec<Stroke>, mut pts: Vec<Pos2>, closed: bool) {
    pts.dedup_by(|a, b| a.distance(*b) < 0.01);
    if closed && pts.len() > 2 && pts[0].distance(*pts.last().unwrap()) < 0.01 {
        pts.pop();
    }
    if pts.len() < 2 {
        return;
    }
    let tris = if closed { triangulate(&pts) } else { vec![] };
    out.push(Stroke { pts, closed, tris });
}

fn round_rect(x: f32, y: f32, w: f32, h: f32, r: f32) -> Vec<Pos2> {
    if r <= 0.0 {
        return vec![pos2(x, y), pos2(x + w, y), pos2(x + w, y + h), pos2(x, y + h)];
    }
    let mut pts = vec![];
    let corners = [(x + w - r, y + r, -90.0f32), (x + w - r, y + h - r, 0.0), (x + r, y + h - r, 90.0), (x + r, y + r, 180.0)];
    for (cx, cy, start) in corners {
        for i in 0..=6 {
            let a = (start + 90.0 * i as f32 / 6.0).to_radians();
            pts.push(pos2(cx + r * a.cos(), cy + r * a.sin()));
        }
    }
    pts
}

/// The sub-paths of SVG path data, flattened.
fn path(d: &str) -> Vec<(Vec<Pos2>, bool)> {
    let mut lex = Lex { s: d.as_bytes(), i: 0 };
    let mut subs = vec![];
    let mut cur: Vec<Pos2> = vec![];
    let (mut p, mut start) = (pos2(0.0, 0.0), pos2(0.0, 0.0));
    // The last control point, for S and T.
    let mut last_c: Option<Pos2> = None;
    let mut last_q: Option<Pos2> = None;
    let mut cmd = b'M';
    loop {
        lex.space();
        let Some(&ch) = lex.s.get(lex.i) else { break };
        if ch.is_ascii_alphabetic() {
            cmd = ch;
            lex.i += 1;
        } else if cmd == b'M' {
            cmd = b'L';
        } else if cmd == b'm' {
            cmd = b'l';
        }
        let rel = cmd.is_ascii_lowercase();
        let base = if rel { p } else { pos2(0.0, 0.0) };
        let pt = |lex: &mut Lex| -> Option<Pos2> { Some(pos2(base.x + lex.num()?, base.y + lex.num()?)) };
        let (mut nc, mut nq) = (None, None);
        match cmd.to_ascii_uppercase() {
            b'M' => {
                let Some(q) = pt(&mut lex) else { break };
                if cur.len() > 1 {
                    let c = std::mem::take(&mut cur);
                    let closed = ends_meet(&c);
                    subs.push((c, closed));
                }
                cur = vec![q];
                p = q;
                start = q;
            }
            b'L' => {
                let Some(q) = pt(&mut lex) else { break };
                cur.push(q);
                p = q;
            }
            b'H' => {
                let Some(x) = lex.num() else { break };
                p = pos2(if rel { p.x + x } else { x }, p.y);
                cur.push(p);
            }
            b'V' => {
                let Some(y) = lex.num() else { break };
                p = pos2(p.x, if rel { p.y + y } else { y });
                cur.push(p);
            }
            b'C' | b'S' => {
                let c1 = if cmd.eq_ignore_ascii_case(&b'C') {
                    let Some(c) = pt(&mut lex) else { break };
                    c
                } else {
                    last_c.map_or(p, |c| pos2(2.0 * p.x - c.x, 2.0 * p.y - c.y))
                };
                let (Some(c2), Some(e)) = (pt(&mut lex), pt(&mut lex)) else { break };
                for i in 1..=10 {
                    let t = i as f32 / 10.0;
                    let u = 1.0 - t;
                    let w = [u * u * u, 3.0 * u * u * t, 3.0 * u * t * t, t * t * t];
                    cur.push(pos2(w[0] * p.x + w[1] * c1.x + w[2] * c2.x + w[3] * e.x, w[0] * p.y + w[1] * c1.y + w[2] * c2.y + w[3] * e.y));
                }
                nc = Some(c2);
                p = e;
            }
            b'Q' | b'T' => {
                let c = if cmd.eq_ignore_ascii_case(&b'Q') {
                    let Some(c) = pt(&mut lex) else { break };
                    c
                } else {
                    last_q.map_or(p, |c| pos2(2.0 * p.x - c.x, 2.0 * p.y - c.y))
                };
                let Some(e) = pt(&mut lex) else { break };
                for i in 1..=8 {
                    let t = i as f32 / 8.0;
                    let u = 1.0 - t;
                    cur.push(pos2(u * u * p.x + 2.0 * u * t * c.x + t * t * e.x, u * u * p.y + 2.0 * u * t * c.y + t * t * e.y));
                }
                nq = Some(c);
                p = e;
            }
            b'A' => {
                let (Some(rx), Some(ry), Some(rot), Some(large), Some(sweep)) = (lex.num(), lex.num(), lex.num(), lex.flag(), lex.flag()) else { break };
                let Some(e) = pt(&mut lex) else { break };
                arc(&mut cur, p, rx, ry, rot, large, sweep, e);
                p = e;
            }
            b'Z' => {
                if cur.len() > 1 {
                    subs.push((std::mem::take(&mut cur), true));
                }
                p = start;
                cur = vec![p];
            }
            _ => break,
        }
        last_c = nc;
        last_q = nq;
    }
    if cur.len() > 1 {
        let closed = ends_meet(&cur);
        subs.push((cur, closed));
    }
    subs
}

/// A path that ends where it began is a closed shape.
fn ends_meet(pts: &[Pos2]) -> bool {
    pts.len() > 3 && pts[0].distance(*pts.last().unwrap()) < 0.05
}

struct Lex<'a> {
    s: &'a [u8],
    i: usize,
}

impl Lex<'_> {
    fn space(&mut self) {
        while self.s.get(self.i).is_some_and(|c| c.is_ascii_whitespace() || *c == b',') {
            self.i += 1;
        }
    }
    fn num(&mut self) -> Option<f32> {
        self.space();
        let st = self.i;
        let mut dot = false;
        if matches!(self.s.get(self.i), Some(b'-' | b'+')) {
            self.i += 1;
        }
        while let Some(&c) = self.s.get(self.i) {
            if c.is_ascii_digit() {
                self.i += 1;
            } else if c == b'.' && !dot {
                dot = true;
                self.i += 1;
            } else if (c == b'e' || c == b'E') && self.i > st {
                self.i += 1;
                if matches!(self.s.get(self.i), Some(b'-' | b'+')) {
                    self.i += 1;
                }
            } else {
                break;
            }
        }
        std::str::from_utf8(&self.s[st..self.i]).ok()?.parse().ok()
    }
    /// An arc flag: one character, which may touch the next number.
    fn flag(&mut self) -> Option<bool> {
        self.space();
        let c = *self.s.get(self.i)?;
        self.i += 1;
        match c {
            b'0' => Some(false),
            b'1' => Some(true),
            _ => None,
        }
    }
}

/// An SVG elliptical arc from `p` to `e`, flattened onto `out`.
#[allow(clippy::too_many_arguments)]
fn arc(out: &mut Vec<Pos2>, p: Pos2, rx: f32, ry: f32, rot: f32, large: bool, sweep: bool, e: Pos2) {
    let (mut rx, mut ry) = (rx.abs(), ry.abs());
    if rx < 1e-6 || ry < 1e-6 || p.distance(e) < 1e-6 {
        out.push(e);
        return;
    }
    let phi = rot.to_radians();
    let (sin, cos) = phi.sin_cos();
    let dx = (p.x - e.x) / 2.0;
    let dy = (p.y - e.y) / 2.0;
    let x1 = cos * dx + sin * dy;
    let y1 = -sin * dx + cos * dy;
    let l = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry);
    if l > 1.0 {
        rx *= l.sqrt();
        ry *= l.sqrt();
    }
    let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1;
    let den = rx * rx * y1 * y1 + ry * ry * x1 * x1;
    let mut co = (num / den).max(0.0).sqrt();
    if large == sweep {
        co = -co;
    }
    let cx1 = co * rx * y1 / ry;
    let cy1 = -co * ry * x1 / rx;
    let cx = cos * cx1 - sin * cy1 + (p.x + e.x) / 2.0;
    let cy = sin * cx1 + cos * cy1 + (p.y + e.y) / 2.0;
    let ang = |ux: f32, uy: f32, vx: f32, vy: f32| (ux * vy - uy * vx).atan2(ux * vx + uy * vy);
    let t1 = ang(1.0, 0.0, (x1 - cx1) / rx, (y1 - cy1) / ry);
    let mut dt = ang((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry);
    if !sweep && dt > 0.0 {
        dt -= std::f32::consts::TAU;
    } else if sweep && dt < 0.0 {
        dt += std::f32::consts::TAU;
    }
    let n = ((dt.abs() / 0.2).ceil() as usize).clamp(2, 48);
    for i in 1..=n {
        let t = t1 + dt * i as f32 / n as f32;
        let (s, c) = t.sin_cos();
        out.push(pos2(cos * rx * c - sin * ry * s + cx, sin * rx * c + cos * ry * s + cy));
    }
}

/// Ear clipping: triangles filling a simple polygon.
fn triangulate(pts: &[Pos2]) -> Vec<u32> {
    let n = pts.len();
    if n < 3 {
        return vec![];
    }
    let area: f32 = (0..n).map(|i| {
        let (a, b) = (pts[i], pts[(i + 1) % n]);
        a.x * b.y - b.x * a.y
    }).sum();
    let ccw = area > 0.0;
    let mut idx: Vec<usize> = (0..n).collect();
    let mut tris = vec![];
    let cross = |a: Pos2, b: Pos2, c: Pos2| (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
    let mut guard = 0;
    while idx.len() > 3 && guard < n * n {
        guard += 1;
        let m = idx.len();
        let mut cut = None;
        for k in 0..m {
            let (ia, ib, ic) = (idx[(k + m - 1) % m], idx[k], idx[(k + 1) % m]);
            let (a, b, c) = (pts[ia], pts[ib], pts[ic]);
            let cr = cross(a, b, c);
            if (cr > 0.0) != ccw || cr.abs() < 1e-7 {
                continue;
            }
            let inside = idx.iter().any(|&j| {
                if j == ia || j == ib || j == ic {
                    return false;
                }
                let q = pts[j];
                let (d1, d2, d3) = (cross(a, b, q), cross(b, c, q), cross(c, a, q));
                if ccw { d1 >= 0.0 && d2 >= 0.0 && d3 >= 0.0 } else { d1 <= 0.0 && d2 <= 0.0 && d3 <= 0.0 }
            });
            if !inside {
                tris.extend([ia as u32, ib as u32, ic as u32]);
                cut = Some(k);
                break;
            }
        }
        match cut {
            Some(k) => {
                idx.remove(k);
            }
            None => {
                // Not simple after all: drop a point and go on.
                idx.remove(0);
            }
        }
    }
    if idx.len() == 3 {
        tris.extend([idx[0] as u32, idx[1] as u32, idx[2] as u32]);
    }
    tris
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_icon_reads() {
        for (i, s) in SOURCES.iter().enumerate() {
            let strokes = parse(s);
            assert!(!strokes.is_empty(), "icon {i} is empty");
            for st in &strokes {
                for q in &st.pts {
                    assert!(q.x > -1.0 && q.x < 25.0 && q.y > -1.0 && q.y < 25.0, "icon {i} leaves the grid: {q:?}");
                }
            }
        }
    }

    #[test]
    fn filled_shapes_have_triangles() {
        for icon in [Icon::Heart, Icon::Play, Icon::Pause, Icon::Previous, Icon::Next] {
            let s = &all()[icon.index()];
            assert!(s.iter().any(|x| x.closed && !x.tris.is_empty()), "{icon:?}");
        }
        // A heart's fill covers about its area: triangles sum to the polygon.
        let heart = &all()[Icon::Heart.index()][0];
        let tri_area: f32 = heart.tris.chunks(3).map(|t| {
            let (a, b, c) = (heart.pts[t[0] as usize], heart.pts[t[1] as usize], heart.pts[t[2] as usize]);
            ((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)).abs() / 2.0
        }).sum();
        assert!(tri_area > 200.0 && tri_area < 400.0, "{tri_area}");
    }
}
