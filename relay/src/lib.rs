//! A mailbox relay. It passes on encrypted packets and files under random names.
//! A packet is deleted once its reader has it, a file once
//! everyone it was for has it, and both after 72 hours at the latest. It has no
//! accounts, logs nothing about anyone and cannot tell who a mailbox belongs
//! to. Callers' addresses are held in memory for up to an hour, only to slow
//! down floods. So that nobody can fill it up, it also holds in memory how much
//! of what is waiting came from the same caller, under a number made up anew at
//! each start.
//!
//! PUT  /m/{mailbox}   store a packet      GET /m/{mailbox}  list its packets
//! POST /m             list the packets of several mailboxes
//! POST /w             the same, but wait until there is something new
//! POST /r             reveal a token      GET /r/{id}       fetch a token
//! POST /u/{id}        where to put a file of this size(4), for this many phones(1)
//! GET  /l/{id}        where to fetch it
//! POST /d             these files arrived
//! POST /p             wake this phone when something comes: length(1) token,
//!                     then its mailboxes. None at all to stop. 404 if this
//!                     relay cannot wake phones
//!
//! PUT /m/{mailbox}?alert is for a packet that a person should hear about.
//! Without it, closed phones are left alone.
//!
//! Files go to a bucket, with addresses that the relay
//! signs. Those for uploading work for two minutes, the others for an hour. Without a
//! bucket they come here: PUT /f/{id}?for=2 and GET /f/{id}.
//!
//! A wait is phone(8) since(8) count(2), then that many mailboxes, then the
//! packets whose tokens are wanted. Its answer is since(8), then packets as
//! length(2) data, and tokens as 0(2) token(16).

pub mod bucket;
pub mod push;
mod store;

use http_body_util::{BodyExt, Full, Limited};
use hyper::body::{Bytes, Incoming};
use hyper::service::service_fn;
use hyper::{Method, Request, Response};
use hyper_util::rt::{TokioIo, TokioTimer};
use bucket::Bucket;
use mesh_core::attachment::MAX_SEALED;
use mesh_core::engine::MAX_ASK;
use mesh_core::packet::SIZES;
use std::collections::HashMap;
use std::hash::{BuildHasher, RandomState};
use std::net::{IpAddr, TcpListener};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
pub use store::{Name, Store, hex, unhex};

/// What an answer costs on top of its contents, at most.
const HEADERS: u64 = 400;
/// How long a refused caller waits once the day's traffic is used up. Even
/// saying no costs traffic, so a flood must not get many of them.
pub const REFUSED_WAIT: Duration = Duration::from_secs(5);
/// Mobile carriers forget quiet connections after a few minutes.
pub const HOLD: Duration = Duration::from_secs(230);
const MAX_ANSWER: usize = 2 << 20;
/// Mailboxes, and packets on their way, of one phone.
pub const MAX_WAIT_NAMES: usize = 4096;
/// For each internet address. Whole neighbourhoods can share one behind a
/// mobile carrier, so all are generous.
const BURST: f64 = 3000.0;
const PER_SECOND: f64 = 20.0;
const WAITS_PER_ADDRESS: usize = 5000;
const BYTES_PER_ADDRESS: usize = 256 << 20;
/// A caller who sends slowly on purpose is cut off.
const PATIENCE: Duration = Duration::from_secs(60);
/// A connection that has not asked for anything proper by then is closed.
const FIRST: Duration = Duration::from_secs(20);
/// How many files to look for in the bucket at once.
const LOOKS: usize = 300;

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

    pub fn count(&self, body: usize) {
        self.sent.fetch_add(body as u64 + HEADERS, Ordering::SeqCst);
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

pub struct Options {
    /// Behind a host's own front door, the header with the caller's address.
    /// It must be one that the front door always overwrites.
    pub header: Option<String>,
    pub budget: Budget,
    pub hold: Duration,
    pub bucket: Option<Bucket>,
    /// How often to tidy up.
    pub sweep: Duration,
    /// For waking closed phones.
    pub apple: Option<Arc<push::Apple>>,
    /// On a private server, every path starts with this. Whoever does not know
    /// it gets nothing at all.
    pub key: Option<String>,
    /// Answers what comes under `/names/`.
    pub names: Option<Arc<Extra>>,
    /// Without it, something in front of this has to do the encryption.
    pub tls: Option<Arc<rustls::ServerConfig>>,
    /// How many connections may be open at once.
    pub connections: usize,
    /// How many of them from one address. Behind a front door all come from
    /// the same one, so this is only for a server without one.
    pub per_address: usize,
}

/// Gets the method, the path without `/names`, the contents, who asks and when.
pub type Extra = dyn Fn(&str, &str, &[u8], &str, u64) -> (u16, Vec<u8>) + Send + Sync;

impl Default for Options {
    fn default() -> Self {
        Self { header: None, budget: Budget::new(u64::MAX), hold: HOLD, bucket: None, sweep: Duration::from_secs(30), apple: None, key: None, names: None, tls: None, connections: 20_000, per_address: usize::MAX }
    }
}

struct Relay<C> {
    store: Arc<Mutex<Store>>,
    guard: Mutex<Guard>,
    waits: Mutex<HashMap<String, usize>>,
    /// Open connections, by address.
    open: Mutex<(usize, HashMap<String, usize>)>,
    /// The front door was already found not to say who is calling.
    warned: AtomicBool,
    clock: C,
    options: Options,
    /// Makes callers' addresses unrecognisable in the store.
    salt: RandomState,
}

/// Who an address stands for. One home or server has a whole block of IPv6
/// addresses, and can use a new one for each request.
pub fn caller(address: &str) -> String {
    match address.trim().parse::<IpAddr>().map(|a| a.to_canonical()) {
        Ok(IpAddr::V6(a)) => a.segments()[..4].iter().map(|s| format!("{s:x}:")).collect(),
        Ok(a) => a.to_string(),
        Err(_) => address.chars().take(64).collect(),
    }
}

/// Runs until the process ends.
pub fn serve(listener: TcpListener, store: Arc<Mutex<Store>>, clock: impl Fn() -> u64 + Send + Sync + 'static, options: Options) {
    let relay = Arc::new(Relay { store, guard: Mutex::new(Guard::new(BURST, PER_SECOND)), waits: Mutex::default(), open: Mutex::default(), warned: AtomicBool::new(false), clock, options, salt: RandomState::new() });
    let runtime = tokio::runtime::Builder::new_multi_thread().enable_all().build().expect("cannot start threads");
    runtime.block_on(async move {
        listener.set_nonblocking(true).expect("a fresh socket");
        let listener = tokio::net::TcpListener::from_std(listener).expect("a listening socket");
        let r = relay.clone();
        tokio::spawn(async move {
            let mut cleaned = (r.clock)();
            loop {
                tokio::time::sleep(r.options.sweep).await;
                let now = (r.clock)();
                r.look_in_bucket(now).await;
                {
                    let mut s = r.store.lock().unwrap();
                    s.close(now);
                    r.empty_bucket(&mut s, now);
                }
                if now < cleaned + 600 {
                    continue;
                }
                cleaned = now;
                {
                    let mut s = r.store.lock().unwrap();
                    s.clean(now);
                    s.forget_callers(now);
                    r.empty_bucket(&mut s, now);
                }
                r.guard.lock().unwrap().clean(now);
            }
        });
        loop {
            let Ok((stream, from)) = listener.accept().await else {
                // Out of sockets. Some will be free again soon.
                tokio::time::sleep(Duration::from_millis(50)).await;
                continue;
            };
            let Some(place) = relay.clone().take_place(caller(&from.ip().to_string())) else { continue };
            let _ = stream.set_nodelay(true);
            let (relay, tls) = (relay.clone(), relay.options.tls.clone());
            tokio::spawn(async move {
                let _place = place;
                let asked = Arc::new(AtomicBool::new(false));
                let has_asked = asked.clone();
                let service = service_fn(move |req| {
                    let (relay, asked) = (relay.clone(), asked.clone());
                    async move { Ok::<_, std::convert::Infallible>(relay.answer(req, from.ip().to_string(), &asked).await) }
                });
                let too_late = async {
                    tokio::time::sleep(FIRST).await;
                    if has_asked.load(Ordering::SeqCst) {
                        std::future::pending::<()>().await;
                    }
                };
                let mut http = hyper::server::conn::http1::Builder::new();
                http.timer(TokioTimer::new()).header_read_timeout(PATIENCE).max_buf_size(16 << 10);
                let talk = async {
                    if let Some(tls) = tls {
                        let Ok(stream) = tokio_rustls::TlsAcceptor::from(tls).accept(stream).await else { return };
                        let _ = http.serve_connection(TokioIo::new(stream), service).await;
                    } else {
                        let _ = http.serve_connection(TokioIo::new(stream), service).await;
                    }
                };
                tokio::select! {
                    _ = talk => {}
                    _ = too_late => {}
                }
            });
        }
    });
}

impl<C: Fn() -> u64 + Send + Sync + 'static> Relay<C> {
    /// Counts a connection until the answer is dropped. `None` if there are too many.
    fn take_place(self: Arc<Self>, who: String) -> Option<End<impl FnMut()>> {
        {
            let (all, by) = &mut *self.open.lock().unwrap();
            if *all >= self.options.connections || by.get(&who).is_some_and(|n| *n >= self.options.per_address) {
                return None;
            }
            *all += 1;
            *by.entry(who.clone()).or_default() += 1;
        }
        Some(End(move || {
            let (all, by) = &mut *self.open.lock().unwrap();
            *all -= 1;
            if let Some(n) = by.get_mut(&who) {
                *n -= 1;
                if *n == 0 {
                    by.remove(&who);
                }
            }
        }))
    }

    /// Who is calling, as far as the limits are concerned.
    fn who(&self, req: &Request<Incoming>, from: &str) -> String {
        let Some(h) = &self.options.header else { return caller(from) };
        // Some front doors add to what the caller claimed, so the last one counts.
        let said = req.headers().get_all(h).iter().next_back().and_then(|v| v.to_str().ok()?.rsplit(',').next());
        match said.map(str::trim).filter(|a| a.parse::<IpAddr>().is_ok()) {
            Some(a) => caller(a),
            None => {
                // A host that checks whether this is running asks for / past its own front door.
                let is_checkup = self.options.key.is_none() && req.uri().path() == "/";
                if !is_checkup && !self.warned.swap(true, Ordering::SeqCst) {
                    eprintln!("What stands in front of this server does not say who is calling in {h}, so everyone shares the same limits.");
                }
                caller(from)
            }
        }
    }

    async fn answer(&self, req: Request<Incoming>, from: String, asked: &AtomicBool) -> Response<Full<Bytes>> {
        let now = (self.clock)();
        let who = self.who(&req, &from);
        let is_known = self.inside(req.uri().path()).is_some();
        if is_known {
            asked.store(true, Ordering::SeqCst);
        }
        let (code, body) = if self.options.budget.is_spent(now) {
            tokio::time::sleep(REFUSED_WAIT).await;
            (503, vec![])
        } else {
            self.handle(req, &who, now).await.unwrap_or((400, vec![]))
        };
        self.options.budget.count(body.len());
        let mut r = Response::new(Full::new(Bytes::from(body)));
        *r.status_mut() = hyper::StatusCode::from_u16(code).expect("one of ours");
        if !is_known {
            r.headers_mut().insert("connection", hyper::header::HeaderValue::from_static("close"));
        }
        r
    }

    /// The path after the key. `None` if the key is wrong.
    fn inside<'a>(&self, path: &'a str) -> Option<&'a str> {
        let Some(key) = &self.options.key else { return Some(path) };
        let (said, rest) = path.strip_prefix('/')?.split_at_checked(key.len())?;
        // Takes equally long wherever the first wrong letter is.
        let differs = said.bytes().zip(key.bytes()).fold(0, |d, (a, b)| d | (a ^ b));
        (differs == 0 && (rest.is_empty() || rest.starts_with('/'))).then_some(rest)
    }

    async fn handle(&self, req: Request<Incoming>, who: &str, now: u64) -> Option<(u16, Vec<u8>)> {
        let (method, url) = (req.method().clone(), req.uri().clone());
        let upload = req.headers().get("content-length").and_then(|n| n.to_str().ok()?.parse::<usize>().ok());
        let path = self.inside(url.path());
        let is_file = path.is_some_and(|p| p.starts_with("/f/"));
        let limit = if is_file { MAX_SEALED } else { SIZES[SIZES.len() - 1].max(101 + 16 * MAX_WAIT_NAMES) };
        // Chunked uploads hide their size from the limits.
        if path.is_some() && method == Method::PUT && upload.is_none_or(|n| n > limit) {
            return None;
        }
        if !self.guard.lock().unwrap().allows(who, upload.unwrap_or(0), now) {
            return Some((429, vec![]));
        }
        let Some(path) = path else { return Some((404, vec![])) };
        let read = Limited::new(req.into_body(), limit).collect();
        let body = tokio::time::timeout(PATIENCE, read).await.ok()?.ok()?.to_bytes();
        if let (Some(n), Some(path)) = (&self.options.names, path.strip_prefix("/names")) {
            let (n, method, path, who) = (n.clone(), method.to_string(), path.to_string(), who.to_string());
            // Checking signatures takes a while.
            return tokio::task::spawn_blocking(move || n(&method, &path, &body, &who, now)).await.ok();
        }
        let mut parts = path.trim_start_matches('/').split('/');
        let (kind, name) = (parts.next()?, parts.next().unwrap_or(""));
        if (&method, kind) == (&Method::POST, "w") {
            return self.wait(&body, who).await;
        }
        // The store limits how much room each caller takes.
        let by = self.salt.hash_one(who);
        let mut s = self.store.lock().unwrap();
        let stored = |ok| Some((if ok { 200 } else { 403 }, vec![]));
        match (&method, kind) {
            (_, "") => Some((200, b"Codeword relay. It cannot read what it carries.".to_vec())),
            (&Method::PUT, "m") => {
                let mailbox = unhex(name)?;
                let is_new = !s.knows(&mailbox, &body);
                let ok = s.put_from(Some(by), mailbox, body.to_vec(), now);
                if ok && is_new && url.query() == Some("alert") && let Some(a) = &self.options.apple {
                    for token in s.to_wake(&mailbox, now) {
                        self.options.budget.count(push::COST);
                        let (a, store) = (a.clone(), self.store.clone());
                        tokio::spawn(async move {
                            match a.send(&token, now).await {
                                push::Sent::Yes => {}
                                push::Sent::Gone => drop(store.lock().unwrap().push(&token, &[], now)),
                                push::Sent::Failed(code) => eprintln!("Apple did not take a notice: {code}"),
                            }
                        });
                    }
                }
                stored(ok)
            }
            (&Method::POST, "p") => {
                let (token, names) = store::read_push(&body)?;
                if self.options.apple.is_none() {
                    return Some((404, vec![]));
                }
                stored(names.len() <= MAX_WAIT_NAMES && s.push_from(Some(by), token, names, now))
            }
            (&Method::GET, "m") => Some((200, framed(s.list(&unhex(name)?)))),
            (&Method::POST, "m") if body.len() % 16 == 0 && body.len() <= 16 * MAX_ASK => {
                Some((200, framed(names(&body).iter().flat_map(|m| s.list(m)).collect())))
            }
            (&Method::POST, "r") => {
                s.release(body[..].try_into().ok()?, now);
                Some((200, vec![]))
            }
            (&Method::GET, "r") => Some(s.token(&unhex(name)?).map_or((404, vec![]), |t| (200, t.to_vec()))),
            (&Method::POST, "u") => {
                let (id, size) = (unhex(name)?, u32::from_be_bytes(body.get(..4)?.try_into().ok()?) as usize);
                let &[left] = body.get(4..)? else { return None };
                let Some(b) = &self.options.bucket else { return Some((200, format!("/f/{name}?for={left}").into_bytes())) };
                Some(if s.expect_file(id, size, left, by, now) { (200, b.upload(name, size, now).into_bytes()) } else { (403, vec![]) })
            }
            (&Method::GET, "l") => Some(match (s.is_in_bucket(&unhex(name)?), &self.options.bucket) {
                (Some(true), Some(b)) => (200, b.download(name, now).into_bytes()),
                (Some(false), _) => (200, format!("/f/{name}").into_bytes()),
                _ => (404, vec![]),
            }),
            (&Method::PUT, "f") => {
                let left = url.query().and_then(|q| q.strip_prefix("for=")).map_or(Some(0), |n| n.parse().ok())?;
                // Said twice if the first answer got lost.
                let id = unhex(name)?;
                stored(s.is_in_bucket(&id) == Some(false) || s.put_file_from(Some(by), id, body.to_vec(), left, now))
            }
            (&Method::GET, "f") => Some(s.file(&unhex(name)?).map_or((404, vec![]), |d| (200, d))),
            (&Method::POST, "d") if body.len() % 16 == 0 => {
                for id in names(&body) {
                    s.done(&id, now);
                }
                self.empty_bucket(&mut s, now);
                Some((200, vec![]))
            }
            _ => None,
        }
    }

    /// Gives up files that were promised and never uploaded.
    async fn look_in_bucket(self: &Arc<Self>, now: u64) {
        let ids = self.store.lock().unwrap().to_look(now, LOOKS);
        if ids.is_empty() || self.options.bucket.is_none() {
            return;
        }
        let (r, names) = (self.clone(), ids.iter().map(|i| hex(i)).collect::<Vec<_>>());
        let look = move || r.options.bucket.as_ref().map(|b| b.look(&names, now)).unwrap_or_default();
        let Ok(found) = tokio::task::spawn_blocking(look).await else { return };
        let mut s = self.store.lock().unwrap();
        for (id, f) in ids.iter().zip(found) {
            s.looked(id, f, now);
        }
        self.empty_bucket(&mut s, now);
    }

    fn empty_bucket(&self, s: &mut Store, now: u64) {
        for id in s.take_gone() {
            if let Some(b) = &self.options.bucket {
                b.delete(&hex(&id), now);
            }
        }
    }

    async fn wait(&self, body: &[u8], who: &str) -> Option<(u16, Vec<u8>)> {
        let (phone, rest) = body.split_first_chunk::<8>()?;
        let (since, rest) = rest.split_first_chunk::<8>()?;
        let (count, rest) = rest.split_first_chunk::<2>()?;
        let (since, count) = (u64::from_be_bytes(*since), u16::from_be_bytes(*count) as usize);
        if rest.len() % 16 != 0 || count > rest.len() / 16 {
            return None;
        }
        let all = names(rest);
        let (mailboxes, ids) = all.split_at(count);
        {
            let mut w = self.waits.lock().unwrap();
            let n = w.entry(who.into()).or_default();
            if *n >= WAITS_PER_ADDRESS {
                return Some((429, vec![]));
            }
            *n += 1;
        }
        let (wait, bell) = {
            let mut s = self.store.lock().unwrap();
            s.wait(*phone, all)
        };
        // Also runs when the phone hangs up.
        let _end = End(|| {
            self.store.lock().unwrap().stop_waiting(*phone, wait, all);
            let mut w = self.waits.lock().unwrap();
            if let Some(n) = w.get_mut(who) {
                *n -= 1;
                if *n == 0 {
                    w.remove(who);
                }
            }
        });
        let look = || self.store.lock().unwrap().news(since, mailboxes, ids);
        let news = match look() {
            Some(n) => Some(n),
            None => {
                let _ = tokio::time::timeout(self.options.hold, bell.notified()).await;
                look()
            }
        };
        Some((200, news.unwrap_or_else(|| since.to_be_bytes().to_vec())))
    }
}

struct End<F: FnMut()>(F);

impl<F: FnMut()> Drop for End<F> {
    fn drop(&mut self) {
        (self.0)();
    }
}

fn names(b: &[u8]) -> &[Name] {
    b.as_chunks().0
}

/// What does not fit comes next time, because phones release what they have read.
fn framed(packets: Vec<&[u8]>) -> Vec<u8> {
    let mut out = vec![];
    for p in packets {
        if out.len() + p.len() + 2 > MAX_ANSWER {
            break;
        }
        out.extend((p.len() as u16).to_be_bytes());
        out.extend(p);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_block_of_addresses_is_one_caller() {
        assert_eq!(caller("2001:db8:1:2::1"), caller("2001:DB8:1:2:ffff:1:2:3"));
        assert_ne!(caller("2001:db8:1:2::1"), caller("2001:db8:1:3::1"));
        assert_eq!(caller("::ffff:1.2.3.4"), caller(" 1.2.3.4"));
        assert_ne!(caller("1.2.3.4"), caller("1.2.3.5"));
        assert_eq!(caller(&"é".repeat(99)).chars().count(), 64);
    }

    #[test]
    fn a_flood_is_slowed_and_others_are_not() {
        let mut g = Guard::new(BURST, PER_SECOND);
        let passed = (0..5000).filter(|_| g.allows("a", 0, 100)).count();
        assert_eq!(passed, BURST as usize);
        assert!(g.allows("b", 0, 100));
        assert!(g.allows("a", 0, 101), "a second later there is room again");
    }

    #[test]
    fn a_wait_ends_when_something_comes_and_when_the_phone_hangs_up() {
        use std::io::{Read, Write};
        let server = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = server.local_addr().unwrap();
        let store: Arc<Mutex<Store>> = Arc::default();
        let s = store.clone();
        std::thread::spawn(move || serve(server, s, || 1_800_000_000, Options::default()));
        let ask = |phone: u8| {
            let mut c = std::net::TcpStream::connect(url).unwrap();
            let body = [&[phone; 8][..], &[0; 8], &[0, 1], &[7; 16]].concat();
            c.write_all(&[format!("POST /w HTTP/1.1\r\nhost: x\r\nconnection: close\r\ncontent-length: {}\r\n\r\n", body.len()).as_bytes(), &body].concat()).unwrap();
            c
        };
        let until = |n| {
            let from = std::time::Instant::now();
            while store.lock().unwrap().waiting() != n {
                assert!(from.elapsed() < Duration::from_secs(5), "{} wait", store.lock().unwrap().waiting());
                std::thread::sleep(Duration::from_millis(5));
            }
        };
        let (mut a, b) = (ask(1), ask(2));
        until(2);
        drop(b);
        until(1);
        let mut raw = vec![mesh_core::packet::VERSION, 0];
        raw.extend((1_800_000_000u32 / 3600 + 70).to_be_bytes());
        raw.resize(192, 3);
        assert!(store.lock().unwrap().put([7; 16], raw.clone(), 1_800_000_000));
        let mut got = vec![];
        a.read_to_end(&mut got).unwrap();
        assert!(got.ends_with(&raw));
        until(0);
    }

    fn start(options: Options) -> std::net::SocketAddr {
        let server = TcpListener::bind("127.0.0.1:0").unwrap();
        let at = server.local_addr().unwrap();
        std::thread::spawn(move || serve(server, Default::default(), || 1_800_000_000, options));
        at
    }

    /// Sends this and gives back everything until the server hangs up.
    fn say(to: std::net::SocketAddr, from: &str, what: &str) -> String {
        use std::io::{Read, Write};
        let s = open(to, from);
        (&s).write_all(what.as_bytes()).unwrap();
        let mut out = vec![];
        // A server that hangs up early may also reset.
        let _ = (&s).read_to_end(&mut out);
        String::from_utf8_lossy(&out).into_owned()
    }

    fn open(to: std::net::SocketAddr, from: &str) -> std::net::TcpStream {
        let run = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        let s = run.block_on(async {
            let s = tokio::net::TcpSocket::new_v4().unwrap();
            s.bind(format!("{from}:0").parse().unwrap()).unwrap();
            s.connect(to).await.unwrap().into_std().unwrap()
        });
        s.set_nonblocking(false).unwrap();
        s.set_read_timeout(Some(Duration::from_secs(40))).unwrap();
        s
    }

    const GET: &str = "GET / HTTP/1.1\r\nhost: x\r\nconnection: close\r\n\r\n";

    /// Until a place is free again.
    fn until_answered(to: std::net::SocketAddr) {
        let from = std::time::Instant::now();
        while !say(to, "127.0.0.1", GET).starts_with("HTTP/1.1 200") {
            assert!(from.elapsed() < Duration::from_secs(5));
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    // Only Linux has more than one address for itself from the start.
    #[test]
    #[cfg(target_os = "linux")]
    fn one_address_cannot_take_every_place() {
        let to = start(Options { per_address: 5, ..Default::default() });
        let held: Vec<_> = (0..5).map(|_| open(to, "127.0.0.1")).collect();
        assert_eq!(say(to, "127.0.0.1", GET), "", "a sixth is turned away");
        assert!(say(to, "127.0.0.2", GET).starts_with("HTTP/1.1 200"), "others are not");
        drop(held);
        until_answered(to);
    }

    #[test]
    fn there_are_only_so_many_places() {
        let to = start(Options { connections: 5, ..Default::default() });
        let held: Vec<_> = (0..5).map(|_| open(to, "127.0.0.1")).collect();
        assert_eq!(say(to, "127.0.0.1", GET), "");
        drop(held);
        until_answered(to);
    }

    #[test]
    fn strangers_cannot_keep_a_connection() {
        let key = "0123456789abcdef0123456789abcdef";
        let to = start(Options { key: Some(key.into()), ..Default::default() });
        let from = std::time::Instant::now();
        for path in ["/", "/m/00", &format!("/{key}0")] {
            for method in ["GET", "PUT", "POST"] {
                let said = say(to, "127.0.0.1", &format!("{method} {path} HTTP/1.1\r\nhost: x\r\ncontent-length: 9999999\r\n\r\n"));
                assert!(said.starts_with("HTTP/1.1 404"), "{method} {path}: {said}");
            }
        }
        assert!(from.elapsed() < Duration::from_secs(5), "hung up at once");
        // Says nothing, or never finishes.
        let slow: Vec<_> = ["", "GET / HT"].map(|s| std::thread::spawn(move || say(to, "127.0.0.1", s))).into();
        // Someone with the key keeps it between two questions.
        let friend = open(to, "127.0.0.1");
        let ask = || {
            use std::io::{Read, Write};
            (&friend).write_all(format!("GET /{key}/ HTTP/1.1\r\nhost: x\r\n\r\n").as_bytes()).unwrap();
            let mut b = [0; 400];
            let n = (&friend).read(&mut b).unwrap();
            assert!(b[..n].starts_with(b"HTTP/1.1 200"));
        };
        ask();
        for s in slow {
            assert!(!s.join().unwrap().contains("200"));
        }
        let took = from.elapsed();
        assert!(took >= FIRST && took < FIRST + Duration::from_secs(8), "{took:?}");
        std::thread::sleep(Duration::from_secs(2));
        ask();
    }

    #[test]
    fn only_a_real_address_from_the_front_door_counts() {
        let to = start(Options { header: Some("x-forwarded-for".into()), ..Default::default() });
        // Each of these makes one caller use up its limit, and the next line asks as another.
        let used_up = |header: &str| {
            (0..BURST as usize + 500).any(|_| say(to, "127.0.0.1", &GET.replace("connection", &format!("{header}connection"))).starts_with("HTTP/1.1 429"))
        };
        assert!(used_up(""), "without the header all are one caller");
        let code = |header: &str| say(to, "127.0.0.1", &GET.replace("connection", &format!("{header}connection")))[9..12].to_string();
        assert_eq!(code("x-forwarded-for: someone\r\n"), "429", "no address, so the same caller");
        assert_eq!(code("x-forwarded-for: 1.2.3.4, someone\r\n"), "429");
        assert_eq!(code("x-forwarded-for: 1.2.3.4\r\n"), "200");
        assert_eq!(code("x-forwarded-for: 9.9.9.9\r\nx-forwarded-for: 1.2.3.4\r\n"), "200");
    }

    #[test]
    fn traffic_stops_for_the_day_when_it_is_used_up() {
        let server = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = server.local_addr().unwrap();
        let clock = Arc::new(AtomicU64::new(86400 * 20_000));
        let c = clock.clone();
        std::thread::spawn(move || serve(server, Default::default(), move || c.load(Ordering::SeqCst), Options { budget: Budget::new(1000), ..Default::default() }));
        let get = || {
            use std::io::{Read, Write};
            let mut s = std::net::TcpStream::connect(url).unwrap();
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
        let passed = (0..100).filter(|_| g.allows("a", MAX_SEALED, 100)).count();
        assert_eq!(passed, BYTES_PER_ADDRESS / MAX_SEALED);
        assert!(g.allows("a", MAX_SEALED, 3700), "an hour later it can again");
        g.clean(9000);
        assert!(g.callers.is_empty(), "addresses are forgotten");
    }
}
