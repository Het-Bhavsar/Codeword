//! Usernames. See `core/src/names.rs` for what goes over the wire, and the
//! `directory` crate for the server.
//!
//! Someone who knows a name can ask to chat. Nothing happens until its owner
//! says yes. Both halves of that first contact are sealed with X25519 and
//! ML-KEM-1024, to keys the server could still have swapped: that is what
//! comparing safety numbers is for.

use crate::{Action, Job, Node, hex, is_address, seal};
use mesh_core::crypto::{DAY_SECS, Key, mac};
use mesh_core::engine::card_name;
use mesh_core::names::{self, FULL, Id, LETTER_SECS, NONE, OK, PUBLIC, Put, TAKEN, Take, Work};
use rand::{Rng, RngCore, rngs::OsRng};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::BTreeMap;

const EVERY_SECS: u64 = 60;
const MAX_ASKS: usize = 10;
const MAX_ASKED: usize = 20;
/// Of the few words that go with a request.
pub(crate) const MAX_WORDS: usize = 280;
/// Everything is filled up to these, so its size says nothing.
const LETTER: usize = 3000;
const ANSWER: usize = 800;

#[derive(Clone, Serialize, Deserialize)]
struct Mine {
    name: String,
    id: Id,
    key: Key,
    /// Opens what people send to this name.
    secret: Key,
    put_at: u64,
    looked_at: u64,
    /// The server gave other people's phones a different key than this one's.
    is_wrong: bool,
}

/// A request this phone sent.
#[derive(Clone, Serialize, Deserialize)]
struct Ask {
    name: String,
    id: Id,
    at: u64,
    /// Where the answer will be, and what opens it.
    to: Id,
    secret: Key,
    /// Still to be sent.
    letter: Option<Vec<u8>>,
}

/// A request this phone got.
#[derive(Clone, Serialize, Deserialize)]
struct Asked {
    letter: Id,
    at: u64,
    card: String,
    words: String,
    to: Id,
    public: Vec<u8>,
}

#[derive(Default, Serialize, Deserialize)]
pub(crate) struct Names {
    directory: Option<String>,
    /// Proves that this phone owns its name.
    owner: Option<Key>,
    mine: Option<Mine>,
    asks: Vec<Ask>,
    asked: Vec<Asked>,
    /// Requests that were answered or turned down, until the server knows.
    done: Vec<Id>,
    /// Sealed answers still to be sent.
    answers: Vec<(Id, u64, Vec<u8>)>,
    /// The keys seen for each name that was used.
    seen: BTreeMap<Id, Key>,
    #[serde(skip)]
    wanted: Option<Mine>,
    #[serde(skip)]
    found: Option<Found>,
    #[serde(skip)]
    at: u64,
}

struct Found {
    name: String,
    id: Id,
    public: Vec<u8>,
}

/// What comes back with the recovery key.
#[derive(Default, Serialize, Deserialize)]
pub(crate) struct Kept {
    owner: Option<Key>,
    mine: Option<Mine>,
    seen: BTreeMap<Id, Key>,
}

pub(crate) enum NameJob {
    Put,
    Release,
    /// Gave up the name at a server that is no longer used.
    Left,
    Find { name: String, id: Id, key: Key },
    /// Looks up one's own name as a stranger would.
    Own,
    Ask(Id),
    Take { done: Vec<Id> },
    Answer(Id),
    Poll(Id),
}

#[derive(Serialize, Deserialize)]
struct Letter {
    card: String,
    words: String,
    to: Id,
    public: Vec<u8>,
}

fn random<const N: usize>() -> [u8; N] {
    let mut b = [0; N];
    OsRng.fill_bytes(&mut b);
    b
}

/// postcard ignores what follows, so filling up needs no length.
fn fill(mut plain: Vec<u8>, to: usize) -> Vec<u8> {
    plain.resize(plain.len().max(to), 0);
    plain
}

fn read<'a, T: Deserialize<'a>>(plain: &'a [u8]) -> Option<T> {
    postcard::take_from_bytes(plain).ok().map(|(t, _)| t)
}

fn mark(public: &[u8]) -> Key {
    mac(b"keys seen for a name", &[public])
}

/// Anything like `a.bc` or `a://b`. A stranger's request is the best place for
/// a bad link, so there are none in it.
fn has_link(s: &str) -> bool {
    let c: Vec<char> = s.chars().collect();
    s.contains("://") || c.windows(3).any(|w| w[0].is_alphanumeric() && matches!(w[1], '.' | '。' | '．') && w[2].is_alphabetic())
}

fn said(what: &str, name: &str) -> Action {
    Action::Event(json!({"id": 0, "type": "name", "what": what, "name": name}))
}

impl Names {
    pub fn keep(&self) -> Kept {
        Kept { owner: self.owner, mine: self.mine.clone(), seen: self.seen.clone() }
    }

    pub fn bring_back(&mut self, k: Kept) {
        (self.owner, self.mine, self.seen) = (k.owner, k.mine, k.seen);
    }

    /// Changes when the backup should.
    pub fn backup_mark(&self) -> Key {
        let mine = self.mine.as_ref().map(|m| m.id);
        mac(b"names mark", &[&postcard::to_stdvec(&(&self.owner, mine, &self.seen)).expect("serializable")])
    }
}

impl Node {
    fn ask_directory(&mut self, path: &str, method: &'static str, body: Vec<u8>, job: NameJob) -> Option<Action> {
        let url = format!("{}/{path}", self.names.directory.as_ref()?);
        let id = self.next_request;
        self.next_request += 1;
        self.requests.insert(id, Job::Name(job));
        Some(Action::Http { id, method, url, body, tor: self.state.tor })
    }

    /// Another server has other names, and knows none of what was asked here.
    fn leave_directory(&mut self, now: u64) -> Option<Action> {
        let mut bye = None;
        if let (Some(m), Some(owner)) = (self.names.mine.clone(), self.names.owner) {
            // Nobody should ask there for someone who will not answer.
            bye = self.ask_directory("n/put", "POST", Put::write(&m.id, &owner, None, now), NameJob::Left);
        }
        self.requests.retain(|_, j| !matches!(j, Job::Name(n) if !matches!(n, NameJob::Left)));
        let n = &mut self.names;
        (n.asks, n.asked, n.answers, n.done) = Default::default();
        n.seen.clear();
        (n.wanted, n.found) = (None, None);
        bye
    }

    fn put(&mut self, m: &Mine, now: u64) -> Option<Action> {
        let owner = *self.names.owner.get_or_insert_with(random);
        let record = names::lock_record(&m.key, &m.id, &seal::public(&m.secret));
        self.ask_directory("n/put", "POST", Put::write(&m.id, &owner, Some(&record), now), NameJob::Put)
    }

    pub(crate) fn names_tick(&mut self, now: u64) -> Vec<Action> {
        if self.names.directory.is_none() || now < self.names.at + EVERY_SECS {
            return vec![];
        }
        self.names.at = now;
        let old = |at: u64| at + LETTER_SECS <= now;
        let n = &mut self.names;
        n.asks.retain(|a| !old(a.at));
        n.asked.retain(|a| !old(a.at));
        n.answers.retain(|a| !old(a.1));
        let mut out = vec![];
        let (asks, answers) = (n.asks.clone(), n.answers.clone());
        for a in asks {
            out.extend(match a.letter {
                Some(l) => self.ask_directory("q/ask", "POST", names::with_work(Work::Ask, &a.id, &l, now), NameJob::Ask(a.to)),
                None => self.ask_directory(&format!("a/{}", hex(&a.to)), "GET", vec![], NameJob::Poll(a.to)),
            });
        }
        for (to, _, l) in answers {
            out.extend(self.ask_directory(&format!("a/{}", hex(&to)), "PUT", l, NameJob::Answer(to)));
        }
        let (Some(mut m), Some(owner)) = (self.names.mine.clone(), self.names.owner) else { return out };
        let done = self.names.done.clone();
        out.extend(self.ask_directory("q/take", "POST", Take::write(&m.id, &owner, &done, now), NameJob::Take { done }));
        if now >= m.put_at + 30 * DAY_SECS {
            out.extend(self.put(&m, now));
        }
        if now >= m.looked_at + DAY_SECS {
            // At another minute each day, so that it looks like anyone's.
            m.looked_at = now - OsRng.gen_range(0..DAY_SECS / 4);
            out.extend(self.ask_directory("n/find", "POST", names::with_work(Work::Find, &m.id, &[], now), NameJob::Own));
            self.names.mine = Some(m);
        }
        out
    }

    /// The result, and what to do once it is saved.
    pub(crate) fn name_command(&mut self, cmd: &str, c: &Value, now: u64) -> Option<(Result<Value, String>, Vec<Action>)> {
        if !cmd.starts_with("name") {
            return None;
        }
        let mut out = vec![];
        let r = self.name_command_with(cmd, c, now, &mut out);
        Some((r, out))
    }

    fn name_command_with(&mut self, cmd: &str, c: &Value, now: u64, out: &mut Vec<Action>) -> Result<Value, String> {
        let text = |k: &str| c[k].as_str().unwrap_or_default();
        let done = Ok(json!({}));
        // An empty one turns usernames off, and nothing is sent.
        if cmd == "name_server" {
            let url = text("url").trim().trim_end_matches('/');
            if !url.is_empty() && !is_address(url) {
                return Err("BadAddress".into());
            }
            let url = (!url.is_empty()).then(|| url.to_string());
            if url.is_some() && url != self.names.directory {
                if self.names.directory.is_some() {
                    out.extend(self.leave_directory(now));
                }
                if let Some(m) = &mut self.names.mine {
                    // At once, and again until it is there.
                    (m.put_at, m.looked_at, m.is_wrong) = (0, now, false);
                }
                self.names.at = 0;
            }
            self.names.directory = url;
            return done;
        }
        if cmd == "names" {
            let n = &self.names;
            return Ok(json!({
                "on": n.directory.is_some() && !self.engine.is_linked_device(),
                "mine": n.mine.as_ref().map(|m| &m.name),
                "wrong": n.mine.as_ref().is_some_and(|m| m.is_wrong),
                "asks": n.asks.iter().map(|a| json!({"name": a.name, "at": a.at, "sent": a.letter.is_none()})).collect::<Vec<_>>(),
                "asked": n.asked.iter().map(|a| json!({"id": hex(&a.letter), "at": a.at, "text": a.words,
                    "name": card_name(&a.card).unwrap_or_default()})).collect::<Vec<_>>(),
            }));
        }
        if self.names.directory.is_none() {
            return Err("NoDirectory".into());
        }
        if self.engine.is_linked_device() {
            return Err("NotMain".into());
        }
        let asked = |n: &Names| n.asked.iter().position(|a| hex(&a.letter) == text("id")).ok_or("UnknownRequest".to_string());
        match cmd {
            "name_reserve" => {
                let name = names::tidy(text("name")).ok_or("BadName")?;
                let (id, key) = names::stretch(&name);
                let m = Mine { name, id, key, secret: seal::new_secret(), put_at: now, looked_at: now, is_wrong: false };
                out.extend(self.put(&m, now));
                self.names.wanted = Some(m);
            }
            "name_release" => {
                let m = self.names.mine.clone().ok_or("NoName")?;
                let owner = self.names.owner.ok_or("NoName")?;
                out.extend(self.ask_directory("n/put", "POST", Put::write(&m.id, &owner, None, now), NameJob::Release));
            }
            "name_find" => {
                let name = names::tidy(text("name")).ok_or("BadName")?;
                let (id, key) = names::stretch(&name);
                if self.names.mine.as_ref().is_some_and(|m| m.id == id) {
                    return Err("OwnName".into());
                }
                self.names.found = None;
                out.extend(self.ask_directory("n/find", "POST", names::with_work(Work::Find, &id, &[], now), NameJob::Find { name, id, key }));
            }
            "name_ask" => {
                let words = text("text").trim();
                if words.len() > MAX_WORDS {
                    return Err("TooLong".into());
                }
                if has_link(words) {
                    return Err("HasLink".into());
                }
                if self.names.asks.len() >= MAX_ASKS {
                    return Err("TooMany".into());
                }
                let f = self.names.found.take().ok_or("NotFound")?;
                let card = self.engine.invite(now).map_err(|e| format!("{e:?}"))?;
                let (to, secret) = (random(), seal::new_secret());
                let letter = Letter { card, words: words.into(), to, public: seal::public(&secret) };
                let plain = fill(postcard::to_stdvec(&letter).expect("serializable"), LETTER);
                let sealed = seal::seal(&f.public, &plain).ok_or("BadKeys")?;
                self.names.asks.retain(|a| a.id != f.id);
                self.names.seen.insert(f.id, mark(&f.public));
                out.extend(self.ask_directory("q/ask", "POST", names::with_work(Work::Ask, &f.id, &sealed, now), NameJob::Ask(to)));
                self.names.asks.push(Ask { name: f.name, id: f.id, at: now, to, secret, letter: Some(sealed) });
            }
            "name_accept" => {
                let a = self.names.asked[asked(&self.names)?].clone();
                let (contact, card) = self.engine.accept(&a.card, now).map_err(|e| format!("{e:?}"))?;
                let plain = fill(postcard::to_stdvec(&card).expect("serializable"), ANSWER);
                let sealed = seal::seal(&a.public, &plain).ok_or("BadKeys")?;
                self.names.asked.retain(|x| x.letter != a.letter);
                self.names.done.push(a.letter);
                out.extend(self.ask_directory(&format!("a/{}", hex(&a.to)), "PUT", sealed.clone(), NameJob::Answer(a.to)));
                self.names.answers.push((a.to, now, sealed));
                return Ok(json!({"contact": contact}));
            }
            // Nobody is told.
            "name_decline" => {
                let i = asked(&self.names)?;
                let a = self.names.asked.remove(i);
                self.names.done.push(a.letter);
            }
            _ => return Err("UnknownCommand".into()),
        }
        done
    }

    pub(crate) fn on_directory(&mut self, job: NameJob, body: Option<&[u8]>, now: u64) -> Vec<Action> {
        let (code, rest) = match body.and_then(<[u8]>::split_first) {
            Some((c, r)) => (Some(*c), r),
            None => (None, &[][..]),
        };
        // `None` is no answer at all.
        let trouble = match code {
            None => "offline",
            Some(FULL) => "busy",
            Some(NONE) => "nobody",
            Some(TAKEN) => "taken",
            _ => "refused",
        };
        let mut say = vec![];
        match job {
            NameJob::Put => match (code, self.names.wanted.take()) {
                (Some(OK), Some(m)) => {
                    say.push(said("reserved", &m.name));
                    self.names.mine = Some(m);
                    self.names.asked.clear();
                }
                (_, Some(m)) => say.push(said(trouble, &m.name)),
                // A renewal.
                (c, None) => {
                    if let Some(m) = self.names.mine.as_mut() {
                        match c {
                            Some(OK) => m.put_at = now,
                            Some(TAKEN) => {
                                say.push(said("lost", &m.name));
                                self.names.mine = None;
                            }
                            _ => {}
                        }
                    }
                }
            },
            NameJob::Release => match (code, self.names.mine.take()) {
                (Some(OK | NONE | TAKEN), Some(m)) => {
                    self.names.asked.clear();
                    say.push(said("released", &m.name));
                }
                (_, m) => {
                    say.extend(m.as_ref().map(|m| said(trouble, &m.name)));
                    self.names.mine = m;
                }
            },
            NameJob::Left => {}
            NameJob::Find { name, id, key } => {
                match (code, names::open_record(&key, &id, rest)) {
                    (Some(OK), Some(public)) => {
                        let changed = self.names.seen.get(&id).is_some_and(|k| *k != mark(&public));
                        say.push(Action::Event(json!({"id": 0, "type": "name", "what": "found", "name": name, "changed": changed})));
                        self.names.found = Some(Found { name, id, public });
                    }
                    _ => say.push(said(trouble, &name)),
                }
            }
            NameJob::Own => {
                let Some(m) = self.names.mine.clone() else { return vec![] };
                match (code, names::open_record(&m.key, &m.id, rest)) {
                    (Some(OK), Some(p)) => {
                        let wrong = p != seal::public(&m.secret);
                        if wrong && !m.is_wrong {
                            say.push(said("wrong", &m.name));
                        }
                        self.names.mine = Some(Mine { is_wrong: wrong, ..m });
                    }
                    // Something that even the name does not open.
                    (Some(OK), None) => {
                        say.push(said("wrong", &m.name));
                        self.names.mine = Some(Mine { is_wrong: true, ..m });
                    }
                    (Some(NONE), _) => say.extend(self.put(&m, now)),
                    _ => {}
                }
            }
            NameJob::Ask(to) => {
                let Some(i) = self.names.asks.iter().position(|a| a.to == to) else { return vec![] };
                match code {
                    Some(OK) => {
                        self.names.asks[i].letter = None;
                        say.push(said("sent", &self.names.asks[i].name));
                    }
                    None => say.push(said("offline", &self.names.asks[i].name)),
                    _ => say.push(said(trouble, &self.names.asks.remove(i).name)),
                }
            }
            NameJob::Take { done } => {
                if code != Some(OK) {
                    return vec![];
                }
                self.names.done.retain(|d| !done.contains(d));
                say = self.read_letters(rest, now);
            }
            NameJob::Answer(to) => {
                if code.is_none() {
                    return vec![];
                }
                self.names.answers.retain(|a| a.0 != to);
            }
            NameJob::Poll(to) => {
                let Some(i) = self.names.asks.iter().position(|a| a.to == to) else { return vec![] };
                if code != Some(OK) {
                    return vec![];
                }
                let a = self.names.asks.remove(i);
                let card = seal::open(&a.secret, rest).and_then(|p| read::<String>(&p));
                say.push(match card.and_then(|c| self.engine.finish(&c, now).ok()) {
                    Some(contact) => Action::Event(json!({"id": 0, "type": "name", "what": "accepted", "name": a.name, "contact": contact})),
                    None => said("refused", &a.name),
                });
                say.push(Action::Event(json!({"id": 0, "type": "people"})));
            }
        }
        if self.inbox_key().is_none() {
            let asked = say.iter().any(|a| matches!(a, Action::Event(v) if v["what"] == "asked"));
            say.retain(|a| !matches!(a, Action::Event(_)));
            if asked && self.unlocked.is_none() {
                say.push(Action::Event(json!({"id": 0, "type": "locked_message"})));
            }
        }
        // Before anything that depends on it.
        let mut actions = self.save(now);
        actions.extend(say);
        actions
    }

    fn read_letters(&mut self, mut rest: &[u8], now: u64) -> Vec<Action> {
        let Some(secret) = self.names.mine.as_ref().map(|m| m.secret) else { return vec![] };
        let mut is_new = false;
        while let Some((n, more)) = rest.split_first_chunk::<2>() {
            let Some((sealed, more)) = more.split_at_checked(u16::from_be_bytes(*n) as usize) else { break };
            rest = more;
            let letter = names::letter_id(sealed);
            if self.names.asked.iter().any(|a| a.letter == letter) || self.names.done.contains(&letter) {
                continue;
            }
            let l = seal::open(&secret, sealed).and_then(|p| read::<Letter>(&p));
            let Some(l) = l.filter(|l| card_name(&l.card).is_some() && l.public.len() == PUBLIC && l.words.len() <= MAX_WORDS) else {
                self.names.done.push(letter);
                continue;
            };
            if self.names.asked.len() >= MAX_ASKED {
                break;
            }
            let words = if has_link(&l.words) { String::new() } else { l.words };
            self.names.asked.push(Asked { letter, at: now, card: l.card, words, to: l.to, public: l.public });
            is_new = true;
        }
        if is_new { vec![said("asked", "")] } else { vec![] }
    }
}
