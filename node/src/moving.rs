//! Moves the whole account to another phone: keys, chats, files and settings.
//!
//! The two phones look at each other's screens, so nobody can be in between.
//! The new phone shows an X25519 key. The old one, after its PIN, shows its
//! own and 32 random bytes that never go over any network. Both go into the
//! key for everything that follows, which passes through the relay in sealed
//! pieces. Reading it would take the relay's copy, a picture of the old
//! phone's screen and breaking X25519.
//!
//! Two phones must never use the same keys, so the account is handed over in
//! this order:
//!
//! 1. The old phone stops chatting, and sends everything. The account itself
//!    is locked once more, with a key that it holds back.
//! 2. The new phone stores it all and says so.
//! 3. The old phone writes down that it has given the account away, which
//!    cannot be undone, and only then sends that last key.
//! 4. The new phone opens the account, stores it and says so.
//! 5. The old phone erases itself.
//!
//! Until step 3 either one can stop, and the old phone goes on as before.
//! From then on each phone repeats its last word until the other has answered,
//! also after a restart, because the relay may lose things or be too slow. The
//! old phone cannot answer after step 5, so the new one repeats "done" for a month.

use crate::{Action, Job, Node, Opened, State, hex, lock, net, seal, unlock};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD as B64};
use mesh_core::Engine;
use mesh_core::attachment::{Attachment, BlobId, PIECE};
use mesh_core::crypto::{Key, mac};
use mesh_core::vault::Vault;
use rand::{RngCore, rngs::OsRng};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::VecDeque;
use vodozemac::{Curve25519PublicKey, Curve25519SecretKey};

const NEW: &str = "move1:";
const OLD: &str = "move2:";
/// How much goes into one piece, and how many may wait at the relay.
const PART: usize = 2 << 20;
const WINDOW: u32 = 8;
const AT_ONCE: usize = 3;
/// How long the old phone waits for the new one to scan it.
const OFFER_SECS: u64 = 600;
/// The phone answers every request. If not, it could not store what came before.
const STUCK_SECS: u64 = 150;
/// How soon the last word is said again, and how rarely in the end.
const AGAIN_SECS: u64 = 60;
const AGAIN_MAX: u64 = 3600;
/// How long the new phone keeps telling the old one.
const TELL_SECS: u64 = 30 * 86400;

#[derive(Debug, Serialize, Deserialize)]
enum Msg {
    Hello,
    Start { bytes: u64, inbox: Vec<u8> },
    /// A file, in parts. Sealed again for the disk of the new phone.
    File { number: u64, is_last: bool, data: Vec<u8> },
    Account { data: Vec<u8> },
    End,
    /// So many pieces have arrived.
    Got(u32),
    All,
    Go(Key),
    Done,
}

/// Everything but the files.
#[derive(Serialize, Deserialize)]
struct Moved {
    state: State,
    opened: Opened,
    pin: String,
    uploads: Vec<(BlobId, Vec<u8>)>,
}

#[derive(Clone, Serialize, Deserialize)]
pub(crate) struct Channel {
    relay: String,
    tor: bool,
    key: Key,
    is_old: bool,
    sent: u32,
    got: u32,
}

impl Channel {
    fn new(relay: &str, tor: bool, is_old: bool, shared: &[u8], secret: &[u8], new: &[u8], old: &[u8]) -> Self {
        let key = mac(&[shared, secret].concat(), &[b"codeword move 1", new, old]);
        Self { relay: relay.into(), tor, key, is_old, sent: 0, got: 0 }
    }

    /// Each piece has its own key, and the relay cannot tell which belong together.
    fn file(&self, from_old: bool, n: u32, size: usize) -> Attachment {
        let key = mac(&self.key, &[if from_old { b"old" } else { b"new" }, &n.to_be_bytes()]);
        Attachment { key, name: String::new(), mime: String::new(), size: size as u32 }
    }
}

/// What has to outlive a restart.
#[derive(Serialize, Deserialize)]
pub(crate) enum Kept {
    /// The old phone, once it gave the account away.
    Gave { channel: Channel, go: Key, is_sent: bool },
    /// The new phone, with everything but the last key.
    Has { channel: Channel, account: Vec<u8> },
    /// The new phone, which has not told the old one yet.
    Took { channel: Channel },
    /// It has, but the old one may not have heard.
    Telling { channel: Channel, until: u64 },
}

enum Step {
    /// The new phone shows its key.
    Shows(Curve25519SecretKey),
    /// The old phone shows its own.
    Offers { until: u64 },
    /// The new phone takes what comes.
    Takes { inbox: Vec<u8>, part: Vec<u8>, account: Vec<u8> },
    /// The old phone reads its files and sends them.
    Gives { go: Key, began: bool, ended: bool },
    /// See `state.moving`.
    Last,
}

struct Piece {
    n: u32,
    sealed: Vec<u8>,
    id: BlobId,
    /// Of its files, for showing how far it is.
    bytes: u64,
    asked: Option<u64>,
    not_before: u64,
}

pub(crate) struct Mover {
    step: Step,
    channel: Option<Channel>,
    /// Made up each time, so that late answers to an earlier try are ignored.
    session: u64,
    out: VecDeque<Piece>,
    /// Not yet enough for a piece.
    next: (Vec<Msg>, usize),
    /// How many pieces the other phone has.
    there: u32,
    reading: Option<u64>,
    read_at: u64,
    /// Set until what was just read is on the disk. Nothing is said before that.
    storing: bool,
    done: u64,
    total: u64,
    /// The last word, once it was sent, and when to say it again.
    last: Option<Piece>,
    repeats: bool,
    again_at: u64,
    gap: u64,
}

pub(crate) enum MoveJob {
    Ask(u32),
    Put(u32),
    Look,
    Fetch,
    Gone,
}

impl Mover {
    fn new(step: Step, channel: Option<Channel>) -> Self {
        let (out, next) = (VecDeque::new(), (vec![], 0));
        Self { step, channel, session: OsRng.next_u64(), out, next, there: 0, reading: None, read_at: 0, storing: false, done: 0, total: 0, last: None, repeats: false, again_at: 0, gap: AGAIN_SECS }
    }

    /// Picks up after a restart.
    pub(crate) fn resume(kept: &Kept) -> Self {
        let (channel, again) = match kept {
            Kept::Gave { channel, go, .. } => (channel, Msg::Go(*go)),
            Kept::Has { channel, .. } => (channel, Msg::All),
            Kept::Took { channel } | Kept::Telling { channel, .. } => (channel, Msg::Done),
        };
        let mut m = Self::new(Step::Last, Some(channel.clone()));
        // The same words under the same number are the same piece.
        m.channel.as_mut().expect("just set").sent -= 1;
        m.say(again);
        m
    }

    fn say(&mut self, m: Msg) {
        self.add(m, 0);
        self.flush();
    }

    fn add(&mut self, m: Msg, bytes: usize) {
        self.next.0.push(m);
        self.next.1 += bytes;
        if self.next.1 >= PART {
            self.flush();
        }
    }

    fn flush(&mut self) {
        let (msgs, bytes) = std::mem::take(&mut self.next);
        let Some(c) = self.channel.as_mut().filter(|_| !msgs.is_empty()) else { return };
        let plain = postcard::to_stdvec(&msgs).expect("serializable");
        let file = c.file(c.is_old, c.sent, plain.len());
        self.out.push_back(Piece { n: c.sent, sealed: file.seal(&plain), id: file.id(), bytes: bytes as u64, asked: None, not_before: 0 });
        c.sent += 1;
    }

    /// Pieces can arrive out of order. Only the newest is the last word.
    fn keep_last(&mut self, p: Piece, now: u64) {
        if self.last.as_ref().is_none_or(|l| l.n < p.n) {
            self.last = Some(Piece { bytes: 0, ..p });
        }
        if self.out.is_empty() {
            self.again_at = now + self.gap;
            self.gap = (self.gap * 2).min(AGAIN_MAX);
        }
    }

    fn is_stuck(&self, now: u64) -> bool {
        self.out.iter().filter_map(|p| p.asked).chain(self.reading).any(|at| now > at + STUCK_SECS)
    }
}

fn read_card<const N: usize>(card: &str, kind: &str) -> Option<([u8; N], Vec<u8>)> {
    let raw = B64.decode(card.trim().strip_prefix(kind)?).ok()?;
    let (head, rest) = raw.split_first_chunk::<N>()?;
    Some((*head, rest.to_vec()))
}

fn random() -> Key {
    let mut k = Key::default();
    OsRng.fill_bytes(&mut k);
    k
}

fn told(what: &str) -> Action {
    Action::Event(json!({"id": 0, "type": "move", "what": what}))
}

impl Node {
    /// Whether the account has to stay as it is: it is being copied, or it is
    /// no longer this phone's, or this new phone has none yet.
    pub(crate) fn is_still(&self) -> bool {
        let Some(m) = &self.mover else { return false };
        match m.step {
            Step::Offers { .. } => false,
            Step::Last => !self.has_taken(),
            _ => true,
        }
    }

    /// Whether the last save may have failed, so that the next needs all of it.
    pub(crate) fn is_storing(&self) -> bool {
        self.mover.as_ref().is_some_and(|m| m.storing)
    }

    /// Whether this is the new phone, and only the old one is not done yet.
    fn has_taken(&self) -> bool {
        matches!(self.state.moving, Some(Kept::Took { .. } | Kept::Telling { .. }))
    }

    fn gave(&self) -> bool {
        matches!(self.state.moving, Some(Kept::Gave { .. }))
    }

    /// Drops everything that could still change the account.
    fn hold_still(&mut self) -> Vec<Action> {
        let links: Vec<u64> = std::mem::take(&mut self.lines).into_keys().collect();
        for l in &links {
            self.engine.link_down(*l);
        }
        self.requests.clear();
        self.wait.give_up();
        links.into_iter().map(|link| Action::Close { link }).collect()
    }

    pub(crate) fn move_status(&self, now: u64) -> Value {
        let Some(m) = &self.mover else { return Value::Null };
        let (role, step) = match &m.step {
            Step::Shows(_) => ("new", "shows"),
            Step::Offers { .. } => ("old", "shows"),
            Step::Takes { .. } => ("new", "moving"),
            Step::Gives { began: false, .. } => ("old", "ready"),
            Step::Gives { .. } => ("old", "moving"),
            Step::Last => match self.state.moving {
                Some(Kept::Gave { is_sent: true, .. }) => ("old", "sent"),
                Some(Kept::Gave { .. }) => ("old", "last"),
                Some(Kept::Has { .. }) => ("new", "last"),
                // Nothing left for the person to see.
                _ => return Value::Null,
            },
        };
        // Saying it again is no progress.
        let waiting: usize = if m.repeats { 0 } else { m.out.iter().map(|p| p.sealed.len()).sum() };
        json!({"role": role, "step": step, "done": m.done, "total": m.total, "waiting": waiting, "stuck": m.is_stuck(now)})
    }

    /// Commands for moving. The PIN was checked already for `move_out`.
    pub(crate) fn move_command(&mut self, cmd: &str, c: &Value, file: &[u8], now: u64) -> Option<(Result<Value, String>, Vec<Action>)> {
        if !cmd.starts_with("move_") {
            return None;
        }
        let card = c["card"].as_str().unwrap_or_default();
        let mut actions = vec![];
        let r = match cmd {
            "move_status" => Ok(json!({})),
            "move_in" => self.show_new(),
            "move_scan" => self.scan_old(card),
            "move_out" => self.show_old(card, now),
            "move_begin" => self.begin(c["bytes"].as_u64().unwrap_or_default()),
            "move_file" => self.add_file(c["number"].as_u64().unwrap_or_default(), file),
            "move_finish" => self.finish_giving(),
            "move_cancel" => self.cancel(),
            _ => Err("UnknownCommand".into()),
        };
        if self.online {
            actions.extend(self.move_on(now));
        }
        let r = r.map(|mut v| {
            v["moving"] = self.move_status(now);
            v
        });
        Some((r, actions))
    }

    fn show_new(&mut self) -> Result<Value, String> {
        if self.engine.contacts().next().is_some() || self.state.has_pin || self.state.moving.is_some() {
            return Err("NotNew".into());
        }
        let secret = Curve25519SecretKey::new();
        let card = format!("{NEW}{}", B64.encode(Curve25519PublicKey::from(&secret).as_bytes()));
        self.mover = Some(Mover::new(Step::Shows(secret), None));
        Ok(json!({"card": card}))
    }

    fn scan_old(&mut self, card: &str) -> Result<Value, String> {
        let Some(Mover { step: Step::Shows(secret), .. }) = &self.mover else { return Err("NotMoving".into()) };
        let (head, rest) = read_card::<65>(card, OLD).ok_or("BadCard")?;
        let relay = String::from_utf8(rest).ok().filter(|r| r.starts_with("https://") || r.starts_with("http://")).ok_or("BadCard")?;
        let old: [u8; 32] = head[..32].try_into().expect("32 bytes");
        let shared = secret.diffie_hellman(&Curve25519PublicKey::from_bytes(old)).ok_or("BadCard")?;
        let new = Curve25519PublicKey::from(secret).to_bytes();
        let channel = Channel::new(&relay, head[64] != 0, false, shared.as_bytes(), &head[32..64], &new, &old);
        let mut m = Mover::new(Step::Takes { inbox: vec![], part: vec![], account: vec![] }, Some(channel));
        m.say(Msg::Hello);
        self.mover = Some(m);
        Ok(json!({}))
    }

    fn show_old(&mut self, card: &str, now: u64) -> Result<Value, String> {
        if self.is_still() || self.state.moving.is_some() && !self.has_taken() {
            return Err("Moving".into());
        }
        let relay = self.state.relay.clone().ok_or("NoRelay")?;
        let (new, _) = read_card::<32>(card, NEW).filter(|(_, rest)| rest.is_empty()).ok_or("BadCard")?;
        let secret = Curve25519SecretKey::new();
        let shared = secret.diffie_hellman(&Curve25519PublicKey::from_bytes(new)).ok_or("BadCard")?;
        let (old, seen) = (Curve25519PublicKey::from(&secret).to_bytes(), random());
        let channel = Channel::new(&relay, self.state.tor, true, shared.as_bytes(), &seen, &new, &old);
        self.mover = Some(Mover::new(Step::Offers { until: now + OFFER_SECS }, Some(channel)));
        Ok(json!({"card": format!("{OLD}{}", B64.encode([&old[..], &seen, &[self.state.tor.into()], relay.as_bytes()].concat()))}))
    }

    fn begin(&mut self, bytes: u64) -> Result<Value, String> {
        // Files of messages that the screens have not seen yet.
        let key = self.inbox_key().ok_or("Locked")?;
        let stored = |s: &Vec<u8>| serde_json::from_slice::<Value>(&seal::open(key, s)?).ok()?["stored"].as_u64();
        let also: Vec<u64> = self.state.inbox.iter().filter_map(|(_, s)| stored(s)).collect();
        let inbox = self.state.inbox_public.clone();
        let Some(m) = &mut self.mover else { return Err("NotMoving".into()) };
        let Step::Gives { began, .. } = &mut m.step else { return Err("NotMoving".into()) };
        if !std::mem::replace(began, true) {
            m.total = bytes;
            m.say(Msg::Start { bytes, inbox });
        }
        Ok(json!({"also": also}))
    }

    fn add_file(&mut self, number: u64, data: &[u8]) -> Result<Value, String> {
        let Some(m) = &mut self.mover else { return Err("NotMoving".into()) };
        if !matches!(m.step, Step::Gives { began: true, ended: false, .. }) {
            return Err("NotMoving".into());
        }
        let parts = data.len().div_ceil(PART).max(1);
        for i in 0..parts {
            let part = &data[i * PART..data.len().min((i + 1) * PART)];
            m.add(Msg::File { number, is_last: i + 1 == parts, data: part.to_vec() }, part.len());
        }
        Ok(json!({}))
    }

    /// The account goes last, so that it is exactly as the old phone left it.
    fn finish_giving(&mut self) -> Result<Value, String> {
        let Some(Mover { step: Step::Gives { go, began: true, ended: false }, .. }) = &self.mover else { return Err("NotMoving".into()) };
        let go = *go;
        let (pin, opened) = self.unlocked.clone().filter(|(_, o)| !o.decoy).ok_or("Locked")?;
        // By way of bytes, because the keys in it cannot be copied otherwise.
        self.state.engine = self.engine.export(&go);
        std::mem::swap(&mut self.state.names, &mut self.names);
        let plain = postcard::to_stdvec(&self.state).expect("serializable");
        std::mem::swap(&mut self.state.names, &mut self.names);
        self.state.engine.clear();
        let state = postcard::from_bytes(&plain).map_err(|_| "Damaged")?;
        let uploads = self.engine.uploads().map(|(id, d)| (*id, d.clone())).collect();
        let account = lock(&go, &Moved { state, opened, pin, uploads });
        let m = self.mover.as_mut().expect("checked above");
        for part in account.chunks(PART) {
            m.add(Msg::Account { data: part.to_vec() }, 0);
            m.flush();
        }
        m.say(Msg::End);
        m.step = Step::Gives { go, began: true, ended: true };
        Ok(json!({}))
    }

    /// Only as long as the old phone still has the account for itself.
    fn cancel(&mut self) -> Result<Value, String> {
        if matches!(self.mover, Some(Mover { step: Step::Last, .. })) {
            return Err("TooLate".into());
        }
        self.drop_offer();
        self.requests.retain(|_, j| !matches!(j, Job::Move(..)));
        Ok(json!({}))
    }

    /// A phone that came here in an earlier move goes back to telling the one before.
    fn drop_offer(&mut self) {
        self.mover = self.state.moving.as_ref().map(Mover::resume);
    }

    fn ask_mover(&mut self, method: &'static str, url: String, body: Vec<u8>, job: MoveJob) -> Option<Action> {
        let m = self.mover.as_ref()?;
        let (c, id) = (m.channel.as_ref()?, self.next_request);
        self.next_request += 1;
        self.requests.insert(id, Job::Move(m.session, job));
        // The relay says where a file is: in its bucket, or with itself.
        let url = if url.starts_with('/') { format!("{}{url}", c.relay) } else { url };
        Some(Action::Http { id, method, url, body, tor: c.tor })
    }

    /// Asks for whatever is next. Call it often.
    pub(crate) fn move_on(&mut self, now: u64) -> Vec<Action> {
        let Some(m) = &mut self.mover else { return vec![] };
        if matches!(m.step, Step::Offers { until } if now > until) {
            self.drop_offer();
            return vec![];
        }
        let is_last = matches!(m.step, Step::Last);
        if is_last && matches!(self.state.moving, Some(Kept::Telling { until, .. }) if now > until) {
            (self.mover, self.state.moving) = (None, None);
            return self.save(now);
        }
        if is_last && m.out.is_empty() && now >= m.again_at && let Some(p) = m.last.take() {
            m.out.push_back(Piece { asked: None, not_before: 0, ..p });
            m.repeats = true;
        }
        let Some(c) = m.channel.as_ref().filter(|_| !m.storing) else { return vec![] };
        let mut asks = vec![];
        let busy = m.out.iter().filter(|p| p.asked.is_some()).count();
        // The last word must not wait for anything.
        let last = if is_last { u32::MAX } else { m.there.saturating_add(WINDOW) };
        let can = |p: &&mut Piece| p.asked.is_none() && now >= p.not_before && p.n < last;
        for p in m.out.iter_mut().filter(can).take(AT_ONCE.saturating_sub(busy)) {
            p.asked = Some(now);
            let body = [&(p.sealed.len() as u32).to_be_bytes()[..], &[1]].concat();
            asks.push(("POST", format!("/u/{}", hex(&p.id)), body, MoveJob::Ask(p.n)));
        }
        // After its last word, the new phone expects no more.
        let listens = !(is_last && matches!(self.state.moving, Some(Kept::Took { .. } | Kept::Telling { .. })));
        if listens && m.reading.is_none() && now >= m.read_at {
            m.reading = Some(now);
            asks.push(("GET", format!("/l/{}", hex(&c.file(!c.is_old, c.got, PIECE).id())), vec![], MoveJob::Look));
        }
        asks.into_iter().filter_map(|(method, url, body, job)| self.ask_mover(method, url, body, job)).collect()
    }

    pub(crate) fn on_moving(&mut self, session: u64, job: MoveJob, body: Option<&[u8]>, now: u64) -> Vec<Action> {
        let Some(m) = self.mover.as_mut().filter(|m| m.session == session) else { return vec![] };
        let place = |b: &[u8]| String::from_utf8(b.to_vec()).ok().filter(|u| u.starts_with('/') || u.starts_with("https://"));
        let mut actions = vec![];
        match job {
            MoveJob::Ask(n) | MoveJob::Put(n) => {
                let Some(i) = m.out.iter().position(|p| p.n == n) else { return vec![] };
                match (job, body) {
                    (MoveJob::Ask(_), Some(b)) if place(b).is_some() => {
                        m.out[i].asked = Some(now);
                        let (url, data) = (place(b).expect("checked"), m.out[i].sealed.clone());
                        return self.ask_mover("PUT", url, data, MoveJob::Put(n)).into_iter().collect();
                    }
                    (MoveJob::Put(_), Some(_)) => {
                        let p = m.out.remove(i).expect("found");
                        m.done += p.bytes;
                        if matches!(m.step, Step::Last) {
                            m.keep_last(p, now);
                        }
                        actions.extend(self.on_sent(now));
                    }
                    _ => (m.out[i].asked, m.out[i].not_before) = (None, now + 3),
                }
            }
            MoveJob::Look => match body.and_then(place) {
                Some(url) => {
                    m.reading = Some(now);
                    return self.ask_mover("GET", url, vec![], MoveJob::Fetch).into_iter().collect();
                }
                None => (m.reading, m.read_at) = (None, now + 1),
            },
            MoveJob::Fetch => {
                let c = m.channel.as_mut().expect("it asked");
                let file = c.file(!c.is_old, c.got, body.map_or(0, |b| b.len() / (PIECE + 16) * PIECE));
                let msgs = body.and_then(|b| file.open(b)).and_then(|d| Some(postcard::take_from_bytes::<Vec<Msg>>(&d).ok()?.0));
                let Some(msgs) = msgs else {
                    // Not there yet, or not from the other phone.
                    (m.reading, m.read_at) = (None, now + 2);
                    return vec![];
                };
                c.got += 1;
                m.reading = Some(now);
                let gone = (c.relay.clone(), file.id());
                for msg in msgs {
                    actions.extend(self.hear(msg, now));
                }
                // After everything is stored. The last word stays at the relay until
                // it runs out, or a phone that dies before its wipe would never hear it.
                if !actions.contains(&Action::Wipe) {
                    if let Some(m) = &mut self.mover {
                        m.storing = true;
                    }
                    actions.extend(self.ask_mover("POST", format!("{}/d", gone.0), gone.1.to_vec(), MoveJob::Gone));
                }
                return actions;
            }
            // The phone does things in order, and stops if it cannot store something.
            MoveJob::Gone => (m.reading, m.read_at, m.storing) = (None, 0, false),
        }
        actions.extend(self.move_on(now));
        actions
    }

    /// A piece is at the relay.
    fn on_sent(&mut self, now: u64) -> Vec<Action> {
        if !matches!(&self.mover, Some(Mover { step: Step::Last, out, .. }) if out.is_empty()) {
            return vec![];
        }
        match &mut self.state.moving {
            Some(Kept::Gave { is_sent, .. }) if !*is_sent => *is_sent = true,
            Some(Kept::Took { channel }) => self.state.moving = Some(Kept::Telling { channel: channel.clone(), until: now + TELL_SECS }),
            _ => return vec![],
        }
        self.save(now)
    }

    /// What the other phone said. Whatever does not fit the moment is ignored.
    fn hear(&mut self, msg: Msg, now: u64) -> Vec<Action> {
        let gave = self.gave();
        let Some(m) = &mut self.mover else { return vec![] };
        let Some(c) = &m.channel else { return vec![] };
        let got = c.got;
        match (&mut m.step, msg) {
            (Step::Offers { .. }, Msg::Hello) => {
                m.step = Step::Gives { go: random(), began: false, ended: false };
                let keep: Vec<_> = std::mem::take(&mut self.requests).into_iter().filter(|(_, j)| matches!(j, Job::Move(..))).collect();
                let actions = self.hold_still();
                self.requests.extend(keep);
                return actions;
            }
            (Step::Gives { .. }, Msg::Got(n)) => m.there = m.there.max(n),
            (Step::Gives { go, ended: true, .. }, Msg::All) => {
                let go = *go;
                m.step = Step::Last;
                m.say(Msg::Go(go));
                let channel = m.channel.clone().expect("it spoke");
                self.state.moving = Some(Kept::Gave { channel, go, is_sent: false });
                // From here on there is no way back. The last key leaves only
                // once this is on the disk.
                return self.save(now);
            }
            (Step::Last, Msg::Done) if gave => {
                let mut out: Vec<Action> = self.stop_waking(now).into_iter().collect();
                out.extend([Action::Wipe, told("gone")]);
                return out;
            }
            (Step::Takes { inbox, .. }, Msg::Start { bytes, inbox: to }) => {
                *inbox = to;
                m.total = bytes;
            }
            (Step::Takes { inbox, part, .. }, Msg::File { number, is_last, data }) => {
                m.done += data.len() as u64;
                part.extend(data);
                if is_last {
                    let sealed = seal::seal(inbox, &std::mem::take(part));
                    self.tell_got(got);
                    return sealed.map(|sealed| Action::SaveFile { file: number, sealed }).into_iter().collect();
                }
                self.tell_got(got);
            }
            (Step::Takes { account, .. }, Msg::Account { data }) => {
                account.extend(data);
                self.tell_got(got);
            }
            (Step::Takes { account, .. }, Msg::End) => {
                let account = std::mem::take(account);
                m.step = Step::Last;
                m.say(Msg::All);
                let channel = m.channel.clone().expect("it spoke");
                self.state.moving = Some(Kept::Has { channel, account });
                return self.save(now);
            }
            (Step::Last, Msg::Go(key)) => return self.take_over(&key, now),
            _ => {}
        }
        vec![]
    }

    /// Lets the old phone send more.
    fn tell_got(&mut self, n: u32) {
        let Some(m) = &mut self.mover else { return };
        if n >= m.there + WINDOW / 2 {
            m.there = n;
            m.say(Msg::Got(n));
        }
    }

    /// This phone becomes the other one.
    fn take_over(&mut self, go: &Key, now: u64) -> Vec<Action> {
        let Some(Kept::Has { account, .. }) = &self.state.moving else { return vec![] };
        let Some(Moved { mut state, opened, pin, uploads }) = unlock::<Moved>(go, account) else { return vec![] };
        let Ok(engine) = Engine::import(&std::mem::take(&mut state.engine), go, now) else { return vec![] };
        let plain = postcard::to_stdvec(&opened).expect("serializable");
        let Ok(vault) = Vault::create(&self.key, &pin, &plain) else { return vec![] };
        let mut actions = self.hold_still();
        let m = self.mover.as_mut().expect("it heard");
        m.say(Msg::Done);
        let channel = m.channel.clone().expect("it spoke");
        self.engine = engine;
        for (id, data) in uploads {
            self.engine.restore_upload(id, data, now);
        }
        self.names = std::mem::take(&mut state.names);
        (state.wrong_pins, state.try_again_at) = (0, 0);
        state.moving = Some(Kept::Took { channel });
        self.state = state;
        (self.vault, self.vault_changed) = (vault, true);
        self.unlocked = Some((pin, opened));
        self.decoy = None;
        self.wait = net::Wait::new();
        self.push.forget();
        self.saved_backup = Key::default();
        actions.extend(self.save_bulk());
        actions.extend(self.save(now));
        actions.push(told("arrived"));
        actions
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_last_word_is_the_newest_in_whatever_order_they_arrive() {
        for done_first in [true, false] {
            let channel = Channel::new("http://relay", false, false, &[1; 32], &[2; 32], &[3; 32], &[4; 32]);
            let mut m = Mover::new(Step::Last, Some(channel));
            let sent = |m: &mut Mover, n: u32| {
                let p = m.out.remove(m.out.iter().position(|p| p.n == n).unwrap()).unwrap();
                m.keep_last(p, 1000);
            };
            m.say(Msg::All);
            sent(&mut m, 0);
            // It is being said again when the next word comes.
            m.out.extend(m.last.take());
            m.say(Msg::Done);
            for n in if done_first { [1, 0] } else { [0, 1] } {
                assert!(m.again_at == 1000 + AGAIN_SECS, "not before all are sent");
                sent(&mut m, n);
            }
            assert_eq!((m.last.as_ref().unwrap().n, m.again_at), (1, 1000 + 2 * AGAIN_SECS));
        }
    }
}
