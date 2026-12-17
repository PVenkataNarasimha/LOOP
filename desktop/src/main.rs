//! LOOP for Windows.
//!
//! Lives in the tray. The window is drawn on the CPU (no graphics driver)
//! and exists only while it is open, so LOOP stays small in memory.
#![windows_subsystem = "windows"]

mod audio;
mod browse;
mod core;
mod link;
mod mark;
mod media;
#[cfg(test)]
mod live_test;
mod model;
mod roman;
mod soft;
mod sources;
mod ui;
mod window;

use std::net::TcpListener;
use std::sync::atomic::{AtomicBool, Ordering};
use tray_icon::menu::{Menu, MenuEvent, MenuItem, PredefinedMenuItem};
use tray_icon::{MouseButton, MouseButtonState, TrayIcon, TrayIconBuilder, TrayIconEvent};
use window::Ev;

pub static QUIT: AtomicBool = AtomicBool::new(false);

/// Called by the network thread when another start of LOOP asks to show.
pub fn wake() {
    core::poke();
}

/// LOOP's infinity icon, drawn in code (`mark.rs`) so no image file is needed.
pub fn icon_rgba(size: u32) -> Vec<u8> {
    mark::infinity_rgba(size, true)
}

pub fn tray() -> Option<TrayIcon> {
    let menu = Menu::new();
    let open = MenuItem::with_id("open", "Open LOOP", true, None);
    let toggle = MenuItem::with_id("toggle", "Play / Pause", true, None);
    let next = MenuItem::with_id("next", "Next", true, None);
    let quit = MenuItem::with_id("quit", "Quit", true, None);
    menu.append_items(&[
        &open,
        &toggle,
        &next,
        &PredefinedMenuItem::separator(),
        &quit,
    ])
    .ok()?;
    MenuEvent::set_event_handler(Some(std::sync::Arc::new(|e: MenuEvent| {
        match e.id.0.as_str() {
            "open" => window::send(Ev::Open),
            "toggle" => core::act(core::Action::Toggle),
            "next" => core::act(core::Action::Next),
            "quit" => {
                QUIT.store(true, Ordering::SeqCst);
                window::send(Ev::Quit);
            }
            _ => {}
        }
    })));
    TrayIconEvent::set_event_handler(Some(Box::new(|e: TrayIconEvent| {
        if let TrayIconEvent::Click {
            button: MouseButton::Left,
            button_state: MouseButtonState::Up,
            ..
        } = e
        {
            window::send(Ev::Open);
        }
    })));
    let icon = tray_icon::Icon::from_rgba(icon_rgba(32), 32, 32).ok()?;
    TrayIconBuilder::new()
        .with_menu(Box::new(menu))
        .with_tooltip("LOOP")
        .with_icon(icon)
        .build()
        .ok()
}

fn main() {
    let hidden = std::env::args().any(|a| a == "--tray");
    // One LOOP per PC: a second start shows the first one's window.
    let listener = match TcpListener::bind(("0.0.0.0", link::port())) {
        Ok(l) => l,
        Err(_) => {
            let _ = tungstenite::connect(format!("ws://127.0.0.1:{}/show", link::port()));
            return;
        }
    };
    let headless_run = std::env::args().any(|a| a == "--headless");
    if !headless_run {
        media::identify();
    }
    core::init();
    link::start(listener);
    if headless_run {
        return headless();
    }
    media::start();
    window::run(!hidden);
    core::app().audio.send(audio::Cmd::Stop);
    core::app().state.lock().unwrap().store.save();
}

/// No window and no tray, for tests and scripts: prints the pairing link,
/// then reads one command per line and answers with one JSON line.
fn headless() {
    use serde_json::json;
    use std::io::{BufRead, Write};
    let out = |v: serde_json::Value| {
        let mut o = std::io::stdout().lock();
        let _ = writeln!(o, "{v}");
        let _ = o.flush();
    };
    out(json!({"pair": link::pairing_uri()}));
    for line in std::io::stdin().lock().lines() {
        let Ok(line) = line else { break };
        let (cmd, arg) = line.trim().split_once(' ').unwrap_or((line.trim(), ""));
        let act = |a| {
            core::act(a);
            json!({"ok": true})
        };
        let reply = match cmd {
            "view" => {
                let v = core::view();
                let s = core::app().state.lock().unwrap();
                json!({
                    "title": v.track.as_ref().map(|t| t.title.clone()),
                    "playing": v.playing,
                    "pos": v.pos_ms,
                    "here": v.place == core::Place::Here,
                    "loading": v.loading,
                    "next": v.up_next().count(),
                    "index": v.index,
                    "liked": s.store.library.liked.len(),
                    "playlists": s.store.library.playlists.len(),
                    "phone": s.link.as_ref().map(|l| l.name.clone()),
                    "note": s.note.as_ref().map(|n| n.0.clone()),
                })
            }
            "toggle" => act(core::Action::Toggle),
            "next" => act(core::Action::Next),
            "previous" => act(core::Action::Previous),
            "seek" => act(core::Action::Seek(arg.parse().unwrap_or(0))),
            "jump" => act(core::Action::Jump(arg.parse().unwrap_or(0))),
            "take" => act(core::Action::PlayHere),
            "give" => act(core::Action::SendToPhone),
            "volume" => act(core::Action::Volume(arg.parse().unwrap_or(1.0))),
            // Likes or unlikes the song shown now.
            "like" => {
                let t = core::view().track;
                let liked = |t: &model::Track| {
                    core::app().state.lock().unwrap().store.library.is_liked(&t.id)
                };
                match t {
                    Some(t) => {
                        let on = !liked(&t);
                        act(core::Action::Like(t, on))
                    }
                    None => json!({"error": "nothing shown"}),
                }
            }
            // Plays the liked songs from the n-th one.
            "play_liked" => {
                let list = core::app().state.lock().unwrap().store.library.liked.clone();
                act(core::Action::PlayList(list, arg.parse().unwrap_or(0)))
            }
            "home" => match browse::home() {
                Ok(s) => json!({"shelves": s.iter().map(|x| (x.title.clone(), x.items.len())).collect::<Vec<_>>()}),
                Err(e) => json!({"error": e}),
            },
            "search" => match browse::search(arg, None) {
                Ok(s) => json!({"shelves": s.iter().map(|x| (x.title.clone(), x.items.iter().take(3).map(|i| i.title.clone()).collect::<Vec<_>>())).collect::<Vec<_>>()}),
                Err(e) => json!({"error": e}),
            },
            "open_first_album" => {
                let r = browse::search(arg, None).ok().and_then(|s| {
                    s.into_iter().flat_map(|x| x.items).find(|i| i.kind == browse::Kind::Album)
                });
                match r.map(|a| browse::open(&a.kind, &a.id)) {
                    Some(Ok(c)) => json!({"title": c.title, "subtitle": c.subtitle, "tracks": c.tracks.len()}),
                    Some(Err(e)) => json!({"error": e}),
                    None => json!({"error": "no album"}),
                }
            }
            // Downloads the default sources, as the window does the first time.
            "get_sources" => {
                core::get_sources();
                loop {
                    std::thread::sleep(std::time::Duration::from_millis(300));
                    let s = core::app().state.lock().unwrap();
                    if s.sources.busy.is_none() {
                        break json!({"sources": s.sources.names, "error": s.sources.error});
                    }
                }
            }
            // Songs found for a search, as the phone would send them.
            "songs" => json!(browse::search(arg, None)
                .unwrap_or_default()
                .into_iter()
                .flat_map(|s| s.items)
                .filter_map(|i| i.track)
                .collect::<Vec<_>>()),
            "mem" => {
                let (ws, private) = memory();
                json!({"ws_mb": ws / 1_048_576, "private_mb": private / 1_048_576})
            }
            "charts" => json!({"charts": browse::charts().iter().map(|c| c.title.clone()).collect::<Vec<_>>()}),
            "lyrics" => match arg
                .split_once('|')
                .map(|(title, rest)| {
                    let (artist, secs) = rest.split_once('|').unwrap_or((rest, ""));
                    model::Track {
                        title: title.into(),
                        artist: artist.into(),
                        duration_ms: secs.parse::<u64>().ok().map(|s| s * 1000),
                        ..Default::default()
                    }
                })
                .or(core::view().track)
                .map(|t| browse::lyrics(&t))
            {
                Some(Ok(l)) => json!({"lines": l.len(), "timed": l.iter().filter(|x| x.at_ms.is_some()).count(), "sample": l.iter().take(3).map(|x| x.text.clone()).collect::<Vec<_>>()}),
                Some(Err(e)) => json!({"error": e}),
                None => json!({"error": "nothing shown"}),
            },
            // Installs every .bex in a folder, as "Get music sources" would.
            "install" => {
                let dir = sources::dir().to_string_lossy().into_owned();
                let mut n = 0;
                for f in std::fs::read_dir(arg).into_iter().flatten().flatten() {
                    let r = loop_native::host::call(
                        &json!({"op": "install", "file": f.path().to_string_lossy(), "dir": dir})
                            .to_string(),
                    );
                    n += r.contains("\"ok\"") as u32;
                }
                core::app().state.lock().unwrap().sources.names = sources::installed();
                json!({"installed": n})
            }
            // Plays the songs found for a search here, from the first.
            "play_search" => {
                let list: Vec<model::Track> = browse::search(arg, None)
                    .unwrap_or_default()
                    .into_iter()
                    .flat_map(|s| s.items)
                    .filter_map(|i| i.track)
                    .collect();
                let n = list.len();
                core::start_here_now(list, 0);
                json!({"ok": true, "songs": n})
            }
            "quit" => break,
            _ => json!({"error": "unknown command"}),
        };
        out(reply);
    }
    core::app().audio.send(audio::Cmd::Stop);
}

/// Working set and private bytes of this process, for checking memory use.
pub fn memory() -> (u64, u64) {
    #[repr(C)]
    #[derive(Default)]
    struct Counters {
        cb: u32,
        page_faults: u32,
        peak_ws: usize,
        ws: usize,
        quota_peak_paged: usize,
        quota_paged: usize,
        quota_peak_nonpaged: usize,
        quota_nonpaged: usize,
        pagefile: usize,
        peak_pagefile: usize,
        private: usize,
    }
    #[link(name = "kernel32")]
    extern "system" {
        fn GetCurrentProcess() -> isize;
        fn K32GetProcessMemoryInfo(p: isize, c: *mut Counters, cb: u32) -> i32;
    }
    let mut c = Counters {
        cb: std::mem::size_of::<Counters>() as u32,
        ..Default::default()
    };
    // SAFETY: the struct is the size Windows is told, and only written to.
    let ok = unsafe { K32GetProcessMemoryInfo(GetCurrentProcess(), &mut c, c.cb) };
    if ok == 0 {
        return (0, 0);
    }
    (c.ws as u64, c.private as u64)
}
