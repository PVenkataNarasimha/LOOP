//! The window, in LOOP's liquid-glass look.
//!
//! The design follows two references, drawn in our own code (nothing is
//! copied: LiquidMusic has no licence and Liquid Lyrics is AGPL-3.0):
//!
//! * LiquidMusic: the cover of the song playing fills the window, blurred;
//!   translucent glass surfaces float over it with a hairline edge and a
//!   light rim; the accent comes from the cover, checked for contrast; the
//!   player is a floating capsule with an LCD-style display.
//! * Liquid Lyrics: an immersive Now Playing with the cover flowing behind
//!   big lyrics, sung word by word, fading at the edges, with a media card,
//!   cinema-style full screen and controls that fade when the mouse rests.
//!
//! Navigation is the phone app's: Home, Search, Library and Settings, here
//! in a glass capsule at the top instead of a bar at the bottom.
#![allow(deprecated)] // Id::new: egui 0.38 asks for IdSalt, which is not used everywhere yet.

mod art;
mod brand;
mod icons;
mod kit;
mod pages;
mod player;
mod stage;
pub mod theme;

pub use art::{cache_size as art_cache_size, clear_cache as clear_art_cache, warm as warm_art};

use crate::browse::{self, Collection, Item, Kind, Line, Shelf};
use crate::core::{self, Action, View};
use crate::model::{Library, Look, Track};
use crate::sources;
use art::{Backdrop, Images};
use egui::{pos2, vec2, Align2, Color32, CornerRadius, CursorIcon, FontData, FontDefinitions, FontFamily, Id, Pos2, Rect, Sense, Stroke, TextureHandle, Ui};
use kit::{b, draw_icon, r, text_line, Icon};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use theme::{fade, glass, mix, th, Theme};

/// Under everything before the first frame is drawn.
pub const BG: Color32 = Color32::from_rgb(12, 12, 14);

/// The gap between floating surfaces, as in LiquidMusic.
const GAP: f32 = 10.0;
const TOOLBAR: f32 = 44.0;
/// Glass corner radius of panels.
const PANEL_R: f32 = 20.0;

pub fn setup(ctx: &egui::Context) {
    let mut fonts = FontDefinitions::default();
    let windows = std::path::Path::new("C:\\Windows\\Fonts");
    let mut have = vec![];
    for (name, files) in [
        ("segoe", &["segoeui.ttf"][..]),
        ("segoe-bold", &["segoeuib.ttf", "seguisb.ttf"][..]),
        ("nirmala", &["Nirmala.ttc", "Nirmala.ttf"][..]),
        ("nirmala-bold", &["NirmalaB.ttc", "NirmalaB.ttf"][..]),
        ("yugothic", &["YuGothM.ttc", "msgothic.ttc"][..]),
        ("malgun", &["malgun.ttf"][..]),
    ] {
        if let Some(bytes) = files.iter().find_map(|f| std::fs::read(windows.join(f)).ok()) {
            fonts.font_data.insert(name.into(), Arc::new(FontData::from_owned(bytes)));
            have.push(name);
        }
    }
    let base = fonts.families.get(&FontFamily::Proportional).cloned().unwrap_or_default();
    // Segoe first, egui's own fonts for symbols, then Indian, Japanese and
    // Korean scripts for lyrics.
    let family = |first: &str, last: &str| {
        let mut list = vec![];
        if have.contains(&first) {
            list.push(first.to_string());
        }
        list.extend(base.iter().cloned());
        for l in [last, "nirmala", "yugothic", "malgun"] {
            if have.contains(&l) && !list.iter().any(|x| x == l) {
                list.push(l.to_string());
            }
        }
        list
    };
    fonts.families.insert(FontFamily::Proportional, family("segoe", "nirmala"));
    let bold_list = if have.contains(&"segoe-bold") { family("segoe-bold", "nirmala-bold") } else { family("segoe", "nirmala") };
    fonts.families.insert(kit::bold(), bold_list);
    ctx.set_fonts(fonts);
    ctx.all_styles_mut(|s| {
        s.spacing.item_spacing = vec2(8.0, 6.0);
        s.spacing.button_padding = vec2(14.0, 7.0);
        s.spacing.scroll.bar_width = 8.0;
        s.spacing.scroll.floating = true;
        s.interaction.selectable_labels = false;
    });
    style(ctx, &th());
}

/// egui's own widgets (text fields, spinners, tooltips) in the theme.
fn style(ctx: &egui::Context, t: &Theme) {
    let mut v = if t.dark { egui::Visuals::dark() } else { egui::Visuals::light() };
    v.panel_fill = Color32::TRANSPARENT;
    v.window_fill = t.thin;
    v.window_stroke = Stroke::new(1.0, t.edge);
    v.extreme_bg_color = t.fill;
    v.override_text_color = Some(t.text);
    v.selection.bg_fill = theme::fade(t.accent, 0.45);
    v.text_cursor.stroke = Stroke::new(2.0, t.accent);
    v.widgets.noninteractive.bg_stroke = Stroke::NONE;
    v.widgets.noninteractive.fg_stroke = Stroke::new(1.0, t.text2);
    for w in [&mut v.widgets.inactive, &mut v.widgets.hovered, &mut v.widgets.active] {
        w.corner_radius = CornerRadius::same(16);
        w.bg_stroke = Stroke::NONE;
        w.weak_bg_fill = t.fill;
        w.bg_fill = t.fill;
    }
    v.widgets.hovered.weak_bg_fill = t.fill2;
    v.window_corner_radius = CornerRadius::same(12);
    v.popup_shadow = egui::Shadow { offset: [0, 8], blur: 24, spread: 0, color: t.shadow };
    ctx.set_visuals(v);
}

// ---- Work done off the window thread ----------------------------------------

type Job<T> = Arc<Mutex<Option<Result<T, String>>>>;

fn spawn<T: Send + 'static>(f: impl FnOnce() -> Result<T, String> + Send + 'static) -> Job<T> {
    let job: Job<T> = Arc::new(Mutex::new(None));
    let out = job.clone();
    std::thread::spawn(move || {
        let r = f();
        *out.lock().unwrap() = Some(r);
        core::poke();
    });
    job
}

// ---- Pages -------------------------------------------------------------------

#[derive(Clone)]
enum Page {
    Home,
    Search,
    Library,
    Liked,
    Recent,
    Most,
    Wrapped,
    /// A playlist made on the phone, by id.
    PhoneList(String),
    /// An album, artist, playlist or chart from a source.
    Open {
        kind: Kind,
        id: String,
        title: String,
        art: Option<String>,
        job: Job<Collection>,
    },
    /// Every item of a shelf.
    Shelf(Arc<Shelf>),
    Settings,
    Pair,
}

impl Page {
    fn same(&self, o: &Page) -> bool {
        match (self, o) {
            (Page::PhoneList(a), Page::PhoneList(b)) => a == b,
            (Page::Open { id: a, .. }, Page::Open { id: b, .. }) => a == b,
            (Page::Shelf(a), Page::Shelf(b)) => Arc::ptr_eq(a, b),
            _ => std::mem::discriminant(self) == std::mem::discriminant(o),
        }
    }

    /// The tab of the top bar a page belongs to.
    /// The toolbar tab the page belongs to: Home, Library or none
    /// (Search has the search field instead, Settings its button).
    fn tab(&self) -> Option<usize> {
        match self {
            Page::Home | Page::Shelf(_) | Page::Open { .. } => Some(0),
            Page::Search | Page::Settings | Page::Pair => None,
            _ => Some(1),
        }
    }

    fn salt(&self) -> String {
        match self {
            Page::Home => "home".into(),
            Page::Search => "search".into(),
            Page::Library => "library".into(),
            Page::Liked => "liked".into(),
            Page::Recent => "recent".into(),
            Page::Most => "most".into(),
            Page::Wrapped => "wrapped".into(),
            Page::PhoneList(id) => format!("pl{id}"),
            Page::Open { id, .. } => format!("open{id}"),
            Page::Shelf(s) => format!("shelf{}", s.title),
            Page::Settings => "settings".into(),
            Page::Pair => "pair".into(),
        }
    }
}

/// What a frame needs from the shared state, read once.
struct Snap {
    lib: Arc<Library>,
    phone: Option<String>,
    paired: Vec<String>,
    sources: Vec<String>,
    source_ids: Vec<(String, String)>,
    busy: Option<String>,
    error: Option<String>,
    note: Option<String>,
    taking: bool,
    volume: f32,
}

fn snap() -> Snap {
    let s = core::app().state.lock().unwrap();
    Snap {
        lib: s.store.library.clone(),
        phone: s.link.as_ref().map(|l| l.name.clone()),
        paired: s.store.phones.iter().map(|p| p.name.clone()).collect(),
        sources: s.sources.names.clone(),
        source_ids: s.sources.ids.clone(),
        busy: s.sources.busy.clone(),
        error: s.sources.error.clone(),
        note: s.note.as_ref().map(|n| n.0.clone()),
        taking: s.taking.is_some(),
        volume: s.store.volume,
    }
}

/// A search: the words and the source it was limited to.
type Asked = (String, Option<String>);

pub struct Screen {
    page: Page,
    back: Vec<Page>,
    fwd: Vec<Page>,
    /// When the page changed, for its entrance.
    page_since: Instant,
    images: Images,
    backdrop: Backdrop,
    home: Option<(usize, Job<Vec<Shelf>>)>,
    charts: Option<(usize, Job<Vec<Item>>)>,
    query: String,
    typed: Instant,
    /// "Search in": a source id, or every source.
    search_in: Option<String>,
    results: Option<(Asked, Job<Vec<Shelf>>)>,
    lyrics: Option<(String, Job<Vec<Line>>)>,
    lyric_view: stage::LyricsView,
    /// The immersive Now Playing, when open.
    stage: Option<stage::Stage>,
    /// The Up Next panel at the right; None follows the window width.
    queue: Option<bool>,
    devices: bool,
    devices_at: Pos2,
    wordmark: brand::Wordmark,
    seeking: Option<f32>,
    autostart: Option<bool>,
    /// Settings: the module shown.
    set_tab: usize,
    facts: pages::Facts,
    facts_job: Option<Job<pages::Facts>>,
    /// Settings, About: the latest release's tag, when checked.
    update: Option<Job<String>>,
    confirm_forget: bool,
    qr: Option<(String, Vec<bool>, usize)>,
    /// Button presses of this frame, run after it is drawn.
    acts: Vec<Action>,
    go: Option<Page>,
    focus_search: bool,
    /// The appearance settings (saved in the store when changed).
    look: Look,
    sys: theme::System,
    sys_at: Instant,
    accent: theme::Glide,
    textures: Vec<TextureHandle>,
    /// Where the page is drawn; the player floats over its bottom.
    content: Rect,
    /// A song's menu, opened with the right button.
    menu: Option<(Track, egui::Pos2)>,
    /// Horizontal scroll of each shelf, by title.
    shelves: std::collections::HashMap<String, pages::ShelfScroll>,
    /// The last search results shown, kept while a new search runs.
    found: Option<(String, Vec<Shelf>)>,
    /// Library: which tab.
    /// The theme egui's own widgets were last styled with.
    styled: Option<(bool, Color32, Color32)>,
}

impl Screen {
    pub fn new() -> Self {
        let s = snap();
        // The first time: fetch the same sources the phone uses.
        if (s.sources.is_empty() || sources::missing_kind()) && s.busy.is_none() {
            core::get_sources();
        }
        let (pairing, look) = {
            let st = core::app().state.lock().unwrap();
            (st.show_pairing, st.store.look.clone())
        };
        Screen {
            page: if pairing { Page::Pair } else { Page::Home },
            back: vec![],
            fwd: vec![],
            page_since: Instant::now(),
            images: Images::new(),
            backdrop: Backdrop::new(),
            home: None,
            charts: None,
            query: String::new(),
            typed: Instant::now(),
            search_in: None,
            results: None,
            lyrics: None,
            lyric_view: stage::LyricsView::default(),
            stage: None,
            queue: None,
            devices: false,
            devices_at: Pos2::ZERO,
            wordmark: brand::Wordmark::new(),
            seeking: None,
            autostart: None,
            set_tab: 0,
            facts: Default::default(),
            facts_job: None,
            update: None,
            confirm_forget: false,
            qr: None,
            acts: vec![],
            go: None,
            focus_search: false,
            look,
            sys: theme::read_system(),
            sys_at: Instant::now(),
            accent: theme::Glide::new(theme::TEAL),
            textures: vec![],
            content: Rect::NOTHING,
            menu: None,
            shelves: Default::default(),
            found: None,
            styled: None,
        }
        .opened_from_env()
    }

    /// LOOP_OPEN=settings:3 (or home, library, search, pair) opens that page
    /// at start: for testing and screenshots.
    fn opened_from_env(mut self) -> Self {
        if let Ok(v) = std::env::var("LOOP_OPEN") {
            let (page, tab) = v.split_once(':').unwrap_or((v.as_str(), "0"));
            self.page = match page {
                "settings" => Page::Settings,
                "library" => Page::Library,
                "search" => Page::Search,
                "pair" => Page::Pair,
                _ => Page::Home,
            };
            self.set_tab = tab.parse().unwrap_or(0);
        }
        self
    }

    /// Before each frame: takes cover art fetched meanwhile.
    pub fn logic(&mut self, ctx: &egui::Context) {
        self.images.poll(ctx);
        if self.textures.is_empty() {
            let (v, h) = theme::make_ramps(ctx);
            kit::make_swatches(ctx);
            let logo = crate::icon_rgba(128);
            let logo = ctx.load_texture("logo", egui::ColorImage::from_rgba_unmultiplied([128, 128], &logo), egui::TextureOptions::LINEAR);
            self.textures = vec![v, h, logo];
        }
    }

    fn open(&mut self, p: Page) {
        self.go = Some(p);
    }

    fn open_item(&mut self, it: &Item) {
        let (kind, id) = (it.kind.clone(), it.id.clone());
        let job = {
            let (k, i) = (kind.clone(), id.clone());
            spawn(move || browse::open(&k, &i))
        };
        self.open(Page::Open { kind, id, title: it.title.clone(), art: it.art.clone(), job });
    }

    /// Saves a changed look at once.
    fn set_look(&mut self, look: Look) {
        if look != self.look {
            self.look = look.clone();
            let mut st = core::app().state.lock().unwrap();
            st.store.look = look;
            st.store.save();
        }
    }

    pub fn show(&mut self, ui: &mut Ui) {
        let ctx = ui.ctx().clone();
        let view = core::view();
        let s = snap();

        // The theme of this frame: Windows' settings, the look, the cover.
        if self.sys_at.elapsed() > Duration::from_secs(3) {
            self.sys = theme::read_system();
            self.sys_at = Instant::now();
        }
        let art = view.track.as_ref().and_then(|t| t.art.clone());
        let tone = self.images.tone(art.as_deref()).unwrap_or(theme::TEAL);
        let (tone, moving) = self.accent.step(tone, 0.6);
        if moving {
            ctx.request_repaint_after(Duration::from_millis(16));
        }
        let t = Theme::build(&self.look, &self.sys, self.backdrop.avg, tone);
        theme::set(t);
        let key = (t.dark, t.accent, t.thin);
        if self.styled != Some(key) {
            style(&ctx, &t);
            self.styled = Some(key);
        }

        if view.playing || view.loading || s.busy.is_some() {
            ctx.request_repaint_after(Duration::from_millis(250));
        }
        self.keys(&ctx, &view);

        // The artwork behind everything; it moves in Now Playing.
        let fluid = self.look.background != "blur";
        let moving = self.stage.is_some() && view.playing;
        self.backdrop.paint(&ctx, &mut self.images, art.as_deref(), fluid, moving);

        if self.stage.is_some() {
            self.stage_show(ui, &view, &s);
        } else {
            self.window(ui, &view, &s);
        }
        if self.devices {
            self.device_picker(&ctx, &view, &s);
        }
        self.song_menu(&ctx, &s);
        self.toast(&ctx, &s);

        // Navigation and button presses, now that drawing is done.
        if let Some(p) = self.go.take() {
            self.stage = None;
            if !p.same(&self.page) {
                let old = std::mem::replace(&mut self.page, p);
                self.back.push(old);
                if self.back.len() > 50 {
                    self.back.remove(0);
                }
                self.fwd.clear();
                self.page_since = Instant::now();
            }
        }
        for a in self.acts.drain(..) {
            core::act(a);
        }
    }

    /// Everything but Now Playing: the top bar, the page, Up Next and the player.
    fn window(&mut self, ui: &mut Ui, view: &View, s: &Snap) {
        let ctx = ui.ctx().clone();
        let screen = ctx.content_rect();
        let bar = Rect::from_min_max(pos2(screen.left() + GAP, screen.top() + 8.0), pos2(screen.right() - GAP, screen.top() + 8.0 + TOOLBAR));
        self.toolbar(ui, bar, s);

        // Up Next shows beside the page on wide windows, or when asked.
        let queue_on = self.queue.unwrap_or(screen.width() >= 1500.0) && screen.width() >= 1100.0;
        let qw = if queue_on { (screen.width() * 0.22).clamp(300.0, 380.0) } else { 0.0 };
        let top = bar.bottom() + 8.0;
        let content = Rect::from_min_max(pos2(screen.left() + GAP, top), pos2(screen.right() - GAP - if queue_on { qw + GAP } else { 0.0 }, screen.bottom() - GAP));
        self.content = content;
        let t = th();
        glass(ui.painter(), content, PANEL_R, t.content, true);
        let mut inner = ui.new_child(egui::UiBuilder::new().max_rect(content).layout(egui::Layout::top_down(egui::Align::Min)));
        inner.set_clip_rect(content.shrink(1.0));
        // Pages come in with a short fade and rise.
        let k = if t.motion { (self.page_since.elapsed().as_secs_f32() / 0.28).min(1.0) } else { 1.0 };
        if k < 1.0 {
            ctx.request_repaint_after(Duration::from_millis(16));
            inner.multiply_opacity(k * (2.0 - k));
        }
        self.page_body(&mut inner, view, s, (1.0 - k) * 10.0);

        if queue_on {
            let side = Rect::from_min_max(pos2(content.right() + GAP, top), pos2(screen.right() - GAP, screen.bottom() - GAP));
            self.side_panel(ui, side, view, s);
        }
        self.player_pill(&ctx, view, s);
        self.edges(&ctx);
    }

    fn keys(&mut self, ctx: &egui::Context, v: &View) {
        let typing = ctx.memory(|m| m.focused().is_some());
        let mut back = false;
        let mut fwd = false;
        let stage = self.stage.is_some();
        // Sent after the input closure: egui deadlocks on a command sent
        // while its input is borrowed.
        let mut full: Option<bool> = None;
        ctx.input(|i| {
            if !typing && i.key_pressed(egui::Key::Space) {
                self.acts.push(Action::Toggle);
            }
            if i.modifiers.ctrl && (i.key_pressed(egui::Key::K) || i.key_pressed(egui::Key::F)) {
                self.focus_search = true;
            }
            if i.modifiers.ctrl && i.key_pressed(egui::Key::L) {
                self.toggle_stage(stage::Mode::Lyrics);
            }
            if !typing && stage && v.dur_ms > 0 {
                if i.key_pressed(egui::Key::ArrowRight) {
                    self.acts.push(Action::Seek((v.pos_ms + 5000).min(v.dur_ms)));
                }
                if i.key_pressed(egui::Key::ArrowLeft) && !i.modifiers.alt {
                    self.acts.push(Action::Seek(v.pos_ms.saturating_sub(5000)));
                }
            }
            if i.key_pressed(egui::Key::F11) {
                if stage {
                    full = Some(!fullscreen());
                } else {
                    self.stage = Some(stage::Stage::new(stage::Mode::Lyrics));
                    full = Some(true);
                }
            }
            if i.key_pressed(egui::Key::Escape) && !self.devices && self.menu.is_none() {
                if fullscreen() {
                    full = Some(false);
                } else if stage {
                    self.stage = None;
                }
            }
            if i.modifiers.alt && i.key_pressed(egui::Key::ArrowLeft) {
                back = true;
            }
            if i.pointer.button_pressed(egui::PointerButton::Extra1) {
                back = true;
            }
            if i.pointer.button_pressed(egui::PointerButton::Extra2) {
                fwd = true;
            }
        });
        if let Some(on) = full {
            ctx.send_viewport_cmd(egui::ViewportCommand::Fullscreen(on));
        }
        if back {
            if stage {
                self.stage = None;
            } else {
                self.go_back();
            }
        }
        if fwd {
            self.go_forward();
        }
        if self.focus_search && !matches!(self.page, Page::Search) {
            self.open(Page::Search);
        }
    }

    fn toggle_stage(&mut self, mode: stage::Mode) {
        match &mut self.stage {
            Some(st) if st.mode == mode => self.stage = None,
            Some(st) => st.mode = mode,
            None => self.stage = Some(stage::Stage::new(mode)),
        }
    }

    fn go_back(&mut self) {
        if let Some(p) = self.back.pop() {
            let cur = std::mem::replace(&mut self.page, p);
            self.fwd.push(cur);
            self.page_since = Instant::now();
        }
    }

    fn go_forward(&mut self) {
        if let Some(p) = self.fwd.pop() {
            let cur = std::mem::replace(&mut self.page, p);
            self.back.push(cur);
            self.page_since = Instant::now();
        }
    }

    /// Lyrics of the song shown now, fetched when it changes.
    fn lyric_lines(&mut self, v: &View) -> Option<Result<Vec<Line>, String>> {
        let t = v.track.as_ref()?;
        if self.lyrics.as_ref().is_none_or(|l| l.0 != t.id) {
            let tt = t.clone();
            self.lyrics = Some((t.id.clone(), spawn(move || browse::lyrics(&tt))));
        }
        self.lyrics.as_ref()?.1.lock().unwrap().clone()
    }
}

// ---- The top bar -----------------------------------------------------------------

impl Screen {
    /// LiquidMusic's top bar: the LOOP wordmark, back / forward and the
    /// Home / Library capsule on the left; the one search field in the
    /// middle; the sources and phone status, Settings and the window
    /// buttons on the right. Empty parts move the window.
    fn toolbar(&mut self, ui: &mut Ui, bar: Rect, s: &Snap) {
        let ctx = ui.ctx().clone();
        let t = th();
        let drag = ui.interact(bar, Id::new("bar-drag"), Sense::click_and_drag());
        if drag.drag_started() {
            ctx.send_viewport_cmd(egui::ViewportCommand::StartDrag);
        }
        if drag.double_clicked() {
            ctx.send_viewport_cmd(egui::ViewportCommand::Maximized(!maximized()));
        }
        let cy = bar.center().y;
        let h = 38.0;

        // Left: the LOOP wordmark (the phone's), back / forward, then Home
        // and Library in one glass capsule.
        let mut x = bar.left() + 10.0;
        let mark_h = 34.0;
        let tex = self.wordmark.texture(&ctx, mark_h);
        let mark = egui::Rect::from_min_size(pos2(x, cy - mark_h / 2.0 + 1.0), vec2(mark_h * brand::aspect(), mark_h));
        let home_hit = ui.interact(mark, Id::new("logo"), Sense::click()).on_hover_cursor(CursorIcon::PointingHand).on_hover_text("Home");
        egui::Image::new((tex.id(), mark.size())).tint(t.text).paint_at(ui, mark);
        if home_hit.clicked() {
            self.open(Page::Home);
        }
        x = mark.right() + 14.0;
        let nav = Rect::from_min_size(pos2(x, cy - h / 2.0), vec2(76.0, h));
        glass(ui.painter(), nav, h / 2.0, t.glass, false);
        for (i, (icon, on, tip)) in [(Icon::Back, !self.back.is_empty(), "Back (Alt+←)"), (Icon::Forward, !self.fwd.is_empty(), "Forward (Alt+→)")].into_iter().enumerate() {
            let r = Rect::from_min_size(pos2(nav.left() + i as f32 * 38.0, nav.top()), vec2(38.0, h));
            let resp = ui.interact(r, Id::new(("nav", i)), Sense::click());
            let hot = ctx.animate_bool_with_time(resp.id.with("hot"), resp.hovered() && on, 0.12);
            if hot > 0.0 {
                ui.painter().circle_filled(r.center(), 15.0, fade(t.fill, hot));
            }
            draw_icon(ui.painter(), icon, Rect::from_center_size(r.center(), vec2(18.0, 18.0)), if on { t.text } else { t.text3 }, false);
            let resp = if on { resp.on_hover_text(tip) } else { resp };
            if resp.clicked() && on {
                if i == 0 {
                    self.go_back();
                } else {
                    self.go_forward();
                }
            }
        }
        x = nav.right() + 8.0;
        let roomy = bar.width() >= 1100.0;
        let tab_w = if roomy { 102.0 } else { 44.0 };
        let tabs = Rect::from_min_size(pos2(x, cy - h / 2.0), vec2(tab_w * 2.0 + 6.0, h));
        glass(ui.painter(), tabs, h / 2.0, t.glass, false);
        let cur = self.page.tab();
        let slide = ctx.animate_value_with_time(Id::new("tab-x"), cur.unwrap_or(0) as f32, if t.motion { 0.3 } else { 0.0 });
        let shown = ctx.animate_bool_with_time(Id::new("tab-on"), cur.is_some(), if t.motion { 0.2 } else { 0.0 });
        if shown > 0.0 {
            let sel = Rect::from_min_size(pos2(tabs.left() + 3.0 + slide * tab_w, tabs.top() + 3.0), vec2(tab_w, h - 6.0));
            ui.painter().rect_filled(sel, CornerRadius::same(16), fade(t.fill2, shown));
        }
        for (i, (icon, label)) in [(Icon::Home, "Home"), (Icon::Library, "Library")].into_iter().enumerate() {
            let cell = Rect::from_min_size(pos2(tabs.left() + 3.0 + i as f32 * tab_w, tabs.top()), vec2(tab_w, h));
            let resp = ui.interact(cell, Id::new(("tab", i)), Sense::click()).on_hover_cursor(CursorIcon::PointingHand);
            let on = cur == Some(i);
            let col = if on { t.accent } else if resp.hovered() { t.text } else { t.text2 };
            let ix = if roomy { cell.left() + 24.0 } else { cell.center().x };
            draw_icon(ui.painter(), icon, Rect::from_center_size(pos2(ix, cy), vec2(18.0, 18.0)), col, false);
            let resp = if roomy {
                text_line(ui, pos2(ix + 17.0, cy), label, b(13.5), if on { t.text } else { col }, tab_w - 44.0);
                resp
            } else {
                resp.on_hover_text(label)
            };
            if resp.clicked() {
                self.open(if i == 0 { Page::Home } else { Page::Library });
            }
        }
        let left_end = tabs.right() + 14.0;

        // Right: window buttons, Settings, then the status of the music
        // sources and the phone in one capsule.
        let mut rx = bar.right() + GAP;
        let max_icon = if maximized() { Icon::Restore } else { Icon::Maximize };
        let screen_top = ctx.content_rect().top();
        for (k, icon, tip) in [(2, Icon::Close, "Close to tray"), (1, max_icon, if maximized() { "Restore" } else { "Maximise" }), (0, Icon::Minimize, "Minimise")] {
            let r = Rect::from_min_max(pos2(rx - 46.0, screen_top), pos2(rx, screen_top + 36.0));
            rx -= 46.0;
            let resp = ui.interact(r, Id::new(("win", k)), Sense::click());
            let hot = ctx.animate_bool_with_time(resp.id.with("hot"), resp.hovered(), 0.1);
            if hot > 0.0 {
                let c = if k == 2 { Color32::from_rgb(0xc4, 0x2b, 0x1c) } else { t.fill2 };
                let cr = if k == 2 && !maximized() { CornerRadius { ne: 8, ..CornerRadius::ZERO } } else { CornerRadius::ZERO };
                ui.painter().rect_filled(r, cr, fade(c, hot));
            }
            let col = if k == 2 && resp.hovered() { Color32::WHITE } else { t.text };
            draw_icon(ui.painter(), icon, Rect::from_center_size(r.center(), vec2(14.0, 14.0)), col, false);
            if resp.on_hover_text(tip).clicked() {
                let cmd = match k {
                    0 => egui::ViewportCommand::Minimized(true),
                    1 => egui::ViewportCommand::Maximized(!maximized()),
                    _ => egui::ViewportCommand::Close,
                };
                ctx.send_viewport_cmd(cmd);
            }
        }
        rx -= 10.0;
        let set = kit::glass_circle(ui, pos2(rx - h / 2.0, cy), h / 2.0, Icon::Settings, matches!(self.page, Page::Settings | Page::Pair), "set", "Settings");
        if set.clicked() {
            self.open(Page::Settings);
        }
        rx -= h + 8.0;
        let right_start = self.status_capsule(ui, rx, cy, h, bar.width() >= 1240.0, s) - 14.0;

        // Middle: the one search field, centred on the window when it fits.
        let room = (right_start - left_end).max(120.0);
        let field_w = room.clamp(120.0, 560.0);
        let start = (bar.center().x - field_w / 2.0).clamp(left_end, (right_start - field_w).max(left_end));
        let field_rect = Rect::from_min_size(pos2(start, cy - h / 2.0), vec2(field_w, h));
        self.search_field(ui, field_rect);
        self.run_search(&ctx);
    }

    /// The search field: the only way into Search. Click it or press
    /// Ctrl+K (or Ctrl+F); results come as you type, at once on Enter.
    fn search_field(&mut self, ui: &mut Ui, field_rect: Rect) {
        let ctx = ui.ctx().clone();
        let t = th();
        let cy = field_rect.center().y;
        let h = field_rect.height();
        let id = Id::new("search-field");
        let focused = ctx.memory(|m| m.has_focus(id));
        let on_page = matches!(self.page, Page::Search);
        let hover = ui.rect_contains_pointer(field_rect);
        let lit = ctx.animate_bool_with_time(id.with("lit"), focused, if t.motion { 0.18 } else { 0.0 });
        let fill = mix(if hover && !focused { mix(t.glass, t.fill2, 0.5) } else { t.glass }, t.thin, lit * 0.6);
        glass(ui.painter(), field_rect, h / 2.0, fill, false);
        if lit > 0.0 || on_page {
            let ring = fade(t.accent, if focused { 0.85 * lit } else { 0.45 });
            ui.painter().rect_stroke(field_rect.shrink(0.5), CornerRadius::same((h / 2.0) as u8), Stroke::new(1.5, ring), egui::StrokeKind::Inside);
        }
        let icol = if focused || on_page { t.accent } else { t.text2 };
        draw_icon(ui.painter(), Icon::Search, Rect::from_center_size(pos2(field_rect.left() + 21.0, cy), vec2(17.0, 17.0)), icol, false);

        // Right end: the chosen source, a clear button or the shortcut.
        let mut right = field_rect.right() - 12.0;
        if let Some(src) = self.search_in.clone() {
            let name = core::app().state.lock().unwrap().sources.ids.iter().find(|(i, _)| *i == src).map(|(_, n)| n.clone()).unwrap_or(src);
            let w = kit::text_width(ui, &name, b(12.0)).min(110.0) + 30.0;
            if field_rect.width() > 300.0 {
                let chip = Rect::from_min_max(pos2(right - w, cy - 12.0), pos2(right, cy + 12.0));
                let cr = ui.interact(chip, id.with("src"), Sense::click()).on_hover_cursor(CursorIcon::PointingHand).on_hover_text("Searching one source: click to search them all");
                ui.painter().rect_filled(chip, CornerRadius::same(12), fade(t.accent, if cr.hovered() { 0.32 } else { 0.22 }));
                text_line(ui, pos2(chip.left() + 10.0, cy), &name, b(12.0), t.text, w - 30.0);
                draw_icon(ui.painter(), Icon::Close, Rect::from_center_size(pos2(chip.right() - 12.0, cy), vec2(10.0, 10.0)), t.text2, false);
                if cr.clicked() {
                    self.search_in = None;
                }
                right = chip.left() - 8.0;
            }
        }
        if !self.query.is_empty() {
            let x = Rect::from_center_size(pos2(right - 10.0, cy), vec2(22.0, 22.0));
            let xr = ui.interact(x, id.with("clear"), Sense::click()).on_hover_cursor(CursorIcon::PointingHand).on_hover_text("Clear");
            if xr.hovered() {
                ui.painter().circle_filled(x.center(), 11.0, t.fill2);
            }
            draw_icon(ui.painter(), Icon::Close, x.shrink(6.0), t.text2, false);
            if xr.clicked() {
                self.query.clear();
                self.focus_search = true;
            }
            right = x.left() - 6.0;
        } else if !focused && field_rect.width() > 260.0 {
            // The shortcut, as a key cap.
            let cap = Rect::from_min_max(pos2(right - 46.0, cy - 11.0), pos2(right, cy + 11.0));
            ui.painter().rect_stroke(cap, CornerRadius::same(6), Stroke::new(1.0, t.sep), egui::StrokeKind::Inside);
            ui.painter().text(cap.center(), Align2::CENTER_CENTER, "Ctrl K", r(11.5), t.text3);
            right = cap.left() - 6.0;
        }

        let hint = if field_rect.width() > 330.0 { "Search songs, artists, albums" } else { "Search" };
        let edit = egui::TextEdit::singleline(&mut self.query)
            .id(id)
            .hint_text(egui::RichText::new(hint).color(t.text3))
            .frame(egui::Frame::NONE)
            .font(r(14.5))
            .text_color(t.text)
            .desired_width(right - field_rect.left() - 42.0);
        let field = Rect::from_min_max(pos2(field_rect.left() + 40.0, cy - 9.5), pos2(right, cy + 10.5));
        let resp = ui.put(field, edit);
        // The whole capsule is the field.
        let whole = ui.interact(field_rect, id.with("whole"), Sense::click()).on_hover_cursor(CursorIcon::Text);
        if whole.clicked() {
            resp.request_focus();
        }
        if self.focus_search {
            resp.request_focus();
            self.focus_search = false;
        }
        if resp.gained_focus() && !on_page {
            self.open(Page::Search);
        }
        if resp.changed() {
            self.typed = Instant::now();
            if !on_page {
                self.open(Page::Search);
            }
        }
        if resp.lost_focus() && ui.input(|i| i.key_pressed(egui::Key::Enter)) {
            // Search now, without waiting for the typing pause.
            self.typed = Instant::now() - Duration::from_secs(1);
            if !on_page {
                self.open(Page::Search);
            }
        }
    }

    /// The music sources and the phone, in one capsule: sources open
    /// Settings, the phone opens the device picker (or pairing). Returns
    /// where it starts, for the search field to stop before it.
    fn status_capsule(&mut self, ui: &mut Ui, right: f32, cy: f32, h: f32, wide: bool, s: &Snap) -> f32 {
        let t = th();
        let amber = Color32::from_rgb(0xe0, 0xa1, 0x4f);
        // The sources part.
        let (src_dot, src_label, src_tip) = match (&s.busy, s.sources.len()) {
            (Some(b), _) => (amber, "Updating".to_string(), b.clone()),
            (None, 0) => (t.text3, "No sources".to_string(), "No music sources on this PC: open Settings to get them".to_string()),
            (None, n) => (t.accent, format!("{n} source{}", if n == 1 { "" } else { "s" }), format!("Music sources: {}", s.sources.join(", "))),
        };
        let src_dot = if s.error.is_some() && s.busy.is_none() { Color32::from_rgb(0xe0, 0x7a, 0x5f) } else { src_dot };
        // The phone part.
        let (ph_dot, ph_label) = match (&s.phone, s.paired.is_empty()) {
            (Some(n), _) => (t.accent, n.clone()),
            (None, true) => (t.text3, "Pair phone".to_string()),
            (None, false) => (amber, "Looking…".to_string()),
        };
        let ph_tip = match &s.phone {
            Some(n) => format!("{n} is connected"),
            None if s.paired.is_empty() => "Pair your phone".into(),
            None => "Looking for your phone on this Wi-Fi".into(),
        };
        let lw = |text: &str| if wide { kit::text_width(ui, text, b(12.5)).min(120.0) + 8.0 } else { 0.0 };
        let (sw, pw) = (36.0 + lw(&src_label), 36.0 + lw(&ph_label));
        let cap = Rect::from_min_max(pos2(right - sw - pw - 1.0, cy - h / 2.0), pos2(right, cy + h / 2.0));
        glass(ui.painter(), cap, h / 2.0, t.glass, false);
        let parts = [
            (Rect::from_min_max(cap.min, pos2(cap.left() + sw, cap.bottom())), Icon::Plug, src_dot, src_label, src_tip, 0),
            (Rect::from_min_max(pos2(cap.right() - pw, cap.top()), cap.max), Icon::Phone, ph_dot, ph_label, ph_tip, 1),
        ];
        ui.painter().line_segment([pos2(cap.left() + sw, cy - 10.0), pos2(cap.left() + sw, cy + 10.0)], Stroke::new(1.0, t.sep));
        for (r, icon, dot, label, tip, k) in parts {
            let resp = ui.interact(r, Id::new(("status", k)), Sense::click()).on_hover_cursor(CursorIcon::PointingHand);
            let hot = ui.ctx().animate_bool_with_time(resp.id.with("hot"), resp.hovered(), 0.12);
            if hot > 0.0 {
                let cr = if k == 0 { CornerRadius { nw: 19, sw: 19, ne: 0, se: 0 } } else { CornerRadius { ne: 19, se: 19, nw: 0, sw: 0 } };
                ui.painter().rect_filled(r.shrink2(vec2(0.0, 3.0)), cr, fade(t.fill, hot));
            }
            let ic = pos2(r.left() + 19.0, cy);
            draw_icon(ui.painter(), icon, Rect::from_center_size(ic, vec2(16.0, 16.0)), t.text, false);
            ui.painter().circle_filled(ic + vec2(7.0, 6.0), 3.5, dot);
            if wide {
                text_line(ui, pos2(r.left() + 33.0, cy), &label, b(12.5), t.text, r.width() - 40.0);
            }
            if resp.on_hover_text(tip).clicked() {
                if k == 0 {
                    self.open(Page::Settings);
                } else if s.paired.is_empty() {
                    self.open(Page::Pair);
                } else {
                    self.devices = !self.devices;
                    self.devices_at = r.center_bottom();
                }
            }
        }
        cap.left()
    }

    /// Searches after a short pause in typing, in the chosen sources.
    fn run_search(&mut self, ctx: &egui::Context) {
        let q = self.query.trim().to_string();
        let want = (q.clone(), self.search_in.clone());
        if q.is_empty() || self.results.as_ref().map(|r| &r.0) == Some(&want) {
            return;
        }
        if self.typed.elapsed() > Duration::from_millis(450) {
            let (query, only) = want.clone();
            self.results = Some((want, spawn(move || browse::search(&query, only.as_deref()))));
            // Remember the search, as the phone does.
            let mut st = core::app().state.lock().unwrap();
            let list = &mut st.store.searches;
            list.retain(|x| !x.eq_ignore_ascii_case(&q));
            list.insert(0, q);
            list.truncate(12);
            st.store.save();
        } else {
            ctx.request_repaint_after(Duration::from_millis(460));
        }
    }

    /// Without Windows' frame, the window is resized from its edges.
    fn edges(&self, ctx: &egui::Context) {
        if maximized() || fullscreen() {
            return;
        }
        let Some(p) = ctx.input(|i| i.pointer.hover_pos()) else { return };
        let r = ctx.content_rect();
        let m = 5.0;
        let (w, e, n, so) = (p.x < r.left() + m, p.x > r.right() - m, p.y < r.top() + m, p.y > r.bottom() - m);
        use egui::viewport::ResizeDirection as D;
        let (dir, icon) = match (w, e, n, so) {
            (true, _, true, _) => (D::NorthWest, CursorIcon::ResizeNwSe),
            (_, true, true, _) => (D::NorthEast, CursorIcon::ResizeNeSw),
            (true, _, _, true) => (D::SouthWest, CursorIcon::ResizeNeSw),
            (_, true, _, true) => (D::SouthEast, CursorIcon::ResizeNwSe),
            (true, ..) => (D::West, CursorIcon::ResizeHorizontal),
            (_, true, ..) => (D::East, CursorIcon::ResizeHorizontal),
            (_, _, true, _) => (D::North, CursorIcon::ResizeVertical),
            (_, _, _, true) => (D::South, CursorIcon::ResizeVertical),
            _ => return,
        };
        ctx.set_cursor_icon(icon);
        if ctx.input(|i| i.pointer.primary_pressed()) {
            ctx.send_viewport_cmd(egui::ViewportCommand::BeginResize(dir));
        }
    }

    /// A short message in a glass capsule above the player.
    fn toast(&self, ctx: &egui::Context, s: &Snap) {
        let Some(n) = &s.note else { return };
        let t = th();
        let g = ctx.fonts_mut(|f| f.layout_no_wrap(n.clone(), r(13.0), t.text));
        let screen = ctx.content_rect();
        let x = if self.content.is_positive() && self.stage.is_none() { self.content.center().x } else { screen.center().x };
        let rr = Rect::from_center_size(pos2(x, screen.bottom() - 128.0), g.size() + vec2(30.0, 16.0));
        let p = ctx.layer_painter(egui::LayerId::new(egui::Order::Tooltip, Id::new("note")));
        glass(&p, rr, rr.height() / 2.0, t.thin, true);
        p.galley(rr.center() - g.size() / 2.0, g, t.text);
    }

    /// Right-clicking a song: play, like or copy its name.
    fn song_menu(&mut self, ctx: &egui::Context, s: &Snap) {
        let Some((track, at)) = self.menu.clone() else { return };
        let t = th();
        let liked = s.lib.is_liked(&track.id);
        let area = egui::Area::new(Id::new("song-menu")).order(egui::Order::Foreground).fixed_pos(at).show(ctx, |ui| {
            let w = 230.0;
            let rows: [(Icon, &str); 3] = [
                (Icon::Play, "Play"),
                (Icon::Heart, if liked { "Remove from Liked songs" } else { "Save to Liked songs" }),
                (Icon::Note, "Copy song and artist"),
            ];
            let h = 12.0 + rows.len() as f32 * 36.0;
            let (rect, _) = ui.allocate_exact_size(vec2(w, h), Sense::hover());
            glass(ui.painter(), rect, 12.0, t.thin, true);
            for (i, (icon, label)) in rows.iter().enumerate() {
                let row = Rect::from_min_size(pos2(rect.left() + 6.0, rect.top() + 6.0 + i as f32 * 36.0), vec2(w - 12.0, 36.0));
                let resp = ui.interact(row, Id::new(("menu", i)), Sense::click());
                if resp.hovered() {
                    ui.painter().rect_filled(row, CornerRadius::same(7), t.accent);
                }
                let col = if resp.hovered() { t.on_accent } else { t.text };
                draw_icon(ui.painter(), *icon, Rect::from_center_size(pos2(row.left() + 18.0, row.center().y), vec2(15.0, 15.0)), col, i == 1 && liked);
                text_line(ui, pos2(row.left() + 36.0, row.center().y), label, r(13.5), col, w - 60.0);
                if resp.clicked() {
                    match i {
                        0 => self.acts.push(Action::PlayList(vec![track.clone()], 0)),
                        1 => self.acts.push(Action::Like(track.clone(), !liked)),
                        _ => ctx.copy_text(format!("{} - {}", track.artist, track.title)),
                    }
                    self.menu = None;
                }
            }
        });
        let out = ctx.input(|i| i.pointer.any_pressed()) && ctx.pointer_interact_pos().is_some_and(|p| !area.response.rect.contains(p));
        if out || ctx.input(|i| i.key_pressed(egui::Key::Escape)) {
            self.menu = None;
        }
    }
}

/// Whether the window is maximised or full screen; set by the window each frame.
static MAXIMIZED: AtomicBool = AtomicBool::new(false);
static FULLSCREEN: AtomicBool = AtomicBool::new(false);

pub fn set_maximized(on: bool) {
    MAXIMIZED.store(on, Ordering::Relaxed);
}

pub fn set_fullscreen(on: bool) {
    FULLSCREEN.store(on, Ordering::Relaxed);
}

fn maximized() -> bool {
    MAXIMIZED.load(Ordering::Relaxed)
}

fn fullscreen() -> bool {
    FULLSCREEN.load(Ordering::Relaxed)
}

fn tracks_as_items(list: &[Track]) -> Vec<Item> {
    list.iter()
        .map(|t| Item { kind: Kind::Track, id: t.id.clone(), title: t.title.clone(), subtitle: t.artist.clone(), art: t.art.clone(), track: Some(t.clone()) })
        .collect()
}

/// Draws a cover's colour across the top of a page, fading down: the
/// "page colours" of LiquidMusic.
fn page_tint(ui: &Ui, rect: Rect, c: Color32, height: f32) {
    let t = th();
    let k = if t.dark { 0.55 } else { 0.35 };
    let top = Rect::from_min_size(rect.min, vec2(rect.width(), height));
    let cr = CornerRadius { nw: PANEL_R as u8, ne: PANEL_R as u8, sw: 0, se: 0 };
    theme::ramp(ui.painter(), top, cr, theme::fade(c, k), true);
}
