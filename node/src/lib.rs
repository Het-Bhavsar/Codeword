//! One phone's engine, wrapped for the native code in Swift and Kotlin.
//!
//! The native side reports what the radio and the network did, and carries out
//! the `Action`s it gets back, in order. Everything that can go wrong without
//! a radio lives here, so it is tested once for both platforms.
//!
//! Storage is three files. `state` has the keys needed to receive and relay,
//! locked by the phone's hardware key. `vault` has the chats and the key to
//! the inbox, locked by the PIN as well. `bulk` has packets carried for other
//! people and files still to upload, all of it encrypted already.

mod commands;
mod ffi;
mod moving;
mod names;
mod net;
pub mod pipe;
pub mod recovery;
mod seal;

use chacha20poly1305::{KeyInit, XChaCha20Poly1305, aead::Aead};
use base64::{Engine as _, engine::general_purpose::STANDARD as B64};
use mesh_core::help::Kind;
use mesh_core::{Body, Engine, Event, Net, Reach, attachment::Attachment, crypto::{Key, mac}, vault::Vault};
use pipe::{Joiner, Splitter};
use rand::{RngCore, rngs::OsRng};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::{Value, json};
use std::collections::BTreeMap;

/// A phone that connects but never finishes the handshake is cut off.
const HANDSHAKE_SECS: u64 = 20;
const SAVE_EVERY_SECS: u64 = 60;
/// How often to ask the relay for news.
const NET_EVERY_SECS: u64 = 15;
/// One byte, which no real chunk can be. Tells the phone that dialled to hang
/// up, because iOS gives the other side no way to end a connection.
const GOODBYE: [u8; 1] = [0];

#[derive(Debug, PartialEq)]
pub enum Action {
    /// Write this to disk before doing the actions after it. Losing it could
    /// make the phone encrypt two messages with one key.
    Save(Vec<u8>),
    SaveVault(Vec<u8>),
    SaveBulk(Vec<u8>),
    /// The encrypted backup. Unlike the others, this may leave the phone.
    SaveRecovery(Vec<u8>),
    /// Keep a received file, sealed. Give it back to `open_file` to read it.
    SaveFile { file: u64, sealed: Vec<u8> },
    Write { link: u64, chunk: Vec<u8> },
    Close { link: u64 },
    /// Do this request and report to `on_http`, also if it failed.
    Http { id: u64, method: &'static str, url: String, body: Vec<u8>, tor: bool },
    /// JSON for the app. `id` is above 0 for events kept until `ack`.
    Event(Value),
    /// The answer to a command, as JSON.
    Reply(Value),
    /// Delete every file and key, and stop using this node.
    Wipe,
}

struct Line {
    dialer: bool,
    since: u64,
    split: Splitter,
    join: Joiner,
    closing: bool,
}

#[derive(Default, Serialize, Deserialize)]
struct State {
    engine: Vec<u8>,
    inbox_public: Vec<u8>,
    /// Each event sealed, so they stay closed until the PIN is entered.
    inbox: Vec<(u64, Vec<u8>)>,
    next_event: u64,
    has_pin: bool,
    wrong_pins: u32,
    try_again_at: u64,
    pin_changed_at: u64,
    relay: Option<String>,
    /// Opens the backup. Made from the 24 words, which are not kept.
    recovery: Option<Key>,
    /// Whether requests go through the Tor app on this phone, or not at all.
    tor: bool,
    /// Usernames. Added later, so the order has to stay: see `read_state`.
    names: names::Names,
    /// A move to another phone that can no longer be called off.
    moving: Option<moving::Kept>,
}

enum Job {
    Net(Net),
    /// Held by the relay until there is something new.
    Wait,
    /// A file on its way, to or from where the relay said.
    File { id: [u8; 16], is_upload: bool },
    /// Asked the relay to wake this phone.
    Push,
    /// Told the relay that a file arrived. No answer is needed.
    Done,
    Name(names::NameJob),
    Move(u64, moving::MoveJob),
}

/// The engine's backup, and what goes with it.
#[derive(Serialize, Deserialize)]
struct Backup {
    names: names::Kept,
    engine: Vec<u8>,
    relay: Option<String>,
}

/// In front of a `Backup`. The second kind had no relay, and the first is only
/// the engine's.
const BACKUP_THREE: &[u8] = b"codeword backup 3";
const BACKUP_TWO: &[u8] = b"codeword backup 2";

fn read_backup(b: Vec<u8>) -> Option<Backup> {
    if let Some(b) = b.strip_prefix(BACKUP_THREE) {
        return postcard::from_bytes(b).ok();
    }
    let (names, engine) = match b.strip_prefix(BACKUP_TWO) {
        Some(b) => postcard::from_bytes(b).ok()?,
        None => (Default::default(), b),
    };
    Some(Backup { names, engine, relay: None })
}

/// Only encrypted ones, and for trying things out this computer itself.
pub(crate) fn is_address(url: &str) -> bool {
    let here = |u: &str| {
        let host = u.split('/').next().unwrap_or("");
        let (name, port) = host.split_once(':').unwrap_or((host, "80"));
        matches!(name, "127.0.0.1" | "localhost") && port.parse::<u16>().is_ok()
    };
    url.starts_with("https://") || url.strip_prefix("http://").is_some_and(here)
}

#[cfg(test)]
#[test]
fn addresses_are_encrypted_ones() {
    for ok in ["https://chat.example.com/key", "http://127.0.0.1:8787/key", "http://localhost"] {
        assert!(is_address(ok), "{ok}");
    }
    for bad in ["", "chat.example.com", "http://chat.example.com", "http://127.0.0.1.example.com", "http://127.0.0.1@example.com", "http://127.0.0.1:80@example.com/", "ftp://localhost"] {
        assert!(!is_address(bad), "{bad}");
    }
}

#[derive(Default, Serialize, Deserialize)]
struct Bulk {
    carried: Vec<Vec<u8>>,
    uploads: Vec<([u8; 16], Vec<u8>)>,
}

/// What the PIN opens.
#[derive(Clone, Serialize, Deserialize)]
struct Opened {
    inbox: Key,
    decoy: bool,
    /// Belongs to the app's screens. The engine does not look inside.
    chats: String,
}

pub struct Node {
    engine: Engine,
    key: Key,
    lines: BTreeMap<u64, Line>,
    /// All of `State` but its `engine`, which is filled in when saving.
    state: State,
    vault: Vault,
    vault_changed: bool,
    /// The PIN in use and what it opened. `None` while locked.
    unlocked: Option<(String, Opened)>,
    /// Stands in for this node while the decoy PIN is in use.
    decoy: Option<Box<Node>>,
    requests: BTreeMap<u64, Job>,
    /// Filled into `state` when saving, like the engine.
    names: names::Names,
    next_request: u64,
    net_at: u64,
    online: bool,
    /// See `wait_for_news`.
    pub(crate) wait: net::Wait,
    pub(crate) push: net::Push,
    /// False for programs that do one request at a time. They ask every 15 seconds.
    pub can_wait: bool,
    saved_revision: u64,
    saved_at: u64,
    saved_bulk: Vec<Vec<u8>>,
    saved_backup: Key,
    /// Shown, but not yet confirmed as written down.
    new_recovery: Option<Key>,
    mover: Option<moving::Mover>,
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

fn lock<T: Serialize>(key: &Key, what: &T) -> Vec<u8> {
    let plain = postcard::to_stdvec(what).expect("serializable");
    let mut nonce = [0u8; 24];
    OsRng.fill_bytes(&mut nonce);
    let sealed = XChaCha20Poly1305::new(key.into()).encrypt(&nonce.into(), &plain[..]).expect("in-memory seal");
    [nonce.to_vec(), sealed].concat()
}

fn unlock<T: DeserializeOwned>(key: &Key, file: &[u8]) -> Option<T> {
    postcard::from_bytes(&unlock_bytes(key, file)?).ok()
}

/// Also reads the files of versions without usernames or moving, where they are
/// missing at the end. All their defaults are zeros.
fn read_state(key: &Key, file: &[u8]) -> Option<State> {
    let plain = unlock_bytes(key, file)?;
    postcard::from_bytes(&plain).or_else(|_| postcard::from_bytes(&[&plain[..], &[0; 9]].concat())).ok()
}

fn unlock_bytes(key: &Key, file: &[u8]) -> Option<Vec<u8>> {
    let (nonce, sealed) = file.split_at_checked(24)?;
    let nonce: [u8; 24] = nonce.try_into().ok()?;
    XChaCha20Poly1305::new(key.into()).decrypt(&nonce.into(), sealed).ok()
}

/// Names a file in events without giving away its key.
fn file_id(a: &Attachment) -> String {
    hex(&a.id())
}

impl Node {
    pub fn create(name: &str, key: Key) -> Self {
        Self::fresh(Engine::new(name), key)
    }

    /// A new phone with an old account. Each contact is told, and the old
    /// phone is cut off as they hear. Make a new recovery key straight after:
    /// this one can open only what the contacts have not yet heard about.
    pub fn recover(words: &str, file: &[u8], key: Key, now: u64) -> Option<Self> {
        let backup = recovery::open(&recovery::read_words(words)?, file)?;
        let b = read_backup(backup)?;
        let (engine, lost) = Engine::from_backup(&b.engine, now).ok()?;
        let mut n = Self::fresh(engine, key);
        n.names.bring_back(b.names);
        n.state.relay = b.relay;
        for name in lost {
            let id = n.state.next_event;
            n.state.next_event += 1;
            let v = json!({"id": id, "type": "lost_contact", "name": name});
            n.state.inbox.extend(seal::seal(&n.state.inbox_public, v.to_string().as_bytes()).map(|s| (id, s)));
        }
        Some(n)
    }

    fn fresh(engine: Engine, key: Key) -> Self {
        let inbox = seal::new_secret();
        let opened = Opened { inbox, decoy: false, chats: String::new() };
        let plain = postcard::to_stdvec(&opened).expect("serializable");
        let vault = Vault::create(&key, "", &plain).expect("small");
        let state = State { inbox_public: seal::public(&inbox), next_event: 1, ..State::default() };
        let mut n = Self::with(engine, key, state, vault);
        n.unlocked = Some((String::new(), opened));
        n.vault_changed = true;
        n
    }

    /// `None` if a file is damaged or the key is wrong. Do not replace the
    /// files in that case without asking the person.
    pub fn restore(state: &[u8], vault: &[u8], bulk: &[u8], key: Key, now: u64) -> Option<Self> {
        let mut state = read_state(&key, state)?;
        let names = std::mem::take(&mut state.names);
        let engine = Engine::import(&std::mem::take(&mut state.engine), &key, now).ok()?;
        let mut n = Self::with(engine, key, state, Vault::from_bytes(vault.to_vec()).ok()?);
        n.names = names;
        n.mover = n.state.moving.as_ref().map(moving::Mover::resume);
        if !n.state.has_pin {
            match n.open_vault("") {
                Some(o) => n.unlocked = Some((String::new(), o)),
                // Stopped while the first PIN was being set: the vault was
                // written and this file was not.
                None => n.state.has_pin = true,
            }
        }
        // Losing these costs other people a delay, so damage is not fatal.
        let bulk: Bulk = unlock(&n.key, bulk).unwrap_or_default();
        bulk.carried.into_iter().for_each(|raw| n.engine.restore_carried(raw, now));
        bulk.uploads.into_iter().for_each(|(id, data)| n.engine.restore_upload(id, data, now));
        n.saved_bulk = n.bulk_names();
        Some(n)
    }

    fn with(engine: Engine, key: Key, state: State, vault: Vault) -> Self {
        Self {
            engine,
            key,
            lines: BTreeMap::new(),
            state,
            vault,
            vault_changed: false,
            unlocked: None,
            decoy: None,
            requests: BTreeMap::new(),
            names: names::Names::default(),
            next_request: 1,
            net_at: 0,
            online: false,
            wait: net::Wait::new(),
            push: net::Push::default(),
            can_wait: true,
            // Never matches, so the first change is saved.
            saved_revision: u64::MAX,
            saved_at: 0,
            saved_bulk: vec![],
            saved_backup: Key::default(),
            new_recovery: None,
            mover: None,
        }
    }

    fn open_vault(&self, pin: &str) -> Option<Opened> {
        postcard::from_bytes(&self.vault.open(&self.key, pin)?).ok()
    }

    /// The inbox key, unless the phone is locked or showing the decoy.
    fn inbox_key(&self) -> Option<&Key> {
        self.unlocked.as_ref().filter(|(_, o)| !o.decoy).map(|(_, o)| &o.inbox)
    }

    fn save(&mut self, now: u64) -> Vec<Action> {
        let mut out = vec![];
        // First, because `state` is useless without the vault it belongs to.
        if std::mem::take(&mut self.vault_changed) || self.is_storing() {
            out.push(Action::SaveVault(self.vault.as_bytes().to_vec()));
        }
        self.state.engine = self.engine.export(&self.key);
        std::mem::swap(&mut self.state.names, &mut self.names);
        out.push(Action::Save(lock(&self.key, &self.state)));
        std::mem::swap(&mut self.state.names, &mut self.names);
        self.state.engine.clear();
        if let Some(k) = &self.state.recovery {
            let mark = mac(b"backup", &[&self.engine.backup_mark(), &self.names.backup_mark(), self.state.relay.as_deref().unwrap_or_default().as_bytes()]);
            if mark != self.saved_backup {
                self.saved_backup = mark;
                let b = Backup { names: self.names.keep(), engine: self.engine.backup(), relay: self.state.relay.clone() };
                out.push(Action::SaveRecovery(recovery::seal(k, &[BACKUP_THREE, &postcard::to_stdvec(&b).expect("serializable")].concat())));
            }
        }
        self.saved_revision = self.engine.revision();
        self.saved_at = now;
        out
    }

    fn bulk_names(&self) -> Vec<Vec<u8>> {
        // A packet's first bytes change on each hop but not while it is held.
        let carried = self.engine.carried_for_others().map(|raw| raw[..raw.len().min(64)].to_vec());
        carried.chain(self.engine.uploads().map(|(id, _)| id.to_vec())).collect()
    }

    fn save_bulk(&mut self) -> Option<Action> {
        let names = self.bulk_names();
        if names == self.saved_bulk {
            return None;
        }
        self.saved_bulk = names;
        let bulk = Bulk {
            carried: self.engine.carried_for_others().cloned().collect(),
            uploads: self.engine.uploads().map(|(id, d)| (*id, d.clone())).collect(),
        };
        Some(Action::SaveBulk(lock(&self.key, &bulk)))
    }

    // ---- Bluetooth ----

    /// `max_chunk` is the most bytes one Bluetooth write can carry.
    pub fn link_up(&mut self, link: u64, dialer: bool, max_chunk: usize, now: u64) -> Vec<Action> {
        if self.is_still() {
            return vec![Action::Close { link }];
        }
        let line =
            Line { dialer, since: now, split: Splitter::new(max_chunk), join: Joiner::default(), closing: false };
        self.lines.insert(link, line);
        let out = self.engine.link_up(link, dialer);
        self.finish(out, vec![], now)
    }

    pub fn link_down(&mut self, link: u64, now: u64) -> Vec<Action> {
        if self.lines.remove(&link).is_none() {
            return vec![];
        }
        let out = self.engine.link_down(link);
        self.finish(out, vec![], now)
    }

    pub fn on_chunk(&mut self, link: u64, chunk: &[u8], now: u64) -> Vec<Action> {
        let Some(line) = self.lines.get_mut(&link).filter(|l| !l.closing) else { return vec![] };
        if chunk == GOODBYE {
            return self.hang_up(link, now);
        }
        match line.join.push(chunk) {
            Ok(None) => vec![],
            Ok(Some(message)) => {
                let (out, events) = self.engine.on_link(link, &message, now);
                if !self.engine.is_ready(link) {
                    return self.hang_up(link, now);
                }
                self.finish_via(out, events, now, Some("bluetooth"))
            }
            // A lost chunk would make every later message unreadable.
            Err(pipe::Broken) => self.hang_up(link, now),
        }
    }

    fn hang_up(&mut self, link: u64, now: u64) -> Vec<Action> {
        let Some(line) = self.lines.get_mut(&link) else { return vec![] };
        let hard = line.dialer || line.closing;
        line.closing = true;
        line.since = now;
        if hard {
            self.lines.remove(&link);
        }
        let out = self.engine.link_down(link);
        let first = if hard { Action::Close { link } } else { Action::Write { link, chunk: GOODBYE.to_vec() } };
        let mut actions = vec![first];
        actions.extend(self.finish(out, vec![], now));
        actions
    }

    /// Call every few seconds, and whenever the phone wakes the app.
    pub fn tick(&mut self, now: u64, online: bool) -> Vec<Action> {
        let stuck: Vec<u64> = self
            .lines
            .iter()
            .filter(|(l, line)| now > line.since + HANDSHAKE_SECS && (line.closing || !self.engine.is_ready(**l)))
            .map(|(l, _)| *l)
            .collect();
        let mut actions = vec![];
        for link in stuck {
            actions.extend(self.hang_up(link, now));
        }
        self.online = online;
        if online {
            actions.extend(self.move_on(now));
        }
        actions.extend(self.exchange(now));
        if online && !self.is_still() {
            actions.extend(self.names_tick(now));
        }
        if now >= self.saved_at + SAVE_EVERY_SECS {
            actions.extend(self.save(now));
            actions.extend(self.save_bulk());
        }
        actions
    }

    /// Lets the engine do its timed work, and passes on what it wants from the internet.
    fn exchange(&mut self, now: u64) -> Vec<Action> {
        if self.is_still() {
            return vec![];
        }
        let every = if self.can_wait { 0 } else { NET_EVERY_SECS };
        let ask = self.online && self.state.relay.is_some() && now >= self.net_at + every;
        if ask {
            self.net_at = now;
        }
        let (out, mut jobs, events) = self.engine.tick(now, if ask { Reach::Internet } else { Reach::Offline });
        let mut actions = self.finish(out, events, now);
        if !ask {
            self.wait.stop();
        } else if self.can_wait {
            actions.extend(self.wait_for_news(&mut jobs, now));
        }
        if ask {
            actions.extend(self.ask_for_waking(now));
        }
        actions.extend(jobs.into_iter().filter_map(|j| self.request(j)));
        actions
    }

    // ---- Results ----

    fn finish(&mut self, out: Vec<(u64, Vec<u8>)>, events: Vec<Event>, now: u64) -> Vec<Action> {
        self.finish_via(out, events, now, None)
    }

    /// `via` is the last step that brought these events to this phone. How a
    /// packet travelled before that is hidden on purpose, so it is not known.
    fn finish_via(
        &mut self,
        out: Vec<(u64, Vec<u8>)>,
        events: Vec<Event>,
        now: u64,
        via: Option<&str>,
    ) -> Vec<Action> {
        let mut files = vec![];
        let mut after = vec![];
        let mut drop_links = vec![];
        let mut must_save = false;
        for (link, message) in out {
            if let Some(line) = self.lines.get_mut(&link).filter(|l| !l.closing) {
                after.extend(line.split.split(&message).into_iter().map(|chunk| Action::Write { link, chunk }));
            }
        }
        for e in events {
            if let Event::DuplicateLink { link } = e {
                drop_links.push(link);
                continue;
            }
            if let Event::Help(n) = &e {
                // Shown even while locked, and with the decoy: it is public, and it is urgent.
                let what = match n.kind {
                    Kind::Call => "call",
                    Kind::Over => "over",
                    Kind::Coming(_) => "coming",
                };
                after.push(Action::Event(json!({"id": 0, "type": "help", "what": what})));
                continue;
            }
            if e == Event::Unlinked {
                // At once, even while locked. The app starts over when it hears.
                let stop = self.stop_waking(now);
                return stop.into_iter().chain([Action::Wipe, Action::Event(json!({"id": 0, "type": "unlinked"}))]).collect();
            }
            let keep = !matches!(e, Event::Nearby { .. } | Event::PeopleChanged);
            let id = if keep { self.state.next_event } else { 0 };
            let Some((mut v, file)) = self.describe(e) else { continue };
            v["id"] = json!(id);
            if let Some(via) = via.filter(|_| v["type"] == "message" || v["type"] == "delivered") {
                v["via"] = json!(via);
                if via == "internet" && self.push.works() {
                    v["pushed"] = json!(true);
                }
            }
            if keep {
                self.state.next_event += 1;
                must_save = true;
                let to = self.state.inbox_public.clone();
                if let Some(sealed) = file.and_then(|d| seal::seal(&to, &d)) {
                    v["stored"] = json!(id);
                    files.push(Action::SaveFile { file: id, sealed });
                }
                self.state.inbox.extend(seal::seal(&to, v.to_string().as_bytes()).map(|s| (id, s)));
            }
            if self.inbox_key().is_some() {
                after.push(Action::Event(v));
            } else if self.unlocked.is_none() && v["type"] == "message" && v["mine"].is_null() {
                // Enough for an alert, and nothing about who or what.
                let mut alert = json!({"id": 0, "type": "locked_message"});
                if v["pushed"] == true {
                    alert["pushed"] = json!(true);
                }
                after.push(Action::Event(alert));
            }
        }
        // Before the state that mentions them. If the phone dies in between,
        // the file is fetched again.
        let mut actions = files;
        if must_save || self.engine.revision() != self.saved_revision {
            actions.extend(self.save(now));
        }
        actions.extend(after);
        for link in drop_links {
            actions.extend(self.hang_up(link, now));
        }
        actions
    }

    fn name_of(&self, contact: u64) -> String {
        self.engine.contacts().find(|(c, _)| *c == contact).map(|(_, n)| n.to_string()).unwrap_or_default()
    }

    /// The event as JSON, and the contents if it is a finished file.
    fn describe(&self, e: Event) -> Option<(Value, Option<Vec<u8>>)> {
        let v = match e {
            Event::Message { contact, letter, warnings } => {
                let mut v = json!({
                    "type": "message", "contact": contact, "name": self.name_of(contact), "msg": hex(&letter.id),
                    "sent_at": letter.sent_at, "vanish_secs": letter.vanish_secs,
                    "group": letter.group.map(|g| hex(&g)), "warnings": warned(&warnings),
                });
                match letter.body {
                    Body::Text { text, reply_to } => {
                        v["text"] = json!(text);
                        v["reply_to"] = json!(reply_to.map(|m| hex(&m)));
                    }
                    Body::File { file, caption } => {
                        v["text"] = json!(caption);
                        v["file"] = json!({"id": file_id(&file), "name": file.name, "mime": file.mime, "size": file.size});
                    }
                    // For these four, `to` is the message they are about.
                    Body::Reaction { to, emoji } => {
                        v["type"] = json!("reaction");
                        v["to"] = json!(hex(&to));
                        v["emoji"] = json!(emoji);
                    }
                    Body::Edit { target, text } => {
                        v["type"] = json!("edit");
                        v["to"] = json!(hex(&target));
                        v["text"] = json!(text);
                    }
                    Body::Delete { target } => {
                        v["type"] = json!("delete");
                        v["to"] = json!(hex(&target));
                    }
                    Body::Read { up_to } => {
                        v["type"] = json!("read");
                        v["to"] = json!(hex(&up_to));
                    }
                    Body::Profile { revision, part, of, bio, picture, .. } if letter.group.is_none() => {
                        let ok = part < of && u64::from(of) <= commands::PICTURE_PARTS && picture.len() <= commands::PICTURE_PART;
                        if !ok || bio.len() > commands::BIO_BYTES {
                            return None;
                        }
                        v["type"] = json!("profile");
                        v["revision"] = json!(revision);
                        v["part"] = json!(part);
                        v["of"] = json!(of);
                        v["bio"] = json!(bio);
                        v["picture"] = json!(B64.encode(&picture));
                    }
                    _ => return None,
                }
                v
            }
            Event::Sent { contact, id } => json!({"type": "sent", "contact": contact, "msg": hex(&id)}),
            Event::Delivered { contact, id } => json!({"type": "delivered", "contact": contact, "msg": hex(&id)}),
            Event::Expired { contact, id } => json!({"type": "expired", "contact": contact, "msg": hex(&id)}),
            Event::Nearby { contact } => json!({"type": "nearby", "contact": contact, "name": self.name_of(contact)}),
            Event::Restored { contact } => json!({"type": "restored", "contact": contact, "name": self.name_of(contact)}),
            Event::Unreadable { contact } => json!({"type": "unreadable", "contact": contact}),
            Event::Mine { contact, letter } => {
                let (mut v, file) = self.describe(Event::Message { contact, letter, warnings: vec![] })?;
                v["mine"] = json!(true);
                return Some((v, file));
            }
            Event::Linked => json!({"type": "linked"}),
            Event::PeopleChanged => json!({"type": "people"}),
            Event::Shared { data } => json!({"type": "shared", "data": data}),
            Event::History { file } => json!({"type": "history", "file": file_id(&file)}),
            Event::GroupChanged { group } => json!({"type": "group", "group": hex(&group)}),
            Event::FileReady { file, data, warnings } => {
                let v = json!({"type": "file", "file": file_id(&file), "name": file.name, "mime": file.mime,
                    "warnings": warned(&warnings)});
                return Some((v, Some(data)));
            }
            Event::DuplicateLink { .. } | Event::Help(_) | Event::Unlinked => return None,
        };
        Some((v, None))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn files_of_earlier_versions_still_open() {
        let state = State { next_event: 7, tor: true, ..State::default() };
        let plain = postcard::to_stdvec(&state).unwrap();
        let names = postcard::to_stdvec(&names::Names::default()).unwrap().len();
        // Today's, the one before moving, and the one before usernames.
        for missing in [0, 1, 1 + names] {
            let old = &plain[..plain.len() - missing];
            let mut file = vec![0u8; 24];
            file.extend(XChaCha20Poly1305::new(&[5; 32].into()).encrypt(&[0u8; 24].into(), old).unwrap());
            let s = read_state(&[5; 32], &file).unwrap();
            assert!(s.next_event == 7 && s.tor && s.moving.is_none(), "{missing}");
        }
    }
}

/// What the scan found, for the app.
fn warned(w: &[mesh_core::scan::Finding]) -> Vec<Value> {
    w.iter()
        .map(|w| json!({"level": format!("{:?}", w.level), "reason": format!("{:?}", w.reason), "about": w.about}))
        .collect()
}
