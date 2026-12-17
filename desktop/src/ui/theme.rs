//! LOOP's liquid-glass design system: colours, materials and the accent.
//!
//! The materials follow the look of LiquidMusic (translucent surfaces over a
//! blurred cover, a hairline edge, a light rim) and are drawn in our own code.
//! Surfaces thicken over bright or busy covers until secondary text reads at
//! 4.5:1, and the accent taken from the cover is lightened (or darkened)
//! until it reads at 4.5:1 on them, so no cover can make text unreadable.
use crate::model::Look;
use egui::{pos2, vec2, Color32, CornerRadius, Painter, Rect, Stroke, StrokeKind};
use std::cell::Cell;
use std::time::Instant;

/// LOOP's own teal, from the phone app: the accent when nothing plays.
pub const TEAL: Color32 = Color32::from_rgb(0x4f, 0xc3, 0xb0);

#[derive(Clone, Copy, PartialEq)]
pub enum Glass {
    Frosted,
    Liquid,
    Clear,
}

/// Every colour a frame draws with, worked out once per frame.
#[derive(Clone, Copy)]
pub struct Theme {
    pub dark: bool,
    /// Under the backdrop.
    pub window: Color32,
    pub text: Color32,
    pub text2: Color32,
    pub text3: Color32,
    pub sep: Color32,
    pub fill: Color32,
    pub fill2: Color32,
    /// Over the artwork backdrop, so panels have something even to sit on.
    pub scrim: Color32,
    /// The big content panel, side panels and the player.
    pub content: Color32,
    pub glass: Color32,
    /// Menus and pop-overs: thicker, they sit over anything.
    pub thin: Color32,
    pub edge: Color32,
    pub rim: Color32,
    pub shadow: Color32,
    pub accent: Color32,
    pub on_accent: Color32,
    pub kind: Glass,
    /// Windows' "Transparency effects" is off, or glass is turned off.
    pub solid: bool,
    /// Animations allowed (Windows' "Animation effects" and LOOP's setting).
    pub motion: bool,
}

thread_local! {
    static THEME: Cell<Theme> = Cell::new(Theme::build(&Look::default(), &System::default(), None, TEAL));
}

/// The theme of this frame.
pub fn th() -> Theme {
    THEME.with(|t| t.get())
}

pub fn set(t: Theme) {
    THEME.with(|c| c.set(t));
}

fn rgba(r: u8, g: u8, b: u8, a: f32) -> Color32 {
    Color32::from_rgba_unmultiplied(r, g, b, (a * 255.0).round() as u8)
}

/// A material: its colour and the opacity the design starts from.
#[derive(Clone, Copy)]
struct Surface {
    rgb: [u8; 3],
    alpha: f32,
}

fn materials(dark: bool, kind: Glass) -> (Surface, Surface, Surface) {
    let s = |rgb: [u8; 3], alpha: f32| Surface { rgb, alpha };
    match (dark, kind) {
        (true, Glass::Frosted) => (s([22, 22, 24], 0.62), s([30, 30, 32], 0.55), s([44, 44, 48], 0.84)),
        (true, Glass::Liquid) => (s([20, 20, 23], 0.42), s([28, 28, 31], 0.36), s([40, 40, 44], 0.74)),
        (true, Glass::Clear) => (s([8, 8, 10], 0.14), s([8, 8, 10], 0.12), s([36, 36, 40], 0.66)),
        (false, Glass::Frosted) => (s([255, 255, 255], 0.68), s([250, 250, 252], 0.6), s([252, 252, 254], 0.88)),
        (false, Glass::Liquid) => (s([255, 255, 255], 0.48), s([250, 250, 252], 0.42), s([252, 252, 254], 0.8)),
        (false, Glass::Clear) => (s([255, 255, 255], 0.16), s([255, 255, 255], 0.14), s([250, 250, 252], 0.74)),
    }
}

/// What Windows says about the look.
#[derive(Clone, Copy)]
pub struct System {
    pub light: bool,
    pub transparency: bool,
    pub animations: bool,
}

impl Default for System {
    fn default() -> Self {
        System { light: false, transparency: true, animations: true }
    }
}

impl Theme {
    /// The theme for `look`, over a backdrop of colour `art` (the average
    /// of the blurred cover), with `tone` (the cover's lively colour) as
    /// the accent to adjust.
    pub fn build(look: &Look, sys: &System, art: Option<Color32>, tone: Color32) -> Theme {
        let dark = match look.mode.as_str() {
            "light" => false,
            "auto" => !sys.light,
            _ => true,
        };
        let kind = match look.glass.as_str() {
            "frosted" => Glass::Frosted,
            "clear" => Glass::Clear,
            _ => Glass::Liquid,
        };
        let solid = !sys.transparency;
        let motion = match look.motion.as_str() {
            "full" => true,
            "reduced" => false,
            _ => sys.animations,
        };
        let (label2, scrim) = if dark {
            ((235, 235, 245, 0.6), (0, 0, 0, 0.45))
        } else {
            ((60, 60, 67, 0.6), (255, 255, 255, 0.5))
        };
        let window = if dark { [12, 12, 14] } else { [242, 242, 247] };
        let art_rgb = art.map_or(window, |c| [c.r(), c.g(), c.b()]);
        let backdrop = over([scrim.0, scrim.1, scrim.2], scrim.3, art_rgb);
        let label2_rgb = [label2.0, label2.1, label2.2];
        let (content, glass, thin) = materials(dark, kind);
        // Thicker until secondary text reads at 4.5:1 on the cover behind.
        let adapt = |s: Surface| -> ([u8; 3], f32, [u8; 3]) {
            if solid {
                return (s.rgb, 1.0, s.rgb);
            }
            let mut a = s.alpha;
            loop {
                let eff = over(s.rgb, a, backdrop);
                let text = over(label2_rgb, label2.3, eff);
                if contrast(text, eff) >= 4.5 || a >= 0.94 {
                    return (s.rgb, a, eff);
                }
                a = (a + 0.02).min(0.94);
            }
        };
        let (c_rgb, c_a, c_eff) = adapt(content);
        let (g_rgb, g_a, g_eff) = adapt(glass);
        let (t_rgb, t_a, _) = adapt(thin);
        let worst = if dark {
            if luminance(c_eff) >= luminance(g_eff) { c_eff } else { g_eff }
        } else if luminance(c_eff) <= luminance(g_eff) {
            c_eff
        } else {
            g_eff
        };
        // Checked against the surface under a hover too, which is a little
        // lighter (dark) or darker (light) than the panel itself.
        let hover = |c: [u8; 3]| {
            let to = if dark { 255.0 } else { 0.0 };
            c.map(|x| (x as f32 + (to - x as f32) * 0.12).round() as u8)
        };
        let accent = readable([tone.r(), tone.g(), tone.b()], hover(worst), 4.5);
        let on_accent = if contrast(accent, [255, 255, 255]) >= 3.0 { Color32::WHITE } else { Color32::BLACK };
        let col = |c: [u8; 3]| Color32::from_rgb(c[0], c[1], c[2]);
        let (text, text2, text3, sep, fill, fill2, edge, rim, shadow) = if dark {
            (
                Color32::from_rgb(0xf5, 0xf6, 0xfa),
                rgba(235, 235, 245, 0.62),
                rgba(235, 235, 245, 0.34),
                rgba(84, 84, 88, 0.55),
                rgba(120, 120, 128, 0.18),
                rgba(120, 120, 128, 0.30),
                rgba(255, 255, 255, if kind == Glass::Liquid { 0.12 } else { 0.08 }),
                rgba(255, 255, 255, if kind == Glass::Liquid { 0.26 } else { 0.16 }),
                rgba(0, 0, 0, 0.38),
            )
        } else {
            (
                Color32::from_rgb(0x0a, 0x0a, 0x0c),
                rgba(60, 60, 67, 0.66),
                rgba(60, 60, 67, 0.36),
                rgba(60, 60, 67, 0.22),
                rgba(120, 120, 128, 0.10),
                rgba(120, 120, 128, 0.18),
                rgba(0, 0, 0, 0.07),
                rgba(255, 255, 255, 0.85),
                rgba(0, 0, 0, 0.14),
            )
        };
        Theme {
            dark,
            window: col(window),
            text,
            text2,
            text3,
            sep,
            fill,
            fill2,
            scrim: rgba(scrim.0, scrim.1, scrim.2, if solid { 0.0 } else { scrim.3 }),
            content: rgba(c_rgb[0], c_rgb[1], c_rgb[2], c_a),
            glass: rgba(g_rgb[0], g_rgb[1], g_rgb[2], g_a),
            thin: rgba(t_rgb[0], t_rgb[1], t_rgb[2], t_a),
            edge,
            rim,
            shadow,
            accent: col(accent),
            on_accent,
            kind,
            solid,
            motion,
        }
    }

    /// The accent, lighter: for hovered accent buttons.
    pub fn accent_hot(&self) -> Color32 {
        mix(self.accent, Color32::WHITE, 0.12)
    }

    /// The accent as a soft fill behind selected things.
    pub fn accent_soft(&self, k: f32) -> Color32 {
        let a = self.accent;
        Color32::from_rgba_unmultiplied(a.r(), a.g(), a.b(), (k * 255.0) as u8)
    }
}

// ---- Colour arithmetic ----------------------------------------------------------

fn over(top: [u8; 3], alpha: f32, bottom: [u8; 3]) -> [u8; 3] {
    let m = |t: u8, b: u8| (t as f32 * alpha + b as f32 * (1.0 - alpha)).round() as u8;
    [m(top[0], bottom[0]), m(top[1], bottom[1]), m(top[2], bottom[2])]
}

fn luminance(c: [u8; 3]) -> f32 {
    let lin = |v: u8| {
        let c = v as f32 / 255.0;
        if c <= 0.04045 { c / 12.92 } else { ((c + 0.055) / 1.055).powf(2.4) }
    };
    0.2126 * lin(c[0]) + 0.7152 * lin(c[1]) + 0.0722 * lin(c[2])
}

pub fn contrast(a: [u8; 3], b: [u8; 3]) -> f32 {
    let (x, y) = (luminance(a), luminance(b));
    (x.max(y) + 0.05) / (x.min(y) + 0.05)
}

fn rgb_to_hsl(c: [u8; 3]) -> (f32, f32, f32) {
    let [r, g, b] = c.map(|v| v as f32 / 255.0);
    let max = r.max(g).max(b);
    let min = r.min(g).min(b);
    let l = (max + min) / 2.0;
    if max == min {
        return (0.0, 0.0, l);
    }
    let d = max - min;
    let s = if l > 0.5 { d / (2.0 - max - min) } else { d / (max + min) };
    let h = if max == r {
        (g - b) / d + if g < b { 6.0 } else { 0.0 }
    } else if max == g {
        (b - r) / d + 2.0
    } else {
        (r - g) / d + 4.0
    };
    (h * 60.0, s, l)
}

fn hsl_to_rgb(h: f32, s: f32, l: f32) -> [u8; 3] {
    let c = (1.0 - (2.0 * l - 1.0).abs()) * s;
    let hp = h.rem_euclid(360.0) / 60.0;
    let x = c * (1.0 - (hp % 2.0 - 1.0).abs());
    let (r, g, b) = match hp as u32 {
        0 => (c, x, 0.0),
        1 => (x, c, 0.0),
        2 => (0.0, c, x),
        3 => (0.0, x, c),
        4 => (x, 0.0, c),
        _ => (c, 0.0, x),
    };
    let m = l - c / 2.0;
    [r, g, b].map(|v| ((v + m) * 255.0).round().clamp(0.0, 255.0) as u8)
}

/// `c`, lighter or darker until it reads at `min` on `bg`; dull colours get
/// a little more colour so the accent never looks grey.
fn readable(c: [u8; 3], bg: [u8; 3], min: f32) -> [u8; 3] {
    let lighten = luminance(bg) < 0.5;
    let (h, s, mut l) = rgb_to_hsl(c);
    let s = if s > 0.08 { (s * 1.15 + 0.05).min(1.0) } else { s };
    let mut out = hsl_to_rgb(h, s, l);
    for _ in 0..40 {
        if contrast(out, bg) >= min {
            break;
        }
        l = (l + if lighten { 0.025 } else { -0.025 }).clamp(0.0, 1.0);
        out = hsl_to_rgb(h, s, l);
    }
    out
}

pub fn mix(a: Color32, b: Color32, t: f32) -> Color32 {
    let m = |x: u8, y: u8| (x as f32 + (y as f32 - x as f32) * t).round() as u8;
    Color32::from_rgba_premultiplied(m(a.r(), b.r()), m(a.g(), b.g()), m(a.b(), b.b()), m(a.a(), b.a()))
}

/// A colour at a fraction of its opacity.
pub fn fade(c: Color32, k: f32) -> Color32 {
    c.gamma_multiply(k.clamp(0.0, 1.0))
}

/// The accent glides to a new cover's colour instead of jumping.
pub struct Glide {
    from: Color32,
    to: Color32,
    since: Instant,
}

impl Glide {
    pub fn new(c: Color32) -> Self {
        Glide { from: c, to: c, since: Instant::now() }
    }

    /// The colour now, heading for `target`; true while still moving.
    pub fn step(&mut self, target: Color32, secs: f32) -> (Color32, bool) {
        if target != self.to {
            self.from = self.now(secs);
            self.to = target;
            self.since = Instant::now();
        }
        let t = (self.since.elapsed().as_secs_f32() / secs).min(1.0);
        (self.now(secs), t < 1.0)
    }

    fn now(&self, secs: f32) -> Color32 {
        let t = (self.since.elapsed().as_secs_f32() / secs).min(1.0);
        mix(self.from, self.to, t * t * (3.0 - 2.0 * t))
    }
}

// ---- Windows settings --------------------------------------------------------------

pub fn read_system() -> System {
    use windows_sys::Win32::System::Registry::{RegGetValueW, HKEY_CURRENT_USER, RRF_RT_REG_DWORD};
    use windows_sys::Win32::UI::WindowsAndMessaging::{SystemParametersInfoW, SPI_GETCLIENTAREAANIMATION};
    let dword = |path: &str, name: &str| -> Option<u32> {
        let wide = |s: &str| s.encode_utf16().chain(Some(0)).collect::<Vec<u16>>();
        let (p, n) = (wide(path), wide(name));
        let mut v: u32 = 0;
        let mut size = 4u32;
        // SAFETY: the buffers outlive the call and `size` is the size of `v`.
        let r = unsafe {
            RegGetValueW(HKEY_CURRENT_USER, p.as_ptr(), n.as_ptr(), RRF_RT_REG_DWORD, std::ptr::null_mut(), (&mut v as *mut u32).cast(), &mut size)
        };
        (r == 0).then_some(v)
    };
    let key = "Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
    let mut anim: i32 = 1;
    // SAFETY: SPI_GETCLIENTAREAANIMATION writes one BOOL to the pointer.
    let ok = unsafe { SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, (&mut anim as *mut i32).cast(), 0) };
    System {
        light: dword(key, "AppsUseLightTheme") == Some(1),
        transparency: dword(key, "EnableTransparency") != Some(0),
        animations: ok == 0 || anim != 0,
    }
}

// ---- Materials -------------------------------------------------------------------

/// A floating glass surface: soft shadow, translucent fill, hairline edge
/// and a light rim along the top. Liquid glass adds a sheen across the top
/// and a brighter edge, as light caught in thick glass.
pub fn glass(p: &Painter, rect: Rect, radius: f32, fill: Color32, shadow: bool) {
    let t = th();
    let cr = CornerRadius::same(radius.min(255.0) as u8);
    if shadow && !t.solid {
        p.add(egui::Shadow { offset: [0, 8], blur: 32, spread: 0, color: t.shadow }.as_shape(rect, cr));
    }
    p.rect_filled(rect, cr, fill);
    if t.kind == Glass::Liquid && !t.solid {
        // Sheen: a light band fading down from the top edge.
        let h = (rect.height() * 0.5).min(90.0);
        let top = Rect::from_min_size(rect.min, vec2(rect.width(), h));
        let c = Color32::from_white_alpha(if t.dark { 14 } else { 60 });
        ramp(p, top, CornerRadius { nw: cr.nw, ne: cr.ne, sw: 0, se: 0 }, c, true);
    }
    p.rect_stroke(rect, cr, Stroke::new(1.0, t.edge), StrokeKind::Inside);
    rim(p, rect, radius, t.rim);
}

/// The light line along the top of glass, fading out towards the corners.
pub fn rim(p: &Painter, rect: Rect, radius: f32, c: Color32) {
    let r = radius.min(rect.height() / 2.0);
    let y = rect.top() + 0.5;
    let (l, rr) = (rect.left() + r * 0.7, rect.right() - r * 0.7);
    let mut m = egui::Mesh::default();
    let w = 1.0;
    let mid_l = l + (rr - l) * 0.2;
    let mid_r = l + (rr - l) * 0.8;
    let clear = Color32::TRANSPARENT;
    for (x, col) in [(l, clear), (mid_l, c), (mid_r, c), (rr, clear)] {
        m.colored_vertex(pos2(x, y - w / 2.0), col);
        m.colored_vertex(pos2(x, y + w / 2.0), col);
    }
    for i in 0..3u32 {
        let k = i * 2;
        m.add_triangle(k, k + 1, k + 2);
        m.add_triangle(k + 1, k + 3, k + 2);
    }
    p.add(egui::Shape::mesh(m));
}

thread_local! {
    static RAMPS: Cell<Option<(egui::TextureId, egui::TextureId)>> = const { Cell::new(None) };
}

/// Two gradient textures (opaque to clear, down and across), made once.
pub fn make_ramps(ctx: &egui::Context) -> (egui::TextureHandle, egui::TextureHandle) {
    let n = 64;
    let a = |i: usize| ((1.0 - i as f32 / (n - 1) as f32).powf(1.3) * 255.0) as u8;
    let down: Vec<u8> = (0..n).flat_map(|i| [255, 255, 255, a(i)]).collect();
    let v = ctx.load_texture("ramp-v", egui::ColorImage::from_rgba_unmultiplied([1, n], &down), egui::TextureOptions::LINEAR);
    let h = ctx.load_texture("ramp-h", egui::ColorImage::from_rgba_unmultiplied([n, 1], &down), egui::TextureOptions::LINEAR);
    RAMPS.with(|r| r.set(Some((v.id(), h.id()))));
    (v, h)
}

/// `c` fading to clear: downwards when `down`, else to the right. Corners
/// may be rounded.
pub fn ramp(p: &Painter, rect: Rect, cr: CornerRadius, c: Color32, down: bool) {
    let Some((v, h)) = RAMPS.with(|r| r.get()) else { return };
    let uv = Rect::from_min_max(pos2(0.0, 0.0), pos2(1.0, 1.0));
    p.add(egui::epaint::RectShape::filled(rect, cr, c).with_texture(if down { v } else { h }, uv));
}

/// `c` fading to clear upwards (for the bottom of pictures).
pub fn ramp_up(p: &Painter, rect: Rect, cr: CornerRadius, c: Color32) {
    let Some((v, _)) = RAMPS.with(|r| r.get()) else { return };
    let uv = Rect::from_min_max(pos2(0.0, 1.0), pos2(1.0, 0.0));
    p.add(egui::epaint::RectShape::filled(rect, cr, c).with_texture(v, uv));
}

/// `c` fading to clear leftwards.
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accent_reads_on_any_cover() {
        let look = Look::default();
        let sys = System::default();
        for art in [Color32::WHITE, Color32::from_rgb(250, 230, 40), Color32::BLACK, Color32::from_rgb(20, 40, 200)] {
            for tone in [Color32::from_rgb(10, 10, 60), Color32::from_rgb(255, 255, 180), TEAL] {
                for mode in ["dark", "light"] {
                    let l = Look { mode: mode.into(), ..look.clone() };
                    let t = Theme::build(&l, &sys, Some(art), tone);
                    let a = [t.accent.r(), t.accent.g(), t.accent.b()];
                    let bg = if mode == "dark" { [60, 60, 60] } else { [235, 235, 235] };
                    assert!(contrast(a, bg) > 3.0, "{mode} {art:?} {tone:?}");
                }
            }
        }
    }

    #[test]
    fn panels_thicken_over_bright_covers() {
        let look = Look::default();
        let sys = System::default();
        let dark_cover = Theme::build(&look, &sys, Some(Color32::from_rgb(20, 20, 30)), TEAL);
        let bright = Theme::build(&look, &sys, Some(Color32::WHITE), TEAL);
        assert!(bright.content.a() >= dark_cover.content.a());
    }
}
