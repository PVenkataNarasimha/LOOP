//! Small pieces every page uses: text, covers, glass buttons, capsules,
//! segmented controls, switches and the icons (drawn as shapes, as no font
//! has them all).
use super::art::Images;
use super::theme::{fade, glass, mix, th};
use egui::{
    pos2, vec2, Align2, Color32, CornerRadius, CursorIcon, FontFamily, FontId, Id, Painter, Pos2, Rect, Response, Sense,
    Stroke, StrokeKind, Ui,
};

pub fn bold() -> FontFamily {
    FontFamily::Name("bold".into())
}

pub fn b(size: f32) -> FontId {
    FontId::new(size, bold())
}

pub fn r(size: f32) -> FontId {
    FontId::proportional(size)
}

pub fn time(ms: u64) -> String {
    let s = ms / 1000;
    format!("{}:{:02}", s / 60, s % 60)
}

/// One line of text, its left edge at `at.x` and centred on `at.y`, cut with "…".
pub fn text_line(ui: &Ui, at: Pos2, text: &str, font: FontId, color: Color32, width: f32) -> Rect {
    let mut job = egui::text::LayoutJob::simple_singleline(text.to_string(), font, color);
    job.wrap = egui::text::TextWrapping::truncate_at_width(width.max(10.0));
    let g = ui.fonts_mut(|f| f.layout_job(job));
    let rect = Rect::from_min_size(pos2(at.x, at.y - g.size().y / 2.0), g.size());
    ui.painter().galley(rect.min, g, color);
    rect
}

/// One line of text centred on `at`, cut to `width`.
pub fn text_mid(ui: &Ui, at: Pos2, text: &str, font: FontId, color: Color32, width: f32) {
    let mut job = egui::text::LayoutJob::simple_singleline(text.to_string(), font, color);
    job.wrap = egui::text::TextWrapping::truncate_at_width(width.max(10.0));
    let g = ui.fonts_mut(|f| f.layout_job(job));
    ui.painter().galley(pos2(at.x - g.size().x / 2.0, at.y - g.size().y / 2.0), g, color);
}

/// Text that wraps to `width`, at most `rows` lines; returns its size.
pub fn text_wrap(ui: &Ui, at: Pos2, text: &str, font: FontId, color: Color32, width: f32, rows: usize) -> egui::Vec2 {
    let mut job = egui::text::LayoutJob::simple(text.to_string(), font, color, width.max(10.0));
    job.wrap.max_rows = rows;
    let g = ui.fonts_mut(|f| f.layout_job(job));
    let size = g.size();
    ui.painter().galley(at, g, color);
    size
}

pub fn text_width(ui: &Ui, text: &str, font: FontId) -> f32 {
    ui.fonts_mut(|f| f.layout_no_wrap(text.to_string(), font, Color32::WHITE)).size().x
}

/// A big page title, as on the phone.
pub fn title(ui: &mut Ui, text: &str, size: f32) {
    let w = ui.available_width();
    let (rect, _) = ui.allocate_exact_size(vec2(w, size * 1.25), Sense::hover());
    text_line(ui, pos2(rect.left(), rect.center().y), text, b(size), th().text, w);
}

/// A section heading with room on the right for buttons; returns that room.
pub fn section(ui: &mut Ui, text: &str) -> Rect {
    ui.add_space(6.0);
    let w = ui.available_width();
    let (rect, _) = ui.allocate_exact_size(vec2(w, 34.0), Sense::hover());
    let g = text_line(ui, pos2(rect.left(), rect.center().y), text, b(21.0), th().text, w * 0.7);
    ui.add_space(6.0);
    Rect::from_min_max(pos2(g.right() + 12.0, rect.top()), rect.max)
}

pub fn message(ui: &mut Ui, text: &str) {
    ui.add_space(6.0);
    ui.label(egui::RichText::new(text).size(14.0).color(th().text2));
}

pub fn busy_line(ui: &mut Ui, text: &str) {
    ui.horizontal(|ui| {
        ui.spinner();
        ui.label(egui::RichText::new(text).color(th().text2));
    });
    ui.add_space(12.0);
}

/// A gentle empty state: an icon in a glass circle, a title and a line.
pub fn empty_state(ui: &mut Ui, icon: Icon, heading: &str, text: &str) {
    let t = th();
    ui.add_space(30.0);
    let w = ui.available_width();
    let (rect, _) = ui.allocate_exact_size(vec2(w, 170.0), Sense::hover());
    let c = pos2(rect.center().x, rect.top() + 36.0);
    let p = ui.painter();
    p.circle_filled(c, 34.0, t.fill);
    p.circle_stroke(c, 34.0, Stroke::new(1.0, t.edge));
    draw_icon(p, icon, Rect::from_center_size(c, vec2(30.0, 30.0)), t.accent, false);
    text_mid(ui, pos2(c.x, rect.top() + 98.0), heading, b(19.0), t.text, w - 40.0);
    let mut job = egui::text::LayoutJob::simple(text.to_string(), r(14.0), t.text2, (w - 80.0).min(520.0));
    job.halign = egui::Align::Center;
    let g = ui.fonts_mut(|f| f.layout_job(job));
    ui.painter().galley(pos2(c.x, rect.top() + 118.0), g, t.text2);
}

// ---- Covers -------------------------------------------------------------------------

/// Cover art in `rect`, or a placeholder note while it loads.
pub fn cover(ui: &Ui, images: &mut Images, art: Option<&str>, rect: Rect, round: f32) {
    if !ui.is_rect_visible(rect) {
        return;
    }
    let cr = CornerRadius::same(round.min(255.0) as u8);
    let big = rect.width() > 230.0;
    match images.get(art, big) {
        Some((id, _)) => {
            egui::Image::new((id, rect.size())).corner_radius(cr).paint_at(ui, rect);
            // A hairline keeps light covers apart from light glass.
            ui.painter().rect_stroke(rect, cr, Stroke::new(1.0, th().edge), StrokeKind::Inside);
        }
        None => {
            let t = th();
            ui.painter().rect_filled(rect, cr, t.fill2);
            let s = rect.width() * 0.34;
            draw_icon(ui.painter(), Icon::Note, Rect::from_center_size(rect.center(), vec2(s, s)), t.text3, false);
        }
    }
}

/// A cover with a soft shadow under it, as artwork floats in LiquidMusic.
pub fn cover_lifted(ui: &Ui, images: &mut Images, art: Option<&str>, rect: Rect, round: f32) {
    if !ui.is_rect_visible(rect.expand(30.0)) {
        return;
    }
    let cr = CornerRadius::same(round.min(255.0) as u8);
    let shadow = Color32::from_black_alpha(if th().dark { 115 } else { 45 });
    ui.painter().add(egui::Shadow { offset: [0, 12], blur: 32, spread: 0, color: shadow }.as_shape(rect, cr));
    cover(ui, images, art, rect, round);
}

/// The colours of LOOP's collection squares, as on the phone.
#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub enum Swatch {
    Liked,
    Recent,
    Most,
    Wrapped,
}

impl Swatch {
    fn colors(self) -> [Color32; 2] {
        match self {
            Swatch::Liked => [Color32::from_rgb(0x45, 0x1d, 0xc8), Color32::from_rgb(0x8e, 0xc5, 0xe8)],
            Swatch::Recent => [Color32::from_rgb(0xf0, 0x6a, 0x3a), Color32::from_rgb(0xe8, 0x3e, 0x8c)],
            Swatch::Most => [Color32::from_rgb(0x1f, 0x8f, 0x84), Color32::from_rgb(0x8c, 0xe0, 0x9a)],
            Swatch::Wrapped => [Color32::from_rgb(0xd9, 0x2b, 0x8c), Color32::from_rgb(0x56, 0x2b, 0xd9)],
        }
    }
}

thread_local! {
    static SWATCHES: std::cell::RefCell<Vec<(Swatch, egui::TextureHandle)>> = const { std::cell::RefCell::new(Vec::new()) };
}

/// Makes the swatch textures once per window.
pub fn make_swatches(ctx: &egui::Context) {
    SWATCHES.with(|s| {
        let mut s = s.borrow_mut();
        s.clear();
        for w in [Swatch::Liked, Swatch::Recent, Swatch::Most, Swatch::Wrapped] {
            let [a, c] = w.colors();
            let n = 32;
            let mut px = Vec::with_capacity(n * n);
            for y in 0..n {
                for x in 0..n {
                    px.push(mix(a, c, (x + y) as f32 / (2 * n - 2) as f32));
                }
            }
            let img = egui::ColorImage::new([n, n], px);
            s.push((w, ctx.load_texture(format!("swatch{}", w as u8), img, egui::TextureOptions::LINEAR)));
        }
    });
}

/// A collection square: a two-colour gradient with an icon.
pub fn swatch(p: &Painter, rect: Rect, round: f32, w: Swatch, icon: Icon) {
    let id = SWATCHES.with(|s| s.borrow().iter().find(|x| x.0 == w).map(|x| x.1.id()));
    let cr = CornerRadius::same(round.min(255.0) as u8);
    match id {
        Some(id) => {
            let uv = Rect::from_min_max(pos2(0.0, 0.0), pos2(1.0, 1.0));
            p.add(egui::epaint::RectShape::filled(rect, cr, Color32::WHITE).with_texture(id, uv));
        }
        None => {
            p.rect_filled(rect, cr, w.colors()[0]);
        }
    }
    let s = rect.width() * 0.4;
    draw_icon(p, icon, Rect::from_center_size(rect.center(), vec2(s, s)), Color32::WHITE, matches!(icon, Icon::Heart | Icon::Sparkle));
}

/// Liked songs: LOOP's violet-to-blue square with a heart.
pub fn liked_cover(p: &Painter, rect: Rect, round: f32) {
    swatch(p, rect, round, Swatch::Liked, Icon::Heart);
}

// ---- Buttons and controls ---------------------------------------------------------------

/// A round glass button with an icon.
#[allow(clippy::too_many_arguments)]
pub fn glass_circle(ui: &mut Ui, c: Pos2, radius: f32, icon: Icon, on: bool, id: impl std::hash::Hash + std::fmt::Debug, tip: &str) -> Response {
    let t = th();
    let rect = Rect::from_center_size(c, vec2(radius * 2.0, radius * 2.0));
    let resp = ui.interact(rect, Id::new(id), Sense::click());
    let hot = ui.ctx().animate_bool_with_time(resp.id.with("hot"), resp.hovered(), if t.motion { 0.14 } else { 0.0 });
    glass(ui.painter(), rect, radius, mix(t.glass, t.fill2, 0.5 * hot), false);
    let col = if on { t.accent } else { mix(t.text2, t.text, hot) };
    draw_icon(ui.painter(), icon, rect.shrink(radius * 0.54), col, false);
    let resp = resp.on_hover_cursor(CursorIcon::PointingHand);
    if tip.is_empty() { resp } else { resp.on_hover_text(tip) }
}

/// A bare icon button: no surface until hovered.
pub fn icon_button(ui: &mut Ui, rect: Rect, icon: Icon, on: bool, fill_icon: bool, id: impl std::hash::Hash + std::fmt::Debug, tip: &str) -> Response {
    let t = th();
    let resp = ui.interact(rect, Id::new(id), Sense::click());
    let hot = ui.ctx().animate_bool_with_time(resp.id.with("hot"), resp.hovered(), if t.motion { 0.14 } else { 0.0 });
    if hot > 0.0 {
        ui.painter().circle_filled(rect.center(), rect.width() / 2.0 * (0.85 + 0.15 * hot), fade(t.fill, hot));
    }
    let col = if on { t.accent } else { mix(t.text2, t.text, hot) };
    // Pressed: the icon sinks a little.
    let k = if resp.is_pointer_button_down_on() { 0.30 } else { 0.26 };
    draw_icon(ui.painter(), icon, rect.shrink(rect.width() * k), col, fill_icon);
    let resp = resp.on_hover_cursor(CursorIcon::PointingHand);
    if tip.is_empty() { resp } else { resp.on_hover_text(tip) }
}

/// The big round play button in the accent colour.
pub fn play_button(ui: &mut Ui, c: Pos2, radius: f32, playing: bool, id: impl std::hash::Hash + std::fmt::Debug) -> Response {
    let t = th();
    let rect = Rect::from_center_size(c, vec2(radius * 2.0, radius * 2.0));
    let resp = ui.interact(rect, Id::new(id), Sense::click());
    let grow = ui.ctx().animate_bool_with_time(resp.id.with("g"), resp.hovered(), 0.15);
    let p = ui.painter();
    if !t.solid {
        p.add(egui::Shadow { offset: [0, 6], blur: 18, spread: 0, color: fade(t.accent, 0.35) }.as_shape(rect, CornerRadius::same(radius as u8)));
    }
    p.circle_filled(c, radius + grow * 1.5, if resp.hovered() { t.accent_hot() } else { t.accent });
    draw_icon(p, if playing { Icon::Pause } else { Icon::Play }, rect.shrink(radius * 0.58), t.on_accent, true);
    resp.on_hover_cursor(CursorIcon::PointingHand)
}

/// A capsule with a label: accent when `on`, glass otherwise.
pub fn chip(ui: &mut Ui, label: &str, on: bool) -> Response {
    let t = th();
    let font = b(13.5);
    let w = text_width(ui, label, font.clone()) + 28.0;
    let (rect, resp) = ui.allocate_exact_size(vec2(w, 32.0), Sense::click());
    let p = ui.painter();
    if on {
        p.rect_filled(rect, CornerRadius::same(16), t.accent);
    } else {
        glass(p, rect, 16.0, if resp.hovered() { mix(t.glass, t.fill2, 0.6) } else { t.glass }, false);
    }
    p.text(rect.center(), Align2::CENTER_CENTER, label, font, if on { t.on_accent } else { t.text });
    resp.on_hover_cursor(CursorIcon::PointingHand)
}

/// A capsule button in the accent colour.
pub fn accent_button(ui: &mut Ui, label: &str) -> Response {
    let t = th();
    let w = text_width(ui, label, b(14.0)) + 36.0;
    let (rect, resp) = ui.allocate_exact_size(vec2(w, 40.0), Sense::click());
    ui.painter().rect_filled(rect, CornerRadius::same(20), if resp.hovered() { t.accent_hot() } else { t.accent });
    ui.painter().text(rect.center(), Align2::CENTER_CENTER, label, b(14.0), t.on_accent);
    resp.on_hover_cursor(CursorIcon::PointingHand)
}

/// A glass capsule button.
pub fn glass_button(ui: &mut Ui, label: &str) -> Response {
    let t = th();
    let w = text_width(ui, label, b(13.5)) + 32.0;
    let (rect, resp) = ui.allocate_exact_size(vec2(w, 36.0), Sense::click());
    glass(ui.painter(), rect, 18.0, if resp.hovered() { mix(t.glass, t.fill2, 0.6) } else { t.glass }, false);
    ui.painter().text(rect.center(), Align2::CENTER_CENTER, label, b(13.5), t.text);
    resp.on_hover_cursor(CursorIcon::PointingHand)
}

/// A glass capsule of choices with a highlight that slides to the chosen
/// one; returns the newly chosen index.
pub fn segmented(ui: &mut Ui, rect: Rect, labels: &[&str], chosen: usize, id: impl std::hash::Hash + std::fmt::Debug) -> Option<usize> {
    let t = th();
    let id = Id::new(id);
    let p = ui.painter().clone();
    let radius = rect.height() / 2.0;
    glass(&p, rect, radius, t.glass, false);
    let n = labels.len().max(1) as f32;
    let w = (rect.width() - 6.0) / n;
    let x = ui.ctx().animate_value_with_time(id.with("x"), chosen as f32, if t.motion { 0.28 } else { 0.0 });
    let sel = Rect::from_min_size(pos2(rect.left() + 3.0 + x * w, rect.top() + 3.0), vec2(w, rect.height() - 6.0));
    p.rect_filled(sel, CornerRadius::same(((rect.height() - 6.0) / 2.0) as u8), if t.dark { t.fill2 } else { Color32::WHITE });
    if !t.dark {
        p.add(egui::Shadow { offset: [0, 1], blur: 4, spread: 0, color: Color32::from_black_alpha(25) }.as_shape(sel, CornerRadius::same(((rect.height() - 6.0) / 2.0) as u8)));
        p.rect_filled(sel, CornerRadius::same(((rect.height() - 6.0) / 2.0) as u8), Color32::WHITE);
    }
    let mut out = None;
    for (i, l) in labels.iter().enumerate() {
        let cell = Rect::from_min_size(pos2(rect.left() + 3.0 + i as f32 * w, rect.top()), vec2(w, rect.height()));
        let resp = ui.interact(cell, id.with(i), Sense::click()).on_hover_cursor(CursorIcon::PointingHand);
        let col = if i == chosen || resp.hovered() { t.text } else { t.text2 };
        text_mid(ui, cell.center(), l, b(13.0), col, w - 10.0);
        if resp.clicked() && i != chosen {
            out = Some(i);
        }
    }
    out
}

/// An iOS-style switch; returns true when flipped.
pub fn switch(ui: &mut Ui, at: Pos2, on: bool, id: impl std::hash::Hash + std::fmt::Debug) -> bool {
    let t = th();
    let rect = Rect::from_min_size(at, vec2(46.0, 28.0));
    let resp = ui.interact(rect, Id::new(id), Sense::click()).on_hover_cursor(CursorIcon::PointingHand);
    let k = ui.ctx().animate_bool_with_time(resp.id.with("k"), on, if t.motion { 0.18 } else { 0.0 });
    let p = ui.painter();
    p.rect_filled(rect, CornerRadius::same(14), mix(t.fill2, t.accent, k));
    let c = pos2(rect.left() + 14.0 + k * 18.0, rect.center().y);
    p.circle_filled(c + vec2(0.0, 1.0), 12.0, Color32::from_black_alpha(30));
    p.circle_filled(c, 12.0, Color32::WHITE);
    resp.clicked()
}

/// A thin bar that can be clicked or dragged; returns the new fraction
/// while it is being moved and whether the move ended.
pub fn slider(ui: &mut Ui, track: Rect, frac: f32, id: impl std::hash::Hash + std::fmt::Debug, color: Color32) -> (Option<f32>, bool) {
    let t = th();
    let resp = ui.interact(track.expand2(vec2(0.0, 6.0)), Id::new(id), Sense::click_and_drag());
    let hot = resp.hovered() || resp.dragged();
    let at = |x: f32| ((x - track.left()) / track.width()).clamp(0.0, 1.0);
    let mut out = None;
    if let Some(pp) = resp.interact_pointer_pos().filter(|_| resp.dragged() || resp.is_pointer_button_down_on()) {
        out = Some(at(pp.x));
    }
    let ended = resp.drag_stopped() || resp.clicked();
    if ended {
        out = resp.interact_pointer_pos().map(|pp| at(pp.x)).or(out);
    }
    let shown = out.unwrap_or(frac);
    let h = if hot { 6.0 } else { 4.0 };
    let line = Rect::from_center_size(track.center(), vec2(track.width(), h));
    let p = ui.painter();
    p.rect_filled(line, CornerRadius::same(3), t.fill2);
    let done = Rect::from_min_max(line.min, pos2(line.left() + line.width() * shown, line.bottom()));
    p.rect_filled(done, CornerRadius::same(3), color);
    if hot {
        p.circle_filled(pos2(done.right(), line.center().y), 6.5, Color32::WHITE);
        ui.ctx().set_cursor_icon(CursorIcon::PointingHand);
    }
    (out, ended)
}

// ---- Icons ----------------------------------------------------------------------

pub use super::icons::Icon;

/// Draws a Lucide icon; see `icons.rs`.
pub fn draw_icon(p: &Painter, icon: Icon, rect: Rect, c: Color32, fill: bool) {
    super::icons::draw(p, icon, rect, c, fill);
}

/// A soft glow of `c` from the left edge of a glass card.
pub fn ramp_glow(ui: &Ui, rect: Rect, c: Color32) {
    let cr = CornerRadius::same(16);
    let left = Rect::from_min_size(rect.min, vec2(rect.width() * 0.6, rect.height()));
    super::theme::ramp(ui.painter(), left, CornerRadius { nw: cr.nw, sw: cr.sw, ne: 0, se: 0 }, fade(c, 0.22), false);
}
