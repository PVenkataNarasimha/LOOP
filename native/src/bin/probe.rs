//! Desktop check: installs every .bex in a folder, loads it and calls it.
use loop_native::host::call;
use serde_json::{json, Value};
use std::time::Instant;

fn op(v: Value) -> Value {
    serde_json::from_str(&call(&v.to_string())).unwrap()
}

fn short(v: &Value) -> String {
    let s = v.to_string();
    if s.chars().count() > 260 {
        s.chars().take(260).collect::<String>() + "..."
    } else {
        s
    }
}

fn req(id: &str, kind: &str, cmd: Value) -> Value {
    let t = Instant::now();
    let r = op(json!({"op":"call","id":id,"request":{kind:cmd}}));
    println!("   {}ms {}", t.elapsed().as_millis(), short(&r));
    r
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let (src, dir) = (&a[1], &a[2]);
    for f in std::fs::read_dir(src).unwrap().flatten() {
        let file = f.path().to_string_lossy().into_owned();
        let m = op(json!({"op":"install","file":file,"dir":dir}));
        let Some(id) = m["ok"]["id"].as_str() else {
            println!("INSTALL FAIL {file} {m}");
            continue;
        };
        let l = op(json!({"op":"load","id":id,"dir":dir}));
        if l.get("ok").is_none() {
            println!("LOAD FAIL {id} {}", short(&l));
            continue;
        }
        println!("LOADED {id}");
        match m["ok"]["type"].as_str().unwrap() {
            "content-resolver" => {
                let r = req(id, "ContentResolver", json!({"Search":{"query":"Daft Punk One More Time","filter":"Track","page_token":null}}));
                if let Some(t) = r["ok"]["data"]["items"][0]["data"]["id"].as_str() {
                    let s = req(id, "ContentResolver", json!({"GetStreams":{"id":t}}));
                    println!("   streams: {}", s["ok"]["data"].as_array().map_or(0, |x| x.len()));
                    // Optional export: older plugins answer null and keep streaming.
                    let d = req(id, "ContentResolver", json!({"GetDownloads":{"id":t}}));
                    println!("   download links: {}", d["ok"]["data"]);
                }
                let c = req(id, "ContentResolver", json!("GetCapabilities"));
                println!("   exports get-downloads: {}", c["ok"]["data"]["downloads"]);
                req(id, "ContentResolver", json!("GetHomeSections"));
            }
            "chart-provider" => {
                req(id, "ChartProvider", json!("GetCharts"));
            }
            "lyrics-provider" => {
                req(id, "LyricsProvider", json!({"GetLyrics":{"metadata":{"title":"One More Time","artist":"Daft Punk","album":null,"duration_ms":320000}}}));
            }
            "search-suggestion-provider" => {
                req(id, "SearchSuggestionProvider", json!({"GetSuggestions":{"query":"daft","limit":5,"include_entities":true}}));
            }
            _ => {
                for u in [
                    "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M",
                    "https://music.apple.com/us/album/discovery/697194953",
                    "https://music.youtube.com/playlist?list=PLx",
                    "https://www.jiosaavn.com/album/x/y",
                ] {
                    req(id, "ContentImporter", json!({"CanHandleUrl":{"url":u}}));
                }
            }
        }
    }
}
