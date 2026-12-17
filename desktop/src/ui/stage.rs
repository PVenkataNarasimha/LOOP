//! Now Playing: the immersive view, after Liquid Lyrics.
//!
//! The cover flows behind everything. Three views share it: the artwork
//! large, the lyrics, and what plays next. Lyrics are big and bold, sung
//! word by word when the source has word timing (the word fills from the
//! left with a soft edge and rises a little), line by line otherwise; the
//! list glides to the sung line, fades at the top and bottom, shows
//! breathing dots in instrumental breaks, and a click on a line seeks to
//! it. Full screen hides everything but the lyrics, the card and, while
//! the mouse moves, the controls.
use super::kit::{self, b, cover, cover_lifted, draw_icon, r, text_line, text_mid, text_width, Icon};
use super::theme::{fade, glass, mix, th};
use super::{fullscreen, maximized, Screen, Snap};
use crate::browse::Line;
use crate::core::{Action, Place, View};
use crate::roman;
use egui::{pos2, vec2, Align2, Color32, CornerRadius, CursorIcon, FontId, Id, Pos2, Rect, Sense, Ui};
use std::time::{Duration, Instant};

#[derive(Clone, Copy, PartialEq)]
pub enum Mode {
    Art,
    Lyrics,
    Queue,
}

pub struct Stage {
    pub mode: Mode,
    since: Instant,
    /// When the mouse last moved, to fade the controls in full screen.
    moved: Instant,
    last_pointer: Option<Pos2>,
    /// When the view changed, to cross-fade.
    mode_since: Instant,
    last_mode: Mode,
}

impl Stage {
    pub fn new(mode: Mode) -> Self {
        Stage { mode, since: Instant::now(), moved: Instant::now(), last_pointer: None, mode_since: Instant::now(), last_mode: mode }
    }
}

// ---- Lyrics layout --------------------------------------------------------------

/// A word placed in its line.
struct WordBox {
    text: String,
    x: f32,
    y: f32,
    w: f32,
    at: u64,
    end: u64,
}

enum RowKind {
    /// A line of words; `timed` when they have their own timing.
    Text { words: Vec<WordBox>, roman: Option<String>, roman_y: f32, timed: bool },
    /// An instrumental break: dots that fill over its length.
    Dots,
}

struct Row {
    top: f32,
    height: f32,
    start: Option<u64>,
    end: u64,
    kind: RowKind,
}

/// The lyrics, laid out for a width and size, and where they are scrolled.
#[derive(Default)]
pub struct LyricsView {
    key: String,
    rows: Vec<Row>,
    total: f32,
    timed: bool,
    has_roman: bool,
    scroll: f32,
    /// The user scrolled: follow the song again after this.
    manual: Option<Instant>,
    last: Option<Instant>,
}

/// How long a word may take to fill at most.
const MAX_WORD_MS: u64 = 1600;

impl LyricsView {
    #[allow(clippy::too_many_arguments)]
    fn layout(&mut self, ui: &Ui, lines: &[Line], width: f32, size: f32, center: bool, romanize: bool, key: String) {
        if key == self.key {
            return;
        }
        self.key = key;
        self.rows.clear();
        self.timed = lines.iter().any(|l| l.at_ms.is_some());
        self.has_roman = lines.iter().any(|l| roman::needs(&l.text));
        let font = b(size);
        let row_h = size * 1.2;
        let gap = size * 0.62;
        let space = text_width(ui, "a b", font.clone()) - text_width(ui, "ab", font.clone());
        let mut y = 0.0;
        let starts: Vec<Option<u64>> = lines.iter().map(|l| l.at_ms).collect();
        let next_start = |i: usize| starts[i + 1..].iter().flatten().next().copied();
        let dots_h = size * 1.3;
        // A break before the first line.
        if let Some(first) = starts.iter().flatten().next().copied().filter(|f| *f >= 4000) {
            self.rows.push(Row { top: y, height: dots_h, start: Some(0), end: first, kind: RowKind::Dots });
            y += dots_h + gap;
        }
        for (i, l) in lines.iter().enumerate() {
            let next = next_start(i);
            let end = next.unwrap_or(l.at_ms.unwrap_or(0) + 6000);
            let text = l.text.trim();
            if text.is_empty() || text == "♪" {
                if l.at_ms.is_some() {
                    self.rows.push(Row { top: y, height: dots_h, start: l.at_ms, end, kind: RowKind::Dots });
                    y += dots_h + gap;
                }
                continue;
            }
            // The words: timed ones, or the line split at spaces.
            let timed = !l.words.is_empty();
            let at = l.at_ms.unwrap_or(0);
            let mut tokens: Vec<(String, u64)> = if timed { l.words.iter().map(|w| (w.text.clone(), w.at_ms)).collect() } else { split_keep_spaces(text).into_iter().map(|w| (w, at)).collect() };
            // Very long tokens (scripts without spaces) break per character.
            let mut fine = vec![];
            for (tok, t0) in tokens.drain(..) {
                if text_width(ui, tok.trim_end(), font.clone()) > width {
                    fine.extend(tok.chars().map(|c| (c.to_string(), t0)));
                } else {
                    fine.push((tok, t0));
                }
            }
            let mut words: Vec<WordBox> = vec![];
            let (mut x, mut row) = (0.0f32, 0usize);
            let mut row_starts = vec![0usize];
            for (k, (tok, t0)) in fine.iter().enumerate() {
                let trimmed = tok.trim_end();
                let w = text_width(ui, trimmed, font.clone());
                if x > 0.0 && x + w > width {
                    row += 1;
                    x = 0.0;
                    row_starts.push(words.len());
                }
                let w_end = fine.get(k + 1).map(|n| n.1).filter(|n| *n > *t0).unwrap_or(end);
                let w_end = if timed { w_end.min(t0 + MAX_WORD_MS) } else { end };
                words.push(WordBox { text: trimmed.to_string(), x, y: row as f32 * row_h, w, at: *t0, end: w_end.max(t0 + 1) });
                x += w;
                if tok.ends_with(char::is_whitespace) || !timed {
                    x += space;
                }
                // Timed syllables of one word join without a space.
            }
            if center {
                row_starts.push(words.len());
                for pair in row_starts.windows(2) {
                    let ws = &mut words[pair[0]..pair[1]];
                    let right = ws.last().map_or(0.0, |w| w.x + w.w);
                    let shift = (width - right) / 2.0;
                    for w in ws {
                        w.x += shift;
                    }
                }
            }
            let mut height = (row + 1) as f32 * row_h;
            let roman = if romanize { roman::romanize(text) } else { None };
            let roman_y = height + size * 0.08;
            if let Some(rm) = &roman {
                let mut job = egui::text::LayoutJob::simple(rm.clone(), r(size * 0.5), Color32::WHITE, width);
                job.wrap.max_rows = 3;
                let g = ui.fonts_mut(|f| f.layout_job(job));
                height += g.size().y + size * 0.1;
            }
            // The line ends when the next one starts, or after its last
            // word when a long break follows (then the break shows dots).
            let last_word = words.iter().map(|w| w.end).max().unwrap_or(at);
            let long_break = timed && next.is_some_and(|n| n > last_word + 6000);
            let line_end = if long_break { last_word + 800 } else { end };
            self.rows.push(Row { top: y, height, start: l.at_ms, end: line_end, kind: RowKind::Text { words, roman, roman_y, timed: timed && self.timed } });
            y += height + gap;
            if long_break {
                self.rows.push(Row { top: y, height: dots_h, start: Some(line_end), end, kind: RowKind::Dots });
                y += dots_h + gap;
            }
        }
        self.total = y;
    }

    /// The row being sung at `pos`.
    fn active(&self, pos: u64) -> Option<usize> {
        if !self.timed {
            return None;
        }
        let i = self.rows.iter().rposition(|r| r.start.is_some_and(|s| s <= pos))?;
        let row = &self.rows[i];
        // After a line's end with nothing until the next, nothing is lit.
        if matches!(row.kind, RowKind::Text { .. }) && pos >= row.end && self.rows.get(i + 1).is_some_and(|n| n.start.is_some_and(|s| s > pos)) && row.end + 1500 < self.rows[i + 1].start.unwrap_or(0) {
            return None;
        }
        Some(i)
    }
}

/// "a b c" as ["a ", "b ", "c"].
fn split_keep_spaces(s: &str) -> Vec<String> {
    let mut out = vec![];
    let mut cur = String::new();
    for ch in s.chars() {
        cur.push(ch);
        if ch.is_whitespace() {
            out.push(std::mem::take(&mut cur));
        }
    }
    if !cur.is_empty() {
        out.push(cur);
    }
    out
}

fn smoothstep(e0: f32, e1: f32, x: f32) -> f32 {
    let t = ((x - e0) / (e1 - e0)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

// ---- The stage --------------------------------------------------------------------

impl Screen {
    pub(super) fn stage_show(&mut self, ui: &mut Ui, v: &View, s: &Snap) {
        let ctx = ui.ctx().clone();
        let t = th();
        let screen = ctx.content_rect();
        let Some(st) = self.stage.as_mut() else { return };
        // The mouse resting in full screen fades the controls and the cursor.
        let pointer = ctx.input(|i| i.pointer.hover_pos());
        if pointer != st.last_pointer || ctx.input(|i| i.pointer.any_down() || !i.events.is_empty()) {
            st.moved = Instant::now();
            st.last_pointer = pointer;
        }
        if st.mode != st.last_mode {
            st.last_mode = st.mode;
            st.mode_since = Instant::now();
        }
        let full = fullscreen();
        let idle = full && st.moved.elapsed() > Duration::from_millis(2600) && !self.devices && self.menu.is_none();
        let chrome = ctx.animate_bool_with_time(Id::new("stage-chrome"), !idle, if t.motion { 0.45 } else { 0.0 });
        if idle {
            ctx.set_cursor_icon(CursorIcon::None);
        } else if full {
            ctx.request_repaint_after(Duration::from_millis(2700));
        }
        let mode = st.mode;
        let enter = if t.motion { (st.since.elapsed().as_secs_f32() / 0.4).min(1.0) } else { 1.0 };
        let swap = if t.motion { (st.mode_since.elapsed().as_secs_f32() / 0.3).min(1.0) } else { 1.0 };
        if enter < 1.0 || swap < 1.0 {
            ctx.request_repaint_after(Duration::from_millis(16));
        }
        if v.playing {
            // Lyrics need a smooth position; the rest a slower tick.
            ctx.request_repaint_after(Duration::from_millis(if mode == Mode::Lyrics { 33 } else { 100 }));
        }

        // A deeper scrim at the edges keeps text readable on any cover.
        let p = ui.painter().clone();
        let edge = if t.dark { Color32::from_black_alpha(90) } else { Color32::from_white_alpha(70) };
        super::theme::ramp(&p, Rect::from_min_size(screen.min, vec2(screen.width(), 160.0)), CornerRadius::ZERO, edge, true);
        super::theme::ramp_up(&p, Rect::from_min_max(pos2(screen.left(), screen.bottom() - 200.0), screen.max), CornerRadius::ZERO, edge);

        let mut body = ui.new_child(egui::UiBuilder::new().max_rect(screen).layout(egui::Layout::top_down(egui::Align::Min)));
        body.multiply_opacity(enter * (2.0 - enter) * (0.4 + 0.6 * swap));
        let rise = (1.0 - enter) * 24.0 + (1.0 - swap) * 8.0;
        let area = Rect::from_min_max(pos2(screen.left() + 28.0, screen.top() + 76.0 + rise), pos2(screen.right() - 28.0, screen.bottom() - 28.0 + rise));
        match mode {
            Mode::Art => self.stage_art(&mut body, area, v, s, chrome),
            Mode::Lyrics | Mode::Queue => self.stage_split(&mut body, area, v, s, chrome, mode),
        }
        self.stage_bar(ui, screen, chrome, v);
    }

    /// The top of the stage: close, the three views, romanized lyrics and
    /// full screen; the window buttons when not full screen.
    fn stage_bar(&mut self, ui: &mut Ui, screen: Rect, chrome: f32, v: &View) {
        let ctx = ui.ctx().clone();
        let t = th();
        if chrome <= 0.01 {
            return;
        }
        let mut bar = ui.new_child(egui::UiBuilder::new().max_rect(screen).layout(egui::Layout::top_down(egui::Align::Min)));
        bar.multiply_opacity(chrome);
        let ui = &mut bar;
        let cy = screen.top() + 38.0;
        let full = fullscreen();
        if !full {
            let drag = ui.interact(Rect::from_min_size(screen.min, vec2(screen.width(), 70.0)), Id::new("stage-drag"), Sense::click_and_drag());
            if drag.drag_started() {
                ctx.send_viewport_cmd(egui::ViewportCommand::StartDrag);
            }
            if drag.double_clicked() {
                ctx.send_viewport_cmd(egui::ViewportCommand::Maximized(!maximized()));
            }
        }
        if kit::glass_circle(ui, pos2(screen.left() + 46.0, cy), 20.0, Icon::ChevronDown, false, "stage-close", "Close (Esc)").clicked() {
            if full {
                ctx.send_viewport_cmd(egui::ViewportCommand::Fullscreen(false));
            }
            self.stage = None;
            return;
        }
        let narrow = screen.width() < 760.0;
        let seg_w = if narrow { 240.0 } else { 330.0 };
        let seg = Rect::from_center_size(pos2(screen.center().x, cy), vec2(seg_w, 38.0));
        let cur = match self.stage.as_ref().map(|s| s.mode) {
            Some(Mode::Lyrics) => 1,
            Some(Mode::Queue) => 2,
            _ => 0,
        };
        let labels: [&str; 3] = if narrow { ["Art", "Lyrics", "Next"] } else { ["Artwork", "Lyrics", "Up next"] };
        if let Some(i) = kit::segmented(ui, seg, &labels, cur, "stage-seg") {
            if let Some(st) = self.stage.as_mut() {
                st.mode = [Mode::Art, Mode::Lyrics, Mode::Queue][i];
            }
        }
        // Right: window buttons, full screen, romanized lyrics.
        let mut rx = screen.right() - 26.0;
        if !full {
            let max_icon = if maximized() { Icon::Restore } else { Icon::Maximize };
            for (k, icon) in [(2, Icon::Close), (1, max_icon), (0, Icon::Minimize)] {
                let r = Rect::from_min_max(pos2(screen.right() - 46.0 * (3 - k) as f32, screen.top()), pos2(screen.right() - 46.0 * (2 - k) as f32, screen.top() + 34.0));
                let resp = ui.interact(r, Id::new(("stage-win", k)), Sense::click());
                if resp.hovered() {
                    ui.painter().rect_filled(r, CornerRadius::ZERO, if k == 2 { Color32::from_rgb(0xc4, 0x2b, 0x1c) } else { t.fill2 });
                }
                draw_icon(ui.painter(), icon, Rect::from_center_size(r.center(), vec2(10.0, 10.0)), t.text, false);
                if resp.clicked() {
                    ctx.send_viewport_cmd(match k {
                        0 => egui::ViewportCommand::Minimized(true),
                        1 => egui::ViewportCommand::Maximized(!maximized()),
                        _ => egui::ViewportCommand::Close,
                    });
                }
            }
            rx -= 138.0;
        }
        let fs = kit::glass_circle(ui, pos2(rx - 20.0, cy), 20.0, if full { Icon::ExitFullscreen } else { Icon::Fullscreen }, false, "stage-full", if full { "Exit full screen (Esc)" } else { "Full screen (F11)" });
        if fs.clicked() {
            ctx.send_viewport_cmd(egui::ViewportCommand::Fullscreen(!full));
            if !full {
                if let Some(st) = self.stage.as_mut() {
                    if st.mode == Mode::Art {
                        st.mode = Mode::Lyrics;
                    }
                }
            }
        }
        rx -= 50.0;
        let lyrics_mode = self.stage.as_ref().is_some_and(|s| s.mode == Mode::Lyrics);
        if lyrics_mode && self.lyric_view.has_roman {
            let on = self.look.romanize;
            if kit::glass_circle(ui, pos2(rx - 20.0, cy), 20.0, Icon::Translate, on, "stage-roman", if on { "Hide romanized lyrics" } else { "Show romanized lyrics" }).clicked() {
                let mut l = self.look.clone();
                l.romanize = !on;
                self.set_look(l);
            }
        }
        let _ = v;
    }

    /// The artwork, large, with the song and its controls under it.
    fn stage_art(&mut self, ui: &mut Ui, area: Rect, v: &View, s: &Snap, chrome: f32) {
        let t = th();
        let Some(tr) = v.track.clone() else {
            ui.painter().text(area.center(), Align2::CENTER_CENTER, "Nothing is playing", b(24.0), t.text);
            return;
        };
        let below = 210.0;
        let side = (area.height() - below - 10.0).min(area.width() * 0.46).clamp(160.0, 620.0);
        let top = area.top() + ((area.height() - side - below) / 2.0).max(0.0);
        let art = Rect::from_center_size(pos2(area.center().x, top + side / 2.0), vec2(side, side));
        // The cover breathes a little while playing, as on the phone.
        let k = ui.ctx().animate_bool_with_time(Id::new("art-playing"), v.playing, if t.motion { 0.5 } else { 0.0 });
        let art = Rect::from_center_size(art.center(), art.size() * (0.9 + 0.1 * k));
        cover_lifted(ui, &mut self.images, tr.art.as_deref(), art, 16.0);
        let w = side.max(380.0).min(area.width());
        let y = top + side + 34.0;
        text_mid(ui, pos2(area.center().x, y), &tr.title, b(28.0), t.text, w);
        let sub = v.stale.clone().unwrap_or_else(|| tr.artist.clone());
        text_mid(ui, pos2(area.center().x, y + 32.0), &sub, b(17.0), t.accent, w);
        let bar = Rect::from_center_size(pos2(area.center().x, y + 72.0), vec2(w - 90.0, 16.0));
        self.progress(ui, bar, v, "stage-seek");
        self.transport(ui, pos2(area.center().x, y + 128.0), v, s, chrome, true);
    }

    /// The buttons under the cover: like, previous, play, next, devices,
    /// and volume when the music plays on this PC.
    fn transport(&mut self, ui: &mut Ui, c: Pos2, v: &View, s: &Snap, chrome: f32, big: bool) {
        let t = th();
        let mut sub = ui.new_child(egui::UiBuilder::new().max_rect(ui.max_rect()).layout(egui::Layout::top_down(egui::Align::Min)));
        sub.multiply_opacity(chrome.max(0.0));
        let ui = &mut sub;
        if chrome <= 0.01 {
            return;
        }
        let gap = if big { 64.0 } else { 52.0 };
        let liked = v.track.as_ref().is_some_and(|tr| s.lib.is_liked(&tr.id));
        let hr = Rect::from_center_size(pos2(c.x - gap * 2.0, c.y), vec2(36.0, 36.0));
        if kit::icon_button(ui, hr, Icon::Heart, liked, liked, "st-like", if liked { "Remove from Liked songs" } else { "Save to Liked songs" }).clicked() {
            if let Some(tr) = &v.track {
                self.acts.push(Action::Like(tr.clone(), !liked));
            }
        }
        let pr = Rect::from_center_size(pos2(c.x - gap, c.y), vec2(44.0, 44.0));
        if kit::icon_button(ui, pr, Icon::Previous, false, true, "st-prev", "Previous").clicked() {
            self.acts.push(Action::Previous);
        }
        if kit::play_button(ui, c, if big { 34.0 } else { 28.0 }, v.playing, "st-play").clicked() {
            self.acts.push(Action::Toggle);
        }
        let nr = Rect::from_center_size(pos2(c.x + gap, c.y), vec2(44.0, 44.0));
        if kit::icon_button(ui, nr, Icon::Next, false, true, "st-next", "Next").clicked() {
            self.acts.push(Action::Next);
        }
        let dr = Rect::from_center_size(pos2(c.x + gap * 2.0, c.y), vec2(36.0, 36.0));
        if kit::icon_button(ui, dr, Icon::Devices, s.phone.is_some() || self.devices, false, "st-dev", "Connect to a device").clicked() {
            self.devices = !self.devices;
            self.devices_at = dr.center_bottom();
        }
        if v.place == Place::Here && big {
            let vy = c.y + 50.0;
            let ic = Rect::from_center_size(pos2(c.x - 112.0, vy), vec2(16.0, 16.0));
            draw_icon(ui.painter(), Icon::Volume, ic, t.text2, false);
            let track = Rect::from_min_max(pos2(c.x - 96.0, vy - 2.0), pos2(c.x + 110.0, vy + 2.0));
            let (moved, _) = kit::slider(ui, track, s.volume, "st-vol", t.text);
            if let Some(vol) = moved {
                if (vol - s.volume).abs() > 0.005 {
                    self.acts.push(Action::Volume(vol));
                }
            }
        }
    }

    /// The media card on the left and lyrics (or the queue) on the right.
    fn stage_split(&mut self, ui: &mut Ui, area: Rect, v: &View, s: &Snap, chrome: f32, mode: Mode) {
        let t = th();
        let wide = area.width() >= 960.0;
        let col = if wide {
            let cw = (area.width() * 0.25).clamp(280.0, 400.0);
            let x = area.left() + area.width() * 0.05;
            let ch = cw + 168.0;
            let card = Rect::from_min_size(pos2(x, area.center().y - ch / 2.0), vec2(cw, ch));
            self.media_card(ui, card, v, s, chrome);
            Rect::from_min_max(pos2(card.right() + area.width() * 0.06, area.top()), pos2(area.right() - area.width() * 0.04, area.bottom()))
        } else {
            // A compact player along the bottom.
            let bar = Rect::from_center_size(pos2(area.center().x, area.bottom() - 40.0), vec2(area.width().min(560.0), 72.0));
            if chrome > 0.01 {
                let mut sub = ui.new_child(egui::UiBuilder::new().max_rect(ui.max_rect()).layout(egui::Layout::top_down(egui::Align::Min)));
                sub.multiply_opacity(chrome);
                glass(sub.painter(), bar, 36.0, t.content, true);
                let line = Rect::from_min_max(pos2(bar.left() + 60.0, bar.bottom() - 20.0), pos2(bar.right() - 60.0, bar.bottom() - 10.0));
                self.progress(&mut sub, line, v, "mini-seek");
                self.transport(&mut sub, pos2(bar.center().x, bar.top() + 26.0), v, s, 1.0, false);
            }
            Rect::from_min_max(pos2(area.left() + 24.0, area.top()), pos2(area.right() - 24.0, area.bottom() - 90.0))
        };
        match mode {
            Mode::Queue => {
                let panel = Rect::from_min_max(col.min, pos2(col.right(), col.bottom()));
                glass(ui.painter(), panel, 22.0, t.content, true);
                let mut child = ui.new_child(egui::UiBuilder::new().max_rect(panel.shrink(1.0)).layout(egui::Layout::top_down(egui::Align::Min)));
                child.set_clip_rect(panel.shrink(1.0));
                egui::ScrollArea::vertical().id_salt("stage-queue").auto_shrink([false, false]).show(&mut child, |ui| {
                    egui::Frame::new().inner_margin(20.0).show(ui, |ui| {
                        ui.set_width(panel.width() - 42.0);
                        self.queue_list(ui, v, 200);
                    });
                });
            }
            _ => self.lyrics_column(ui, col, v),
        }
    }

    /// Liquid Lyrics' media card: the cover, the controls, progress and the song.
    fn media_card(&mut self, ui: &mut Ui, card: Rect, v: &View, s: &Snap, chrome: f32) {
        let t = th();
        let Some(tr) = v.track.clone() else { return };
        glass(ui.painter(), card, 22.0, t.glass, true);
        let art = Rect::from_min_size(card.min + vec2(14.0, 14.0), vec2(card.width() - 28.0, card.width() - 28.0));
        cover(ui, &mut self.images, tr.art.as_deref(), art, 14.0);
        let cx = card.center().x;
        let mut y = art.bottom() + 36.0;
        // Rounded glass buttons, as on the card of Liquid Lyrics.
        let liked = s.lib.is_liked(&tr.id);
        let items: [(Icon, bool, &str); 5] = [(Icon::Heart, liked, "mc-like"), (Icon::Previous, false, "mc-prev"), (if v.playing { Icon::Pause } else { Icon::Play }, false, "mc-play"), (Icon::Next, false, "mc-next"), (Icon::Devices, s.phone.is_some(), "mc-dev")];
        let step = ((card.width() - 40.0) / 5.0).min(58.0);
        let mut sub = ui.new_child(egui::UiBuilder::new().max_rect(ui.max_rect()).layout(egui::Layout::top_down(egui::Align::Min)));
        sub.multiply_opacity(chrome);
        for (i, (icon, on, id)) in items.into_iter().enumerate() {
            let c = pos2(cx + (i as f32 - 2.0) * step, y);
            let rr = Rect::from_center_size(c, vec2(42.0, 42.0));
            let resp = sub.interact(rr, Id::new(id), Sense::click()).on_hover_cursor(CursorIcon::PointingHand);
            if chrome > 0.01 {
                let play = id == "mc-play";
                let fill = if play { t.accent } else if resp.hovered() { t.fill2 } else { t.fill };
                sub.painter().rect_filled(rr, CornerRadius::same(12), fill);
                sub.painter().rect_stroke(rr, CornerRadius::same(12), egui::Stroke::new(1.0, t.edge), egui::StrokeKind::Inside);
                let col = if play { t.on_accent } else if on { t.accent } else { t.text };
                draw_icon(sub.painter(), icon, rr.shrink(13.0), col, play || icon == Icon::Previous || icon == Icon::Next || (icon == Icon::Heart && on));
            }
            if resp.clicked() && chrome > 0.5 {
                match i {
                    0 => self.acts.push(Action::Like(tr.clone(), !liked)),
                    1 => self.acts.push(Action::Previous),
                    2 => self.acts.push(Action::Toggle),
                    3 => self.acts.push(Action::Next),
                    _ => {
                        self.devices = !self.devices;
                        self.devices_at = rr.center_bottom();
                    }
                }
            }
        }
        y += 40.0;
        let bar = Rect::from_min_max(pos2(card.left() + 54.0, y - 6.0), pos2(card.right() - 54.0, y + 6.0));
        if chrome > 0.01 {
            self.progress(&mut sub, bar, v, "mc-seek");
        }
        y += 34.0;
        text_mid(ui, pos2(cx, y), &tr.title, b(17.0), t.text, card.width() - 36.0);
        if let Some(a) = &tr.album {
            text_mid(ui, pos2(cx, y + 24.0), a, b(13.5), t.text2, card.width() - 36.0);
        }
        let sub_line = v.stale.clone().unwrap_or_else(|| tr.artist.clone());
        text_mid(ui, pos2(cx, y + if tr.album.is_some() { 44.0 } else { 24.0 }), &sub_line, r(13.0), t.accent, card.width() - 36.0);
    }

    /// The lyrics, gliding to the sung line.
    fn lyrics_column(&mut self, ui: &mut Ui, col: Rect, v: &View) {
        let t = th();
        let Some(tr) = v.track.clone() else {
            ui.painter().text(col.center(), Align2::CENTER_CENTER, "Nothing is playing", b(24.0), t.text);
            return;
        };
        let lines = match self.lyric_lines(v) {
            None => {
                // Placeholder lines while the lyrics are searched for.
                let ph = (ui.input(|i| i.time) as f32 * 1.4).sin() * 0.5 + 0.5;
                for k in 0..5 {
                    let w = col.width() * [0.62, 0.8, 0.5, 0.72, 0.4][k];
                    let rr = Rect::from_min_size(pos2(col.left(), col.top() + col.height() * 0.25 + k as f32 * 64.0), vec2(w, 34.0));
                    ui.painter().rect_filled(rr, CornerRadius::same(10), fade(t.text, 0.06 + 0.05 * ph));
                }
                ui.ctx().request_repaint_after(Duration::from_millis(50));
                return;
            }
            Some(Err(e)) => {
                text_mid(ui, col.center(), &format!("No lyrics: {e}"), b(20.0), t.text2, col.width());
                return;
            }
            Some(Ok(l)) if l.is_empty() => {
                text_mid(ui, col.center() - vec2(0.0, 16.0), "No lyrics for this song", b(26.0), t.text, col.width());
                text_mid(ui, col.center() + vec2(0.0, 18.0), "The lyrics sources on this PC have none for it.", r(15.0), t.text2, col.width());
                return;
            }
            Some(Ok(l)) => l,
        };
        let size = (col.width() * 0.058).min(col.height() * 0.06).clamp(26.0, 56.0).round();
        let center = self.look.lyrics_align == "center";
        let style = self.look.lyrics_style.clone();
        let key = format!("{}|{}|{}|{}|{}|{}", tr.id, col.width() as i32, size, center, self.look.romanize, lines.len());
        let romanize = self.look.romanize;
        let mut view = std::mem::take(&mut self.lyric_view);
        view.layout(ui, &lines, col.width(), size, center, romanize, key);

        // Follow the song, unless the user scrolled a moment ago.
        let pos = v.pos_ms + 150;
        let active = view.active(pos);
        let now = Instant::now();
        let dt = view.last.map_or(0.016, |l| (now - l).as_secs_f32().min(0.1));
        view.last = Some(now);
        let hovered = ui.rect_contains_pointer(col);
        let wheel = if hovered { ui.input(|i| i.smooth_scroll_delta.y) } else { 0.0 };
        if wheel != 0.0 {
            view.scroll -= wheel;
            view.manual = Some(now + Duration::from_secs(3));
        }
        let following = view.manual.is_none_or(|m| now > m);
        let anchor = col.height() * 0.3;
        let target = match active {
            Some(i) => view.rows[i].top - anchor,
            None => {
                let next = view.rows.iter().position(|r| r.start.is_some_and(|s| s > pos));
                match (view.timed, next) {
                    (true, Some(n)) => view.rows[n].top - anchor,
                    (true, None) => view.total - anchor,
                    _ => view.scroll,
                }
            }
        };
        if following && view.timed {
            let k = if t.motion { 1.0 - (-dt / 0.16).exp() } else { 1.0 };
            view.scroll += (target - view.scroll) * k;
            if (target - view.scroll).abs() > 0.5 {
                ui.ctx().request_repaint_after(Duration::from_millis(16));
            }
        }
        view.scroll = view.scroll.clamp(-col.height() * 0.3, (view.total - col.height() * 0.3).max(0.0));
        if !view.timed {
            text_line(ui, pos2(col.left(), col.top() + 8.0), "These lyrics are not timed", r(13.0), t.text3, col.width());
        }

        let p = ui.painter().with_clip_rect(col.expand2(vec2(40.0, 0.0)));
        let font = b(size);
        let calm = style == "calm";
        let words_on = style == "words";
        for (i, row) in view.rows.iter().enumerate() {
            let y = col.top() + row.top - view.scroll;
            if y > col.bottom() || y + row.height < col.top() {
                continue;
            }
            // Fade near the top and bottom, as Liquid Lyrics masks its list.
            let mid = (y + row.height / 2.0 - col.top()) / col.height();
            let edge = smoothstep(-0.02, 0.14, mid) * (1.0 - smoothstep(0.80, 1.02, mid));
            if edge <= 0.01 {
                continue;
            }
            let is_active = active == Some(i);
            let act = ui.ctx().animate_bool_with_time(Id::new(("ly-act", &view.key, i)), is_active, if t.motion { 0.45 } else { 0.0 });
            let dim = if calm { 0.22 } else if view.timed { 0.32 } else { 0.85 };
            let hit = Rect::from_min_size(pos2(col.left() - 16.0, y - 8.0), vec2(col.width() + 32.0, row.height + 16.0));
            let resp = ui.interact(hit, Id::new(("ly-row", i)), if row.start.is_some() { Sense::click() } else { Sense::hover() });
            if resp.hovered() && view.timed {
                p.rect_filled(hit, CornerRadius::same(14), fade(t.text, 0.06 * edge));
                ui.ctx().set_cursor_icon(CursorIcon::PointingHand);
            }
            if resp.clicked() {
                if let Some(at) = row.start {
                    self.acts.push(Action::Seek(at));
                    view.manual = None;
                }
            }
            let lift = act * 2.0;
            match &row.kind {
                RowKind::Dots => {
                    let (start, end) = (row.start.unwrap_or(0), row.end.max(1));
                    let prog = if is_active { ((pos.saturating_sub(start)) as f32 / (end - start).max(1) as f32).clamp(0.0, 1.0) } else if pos >= end { 1.0 } else { 0.0 };
                    let breathe = if is_active && t.motion { 1.0 + 0.12 * (ui.input(|i| i.time) as f32 * 3.0).sin() } else { 1.0 };
                    let rad = size * 0.14 * breathe;
                    let x0 = if center { col.center().x - size * 0.6 } else { col.left() + rad };
                    for k in 0..3 {
                        let lit = smoothstep(k as f32 / 3.0, (k + 1) as f32 / 3.0, prog);
                        let a = (dim + (1.0 - dim) * lit * act.max(0.3)) * edge;
                        p.circle_filled(pos2(x0 + k as f32 * size * 0.6, y + row.height / 2.0), rad, fade(t.text, a));
                    }
                    if is_active {
                        ui.ctx().request_repaint_after(Duration::from_millis(33));
                    }
                }
                RowKind::Text { words, roman, roman_y, timed } => {
                    let word_fill = *timed && words_on && (is_active || act > 0.01);
                    for w in words {
                        let at = pos2(col.left() + w.x, y + w.y - lift);
                        let g = ui.fonts_mut(|f| f.layout_no_wrap(w.text.clone(), font.clone(), Color32::WHITE));
                        let base = fade(t.text, dim * edge);
                        if word_fill && is_active {
                            let f = ((pos as f32 - w.at as f32) / (w.end - w.at).max(1) as f32).clamp(0.0, 1.0);
                            let wl = if t.motion { f.min(1.0) * 2.0 } else { 0.0 };
                            let at = at - vec2(0.0, wl);
                            p.galley_with_override_text_color(at, g.clone(), base);
                            if f > 0.0 {
                                let bright = fade(t.text, edge);
                                if f >= 1.0 {
                                    p.galley_with_override_text_color(at, g.clone(), bright);
                                } else {
                                    // The fill, with a soft edge.
                                    let fx = at.x + w.w * f;
                                    let soft = (w.w * 0.25).min(14.0);
                                    let clip = p.clip_rect();
                                    let full = Rect::from_min_max(pos2(at.x - 4.0, at.y - size), pos2(fx, at.y + size * 2.0));
                                    p.with_clip_rect(clip.intersect(full)).galley_with_override_text_color(at, g.clone(), bright);
                                    for k in 0..3 {
                                        let a0 = fx + soft * k as f32 / 3.0;
                                        let band = Rect::from_min_max(pos2(a0, at.y - size), pos2(a0 + soft / 3.0, at.y + size * 2.0));
                                        let c = mix(base, bright, 1.0 - (k as f32 + 0.5) / 3.0);
                                        p.with_clip_rect(clip.intersect(band)).galley_with_override_text_color(at, g.clone(), c);
                                    }
                                }
                            }
                        } else {
                            // Whole lines: lit while sung, fading in and out.
                            let a = if view.timed { dim + (1.0 - dim) * act } else { dim };
                            let c = fade(t.text, a * edge);
                            if act > 0.5 && !calm && t.motion && view.timed {
                                // A faint glow around the sung line.
                                let glow = fade(mix(t.text, t.accent, 0.3), 0.07 * act * edge);
                                for d in [vec2(-1.5, 0.0), vec2(1.5, 0.0), vec2(0.0, -1.5), vec2(0.0, 1.5)] {
                                    p.galley_with_override_text_color(at + d, g.clone(), glow);
                                }
                            }
                            p.galley_with_override_text_color(at, g, c);
                        }
                    }
                    if let Some(rm) = roman {
                        let mut job = egui::text::LayoutJob::simple(rm.clone(), r(size * 0.5), Color32::WHITE, col.width());
                        job.wrap.max_rows = 3;
                        if center {
                            job.halign = egui::Align::Center;
                        }
                        let g = ui.fonts_mut(|f| f.layout_job(job));
                        let a = if is_active || !view.timed { 0.78 } else { 0.3 };
                        let x = if center { col.center().x } else { col.left() };
                        p.galley_with_override_text_color(pos2(x, y + roman_y - lift), g, fade(t.text, a * edge));
                    }
                }
            }
        }
        // Back to the sung line, when scrolled away.
        if !following && view.timed {
            let c = pos2(col.center().x, col.bottom() - 26.0);
            let label = "Back to the song";
            let w = text_width(ui, label, b(13.0)) + 32.0;
            let rr = Rect::from_center_size(c, vec2(w, 34.0));
            let resp = ui.interact(rr, Id::new("ly-back"), Sense::click()).on_hover_cursor(CursorIcon::PointingHand);
            glass(ui.painter(), rr, 17.0, t.thin, true);
            ui.painter().text(rr.center(), Align2::CENTER_CENTER, label, b(13.0), t.text);
            if resp.clicked() {
                view.manual = None;
            }
            ui.ctx().request_repaint_after(Duration::from_millis(250));
        }
        self.lyric_view = view;
    }
}

#[allow(dead_code)]
fn _font(f: FontId) -> FontId {
    f
}

#[cfg(test)]
mod tests {
    use super::split_keep_spaces;

    #[test]
    fn splits_words_with_their_spaces() {
        assert_eq!(split_keep_spaces("a bc  d"), vec!["a ", "bc ", " ", "d"]);
    }
}
