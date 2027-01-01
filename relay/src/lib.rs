//! A mailbox relay. It stores encrypted packets and file pieces under random
//! names for 72 hours, keeps everything in memory and logs nothing. It has no
//! accounts and cannot tell who a mailbox belongs to. Callers' addresses are
//! held in memory for up to an hour, only to slow down floods.
//!
//! PUT  /m/{mailbox}   store a packet      GET /m/{mailbox}  list its packets
//! POST /m             list the packets of several mailboxes
//! POST /r             reveal a token      GET /r/{id}       fetch a token
//! PUT  /b/{id}        store a file piece  GET /b/{id}       fetch a file piece

use mesh_core::attachment::PIECE;
use mesh_core::crypto::{PacketId, Token, id_of};
use mesh_core::engine::MAX_ASK;
use mesh_core::satellite;
use mesh_core::packet::{LIFETIME_HOURS, Packet, SIZES};
use std::collections::{BTreeMap, HashMap};
use std::io::Read;
use std::sync::{Arc, Mutex};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;
use tiny_http::{Method, Request, Response, Server};

const MAX_PER_MAILBOX: usize = 200;
const MAX_BYTES: usize = 256 << 20;
/// What an answer costs on top of its contents, at most.
const HEADERS: u64 = 400;
/// How long a refused caller waits once the day's traffic is used up. Even
/// saying no costs traffic, so a flood must not get many of them.
const REFUSED_WAIT: Duration = Duration::from_secs(5);
const WORKERS: usize = 16;
const MAX_ANSWER: usize = 2 << 20;
/// For each internet address. Whole neighbourhoods can share one behind a
/// mobile carrier, so both are generous.
const BURST: f64 = 3000.0;
const PER_SECOND: f64 = 20.0;
const BYTES_PER_ADDRESS: usize = 64 << 20;
const LIFETIME: u64 = LIFETIME_HOURS as u64 * 3600;
type Name = [u8; 16];

pub struct Store {
    max_bytes: usize,
    mail: HashMap<Name, BTreeMap<PacketId, (Vec<u8>, u64)>>,
    at: HashMap<PacketId, Name>,
    tokens: HashMap<PacketId, (Token, u64)>,
    blobs: HashMap<Name, (Vec<u8>, u64)>,
    bytes: usize,
}

impl Default for Store {
    fn default() -> Self {
        Self::new(MAX_BYTES)
    }
}

impl Store {
    /// Holds at most this many bytes of packets and file pieces.
    pub fn new(max_bytes: usize) -> Self {
        Self { max_bytes, mail: HashMap::new(), at: HashMap::new(), tokens: HashMap::new(), blobs: HashMap::new(), bytes: 0 }
    }

    pub fn put(&mut self, mailbox: Name, raw: Vec<u8>, now: u64) -> bool {
        let Some(id) = Packet::parse(&raw, now).map(|p| p.id()) else { return false };
        if self.tokens.contains_key(&id) || self.at.contains_key(&id) {
            return true;
        }
        let used = self.mail.get(&mailbox).map_or(0, BTreeMap::len);
        if used >= MAX_PER_MAILBOX || self.bytes + raw.len() > self.max_bytes {
            return false;
        }
        self.bytes += raw.len();
        self.at.insert(id, mailbox);
        self.mail.entry(mailbox).or_default().insert(id, (raw, now));
        true
    }

    pub fn list(&self, mailbox: &Name) -> Vec<&[u8]> {
        self.mail.get(mailbox).into_iter().flat_map(BTreeMap::values).map(|(r, _)| &r[..]).collect()
    }

    /// Deletes the packet. Only its recipient can know the token.
    pub fn release(&mut self, token: Token, now: u64) {
        let id = id_of(&token);
        if self.take(&id) {
            self.tokens.insert(id, (token, now));
        }
    }

    fn take(&mut self, id: &PacketId) -> bool {
        let Some(mailbox) = self.at.remove(id) else { return false };
        let packets = self.mail.get_mut(&mailbox).expect("indexed");
        self.bytes -= packets.remove(id).expect("indexed").0.len();
        if packets.is_empty() {
            self.mail.remove(&mailbox);
        }
        true
    }

    pub fn token(&self, id: &PacketId) -> Option<Token> {
        self.tokens.get(id).map(|t| t.0)
    }

    /// A frame that came down from a satellite modem through its operator.
    pub fn satellite(&mut self, frame: &[u8], now: u64) -> bool {
        match satellite::read_frame(frame) {
            Some(satellite::Frame::Packet { mailbox, raw }) => self.put(mailbox, raw, now),
            Some(satellite::Frame::Release(t)) => {
                self.release(t, now);
                true
            }
            None => false,
        }
    }

    pub fn put_blob(&mut self, id: Name, data: Vec<u8>, now: u64) -> bool {
        if data.len() != PIECE + 16 || self.bytes + data.len() > self.max_bytes || self.blobs.contains_key(&id) {
            return false;
        }
        self.bytes += data.len();
        self.blobs.insert(id, (data, now));
        true
    }

    pub fn blob(&self, id: &Name) -> Option<&[u8]> {
        self.blobs.get(id).map(|b| &b.0[..])
    }

    pub fn clean(&mut self, now: u64) {
        let old: Vec<PacketId> = self
            .mail
            .values()
            .flatten()
            .filter(|(_, (_, t))| t + LIFETIME <= now)
            .map(|(id, _)| *id)
            .collect();
        for id in old {
            self.take(&id);
        }
        self.tokens.retain(|_, (_, t)| *t + LIFETIME > now);
        let bytes = &mut self.bytes;
        self.blobs.retain(|_, (d, t)| {
            let keep = *t + LIFETIME > now;
            if !keep {
                *bytes -= d.len();
            }
            keep
        });
    }

    /// Everything the operator could read, for tests.
    pub fn everything(&self) -> Vec<u8> {
        let mut all: Vec<u8> = self.mail.iter().flat_map(|(m, ps)| [&m[..], &ps.values().flat_map(|p| p.0.clone()).collect::<Vec<_>>()].concat()).collect();
        all.extend(self.blobs.iter().flat_map(|(id, b)| [&id[..], &b.0].concat()));
        all
    }
}

pub fn hex(b: &[u8]) -> String {
    b.iter().map(|b| format!("{b:02x}")).collect()
}

pub fn unhex(s: &str) -> Option<Name> {
    if s.len() != 32 || !s.is_ascii() {
        return None;
    }
    let mut out = Name::default();
    for (i, o) in out.iter_mut().enumerate() {
        *o = u8::from_str_radix(&s[i * 2..i * 2 + 2], 16).ok()?;
    }
    Some(out)
}

/// Outgoing traffic costs money, so there is only so much a day. A restart
/// starts the day again.
pub struct Budget {
    max: u64,
    day: AtomicU64,
    sent: AtomicU64,
}

impl Budget {
    pub fn new(bytes_a_day: u64) -> Self {
        Self { max: bytes_a_day, day: AtomicU64::new(0), sent: AtomicU64::new(0) }
    }

    /// From megabytes, as in DAILY_MB. No limit if it is missing.
    pub fn read(megabytes: Option<String>) -> Self {
        Self::new(megabytes.map_or(u64::MAX, |m| m.parse::<u64>().expect("DAILY_MB is not a number") << 20))
    }

    pub fn is_spent(&self, now: u64) -> bool {
        if self.day.swap(now / 86400, Ordering::SeqCst) != now / 86400 {
            self.sent.store(0, Ordering::SeqCst);
        }
        self.sent.load(Ordering::SeqCst) >= self.max
    }

    /// Answers, and counts it.
    pub fn respond(&self, req: Request, code: u16, body: Vec<u8>) {
        self.sent.fetch_add(body.len() as u64 + HEADERS, Ordering::SeqCst);
        let _ = req.respond(Response::from_data(body).with_status_code(code));
    }

    pub fn refuse(&self, req: Request) {
        std::thread::sleep(REFUSED_WAIT);
        self.respond(req, 503, vec![]);
    }
}

/// Slows down whoever asks too much.
pub struct Guard {
    burst: f64,
    per_second: f64,
    callers: HashMap<String, Caller>,
}

struct Caller {
    left: f64,
    seen: u64,
    since: u64,
    bytes: usize,
}

impl Guard {
    pub fn new(burst: f64, per_second: f64) -> Self {
        Self { burst, per_second, callers: HashMap::new() }
    }

    pub fn allows(&mut self, who: &str, upload: usize, now: u64) -> bool {
        let c = self.callers.entry(who.into()).or_insert(Caller { left: self.burst, seen: now, since: now, bytes: 0 });
        c.left = (c.left + now.saturating_sub(c.seen) as f64 * self.per_second).min(self.burst);
        c.seen = now;
        if now >= c.since + 3600 {
            (c.since, c.bytes) = (now, 0);
        }
        if c.left < 1.0 || c.bytes + upload > BYTES_PER_ADDRESS {
            return false;
        }
        c.left -= 1.0;
        c.bytes += upload;
        true
    }

    /// Forgets those who would be back at the start anyway, after an hour at least.
    pub fn clean(&mut self, now: u64) {
        let full = (self.burst / self.per_second) as u64;
        self.callers.retain(|_, c| c.seen + full.max(3600) > now);
    }
}

/// The address of the caller. Behind a host's own front door it is in
/// `header`, which must be one that the front door always overwrites.
pub fn caller(req: &Request, header: Option<&str>) -> String {
    let told = header.and_then(|h| req.headers().iter().find(|x| x.field.as_str().as_str().eq_ignore_ascii_case(h)));
    match told {
        Some(h) => h.value.as_str().chars().take(64).collect(),
        None => req.remote_addr().map_or_else(String::new, |a| a.ip().to_string()),
    }
}

pub fn serve(server: &Server, store: &Arc<Mutex<Store>>, clock: impl Fn() -> u64 + Sync) {
    serve_behind(server, store, clock, None, &Budget::new(u64::MAX));
}

pub fn serve_behind(server: &Server, store: &Arc<Mutex<Store>>, clock: impl Fn() -> u64 + Sync, header: Option<&str>, budget: &Budget) {
    let cleaned = AtomicU64::new(clock());
    let guard = Mutex::new(Guard::new(BURST, PER_SECOND));
    std::thread::scope(|s| {
        for _ in 0..WORKERS {
            s.spawn(|| {
                // One slow caller holds up one worker, not everybody.
                for mut req in server.incoming_requests() {
                    let now = clock();
                    let last = cleaned.load(Ordering::SeqCst);
                    if now >= last + 600 && cleaned.compare_exchange(last, now, Ordering::SeqCst, Ordering::SeqCst).is_ok() {
                        store.lock().unwrap().clean(now);
                        guard.lock().unwrap().clean(now);
                    }
                    if budget.is_spent(now) {
                        budget.refuse(req);
                        continue;
                    }
                    let upload = req.body_length().unwrap_or(0);
                    let allowed = guard.lock().unwrap().allows(&caller(&req, header), upload, now);
                    let (code, body) = if allowed { handle(&mut req, store, now).unwrap_or((400, vec![])) } else { (429, vec![]) };
                    budget.respond(req, code, body);
                }
            });
        }
    });
}

fn handle(req: &mut Request, store: &Mutex<Store>, now: u64) -> Option<(u16, Vec<u8>)> {
    let limit = (PIECE + 16).max(SIZES[SIZES.len() - 1]) as u64 + 1;
    // Chunked uploads hide their size from the limits.
    if req.method() == &Method::Put && req.body_length().is_none_or(|n| n as u64 >= limit) {
        return None;
    }
    let mut body = vec![];
    req.as_reader().take(limit).read_to_end(&mut body).ok()?;
    let url = req.url().to_string();
    if url == "/" {
        return Some((200, b"Codeword test relay. It cannot read what it carries.".to_vec()));
    }
    let mut parts = url.trim_start_matches('/').split('/');
    let (kind, name) = (parts.next()?, parts.next().unwrap_or(""));
    let mut s = store.lock().unwrap();
    let stored = |ok| Some((if ok { 200 } else { 403 }, vec![]));
    match (req.method(), kind) {
        (Method::Put, "m") => stored(s.put(unhex(name)?, body, now)),
        (Method::Get, "m") => {
            let packets = s.list(&unhex(name)?);
            let framed = packets.iter().flat_map(|p| [&(p.len() as u16).to_be_bytes()[..], p].concat());
            Some((200, framed.collect()))
        }
        // Several mailboxes in one request. What does not fit comes next time,
        // because phones release what they have read.
        (Method::Post, "m") if body.len() % 16 == 0 && body.len() <= 16 * MAX_ASK => {
            let mut out = vec![];
            for p in body.chunks_exact(16).flat_map(|m| s.list(m.try_into().expect("16 bytes"))) {
                if out.len() + p.len() + 2 > MAX_ANSWER {
                    break;
                }
                out.extend((p.len() as u16).to_be_bytes());
                out.extend(p);
            }
            Some((200, out))
        }
        (Method::Post, "r") => {
            s.release(body.try_into().ok()?, now);
            Some((200, vec![]))
        }
        (Method::Get, "r") => Some(s.token(&unhex(name)?).map_or((404, vec![]), |t| (200, t.to_vec()))),
        (Method::Put, "b") => stored(s.put_blob(unhex(name)?, body, now)),
        (Method::Get, "b") => Some(s.blob(&unhex(name)?).map_or((404, vec![]), |d| (200, d.to_vec()))),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_flood_is_slowed_and_others_are_not() {
        let mut g = Guard::new(BURST, PER_SECOND);
        let passed = (0..5000).filter(|_| g.allows("a", 0, 100)).count();
        assert_eq!(passed, BURST as usize);
        assert!(g.allows("b", 0, 100));
        assert!(g.allows("a", 0, 101), "a second later there is room again");
    }

    #[test]
    fn traffic_stops_for_the_day_when_it_is_used_up() {
        let server = Server::http("127.0.0.1:0").unwrap();
        let url = format!("{}", server.server_addr());
        let clock = Arc::new(AtomicU64::new(86400 * 20_000));
        let c = clock.clone();
        std::thread::spawn(move || serve_behind(&server, &Default::default(), || c.load(Ordering::SeqCst), None, &Budget::new(1000)));
        let get = || {
            use std::io::Write;
            let mut s = std::net::TcpStream::connect(&url).unwrap();
            s.write_all(b"GET / HTTP/1.0\r\n\r\n").unwrap();
            let mut out = String::new();
            s.read_to_string(&mut out).unwrap();
            out.split(' ').nth(1).unwrap().to_string()
        };
        assert_eq!([get(), get(), get(), get()], ["200", "200", "200", "503"]);
        clock.fetch_add(86400, Ordering::SeqCst);
        assert_eq!(get(), "200");
    }

    #[test]
    fn one_address_cannot_fill_the_store() {
        let mut g = Guard::new(BURST, PER_SECOND);
        let piece = PIECE + 16;
        let passed = (0..2500).filter(|_| g.allows("a", piece, 100)).count();
        assert_eq!(passed, BYTES_PER_ADDRESS / piece);
        assert!(g.allows("a", piece, 3700), "an hour later it can again");
        g.clean(9000);
        assert!(g.callers.is_empty(), "addresses are forgotten");
    }
}
