//! Limits on what an untrusted plugin can do through its host functions.
//!
//! Plugins run as WebAssembly components with no WASI: they cannot see files,
//! environment variables or the network except through the host functions in
//! `api::plugin::adapters`. Those functions apply the rules here.

use std::collections::HashMap;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

/// Largest body a plugin may receive from one request.
pub const MAX_RESPONSE: usize = 16 * 1024 * 1024;

const MAX_KEYS: usize = 512;
const MAX_KEY: usize = 256;
const MAX_VALUE: usize = 1024 * 1024;
const MAX_STORED: usize = 8 * 1024 * 1024;

/// Plugins may reach public web servers only: never this phone, the local
/// network or other private addresses, and only over http or https.
pub fn check_url(url: &reqwest::Url) -> Result<(), String> {
    if !matches!(url.scheme(), "http" | "https") {
        return Err(format!("Plugins may not use {}: addresses", url.scheme()));
    }
    let private = match url.host() {
        None => true,
        Some(url::Host::Domain(d)) => {
            let d = d.trim_end_matches('.').to_ascii_lowercase();
            d == "localhost"
                || d.ends_with(".localhost")
                || d.ends_with(".local")
                || d.ends_with(".internal")
                || d.ends_with(".home.arpa")
        }
        Some(url::Host::Ipv4(ip)) => !public_ip(IpAddr::V4(ip)),
        Some(url::Host::Ipv6(ip)) => !public_ip(IpAddr::V6(ip)),
    };
    if private {
        return Err("Plugins may only contact public internet addresses".into());
    }
    Ok(())
}

fn public_v4(ip: Ipv4Addr) -> bool {
    let o = ip.octets();
    !(ip.is_private()
        || ip.is_loopback()
        || ip.is_link_local()
        || ip.is_unspecified()
        || ip.is_broadcast()
        || ip.is_multicast()
        || ip.is_documentation()
        || o[0] == 0
        || (o[0] == 100 && (64..128).contains(&o[1])) // carrier-grade NAT
        || (o[0] == 198 && (o[1] == 18 || o[1] == 19)) // benchmarking
        || o[0] >= 240)
}

pub fn public_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => public_v4(v4),
        IpAddr::V6(v6) => {
            if let Some(v4) = v6.to_ipv4_mapped() {
                return public_v4(v4);
            }
            let s = v6.segments();
            !(v6.is_loopback()
                || v6.is_unspecified()
                || v6.is_multicast()
                || (s[0] & 0xfe00) == 0xfc00 // unique local
                || (s[0] & 0xffc0) == 0xfe80 // link local
                || v6 == Ipv6Addr::LOCALHOST)
        }
    }
}

/// A plugin's key-value storage, kept in memory and limited in size.
pub fn store(map: &mut HashMap<String, String>, key: String, value: String) -> bool {
    if key.len() > MAX_KEY || value.len() > MAX_VALUE {
        return false;
    }
    let old = map.get(&key).map_or(0, |v| key.len() + v.len());
    let used: usize = map.iter().map(|(k, v)| k.len() + v.len()).sum();
    if (!map.contains_key(&key) && map.len() >= MAX_KEYS)
        || used - old + key.len() + value.len() > MAX_STORED
    {
        return false;
    }
    map.insert(key, value);
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ok(u: &str) -> bool {
        check_url(&reqwest::Url::parse(u).unwrap()).is_ok()
    }

    #[test]
    fn only_public_web_addresses() {
        assert!(ok("https://music.example.com/a"));
        assert!(ok("http://93.184.216.34/"));
        for bad in [
            "file:///etc/passwd",
            "ftp://example.com/",
            "http://localhost:8080/",
            "http://printer.local/",
            "http://127.0.0.1/",
            "http://10.0.0.2/",
            "http://192.168.1.1/",
            "http://169.254.169.254/latest",
            "http://100.64.0.1/",
            "http://[::1]/",
            "http://[fd00::1]/",
            "http://[::ffff:192.168.0.1]/",
        ] {
            assert!(!ok(bad), "{bad}");
        }
    }

    #[test]
    fn storage_is_limited() {
        let mut m = HashMap::new();
        assert!(store(&mut m, "a".into(), "1".into()));
        assert!(!store(&mut m, "b".into(), "x".repeat(MAX_VALUE + 1)));
        for i in 0..MAX_KEYS - 1 {
            assert!(store(&mut m, format!("k{i}"), String::new()));
        }
        assert!(!store(&mut m, "one-too-many".into(), String::new()));
        assert!(store(&mut m, "a".into(), "replaced".into()));
    }
}
