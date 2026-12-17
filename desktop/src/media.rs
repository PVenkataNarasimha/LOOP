//! Windows' media controls: the media flyout (volume keys and the quick
//! settings panel), media keys, and headset and Bluetooth buttons.
//!
//! LOOP registers one media session (System Media Transport Controls) on a
//! hidden window of its own, because the visible window comes and goes while
//! LOOP lives in the tray. The session shows the song that really plays:
//! here, or on the connected phone, and its buttons act on that device.
//! With nothing playing (or the phone away) the session is switched off, so
//! media keys go to other apps.
use crate::core::{self, Action, Place};
use std::time::{Duration, Instant};
use windows::core::HSTRING;
use windows::Foundation::{TimeSpan, TypedEventHandler, Uri};
use windows::Media::{
    MediaPlaybackStatus, MediaPlaybackType, PlaybackPositionChangeRequestedEventArgs, SystemMediaTransportControls,
    SystemMediaTransportControlsButton, SystemMediaTransportControlsButtonPressedEventArgs,
    SystemMediaTransportControlsTimelineProperties,
};
use windows::Storage::Streams::RandomAccessStreamReference;
use windows::Win32::System::WinRT::{ISystemMediaTransportControlsInterop, RoInitialize, RO_INIT_MULTITHREADED};

/// The id Windows knows LOOP by: groups its windows and names its media
/// session "LOOP" with LOOP's icon.
pub const APP_ID: &str = "LOOP.Desktop";

/// Gives this process LOOP's identity. Called before any window exists.
pub fn identify() {
    use windows_sys::Win32::System::Registry::{RegSetKeyValueW, HKEY_CURRENT_USER, REG_SZ};
    use windows_sys::Win32::UI::Shell::SetCurrentProcessExplicitAppUserModelID;
    let wide = |s: &str| s.encode_utf16().chain([0]).collect::<Vec<u16>>();
    // Windows reads the name and icon of an app id from here (the user's
    // own part of the registry; nothing needs administrator rights).
    let icon = crate::model::home().join("loop.ico");
    if !icon.exists() {
        let _ = std::fs::write(&icon, crate::mark::ico());
    }
    let key = wide(&format!("Software\\Classes\\AppUserModelId\\{APP_ID}"));
    for (name, value) in [("DisplayName", "LOOP".to_string()), ("IconUri", icon.display().to_string())] {
        let (n, v) = (wide(name), wide(&value));
        // SAFETY: zero-terminated UTF-16 strings that outlive the call; the
        // size given is the value's size in bytes, terminator included.
        unsafe {
            RegSetKeyValueW(HKEY_CURRENT_USER, key.as_ptr(), n.as_ptr(), REG_SZ, v.as_ptr().cast(), (v.len() * 2) as u32);
        }
    }
    let id = wide(APP_ID);
    // SAFETY: a zero-terminated UTF-16 string.
    unsafe {
        SetCurrentProcessExplicitAppUserModelID(id.as_ptr());
    }
}

/// Starts the media session on a thread of its own.
pub fn start() {
    let _ = std::thread::Builder::new().name("media".into()).spawn(|| {
        if let Err(e) = run() {
            core::trace(|| format!("media controls unavailable: {e}"));
        }
    });
}

/// A hidden window to own the media session.
fn hidden_window() -> windows::core::Result<windows::Win32::Foundation::HWND> {
    use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows_sys::Win32::UI::WindowsAndMessaging::{CreateWindowExW, DefWindowProcW, RegisterClassW, WNDCLASSW, WS_OVERLAPPEDWINDOW};
    let class: Vec<u16> = "LOOP.Media".encode_utf16().chain([0]).collect();
    let title: Vec<u16> = "LOOP".encode_utf16().chain([0]).collect();
    // SAFETY: plain Win32 calls with zero-terminated strings that outlive them.
    let hwnd = unsafe {
        let inst = GetModuleHandleW(std::ptr::null());
        let wc = WNDCLASSW {
            lpfnWndProc: Some(DefWindowProcW),
            hInstance: inst,
            lpszClassName: class.as_ptr(),
            ..std::mem::zeroed()
        };
        RegisterClassW(&wc);
        CreateWindowExW(0, class.as_ptr(), title.as_ptr(), WS_OVERLAPPEDWINDOW, 0, 0, 0, 0, std::ptr::null_mut(), std::ptr::null_mut(), inst, std::ptr::null())
    };
    if hwnd.is_null() {
        return Err(windows::core::Error::from_thread());
    }
    Ok(windows::Win32::Foundation::HWND(hwnd))
}

fn span(ms: u64) -> TimeSpan {
    TimeSpan { Duration: ms as i64 * 10_000 }
}

/// What the session shows; changes are sent to Windows only when they differ.
#[derive(Default, PartialEq, Clone)]
struct Shown {
    key: String,
    playing: bool,
    active: bool,
}

fn run() -> windows::core::Result<()> {
    // SAFETY: initialises the Windows Runtime for this thread.
    unsafe { RoInitialize(RO_INIT_MULTITHREADED)? };
    let hwnd = hidden_window()?;
    let interop = windows::core::factory::<SystemMediaTransportControls, ISystemMediaTransportControlsInterop>()?;
    // SAFETY: `hwnd` is a window of this process that lives as long as it.
    let smtc: SystemMediaTransportControls = unsafe { interop.GetForWindow(hwnd)? };
    smtc.SetIsPlayEnabled(true)?;
    smtc.SetIsPauseEnabled(true)?;
    smtc.SetIsNextEnabled(true)?;
    smtc.SetIsPreviousEnabled(true)?;
    smtc.SetIsStopEnabled(true)?;
    smtc.SetIsEnabled(false)?;
    smtc.ButtonPressed(&TypedEventHandler::<SystemMediaTransportControls, SystemMediaTransportControlsButtonPressedEventArgs>::new(
        |_, args| {
            let button = args.ok()?.Button()?;
            let playing = core::view().playing;
            core::trace(|| format!("media button {:?}", button.0));
            match button {
                SystemMediaTransportControlsButton::Play if !playing => core::act(Action::Toggle),
                SystemMediaTransportControlsButton::Pause | SystemMediaTransportControlsButton::Stop if playing => core::act(Action::Toggle),
                SystemMediaTransportControlsButton::Next => core::act(Action::Next),
                SystemMediaTransportControlsButton::Previous => core::act(Action::Previous),
                _ => {}
            }
            Ok(())
        },
    ))?;
    smtc.PlaybackPositionChangeRequested(&TypedEventHandler::<SystemMediaTransportControls, PlaybackPositionChangeRequestedEventArgs>::new(
        |_, args| {
            let at = args.ok()?.RequestedPlaybackPosition()?;
            core::act(Action::Seek((at.Duration.max(0) / 10_000) as u64));
            Ok(())
        },
    ))?;
    let updater = smtc.DisplayUpdater()?;
    let mut shown = Shown::default();
    let mut timeline_at = Instant::now();
    let mut last_pos = 0u64;
    loop {
        pump();
        if crate::QUIT.load(std::sync::atomic::Ordering::Relaxed) {
            let _ = smtc.SetIsEnabled(false);
            return Ok(());
        }
        let v = core::view();
        // Only a song that plays here, or on a connected phone.
        let active = v.track.is_some() && v.stale.is_none();
        let key = v.track.as_ref().map(|t| format!("{}|{}|{:?}|{:?}", t.id, t.title, t.art, v.place == Place::Here)).unwrap_or_default();
        let now = Shown { key: key.clone(), playing: v.playing, active };
        if now.active != shown.active {
            smtc.SetIsEnabled(now.active)?;
            if !now.active {
                smtc.SetPlaybackStatus(MediaPlaybackStatus::Closed)?;
                updater.ClearAll()?;
                updater.Update()?;
            }
        }
        if now.active {
            let mut timeline = false;
            if now.key != shown.key || !shown.active {
                if let Some(t) = &v.track {
                    updater.SetType(MediaPlaybackType::Music)?;
                    let music = updater.MusicProperties()?;
                    music.SetTitle(&HSTRING::from(t.title.as_str()))?;
                    music.SetArtist(&HSTRING::from(t.artist.as_str()))?;
                    music.SetAlbumTitle(&HSTRING::from(t.album.as_deref().unwrap_or("")))?;
                    let thumb = t
                        .art
                        .as_deref()
                        .and_then(|a| Uri::CreateUri(&HSTRING::from(a)).ok())
                        .and_then(|u| RandomAccessStreamReference::CreateFromUri(&u).ok());
                    match thumb {
                        Some(th) => updater.SetThumbnail(&th)?,
                        None => updater.SetThumbnail(None::<&RandomAccessStreamReference>)?,
                    }
                    updater.Update()?;
                    core::trace(|| format!("media session shows \"{}\"", t.title));
                }
                timeline = true;
            }
            if now.playing != shown.playing || !shown.active {
                smtc.SetPlaybackStatus(if now.playing { MediaPlaybackStatus::Playing } else { MediaPlaybackStatus::Paused })?;
                timeline = true;
            }
            // A jump in position (a seek) or every few seconds.
            let expected = if v.playing { last_pos + timeline_at.elapsed().as_millis() as u64 } else { last_pos };
            if v.pos_ms.abs_diff(expected) > 2000 || timeline_at.elapsed() > Duration::from_secs(5) {
                timeline = true;
            }
            if timeline && v.dur_ms > 0 {
                let tl = SystemMediaTransportControlsTimelineProperties::new()?;
                tl.SetStartTime(span(0))?;
                tl.SetEndTime(span(v.dur_ms))?;
                tl.SetMinSeekTime(span(0))?;
                tl.SetMaxSeekTime(span(v.dur_ms))?;
                tl.SetPosition(span(v.pos_ms.min(v.dur_ms)))?;
                smtc.UpdateTimelineProperties(&tl)?;
                timeline_at = Instant::now();
                last_pos = v.pos_ms;
            }
        }
        shown = now;
        std::thread::sleep(Duration::from_millis(200));
    }
}

/// Handles the hidden window's messages.
fn pump() {
    use windows_sys::Win32::UI::WindowsAndMessaging::{DispatchMessageW, PeekMessageW, TranslateMessage, MSG, PM_REMOVE};
    // SAFETY: a zeroed MSG is valid; messages of this thread only.
    unsafe {
        let mut msg: MSG = std::mem::zeroed();
        while PeekMessageW(&mut msg, std::ptr::null_mut(), 0, 0, PM_REMOVE) != 0 {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
}

