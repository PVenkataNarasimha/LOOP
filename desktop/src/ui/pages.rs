//! The pages inside the glass content panel: Home, Search, Library, the
//! song lists, LOOP Wrapped, Settings and pairing.
use super::kit::{self, b, cover, cover_lifted, draw_icon, r, section, text_line, text_mid, text_width, time, Icon, Swatch};
use super::theme::{fade, glass, mix, th};
use super::{page_tint, spawn, tracks_as_items, Page, Screen, Snap};
use crate::browse::{Collection, Item, Kind, Shelf};
use crate::core::{self, Action, View};
use crate::model::{Look, Stats, Track};
use crate::{link, sources};
type Choices<'a> = &'a [(&'a str, &'a str)];

use egui::{pos2, vec2, Align2, Color32, CornerRadius, CursorIcon, Id, Rect, RichText, Sense, Stroke, Ui};
use std::sync::Arc;
use std::time::Duration;

/// Where a shelf is scrolled to, and where its arrows take it.
#[derive(Clone, Copy, Default)]
pub struct ShelfScroll {
    target: Option<f32>,
    now: f32,
    max: f32,
}

/// The local time: (hour, weekday 0 = Sunday, day, month).
fn local_time() -> (u16, u16, u16, u16) {
    use windows_sys::Win32::System::SystemInformation::GetLocalTime;
    // SAFETY: GetLocalTime fills the struct it is given.
    let st = unsafe {
        let mut st = std::mem::zeroed();
        GetLocalTime(&mut st);
        st
    };
    (st.wHour, st.wDayOfWeek, st.wDay, st.wMonth)
}

const MONTHS: [&str; 12] = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
const DAYS: [&str; 7] = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];

struct Head<'a> {
    label: &'a str,
    title: &'a str,
    sub: String,
    art: Option<String>,
    swatch: Option<(Swatch, Icon)>,
    round: bool,
}

impl Screen {
    pub(super) fn page_body(&mut self, ui: &mut Ui, v: &View, s: &Snap, rise: f32) {
        let page = self.page.clone();
        let content = ui.max_rect();
        // Page colours, from the cover of what the page shows.
        let tint = match &page {
            Page::Open { art, .. } => self.images.tone(art.as_deref()),
            Page::PhoneList(id) => {
                let art = s.lib.playlists.iter().find(|p| &p.id == id).and_then(|p| p.art.clone().or_else(|| p.tracks.first().and_then(|t| t.art.clone())));
                self.images.tone(art.as_deref())
            }
            Page::Liked => Some(Color32::from_rgb(0x5a, 0x3f, 0xd8)),
            Page::Recent => Some(Color32::from_rgb(0xec, 0x55, 0x62)),
            Page::Most => Some(Color32::from_rgb(0x3f, 0xb8, 0x8e)),
            Page::Wrapped => Some(Color32::from_rgb(0xb0, 0x2b, 0xb0)),
            Page::Home => Some(th().accent),
            _ => None,
        };
        if let Some(c) = tint {
            let h = if matches!(page, Page::Home) { 220.0 } else { 380.0 };
            let k = if matches!(page, Page::Home) { 0.45 } else { 1.0 };
            page_tint(ui, content, fade(c, k), h);
        }
        let pad = if content.width() > 1300.0 { 40 } else { 28 };
        egui::ScrollArea::vertical().id_salt(page.salt()).auto_shrink([false, false]).show(ui, |ui| {
            let m = egui::Frame::new().inner_margin(egui::Margin { left: pad, right: pad, top: 24 + rise as i8, bottom: 120 });
            m.show(ui, |ui| {
                ui.set_width(ui.available_width());
                match page {
                    Page::Home => self.home(ui, s),
                    Page::Search => self.search(ui, s),
                    Page::Library => self.library(ui, s),
                    Page::Liked => {
                        let list = s.lib.liked.clone();
                        let head = Head { label: "Playlist", title: "Liked songs", sub: format!("{} songs · from your phone", list.len()), art: None, swatch: Some((Swatch::Liked, Icon::Heart)), round: false };
                        self.collection(ui, v, s, head, &list, &[]);
                        if list.is_empty() {
                            kit::empty_state(ui, Icon::Heart, "No liked songs yet", "Songs you like on your phone or here show up in this list.");
                        }
                    }
                    Page::Recent => {
                        let list = s.lib.recent.clone();
                        let head = Head { label: "History", title: "Recently played", sub: format!("{} songs · from your phone", list.len()), art: None, swatch: Some((Swatch::Recent, Icon::Clock)), round: false };
                        self.collection(ui, v, s, head, &list, &[]);
                        if list.is_empty() {
                            kit::empty_state(ui, Icon::Clock, "Nothing played yet", "Songs you play on your phone appear here.");
                        }
                    }
                    Page::Most => {
                        let list = s.lib.most.clone();
                        let head = Head { label: "History", title: "Most played", sub: format!("{} songs · from your phone", list.len()), art: None, swatch: Some((Swatch::Most, Icon::Chart)), round: false };
                        self.collection(ui, v, s, head, &list, &[]);
                        if list.is_empty() {
                            kit::empty_state(ui, Icon::Chart, "Nothing counted yet", "Songs you play twice or more on your phone appear here.");
                        }
                    }
                    Page::Wrapped => self.wrapped(ui, s),
                    Page::PhoneList(id) => match s.lib.playlists.iter().find(|p| p.id == id) {
                        Some(p) => {
                            let art = p.art.clone().or_else(|| p.tracks.first().and_then(|t| t.art.clone()));
                            let head = Head { label: "Playlist", title: &p.name, sub: format!("{} songs · from your phone", p.tracks.len()), art, swatch: None, round: false };
                            self.collection(ui, v, s, head, &p.tracks, &[]);
                        }
                        None => kit::empty_state(ui, Icon::Library, "Not on your phone any more", "This playlist was removed on your phone."),
                    },
                    Page::Open { kind, title, art, job, .. } => {
                        let g = job.lock().unwrap();
                        match &*g {
                            None => {
                                drop(g);
                                let c = Collection { title: title.clone(), art: art.clone(), ..Default::default() };
                                self.collection_page(ui, v, s, &kind, &c);
                                ui.add_space(30.0);
                                ui.vertical_centered(|ui| ui.spinner());
                            }
                            Some(Ok(c)) => {
                                let mut c = c.clone();
                                drop(g);
                                if c.title.is_empty() {
                                    c.title = title.clone();
                                }
                                if c.art.is_none() {
                                    c.art = art.clone();
                                }
                                self.collection_page(ui, v, s, &kind, &c);
                            }
                            Some(Err(e)) => {
                                let e = e.clone();
                                drop(g);
                                kit::title(ui, &title, 34.0);
                                kit::empty_state(ui, Icon::Disc, "Could not open this", &e);
                            }
                        }
                    }
                    Page::Shelf(shelf) => {
                        kit::title(ui, &shelf.title, 34.0);
                        ui.add_space(14.0);
                        self.grid(ui, &shelf.items);
                    }
                    Page::Settings => self.settings(ui, v, s),
                    Page::Pair => self.pairing(ui, s),
                }
            });
        });
    }

    // ---- Home --------------------------------------------------------------------

    fn home(&mut self, ui: &mut Ui, s: &Snap) {
        let t = th();
        // Shelves from the sources, fetched once (again when sources change).
        let n = s.sources.len();
        if n > 0 && self.home.as_ref().is_none_or(|h| h.0 != n) {
            self.home = Some((n, spawn(crate::browse::home)));
            self.charts = Some((n, spawn(|| Ok(crate::browse::charts()))));
        }
        let (hour, wd, day, month) = local_time();
        let greeting = match hour {
            5..=11 => "Good morning",
            12..=16 => "Good afternoon",
            _ => "Good evening",
        };
        kit::title(ui, greeting, 36.0);
        let mut sub = format!("{} {} {}", DAYS[wd as usize % 7], day, MONTHS[(month as usize + 11) % 12]);
        if let Some(p) = &s.phone {
            sub.push_str(&format!("  ·  {p} connected"));
        }
        ui.label(RichText::new(sub).size(14.0).color(t.text2));
        ui.add_space(20.0);

        if s.paired.is_empty() {
            self.welcome(ui);
        }
        self.quick_tiles(ui, s);
        if !s.lib.recent.is_empty() {
            self.shelf(ui, "Recently played", &tracks_as_items(&s.lib.recent));
        }
        if !s.lib.most.is_empty() {
            self.shelf(ui, "Your most played", &tracks_as_items(&s.lib.most));
        }
        match self.home.as_ref().map(|h| h.1.clone()) {
            None if s.busy.is_some() => kit::busy_line(ui, s.busy.as_deref().unwrap_or("")),
            None if s.sources.is_empty() => {
                kit::empty_state(ui, Icon::Note, "Music sources are needed", "Open Settings and get the same music sources as your phone to browse new music here.");
            }
            None => {}
            Some(job) => {
                let g = job.lock().unwrap();
                match &*g {
                    None => {
                        drop(g);
                        kit::busy_line(ui, "Loading new music…");
                    }
                    Some(Ok(shelves)) => {
                        let shelves = shelves.clone();
                        drop(g);
                        // Sources can send the same shelf twice; show it once.
                        let mut seen = std::collections::HashSet::new();
                        for sh in shelves.iter() {
                            let first = sh.items.first().map(|i| i.id.clone()).unwrap_or_default();
                            if seen.insert((sh.title.clone(), first)) {
                                self.shelf(ui, &sh.title, &sh.items);
                            }
                        }
                    }
                    Some(Err(e)) => {
                        let e = e.clone();
                        drop(g);
                        kit::message(ui, &format!("Could not load new music: {e}"));
                    }
                }
            }
        }
        if let Some((_, job)) = &self.charts {
            let charts = job.lock().unwrap().as_ref().and_then(|r| r.as_ref().ok()).cloned();
            if let Some(c) = charts.filter(|c| !c.is_empty()) {
                self.shelf(ui, "Charts", &c);
            }
        }
    }

    fn welcome(&mut self, ui: &mut Ui) {
        let t = th();
        let w = ui.available_width();
        let (rect, _) = ui.allocate_exact_size(vec2(w, 92.0), Sense::hover());
        glass(ui.painter(), rect, 16.0, t.glass, false);
        kit::ramp_glow(ui, rect, t.accent);
        let ic = pos2(rect.left() + 46.0, rect.center().y);
        ui.painter().circle_filled(ic, 26.0, fade(t.accent, 0.22));
        draw_icon(ui.painter(), Icon::Phone, Rect::from_center_size(ic, vec2(26.0, 26.0)), t.accent, false);
        text_line(ui, pos2(rect.left() + 88.0, rect.center().y - 12.0), "Connect your phone", b(17.0), t.text, w - 280.0);
        text_line(ui, pos2(rect.left() + 88.0, rect.center().y + 12.0), "See and control what plays on it, with its liked songs and playlists here.", r(13.5), t.text2, w - 280.0);
        let mut child = ui.new_child(egui::UiBuilder::new().max_rect(Rect::from_min_max(pos2(rect.right() - 160.0, rect.center().y - 20.0), pos2(rect.right() - 20.0, rect.center().y + 20.0))).layout(egui::Layout::right_to_left(egui::Align::Center)));
        if kit::accent_button(&mut child, "Pair phone").clicked() {
            self.open(Page::Pair);
        }
        ui.add_space(22.0);
    }

    /// Liked songs and the phone's playlists as glass tiles.
    fn quick_tiles(&mut self, ui: &mut Ui, s: &Snap) {
        let t = th();
        if s.lib.liked.is_empty() && s.lib.playlists.is_empty() {
            return;
        }
        let mut tiles: Vec<(Option<String>, String, Page, bool)> = vec![(None, "Liked songs".into(), Page::Liked, true)];
        for p in s.lib.playlists.iter().take(7) {
            let art = p.art.clone().or_else(|| p.tracks.first().and_then(|t| t.art.clone()));
            tiles.push((art, p.name.clone(), Page::PhoneList(p.id.clone()), false));
        }
        let gap = 10.0;
        let cols = ((ui.available_width() + gap) / 250.0).floor().clamp(2.0, 4.0) as usize;
        let w = (ui.available_width() - gap * (cols as f32 - 1.0)) / cols as f32;
        for row in tiles.chunks(cols) {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = gap;
                for (art, title, page, liked) in row {
                    let (rect, resp) = ui.allocate_exact_size(vec2(w, 60.0), Sense::click());
                    let hot = resp.hovered();
                    glass(ui.painter(), rect, 12.0, if hot { mix(t.glass, t.fill2, 0.7) } else { t.glass }, false);
                    let pic = Rect::from_min_size(rect.min + vec2(6.0, 6.0), vec2(48.0, 48.0));
                    if *liked {
                        kit::liked_cover(ui.painter(), pic, 8.0);
                    } else {
                        cover(ui, &mut self.images, art.as_deref(), pic, 8.0);
                    }
                    text_line(ui, pos2(pic.right() + 12.0, rect.center().y), title, b(13.5), t.text, rect.right() - pic.right() - if hot { 60.0 } else { 20.0 });
                    if hot {
                        let c = pos2(rect.right() - 26.0, rect.center().y);
                        ui.painter().circle_filled(c, 15.0, t.accent);
                        draw_icon(ui.painter(), Icon::Play, Rect::from_center_size(c, vec2(12.0, 12.0)), t.on_accent, true);
                    }
                    if resp.on_hover_cursor(CursorIcon::PointingHand).clicked() {
                        self.open(page.clone());
                    }
                }
            });
            ui.add_space(gap);
        }
        ui.add_space(18.0);
    }

    /// A row of covers that scrolls sideways, with glass arrows and "See all".
    pub(super) fn shelf(&mut self, ui: &mut Ui, title: &str, items: &[Item]) {
        if items.is_empty() {
            return;
        }
        let t = th();
        let width = ui.available_width();
        let card = (width / 6.2).clamp(148.0, 200.0);
        let gap = 18.0;
        let room = section(ui, title);
        // Shelves may share a title: tell them apart by place and content.
        let key = format!("{title}|{}|{:?}", items.first().map_or("", |i| i.id.as_str()), ui.next_auto_id());
        let st = self.shelves.get(&key).copied().unwrap_or_default();
        let ctx = ui.ctx().clone();
        // Arrows and "See all" at the right of the heading.
        let cy = room.top() + 17.0;
        let page_w = (width - card).max(card);
        let mut target = st.target;
        let mut x = room.right();
        if st.max > 1.0 {
            for (i, (icon, on)) in [(Icon::Forward, st.now < st.max - 1.0), (Icon::Back, st.now > 1.0)].into_iter().enumerate() {
                let c = pos2(x - 16.0, cy);
                x -= 38.0;
                let rr = Rect::from_center_size(c, vec2(32.0, 32.0));
                let resp = ui.interact(rr, Id::new(("shelf-arrow", &key, i)), Sense::click());
                glass(ui.painter(), rr, 16.0, if resp.hovered() && on { mix(t.glass, t.fill2, 0.7) } else { t.glass }, false);
                draw_icon(ui.painter(), icon, rr.shrink(9.0), if on { t.text } else { t.text3 }, false);
                if resp.clicked() && on {
                    let base = st.target.unwrap_or(st.now);
                    target = Some(if i == 0 { (base + page_w).min(st.max) } else { (base - page_w).max(0.0) });
                }
            }
        }
        if items.len() > 4 {
            let label = "See all";
            let lw = text_width(ui, label, b(13.0));
            let lr = Rect::from_min_size(pos2(x - lw - 8.0, cy - 10.0), vec2(lw, 20.0));
            let resp = ui.interact(lr, Id::new(("see-all", &key)), Sense::click()).on_hover_cursor(CursorIcon::PointingHand);
            ui.painter().text(lr.left_center(), Align2::LEFT_CENTER, label, b(13.0), if resp.hovered() { t.text } else { t.text2 });
            if resp.clicked() {
                self.open(Page::Shelf(Arc::new(Shelf { title: title.to_string(), items: items.to_vec() })));
            }
        }
        let anim_id = Id::new(("shelf-x", &key));
        let mut sa = egui::ScrollArea::horizontal()
            .id_salt(("shelf", &key))
            .auto_shrink([false, true])
            .scroll_bar_visibility(egui::scroll_area::ScrollBarVisibility::AlwaysHidden);
        if let Some(tg) = target {
            let xx = ctx.animate_value_with_time(anim_id, tg, if t.motion { 0.4 } else { 0.0 });
            sa = sa.horizontal_scroll_offset(xx);
            if (xx - tg).abs() < 0.5 {
                target = None;
            } else {
                ctx.request_repaint();
            }
        } else {
            ctx.animate_value_with_time(anim_id, st.now, 0.0);
        }
        let out = sa.show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = gap;
                for (i, it) in items.iter().enumerate().take(60) {
                    self.card(ui, it, card, items, i);
                }
            });
        });
        let max = (out.content_size.x - out.inner_rect.width()).max(0.0);
        self.shelves.insert(key, ShelfScroll { target, now: out.state.offset().x, max });
        ui.add_space(26.0);
    }

    pub(super) fn grid(&mut self, ui: &mut Ui, items: &[Item]) {
        let gap = 18.0;
        let fit = (((ui.available_width() + gap) / (170.0 + gap)).floor() as usize).max(2);
        let w = (ui.available_width() - gap * (fit as f32 - 1.0)) / fit as f32;
        for (row, chunk) in items.chunks(fit).enumerate() {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = gap;
                for (k, it) in chunk.iter().enumerate() {
                    self.card(ui, it, w, items, row * fit + k);
                }
            });
            ui.add_space(18.0);
        }
    }

    /// A cover card. Songs play the list they are in; the rest open a page.
    fn card(&mut self, ui: &mut Ui, it: &Item, w: f32, all: &[Item], i: usize) {
        let t = th();
        let (rect, resp) = ui.allocate_exact_size(vec2(w, w + 50.0), Sense::click());
        if !ui.is_rect_visible(rect.expand(30.0)) {
            return;
        }
        let hot = resp.hovered();
        let lift = ui.ctx().animate_bool_with_time(resp.id.with("lift"), hot, if t.motion { 0.18 } else { 0.0 });
        let pic = Rect::from_min_size(rect.min - vec2(0.0, lift * 3.0), vec2(w, w));
        let artist = it.kind == Kind::Artist;
        let round = if artist { w / 2.0 } else { 10.0 };
        cover_lifted(ui, &mut self.images, it.art.as_deref(), pic, round);
        if hot {
            let c = pic.right_bottom() - vec2(26.0, 26.0);
            ui.painter().add(egui::Shadow { offset: [0, 4], blur: 12, spread: 0, color: Color32::from_black_alpha(90) }.as_shape(Rect::from_center_size(c, vec2(40.0, 40.0)), CornerRadius::same(20)));
            ui.painter().circle_filled(c, 20.0, t.accent);
            draw_icon(ui.painter(), if it.track.is_some() { Icon::Play } else { Icon::Forward }, Rect::from_center_size(c, vec2(16.0, 16.0)), t.on_accent, true);
        }
        let tx = if artist { rect.center().x } else { rect.left() };
        if artist {
            text_mid(ui, pos2(tx, rect.top() + w + 16.0), &it.title, b(13.5), t.text, w);
            text_mid(ui, pos2(tx, rect.top() + w + 35.0), "Artist", r(12.0), t.text2, w);
        } else {
            text_line(ui, pos2(tx, rect.top() + w + 16.0), &it.title, b(13.5), t.text, w);
            text_line(ui, pos2(tx, rect.top() + w + 35.0), &it.subtitle, r(12.0), t.text2, w);
        }
        if let (Some(tr), true) = (&it.track, resp.secondary_clicked()) {
            self.menu = Some((tr.clone(), ui.ctx().pointer_interact_pos().unwrap_or(rect.center())));
        }
        if resp.on_hover_cursor(CursorIcon::PointingHand).clicked() {
            match &it.track {
                Some(_) => {
                    let tracks: Vec<Track> = all.iter().filter_map(|x| x.track.clone()).collect();
                    let at = all[..i].iter().filter(|x| x.track.is_some()).count();
                    self.acts.push(Action::PlayList(tracks, at));
                }
                None => self.open_item(it),
            }
        }
    }

    // ---- Search -------------------------------------------------------------------

    fn search(&mut self, ui: &mut Ui, s: &Snap) {
        let t = th();
        kit::title(ui, "Search", 36.0);
        ui.add_space(8.0);
        // Search in: every source, or one, as on the phone.
        if s.source_ids.len() > 1 {
            ui.horizontal_wrapped(|ui| {
                ui.spacing_mut().item_spacing = vec2(8.0, 8.0);
                ui.label(RichText::new("Search in").color(t.text2).size(13.5));
                if kit::chip(ui, "All sources", self.search_in.is_none()).clicked() {
                    self.search_in = None;
                }
                for (id, name) in &s.source_ids {
                    if kit::chip(ui, name, self.search_in.as_deref() == Some(id)).clicked() {
                        self.search_in = Some(id.clone());
                    }
                }
            });
            ui.add_space(18.0);
        }
        let q = self.query.trim().to_string();
        if q.is_empty() {
            self.found = None;
            let recent = core::app().state.lock().unwrap().store.searches.clone();
            if !recent.is_empty() {
                let room = section(ui, "Recent searches");
                let clear = Rect::from_min_size(pos2(room.right() - 60.0, room.top() + 7.0), vec2(60.0, 20.0));
                let cr = ui.interact(clear, Id::new("clear-searches"), Sense::click()).on_hover_cursor(CursorIcon::PointingHand);
                ui.painter().text(clear.right_center(), Align2::RIGHT_CENTER, "Clear", b(13.0), if cr.hovered() { t.text } else { t.text2 });
                if cr.clicked() {
                    let mut st = core::app().state.lock().unwrap();
                    st.store.searches.clear();
                    st.store.save();
                }
                ui.horizontal_wrapped(|ui| {
                    ui.spacing_mut().item_spacing = vec2(8.0, 8.0);
                    for q in recent {
                        if kit::chip(ui, &q, false).clicked() {
                            self.query = q.clone();
                            self.typed = std::time::Instant::now() - Duration::from_secs(1);
                        }
                    }
                });
                ui.add_space(24.0);
            }
            if !s.lib.recent.is_empty() {
                self.shelf(ui, "Recently played", &tracks_as_items(&s.lib.recent));
            } else {
                kit::empty_state(ui, Icon::Search, "Find something to play", "Songs, artists, albums and playlists from your music sources. Press Ctrl+K any time.");
            }
            return;
        }
        if s.sources.is_empty() {
            match &s.busy {
                Some(b) => kit::busy_line(ui, b),
                None => kit::empty_state(ui, Icon::Note, "Music sources are needed", "Open Settings to get the same music sources as your phone."),
            }
            return;
        }
        // The newest answer, or the last one while it comes.
        let mut loading = true;
        let mut error = None;
        if let Some((asked, job)) = self.results.clone() {
            match &*job.lock().unwrap() {
                None => {}
                Some(Ok(shelves)) => {
                    loading = false;
                    self.found = Some((asked.0.clone(), shelves.clone()));
                }
                Some(Err(e)) => {
                    loading = false;
                    error = Some(e.clone());
                }
            }
        }
        if loading {
            // A thin moving bar while results come.
            let w = ui.available_width();
            let (bar, _) = ui.allocate_exact_size(vec2(w, 3.0), Sense::hover());
            let ph = (ui.input(|i| i.time) as f32 * 0.9).fract();
            let seg = Rect::from_min_size(pos2(bar.left() + (w + 160.0) * ph - 160.0, bar.top()), vec2(160.0, 3.0)).intersect(bar);
            ui.painter().rect_filled(bar, CornerRadius::same(2), t.fill);
            ui.painter().rect_filled(seg, CornerRadius::same(2), t.accent);
            ui.ctx().request_repaint_after(Duration::from_millis(33));
        }
        ui.add_space(10.0);
        if let Some(e) = error {
            kit::empty_state(ui, Icon::Search, "Search failed", &e);
            return;
        }
        let Some((asked, shelves)) = self.found.clone() else {
            kit::busy_line(ui, &format!("Searching for \"{q}\"…"));
            return;
        };
        if shelves.is_empty() {
            kit::empty_state(ui, Icon::Search, &format!("Nothing found for \"{asked}\""), "Try other words, or search all sources.");
            return;
        }
        let songs: Vec<Track> = shelves.iter().find(|s| s.title == "Songs").map(|s| s.items.iter().filter_map(|i| i.track.clone()).collect()).unwrap_or_default();
        let top: Option<Item> = shelves.iter().find(|s| s.title == "Artists").and_then(|s| s.items.first().cloned()).filter(|a| a.title.eq_ignore_ascii_case(asked.trim())).or_else(|| shelves.iter().find(|s| s.title == "Songs").and_then(|s| s.items.first().cloned()));
        let v = core::view();
        let w = ui.available_width();
        if let (Some(top), true) = (top, w >= 860.0) {
            // Top result beside the songs, as on Apple Music.
            let left_w = (w * 0.38).min(420.0);
            let h = 5.0 * 58.0 + 40.0;
            let (row, _) = ui.allocate_exact_size(vec2(w, h), Sense::hover());
            let l = Rect::from_min_size(row.min, vec2(left_w, h));
            text_line(ui, pos2(l.left(), l.top() + 14.0), "Top result", b(21.0), t.text, left_w);
            let card = Rect::from_min_max(pos2(l.left(), l.top() + 40.0), l.max);
            self.top_result(ui, card, &top, &songs);
            let rgt = Rect::from_min_max(pos2(l.right() + 24.0, row.top()), row.max);
            text_line(ui, pos2(rgt.left(), rgt.top() + 14.0), "Songs", b(21.0), t.text, 200.0);
            let mut child = ui.new_child(egui::UiBuilder::new().max_rect(Rect::from_min_max(pos2(rgt.left(), rgt.top() + 40.0), rgt.max)).layout(egui::Layout::top_down(egui::Align::Min)));
            for (i, tr) in songs.iter().enumerate().take(5) {
                self.track_row(&mut child, &v, s, tr, i, &songs, false);
            }
            ui.add_space(28.0);
        } else if !songs.is_empty() {
            section(ui, "Songs");
            for (i, tr) in songs.iter().enumerate().take(6) {
                self.track_row(ui, &v, s, tr, i, &songs, false);
            }
            ui.add_space(24.0);
        }
        for sh in &shelves {
            if sh.title == "Songs" {
                if songs.len() > 5 {
                    self.shelf(ui, "More songs", &tracks_as_items(&songs[5.min(songs.len())..]));
                }
            } else {
                self.shelf(ui, &sh.title, &sh.items);
            }
        }
    }

    fn top_result(&mut self, ui: &mut Ui, card: Rect, it: &Item, songs: &[Track]) {
        let t = th();
        let resp = ui.interact(card, Id::new("top-result"), Sense::click()).on_hover_cursor(CursorIcon::PointingHand);
        glass(ui.painter(), card, 18.0, if resp.hovered() { mix(t.glass, t.fill2, 0.6) } else { t.glass }, false);
        if let Some(c) = self.images.tone(it.art.as_deref()) {
            let cr = CornerRadius::same(18);
            super::theme::ramp(ui.painter(), card, cr, fade(c, 0.35), true);
        }
        let side = (card.height() * 0.42).min(130.0);
        let pic = Rect::from_min_size(card.min + vec2(22.0, 22.0), vec2(side, side));
        let artist = it.kind == Kind::Artist;
        cover_lifted(ui, &mut self.images, it.art.as_deref(), pic, if artist { side / 2.0 } else { 10.0 });
        text_line(ui, pos2(card.left() + 22.0, pic.bottom() + 34.0), &it.title, b(28.0), t.text, card.width() - 44.0);
        let kind = match it.kind {
            Kind::Artist => "Artist".to_string(),
            Kind::Track => format!("Song · {}", it.subtitle),
            Kind::Album => format!("Album · {}", it.subtitle),
            _ => it.subtitle.clone(),
        };
        text_line(ui, pos2(card.left() + 22.0, pic.bottom() + 64.0), &kind, r(14.0), t.text2, card.width() - 110.0);
        let pc = pos2(card.right() - 44.0, card.bottom() - 44.0);
        let play = kit::play_button(ui, pc, 26.0, false, "top-play");
        if play.clicked() || resp.clicked() {
            match &it.track {
                Some(tr) => {
                    let at = songs.iter().position(|x| x.id == tr.id).unwrap_or(0);
                    let list = if songs.is_empty() { vec![tr.clone()] } else { songs.to_vec() };
                    self.acts.push(Action::PlayList(list, at));
                }
                None => self.open_item(it),
            }
        }
    }

    // ---- Library -------------------------------------------------------------------

    fn library(&mut self, ui: &mut Ui, s: &Snap) {
        let t = th();
        kit::title(ui, "Library", 36.0);
        let sub = if s.paired.is_empty() {
            "Pair your phone to bring its library here".to_string()
        } else {
            format!("From your phone  ·  {} liked songs  ·  {} playlists", s.lib.liked.len(), s.lib.playlists.len())
        };
        ui.label(RichText::new(sub).size(14.0).color(t.text2));
        ui.add_space(20.0);

        // The collection, as on the phone.
        let tiles = [
            (Swatch::Liked, Icon::Heart, "Liked songs", format!("{} songs", s.lib.liked.len()), Page::Liked),
            (Swatch::Recent, Icon::Clock, "Recently played", format!("{} songs", s.lib.recent.len()), Page::Recent),
            (Swatch::Most, Icon::Chart, "Most played", format!("{} songs", s.lib.most.len()), Page::Most),
            (Swatch::Wrapped, Icon::Sparkle, "LOOP Wrapped", s.lib.stats.as_ref().map_or("Your listening".into(), |st| listen_time(st.total_ms)), Page::Wrapped),
        ];
        let gap = 12.0;
        let w = ui.available_width();
        let cols = if w >= 900.0 { 4 } else { 2 };
        let tw = (w - gap * (cols as f32 - 1.0)) / cols as f32;
        for row in tiles.chunks(cols) {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = gap;
                for (sw, icon, title, sub, page) in row {
                    let (rect, resp) = ui.allocate_exact_size(vec2(tw, 84.0), Sense::click());
                    let hot = resp.hovered();
                    glass(ui.painter(), rect, 16.0, if hot { mix(t.glass, t.fill2, 0.7) } else { t.glass }, false);
                    let sq = Rect::from_min_size(rect.min + vec2(12.0, 12.0), vec2(60.0, 60.0));
                    kit::swatch(ui.painter(), sq, 12.0, *sw, *icon);
                    text_line(ui, pos2(sq.right() + 14.0, rect.center().y - 10.0), title, b(15.0), t.text, tw - 100.0);
                    text_line(ui, pos2(sq.right() + 14.0, rect.center().y + 12.0), sub, r(13.0), t.text2, tw - 100.0);
                    if resp.on_hover_cursor(CursorIcon::PointingHand).clicked() {
                        self.open(page.clone());
                    }
                }
            });
            ui.add_space(gap);
        }
        ui.add_space(16.0);
        if s.lib.playlists.is_empty() {
            if s.paired.is_empty() {
                kit::empty_state(ui, Icon::Phone, "Your library lives on your phone", "Pair your phone once; its liked songs, playlists and history then show here whenever it is on the same Wi-Fi.");
                ui.vertical_centered(|ui| {
                    if kit::accent_button(ui, "Pair phone").clicked() {
                        self.open(Page::Pair);
                    }
                });
            } else {
                kit::empty_state(ui, Icon::Library, "No playlists yet", "Playlists you make on your phone appear here.");
            }
            return;
        }
        section(ui, "Playlists");
        let items: Vec<Item> = s
            .lib
            .playlists
            .iter()
            .map(|p| Item {
                kind: Kind::Playlist,
                id: format!("phone:{}", p.id),
                title: p.name.clone(),
                subtitle: format!("{} songs", p.tracks.len()),
                art: p.art.clone().or_else(|| p.tracks.first().and_then(|t| t.art.clone())),
                track: None,
            })
            .collect();
        let gap = 18.0;
        let fit = (((ui.available_width() + gap) / (170.0 + gap)).floor() as usize).max(2);
        let cw = (ui.available_width() - gap * (fit as f32 - 1.0)) / fit as f32;
        for chunk in items.chunks(fit) {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = gap;
                for it in chunk {
                    let (rect, resp) = ui.allocate_exact_size(vec2(cw, cw + 50.0), Sense::click());
                    let lift = ui.ctx().animate_bool_with_time(resp.id.with("lift"), resp.hovered(), if t.motion { 0.18 } else { 0.0 });
                    let pic = Rect::from_min_size(rect.min - vec2(0.0, lift * 3.0), vec2(cw, cw));
                    cover_lifted(ui, &mut self.images, it.art.as_deref(), pic, 10.0);
                    text_line(ui, pos2(rect.left(), rect.top() + cw + 16.0), &it.title, b(13.5), t.text, cw);
                    text_line(ui, pos2(rect.left(), rect.top() + cw + 35.0), &it.subtitle, r(12.0), t.text2, cw);
                    if resp.on_hover_cursor(CursorIcon::PointingHand).clicked() {
                        self.open(Page::PhoneList(it.id.trim_start_matches("phone:").to_string()));
                    }
                }
            });
            ui.add_space(18.0);
        }
    }

    // ---- Song lists --------------------------------------------------------------

    fn collection_page(&mut self, ui: &mut Ui, v: &View, s: &Snap, kind: &Kind, c: &Collection) {
        let label = match kind {
            Kind::Album => "Album",
            Kind::Artist => "Artist",
            Kind::Chart => "Chart",
            _ => "Playlist",
        };
        let sub = if c.subtitle.is_empty() || c.subtitle.eq_ignore_ascii_case(label) { format!("{} songs", c.tracks.len()) } else { format!("{} · {} songs", c.subtitle, c.tracks.len()) };
        let head = Head { label, title: &c.title, sub, art: c.art.clone(), swatch: None, round: *kind == Kind::Artist };
        if *kind == Kind::Artist {
            let top: Vec<Track> = c.tracks.iter().take(10).cloned().collect();
            self.collection(ui, v, s, head, &top, &c.more);
        } else {
            self.collection(ui, v, s, head, &c.tracks, &[]);
        }
    }

    /// A header with the cover, play and shuffle, then the songs.
    fn collection(&mut self, ui: &mut Ui, v: &View, s: &Snap, h: Head, tracks: &[Track], more: &[Item]) {
        let t = th();
        let w = ui.available_width();
        let side = (w * 0.22).clamp(170.0, 240.0);
        let (row, _) = ui.allocate_exact_size(vec2(w, side), Sense::hover());
        let pic = Rect::from_min_size(row.min, vec2(side, side));
        match h.swatch {
            Some((sw, icon)) => {
                ui.painter().add(egui::Shadow { offset: [0, 12], blur: 32, spread: 0, color: Color32::from_black_alpha(100) }.as_shape(pic, CornerRadius::same(12)));
                kit::swatch(ui.painter(), pic, 12.0, sw, icon);
            }
            None => cover_lifted(ui, &mut self.images, h.art.as_deref(), pic, if h.round { side / 2.0 } else { 12.0 }),
        }
        let tx = pic.right() + 26.0;
        let tw = row.right() - tx;
        // The title shrinks to fit, from 52 down to 28 points.
        let mut size = 52.0;
        while size > 28.0 && text_width(ui, h.title, b(size)) > tw {
            size -= 4.0;
        }
        let by = row.bottom();
        text_line(ui, pos2(tx, by - 112.0), &h.label.to_uppercase(), b(12.0), t.text2, tw);
        text_line(ui, pos2(tx, by - 76.0), h.title, b(size), t.text, tw);
        text_line(ui, pos2(tx, by - 38.0), &h.sub, r(14.0), t.text2, tw);
        ui.add_space(22.0);
        if !tracks.is_empty() {
            let (bar, _) = ui.allocate_exact_size(vec2(w, 60.0), Sense::hover());
            let c = pos2(bar.left() + 30.0, bar.center().y);
            if kit::play_button(ui, c, 28.0, false, ("coll-play", h.title)).on_hover_text("Play").clicked() {
                self.acts.push(Action::PlayList(tracks.to_vec(), 0));
            }
            let sh = kit::glass_circle(ui, pos2(c.x + 62.0, c.y), 22.0, Icon::Shuffle, false, ("coll-shuffle", h.title), "Shuffle play");
            if sh.clicked() {
                let mut list = tracks.to_vec();
                shuffle(&mut list);
                self.acts.push(Action::PlayList(list, 0));
            }
            ui.add_space(14.0);
            if h.label == "Artist" {
                section(ui, "Popular");
            }
            self.track_header(ui);
            for (i, tr) in tracks.iter().enumerate() {
                self.track_row(ui, v, s, tr, i, tracks, true);
            }
        }
        if !more.is_empty() {
            ui.add_space(24.0);
            section(ui, "Albums");
            self.grid(ui, more);
        }
    }

    fn track_header(&self, ui: &mut Ui) {
        let t = th();
        let w = ui.available_width();
        let (rect, _) = ui.allocate_exact_size(vec2(w, 30.0), Sense::hover());
        let p = ui.painter();
        let y = rect.center().y;
        p.text(pos2(rect.left() + 20.0, y), Align2::CENTER_CENTER, "#", r(12.5), t.text3);
        p.text(pos2(rect.left() + 46.0, y), Align2::LEFT_CENTER, "Title", r(12.5), t.text3);
        if w > 720.0 {
            p.text(pos2(rect.left() + w * 0.55, y), Align2::LEFT_CENTER, "Album", r(12.5), t.text3);
        }
        draw_icon(p, Icon::Clock, Rect::from_center_size(pos2(rect.right() - 34.0, y), vec2(13.0, 13.0)), t.text3, false);
        p.line_segment([pos2(rect.left(), rect.bottom()), pos2(rect.right(), rect.bottom())], Stroke::new(1.0, t.sep));
        ui.add_space(6.0);
    }

    /// One song: number, cover, title and artist, album, like, length.
    #[allow(clippy::too_many_arguments)]
    pub(super) fn track_row(&mut self, ui: &mut Ui, v: &View, s: &Snap, tr: &Track, i: usize, list: &[Track], numbers: bool) {
        let t = th();
        let w = ui.available_width();
        let (rect, resp) = ui.allocate_exact_size(vec2(w, 58.0), Sense::click());
        if !ui.is_rect_visible(rect) {
            return;
        }
        let now = v.track.as_ref().is_some_and(|x| x.id == tr.id);
        let p = ui.painter();
        if resp.hovered() {
            p.rect_filled(rect, CornerRadius::same(10), t.fill);
        } else if now {
            p.rect_filled(rect, CornerRadius::same(10), t.accent_soft(0.10));
        }
        let y = rect.center().y;
        let mut x = rect.left() + 12.0;
        if numbers {
            let c = pos2(x + 8.0, y);
            if resp.hovered() {
                draw_icon(p, Icon::Play, Rect::from_center_size(c, vec2(12.0, 12.0)), t.text, true);
            } else if now && v.playing {
                draw_icon(p, Icon::Bars, Rect::from_center_size(c, vec2(14.0, 14.0)), t.accent, true);
            } else {
                p.text(c, Align2::CENTER_CENTER, (i + 1).to_string(), r(14.0), if now { t.accent } else { t.text2 });
            }
            x += 30.0;
        }
        let pic = Rect::from_min_size(pos2(x, rect.top() + 8.0), vec2(42.0, 42.0));
        cover(ui, &mut self.images, tr.art.as_deref(), pic, 6.0);
        let tx = pic.right() + 12.0;
        let album_x = rect.left() + w * 0.55;
        let title_w = if w > 720.0 { album_x - tx - 16.0 } else { rect.right() - tx - 110.0 };
        text_line(ui, pos2(tx, y - 9.0), &tr.title, r(15.0), if now { t.accent } else { t.text }, title_w);
        text_line(ui, pos2(tx, y + 11.0), &tr.artist, r(13.0), t.text2, title_w);
        if w > 720.0 {
            if let Some(a) = &tr.album {
                text_line(ui, pos2(album_x, y), a, r(13.5), t.text2, rect.right() - album_x - 110.0);
            }
        }
        if let Some(d) = tr.duration_ms {
            ui.painter().text(pos2(rect.right() - 20.0, y), Align2::RIGHT_CENTER, time(d), r(13.5), t.text2);
        }
        // Like: always shown when liked, else on hover.
        let liked = s.lib.is_liked(&tr.id);
        let heart = Rect::from_center_size(pos2(rect.right() - 80.0, y), vec2(26.0, 26.0));
        let hr = ui.interact(heart, Id::new(("like", &tr.id, i)), Sense::click());
        if liked || resp.hovered() || hr.hovered() {
            draw_icon(ui.painter(), Icon::Heart, heart.shrink(4.0), if liked { t.accent } else if hr.hovered() { t.text } else { t.text2 }, liked);
        }
        if resp.secondary_clicked() {
            self.menu = Some((tr.clone(), ui.ctx().pointer_interact_pos().unwrap_or(rect.center())));
        }
        if hr.on_hover_text(if liked { "Remove from Liked songs" } else { "Save to Liked songs" }).clicked() {
            self.acts.push(Action::Like(tr.clone(), !liked));
        } else if resp.on_hover_cursor(CursorIcon::PointingHand).clicked() {
            self.acts.push(Action::PlayList(list.to_vec(), i));
        }
    }

    // ---- LOOP Wrapped ----------------------------------------------------------------

    fn wrapped(&mut self, ui: &mut Ui, s: &Snap) {
        let t = th();
        kit::title(ui, "LOOP Wrapped", 40.0);
        let who = s.phone.clone().or_else(|| s.paired.first().cloned()).unwrap_or_else(|| "your phone".into());
        ui.label(RichText::new(format!("Your listening, counted on {who}. Nothing leaves your devices.")).size(14.0).color(t.text2));
        ui.add_space(22.0);
        let Some(st) = s.lib.stats.clone() else {
            kit::empty_state(ui, Icon::Sparkle, "Your recap starts here", "Listen on your phone for a while, with LOOP open on both: your time, top songs, artists and albums show here, month by month. A song counts once you have heard 30 seconds of it.");
            return;
        };
        // The numbers.
        let tiles = [
            ("Listening time", listen_time(st.total_ms)),
            ("Plays", st.plays.to_string()),
            ("Songs", st.songs.to_string()),
            ("Artists", st.artists.to_string()),
        ];
        let gap = 12.0;
        let w = ui.available_width();
        let cols = if w >= 820.0 { 4 } else { 2 };
        let tw = (w - gap * (cols as f32 - 1.0)) / cols as f32;
        for row in tiles.chunks(cols) {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = gap;
                for (label, value) in row {
                    let (rect, _) = ui.allocate_exact_size(vec2(tw, 96.0), Sense::hover());
                    glass(ui.painter(), rect, 16.0, t.glass, false);
                    text_line(ui, pos2(rect.left() + 18.0, rect.top() + 26.0), label, b(13.0), t.text2, tw - 36.0);
                    text_line(ui, pos2(rect.left() + 18.0, rect.top() + 62.0), value, b(30.0), t.text, tw - 36.0);
                }
            });
            ui.add_space(gap);
        }
        ui.add_space(14.0);
        self.month_chart(ui, &st);
        ui.add_space(26.0);
        if !st.top_songs.is_empty() {
            section(ui, "Top songs");
            let v = core::view();
            let list: Vec<Track> = st.top_songs.iter().map(|x| x.0.clone()).collect();
            for (i, (tr, plays)) in st.top_songs.iter().enumerate() {
                let (rect, resp) = ui.allocate_exact_size(vec2(ui.available_width(), 62.0), Sense::click());
                if resp.hovered() {
                    ui.painter().rect_filled(rect, CornerRadius::same(10), t.fill);
                }
                let now = v.track.as_ref().is_some_and(|x| x.id == tr.id);
                ui.painter().text(pos2(rect.left() + 26.0, rect.center().y), Align2::CENTER_CENTER, (i + 1).to_string(), b(22.0), if i < 3 { t.accent } else { t.text2 });
                let pic = Rect::from_min_size(pos2(rect.left() + 56.0, rect.top() + 8.0), vec2(46.0, 46.0));
                cover(ui, &mut self.images, tr.art.as_deref(), pic, 6.0);
                let tw = rect.width() - 260.0;
                text_line(ui, pos2(pic.right() + 14.0, rect.center().y - 10.0), &tr.title, b(15.0), if now { t.accent } else { t.text }, tw);
                text_line(ui, pos2(pic.right() + 14.0, rect.center().y + 11.0), &tr.artist, r(13.0), t.text2, tw);
                ui.painter().text(pos2(rect.right() - 20.0, rect.center().y), Align2::RIGHT_CENTER, format!("{plays} plays"), r(13.5), t.text2);
                if resp.on_hover_cursor(CursorIcon::PointingHand).clicked() {
                    self.acts.push(Action::PlayList(list.clone(), i));
                }
            }
            ui.add_space(26.0);
        }
        for (name, list, round) in [("Top artists", &st.top_artists, true), ("Top albums", &st.top_albums, false)] {
            if list.is_empty() {
                continue;
            }
            section(ui, name);
            let card = (ui.available_width() / 6.2).clamp(130.0, 180.0);
            egui::ScrollArea::horizontal().id_salt(name).auto_shrink([false, true]).scroll_bar_visibility(egui::scroll_area::ScrollBarVisibility::AlwaysHidden).show(ui, |ui| {
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 18.0;
                    for (i, g) in list.iter().enumerate() {
                        let (rect, _) = ui.allocate_exact_size(vec2(card, card + 52.0), Sense::hover());
                        let pic = Rect::from_min_size(rect.min, vec2(card, card));
                        cover_lifted(ui, &mut self.images, g.art.as_deref(), pic, if round { card / 2.0 } else { 10.0 });
                        let badge = pos2(pic.left() + 18.0, pic.top() + 18.0);
                        ui.painter().circle_filled(badge, 14.0, t.accent);
                        ui.painter().text(badge, Align2::CENTER_CENTER, (i + 1).to_string(), b(13.0), t.on_accent);
                        let cx = if round { rect.center().x } else { rect.left() };
                        if round {
                            text_mid(ui, pos2(cx, rect.top() + card + 16.0), &g.name, b(13.5), t.text, card);
                            text_mid(ui, pos2(cx, rect.top() + card + 35.0), &format!("{} plays", g.plays), r(12.0), t.text2, card);
                        } else {
                            text_line(ui, pos2(cx, rect.top() + card + 16.0), &g.name, b(13.5), t.text, card);
                            text_line(ui, pos2(cx, rect.top() + card + 35.0), &format!("{} plays", g.plays), r(12.0), t.text2, card);
                        }
                    }
                });
            });
            ui.add_space(26.0);
        }
    }

    /// Time listened in each of the last months, as glass bars.
    fn month_chart(&self, ui: &mut Ui, st: &Stats) {
        let t = th();
        if st.months.is_empty() {
            return;
        }
        let w = ui.available_width();
        let (rect, _) = ui.allocate_exact_size(vec2(w, 230.0), Sense::hover());
        glass(ui.painter(), rect, 16.0, t.glass, false);
        text_line(ui, pos2(rect.left() + 20.0, rect.top() + 26.0), "Month by month", b(15.0), t.text, w - 40.0);
        let max = st.months.iter().map(|m| m.1).max().unwrap_or(1).max(1) as f32;
        let n = st.months.len() as f32;
        let area = Rect::from_min_max(pos2(rect.left() + 20.0, rect.top() + 56.0), pos2(rect.right() - 20.0, rect.bottom() - 34.0));
        let slot = area.width() / n;
        let bw = (slot * 0.56).min(44.0);
        let last = st.months.len() - 1;
        for (i, (key, ms)) in st.months.iter().enumerate() {
            let h = (*ms as f32 / max * area.height()).max(if *ms > 0 { 4.0 } else { 2.0 });
            let cx = area.left() + slot * (i as f32 + 0.5);
            let bar = Rect::from_min_max(pos2(cx - bw / 2.0, area.bottom() - h), pos2(cx + bw / 2.0, area.bottom()));
            let col = if i == last { t.accent } else { fade(t.accent, 0.45) };
            ui.painter().rect_filled(bar, CornerRadius { nw: 6, ne: 6, sw: 2, se: 2 }, col);
            let m: usize = key.get(5..7).and_then(|x| x.parse().ok()).unwrap_or(1);
            let label = &MONTHS[(m + 11) % 12][..3];
            ui.painter().text(pos2(cx, area.bottom() + 16.0), Align2::CENTER_CENTER, label, r(11.5), if i == last { t.text } else { t.text2 });
            if *ms as f32 == max && *ms > 0 {
                ui.painter().text(pos2(cx, bar.top() - 10.0), Align2::CENTER_CENTER, short_time(*ms), b(11.5), t.text);
            }
        }
    }

    // ---- Settings ----------------------------------------------------------------------

    fn settings(&mut self, ui: &mut Ui, v: &View, s: &Snap) {
        kit::title(ui, "Settings", 36.0);
        ui.add_space(14.0);
        // Sizes on disk and memory change slowly: read them every few
        // seconds, off the window thread.
        let done = self.facts_job.as_ref().and_then(|j| j.lock().unwrap().take());
        if let Some(r) = done {
            self.facts_job = None;
            if let Ok(f) = r {
                self.facts = f;
            }
        }
        if self.facts.stale() && self.facts_job.is_none() {
            self.facts_job = Some(super::spawn(|| Ok(Facts::read())));
        }
        if ui.available_width() >= 860.0 {
            ui.horizontal_top(|ui| {
                ui.vertical(|ui| {
                    ui.set_width(260.0);
                    self.settings_nav(ui);
                });
                ui.add_space(22.0);
                ui.vertical(|ui| {
                    ui.set_width(ui.available_width());
                    self.settings_module(ui, v, s);
                });
            });
        } else {
            ui.horizontal_wrapped(|ui| {
                for (i, (_, name, _)) in MODULES.iter().enumerate() {
                    if kit::chip(ui, name, self.set_tab == i).clicked() {
                        self.set_tab = i;
                    }
                }
            });
            ui.add_space(18.0);
            self.settings_module(ui, v, s);
        }
    }

    /// The list of modules, as the phone's Settings groups them.
    fn settings_nav(&mut self, ui: &mut Ui) {
        let t = th();
        let h = 60.0;
        let w = ui.available_width();
        let (card, _) = ui.allocate_exact_size(vec2(w, h * MODULES.len() as f32 + 12.0), Sense::hover());
        glass(ui.painter(), card, 18.0, t.glass, false);
        for (i, (icon, name, help)) in MODULES.iter().enumerate() {
            let row = Rect::from_min_size(pos2(card.left() + 6.0, card.top() + 6.0 + i as f32 * h), vec2(w - 12.0, h));
            let resp = ui.interact(row, Id::new(("set-nav", i)), Sense::click()).on_hover_cursor(CursorIcon::PointingHand);
            let on = self.set_tab == i;
            if on || resp.hovered() {
                let fill = if on { fade(t.accent, 0.16) } else { t.fill };
                ui.painter().rect_filled(row.shrink(2.0), CornerRadius::same(13), fill);
            }
            let tile = Rect::from_center_size(pos2(row.left() + 28.0, row.center().y), vec2(36.0, 36.0));
            ui.painter().rect_filled(tile, CornerRadius::same(11), fade(t.accent, if on { 0.30 } else { 0.16 }));
            draw_icon(ui.painter(), *icon, tile.shrink(9.0), t.accent, false);
            let tw = row.width() - 70.0;
            text_line(ui, pos2(tile.right() + 12.0, row.center().y - 9.0), name, b(14.0), if on { t.accent } else { t.text }, tw);
            text_line(ui, pos2(tile.right() + 12.0, row.center().y + 10.0), help, r(12.0), t.text2, tw);
            if resp.clicked() {
                self.set_tab = i;
            }
        }
    }

    fn settings_module(&mut self, ui: &mut Ui, v: &View, s: &Snap) {
        let t = th();
        let (icon, name, _) = MODULES[self.set_tab.min(MODULES.len() - 1)];
        let (head, _) = ui.allocate_exact_size(vec2(ui.available_width(), 40.0), Sense::hover());
        draw_icon(ui.painter(), icon, Rect::from_min_size(pos2(head.left(), head.center().y - 12.0), vec2(24.0, 24.0)), t.accent, false);
        text_line(ui, pos2(head.left() + 36.0, head.center().y), name, b(22.0), t.text, head.width() - 40.0);
        ui.add_space(10.0);
        match self.set_tab {
            0 => self.set_appearance(ui),
            1 => self.set_playback(ui),
            2 => self.set_sources(ui, s),
            3 => set_downloads(ui),
            4 => self.set_recommendations(ui, s),
            5 => self.set_performance(ui),
            6 => self.set_devices(ui, v, s),
            _ => self.set_about(ui, s),
        }
        // Room to scroll the last row above the floating player.
        ui.add_space(110.0);
    }

    fn set_appearance(&mut self, ui: &mut Ui) {
        let t = th();
        let mut look = self.look.clone();
        settings_group(ui, "Theme");
        let rows: [(&str, &str, Choices); 5] = [
            ("Mode", "Automatic follows Windows", &[("auto", "Automatic"), ("dark", "Dark"), ("light", "Light")]),
            ("Liquid Glass", "How see-through surfaces are", &[("frosted", "Frosted"), ("liquid", "Liquid"), ("clear", "Clear")]),
            ("Background", "The playing song's cover behind everything", &[("fluid", "Fluid"), ("blur", "Blur")]),
            ("Animations", "Automatic follows Windows' animation effects", &[("auto", "Automatic"), ("full", "Full"), ("reduced", "Reduced")]),
            ("Player", "The floating player's width", &[("pill", "Pill"), ("wide", "Wide")]),
        ];
        self.choice_rows(ui, &mut look, &rows, |l, k| match k {
            0 => &mut l.mode,
            1 => &mut l.glass,
            2 => &mut l.background,
            3 => &mut l.motion,
            _ => &mut l.player,
        });
        if !self.sys.transparency {
            ui.label(RichText::new("Windows' transparency effects are off, so surfaces are solid.").size(12.5).color(t.text2));
            ui.add_space(8.0);
        }
        ui.add_space(14.0);
        settings_group(ui, "Lyrics");
        let rows: [(&str, &str, Choices); 2] = [
            ("Style", "Word by word when the lyrics are timed so", &[("words", "Word by word"), ("lines", "Lines"), ("calm", "Calm")]),
            ("Alignment", "", &[("left", "Left"), ("center", "Centre")]),
        ];
        self.choice_rows(ui, &mut look, &rows, |l, k| if k == 0 { &mut l.lyrics_style } else { &mut l.lyrics_align });
        if switch_row(ui, "Romanized lyrics", "Latin letters under Hindi, Telugu, Tamil, Korean, Japanese kana, Russian…", look.romanize, "sw-roman") {
            look.romanize = !look.romanize;
        }
        ui.add_space(14.0);
        if button_row(ui, "Reset the look", "Back to LOOP's own look. Your music and phones are not affected.", "Reset", look == Look::default()) {
            look = Look::default();
        }
        self.set_look(look);
    }

    fn set_playback(&mut self, ui: &mut Ui) {
        let mut p = core::app().state.lock().unwrap().store.prefs.clone();
        settings_group(ui, "Sound");
        let q = if p.quality == "saver" { 1 } else { 0 };
        if let Some(i) = seg_row(ui, "Audio quality", "Data saver picks the lowest quality a source offers", &["Best", "Data saver"], q, "set-quality") {
            p.quality = if i == 1 { "saver" } else { "best" }.into();
        }
        ui.add_space(14.0);
        settings_group(ui, "Queue");
        if switch_row(ui, "Prepare the next song", "Opens it ahead, so Next and the end of a song start at once", p.preload, "sw-preload") {
            p.preload = !p.preload;
        }
        if switch_row(ui, "Autoplay", "When the queue ends here, songs by the same artists keep playing", p.autoplay, "sw-autoplay") {
            p.autoplay = !p.autoplay;
        }
        note(ui, "A song that cannot play is looked for in your other sources (same title, artist and length), then skipped. Crossfade and gapless playback are not available on this PC.");
        core::set_prefs(p);
    }

    fn set_sources(&mut self, ui: &mut Ui, s: &Snap) {
        let t = th();
        let mut p = core::app().state.lock().unwrap().store.prefs.clone();
        let (all, loaded, plugins) = (self.facts.all.clone(), self.facts.loaded.clone(), self.facts.plugins);
        settings_group(ui, "Installed");
        if all.is_empty() {
            note(ui, "No music sources yet. LOOP uses the same sources as your phone to play, search and show lyrics on this PC.");
        }
        for (id, name) in &all {
            let off = p.disabled.contains(id);
            let status = if off {
                "Off: not searched and never loaded"
            } else if loaded.contains(id) {
                "On · loaded now"
            } else {
                "On · loads when needed"
            };
            if switch_row(ui, name, status, !off, ("sw-src", id)) {
                if off {
                    p.disabled.retain(|x| x != id);
                } else {
                    p.disabled.push(id.clone());
                }
            }
        }
        ui.add_space(14.0);
        settings_group(ui, "Install and update");
        let label = if s.sources.is_empty() { "Get sources" } else { "Update" };
        let help = match &s.busy {
            Some(b) => b.clone(),
            None => "Music, lyrics and chart sources from LOOP's plugin repository".into(),
        };
        if button_row(ui, "Get or update music sources", &help, label, s.busy.is_some()) {
            core::get_sources();
            self.home = None;
        }
        if let Some(e) = &s.error {
            ui.label(RichText::new(e).color(Color32::from_rgb(0xe0, 0x7a, 0x5f)));
        }
        value_row(ui, "Stored in", &sources::dir().display().to_string(), &size_label(plugins));
        let _ = t;
        core::set_prefs(p);
    }

    fn set_recommendations(&mut self, ui: &mut Ui, s: &Snap) {
        let mut p = core::app().state.lock().unwrap().store.prefs.clone();
        settings_group(ui, "Autoplay");
        if switch_row(ui, "Keep the music going", "When the queue ends on this PC, songs by the same artists are added", p.autoplay, "sw-autoplay2") {
            p.autoplay = !p.autoplay;
        }
        ui.add_space(14.0);
        settings_group(ui, "Listening history");
        let recent = s.lib.recent.len();
        value_row(
            ui,
            "From your phone",
            "Recently played, most played and LOOP Wrapped come from your phone",
            &if recent == 0 { "Nothing yet".to_string() } else { format!("{recent} recent songs") },
        );
        let n = core::app().state.lock().unwrap().store.searches.len();
        if button_row(ui, "Recent searches", &format!("{n} saved on this PC"), "Clear", n == 0) {
            let mut st = core::app().state.lock().unwrap();
            st.store.searches.clear();
            st.store.save();
        }
        note(ui, "Personal recommendations are made on your phone from what you play and like; its Home shows them. On this PC, Home shows your music sources' picks and charts.");
        core::set_prefs(p);
    }

    fn set_performance(&mut self, ui: &mut Ui) {
        let mut look = self.look.clone();
        let (art, mem, loaded) = (self.facts.art, self.facts.mem, self.facts.loaded.len());
        settings_group(ui, "Performance");
        let efficient = look.background == "blur" && look.motion == "reduced";
        let balanced = look.background == "fluid" && look.motion == "auto";
        let (labels, chosen): (&[&str], usize) = match (balanced, efficient) {
            (true, _) => (&["Balanced", "Efficient"], 0),
            (_, true) => (&["Balanced", "Efficient"], 1),
            _ => (&["Balanced", "Efficient", "Custom"], 2),
        };
        if let Some(i) = seg_row(ui, "Performance mode", "Efficient keeps the cover still and animations short: the least CPU", labels, chosen, "set-perf") {
            match i {
                0 => {
                    look.background = "fluid".into();
                    look.motion = "auto".into();
                }
                1 => {
                    look.background = "blur".into();
                    look.motion = "reduced".into();
                }
                _ => {}
            }
        }
        let motion = ["auto", "full", "reduced"].iter().position(|m| *m == look.motion).unwrap_or(0);
        if let Some(i) = seg_row(ui, "Animations", "Automatic follows Windows' animation effects", &["Automatic", "Full", "Reduced"], motion, "set-motion") {
            look.motion = ["auto", "full", "reduced"][i].into();
        }
        self.set_look(look);
        ui.add_space(14.0);
        settings_group(ui, "Storage");
        if button_row(ui, "Artwork cache", &if art == 0 { "No covers saved yet; kept under 120 MB".to_string() } else { format!("{} on this PC, kept under 120 MB. Covers download again when needed.", size_label(art)) }, "Clear", art == 0) {
            crate::ui::clear_art_cache();
            self.facts = Facts::default();
        }
        if button_row(ui, "Music sources in memory", &format!("{loaded} loaded now; unused ones leave after two minutes"), "Unload now", loaded == 0) {
            let here = core::app().state.lock().unwrap().place == core::Place::Here;
            std::thread::spawn(move || sources::unload(here.then_some("content-resolver")));
            self.facts = Facts::default();
        }
        value_row(ui, "Memory", "LOOP's own memory now; the window closed to the tray uses far less", &format!("{} MB", mem.1 >> 20));
        value_row(ui, "Data folder", &crate::model::home().display().to_string(), "");
    }

    fn set_devices(&mut self, ui: &mut Ui, v: &View, s: &Snap) {
        let t = th();
        settings_group(ui, "Now playing");
        let here = v.place == core::Place::Here;
        let device = if here {
            crate::model::pc_name()
        } else if let Some(p) = &s.phone {
            p.clone()
        } else {
            "Nothing".into()
        };
        let song = v.track.as_ref().map(|t| format!("{} · {}", t.title, t.artist)).unwrap_or_else(|| "No song".into());
        let state = if v.loading { "Starting…" } else if v.playing { "Playing" } else { "Paused" };
        value_row(ui, &format!("Playing on {device}"), &song, if v.track.is_some() { state } else { "" });
        let conn = match (&s.phone, s.paired.is_empty()) {
            (Some(p), _) => format!("{p} is connected"),
            (None, true) => "No phone paired yet".into(),
            (None, false) => "Looking for your phone on this network…".into(),
        };
        let can_take = !here && (s.phone.is_some() || v.track.is_some());
        let can_give = here && s.phone.is_some();
        if can_give {
            if button_row(ui, "Connection", &conn, &format!("Play on {}", s.phone.clone().unwrap_or_default()), s.taking) {
                self.acts.push(Action::SendToPhone);
            }
        } else if button_row(ui, "Connection", &conn, "Play on this PC", !can_take || s.taking) {
            self.acts.push(Action::PlayHere);
        }
        ui.add_space(14.0);
        settings_group(ui, "Paired phones");
        if s.paired.is_empty() {
            note(ui, "No phone paired yet.");
        }
        for p in &s.paired {
            let on = s.phone.as_deref() == Some(p.as_str());
            value_row(ui, p, if on { "Connected" } else { "Paired · not on this network now" }, if on { "●" } else { "" });
        }
        if button_row(ui, "Pair a phone", "On the phone: Settings → Computer → Scan QR code", "Show QR code", false) {
            self.open(Page::Pair);
        }
        if !s.paired.is_empty() {
            if !self.confirm_forget {
                if button_row(ui, "Forget phones", "Every phone will need to scan the QR code again", "Forget…", false) {
                    self.confirm_forget = true;
                }
            } else if button_row(ui, "Forget every phone?", "They will need to scan the QR code again", "Forget all", false) {
                let mut st = core::app().state.lock().unwrap();
                st.store.forget_phones();
                st.link = None;
                st.phone = None;
                self.confirm_forget = false;
                self.qr = None;
            }
        }
        ui.add_space(14.0);
        settings_group(ui, "This PC");
        let on = *self.autostart.get_or_insert_with(autostart_on);
        if switch_row(ui, "Start LOOP with Windows", "In the tray, so your phone can always find this PC", on, "sw-auto") {
            set_autostart(!on);
            self.autostart = Some(autostart_on());
        }
        note(ui, "Closing the window keeps LOOP in the tray. Media keys, headset buttons and the Windows media controls play, pause and skip on whichever device plays now.");
        let _ = t;
    }

    fn set_about(&mut self, ui: &mut Ui, s: &Snap) {
        let t = th();
        let mark = self.textures.get(2).map(|t| t.id());
        let ctx = ui.ctx().clone();
        let word = self.wordmark.texture(&ctx, 40.0).id();
        group_card(ui, |ui| {
            let (row, _) = ui.allocate_exact_size(vec2(ui.available_width(), 64.0), Sense::hover());
            let icon = Rect::from_min_size(pos2(row.left(), row.top()), vec2(64.0, 64.0));
            if let Some(m) = mark {
                egui::Image::new((m, icon.size())).paint_at(ui, icon);
            }
            let wm = Rect::from_min_size(pos2(icon.right() + 18.0, row.center().y - 22.0), vec2(40.0 * super::brand::aspect(), 40.0));
            egui::Image::new((word, wm.size())).tint(t.text).paint_at(ui, wm);
            text_line(ui, pos2(wm.right() + 16.0, row.center().y + 2.0), &format!("for Windows {}", env!("CARGO_PKG_VERSION")), r(13.5), t.text2, row.right() - wm.right() - 20.0);
        });
        ui.add_space(14.0);
        settings_group(ui, "Updates");
        let (help, busy) = match self.update.as_ref().map(|j| j.lock().unwrap().clone()) {
            None => ("Compares this version with the latest LOOP release".to_string(), false),
            Some(None) => ("Checking…".to_string(), true),
            Some(Some(Ok(tag))) if newer(&tag, env!("CARGO_PKG_VERSION")) => (format!("LOOP {tag} is available on the releases page"), false),
            Some(Some(Ok(_))) => ("This is the latest version".to_string(), false),
            Some(Some(Err(e))) => (format!("Could not check: {e}"), false),
        };
        if button_row(ui, "Check for updates", &help, "Check", busy) {
            self.update = Some(super::spawn(latest_release));
        }
        if button_row(ui, "Releases", "Downloads and what changed in each version", "Open", false) {
            ui.ctx().open_url(egui::OpenUrl::new_tab(RELEASES));
        }
        ui.add_space(14.0);
        settings_group(ui, "Licences");
        note(ui, "LOOP is open source under the GNU GPL 2.0. Icons: Lucide (ISC licence). Wordmark: from the Great Vibes typeface (SIL Open Font License), as on the phone. Music sources are plugins from their own authors.");
        note(ui, "The liquid-glass look is inspired by the LiquidMusic theme and the Liquid Lyrics extension, drawn by LOOP's own code on the CPU.");
        ui.add_space(14.0);
        settings_group(ui, "Diagnostics");
        let d = diagnostics(s);
        for (k, val) in &d {
            value_row(ui, k, "", val);
        }
        if button_row(ui, "Copy diagnostics", "For a bug report; no music, library or phone names leave this PC unless you paste them", "Copy", false) {
            let text: String = d.iter().map(|(k, v)| format!("{k}: {v}\n")).collect();
            ui.ctx().copy_text(text);
            core::say(&mut core::app().state.lock().unwrap(), "Diagnostics copied");
        }
    }

    /// Rows of a label and a segmented choice; `field` picks the setting.
    fn choice_rows(&mut self, ui: &mut Ui, look: &mut Look, rows: &[(&str, &str, Choices)], field: impl Fn(&mut Look, usize) -> &mut String) {
        let t = th();
        for (k, (label, help, options)) in rows.iter().enumerate() {
            let (row, _) = ui.allocate_exact_size(vec2(ui.available_width(), 58.0), Sense::hover());
            glass(ui.painter(), row, 14.0, t.glass, false);
            let seg_w = (options.len() as f32 * 104.0).min(row.width() * 0.55);
            let lw = row.width() - seg_w - 50.0;
            if help.is_empty() {
                text_line(ui, pos2(row.left() + 18.0, row.center().y), label, b(14.5), t.text, lw);
            } else {
                text_line(ui, pos2(row.left() + 18.0, row.center().y - 9.0), label, b(14.5), t.text, lw);
                text_line(ui, pos2(row.left() + 18.0, row.center().y + 11.0), help, r(12.5), t.text2, lw);
            }
            let value = field(look, k);
            let chosen = options.iter().position(|o| o.0 == value.as_str()).unwrap_or(0);
            let seg = Rect::from_min_size(pos2(row.right() - seg_w - 12.0, row.center().y - 17.0), vec2(seg_w, 34.0));
            let labels: Vec<&str> = options.iter().map(|o| o.1).collect();
            if let Some(i) = kit::segmented(ui, seg, &labels, chosen, ("set", *label)) {
                *value = options[i].0.to_string();
            }
            ui.add_space(8.0);
        }
    }

    fn pairing(&mut self, ui: &mut Ui, s: &Snap) {
        let t = th();
        let uri = link::pairing_uri();
        if self.qr.as_ref().map(|q| &q.0) != Some(&uri) {
            if let Ok(code) = qrcode::QrCode::new(uri.as_bytes()) {
                let w = code.width();
                let dark = code.to_colors().iter().map(|c| *c == qrcode::Color::Dark).collect();
                self.qr = Some((uri.clone(), dark, w));
            }
        }
        ui.add_space(10.0);
        let w = ui.available_width();
        let cw = w.min(560.0);
        let (card, _) = ui.allocate_exact_size(vec2(w, 560.0), Sense::hover());
        let card = Rect::from_center_size(pos2(card.center().x, card.top() + 280.0), vec2(cw, 560.0));
        glass(ui.painter(), card, 24.0, t.glass, true);
        text_mid(ui, pos2(card.center().x, card.top() + 44.0), "Connect your phone", b(28.0), t.text, cw - 40.0);
        text_mid(ui, pos2(card.center().x, card.top() + 78.0), "In LOOP on your phone: Settings → Computer → Scan QR code", r(14.5), t.text2, cw - 40.0);
        if let Some((_, dark, n)) = &self.qr {
            let side = 280.0;
            let rect = Rect::from_center_size(pos2(card.center().x, card.top() + 250.0), vec2(side, side));
            let p = ui.painter();
            p.rect_filled(rect.expand(6.0), CornerRadius::same(20), Color32::WHITE);
            let quiet = 2.0;
            let cell = side / (*n as f32 + quiet * 2.0);
            for (i, on) in dark.iter().enumerate() {
                if *on {
                    let (x, y) = ((i % n) as f32, (i / n) as f32);
                    let min = rect.min + vec2((x + quiet) * cell, (y + quiet) * cell);
                    p.rect_filled(Rect::from_min_size(min, vec2(cell + 0.5, cell + 0.5)), CornerRadius::ZERO, Color32::BLACK);
                }
            }
        }
        let mut y = card.top() + 424.0;
        if let Some(n) = &s.phone {
            text_mid(ui, pos2(card.center().x, y), &format!("{n} is connected."), b(15.0), t.accent, cw - 40.0);
            y += 26.0;
        }
        kit::text_wrap(ui, pos2(card.left() + 40.0, y), "Scan it once. After that your phone finds this PC by itself whenever both are on the same Wi-Fi.", r(14.0), t.text2, cw - 80.0, 3);
        y += 48.0;
        if link::local_ip().is_none() {
            text_mid(ui, pos2(card.center().x, y), "This PC is not on a home network. Connect it to Wi-Fi or a cable.", r(13.0), Color32::from_rgb(0xe0, 0x7a, 0x5f), cw - 40.0);
            y += 22.0;
        }
        kit::text_wrap(ui, pos2(card.left() + 40.0, y), "If Windows asks, allow LOOP on private networks, and set your Wi-Fi to Private in Windows settings.", r(12.5), t.text3, cw - 80.0, 3);
    }
}

fn settings_group(ui: &mut Ui, name: &str) {
    let t = th();
    ui.label(RichText::new(name.to_uppercase()).font(b(12.0)).color(t.text2));
    ui.add_space(6.0);
}

/// A glass card around free content.
fn group_card(ui: &mut Ui, add: impl FnOnce(&mut Ui)) {
    let t = th();
    let w = ui.available_width();
    let where_ = ui.cursor().min;
    let idx = ui.painter().add(egui::Shape::Noop);
    let resp = egui::Frame::new().inner_margin(18.0).show(ui, |ui| {
        ui.set_width(w - 36.0);
        add(ui);
    });
    let rect = Rect::from_min_size(where_, vec2(w, resp.response.rect.height()));
    // Painted under the content, now that its height is known.
    let fill = t.glass;
    let cr = CornerRadius::same(14);
    ui.painter().set(idx, egui::Shape::rect_filled(rect, cr, fill));
    ui.painter().rect_stroke(rect, cr, Stroke::new(1.0, t.edge), egui::StrokeKind::Inside);
}

// ---- Settings modules -----------------------------------------------------------

/// The Settings modules, in the order the phone's Settings groups them.
const MODULES: [(Icon, &str, &str); 8] = [
    (Icon::Palette, "Appearance", "Theme, glass, animations, lyrics"),
    (Icon::PlayCircle, "Playback", "Quality, next song, autoplay"),
    (Icon::Plug, "Music sources", "Plugins on this PC"),
    (Icon::Download, "Downloads", "Offline music"),
    (Icon::Sparkle, "Recommendations", "Autoplay and history"),
    (Icon::Gauge, "Performance and storage", "Effects, caches, memory"),
    (Icon::Devices, "Devices", "Phones and playback"),
    (Icon::Info, "About", "Version, licences, diagnostics"),
];

const RELEASES: &str = "https://github.com/PVenkataNarasimha/Loop/releases";

/// What Settings shows about this PC, read off the window thread.
#[derive(Default)]
pub struct Facts {
    at: Option<std::time::Instant>,
    art: u64,
    plugins: u64,
    all: Vec<(String, String)>,
    loaded: Vec<String>,
    mem: (u64, u64),
}

impl Facts {
    pub fn read() -> Facts {
        Facts {
            at: Some(std::time::Instant::now()),
            art: crate::ui::art_cache_size(),
            plugins: sources::disk_size(),
            all: sources::all_sources(),
            loaded: sources::loaded_ids(),
            mem: crate::memory(),
        }
    }

    pub fn stale(&self) -> bool {
        self.at.is_none_or(|a| a.elapsed() > Duration::from_secs(3))
    }
}

const ROW: f32 = 58.0;

/// A setting's row: its name and what it does at the left, room for its
/// control at the right.
fn setting_row(ui: &mut Ui, title: &str, help: &str, right: f32) -> Rect {
    let t = th();
    let (row, _) = ui.allocate_exact_size(vec2(ui.available_width(), ROW), Sense::hover());
    glass(ui.painter(), row, 14.0, t.glass, false);
    let lw = row.width() - right - 40.0;
    if help.is_empty() {
        text_line(ui, pos2(row.left() + 18.0, row.center().y), title, b(14.5), t.text, lw);
    } else {
        text_line(ui, pos2(row.left() + 18.0, row.center().y - 9.0), title, b(14.5), t.text, lw);
        text_line(ui, pos2(row.left() + 18.0, row.center().y + 11.0), help, r(12.5), t.text2, lw);
    }
    ui.add_space(8.0);
    row
}

/// A row with a switch; true when it was flipped.
fn switch_row(ui: &mut Ui, title: &str, help: &str, on: bool, id: impl std::hash::Hash + std::fmt::Debug) -> bool {
    let row = setting_row(ui, title, help, 80.0);
    kit::switch(ui, pos2(row.right() - 64.0, row.center().y - 14.0), on, id)
}

/// A row with a segmented choice; the new choice when one was made.
fn seg_row(ui: &mut Ui, title: &str, help: &str, labels: &[&str], chosen: usize, id: impl std::hash::Hash + std::fmt::Debug) -> Option<usize> {
    let w = ui.available_width();
    let seg_w = (labels.len() as f32 * 104.0).min(w * 0.55);
    let row = setting_row(ui, title, help, seg_w);
    let seg = Rect::from_min_size(pos2(row.right() - seg_w - 12.0, row.center().y - 17.0), vec2(seg_w, 34.0));
    kit::segmented(ui, seg, labels, chosen, id).filter(|i| *i != chosen)
}

/// A row with a button; true when it was pressed.
fn button_row(ui: &mut Ui, title: &str, help: &str, label: &str, disabled: bool) -> bool {
    let t = th();
    let bw = text_width(ui, label, b(13.5)) + 34.0;
    let row = setting_row(ui, title, help, bw);
    let btn = Rect::from_min_size(pos2(row.right() - bw - 12.0, row.center().y - 17.0), vec2(bw, 34.0));
    let resp = ui.interact(btn, Id::new(("set-btn", title)), if disabled { Sense::hover() } else { Sense::click() });
    let fill = if disabled {
        t.fill
    } else if resp.hovered() {
        fade(t.accent, 0.30)
    } else {
        fade(t.accent, 0.18)
    };
    ui.painter().rect_filled(btn, CornerRadius::same(17), fill);
    let color = if disabled { t.text3 } else { t.accent };
    ui.painter().text(btn.center(), Align2::CENTER_CENTER, label, b(13.5), color);
    if !disabled {
        resp.clone().on_hover_cursor(CursorIcon::PointingHand);
    }
    !disabled && resp.clicked()
}

/// A row that shows a value.
fn value_row(ui: &mut Ui, title: &str, help: &str, value: &str) {
    let t = th();
    let vw = if value.is_empty() { 0.0 } else { text_width(ui, value, r(13.5)).min(260.0) + 10.0 };
    let row = setting_row(ui, title, help, vw);
    if !value.is_empty() {
        let c = if value == "●" { t.accent } else { t.text2 };
        ui.painter().text(pos2(row.right() - 18.0, row.center().y), Align2::RIGHT_CENTER, value, r(13.5), c);
    }
}

/// A short explanation under a group.
fn note(ui: &mut Ui, text: &str) {
    ui.add_space(2.0);
    ui.label(RichText::new(text).size(12.5).color(th().text2));
    ui.add_space(8.0);
}

/// Downloads: where they live, said plainly. The PC streams; nothing here
/// pretends to download.
fn set_downloads(ui: &mut Ui) {
    settings_group(ui, "On this PC");
    value_row(ui, "Downloads", "LOOP for Windows streams from your music sources", "On your phone");
    value_row(ui, "Offline music", "Songs saved on your phone play here when a source has the same song", "Found automatically");
    value_row(ui, "Smart downloads", "Chosen on your phone: Settings → Smart downloads", "On your phone");
    note(ui, "Download quality, storage use and download history are in the phone's Settings → Downloads.");
}

pub fn size_label(bytes: u64) -> String {
    match bytes {
        0 => "nothing".into(),
        b if b < 1 << 20 => format!("{} KB", b.div_ceil(1024)),
        b if b < 1 << 30 => format!("{:.1} MB", b as f64 / 1_048_576.0),
        b => format!("{:.2} GB", b as f64 / 1_073_741_824.0),
    }
}

/// Whether release `tag` ("v0.5.1") is newer than version `mine` ("0.5.0").
pub fn newer(tag: &str, mine: &str) -> bool {
    let nums = |s: &str| -> Vec<u64> { s.trim_start_matches(['v', 'V']).split('.').map(|p| p.trim().parse().unwrap_or(0)).collect() };
    nums(tag) > nums(mine)
}

/// The tag of the latest LOOP release on GitHub.
fn latest_release() -> Result<String, String> {
    let v: serde_json::Value = crate::audio::client()
        .get("https://api.github.com/repos/PVenkataNarasimha/Loop/releases/latest")
        .header("User-Agent", "LOOP")
        .header("Accept", "application/vnd.github+json")
        .timeout(Duration::from_secs(15))
        .send()
        .and_then(|r| r.error_for_status())
        .and_then(|r| r.bytes())
        .map_err(|e| if e.is_connect() || e.is_timeout() { "no connection".to_string() } else { e.to_string() })
        .and_then(|b| serde_json::from_slice(&b).map_err(|e| e.to_string()))?;
    v["tag_name"].as_str().map(String::from).ok_or_else(|| "no release found".into())
}

/// Facts for a bug report. No song, library or phone names.
fn diagnostics(s: &Snap) -> Vec<(String, String)> {
    let st = core::app().state.lock().unwrap();
    let place = match st.place {
        core::Place::Here => "this PC",
        core::Place::Phone => "phone",
    };
    let out = vec![
        ("Version".into(), format!("LOOP for Windows {}", env!("CARGO_PKG_VERSION"))),
        ("Plays on".into(), place.into()),
        ("Phone".into(), if s.phone.is_some() { "connected".into() } else if s.paired.is_empty() { "none paired".into() } else { format!("{} paired, not connected", s.paired.len()) }),
        ("Music sources".into(), format!("{} on, {} loaded", st.sources.ids.len(), sources::loaded_ids().len())),
        ("Network".into(), format!("{} · port {}", if link::local_ip().is_some() { "home network" } else { "no home network" }, link::port())),
        ("Next song prepared".into(), if st.store.prefs.preload { "on".into() } else { "off".into() }),
    ];
    out
}

pub fn listen_time(ms: u64) -> String {
    let m = ms / 60_000;
    if m < 60 {
        return format!("{m} min");
    }
    let h = m / 60;
    if h < 48 {
        format!("{h} h {} min", m % 60)
    } else {
        format!("{:.1} days", m as f32 / 1440.0)
    }
}

fn short_time(ms: u64) -> String {
    let m = ms as f32 / 60_000.0;
    if m < 60.0 {
        format!("{}m", m.round())
    } else if m < 60.0 * 48.0 {
        format!("{}h", (m / 60.0).round())
    } else {
        format!("{:.1}d", m / 1440.0)
    }
}

/// Shuffles a list in place (Fisher–Yates).
fn shuffle(list: &mut [Track]) {
    use rand::Rng;
    let mut rng = rand::thread_rng();
    for i in (1..list.len()).rev() {
        list.swap(i, rng.gen_range(0..=i));
    }
}

// ---- Start with Windows ----------------------------------------------------

const RUN_KEY: &str = "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run";

fn reg(args: &[&str]) -> bool {
    use std::os::windows::process::CommandExt;
    std::process::Command::new("reg")
        .args(args)
        .creation_flags(0x0800_0000) // no console window
        .output()
        .is_ok_and(|o| o.status.success())
}

fn autostart_on() -> bool {
    reg(&["query", RUN_KEY, "/v", "LOOP"])
}

fn set_autostart(on: bool) {
    if on {
        let exe = std::env::current_exe().unwrap_or_default();
        let value = format!("\"{}\" --tray", exe.display());
        reg(&["add", RUN_KEY, "/v", "LOOP", "/t", "REG_SZ", "/d", &value, "/f"]);
    } else {
        reg(&["delete", RUN_KEY, "/v", "LOOP", "/f"]);
    }
}

#[cfg(test)]
mod settings_tests {
    use super::*;

    #[test]
    fn compares_release_versions() {
        assert!(newer("v0.5.1", "0.5.0"));
        assert!(newer("v1.0.0", "0.9.9"));
        assert!(!newer("v0.5.0", "0.5.0"));
        assert!(!newer("v0.4.0", "0.5.0"));
    }

    #[test]
    fn sizes_read_plainly() {
        assert_eq!(size_label(0), "nothing");
        assert_eq!(size_label(1536), "2 KB");
        assert_eq!(size_label(5 << 20), "5.0 MB");
    }
}
