//! The LOOP wordmark, the phone's own: the handwritten "l∞p" read from the
//! phone app's `lib/ui/logo_path.dart` (made from Great Vibes, SIL Open
//! Font License), so both apps show the same artwork. It is filled on the
//! CPU at the exact pixel size it is shown at and kept as a white mask that
//! is tinted when drawn.
use egui::{Color32, ColorImage, Context, TextureHandle, TextureOptions};

const SOURCE: &str = include_str!("../../../lib/ui/logo_path.dart");

/// Width over height of the wordmark's box.
pub fn aspect() -> f32 {
    SOURCE
        .split("logoAspect = ")
        .nth(1)
        .and_then(|r| r.split(';').next())
        .and_then(|v| v.trim().parse().ok())
        .unwrap_or(1.34368)
}

/// The glyphs as closed polygons in units of the box height.
fn polygons() -> Vec<Vec<(f32, f32)>> {
    let mut out = vec![];
    let body = SOURCE.split("logoGlyphs").nth(1).unwrap_or("");
    for line in body.lines().map(str::trim).filter(|l| l.starts_with("['")) {
        let toks: Vec<&str> = line.trim_start_matches('[').trim_end_matches("],").trim_end_matches(']').split(',').map(|t| t.trim().trim_matches('\'')).collect();
        let num = |i: usize| toks.get(i).and_then(|t| t.parse::<f32>().ok()).unwrap_or(0.0);
        let mut cur: Vec<(f32, f32)> = vec![];
        let mut p = (0.0, 0.0);
        let mut i = 0;
        while i < toks.len() {
            match toks[i] {
                "M" => {
                    if cur.len() > 2 {
                        out.push(std::mem::take(&mut cur));
                    }
                    cur.clear();
                    p = (num(i + 1), num(i + 2));
                    cur.push(p);
                    i += 3;
                }
                "L" => {
                    p = (num(i + 1), num(i + 2));
                    cur.push(p);
                    i += 3;
                }
                "Q" => {
                    let (c, e) = ((num(i + 1), num(i + 2)), (num(i + 3), num(i + 4)));
                    for k in 1..=8 {
                        let t = k as f32 / 8.0;
                        let u = 1.0 - t;
                        cur.push((u * u * p.0 + 2.0 * u * t * c.0 + t * t * e.0, u * u * p.1 + 2.0 * u * t * c.1 + t * t * e.1));
                    }
                    p = e;
                    i += 5;
                }
                "C" => {
                    let (c1, c2, e) = ((num(i + 1), num(i + 2)), (num(i + 3), num(i + 4)), (num(i + 5), num(i + 6)));
                    for k in 1..=10 {
                        let t = k as f32 / 10.0;
                        let u = 1.0 - t;
                        let w = [u * u * u, 3.0 * u * u * t, 3.0 * u * t * t, t * t * t];
                        cur.push((w[0] * p.0 + w[1] * c1.0 + w[2] * c2.0 + w[3] * e.0, w[0] * p.1 + w[1] * c1.1 + w[2] * c2.1 + w[3] * e.1));
                    }
                    p = e;
                    i += 7;
                }
                "Z" => {
                    if cur.len() > 2 {
                        out.push(std::mem::take(&mut cur));
                    }
                    i += 1;
                }
                _ => i += 1,
            }
        }
        if cur.len() > 2 {
            out.push(cur);
        }
    }
    out
}

/// Coverage (0..=255) of the wordmark at `height` pixels, even-odd filled
/// with 4×4 samples a pixel.
pub fn mask(height: usize) -> (usize, usize, Vec<u8>) {
    let polys = polygons();
    let w = (height as f32 * aspect()).ceil() as usize + 1;
    let h = height;
    let mut cover = vec![0u16; w * h];
    let n = 4;
    let s = height as f32;
    let edges: Vec<((f32, f32), (f32, f32))> = polys
        .iter()
        .flat_map(|p| (0..p.len()).map(move |i| (p[i], p[(i + 1) % p.len()])))
        .map(|(a, b)| ((a.0 * s, a.1 * s), (b.0 * s, b.1 * s)))
        .collect();
    let mut xs: Vec<f32> = vec![];
    for row in 0..h * n {
        let y = (row as f32 + 0.5) / n as f32;
        xs.clear();
        for (a, b) in &edges {
            if (a.1 <= y) != (b.1 <= y) {
                xs.push(a.0 + (y - a.1) / (b.1 - a.1) * (b.0 - a.0));
            }
        }
        xs.sort_by(|a, b| a.total_cmp(b));
        let py = row / n;
        for pair in xs.chunks(2) {
            let [x0, x1] = [pair[0], *pair.get(1).unwrap_or(&pair[0])];
            for sx in ((x0 * n as f32).ceil().max(0.0) as usize)..((x1 * n as f32).ceil().max(0.0) as usize).min(w * n) {
                cover[py * w + sx / n] += 1;
            }
        }
    }
    let full = (n * n) as u16;
    (w, h, cover.into_iter().map(|c| (c.min(full) as u32 * 255 / full as u32) as u8).collect())
}

/// The wordmark as a texture, white on transparent; cached by size.
pub struct Wordmark {
    tex: Option<(usize, TextureHandle)>,
}

impl Wordmark {
    pub fn new() -> Self {
        Wordmark { tex: None }
    }

    /// The texture for `height` points on this screen.
    pub fn texture(&mut self, ctx: &Context, height: f32) -> &TextureHandle {
        let px = (height * ctx.pixels_per_point()).round().max(8.0) as usize;
        if self.tex.as_ref().is_none_or(|t| t.0 != px) {
            let (w, h, m) = mask(px);
            let pixels: Vec<Color32> = m.iter().map(|a| Color32::from_white_alpha(*a)).collect();
            let img = ColorImage::new([w, h], pixels);
            self.tex = Some((px, ctx.load_texture("wordmark", img, TextureOptions::LINEAR)));
        }
        &self.tex.as_ref().unwrap().1
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_phone_wordmark() {
        let polys = polygons();
        // "l", the infinity and "p", with their holes.
        assert!(polys.len() >= 3, "{}", polys.len());
        let (w, h, m) = mask(40);
        assert_eq!(h, 40);
        assert!(w > 50);
        let ink = m.iter().filter(|a| **a > 128).count() as f32 / m.len() as f32;
        assert!(ink > 0.05 && ink < 0.4, "{ink}");
    }
}
