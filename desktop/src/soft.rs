//! Draws egui's triangles on the CPU, so no graphics driver is ever loaded.
//!
//! An OpenGL window costs 110 to 180 MB on a PC with an NVIDIA driver, and
//! most of it stays after the window closes. Drawing on the CPU keeps LOOP
//! small. To stay fast at full screen:
//!
//! * rectangles, text and pictures (egui draws them all as axis-aligned
//!   quads) are filled row by row, without per-pixel triangle tests;
//! * other triangles are walked one row span at a time;
//! * the screen is cut into bands painted on several cores at once.
use egui::epaint::{ClippedPrimitive, Color32, ImageData, Primitive, TextureId, Vertex};
use egui::TexturesDelta;
use std::collections::HashMap;

/// A texture as premultiplied RGBA bytes.
pub struct Tex {
    w: usize,
    h: usize,
    px: Vec<[u8; 4]>,
}

impl Tex {
    #[inline]
    fn at(&self, x: usize, y: usize) -> [u8; 4] {
        self.px[y.min(self.h - 1) * self.w + x.min(self.w - 1)]
    }

    /// Bilinear sample at normalised coordinates; 0..=255 per channel.
    /// Fixed-point weights (0..=256) keep it in integer arithmetic.
    #[inline]
    fn sample(&self, u: f32, v: f32) -> [f32; 4] {
        let x = ((u * self.w as f32 - 0.5) * 256.0).max(0.0) as u32;
        let y = ((v * self.h as f32 - 0.5) * 256.0).max(0.0) as u32;
        let (x0, y0) = ((x >> 8) as usize, (y >> 8) as usize);
        let (fx, fy) = (x & 255, y & 255);
        let (x1, y1) = ((x0 + 1).min(self.w - 1), (y0 + 1).min(self.h - 1));
        let (x0, y0) = (x0.min(self.w - 1), y0.min(self.h - 1));
        let (a, b) = (self.px[y0 * self.w + x0], self.px[y0 * self.w + x1]);
        let (c, d) = (self.px[y1 * self.w + x0], self.px[y1 * self.w + x1]);
        let mut out = [0.0; 4];
        for i in 0..4 {
            let top = a[i] as u32 * (256 - fx) + b[i] as u32 * fx;
            let bottom = c[i] as u32 * (256 - fx) + d[i] as u32 * fx;
            out[i] = ((top * (256 - fy) + bottom * fy) >> 16) as f32;
        }
        out
    }
}

pub type Textures = HashMap<TextureId, Tex>;

/// Applies new and changed textures (fonts, cover art).
pub fn update(textures: &mut Textures, delta: &TexturesDelta) {
    for (id, d) in delta.set.iter().flat_map(|(id, list)| list.iter().map(move |d| (id, d))) {
        let ImageData::Color(img) = &d.image;
        let [w, h] = img.resolution();
        let px: Vec<[u8; 4]> = img.pixels().iter().map(|c| c.to_array()).collect();
        match d.pos {
            None => {
                textures.insert(*id, Tex { w, h, px });
            }
            Some([x, y]) => {
                if let Some(t) = textures.get_mut(id) {
                    for row in 0..h {
                        let dst = (y + row) * t.w + x;
                        if y + row < t.h && x + w <= t.w {
                            t.px[dst..dst + w].copy_from_slice(&px[row * w..row * w + w]);
                        }
                    }
                }
            }
        }
    }
}

pub fn free(textures: &mut Textures, delta: &TexturesDelta) {
    for id in &delta.free {
        textures.remove(id);
    }
}

/// Keeps the last frame and repaints only what changed since.
#[derive(Default)]
pub struct Frame {
    w: usize,
    h: usize,
    px: Vec<u32>,
    last: HashMap<u64, u32>,
    last_boxes: Vec<(u64, [usize; 4])>,
}

impl Frame {
    /// Paints the frame and returns the region that changed (x0, y0, x1, y1),
    /// or None when nothing did.
    #[allow(clippy::too_many_arguments)]
    pub fn paint(
        &mut self,
        w: usize,
        h: usize,
        bg: Color32,
        prims: &[ClippedPrimitive],
        tex: &Textures,
        ppp: f32,
        everything: bool,
    ) -> Option<[usize; 4]> {
        let boxes: Vec<(u64, [usize; 4])> = prims.iter().map(|p| (key(p), bounds(p, ppp, w, h))).collect();
        let full = everything || self.w != w || self.h != h;
        let damage = if full {
            self.w = w;
            self.h = h;
            self.px = vec![0; w * h];
            Some([0, 0, w, h])
        } else {
            let mut now: HashMap<u64, u32> = HashMap::new();
            for (k, _) in &boxes {
                *now.entry(*k).or_default() += 1;
            }
            let mut d: Option<[usize; 4]> = None;
            let mut grow = |b: [usize; 4]| {
                if b[0] < b[2] && b[1] < b[3] {
                    d = Some(match d {
                        None => b,
                        Some(o) => [o[0].min(b[0]), o[1].min(b[1]), o[2].max(b[2]), o[3].max(b[3])],
                    });
                }
            };
            for (k, b) in &boxes {
                if self.last.get(k).copied().unwrap_or(0) < now[k] {
                    grow(*b);
                }
            }
            for (k, b) in &self.last_boxes {
                if now.get(k).copied().unwrap_or(0) < self.last[k] {
                    grow(*b);
                }
            }
            // Same pieces in another order still changes what is on top.
            if d.is_none() && boxes.iter().map(|b| b.0).ne(self.last_boxes.iter().map(|b| b.0)) {
                d = Some([0, 0, w, h]);
            }
            d
        };
        self.last = HashMap::new();
        for (k, _) in &boxes {
            *self.last.entry(*k).or_default() += 1;
        }
        self.last_boxes = boxes;
        let d = damage?;
        paint_region(&mut self.px, w, h, d, bg, prims, tex, ppp);
        Some(d)
    }

    pub fn pixels(&self) -> &[u32] {
        &self.px
    }
}

/// A fingerprint of a primitive: what it draws and where.
fn key(p: &ClippedPrimitive) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    let mut mix = |v: u64| {
        h = (h ^ v).wrapping_mul(0x0100_0000_01b3).rotate_left(29);
    };
    let c = p.clip_rect;
    for f in [c.min.x, c.min.y, c.max.x, c.max.y] {
        mix(f.to_bits() as u64);
    }
    if let Primitive::Mesh(m) = &p.primitive {
        mix(match m.texture_id {
            TextureId::Managed(i) => i,
            TextureId::User(i) => i ^ (1 << 63),
        });
        for i in m.indices.chunks(2) {
            mix(i[0] as u64 | (i.get(1).copied().unwrap_or(0) as u64) << 32);
        }
        for v in &m.vertices {
            mix(v.pos.x.to_bits() as u64 | (v.pos.y.to_bits() as u64) << 32);
            mix(v.uv.x.to_bits() as u64 | (v.uv.y.to_bits() as u64) << 32);
            mix(u32::from_ne_bytes(v.color.to_array()) as u64);
        }
    }
    h
}

/// The pixels a primitive can touch.
fn bounds(p: &ClippedPrimitive, ppp: f32, w: usize, h: usize) -> [usize; 4] {
    let Primitive::Mesh(m) = &p.primitive else {
        return [0; 4];
    };
    let r = m.calc_bounds().intersect(p.clip_rect);
    if !r.is_positive() {
        return [0; 4];
    }
    let lo = |v: f32, max: usize| ((v * ppp).floor() - 1.0).clamp(0.0, max as f32) as usize;
    let hi = |v: f32, max: usize| ((v * ppp).ceil() + 1.0).clamp(0.0, max as f32) as usize;
    [lo(r.min.x, w), lo(r.min.y, h), hi(r.max.x, w), hi(r.max.y, h)]
}

/// A horizontal strip of the screen owned by one thread.
struct Band<'a> {
    px: &'a mut [u32],
    w: usize,
    /// First and one-past-last screen row of the strip.
    y0: usize,
    y1: usize,
}

impl Band<'_> {
    #[inline]
    fn row(&mut self, y: usize) -> &mut [u32] {
        let start = (y - self.y0) * self.w;
        &mut self.px[start..start + self.w]
    }
}

/// Paints `prims` into `buf` (0x00RRGGBB, `w` × `h` pixels).
#[cfg(test)]
pub fn paint(
    buf: &mut [u32],
    w: usize,
    h: usize,
    bg: Color32,
    prims: &[ClippedPrimitive],
    tex: &Textures,
    ppp: f32,
) {
    paint_region(buf, w, h, [0, 0, w, h], bg, prims, tex, ppp);
}

/// Paints only the pixels in `r` (x0, y0, x1, y1); the rest of `buf` is kept.
#[allow(clippy::too_many_arguments)]
pub fn paint_region(
    buf: &mut [u32],
    w: usize,
    h: usize,
    r: [usize; 4],
    bg: Color32,
    prims: &[ClippedPrimitive],
    tex: &Textures,
    ppp: f32,
) {
    let r = [r[0].min(w), r[1].min(h), r[2].min(w), r[3].min(h)];
    if r[0] >= r[2] || r[1] >= r[3] {
        return;
    }
    let fill = (bg.r() as u32) << 16 | (bg.g() as u32) << 8 | bg.b() as u32;
    let threads = std::thread::available_parallelism().map_or(1, |n| n.get()).clamp(1, 8);
    let rows = r[3] - r[1];
    // Small areas are not worth the threads.
    let bands = if (r[2] - r[0]) * rows < 200_000 { 1 } else { threads };
    let band_h = rows.div_ceil(bands).max(1);
    let work = |px: &mut [u32], y0: usize| {
        let y1 = y0 + px.len() / w;
        let mut band = Band { px, w, y0, y1 };
        for y in y0..y1 {
            band.row(y)[r[0]..r[2]].fill(fill);
        }
        for p in prims {
            paint_one(&mut band, p, tex, ppp, [r[0], r[2]]);
        }
    };
    let buf = &mut buf[r[1] * w..r[3] * w];
    if bands == 1 {
        work(buf, r[1]);
        return;
    }
    std::thread::scope(|s| {
        for (i, chunk) in buf.chunks_mut(w * band_h).enumerate() {
            s.spawn(move || work(chunk, r[1] + i * band_h));
        }
    });
}

fn paint_one(band: &mut Band, p: &ClippedPrimitive, tex: &Textures, ppp: f32, xs: [usize; 2]) {
    let Primitive::Mesh(mesh) = &p.primitive else {
        return;
    };
    let Some(t) = tex.get(&mesh.texture_id) else {
        return;
    };
    let c = p.clip_rect;
    let px = |v: f32, max: usize| ((v * ppp).round().max(0.0) as usize).min(max);
    let clip = [
        px(c.min.x, band.w).max(xs[0]),
        px(c.min.y, band.y1).max(band.y0),
        px(c.max.x, band.w).min(xs[1]),
        px(c.max.y, band.y1).max(band.y0),
    ];
    if clip[0] >= clip[2] || clip[1] >= clip[3] {
        return;
    }
    let idx = &mesh.indices;
    let v = &mesh.vertices;
    let mut i = 0;
    while i + 3 <= idx.len() {
        // egui's quads: (a, b, c), (c, b, d) with a..d at the corners.
        if i + 6 <= idx.len() {
            let q = &idx[i..i + 6];
            if q[3] == q[2] && q[4] == q[1] {
                let (a, b, cc, d) = (
                    &v[q[0] as usize],
                    &v[q[1] as usize],
                    &v[q[2] as usize],
                    &v[q[5] as usize],
                );
                if quad(band, clip, [a, b, cc, d], t, ppp) {
                    i += 6;
                    continue;
                }
            }
        }
        let tri = [
            &v[idx[i] as usize],
            &v[idx[i + 1] as usize],
            &v[idx[i + 2] as usize],
        ];
        triangle(band, clip, tri, t, ppp);
        i += 3;
    }
}

// ---- Blending ----------------------------------------------------------------

/// `src` (premultiplied, 0..=255) over the pixel `d`.
#[inline]
fn over(d: u32, s: [u32; 4]) -> u32 {
    let keep = 255 - s[3];
    let ch = |shift: u32, sv: u32| {
        let dv = d >> shift & 255;
        (sv + (dv * keep + 127) / 255).min(255)
    };
    ch(16, s[0]) << 16 | ch(8, s[1]) << 8 | ch(0, s[2])
}

#[inline]
fn over_f(d: u32, s: [f32; 4]) -> u32 {
    over(d, s.map(|x| (x + 0.5).clamp(0.0, 255.0) as u32))
}

#[inline]
fn modulate(c: [f32; 4], t: [f32; 4]) -> [f32; 4] {
    [
        c[0] * t[0] / 255.0,
        c[1] * t[1] / 255.0,
        c[2] * t[2] / 255.0,
        c[3] * t[3] / 255.0,
    ]
}

fn rgba(c: Color32) -> [f32; 4] {
    let [r, g, b, a] = c.to_array();
    [r as f32, g as f32, b as f32, a as f32]
}

// ---- Rectangles ----------------------------------------------------------------

/// Fills an axis-aligned quad row by row. False when it is not one.
fn quad(band: &mut Band, clip: [usize; 4], q: [&Vertex; 4], t: &Tex, ppp: f32) -> bool {
    let [a, b, c, d] = q;
    let aligned = a.pos.y == b.pos.y
        && c.pos.y == d.pos.y
        && a.pos.x == c.pos.x
        && b.pos.x == d.pos.x
        && a.uv.y == b.uv.y
        && c.uv.y == d.uv.y
        && a.uv.x == c.uv.x
        && b.uv.x == d.uv.x
        && a.color == b.color
        && a.color == c.color
        && a.color == d.color;
    if !aligned {
        return false;
    }
    let (mut x0, mut x1) = (a.pos.x * ppp, b.pos.x * ppp);
    let (mut y0, mut y1) = (a.pos.y * ppp, c.pos.y * ppp);
    let (mut u0, mut u1, mut v0, mut v1) = (a.uv.x, b.uv.x, a.uv.y, c.uv.y);
    if x1 < x0 {
        std::mem::swap(&mut x0, &mut x1);
        std::mem::swap(&mut u0, &mut u1);
    }
    if y1 < y0 {
        std::mem::swap(&mut y0, &mut y1);
        std::mem::swap(&mut v0, &mut v1);
    }
    if x1 - x0 <= 0.0 || y1 - y0 <= 0.0 {
        return true;
    }
    // Pixels whose centres are inside [x0, x1) × [y0, y1).
    let first = |v: f32| (v - 0.5).ceil().max(0.0) as usize;
    let px0 = first(x0).max(clip[0]);
    let px1 = first(x1).min(clip[2]);
    let py0 = first(y0).max(clip[1]);
    let py1 = first(y1).min(clip[3]);
    if px0 >= px1 || py0 >= py1 {
        return true;
    }
    let col = rgba(a.color);
    if u0 == u1 && v0 == v1 {
        // A solid colour: one texel for the whole rectangle.
        let s = modulate(col, t.sample(u0, v0)).map(|x| (x + 0.5).clamp(0.0, 255.0) as u32);
        if s[3] == 0 && s[0] == 0 && s[1] == 0 && s[2] == 0 {
            return true;
        }
        let solid = (s[3] == 255).then_some(s[0] << 16 | s[1] << 8 | s[2]);
        for y in py0..py1 {
            let row = &mut band.row(y)[px0..px1];
            match solid {
                Some(p) => row.fill(p),
                None => row.iter_mut().for_each(|d| *d = over(*d, s)),
            }
        }
        return true;
    }
    let du = (u1 - u0) / (x1 - x0);
    let dv = (v1 - v0) / (y1 - y0);
    // Text is drawn one texel per pixel: read texels directly.
    let exact = ((du * t.w as f32) - 1.0).abs() < 0.01 && ((dv * t.h as f32) - 1.0).abs() < 0.01;
    let white = col == [255.0; 4];
    for y in py0..py1 {
        let v = v0 + (y as f32 + 0.5 - y0) * dv;
        let row = band.row(y);
        for (x, d) in row.iter_mut().enumerate().take(px1).skip(px0) {
            let u = u0 + (x as f32 + 0.5 - x0) * du;
            let texel = if exact {
                let p = t.at((u * t.w as f32) as usize, (v * t.h as f32) as usize);
                [p[0] as f32, p[1] as f32, p[2] as f32, p[3] as f32]
            } else {
                t.sample(u, v)
            };
            let s = if white { texel } else { modulate(col, texel) };
            if s[3] <= 0.0 && s[0] <= 0.0 && s[1] <= 0.0 && s[2] <= 0.0 {
                continue;
            }
            *d = over_f(*d, s);
        }
    }
    true
}

// ---- Other triangles ---------------------------------------------------------

#[inline]
fn edge(a: [f32; 2], b: [f32; 2], p: [f32; 2]) -> f32 {
    (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])
}

/// Which of two triangles sharing an edge owns the pixels exactly on it,
/// so a shared edge is never blended twice or left empty.
#[inline]
fn owns(a: [f32; 2], b: [f32; 2]) -> bool {
    let (dx, dy) = (b[0] - a[0], b[1] - a[1]);
    dy > 0.0 || (dy == 0.0 && dx > 0.0)
}

fn triangle(band: &mut Band, clip: [usize; 4], v: [&Vertex; 3], t: &Tex, ppp: f32) {
    let mut p = v.map(|v| [v.pos.x * ppp, v.pos.y * ppp]);
    let mut v = v;
    let mut area = edge(p[0], p[1], p[2]);
    if area == 0.0 || !area.is_finite() {
        return;
    }
    // One winding for every triangle, so ownership of shared edges agrees.
    if area < 0.0 {
        p.swap(1, 2);
        v.swap(1, 2);
        area = -area;
    }
    let ys = p.map(|q| q[1]);
    let min_y = ys.iter().copied().fold(f32::MAX, f32::min).floor().max(clip[1] as f32) as usize;
    let max_y = ys.iter().copied().fold(f32::MIN, f32::max).ceil().min(clip[3] as f32) as usize;
    if min_y >= max_y {
        return;
    }
    let col = v.map(|v| rgba(v.color));
    let uv = v.map(|v| [v.uv.x, v.uv.y]);
    let flat_uv = uv[0] == uv[1] && uv[1] == uv[2];
    let flat_col = v[0].color == v[1].color && v[1].color == v[2].color;
    // Solid shapes (most of the screen): one colour, worked out once.
    let solid = (flat_uv && flat_col).then(|| {
        modulate(col[0], t.sample(uv[0][0], uv[0][1])).map(|x| (x + 0.5).clamp(0.0, 255.0) as u32)
    });
    if solid.is_some_and(|s| s == [0; 4]) {
        return;
    }
    let opaque = solid.filter(|s| s[3] == 255).map(|s| s[0] << 16 | s[1] << 8 | s[2]);
    let edges = [(p[1], p[2]), (p[2], p[0]), (p[0], p[1])];
    let own = edges.map(|(a, b)| owns(a, b));
    // e_i(x, y) = k_i·x + m_i(y); slope along a row.
    let k = edges.map(|(a, b)| -(b[1] - a[1]));
    let inv = 1.0 / area;
    for y in min_y..max_y {
        let py = y as f32 + 0.5;
        let m = edges.map(|(a, b)| (b[0] - a[0]) * (py - a[1]) + (b[1] - a[1]) * a[0]);
        // Where this row is inside all three edges.
        let (mut lo, mut hi) = (clip[0] as f32, clip[2] as f32);
        let mut empty = false;
        for i in 0..3 {
            if k[i] > 0.0 {
                lo = lo.max(-m[i] / k[i]);
            } else if k[i] < 0.0 {
                hi = hi.min(-m[i] / k[i]);
            } else if m[i] < 0.0 {
                empty = true;
            }
        }
        if empty || lo > hi {
            continue;
        }
        let first = (lo - 0.51).ceil().max(clip[0] as f32) as usize;
        let last = ((hi - 0.49).floor() + 1.0).min(clip[2] as f32).max(0.0) as usize;
        if first >= last {
            continue;
        }
        // Pixels well inside need no test; only the ends are checked exactly.
        let in0 = ((lo - 0.49).ceil().max(first as f32) as usize).min(last);
        let in1 = (((hi - 0.51).floor() + 1.0).max(in0 as f32) as usize).min(last).max(in0);
        let row = band.row(y);
        let test = |x: usize| {
            let q = [x as f32 + 0.5, py];
            (0..3).all(|i| {
                let e = k[i] * q[0] + m[i];
                e > 0.0 || (e == 0.0 && own[i])
            })
        };
        if let Some(p) = opaque {
            row[in0..in1].fill(p);
            for x in (first..in0).chain(in1..last) {
                if test(x) {
                    row[x] = p;
                }
            }
            continue;
        }
        if let Some(s) = solid {
            row[in0..in1].iter_mut().for_each(|d| *d = over(*d, s));
            for x in (first..in0).chain(in1..last) {
                if test(x) {
                    row[x] = over(row[x], s);
                }
            }
            continue;
        }
        for (x, d) in row.iter_mut().enumerate().take(last).skip(first) {
            if (x < in0 || x >= in1) && !test(x) {
                continue;
            }
            let cx = x as f32 + 0.5;
            let b = [
                (k[0] * cx + m[0]) * inv,
                (k[1] * cx + m[1]) * inv,
                (k[2] * cx + m[2]) * inv,
            ];
            let c = if flat_col {
                col[0]
            } else {
                let mut c = [0.0; 4];
                for (i, ci) in c.iter_mut().enumerate() {
                    *ci = col[0][i] * b[0] + col[1][i] * b[1] + col[2][i] * b[2];
                }
                c
            };
            let tx = if flat_uv {
                t.sample(uv[0][0], uv[0][1])
            } else {
                let u = uv[0][0] * b[0] + uv[1][0] * b[1] + uv[2][0] * b[2];
                let vv = uv[0][1] * b[0] + uv[1][1] * b[1] + uv[2][1] * b[2];
                t.sample(u, vv)
            };
            let s = modulate(c, tx);
            if s[3] > 0.0 || s[0] > 0.0 || s[1] > 0.0 || s[2] > 0.0 {
                *d = over_f(*d, s);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use egui::epaint::Mesh;
    use egui::{pos2, Rect};

    fn white() -> Textures {
        let mut t = Textures::new();
        t.insert(
            TextureId::Managed(0),
            Tex {
                w: 1,
                h: 1,
                px: vec![[255; 4]],
            },
        );
        t
    }

    fn rect(color: Color32, r: Rect) -> ClippedPrimitive {
        let mut m = Mesh::with_texture(TextureId::Managed(0));
        m.add_colored_rect(r, color);
        ClippedPrimitive {
            clip_rect: Rect::EVERYTHING,
            primitive: Primitive::Mesh(m),
        }
    }

    #[test]
    fn fills_rects_exactly_once() {
        let (w, h) = (16, 16);
        let mut buf = vec![0; w * h];
        // Half-transparent white: a pixel blended twice would be brighter.
        let half = Color32::from_white_alpha(128);
        let prims = [rect(
            half,
            Rect::from_min_max(pos2(2.0, 2.0), pos2(14.0, 14.0)),
        )];
        paint(&mut buf, w, h, Color32::BLACK, &prims, &white(), 1.0);
        let inside: Vec<u32> = (2..14)
            .flat_map(|y| (2..14).map(move |x| (x, y)))
            .map(|(x, y)| buf[y * w + x])
            .collect();
        assert!(inside.iter().all(|&p| p == inside[0]), "uneven fill");
        assert_eq!(inside[0] >> 16, 128);
        assert_eq!(buf[0], 0);
        assert_eq!(buf[w + 1], 0);
        assert_eq!(buf[14 * w + 14], 0);
    }

    #[test]
    fn respects_clip_and_scale() {
        let (w, h) = (20, 20);
        let mut buf = vec![0; w * h];
        let mut p = rect(
            Color32::RED,
            Rect::from_min_max(pos2(0.0, 0.0), pos2(10.0, 10.0)),
        );
        p.clip_rect = Rect::from_min_max(pos2(0.0, 0.0), pos2(5.0, 10.0));
        paint(&mut buf, w, h, Color32::BLACK, &[p], &white(), 2.0);
        assert_eq!(buf[9 * w + 9], 0xff0000);
        assert_eq!(buf[9 * w + 10], 0);
        assert_eq!(buf[19 * w + 9], 0xff0000);
    }
}

#[cfg(test)]
mod bench {
    use super::*;
    use egui::{vec2, Color32, CornerRadius, RichText};

    /// A screen as busy as the player's home page, at 1920 × 1080.
    pub fn scene() -> (Vec<ClippedPrimitive>, Textures, f32) {
        let ctx = egui::Context::default();
        let mut textures = Textures::new();
        let raw = |_: &egui::Context| egui::RawInput {
            screen_rect: Some(egui::Rect::from_min_size(egui::Pos2::ZERO, vec2(1920.0, 1080.0))),
            ..Default::default()
        };
        let mut img = None;
        let mut frame = |ctx: &egui::Context| {
            let r = raw(ctx);
            ctx.run_ui(r, |ui| {
                let tex = img.get_or_insert_with(|| {
                    let px: Vec<u8> = (0..300 * 300).flat_map(|i| [(i % 255) as u8, 90, 160, 255]).collect();
                    ui.ctx().load_texture(
                        "art",
                        egui::ColorImage::from_rgba_unmultiplied([300, 300], &px),
                        Default::default(),
                    )
                });
                egui::CentralPanel::default().show(ui, |ui| {
                    for row in 0..4 {
                        ui.label(RichText::new(format!("Shelf {row}")).size(24.0));
                        ui.horizontal(|ui| {
                            for i in 0..10 {
                                ui.vertical(|ui| {
                                    ui.add(
                                        egui::Image::new((tex.id(), vec2(160.0, 160.0)))
                                            .corner_radius(CornerRadius::same(8)),
                                    );
                                    ui.label(format!("Song title {i}"));
                                    ui.label(RichText::new("Artist name, another").color(Color32::GRAY));
                                });
                            }
                        });
                    }
                    for _ in 0..3 {
                        ui.add(egui::Button::new("A button").corner_radius(CornerRadius::same(12)));
                    }
                });
            })
        };
        // The first pass builds the font atlas.
        let first = frame(&ctx);
        update(&mut textures, &first.textures_delta);
        let out = frame(&ctx);
        update(&mut textures, &out.textures_delta);
        (ctx.tessellate(out.shapes, out.pixels_per_point), textures, out.pixels_per_point)
    }

    #[test]
    #[ignore = "timing; run with --ignored --nocapture in release"]
    fn paint_1080p() {
        let (prims, tex, ppp) = scene();
        let (w, h) = (1920, 1080);
        let mut buf = vec![0u32; w * h];
        paint(&mut buf, w, h, Color32::BLACK, &prims, &tex, ppp);
        let t = std::time::Instant::now();
        for _ in 0..10 {
            paint(&mut buf, w, h, Color32::BLACK, &prims, &tex, ppp);
        }
        println!("1080p frame: {:?} ({} primitives)", t.elapsed() / 10, prims.len());
    }
}
