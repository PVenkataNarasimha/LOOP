//! The floating player, the Up Next panel and the device picker.
use super::kit::{self, b, cover, cover_lifted, draw_icon, r, text_line, text_mid, time, Icon};
use super::stage::Mode;
use super::theme::{fade, glass, mix, ramp, th};
use super::{Screen, Snap, PANEL_R};
use crate::core::{Action, Place, View};
use egui::{pos2, vec2, Align2, Color32, CornerRadius, CursorIcon, Id, Pos2, Rect, Response, Sense, Ui};

/// The player's height, as in LiquidMusic.
pub const PILL_H: f32 = 76.0;

impl Screen {
    /// The player: a glass capsule floating over the bottom of the page.
    /// Buttons on the left, an LCD-style display with the cover and song in
    /// the middle, lyrics, queue, devices and volume on the right, and the
    /// progress across the whole capsule below. On narrow windows the extra
    /// buttons go first, so the song always has room.
    pub(super) fn player_pill(&mut self, ctx: &egui::Context, v: &View, s: &Snap) {
        let c = self.content;
        let wide = self.look.player == "wide";
        let pw = if wide { c.width() - 32.0 } else { (c.width() - 32.0).min(820.0) };
        let pill = Rect::from_center_size(pos2(c.center().x, c.bottom() - 16.0 - PILL_H / 2.0), vec2(pw, PILL_H));
        egui::Area::new(Id::new("pill")).order(egui::Order::Foreground).fixed_pos(pill.min).show(ctx, |ui| {
            ui.allocate_exact_size(pill.size(), Sense::click());
            self.pill_body(ui, pill, v, s, wide);
        });
    }

    fn pill_body(&mut self, ui: &mut Ui, pill: Rect, v: &View, s: &Snap, wide: bool) {
        let t = th();
        let p = ui.painter().clone();
        let radius = PILL_H / 2.0;
        // Thicker than the panels: it floats over covers, with no blur behind.
        glass(&p, pill, radius, mix(t.content, t.thin, 0.65), true);
        let w = pill.width();
        let row = Rect::from_min_max(pos2(pill.left() + 26.0, pill.top() + 7.0), pos2(pill.right() - 26.0, pill.bottom() - 7.0 - 16.0));
        let cy = row.center().y;

        // Left: previous, play / pause, next.
        let mut x = row.left();
        let prev = Rect::from_center_size(pos2(x + 14.0, cy), vec2(32.0, 32.0));
        if kit::icon_button(ui, prev, Icon::Previous, false, true, "prev", "Previous").clicked() {
            self.acts.push(Action::Previous);
        }
        let pc = pos2(x + 52.0, cy);
        let pr = Rect::from_center_size(pc, vec2(38.0, 38.0));
        let presp = ui.interact(pr, Id::new("play"), Sense::click()).on_hover_cursor(CursorIcon::PointingHand);
        let grow = ui.ctx().animate_bool_with_time(presp.id.with("g"), presp.hovered(), 0.12);
        let (disc, icon_c) = if t.dark { (Color32::WHITE, Color32::BLACK) } else { (Color32::BLACK, Color32::WHITE) };
        p.circle_filled(pc, 18.0 + grow * 1.5, disc);
        draw_icon(&p, if v.playing { Icon::Pause } else { Icon::Play }, pr.shrink(11.0), icon_c, true);
        if presp.clicked() {
            self.acts.push(Action::Toggle);
        }
        let next = Rect::from_center_size(pos2(x + 90.0, cy), vec2(32.0, 32.0));
        if kit::icon_button(ui, next, Icon::Next, false, true, "next", "Next").clicked() {
            self.acts.push(Action::Next);
        }
        x += 110.0;

        // Right: which extras fit.
        let here = v.place == Place::Here;
        let show_vol = here && w >= 720.0;
        let show_dev = w >= 560.0;
        let show_lyr = w >= 500.0;
        let mut extras: Vec<(Icon, bool, &str, &str)> = vec![];
        if show_lyr {
            extras.push((Icon::Lyrics, false, "lyrics", "Lyrics"));
        }
        extras.push((Icon::Queue, self.queue == Some(true), "queue", "Up next"));
        if show_dev {
            extras.push((Icon::Devices, s.phone.is_some() || self.devices, "devices", "Connect to a device"));
        }
        extras.push((Icon::Expand, false, "expand", "Now Playing"));
        let vol_w = if show_vol { 112.0 } else { 0.0 };
        let extra_w = extras.len() as f32 * 34.0 + vol_w;
        let mut ex = row.right() - extra_w;
        for (icon, on, id, tip) in extras {
            let r = Rect::from_center_size(pos2(ex + 17.0, cy), vec2(32.0, 32.0));
            ex += 34.0;
            let resp = kit::icon_button(ui, r, icon, on, false, id, tip);
            if resp.clicked() {
                match id {
                    "lyrics" => self.toggle_stage(Mode::Lyrics),
                    "queue" => {
                        let open = self.queue.unwrap_or(ui.ctx().content_rect().width() >= 1500.0);
                        self.queue = Some(!open);
                        if ui.ctx().content_rect().width() < 1100.0 {
                            self.toggle_stage(Mode::Queue);
                        }
                    }
                    "devices" => {
                        self.devices = !self.devices;
                        self.devices_at = r.center_top();
                    }
                    _ => self.toggle_stage(Mode::Art),
                }
            }
        }
        if show_vol {
            let ic = Rect::from_center_size(pos2(ex + 12.0, cy), vec2(18.0, 18.0));
            draw_icon(&p, if s.volume <= 0.01 { Icon::Mute } else { Icon::Volume }, ic, t.text2, false);
            let track = Rect::from_min_max(pos2(ex + 28.0, cy - 2.0), pos2(ex + 28.0 + 80.0, cy + 2.0));
            let (moved, _) = kit::slider(ui, track, s.volume, "vol", t.text);
            if let Some(vol) = moved {
                if (vol - s.volume).abs() > 0.005 {
                    self.acts.push(Action::Volume(vol));
                }
            }
        }

        // Middle: the display.
        let mut lcd = Rect::from_min_max(pos2(x + 8.0, row.top()), pos2(row.right() - extra_w - 10.0, row.bottom()));
        if wide && lcd.width() > 720.0 {
            lcd = Rect::from_center_size(pos2(pill.center().x, cy), vec2(720.0, lcd.height()));
        }
        self.lcd(ui, lcd, v, s);

        // Progress along the bottom; click or drag to seek.
        let bar = Rect::from_min_max(pos2(pill.left() + 26.0 + 44.0, pill.bottom() - 7.0 - 16.0), pos2(pill.right() - 26.0 - 44.0, pill.bottom() - 7.0));
        self.progress(ui, bar, v, "seek");
    }

    /// The LCD: cover, song and artist, like; tinted with the cover's colour
    /// from the left. Clicking it opens Now Playing.
    fn lcd(&mut self, ui: &mut Ui, lcd: Rect, v: &View, s: &Snap) {
        let t = th();
        let p = ui.painter().clone();
        let cr = CornerRadius::same(12);
        let resp = ui.interact(lcd, Id::new("lcd"), Sense::click()).on_hover_cursor(CursorIcon::PointingHand);
        p.rect_filled(lcd, cr, if resp.hovered() { t.fill2 } else { t.fill });
        let left = Rect::from_min_size(lcd.min, vec2(lcd.width() * 0.75, lcd.height()));
        ramp(&p, left, CornerRadius { nw: 12, sw: 12, ne: 0, se: 0 }, fade(t.accent, if t.dark { 0.42 } else { 0.22 }), false);
        p.rect_stroke(lcd, cr, egui::Stroke::new(1.0, t.edge), egui::StrokeKind::Inside);
        let Some(tr) = &v.track else {
            p.text(lcd.center(), Align2::CENTER_CENTER, "Nothing playing", r(12.5), t.text2);
            return;
        };
        let pic = Rect::from_min_size(pos2(lcd.left() + 5.0, lcd.center().y - 18.0), vec2(36.0, 36.0));
        cover(ui, &mut self.images, tr.art.as_deref(), pic, 6.0);
        let heart = Rect::from_center_size(pos2(lcd.right() - 20.0, lcd.center().y), vec2(28.0, 28.0));
        let mid = (pic.right() + heart.left()) / 2.0;
        let tw = heart.left() - pic.right() - 14.0;
        text_mid(ui, pos2(mid, lcd.center().y - 9.0), &tr.title, b(13.0), t.text, tw);
        let place = match (&v.stale, v.place, &s.phone) {
            _ if v.loading => "Loading…".to_string(),
            (Some(st), _, _) => st.clone(),
            (None, Place::Phone, Some(n)) => format!("{}  ·  on {n}", tr.artist),
            _ => tr.artist.clone(),
        };
        text_mid(ui, pos2(mid, lcd.center().y + 9.0), &place, r(12.0), t.text2, tw);
        let liked = s.lib.is_liked(&tr.id);
        let hr = ui.interact(heart, Id::new("bar-like"), Sense::click());
        draw_icon(&p, Icon::Heart, heart.shrink(7.0), if liked { t.accent } else if hr.hovered() { t.text } else { t.text2 }, liked);
        if hr.on_hover_text(if liked { "Remove from Liked songs" } else { "Save to Liked songs" }).on_hover_cursor(CursorIcon::PointingHand).clicked() {
            self.acts.push(Action::Like(tr.clone(), !liked));
        } else if resp.on_hover_text("Now Playing").clicked() {
            self.toggle_stage(Mode::Art);
        }
    }

    /// A progress line with the times at its ends; click or drag to seek.
    pub(super) fn progress(&mut self, ui: &mut Ui, bar: Rect, v: &View, id: &str) {
        let t = th();
        let dur = v.dur_ms.max(1) as f32;
        let can = v.stale.is_none() && v.dur_ms > 0;
        let shown = self.seeking.unwrap_or(v.pos_ms as f32).min(dur);
        let frac = if v.dur_ms > 0 { shown / dur } else { 0.0 };
        let track = Rect::from_center_size(bar.center(), vec2(bar.width(), 4.0));
        if can {
            let (moved, ended) = kit::slider(ui, track, frac, id, t.accent);
            if let Some(f) = moved {
                self.seeking = Some(f * dur);
            }
            if ended {
                if let Some(f) = moved {
                    self.acts.push(Action::Seek((f * dur) as u64));
                }
                self.seeking = None;
            }
        } else {
            let p = ui.painter();
            p.rect_filled(track, CornerRadius::same(2), t.fill2);
        }
        let p = ui.painter();
        p.text(pos2(bar.left() - 8.0, bar.center().y), Align2::RIGHT_CENTER, time(shown as u64), r(11.0), t.text2);
        p.text(pos2(bar.right() + 8.0, bar.center().y), Align2::LEFT_CENTER, time(v.dur_ms), r(11.0), t.text2);
    }

    // ---- Up Next ------------------------------------------------------------------

    /// Up Next: the cover, the song, a few lines of lyrics and what plays next.
    pub(super) fn side_panel(&mut self, ui: &mut Ui, rect: Rect, v: &View, s: &Snap) {
        let t = th();
        glass(ui.painter(), rect, PANEL_R, t.content, true);
        let lines = self.lyric_lines(v);
        let mut child = ui.new_child(egui::UiBuilder::new().max_rect(rect.shrink(1.0)).layout(egui::Layout::top_down(egui::Align::Min)));
        child.set_clip_rect(rect.shrink(1.0));
        egui::ScrollArea::vertical().id_salt("side").auto_shrink([false, false]).show(&mut child, |ui| {
            egui::Frame::new().inner_margin(16.0).show(ui, |ui| {
                let w = rect.width() - 34.0;
                ui.set_width(w);
                let Some(tr) = v.track.clone() else {
                    kit::empty_state(ui, Icon::Note, "Nothing playing", "Play something here or on your phone.");
                    return;
                };
                let (art, resp) = ui.allocate_exact_size(vec2(w, w), Sense::click());
                cover_lifted(ui, &mut self.images, tr.art.as_deref(), art, 14.0);
                if resp.on_hover_cursor(CursorIcon::PointingHand).on_hover_text("Now Playing").clicked() {
                    self.toggle_stage(Mode::Art);
                }
                ui.add_space(14.0);
                let (head, _) = ui.allocate_exact_size(vec2(w, 54.0), Sense::hover());
                text_line(ui, pos2(head.left(), head.top() + 16.0), &tr.title, b(22.0), t.text, w - 40.0);
                let sub = v.stale.clone().unwrap_or_else(|| tr.artist.clone());
                text_line(ui, pos2(head.left(), head.top() + 42.0), &sub, b(14.0), t.accent, w - 40.0);
                let heart = Rect::from_center_size(pos2(head.right() - 14.0, head.top() + 26.0), vec2(30.0, 30.0));
                let liked = s.lib.is_liked(&tr.id);
                if kit::icon_button(ui, heart, Icon::Heart, liked, liked, "side-like", "").clicked() {
                    self.acts.push(Action::Like(tr.clone(), !liked));
                }
                ui.add_space(14.0);

                // A few lines of lyrics, the sung one lit.
                if let Some(Ok(lines)) = &lines {
                    if !lines.is_empty() {
                        let pos = v.pos_ms + 250;
                        let cur = lines.iter().rposition(|l| l.at_ms.is_some_and(|a| a <= pos));
                        let from = cur.unwrap_or(0).saturating_sub(1);
                        let resp = egui::Frame::new()
                            .fill(fade(t.accent, if t.dark { 0.30 } else { 0.18 }))
                            .stroke(egui::Stroke::new(1.0, t.edge))
                            .corner_radius(CornerRadius::same(16))
                            .inner_margin(16.0)
                            .show(ui, |ui| {
                                ui.set_width(ui.available_width());
                                ui.horizontal(|ui| {
                                    let (ir, _) = ui.allocate_exact_size(vec2(16.0, 16.0), Sense::hover());
                                    draw_icon(ui.painter(), Icon::Lyrics, ir, t.text, false);
                                    ui.label(egui::RichText::new("Lyrics").font(b(13.5)).color(t.text));
                                });
                                ui.add_space(6.0);
                                for (k, l) in lines.iter().enumerate().skip(from).take(4) {
                                    let c = if Some(k) == cur { t.text } else { fade(t.text, 0.4) };
                                    let text = if l.text.is_empty() { "♪" } else { l.text.as_str() };
                                    ui.add(egui::Label::new(egui::RichText::new(text).font(b(17.0)).color(c)).wrap());
                                    ui.add_space(2.0);
                                }
                            })
                            .response
                            .interact(Sense::click());
                        if resp.on_hover_text("Open lyrics").on_hover_cursor(CursorIcon::PointingHand).clicked() {
                            self.toggle_stage(Mode::Lyrics);
                        }
                        ui.add_space(14.0);
                    }
                }
                self.queue_list(ui, v, 40);
            });
        });
    }

    /// The songs after this one.
    pub(super) fn queue_list(&mut self, ui: &mut Ui, v: &View, max: usize) {
        let t = th();
        ui.label(egui::RichText::new("Next in queue").font(b(15.0)).color(t.text));
        ui.add_space(6.0);
        let mut any = false;
        for (i, tr) in v.up_next().take(max) {
            any = true;
            let (row, resp) = ui.allocate_exact_size(vec2(ui.available_width(), 54.0), Sense::click());
            if !ui.is_rect_visible(row) {
                continue;
            }
            if resp.hovered() {
                ui.painter().rect_filled(row, CornerRadius::same(10), t.fill);
            }
            let pic = Rect::from_min_size(row.min + vec2(6.0, 7.0), vec2(40.0, 40.0));
            cover(ui, &mut self.images, tr.art.as_deref(), pic, 6.0);
            let tw = row.right() - pic.right() - 20.0;
            text_line(ui, pos2(pic.right() + 12.0, row.center().y - 9.0), &tr.title, b(13.5), t.text, tw);
            text_line(ui, pos2(pic.right() + 12.0, row.center().y + 10.0), &tr.artist, r(12.0), t.text2, tw);
            if resp.secondary_clicked() {
                self.menu = Some((tr.clone(), ui.ctx().pointer_interact_pos().unwrap_or(row.center())));
            }
            if resp.on_hover_cursor(CursorIcon::PointingHand).on_hover_text("Play from here").clicked() {
                self.acts.push(Action::Jump(i));
            }
        }
        if !any {
            ui.label(egui::RichText::new("Nothing after this song.").color(t.text2));
        }
    }

    // ---- Devices ---------------------------------------------------------------------

    /// Where the music plays: this PC or the phone, and pairing.
    pub(super) fn device_picker(&mut self, ctx: &egui::Context, v: &View, s: &Snap) {
        let t = th();
        let screen = ctx.content_rect();
        let w = 330.0;
        let a = self.devices_at;
        let below = a.y < screen.center().y;
        let x = (a.x - w / 2.0).clamp(screen.left() + 12.0, screen.right() - w - 12.0);
        let (pos, pivot) = if below { (pos2(x, a.y + 10.0), Align2::LEFT_TOP) } else { (pos2(x, a.y - 12.0), Align2::LEFT_BOTTOM) };
        let area = egui::Area::new(Id::new("devices")).order(egui::Order::Foreground).pivot(pivot).fixed_pos(pos).show(ctx, |ui| {
            let idx = ui.painter().add(egui::Shape::Noop);
            let resp = egui::Frame::new().inner_margin(16.0).show(ui, |ui| {
                ui.set_width(w - 32.0);
                ui.label(egui::RichText::new("Connect to a device").font(b(17.0)).color(t.text));
                ui.add_space(10.0);
                let here = v.place == Place::Here;
                if device_row(ui, Icon::Computer, "This PC", if here { "Listening here" } else { "Play here" }, here).clicked() && !here {
                    self.acts.push(Action::PlayHere);
                    self.devices = false;
                }
                match &s.phone {
                    Some(n) => {
                        let on = !here;
                        let sub = if on {
                            "Listening on this phone"
                        } else if s.taking {
                            "Moving…"
                        } else {
                            "Play on the phone"
                        };
                        if device_row(ui, Icon::Phone, n, sub, on).clicked() && !on {
                            self.acts.push(Action::SendToPhone);
                            self.devices = false;
                        }
                    }
                    None => {
                        for n in &s.paired {
                            device_row(ui, Icon::Phone, n, "Not nearby. Open LOOP on it, same Wi-Fi.", false);
                        }
                    }
                }
                ui.add_space(10.0);
                let label = if s.paired.is_empty() { "Pair a phone" } else { "Pair another phone" };
                if kit::glass_button(ui, label).clicked() {
                    self.devices = false;
                    self.open(super::Page::Pair);
                }
            });
            let rect = resp.response.rect;
            let shape = glass_shape(rect, &t);
            ui.painter().set(idx, shape);
            ui.painter().rect_stroke(rect, CornerRadius::same(16), egui::Stroke::new(1.0, t.edge), egui::StrokeKind::Inside);
        });
        // Clicking elsewhere closes it (the buttons that open it toggle it).
        let near = |p: Pos2| p.distance(a) < 24.0;
        let clicked_out = ctx.input(|i| i.pointer.any_pressed()) && ctx.pointer_interact_pos().is_some_and(|p| !area.response.rect.contains(p) && !near(p));
        if clicked_out || ctx.input(|i| i.key_pressed(egui::Key::Escape)) {
            self.devices = false;
        }
    }
}

/// A menu's glass as one shape (painted under content laid out later).
fn glass_shape(rect: Rect, t: &super::theme::Theme) -> egui::Shape {
    egui::Shape::Vec(vec![
        egui::Shadow { offset: [0, 10], blur: 40, spread: 0, color: t.shadow }.as_shape(rect, CornerRadius::same(16)).into(),
        egui::Shape::rect_filled(rect, CornerRadius::same(16), t.thin),
    ])
}

fn device_row(ui: &mut Ui, icon: Icon, name: &str, sub: &str, on: bool) -> Response {
    let t = th();
    let (rect, resp) = ui.allocate_exact_size(vec2(ui.available_width(), 56.0), Sense::click());
    let p = ui.painter();
    if on {
        p.rect_filled(rect, CornerRadius::same(10), t.accent_soft(0.16));
    } else if resp.hovered() {
        p.rect_filled(rect, CornerRadius::same(10), t.fill);
    }
    let c = if on { t.accent } else { t.text };
    draw_icon(p, icon, Rect::from_center_size(pos2(rect.left() + 26.0, rect.center().y), vec2(24.0, 24.0)), c, false);
    let w = rect.width() - 64.0;
    text_line(ui, pos2(rect.left() + 52.0, rect.center().y - 9.0), name, b(14.5), c, w);
    text_line(ui, pos2(rect.left() + 52.0, rect.center().y + 11.0), sub, r(12.5), t.text2, w);
    if on {
        draw_icon(ui.painter(), Icon::Bars, Rect::from_center_size(pos2(rect.right() - 20.0, rect.center().y), vec2(14.0, 14.0)), t.accent, true);
    }
    resp.on_hover_cursor(CursorIcon::PointingHand)
}

#[allow(dead_code)]
fn _unused() -> Color32 {
    mix(Color32::WHITE, Color32::BLACK, 0.5)
}
