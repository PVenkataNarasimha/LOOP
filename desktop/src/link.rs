//! The phone connects to this PC on the same Wi-Fi.
//!
//! * Pairing: the QR code carries this PC's id and a secret key. The phone
//!   keeps them, so it is scanned only once.
//! * Finding: the phone asks over UDP broadcast "is PC <id> here?", and this
//!   PC answers, so a changed IP address does not matter.
//! * Proof: on every connection this PC sends a random challenge, and the
//!   phone answers with HMAC-SHA256(key, challenge). The key itself is never
//!   sent over the network.
use crate::core;
use crate::model::random_hex;
use hmac::{Hmac, Mac};
use serde_json::{json, Value};
use sha2::Sha256;
use std::net::{IpAddr, Ipv4Addr, TcpListener, TcpStream, UdpSocket};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::channel;
use std::time::{Duration, Instant};
use tungstenite::handshake::server::{ErrorResponse, Request, Response};
use tungstenite::{Message, WebSocket};

const DEFAULT_PORT: u16 = 47631;
const DEFAULT_FIND_PORT: u16 = 47632;

fn port_from(var: &str, default: u16) -> u16 {
    // Tests run a second copy beside one already running.
    std::env::var(var).ok().and_then(|p| p.parse().ok()).unwrap_or(default)
}

/// Where phones connect.
pub fn port() -> u16 {
    port_from("LOOP_PORT", DEFAULT_PORT)
}

/// Where phones ask "are you there?" over UDP.
pub fn find_port() -> u16 {
    port_from("LOOP_FIND_PORT", DEFAULT_FIND_PORT)
}

/// Set when another copy of LOOP asks this one to show its window.
pub static SHOW: AtomicBool = AtomicBool::new(false);
static SESSION: AtomicU64 = AtomicU64::new(1);

pub fn proof(key_hex: &str, nonce: &str) -> String {
    let key: Vec<u8> = (0..key_hex.len() / 2)
        .filter_map(|i| u8::from_str_radix(&key_hex[i * 2..i * 2 + 2], 16).ok())
        .collect();
    let mut mac = Hmac::<Sha256>::new_from_slice(&key).expect("any key length");
    mac.update(format!("loop-link:{nonce}").as_bytes());
    mac.finalize()
        .into_bytes()
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

/// Compares without leaking how much matched.
fn same(a: &str, b: &str) -> bool {
    a.len() == b.len()
        && a.bytes()
            .zip(b.bytes())
            .fold(0u8, |acc, (x, y)| acc | (x ^ y))
            == 0
}

/// This PC's address on the local network, for the QR code.
pub fn local_ip() -> Option<Ipv4Addr> {
    // Connecting a UDP socket sends nothing; it only picks the route.
    let s = UdpSocket::bind("0.0.0.0:0").ok()?;
    s.connect("192.168.255.255:9")
        .or_else(|_| s.connect("10.255.255.255:9"))
        .ok()?;
    match s.local_addr().ok()?.ip() {
        IpAddr::V4(ip) if ip.is_private() => Some(ip),
        _ => None,
    }
}

/// The text inside the QR code.
pub fn pairing_uri() -> String {
    let s = core::app().state.lock().unwrap();
    let ip = local_ip().map(|i| i.to_string()).unwrap_or_default();
    let name: String = crate::model::pc_name()
        .bytes()
        .map(|b| {
            if b.is_ascii_alphanumeric() {
                (b as char).to_string()
            } else {
                format!("%{b:02X}")
            }
        })
        .collect();
    format!(
        "loop://pair?v=1&pc={}&name={}&key={}&ip={}&port={}",
        s.store.pc_id, name, s.store.key, ip, port()
    )
}

pub fn start(listener: TcpListener) {
    std::thread::Builder::new()
        .name("link".into())
        .spawn(move || {
            for stream in listener.incoming().flatten() {
                let _ = std::thread::Builder::new()
                    .name("phone".into())
                    .spawn(move || serve(stream));
            }
        })
        .expect("link thread");
    std::thread::Builder::new()
        .name("find".into())
        .spawn(answer_finds)
        .expect("find thread");
}

/// Answers "is PC <id> here?" from paired phones.
fn answer_finds() {
    let Ok(sock) = UdpSocket::bind(("0.0.0.0", find_port())) else {
        return;
    };
    let mut buf = [0u8; 2048];
    loop {
        let Ok((n, from)) = sock.recv_from(&mut buf) else {
            continue;
        };
        let Ok(m) = serde_json::from_slice::<Value>(&buf[..n]) else {
            continue;
        };
        if m["loop"] != "find" {
            continue;
        }
        let id = core::app().state.lock().unwrap().store.pc_id.clone();
        let wanted = m["pcs"]
            .as_array()
            .into_iter()
            .flatten()
            .any(|p| p == &json!(id));
        if wanted {
            let reply =
                json!({"loop": "here", "pc": id, "port": port(), "name": crate::model::pc_name()});
            let _ = sock.send_to(reply.to_string().as_bytes(), from);
        }
    }
}

fn serve(stream: TcpStream) {
    let peer = stream.peer_addr().ok();
    let local = peer.is_some_and(|p| p.ip().is_loopback());
    let mut path = String::new();
    let ws = tungstenite::accept_hdr(stream, |req: &Request, resp: Response| {
        path = req.uri().path().to_string();
        // Browsers send Origin; LOOP never does.
        if req.headers().contains_key("origin") || !(path == "/link" || path == "/show" && local) {
            let mut e = ErrorResponse::new(Some("Forbidden".into()));
            *e.status_mut() = tungstenite::http::StatusCode::FORBIDDEN;
            return Err(e);
        }
        Ok(resp)
    });
    let Ok(mut ws) = ws else { return };
    if path == "/show" {
        SHOW.store(true, Ordering::SeqCst);
        crate::wake();
        let _ = ws.close(None);
        return;
    }
    let _ = session(&mut ws);
    let _ = ws.close(None);
}

fn read_json(ws: &mut WebSocket<TcpStream>) -> Result<Option<Value>, ()> {
    match ws.read() {
        Ok(Message::Text(t)) if t.len() <= 4 << 20 => Ok(serde_json::from_str(&t).ok()),
        Ok(Message::Close(_)) => Err(()),
        Ok(_) => Ok(None),
        Err(tungstenite::Error::Io(e))
            if matches!(
                e.kind(),
                std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
            ) =>
        {
            Ok(None)
        }
        Err(_) => Err(()),
    }
}

fn session(ws: &mut WebSocket<TcpStream>) -> Result<(), ()> {
    let (pc, key) = {
        let s = core::app().state.lock().unwrap();
        (s.store.pc_id.clone(), s.store.key.clone())
    };
    let nonce = random_hex(16);
    ws.send(Message::text(
        json!({"type": "challenge", "nonce": nonce, "pc": pc, "name": crate::model::pc_name()})
            .to_string(),
    ))
    .map_err(|_| ())?;
    ws.get_ref()
        .set_read_timeout(Some(Duration::from_secs(10)))
        .map_err(|_| ())?;
    // The phone must answer within the 10 s read timeout.
    let hello = read_json(ws)?.ok_or(())?;
    let ok = hello["type"] == "hello"
        && hello["proof"]
            .as_str()
            .is_some_and(|p| same(p, &proof(&key, &nonce)));
    let id = hello["phone"]
        .as_str()
        .unwrap_or("")
        .chars()
        .take(64)
        .collect::<String>();
    if !ok || id.is_empty() {
        let _ = ws.send(Message::text(json!({"type": "denied"}).to_string()));
        return Err(());
    }
    let name: String = hello["name"]
        .as_str()
        .unwrap_or("Phone")
        .chars()
        .filter(|c| !c.is_control())
        .take(32)
        .collect();
    let name = if name.trim().is_empty() {
        "Phone".to_string()
    } else {
        name
    };
    ws.send(Message::text(
        json!({"type": "welcome", "name": crate::model::pc_name(), "version": core::app().version})
            .to_string(),
    ))
    .map_err(|_| ())?;

    let session = SESSION.fetch_add(1, Ordering::SeqCst);
    let (tx, rx) = channel::<String>();
    core::connected(&id, &name, tx, session);
    ws.get_ref()
        .set_read_timeout(Some(Duration::from_millis(40)))
        .map_err(|_| ())?;
    let mut heard = Instant::now();
    let mut pinged = Instant::now();
    let result = loop {
        // Another phone (or the same one again) took over.
        if !core::app()
            .state
            .lock()
            .unwrap()
            .link
            .as_ref()
            .is_some_and(|l| l.session == session)
        {
            break Ok(());
        }
        match read_json(ws) {
            Ok(Some(m)) => {
                heard = Instant::now();
                core::from_phone(session, &m);
            }
            Ok(None) => {}
            Err(()) => break Err(()),
        }
        let mut wrote = false;
        while let Ok(out) = rx.try_recv() {
            if ws.write(Message::text(out)).is_err() {
                break;
            }
            wrote = true;
        }
        if pinged.elapsed() > Duration::from_secs(10) {
            pinged = Instant::now();
            let _ = ws.write(Message::Ping(Vec::new().into()));
            wrote = true;
        }
        if wrote && ws.flush().is_err() {
            break Err(());
        }
        if heard.elapsed() > Duration::from_secs(30) {
            break Err(());
        }
    };
    core::disconnected(session);
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn proof_is_hmac_sha256() {
        // HMAC-SHA256 with key 0x0b * 20 over "loop-link:x" (checked against
        // Dart's crypto package in the phone's test).
        let p = proof(&"0b".repeat(20), "x");
        assert_eq!(p.len(), 64);
        assert_ne!(p, proof(&"0c".repeat(20), "x"));
        assert!(same(&p, &p.clone()));
        assert!(!same(&p, &p[1..]));
    }
}
