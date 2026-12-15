//! Installs, loads and calls `.bex` plugins.
use crate::api::plugin::commands::PluginRequest;
use crate::api::plugin::registrar::load_plugin_with_registrar;
use crate::api::plugin::traits::Plugin;
use crate::api::plugin::types::PluginType;
use once_cell::sync::Lazy;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, RwLock};
use tokio::runtime::Runtime;

const MAX_WASM: u64 = 32 * 1024 * 1024;
const MAX_MANIFEST: u64 = 256 * 1024;
const MAX_UNPACKED: u64 = 64 * 1024 * 1024;

type Shared = Arc<Mutex<Box<dyn Plugin>>>;

static RT: Lazy<Runtime> = Lazy::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .expect("tokio runtime")
});
static PLUGINS: Lazy<RwLock<HashMap<String, Shared>>> = Lazy::new(Default::default);

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Manifest {
    pub id: String,
    pub name: String,
    #[serde(rename = "type")]
    pub kind: String,
    pub version: String,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub thumbnail_url: Option<String>,
    #[serde(default)]
    pub manifest_version: Option<String>,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum Op {
    Inspect { file: String },
    Install { file: String, dir: String },
    List { dir: String },
    Load { id: String, dir: String },
    Unload { id: String },
    Remove { id: String, dir: String },
    Call { id: String, request: Value },
}

/// An id becomes a folder name, so it must not be able to leave `dir`.
fn check_id(id: &str) -> Result<(), String> {
    let ok = !id.is_empty()
        && id.len() <= 128
        && !id.starts_with('.')
        && !id.contains("..")
        && id.chars().all(|c| c.is_ascii_alphanumeric() || "._-".contains(c));
    if ok {
        Ok(())
    } else {
        Err(format!("Invalid plugin id: {id}"))
    }
}

fn err<E: std::fmt::Display>(e: E) -> String {
    e.to_string()
}

fn unpack(file: &str) -> Result<(Manifest, Vec<u8>, Vec<u8>), String> {
    let f = std::fs::File::open(file).map_err(err)?;
    let z = ruzstd::decoding::StreamingDecoder::new(std::io::BufReader::new(f)).map_err(err)?;
    let mut archive = tar::Archive::new(z.take(MAX_UNPACKED));
    let (mut manifest, mut wasm) = (None, None);
    for entry in archive.entries().map_err(err)? {
        let mut entry = entry.map_err(err)?;
        let name = entry.path().map_err(err)?.to_string_lossy().into_owned();
        let limit = match name.trim_start_matches("./") {
            "manifest.json" => MAX_MANIFEST,
            "plugin.wasm" => MAX_WASM,
            _ => continue,
        };
        if !entry.header().entry_type().is_file() || entry.size() > limit {
            return Err(format!("Bad archive entry: {name}"));
        }
        let mut data = Vec::new();
        entry.read_to_end(&mut data).map_err(err)?;
        if limit == MAX_WASM {
            wasm = Some(data);
        } else {
            manifest = Some(data);
        }
    }
    let raw = manifest.ok_or("manifest.json missing")?;
    let wasm = wasm.ok_or("plugin.wasm missing")?;
    let m: Manifest = serde_json::from_slice(&raw).map_err(err)?;
    check_id(&m.id)?;
    PluginType::from_string(&m.kind).ok_or(format!("Unsupported plugin type: {}", m.kind))?;
    if !wasm.starts_with(b"\0asm") {
        return Err("plugin.wasm is not WebAssembly".into());
    }
    Ok((m, raw, wasm))
}

fn read_manifest(dir: &Path) -> Result<Manifest, String> {
    serde_json::from_slice(&std::fs::read(dir.join("manifest.json")).map_err(err)?).map_err(err)
}

fn load(id: &str, dir: &str) -> Result<Manifest, String> {
    check_id(id)?;
    let path: PathBuf = Path::new(dir).join(id);
    let m = read_manifest(&path)?;
    let kind = PluginType::from_string(&m.kind).ok_or("Unsupported plugin type")?;
    let wasm = path.join("plugin.wasm").to_string_lossy().into_owned();
    let plugin = RT
        .block_on(load_plugin_with_registrar(id, kind, &wasm))
        .map_err(err)?;
    PLUGINS
        .write()
        .map_err(err)?
        .insert(id.into(), Arc::new(Mutex::new(plugin)));
    Ok(m)
}

/// Plugins return ids as "<plugin id>::<raw id>" but expect the raw id back.
fn strip_prefix(v: &mut Value, prefix: &str) {
    match v {
        Value::Object(map) => {
            for (key, value) in map.iter_mut() {
                match value {
                    Value::String(s) if key == "id" => {
                        if let Some(raw) = s.strip_prefix(prefix) {
                            *s = raw.to_string();
                        }
                    }
                    other => strip_prefix(other, prefix),
                }
            }
        }
        Value::Array(items) => items.iter_mut().for_each(|i| strip_prefix(i, prefix)),
        _ => {}
    }
}

fn run(op: Op) -> Result<Value, String> {
    match op {
        Op::Inspect { file } => Ok(json!(unpack(&file)?.0)),
        Op::Install { file, dir } => {
            let (m, raw, wasm) = unpack(&file)?;
            let path = Path::new(&dir).join(&m.id);
            let tmp = Path::new(&dir).join(format!(".new-{}", m.id));
            let _ = std::fs::remove_dir_all(&tmp);
            std::fs::create_dir_all(&tmp).map_err(err)?;
            std::fs::write(tmp.join("manifest.json"), raw).map_err(err)?;
            std::fs::write(tmp.join("plugin.wasm"), wasm).map_err(err)?;
            if path.exists() {
                std::fs::remove_dir_all(&path).map_err(err)?;
            }
            std::fs::rename(&tmp, &path).map_err(err)?;
            PLUGINS.write().map_err(err)?.remove(&m.id);
            Ok(json!(m))
        }
        Op::List { dir } => {
            let mut all = Vec::new();
            for e in std::fs::read_dir(&dir).into_iter().flatten().flatten() {
                if !e.file_name().to_string_lossy().starts_with('.') {
                    if let Ok(m) = read_manifest(&e.path()) {
                        all.push(m);
                    }
                }
            }
            all.sort_by(|a, b| a.name.cmp(&b.name));
            Ok(json!(all))
        }
        Op::Load { id, dir } => Ok(json!(load(&id, &dir)?)),
        Op::Unload { id } => {
            PLUGINS.write().map_err(err)?.remove(&id);
            Ok(Value::Null)
        }
        Op::Remove { id, dir } => {
            check_id(&id)?;
            PLUGINS.write().map_err(err)?.remove(&id);
            std::fs::remove_dir_all(Path::new(&dir).join(&id)).map_err(err)?;
            Ok(Value::Null)
        }
        Op::Call { id, mut request } => {
            strip_prefix(&mut request, &format!("{id}::"));
            let request: PluginRequest = serde_json::from_value(request).map_err(err)?;
            let p = PLUGINS
                .read()
                .map_err(err)?
                .get(&id)
                .cloned()
                .ok_or("Plugin not loaded")?;
            // Host HTTP calls need a runtime thread that is allowed to block.
            let out = RT.block_on(RT.spawn_blocking(move || {
                let mut p = p
                    .lock()
                    .map_err(|_| "Plugin crashed; reload it".to_string())?;
                p.handle_request(request).map_err(err)
            }));
            let response = out.map_err(|e| format!("Plugin crashed: {e}"))??;
            Ok(json!(response))
        }
    }
}

/// Runs one JSON operation and returns `{"ok":...}` or `{"error":"..."}`.
pub fn call(input: &str) -> String {
    let r = serde_json::from_str::<Op>(input).map_err(err).and_then(run);
    match r {
        Ok(v) => json!({ "ok": v }),
        Err(e) => json!({ "error": e }),
    }
    .to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_ids_that_escape() {
        for id in ["", "..", "../x", "a/b", "a\\b", ".hidden", "a..b"] {
            assert!(check_id(id).is_err(), "{id}");
        }
        assert!(check_id("content-resolver.bloomfactory.ytmusic").is_ok());
    }

    #[test]
    fn strips_only_its_own_prefix() {
        let mut v = json!({"GetStreams": {"id": "a.b::12"}});
        strip_prefix(&mut v, "a.b::");
        assert_eq!(v["GetStreams"]["id"], "12");
        strip_prefix(&mut v, "a.b::");
        assert_eq!(v["GetStreams"]["id"], "12");
    }

    #[test]
    fn download_commands_keep_their_shape() {
        use crate::api::plugin::commands::{ContentResolverCommand, PluginResponse};
        let mut v = json!({"GetDownloads": {"id": "a.b::12"}});
        strip_prefix(&mut v, "a.b::");
        let c: ContentResolverCommand = serde_json::from_value(v).unwrap();
        assert!(matches!(c, ContentResolverCommand::GetDownloads { ref id } if id == "12"));
        let c: ContentResolverCommand = serde_json::from_value(json!("GetCapabilities")).unwrap();
        assert!(matches!(c, ContentResolverCommand::GetCapabilities));
        // A plugin without the export answers null, which the app reads as "no downloads".
        let r = serde_json::to_value(PluginResponse::Downloads(None)).unwrap();
        assert_eq!(r, json!({"type": "Downloads", "data": null}));
        let r = serde_json::to_value(PluginResponse::Capabilities { downloads: true }).unwrap();
        assert_eq!(r, json!({"type": "Capabilities", "data": {"downloads": true}}));
    }

    #[test]
    fn reports_bad_json() {
        assert!(call("{").contains("error"));
    }
}
