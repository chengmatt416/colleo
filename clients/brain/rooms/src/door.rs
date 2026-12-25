//! Egress door proxy on a Unix domain socket for isolated sandbox rooms.
//! Blocks loopback, private LAN, link-local metadata (`169.254.169.254`), port 25,
//! non-global IPs, and DNS-rebinding (refuses the host if ANY resolved address is non-public).
//! Port of `src/colleo/rooms/door.py`.

use std::collections::HashSet;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::path::PathBuf;
use std::sync::{Arc, OnceLock};
use std::time::Duration;

use regex::Regex;
#[cfg(unix)]
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::Mutex;
use url::Url;

pub const OPEN: &str = "open";
pub const CLOSED: &str = "closed";
pub const LOCAL: &str = "local";

pub const USUAL_HOSTS: &[&str] = &[
    "deb.debian.org",
    "security.debian.org",
    "archive.ubuntu.com",
    "ports.ubuntu.com",
    "security.ubuntu.com",
    "dl-cdn.alpinelinux.org",
    "cdn.alpinelinux.org",
    "pypi.org",
    "files.pythonhosted.org",
    "registry.npmjs.org",
    "index.crates.io",
    "static.crates.io",
    "proxy.golang.org",
    "sum.golang.org",
];

#[cfg(unix)]
const MAX_HEAD: usize = 32 * 1024;
#[cfg(unix)]
const IDLE_TIMEOUT: Duration = Duration::from_secs(300);

fn re_host() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| Regex::new(r"^[a-z0-9]([a-z0-9_-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9_-]*[a-z0-9])?)*$").expect("regex"))
}

pub fn host_of(raw: &str) -> Result<String, String> {
    let mut h = raw.trim().to_ascii_lowercase();
    if h.contains("://") {
        let u = Url::parse(&h).map_err(|_| format!("{raw:?} is not an internet address"))?;
        h = u.host_str().unwrap_or("").to_string();
    }
    h = h.trim_end_matches('.').to_string();
    if h.is_empty() || h.len() > 253 || !re_host().is_match(&h) {
        return Err(format!(
            "{:?} is not an internet address",
            raw.chars().take(80).collect::<String>()
        ));
    }
    Ok(h)
}

/// Global routable IPv4 only (matches Python `ip.version == 4 and ip.is_global and not ip.is_multicast`).
pub fn is_public_ip(ip: IpAddr) -> bool {
    let IpAddr::V4(v4) = ip else {
        return false;
    };
    let o = v4.octets();
    // Block unspecified, loopback, private RFC1918, carrier-grade NAT, link-local (incl. 169.254.169.254),
    // multicast, documentation, benchmark, and broadcast/reserved.
    !(v4.is_unspecified()
        || v4.is_loopback()
        || v4.is_private()
        || v4.is_link_local()
        || v4.is_multicast()
        || v4.is_broadcast()
        || (o[0] == 100 && (64..=127).contains(&o[1]))
        || (o[0] == 192 && o[1] == 0 && (o[2] == 0 || o[2] == 2))
        || (o[0] == 198 && (o[1] == 18 || o[1] == 19))
        || (o[0] == 198 && o[1] == 51 && o[2] == 100)
        || (o[0] == 203 && o[1] == 0 && o[2] == 113)
        || o[0] >= 240)
}

pub fn at_home(host: &str) -> bool {
    if let Ok(ip) = host.trim_matches(['[', ']']).parse::<IpAddr>() {
        return !is_public_ip(ip);
    }
    !host.contains('.')
        || [".local", ".internal", ".lan", ".home.arpa", ".localhost"]
            .iter()
            .any(|s| host.ends_with(s))
}

pub fn is_listed(host: &str, allowed: &HashSet<String>) -> bool {
    allowed.iter().any(|a| {
        if let Some(suffix) = a.strip_prefix("*.") {
            host.ends_with(&format!(".{suffix}"))
        } else {
            host == a
        }
    })
}

pub fn check_allowed(level: &str, host: &str, port: u16, allowed: &HashSet<String>) -> Result<(), String> {
    if level == LOCAL {
        return Err("a local room has no door".into());
    }
    if port == 25 || port == 0 {
        return Err(format!("port {port} is closed"));
    }
    if at_home(host) {
        return Err(format!("{host} is on this computer or its own network"));
    }
    if level != CLOSED {
        return Ok(());
    }
    if port != 80 && port != 443 {
        return Err(format!("port {port} is closed in this room"));
    }
    if !is_listed(host, allowed) {
        return Err(format!("{host} is not on the list of this room"));
    }
    Ok(())
}

pub struct Door {
    pub path: PathBuf,
    pub level: String,
    pub allowed: Arc<Mutex<HashSet<String>>>,
    pub refused: Arc<Mutex<Vec<String>>>,
}

impl Door {
    pub fn new(path: PathBuf, level: impl Into<String>, allowed: impl IntoIterator<Item = String>) -> Self {
        Self {
            path,
            level: level.into(),
            allowed: Arc::new(Mutex::new(allowed.into_iter().collect())),
            refused: Arc::new(Mutex::new(Vec::new())),
        }
    }

    pub fn parse_request_head(head: &[u8]) -> Result<(String, u16, Option<Vec<u8>>), String> {
        let text = String::from_utf8_lossy(head);
        let mut lines = text.split("\r\n");
        let first = lines.next().unwrap_or("");
        let mut parts = first.split_whitespace();
        let method = parts.next().unwrap_or("");
        let target = parts.next().unwrap_or("");
        let version = parts.next().unwrap_or("");
        if !version.starts_with("HTTP/1.") {
            return Err("this is no request".into());
        }
        if method == "CONNECT" {
            let (h, p_str) = target
                .rsplit_once(':')
                .ok_or_else(|| "this is no request".to_string())?;
            let port: u16 = p_str.parse().map_err(|_| "this is no request".to_string())?;
            return Ok((host_of(h)?, port, None));
        }
        let u = Url::parse(target).map_err(|_| "this is no request".to_string())?;
        if u.scheme() != "http" {
            return Err("this is no request".into());
        }
        let h = host_of(u.host_str().unwrap_or(""))?;
        let port = u.port().unwrap_or(80);
        let mut path_q = u.path().to_string();
        if path_q.is_empty() {
            path_q.push('/');
        }
        if let Some(q) = u.query() {
            path_q.push('?');
            path_q.push_str(q);
        }
        let mut req = format!("{method} {path_q} {version}\r\n");
        for hdr in lines {
            if hdr.is_empty() {
                continue;
            }
            let low = hdr.to_ascii_lowercase();
            if low.starts_with("proxy-") || low.starts_with("connection:") || low.starts_with("keep-alive:") {
                continue;
            }
            req.push_str(hdr);
            req.push_str("\r\n");
        }
        req.push_str("Connection: close\r\n\r\n");
        Ok((h, port, Some(req.into_bytes())))
    }

    /// Resolve host and verify EVERY returned IPv4 address is publicly routable (anti DNS-rebinding).
    pub async fn connect_public(host: &str, port: u16) -> Result<TcpStream, String> {
        if let Ok(ip) = host.parse::<Ipv4Addr>() {
            if !is_public_ip(IpAddr::V4(ip)) {
                return Err(format!("{host} is on this computer or its own network"));
            }
            return TcpStream::connect(SocketAddr::new(IpAddr::V4(ip), port))
                .await
                .map_err(|_| format!("{host} does not answer"));
        }
        let addrs: Vec<SocketAddr> = tokio::net::lookup_host((host, port))
            .await
            .map_err(|_| format!("{host} was not found"))?
            .filter(|sa| sa.is_ipv4())
            .collect();
        if addrs.is_empty() || !addrs.iter().all(|sa| is_public_ip(sa.ip())) {
            return Err(format!("{host} is on this computer or its own network"));
        }
        for sa in addrs.into_iter().take(3) {
            if let Ok(stream) = tokio::time::timeout(Duration::from_secs(15), TcpStream::connect(sa)).await
                && let Ok(s) = stream
            {
                if s.local_addr().is_ok_and(|la| la.ip() == sa.ip()) {
                    return Err(format!("{host} is this computer"));
                }
                return Ok(s);
            }
        }
        Err(format!("{host} does not answer"))
    }

    #[cfg(unix)]
    pub async fn run(&self, shutdown: impl std::future::Future<Output = ()>) -> Result<(), String> {
        if self.level == LOCAL {
            return Err("a local room has no door".into());
        }
        let _ = std::fs::remove_file(&self.path);
        let listener = tokio::net::UnixListener::bind(&self.path).map_err(|e| e.to_string())?;
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = std::fs::set_permissions(&self.path, std::fs::Permissions::from_mode(0o600));
        }
        let level = self.level.clone();
        let allowed = Arc::clone(&self.allowed);
        let refused = Arc::clone(&self.refused);
        let srv = tokio::spawn(async move {
            while let Ok((mut client, _)) = listener.accept().await {
                let lv = level.clone();
                let al = Arc::clone(&allowed);
                let rf = Arc::clone(&refused);
                tokio::spawn(async move {
                    let mut buf = Vec::with_capacity(1024);
                    let mut tmp = [0u8; 1024];
                    loop {
                        if buf.len() >= MAX_HEAD {
                            return;
                        }
                        let Ok(Ok(n)) = tokio::time::timeout(Duration::from_secs(15), client.read(&mut tmp)).await
                        else {
                            return;
                        };
                        if n == 0 {
                            return;
                        }
                        buf.extend_from_slice(&tmp[..n]);
                        if buf.windows(4).any(|w| w == b"\r\n\r\n") {
                            break;
                        }
                    }
                    let res = Self::parse_request_head(&buf);
                    let (host, port, first) = match res {
                        Ok(v) => v,
                        Err(why) => {
                            let body = format!("Colleo: {why}\n");
                            let msg = format!(
                                "HTTP/1.1 403 Forbidden\r\nContent-Type: text/plain\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{body}",
                                body.len()
                            );
                            let _ = client.write_all(msg.as_bytes()).await;
                            return;
                        }
                    };
                    let may = {
                        let guard = al.lock().await;
                        check_allowed(&lv, &host, port, &guard)
                    };
                    if let Err(why) = may {
                        let mut rg = rf.lock().await;
                        if !rg.contains(&host) {
                            if rg.len() >= 20 {
                                rg.remove(0);
                            }
                            rg.push(host);
                        }
                        let body = format!("Colleo: {why}\n");
                        let msg = format!(
                            "HTTP/1.1 403 Forbidden\r\nContent-Type: text/plain\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{body}",
                            body.len()
                        );
                        let _ = client.write_all(msg.as_bytes()).await;
                        return;
                    }
                    let mut upstream = match Self::connect_public(&host, port).await {
                        Ok(s) => s,
                        Err(why) => {
                            let body = format!("Colleo: {why}\n");
                            let msg = format!(
                                "HTTP/1.1 403 Forbidden\r\nContent-Type: text/plain\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{body}",
                                body.len()
                            );
                            let _ = client.write_all(msg.as_bytes()).await;
                            return;
                        }
                    };
                    if let Some(bytes) = first {
                        if upstream.write_all(&bytes).await.is_err() {
                            return;
                        }
                    } else if client.write_all(b"HTTP/1.1 200 OK\r\n\r\n").await.is_err() {
                        return;
                    }
                    let _ =
                        tokio::time::timeout(IDLE_TIMEOUT, tokio::io::copy_bidirectional(&mut client, &mut upstream))
                            .await;
                });
            }
        });
        shutdown.await;
        srv.abort();
        let _ = std::fs::remove_file(&self.path);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn blocks_loopback_lan_metadata_and_enforces_allowlist() {
        let allowed = HashSet::from(["pypi.org".into(), "*.example.com".into()]);
        assert!(check_allowed(CLOSED, "127.0.0.1", 443, &allowed).is_err());
        assert!(check_allowed(CLOSED, "169.254.169.254", 80, &allowed).is_err());
        assert!(check_allowed(CLOSED, "192.168.1.5", 443, &allowed).is_err());
        assert!(check_allowed(CLOSED, "router.local", 80, &allowed).is_err());
        assert!(check_allowed(CLOSED, "pypi.org", 25, &allowed).is_err());
        assert!(check_allowed(CLOSED, "pypi.org", 443, &allowed).is_ok());
        assert!(check_allowed(CLOSED, "sub.example.com", 443, &allowed).is_ok());
        assert!(check_allowed(CLOSED, "example.com", 443, &allowed).is_err());
        assert!(check_allowed(CLOSED, "evil.org", 443, &allowed).is_err());
        assert!(check_allowed(OPEN, "169.254.169.254", 80, &allowed).is_err());
        assert!(check_allowed(OPEN, "8.8.8.8", 443, &allowed).is_ok());
        assert!(check_allowed(LOCAL, "pypi.org", 443, &allowed).is_err());
    }
}
