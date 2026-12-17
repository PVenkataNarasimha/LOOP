//! Real plugins, real network, real decoding. Skipped unless LOOP_BEX names a
//! folder of `.bex` files:
//!
//! ```text
//! LOOP_BEX=D:/Projects/MUSIC/tools/cache/bex13 cargo test live -- --nocapture
//! ```
use crate::audio::{decode, Stream};
use crate::model::Track;
use crate::sources;
use loop_native::host::call;
use rodio::Source;
use serde_json::json;
use std::time::{Duration, Instant};

fn songs_play(t: &Track) {
    let clock = Instant::now();
    let link = sources::link_for(t).unwrap_or_else(|e| panic!("{}: {e}", t.id));
    let stream = Stream::open(&link).expect("open");
    let size = stream.len();
    let mut song = decode(stream, &link.format).expect("decode");
    let rate = song.sample_rate().get() as usize * song.channels().get() as usize;
    let dur = song.total_duration();
    let loud = song
        .by_ref()
        .take(rate * 3)
        .filter(|s| s.abs() > 0.001)
        .count();
    let started = clock.elapsed();
    // Seeking far ahead must fetch that part first, not wait for the rest.
    song.try_seek(Duration::from_secs(150)).expect("seek");
    let later = song
        .by_ref()
        .take(rate * 2)
        .filter(|s| s.abs() > 0.001)
        .count();
    println!(
        "{}: {} KB, {:?} long, first 3 s ready in {:?}, after seek {:?}; loud samples {loud} / {later}",
        t.id,
        size / 1024,
        dur,
        started,
        clock.elapsed(),
    );
    assert!(loud > rate / 2, "first seconds are silent");
    assert!(later > rate / 2, "after seeking is silent");
}

#[test]
fn live_plugins_play_on_this_pc() {
    let Some(bex) = std::env::var_os("LOOP_BEX") else {
        println!("skipped: set LOOP_BEX");
        return;
    };
    let home = std::env::temp_dir().join(format!("loop-desktop-test-{}", std::process::id()));
    unsafe { std::env::set_var("LOOP_HOME", &home) };
    let dir = sources::dir();
    for f in std::fs::read_dir(bex).unwrap().flatten() {
        let r = call(
            &json!({"op": "install", "file": f.path().to_string_lossy(), "dir": dir.to_string_lossy()})
                .to_string(),
        );
        assert!(r.contains("\"ok\""), "{r}");
    }
    let ids = sources::ensure_loaded();
    println!("loaded: {ids:?}");
    assert!(!ids.is_empty());
    let want = Track {
        id: "match::Arijit Singh|Tum Hi Ho".into(),
        title: "Tum Hi Ho".into(),
        artist: "Arijit Singh".into(),
        duration_ms: Some(262_000),
        ..Default::default()
    };
    // Each source's own copy of the song.
    for id in &ids {
        let r = call(
            &json!({"op": "call", "id": id, "request": {"ContentResolver":
                {"Search": {"query": "Tum Hi Ho Arijit Singh", "filter": "Track", "page_token": null}}}})
            .to_string(),
        );
        let v: serde_json::Value = serde_json::from_str(&r).unwrap();
        let item = &v["ok"]["data"]["items"][0]["data"];
        let t = Track {
            id: item["id"].as_str().unwrap().into(),
            title: item["title"].as_str().unwrap().into(),
            duration_ms: item["duration_ms"].as_u64(),
            ..Default::default()
        };
        songs_play(&t);
    }
    // A song saved on the phone is found in a music source here.
    songs_play(&Track {
        id: "local::/storage/emulated/0/Music/tum.mp3".into(),
        ..want.clone()
    });
    songs_play(&want);
    let _ = std::fs::remove_dir_all(home);
}
