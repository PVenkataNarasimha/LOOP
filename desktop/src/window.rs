//! The event loop, the tray, and the window, which exists only while open.
//!
//! Closing the window drops it with its egui state, fonts, textures and
//! pixel buffer; LOOP then waits in the tray with almost nothing in memory.
use crate::{core, link, soft, ui};
use std::num::NonZeroU32;
use std::rc::Rc;
use std::sync::atomic::Ordering;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};
use winit::application::ApplicationHandler;
use winit::dpi::LogicalSize;
use winit::event::{StartCause, WindowEvent};
use winit::event_loop::{ActiveEventLoop, ControlFlow, EventLoop, EventLoopProxy};
use winit::window::{Icon, Window, WindowId};

#[derive(Debug, Clone, Copy)]
pub enum Ev {
    Open,
    Quit,
    Repaint,
}

static PROXY: OnceLock<Mutex<EventLoopProxy<Ev>>> = OnceLock::new();

/// Sends an event to the main thread; safe from any thread.
pub fn send(e: Ev) {
    if let Some(p) = PROXY.get() {
        let _ = p.lock().unwrap().send_event(e);
    }
}

struct Open {
    window: Rc<Window>,
    _context: softbuffer::Context<Rc<Window>>,
    surface: softbuffer::Surface<Rc<Window>, Rc<Window>>,
    ctx: egui::Context,
    input: egui_winit::State,
    textures: soft::Textures,
    frame: soft::Frame,
    screen: ui::Screen,
    next: Option<Instant>,
    /// Full screen as we last set it. Asking winit while it changes it
    /// deadlocks, so it is tracked here and changed after the frame.
    full: bool,
    want_full: Option<bool>,
}

struct App {
    open: Option<Open>,
    show_at_start: bool,
}

/// 1280 x 800, or LOOP_SIZE=WxH (for testing other window sizes).
fn start_size() -> LogicalSize<f64> {
    std::env::var("LOOP_SIZE")
        .ok()
        .and_then(|s| {
            let (w, h) = s.split_once('x')?;
            Some(LogicalSize::new(w.parse().ok()?, h.parse().ok()?))
        })
        .unwrap_or(LogicalSize::new(1280.0, 800.0))
}

pub fn run(show: bool) {
    let event_loop = EventLoop::<Ev>::with_user_event()
        .build()
        .expect("event loop");
    let _ = PROXY.set(Mutex::new(event_loop.create_proxy()));
    core::set_wake(|| send(Ev::Repaint));
    // The tray needs this thread's message loop, which winit runs.
    let _tray = crate::tray();
    let mut app = App {
        open: None,
        show_at_start: show,
    };
    let _ = event_loop.run_app(&mut app);
}

impl App {
    fn open_window(&mut self, el: &ActiveEventLoop) {
        if let Some(o) = &self.open {
            o.window.set_minimized(false);
            o.window.set_visible(true);
            o.window.focus_window();
            return;
        }
        let icon = Icon::from_rgba(crate::icon_rgba(64), 64, 64).ok();
        use winit::platform::windows::{CornerPreference, WindowAttributesExtWindows};
        let attrs = Window::default_attributes()
            .with_title("LOOP")
            .with_decorations(false)
            .with_undecorated_shadow(true)
            .with_corner_preference(CornerPreference::Round)
            .with_inner_size(start_size())
            .with_min_inner_size(LogicalSize::new(860.0, 580.0))
            .with_theme(Some(winit::window::Theme::Dark))
            .with_window_icon(icon);
        let Ok(window) = el.create_window(attrs) else {
            return;
        };
        let window = Rc::new(window);
        let Ok(context) = softbuffer::Context::new(window.clone()) else {
            return;
        };
        let Ok(surface) = softbuffer::Surface::new(&context, window.clone()) else {
            return;
        };
        let ctx = egui::Context::default();
        ui::setup(&ctx);
        let input = egui_winit::State::new(
            ctx.clone(),
            egui::ViewportId::ROOT,
            &window,
            Some(window.scale_factor() as f32),
            None,
            Some(4096),
        );
        window.request_redraw();
        self.open = Some(Open {
            window,
            _context: context,
            surface,
            ctx,
            input,
            textures: soft::Textures::new(),
            frame: soft::Frame::default(),
            screen: ui::Screen::new(),
            next: None,
            full: false,
            want_full: None,
        });
    }
}

impl Open {
    /// Borderless full screen on the window's monitor.
    fn set_full(&mut self, on: bool) {
        let mode = on.then_some(winit::window::Fullscreen::Borderless(None));
        self.window.set_fullscreen(mode);
        self.full = on;
        self.window.request_redraw();
    }

    fn paint(&mut self) -> bool {
        self.screen.logic(&self.ctx);
        ui::set_maximized(self.window.is_maximized());
        ui::set_fullscreen(self.full);
        let raw = self.input.take_egui_input(&self.window);
        let screen = &mut self.screen;
        let out = self.ctx.run_ui(raw, |ui| screen.show(ui));
        self.input
            .handle_platform_output(&self.window, out.platform_output);
        soft::update(&mut self.textures, &out.textures_delta);
        let prims = self.ctx.tessellate(out.shapes, out.pixels_per_point);
        let size = self.window.inner_size();
        let (w, h) = (size.width as usize, size.height as usize);
        // A changed texture (new cover art) can change pixels anywhere it is used.
        let all = !out.textures_delta.set.is_empty();
        let changed = self.frame.paint(w, h, ui::BG, &prims, &self.textures, out.pixels_per_point, all);
        if let (Some(changed), Some(nw), Some(nh)) = (changed, NonZeroU32::new(size.width), NonZeroU32::new(size.height)) {
            if self.surface.resize(nw, nh).is_ok() {
                if let Ok(mut buf) = self.surface.buffer_mut() {
                    let px = self.frame.pixels();
                    // The surface may hand back an old buffer: copy all when unsure.
                    let r = if buf.age() == 1 { changed } else { [0, 0, w, h] };
                    for y in r[1]..r[3] {
                        buf[y * w + r[0]..y * w + r[2]].copy_from_slice(&px[y * w + r[0]..y * w + r[2]]);
                    }
                    let rect = softbuffer::Rect {
                        x: r[0] as u32,
                        y: r[1] as u32,
                        width: NonZeroU32::new((r[2] - r[0]) as u32).unwrap_or(nw),
                        height: NonZeroU32::new((r[3] - r[1]) as u32).unwrap_or(nh),
                    };
                    let _ = buf.present_with_damage(&[rect]);
                }
            }
        }
        soft::free(&mut self.textures, &out.textures_delta);
        let mut close = false;
        if let Some(v) = out.viewport_output.get(&egui::ViewportId::ROOT) {
            self.next = if v.repaint_delay.is_zero() {
                Some(Instant::now())
            } else if v.repaint_delay < Duration::from_secs(3600) {
                Some(Instant::now() + v.repaint_delay)
            } else {
                None
            };
            for c in &v.commands {
                match c {
                    egui::ViewportCommand::Close => close = true,
                    egui::ViewportCommand::StartDrag => {
                        let _ = self.window.drag_window();
                    }
                    egui::ViewportCommand::Minimized(on) => self.window.set_minimized(*on),
                    egui::ViewportCommand::Maximized(on) => self.window.set_maximized(*on),
                    egui::ViewportCommand::Fullscreen(on) => self.want_full = Some(*on),
                    egui::ViewportCommand::BeginResize(d) => {
                        let _ = self.window.drag_resize_window(resize_direction(*d));
                    }
                    _ => {}
                }
            }
        }
        close
    }
}

impl ApplicationHandler<Ev> for App {
    fn new_events(&mut self, _el: &ActiveEventLoop, cause: StartCause) {
        if let (StartCause::ResumeTimeReached { .. }, Some(o)) = (cause, &self.open) {
            o.window.request_redraw();
        }
    }

    fn resumed(&mut self, el: &ActiveEventLoop) {
        if std::mem::take(&mut self.show_at_start) {
            self.open_window(el);
        }
    }

    fn user_event(&mut self, el: &ActiveEventLoop, e: Ev) {
        match e {
            Ev::Open => self.open_window(el),
            Ev::Quit => el.exit(),
            Ev::Repaint => {
                if crate::QUIT.load(Ordering::SeqCst) {
                    el.exit();
                }
                if link::SHOW.swap(false, Ordering::SeqCst) {
                    self.open_window(el);
                }
                if let Some(o) = &self.open {
                    o.window.request_redraw();
                }
            }
        }
    }

    fn window_event(&mut self, _el: &ActiveEventLoop, _id: WindowId, event: WindowEvent) {
        let Some(o) = self.open.as_mut() else { return };
        let r = o.input.on_window_event(&o.window, &event);
        match event {
            WindowEvent::CloseRequested => {
                self.open = None;
                closed();
                return;
            }
            WindowEvent::RedrawRequested => {
                if o.paint() {
                    self.open = None;
                    closed();
                    return;
                }
                if let Some(on) = o.want_full.take().filter(|on| *on != o.full) {
                    o.set_full(on);
                }
                return;
            }
            WindowEvent::Resized(size) => {
                // Windows can hand a frameless window an impossible height
                // (65535) when it is resized while being activated; drawn on
                // the CPU that would cost most of a gigabyte. Pull it back.
                if let Some(m) = o.window.current_monitor() {
                    let ms = m.size();
                    if size.width > ms.width * 2 || size.height > ms.height * 2 {
                        let w = size.width.min(ms.width);
                        let h = size.height.min(ms.height.saturating_sub(48)).max(600);
                        let _ = o.window.request_inner_size(winit::dpi::PhysicalSize::new(w, h));
                        return;
                    }
                }
                o.window.request_redraw();
            }
            WindowEvent::ScaleFactorChanged { .. } => {
                o.window.request_redraw();
            }
            _ => {}
        }
        if r.repaint {
            o.window.request_redraw();
        }
    }

    fn about_to_wait(&mut self, el: &ActiveEventLoop) {
        match self.open.as_ref().and_then(|o| o.next) {
            Some(t) if t <= Instant::now() => {
                if let Some(o) = self.open.as_mut() {
                    o.next = None;
                    o.window.request_redraw();
                }
                el.set_control_flow(ControlFlow::Wait);
            }
            Some(t) => el.set_control_flow(ControlFlow::WaitUntil(t)),
            None => el.set_control_flow(ControlFlow::Wait),
        }
    }
}

/// With the window closed, LOOP waits in the tray: the plugins are let go
/// unless music plays on this PC (they load again when next needed).
fn closed() {
    let here = core::app().state.lock().unwrap().place == core::Place::Here;
    if !here {
        std::thread::spawn(crate::sources::unload_all);
    }
}

/// egui's name for a window edge, in winit's terms.
fn resize_direction(d: egui::viewport::ResizeDirection) -> winit::window::ResizeDirection {
    use egui::viewport::ResizeDirection as E;
    use winit::window::ResizeDirection as W;
    match d {
        E::North => W::North,
        E::South => W::South,
        E::East => W::East,
        E::West => W::West,
        E::NorthEast => W::NorthEast,
        E::SouthEast => W::SouthEast,
        E::NorthWest => W::NorthWest,
        E::SouthWest => W::SouthWest,
    }
}
