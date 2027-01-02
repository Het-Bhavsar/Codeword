//! One phone's messenger: contacts, encryption, delivery and attachments.
//!
//! The app must save `export()` to disk after every call that returns events or
//! output, before acting on them. Otherwise a crash could lose a message whose
//! sender was already told it arrived.

use crate::attachment::{Attachment, BlobId};
use crate::crypto::*;
use crate::help::{Board, CallId, Notice};
use crate::link::Link;
use crate::packet::{LIFETIME_HOURS, Packet, build, hour};
use crate::satellite;
use crate::scan::{self, Finding};
use crate::router::{Config, Frame, LinkId, Out, Router};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD as B64};
use chacha20poly1305::{XChaCha20Poly1305, KeyInit, aead::Aead};
use rand::{Rng, RngCore, rngs::OsRng};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap};
use vodozemac::olm::{Account, AccountPickle, OlmMessage, Session, SessionConfig, SessionPickle};
use vodozemac::{Curve25519PublicKey, Curve25519SecretKey};

mod devices;
pub use devices::{Device, MAX_DEVICES, ME, Peer2};
use devices::{FIRST_DEVICE, Main};

pub type ContactId = u64;
/// Names a message in replies, edits and receipts. In a group, everyone sees the
/// same id, although each copy is encrypted separately.
pub type MsgId = [u8; 8];
pub type GroupId = [u8; 16];

/// A contact counts as nearby this long after their beacon was last heard.
const NEAR_SECS: u64 = 120;
const HELLO_SECS: u64 = 60;
/// Nearby messages get this head start before also going to the internet.
const INTERNET_DELAY_SECS: u64 = 30;
const REPOST_SECS: u64 = 300;
/// Mailboxes in one request.
pub const MAX_ASK: usize = 256;
/// How often two contacts replace their outer keys.
const PQ_EVERY_SECS: u64 = 7 * DAY_SECS;
/// An unanswered key change is retried once its packets have expired.
const PQ_RETRY_SECS: u64 = (LIFETIME_HOURS as u64 + 1) * 3600;
/// Carrier satellite links are slow and shared, so ask only now and then.
const SATELLITE_POLL_SECS: u64 = 60;
const SATELLITE_MAX_PACKET: usize = 768;
const INVITE_SECS: u64 = 72 * 3600;
const MAX_SESSIONS: usize = 4;
const MAX_GIVEN: usize = 8;
const FILES_IN_FLIGHT: usize = 3;
/// Without an answer by then, it is tried again.
const FILE_TIMEOUT_SECS: u64 = 300;
const FILE_RETRY_SECS: u64 = 5;
const CARD_PREFIX: &str = "mesh1:";

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub enum Body {
    Text { text: String, reply_to: Option<MsgId> },
    Reaction { to: MsgId, emoji: String },
    /// For `Edit` and `Delete` the app must check that the same person wrote
    /// the original. The engine keeps no history.
    Edit { target: MsgId, text: String },
    Delete { target: MsgId },
    Read { up_to: MsgId },
    /// Photos, voice notes and documents.
    File { file: Attachment, caption: String },
    /// Sent automatically so contacts can recognise each other's beacons.
    Presence { key: Key },
    /// Only accepted from the group's admin.
    GroupInfo { group: Group },
    GroupLeave,
    /// Automatic post-quantum key changes. See `Contact::epochs`.
    PqKey { epoch: u32, key: Vec<u8> },
    PqAnswer { epoch: u32, key_name: [u8; 16], ciphertext: Vec<u8> },
    PqDone,
    /// Lets the receiver start this chat again from a backup, once.
    Spare(Spare),
    /// What a contact chose to show: a line about them and a small picture, in
    /// `of` parts that share a revision. Only contacts get it, never strangers.
    /// `pad` keeps it too big for satellites, where each message costs money.
    Profile { revision: u32, part: u8, of: u8, bio: String, picture: Vec<u8>, pad: Vec<u8> },

    // From here on for people with several devices, see `devices`.
    /// From the main phone: this device now belongs to its account.
    Linked { envelope: [u8; 32], name: String },
    Stock(Vec<[u8; 32]>),
    /// Tells this person's device about a contact or another device.
    Endpoint { id: ContactId, of: Option<ContactId>, name: String, peer: Peer2 },
    /// Tells a contact about another device of the sender.
    Device { peer: Peer2 },
    /// This device or contact is no longer to be used.
    Gone { identity: [u8; 32] },
    /// To the device itself, which then wipes everything.
    Unlinked,
    /// What was sent from another device of this person, and to whom.
    Mine { contact: ContactId, body: Box<Body> },
    /// A message sent from another device has arrived.
    Got { contact: ContactId, id: MsgId },
    Share { data: String },
    History { file: Attachment },
}

impl Body {
    fn file(&self) -> Option<&Attachment> {
        match self {
            Body::File { file, .. } | Body::History { file } => Some(file),
            Body::Mine { body, .. } => body.file(),
            _ => None,
        }
    }
}

/// A way back into a chat after losing the phone. Backups hold these instead of
/// the live keys, which must never be used twice and would open old messages.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Spare {
    one_time: [u8; 32],
    secret: Key,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Group {
    pub name: String,
    /// Identity keys. The admin is a member too.
    pub admin: [u8; 32],
    pub members: Vec<[u8; 32]>,
    pub revision: u32,
}

/// What is encrypted for one recipient.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Letter {
    pub id: MsgId,
    pub sent_at: u64,
    pub group: Option<GroupId>,
    /// Both apps delete the message this long after it is read.
    pub vanish_secs: Option<u32>,
    pub body: Body,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Event {
    /// Every message is scanned. No warnings does not mean safe.
    Message { contact: ContactId, letter: Letter, warnings: Vec<Finding> },
    /// The relay has it, and the other phone may not yet.
    Sent { contact: ContactId, id: MsgId },
    Delivered { contact: ContactId, id: MsgId },
    /// Not delivered within 72 hours.
    Expired { contact: ContactId, id: MsgId },
    GroupChanged { group: GroupId },
    FileReady { file: Attachment, data: Vec<u8>, warnings: Vec<Finding> },
    /// This contact restored their account on another phone. The old phone is
    /// cut off. It may not be them, so the app must say so.
    Restored { contact: ContactId },
    /// This device now belongs to the account of the phone it was linked to.
    Linked,
    /// The main phone took this device off the account. Wipe everything.
    Unlinked,
    /// The list of contacts changed by itself.
    PeopleChanged,
    /// This person sent this from another device. `contact` is who it went to,
    /// or `ME` for a group or for what only concerns this person.
    Mine { contact: ContactId, letter: Letter },
    /// From the app on another device of this person.
    Shared { data: String },
    /// Chats from the main phone. They come as a `FileReady` later.
    History { file: Attachment },
    /// Arrived from this contact but could not be decrypted.
    Unreadable { contact: ContactId },
    /// Someone in range calls for help, is fine again, or is coming to help.
    Help(Notice),
    /// A contact's phone is connected over Bluetooth.
    Nearby { contact: ContactId },
    /// The same phone is already connected on another link. Close this one.
    /// Both phones pick the same link.
    DuplicateLink { link: LinkId },
}

/// What the phone can reach right now, as told by iOS or Android.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Reach {
    Offline,
    /// A carrier's direct-to-phone satellite data. Only short texts use it.
    Satellite,
    Internet,
}

/// Internet work for the app to do, ideally each on its own Tor circuit.
#[derive(Clone, Debug, PartialEq)]
pub enum Net {
    /// `alert` if a person should hear about it even with the app closed.
    Post { id: PacketId, mailbox: [u8; 16], raw: Vec<u8>, alert: bool },
    Fetch { mailboxes: Vec<[u8; 16]> },
    /// Asks whether a posted packet was released; answer with `on_token`.
    Check { id: PacketId },
    Release { token: Token },
    /// `readers` phones will fetch it, and it can go after the last one.
    /// The file is in `upload_data`. Answer with `on_uploaded` or `on_upload_failed`.
    Upload { id: BlobId, size: usize, readers: u8 },
    /// Answer with `on_downloaded` or `on_download_failed`.
    Download { id: BlobId },
}

#[derive(Debug, PartialEq)]
pub enum Error {
    BadCard,
    UnknownInvite,
    UnknownContact,
    UnknownGroup,
    NotAdmin,
    TooLong,
    Crypto,
    BadState,
    /// Only the phone that made the account can do this.
    NotMain,
    TooMany,
    /// Only a fresh device can be linked.
    NotEmpty,
}

#[derive(Serialize, Deserialize)]
struct Card {
    invite: [u8; 16],
    reply_to: Option<[u8; 16]>,
    name: String,
    identity: [u8; 32],
    envelope: [u8; 32],
    one_time: [u8; 32],
    secret: Key,
}

struct Contact {
    name: String,
    identity: Curve25519PublicKey,
    envelope: Curve25519PublicKey,
    /// Outer keys, oldest first. An ML-KEM-1024 exchange adds an epoch at once
    /// and then weekly, and old ones are deleted when nothing sealed with them
    /// can still arrive.
    epochs: Vec<Epoch>,
    /// The epoch used for sending.
    sending: u32,
    /// The contact with the lower identity key starts each key change.
    offer: Option<PqOffer>,
    last_change: u64,
    /// The first one is used for sending.
    sessions: Vec<Session>,
    presence: Option<Key>,
    last_near: u64,
    /// From this contact, for this phone's backup.
    spare: Option<Spare>,
    /// The secrets of spares given to this contact, newest last. Older ones
    /// stay until the newest is known to have arrived.
    given: Vec<Key>,
    /// The message that carried the newest one. `None` if one is owed.
    spare_sent: Option<MsgId>,
    /// Restored from a backup, and nothing heard from them since.
    restored: bool,
    /// Set on an extra device: whose it is. See `devices`.
    of: Option<ContactId>,
    /// On the main phone, for its own devices: one-time keys to hand out, and
    /// whom they have been introduced to.
    stock: Vec<[u8; 32]>,
    met: Vec<ContactId>,
    /// Taken off the account, and still to be told.
    gone: bool,
    /// Written before the other side opened the chat.
    waiting: Vec<Letter>,
}

#[derive(Clone, Serialize, Deserialize)]
struct Epoch {
    n: u32,
    keys: PairKeys,
    /// Set once both sides have moved on.
    replaced_at: Option<u64>,
}

#[derive(Clone, Serialize, Deserialize)]
struct PqOffer {
    epoch: u32,
    seed: Vec<u8>,
    made: u64,
}

impl Contact {
    fn new(
        name: String,
        identity: Curve25519PublicKey,
        envelope: Curve25519PublicKey,
        keys: PairKeys,
        session: Option<Session>,
    ) -> Self {
        Self {
            name,
            identity,
            envelope,
            epochs: vec![Epoch { n: 0, keys, replaced_at: None }],
            sending: 0,
            offer: None,
            last_change: 0,
            sessions: session.into_iter().collect(),
            presence: None,
            last_near: 0,
            spare: None,
            given: vec![],
            spare_sent: None,
            restored: false,
            of: None,
            stock: vec![],
            met: vec![],
            gone: false,
            waiting: vec![],
        }
    }

    fn epoch(&self, n: u32) -> Option<&PairKeys> {
        self.epochs.iter().find(|e| e.n == n).map(|e| &e.keys)
    }

    fn send_keys(&self) -> &PairKeys {
        self.epoch(self.sending).expect("the sending epoch is never deleted")
    }

    fn set_epoch(&mut self, n: u32, keys: PairKeys) {
        self.epochs.retain(|e| e.n != n);
        self.epochs.push(Epoch { n, keys, replaced_at: None });
    }
}

#[derive(Clone, Serialize, Deserialize)]
struct Pending {
    contact: ContactId,
    msg: MsgId,
    raw: Vec<u8>,
    post_at: u64,
    posted: bool,
    weight: Weight,
}

/// The first two were once `false` and `true`, and are still stored the same.
#[derive(Clone, Copy, PartialEq, Serialize, Deserialize)]
enum Weight {
    /// Wakes the other phone.
    Loud,
    /// Automatic. These do not show as delivered.
    Silent,
    /// Shows as delivered, but is no reason to wake a phone.
    Soft,
}

impl Pending {
    fn silent(&self) -> bool {
        self.weight == Weight::Silent
    }
}

#[derive(Clone, Serialize, Deserialize)]
struct Opened {
    token: Token,
    expiry_hour: u32,
    release_at: Option<u64>,
    /// The relay has not been told yet. It hears on the next tick that asks it.
    #[serde(default)]
    owed: bool,
}

struct Download {
    file: Attachment,
    /// When to ask, or to ask again.
    at: u64,
    fails: u32,
}

struct Upload {
    data: Vec<u8>,
    made_at: u64,
    /// When to send it, or to send it again.
    at: u64,
    /// How many phones it was sent to. Not kept through a restart: then the
    /// relay keeps the file until it expires.
    readers: u8,
}

struct Peer {
    dialer: bool,
    beacon: Option<[u8; 8]>,
    /// The contact on this link, once recognised.
    known: Option<ContactId>,
    greeted_at: u64,
}

pub struct Engine {
    name: String,
    account: Account,
    envelope: Curve25519SecretKey,
    presence: Key,
    invites: HashMap<[u8; 16], (Key, u64)>,
    groups: BTreeMap<GroupId, Group>,
    /// Group messages that overtook the news of the group itself.
    early: Vec<(ContactId, Letter)>,
    contacts: BTreeMap<ContactId, Contact>,
    next_contact: ContactId,
    outbox: BTreeMap<PacketId, Pending>,
    opened: HashMap<PacketId, Opened>,
    downloads: Vec<Download>,
    uploads: BTreeMap<BlobId, Upload>,
    /// Messages that wait until their file is there.
    after_upload: BTreeMap<PacketId, BlobId>,
    router: Router,
    links: BTreeMap<LinkId, Link>,
    peers: BTreeMap<LinkId, Peer>,
    /// Grows whenever something changes that must be saved before it is acted on.
    revision: u64,
    unsent: Out,
    /// Receipts to pass to this person's other devices.
    unsent_got: Vec<(ContactId, ContactId, MsgId)>,
    satellite_poll: u64,
    help: Board,
    next_device: ContactId,
    /// Set on a linked device.
    main: Option<Main>,
    /// On a new device, until the main phone has answered.
    linking: Option<ContactId>,
    /// Devices of people this device has not been told about yet.
    unmet: Vec<Letter>,
}

fn random_key() -> Key {
    let mut k = Key::default();
    OsRng.fill_bytes(&mut k);
    k
}

type Bytes = Vec<(LinkId, Vec<u8>)>;

impl Engine {
    pub fn new(name: &str) -> Self {
        Self {
            name: name.chars().take(64).collect(),
            account: Account::new(),
            envelope: Curve25519SecretKey::new(),
            presence: random_key(),
            invites: HashMap::new(),
            groups: BTreeMap::new(),
            early: vec![],
            contacts: BTreeMap::new(),
            next_contact: 1,
            outbox: BTreeMap::new(),
            opened: HashMap::new(),
            downloads: vec![],
            uploads: BTreeMap::new(),
            after_upload: BTreeMap::new(),
            router: Router::new(Config::default()),
            links: BTreeMap::new(),
            peers: BTreeMap::new(),
            revision: 0,
            unsent: vec![],
            unsent_got: vec![],
            satellite_poll: 0,
            help: Board::default(),
            next_device: FIRST_DEVICE,
            main: None,
            linking: None,
            unmet: vec![],
        }
    }

    // ---- Contacts ----

    fn new_one_time(&mut self) -> [u8; 32] {
        self.account.generate_one_time_keys(1);
        let key = self.account.one_time_keys().values().next().expect("just made").to_bytes();
        self.account.mark_keys_as_published();
        key
    }

    fn card(&mut self, reply_to: Option<[u8; 16]>) -> (Card, String) {
        let one_time = self.new_one_time();
        let card = Card {
            invite: OsRng.r#gen(),
            reply_to,
            name: self.name.clone(),
            identity: self.account.curve25519_key().to_bytes(),
            envelope: Curve25519PublicKey::from(&self.envelope).to_bytes(),
            one_time,
            secret: random_key(),
        };
        let text = format!("{CARD_PREFIX}{}", B64.encode(postcard::to_stdvec(&card).expect("serializable")));
        (card, text)
    }

    /// Step 1, on the first phone: show this as a QR code. Use each one once.
    pub fn invite(&mut self, now: u64) -> Result<String, Error> {
        self.only_main()?;
        self.invites.retain(|_, (_, t)| *t + INVITE_SECS > now);
        let (card, text) = self.card(None);
        self.invites.insert(card.invite, (card.secret, now));
        Ok(text)
    }

    /// Step 2, on the second phone: scan it, then show the returned reply code.
    pub fn accept(&mut self, invite: &str, now: u64) -> Result<(ContactId, String), Error> {
        self.only_main()?;
        self.accept_as(invite, None, now)
    }

    fn accept_as(&mut self, invite: &str, of: Option<ContactId>, now: u64) -> Result<(ContactId, String), Error> {
        let theirs = parse_card(invite)?;
        if theirs.reply_to.is_some() {
            return Err(Error::BadCard);
        }
        let (mine, text) = self.card(Some(theirs.invite));
        Ok((self.add(theirs, &mine.secret, of, now)?, text))
    }

    /// Step 3, back on the first phone: scan the reply code.
    pub fn finish(&mut self, reply: &str, now: u64) -> Result<ContactId, Error> {
        self.only_main()?;
        self.finish_as(reply, None, now)
    }

    fn finish_as(&mut self, reply: &str, of: Option<ContactId>, now: u64) -> Result<ContactId, Error> {
        let theirs = parse_card(reply)?;
        let invite = theirs.reply_to.ok_or(Error::BadCard)?;
        let (secret, made) = *self.invites.get(&invite).ok_or(Error::UnknownInvite)?;
        if made + INVITE_SECS <= now {
            return Err(Error::UnknownInvite);
        }
        let id = self.add(theirs, &secret, of, now)?;
        self.linking = of.map(|_| id);
        self.invites.remove(&invite);
        Ok(id)
    }

    fn add(&mut self, c: Card, my_secret: &Key, of: Option<ContactId>, now: u64) -> Result<ContactId, Error> {
        let identity = Curve25519PublicKey::from_bytes(c.identity);
        let envelope = Curve25519PublicKey::from_bytes(c.envelope);
        if identity == self.account.curve25519_key() {
            return Err(Error::BadCard);
        }
        let pair = PairKeys::derive(&self.envelope, &envelope, my_secret, &c.secret).ok_or(Error::Crypto)?;
        let session = self
            .account
            .create_outbound_session(
                SessionConfig::version_1(),
                identity,
                Curve25519PublicKey::from_bytes(c.one_time),
            )
            .map_err(|_| Error::Crypto)?;
        let id = match of {
            Some(_) => self.new_device_id(),
            None => {
                self.next_contact += 1;
                self.next_contact - 1
            }
        };
        let name = c.name.chars().take(64).collect();
        self.contacts.insert(id, Contact { of, ..Contact::new(name, identity, envelope, pair, Some(session)) });
        self.queue(id, letter(Body::Presence { key: self.presence }, None, None, now), now)?;
        Ok(id)
    }

    pub fn contacts(&self) -> impl Iterator<Item = (ContactId, &str)> {
        self.contacts.iter().filter(|(_, c)| c.of.is_none()).map(|(id, c)| (*id, c.name.as_str()))
    }

    /// Both people see the same digits if nobody tampered with the cards.
    pub fn safety_number(&self, contact: ContactId) -> Option<String> {
        let c = self.contacts.get(&contact)?;
        let envelope = self.main.as_ref().map_or_else(|| Curve25519PublicKey::from(&self.envelope).to_bytes(), |m| m.envelope);
        let mine = [self.me(), envelope].concat();
        let theirs = [c.identity.to_bytes(), c.envelope.to_bytes()].concat();
        Some(safety_number(&mine, &theirs))
    }

    /// Also changes the beacon key, so the removed person can no longer tell
    /// when this phone is nearby.
    pub fn remove(&mut self, contact: ContactId, now: u64) -> Result<(), Error> {
        self.only_main()?;
        let c = self.contacts.get(&contact).filter(|c| c.of.is_none()).ok_or(Error::UnknownContact)?;
        let identity = c.identity.to_bytes();
        self.drop_devices_of(contact, now);
        self.drop_endpoint(contact);
        for d in self.endpoints(ME) {
            self.queue_auto(d, Body::Gone { identity }, now);
        }
        self.new_presence(now);
        Ok(())
    }

    // ---- Presence ----

    /// Broadcast this over Bluetooth, and change it together with the radio
    /// address, or the two could be linked.
    pub fn beacon(&self, now: u64) -> [u8; 8] {
        beacon(&self.presence, now / BEACON_SLOT_SECS)
    }

    pub fn on_beacon(&mut self, heard: [u8; 8], now: u64) -> Option<ContactId> {
        let slot = now / BEACON_SLOT_SECS;
        let (id, c) = self.contacts.iter_mut().find(|(_, c)| {
            c.presence.is_some_and(|k| (slot.saturating_sub(1)..=slot + 1).any(|s| beacon(&k, s) == heard))
        })?;
        c.last_near = now;
        Some(*id)
    }

    // ---- Groups ----
    // Every group message is encrypted to each member separately, so groups get
    // the same protection as private chats. Members must have added each other.

    pub fn create_group(
        &mut self,
        name: &str,
        members: &[ContactId],
        now: u64,
    ) -> Result<(GroupId, Bytes), Error> {
        let me = self.me();
        let mut keys = vec![me];
        for m in members {
            keys.push(self.contacts.get(m).ok_or(Error::UnknownContact)?.identity.to_bytes());
        }
        let id: GroupId = OsRng.r#gen();
        let name = name.chars().take(64).collect();
        self.groups.insert(id, Group { name, admin: me, members: keys, revision: 1 });
        Ok((id, self.announce(id, &[], now)?))
    }

    /// Admin only. Replaces the member list, which also removes people.
    pub fn set_members(&mut self, group: GroupId, members: &[ContactId], now: u64) -> Result<Bytes, Error> {
        let me = self.me();
        let mut keys = vec![me];
        for m in members {
            keys.push(self.contacts.get(m).ok_or(Error::UnknownContact)?.identity.to_bytes());
        }
        let g = self.groups.get_mut(&group).ok_or(Error::UnknownGroup)?;
        if g.admin != me {
            return Err(Error::NotAdmin);
        }
        let removed: Vec<_> = g.members.iter().filter(|m| !keys.contains(m)).copied().collect();
        g.members = keys;
        g.revision += 1;
        self.announce(group, &removed, now)
    }

    fn announce(&mut self, id: GroupId, also: &[[u8; 32]], now: u64) -> Result<Bytes, Error> {
        let g = self.groups[&id].clone();
        let to: Vec<ContactId> = [&g.members[..], also].concat().iter().filter_map(|k| self.by_identity(k)).collect();
        let l = letter(Body::GroupInfo { group: g }, Some(id), None, now);
        self.mirror(ME, &l, now);
        self.send_all(&to, l, now)
    }

    pub fn leave_group(&mut self, group: GroupId, now: u64) -> Result<Bytes, Error> {
        let to = self.reachable(&group)?;
        self.groups.remove(&group);
        let l = letter(Body::GroupLeave, Some(group), None, now);
        self.mirror(ME, &l, now);
        self.send_all(&to, l, now)
    }

    pub fn groups(&self) -> &BTreeMap<GroupId, Group> {
        &self.groups
    }

    /// Members this phone can write to. Anyone else in the group must swap
    /// contact cards first, and the app should say so.
    pub fn reachable(&self, group: &GroupId) -> Result<Vec<ContactId>, Error> {
        let g = self.groups.get(group).ok_or(Error::UnknownGroup)?;
        Ok(g.members.iter().filter_map(|k| self.by_identity(k)).collect())
    }

    fn by_identity(&self, key: &[u8; 32]) -> Option<ContactId> {
        self.contacts.iter().find(|(_, c)| c.of.is_none() && c.identity.as_bytes() == key).map(|(id, _)| *id)
    }

    pub fn send_group(
        &mut self,
        group: GroupId,
        body: Body,
        vanish_secs: Option<u32>,
        now: u64,
    ) -> Result<(MsgId, Bytes), Error> {
        let to = self.reachable(&group)?;
        let l = letter(body, Some(group), vanish_secs, now);
        let (id, copy) = (l.id, l.clone());
        let out = self.send_all(&to, l, now)?;
        self.mirror(ME, &copy, now);
        Ok((id, out))
    }

    fn send_all(&mut self, to: &[ContactId], l: Letter, now: u64) -> Result<Bytes, Error> {
        let mut all = vec![];
        let to: Vec<ContactId> = to.iter().flat_map(|c| self.endpoints(*c)).collect();
        for c in &to {
            let out = self.queue(*c, l.clone(), now)?;
            all.extend(self.pack(out));
        }
        Ok(all)
    }

    /// Decides whether a group message counts, and updates the group.
    fn on_group(&mut self, contact: ContactId, id: GroupId, l: Letter) -> Vec<Event> {
        // A parked message can outlive its sender, who was removed since.
        let Some(from) = self.contacts.get(&contact).map(|c| c.identity.to_bytes()) else { return vec![] };
        let me = self.me();
        match (l.body, self.groups.get_mut(&id)) {
            (Body::GroupInfo { group }, known) => {
                let newer = known.is_none_or(|g| g.admin == from && g.revision < group.revision);
                if group.admin != from || !newer {
                    return vec![];
                }
                if group.members.contains(&me) {
                    self.groups.insert(id, group);
                } else if self.groups.remove(&id).is_none() {
                    return vec![];
                }
                let (now_known, rest) =
                    std::mem::take(&mut self.early).into_iter().partition(|(_, e)| e.group == Some(id));
                self.early = rest;
                let mut events = vec![Event::GroupChanged { group: id }];
                if self.groups.contains_key(&id) {
                    events.extend(now_known.into_iter().flat_map(|(c, e)| self.on_group(c, id, e)));
                }
                events
            }
            (Body::GroupLeave, Some(g)) => {
                g.members.retain(|m| *m != from);
                vec![Event::GroupChanged { group: id }]
            }
            (body, Some(g)) if g.members.contains(&from) => {
                vec![message(contact, Letter { body, ..l })]
            }
            (body, None) if self.early.len() < 100 => {
                self.early.push((contact, Letter { body, ..l }));
                vec![]
            }
            _ => vec![],
        }
    }

    // ---- Sending ----

    /// `ME` as the contact reaches only this person's other devices.
    pub fn send(
        &mut self,
        contact: ContactId,
        body: Body,
        vanish_secs: Option<u32>,
        now: u64,
    ) -> Result<(MsgId, Bytes), Error> {
        let l = letter(body, None, vanish_secs, now);
        let (id, copy) = (l.id, l.clone());
        if contact != ME && !self.contacts.get(&contact).is_some_and(|c| c.of.is_none()) {
            return Err(Error::UnknownContact);
        }
        let out = if contact == ME { vec![] } else { self.send_all(&[contact], l, now)? };
        // A profile goes to everyone in turn, and once to `ME`.
        if contact == ME || !matches!(copy.body, Body::Profile { .. }) {
            self.mirror(contact, &copy, now);
        }
        Ok((id, out))
    }

    /// Encrypts a file. Send the result in a `Body::File`. That message can go
    /// over Bluetooth, but the file itself only travels over the internet.
    pub fn attach(&mut self, name: &str, mime: &str, data: &[u8], now: u64) -> Result<Attachment, Error> {
        let (file, data) = Attachment::encrypt(name, mime, data).ok_or(Error::TooLong)?;
        self.uploads.insert(file.id(), Upload { data, made_at: now, at: now, readers: 0 });
        Ok(file)
    }

    fn queue(&mut self, contact: ContactId, l: Letter, now: u64) -> Result<Out, Error> {
        let c = self.contacts.get_mut(&contact).ok_or(Error::UnknownContact)?;
        let plain = postcard::to_stdvec(&l).expect("serializable");
        let file = l.body.file().map(Attachment::id);
        if let Some(u) = file.and_then(|f| self.uploads.get_mut(&f)) {
            // One that waits for a session counts twice, so its file stays longer.
            u.readers = u.readers.saturating_add(1);
        }
        // Check the size first, so a refused message does not use up a key.
        if plain.len() > MAX_BODY + if matches!(l.body, Body::Mine { .. }) { 16 } else { 0 } {
            return Err(Error::TooLong);
        }
        if c.sessions.is_empty() {
            c.waiting.push(l);
            self.revision += 1;
            return Ok(vec![]);
        }
        self.revision += 1;
        let (kind, sealed) = c.sessions[0].encrypt(&plain).map_err(|_| Error::Crypto)?.to_parts();
        let (token, raw) = build(c.send_keys(), kind, &sealed, now).ok_or(Error::TooLong)?;
        let near = now < c.last_near + NEAR_SECS;
        let post_at = if near { now + INTERNET_DELAY_SECS } else { now };
        let weight = match l.body {
            Body::Text { .. } | Body::File { .. } => Weight::Loud,
            Body::Reaction { .. } | Body::Edit { .. } | Body::Delete { .. } | Body::Profile { .. } => Weight::Soft,
            _ => Weight::Silent,
        };
        let pending = Pending { contact, msg: l.id, raw: raw.clone(), post_at, posted: false, weight };
        self.outbox.insert(id_of(&token), pending);
        if let Some(f) = file {
            self.after_upload.insert(id_of(&token), f);
        }
        Ok(self.router.insert(raw, true, now))
    }

    // ---- Bluetooth links ----

    pub fn link_up(&mut self, link: LinkId, dialer: bool) -> Bytes {
        let started = if dialer { Link::dial().map(|(l, m)| (l, Some(m))) } else { Link::answer().map(|l| (l, None)) };
        let Ok((l, hello)) = started else { return vec![] };
        self.links.insert(link, l);
        self.peers.insert(link, Peer { dialer, beacon: None, known: None, greeted_at: 0 });
        hello.map(|m| (link, m)).into_iter().collect()
    }

    pub fn link_down(&mut self, link: LinkId) -> Bytes {
        self.links.remove(&link);
        self.peers.remove(&link);
        let out = self.router.link_down(link);
        self.pack(out)
    }

    pub fn on_link(&mut self, link: LinkId, bytes: &[u8], now: u64) -> (Bytes, Vec<Event>) {
        let Some(l) = self.links.get_mut(&link) else { return (vec![], vec![]) };
        if !l.is_ready() {
            let Ok(reply) = l.handshake(bytes) else {
                self.links.remove(&link);
                return (vec![], vec![]);
            };
            let mut all: Bytes = reply.map(|m| (link, m)).into_iter().collect();
            let mut out = self.greet(now);
            out.extend(self.router.link_up(link));
            if self.is_ready(link) {
                out.extend(self.help.all().into_iter().map(|raw| (link, Frame::Help(raw))));
            }
            all.extend(self.pack(out));
            return (all, vec![]);
        }
        let Some(frame) = l.open(bytes).and_then(|f| Frame::decode(&f)) else { return (vec![], vec![]) };
        if let Frame::Hello(b) = frame {
            return (vec![], self.on_hello(link, b, now));
        }
        if let Frame::Help(raw) = &frame {
            let Some((pass, notice)) = self.help.on_frame(link, raw, now) else { return (vec![], vec![]) };
            let out = pass.map(|raw| self.to_all(raw, Some(link))).unwrap_or_default();
            return (out, vec![Event::Help(notice)]);
        }
        let mut events = vec![];
        let (out, packet, tokens) = self.router.on_frame(link, frame, now);
        events.extend(packet.into_iter().flat_map(|raw| self.open_packet(&raw, now)));
        events.extend(tokens.iter().filter_map(|t| self.delivered(t)));
        (self.pack(out), events)
    }

    fn to_all(&mut self, help: Vec<u8>, but: Option<LinkId>) -> Bytes {
        let ready: Vec<LinkId> = self.links.iter().filter(|(l, k)| Some(**l) != but && k.is_ready()).map(|(l, _)| *l).collect();
        self.pack(ready.into_iter().map(|l| (l, Frame::Help(help.clone()))).collect())
    }

    /// Asks every phone in range for help, and through them the ones beyond.
    /// Anyone can read it.
    pub fn call_for_help(&mut self, reason: u8, name: &str, place: &str, now: u64) -> Bytes {
        let all = self.help.call(reason, name, place, now);
        all.into_iter().flat_map(|raw| self.to_all(raw, None)).collect()
    }

    pub fn end_call(&mut self, now: u64) -> Bytes {
        self.help.over(now).map(|raw| self.to_all(raw, None)).unwrap_or_default()
    }

    pub fn come_to(&mut self, call: CallId, name: &str, now: u64) -> Bytes {
        self.help.coming(call, name, now).map(|raw| self.to_all(raw, None)).unwrap_or_default()
    }

    /// See `Board::open_calls`.
    pub fn calls_for_help(&self) -> Vec<(&Notice, bool, Vec<&str>)> {
        self.help.open_calls()
    }

    /// Beacons travel inside encrypted links because iOS does not let an app
    /// put its own data in a Bluetooth advertisement.
    fn greet(&mut self, now: u64) -> Out {
        let b = self.beacon(now);
        let (links, peers) = (&self.links, &mut self.peers);
        peers
            .iter_mut()
            .filter(|(l, p)| now >= p.greeted_at + HELLO_SECS && links.get(l).is_some_and(Link::is_ready))
            .map(|(l, p)| {
                p.greeted_at = now;
                (*l, Frame::Hello(b))
            })
            .collect()
    }

    fn on_hello(&mut self, link: LinkId, heard: [u8; 8], now: u64) -> Vec<Event> {
        let mut events = vec![];
        if let Some(contact) = self.on_beacon(heard, now)
            && let Some(p) = self.peers.get_mut(&link).filter(|p| p.known.is_none())
        {
            p.known = Some(contact);
            let contact = self.who(contact);
            if contact != ME {
                events.push(Event::Nearby { contact });
            }
        }
        let mine = self.beacon(now);
        let other = self.peers.iter().find(|(l, p)| **l != link && p.beacon == Some(heard)).map(|(l, p)| (*l, p.dialer));
        let Some(p) = self.peers.get_mut(&link) else { return events };
        p.beacon = Some(heard);
        if let Some((old, old_dialer)) = other {
            // Keep the link dialled by the phone with the lower beacon. If one
            // phone dialled both, the older link is probably dead.
            let drop_new = old_dialer != p.dialer && p.dialer != (mine < heard);
            events.push(Event::DuplicateLink { link: if drop_new { link } else { old } });
        }
        events
    }

    /// Contacts whose phones are connected directly right now.
    pub fn nearby(&self) -> Vec<ContactId> {
        let mut all: Vec<_> = self.peers.values().filter_map(|p| p.known).filter(|c| self.contacts.contains_key(c)).map(|c| self.who(c)).collect();
        all.retain(|c| *c != ME);
        all.sort_unstable();
        all.dedup();
        all
    }

    pub fn is_ready(&self, link: LinkId) -> bool {
        self.links.get(&link).is_some_and(Link::is_ready)
    }

    /// This person's own name.
    pub fn name(&self) -> &str {
        &self.name
    }

    pub fn revision(&self) -> u64 {
        self.revision
    }

    fn pack(&mut self, out: Out) -> Bytes {
        out.into_iter().filter_map(|(l, f)| Some((l, self.links.get_mut(&l)?.seal(&f.encode())?))).collect()
    }

    // ---- Receiving ----

    fn open_packet(&mut self, raw: &[u8], now: u64) -> Vec<Event> {
        let Some(p) = Packet::parse(raw, now) else { return vec![] };
        let id = p.id();
        self.revision += 1;
        if let Some(o) = self.opened.get_mut(&id) {
            // Seen before, so the sender missed the receipt. Send it again.
            o.release_at = Some(now);
            return vec![];
        }
        let Some((contact, epoch, token, kind, body)) = self.contacts.iter().find_map(|(c, k)| {
            k.epochs.iter().find_map(|e| p.open(&e.keys).map(|(t, kind, b)| (*c, e.n, t, kind, b)))
        }) else {
            return self.open_restored(&p, now);
        };
        let Some(l) = self.decrypt(contact, kind, &body).and_then(|p| postcard::from_bytes::<Letter>(&p).ok()) else {
            let contact = self.who(contact);
            return if contact == ME { vec![] } else { vec![Event::Unreadable { contact }] };
        };
        // A short random wait, so the reply does not point straight at us.
        let release_at = Some(now + OsRng.gen_range(1..=4));
        self.opened.insert(id, Opened { token, expiry_hour: p.expiry_hour(), release_at, owed: false });
        self.saw_epoch(contact, epoch, now);
        let c = self.contacts.get_mut(&contact).unwrap();
        if c.gone {
            return vec![];
        }
        c.restored = false;
        for l in std::mem::take(&mut c.waiting) {
            if let Ok(out) = self.queue(contact, l, now) {
                self.unsent.extend(out);
            }
        }
        match l.body {
            Body::Presence { key } => {
                self.contacts.get_mut(&contact).unwrap().presence = Some(key);
                return vec![];
            }
            Body::PqKey { epoch, key } => {
                self.on_pq_key(contact, epoch, &key, now);
                return vec![];
            }
            Body::PqAnswer { epoch, key_name, ciphertext } => {
                self.on_pq_answer(contact, epoch, key_name, &ciphertext, now);
                return vec![];
            }
            Body::PqDone => return vec![],
            Body::Spare(s) => {
                self.contacts.get_mut(&contact).unwrap().spare = Some(s);
                return vec![];
            }
            Body::Device { .. } | Body::Gone { .. } if self.contacts[&contact].of != Some(ME) => {
                self.on_device(contact, &l.body, now);
                return vec![];
            }
            _ => {}
        }
        let who = self.who(contact);
        if who == ME {
            return self.on_own(contact, l, now);
        }
        let events = match l.group {
            Some(g) => self.on_group(who, g, l),
            None => vec![message(who, l)],
        };
        for e in &events {
            if let Event::Message { letter: Letter { body: Body::File { file, .. }, .. }, .. } = e
                && file.is_sane()
            {
                self.download(file);
            }
        }
        events
    }

    fn download(&mut self, file: &Attachment) {
        self.downloads.push(Download { file: file.clone(), at: 0, fails: 0 });
    }

    // ---- Post-quantum key changes ----
    // Answers go out on the next tick, because these run while receiving.

    fn queue_auto(&mut self, contact: ContactId, body: Body, now: u64) {
        if let Ok(out) = self.queue(contact, letter(body, None, None, now), now) {
            self.unsent.extend(out);
        }
    }

    fn start_key_changes(&mut self, now: u64) {
        let me = self.account.curve25519_key().to_bytes();
        for c in self.contacts.values_mut() {
            c.epochs.retain(|e| e.replaced_at.is_none_or(|t| t + PQ_RETRY_SECS > now));
        }
        let due: Vec<ContactId> = self
            .contacts
            .iter()
            .filter(|(_, c)| me < c.identity.to_bytes())
            .filter(|(_, c)| match &c.offer {
                Some(o) => o.made + PQ_RETRY_SECS <= now,
                None => c.sending == 0 || c.last_change + PQ_EVERY_SECS <= now,
            })
            .map(|(id, _)| *id)
            .collect();
        for id in due {
            let (seed, key) = pq_offer();
            let c = self.contacts.get_mut(&id).unwrap();
            let epoch = c.sending + 1;
            c.offer = Some(PqOffer { epoch, seed: seed.to_vec(), made: now });
            self.queue_auto(id, Body::PqKey { epoch, key }, now);
        }
    }

    fn on_pq_key(&mut self, contact: ContactId, epoch: u32, key: &[u8], now: u64) {
        let me = self.account.curve25519_key().to_bytes();
        let c = self.contacts.get_mut(&contact).unwrap();
        if me < c.identity.to_bytes() || epoch != c.sending.saturating_add(1) {
            return;
        }
        let Some((ciphertext, keys)) = pq_answer(c.send_keys(), key) else { return };
        // Keep sending with the old keys until the other side proves it has
        // these, which it does by using them.
        c.set_epoch(epoch, keys);
        self.queue_auto(contact, Body::PqAnswer { epoch, key_name: pq_name(key), ciphertext }, now);
    }

    fn on_pq_answer(&mut self, contact: ContactId, epoch: u32, name: [u8; 16], ct: &[u8], now: u64) {
        let c = self.contacts.get_mut(&contact).unwrap();
        let Some(o) = c.offer.as_ref().filter(|o| o.epoch == epoch) else { return };
        let Ok(seed) = PqSeed::try_from(&o.seed[..]) else { return };
        if pq_name(&pq_public(&seed)) != name {
            return;
        }
        let Some(keys) = pq_finish(c.send_keys(), &seed, ct) else { return };
        c.offer = None;
        c.set_epoch(epoch, keys);
        c.sending = epoch;
        c.last_change = now;
        self.queue_auto(contact, Body::PqDone, now);
    }

    /// A packet sealed with epoch `n` shows that the sender has those keys.
    fn saw_epoch(&mut self, contact: ContactId, n: u32, now: u64) {
        let c = self.contacts.get_mut(&contact).unwrap();
        for e in c.epochs.iter_mut().filter(|e| e.n < n) {
            e.replaced_at.get_or_insert(now);
        }
        if n > c.sending {
            c.sending = n;
            c.last_change = now;
            self.queue_auto(contact, Body::PqDone, now);
        }
    }

    // ---- Restoring from a backup ----

    /// Waits for the first post-quantum key change, so that recording this
    /// packet is no use to a future quantum computer.
    fn give_spares(&mut self, now: u64) {
        if self.main.is_some() {
            return;
        }
        let due: Vec<ContactId> =
            self.contacts.iter().filter(|(_, c)| c.of.is_none() && c.sending > 0 && c.spare_sent.is_none()).map(|(id, _)| *id).collect();
        for id in due {
            self.give_spare(id, now);
        }
    }

    fn give_spare(&mut self, contact: ContactId, now: u64) {
        let (one_time, secret) = (self.new_one_time(), random_key());
        let l = letter(Body::Spare(Spare { one_time, secret }), None, None, now);
        let c = self.contacts.get_mut(&contact).unwrap();
        c.given.push(secret);
        if c.given.len() > MAX_GIVEN {
            c.given.remove(0);
        }
        c.spare_sent = Some(l.id);
        if let Ok(out) = self.queue(contact, l, now) {
            self.unsent.extend(out);
        }
    }

    /// The first packet from a contact who restored their backup.
    fn open_restored(&mut self, p: &Packet, now: u64) -> Vec<Event> {
        let Some((contact, keys, token, kind, body)) = self.contacts.iter().find_map(|(c, k)| {
            k.given.iter().find_map(|s| {
                let keys = PairKeys::from_spare(s, false);
                p.open(&keys).map(|(t, kind, b)| (*c, keys, t, kind, b))
            })
        }) else {
            return vec![];
        };
        let Ok(OlmMessage::PreKey(first)) = OlmMessage::from_parts(kind, &body) else { return vec![] };
        let identity = self.contacts[&contact].identity;
        // Both restored at once. Each would switch to the other's keys and
        // never meet, so both use those of the lower identity key.
        if self.contacts[&contact].restored && self.account.curve25519_key().to_bytes() < identity.to_bytes() {
            return vec![];
        }
        // Fails if this spare was already used, which is what makes it single-use.
        let Ok(new) = self.account.create_inbound_session(SessionConfig::version_1(), identity, &first) else {
            return vec![];
        };
        let Ok(l) = postcard::from_bytes::<Letter>(&new.plaintext) else { return vec![] };
        let c = self.contacts.get_mut(&contact).unwrap();
        c.sessions = vec![new.session];
        c.epochs = vec![Epoch { n: 0, keys, replaced_at: None }];
        c.sending = 0;
        c.offer = None;
        c.last_change = 0;
        c.spare = None;
        c.given.clear();
        c.spare_sent = None;
        c.restored = false;
        if let Body::Presence { key } = l.body {
            c.presence = Some(key);
        }
        let release_at = Some(now + OsRng.gen_range(1..=4));
        self.opened.insert(p.id(), Opened { token, expiry_hour: p.expiry_hour(), release_at, owed: false });
        // The new phone cannot read what was sealed for the old one.
        let mut events = vec![Event::Restored { contact }];
        self.outbox.retain(|_, o| {
            if o.contact == contact && !o.silent() {
                events.push(Event::Expired { contact, id: o.msg });
            }
            o.contact != contact
        });
        // Their other devices belonged to the lost phone. Ours have to meet the new one.
        self.drop_devices_of(contact, now);
        for c in self.contacts.values_mut() {
            c.met.retain(|m| *m != contact);
        }
        // This also gives them our beacon key and, in groups we run, the members.
        self.queue_auto(contact, Body::Presence { key: self.presence }, now);
        let mine: Vec<(GroupId, Group)> = self
            .groups
            .iter()
            .filter(|(id, g)| self.is_admin(id) && g.members.contains(identity.as_bytes()))
            .map(|(id, g)| (*id, g.clone()))
            .collect();
        for (id, group) in mine {
            if let Ok(out) = self.queue(contact, letter(Body::GroupInfo { group }, Some(id), None, now), now) {
                self.unsent.extend(out);
            }
        }
        events
    }

    /// The account, contacts and groups, but no messages and no live keys.
    /// Encrypt it before it is stored anywhere.
    pub fn backup(&self) -> Vec<u8> {
        let b = Backup {
            name: self.name.clone(),
            account: self.account.pickle(),
            envelope: *self.envelope.to_bytes(),
            contacts: self
                .contacts
                .iter()
                .filter(|(_, c)| c.of.is_none())
                .map(|(id, c)| {
                    (*id, c.name.clone(), c.identity.to_bytes(), c.envelope.to_bytes(), c.spare.clone(), c.given.clone())
                })
                .collect(),
            next_contact: self.next_contact,
            groups: self.groups.iter().map(|(k, v)| (*k, v.clone())).collect(),
        };
        serde_json::to_vec(&b).expect("serializable")
    }

    /// Also returns the names of contacts who had not yet sent a spare. They
    /// are left out, and must swap cards again.
    pub fn from_backup(data: &[u8], now: u64) -> Result<(Self, Vec<String>), Error> {
        let b: Backup = serde_json::from_slice(data).map_err(|_| Error::BadState)?;
        let mut e = Self::new(&b.name);
        e.account = Account::from_pickle(b.account);
        e.envelope = Curve25519SecretKey::from_slice(&b.envelope);
        e.next_contact = b.next_contact;
        e.groups = b.groups.into_iter().collect();
        let mut lost = vec![];
        for (id, name, identity, envelope, spare, given) in b.contacts {
            let identity = Curve25519PublicKey::from_bytes(identity);
            let Some(session) = spare.as_ref().and_then(|s| {
                let once = Curve25519PublicKey::from_bytes(s.one_time);
                e.account.create_outbound_session(SessionConfig::version_1(), identity, once).ok()
            }) else {
                lost.push(name);
                continue;
            };
            let keys = PairKeys::from_spare(&spare.expect("just used").secret, true);
            let c = Contact {
                // In case they restore too, before hearing from this phone.
                given,
                restored: true,
                ..Contact::new(name, identity, Curve25519PublicKey::from_bytes(envelope), keys, Some(session))
            };
            e.contacts.insert(id, c);
            e.queue_auto(id, Body::Presence { key: e.presence }, now);
        }
        Ok((e, lost))
    }

    /// Changes when a backup made earlier would no longer do.
    pub fn backup_mark(&self) -> [u8; 32] {
        let all: Vec<_> = self.contacts.iter().filter(|(_, c)| c.of.is_none()).map(|(id, c)| (id, &c.spare, &c.given)).collect();
        mac(b"backup mark", &[&postcard::to_stdvec(&(all, &self.groups)).expect("serializable")])
    }

    /// Whether a backup made now would bring this contact back.
    pub fn is_recoverable(&self, contact: ContactId) -> bool {
        self.contacts.get(&contact).is_some_and(|c| c.spare.is_some())
    }

    /// How many post-quantum key changes this chat has been through.
    pub fn key_changes(&self, contact: ContactId) -> Option<u32> {
        self.contacts.get(&contact).map(|c| c.sending)
    }

    fn decrypt(&mut self, contact: ContactId, kind: usize, body: &[u8]) -> Option<Vec<u8>> {
        let msg = OlmMessage::from_parts(kind, body).ok()?;
        let c = self.contacts.get_mut(&contact)?;
        for i in 0..c.sessions.len() {
            if let Ok(plain) = c.sessions[i].decrypt(&msg) {
                // Answer on the session the other side is using.
                let s = c.sessions.remove(i);
                c.sessions.insert(0, s);
                return Some(plain);
            }
        }
        let OlmMessage::PreKey(first) = &msg else { return None };
        let new = self.account.create_inbound_session(SessionConfig::version_1(), c.identity, first).ok()?;
        c.sessions.insert(0, new.session);
        c.sessions.truncate(MAX_SESSIONS);
        Some(new.plaintext)
    }

    fn delivered(&mut self, token: &Token) -> Option<Event> {
        let p = self.outbox.remove(&id_of(token))?;
        if let Some(c) = self.contacts.get_mut(&p.contact).filter(|c| c.spare_sent == Some(p.msg)) {
            // They have the newest spare, so the older ones are no longer needed.
            let older = c.given.len().saturating_sub(1);
            c.given.drain(..older);
        }
        self.revision += 1;
        let contact = self.who(p.contact);
        if p.silent() || contact == ME {
            return None;
        }
        for d in self.endpoints(ME) {
            self.unsent_got.push((d, contact, p.msg));
        }
        Some(Event::Delivered { contact, id: p.msg })
    }

    // ---- Attachments ----

    fn due_downloads(&mut self, now: u64) -> Vec<Net> {
        let due = self.downloads.iter_mut().filter(|d| d.at <= now).take(FILES_IN_FLIGHT);
        due.map(|d| {
            d.at = now + FILE_TIMEOUT_SECS;
            Net::Download { id: d.file.id() }
        })
        .collect()
    }

    // ---- Time and internet ----

    /// Call every few seconds. `reach` decides how much internet work it adds.
    pub fn tick(&mut self, now: u64, reach: Reach) -> (Bytes, Vec<Net>, Vec<Event>) {
        let online = reach != Reach::Offline;
        let (mut net, mut events) = (vec![], vec![]);
        self.start_key_changes(now);
        self.give_spares(now);
        self.introduce(now);
        for (d, contact, id) in std::mem::take(&mut self.unsent_got) {
            self.queue_auto(d, Body::Got { contact, id }, now);
        }
        let mut out = std::mem::take(&mut self.unsent);
        out.extend(self.greet(now));
        out.extend(self.router.tick(now));
        self.help.tick(now);
        let h = hour(now);

        let due: Vec<Token> = self
            .opened
            .values_mut()
            .filter(|o| o.release_at.is_some_and(|t| t <= now))
            .map(|o| {
                o.release_at = None;
                o.owed = true;
                o.token
            })
            .collect();
        for token in due {
            out.extend(self.router.release(token));
        }
        if online {
            for o in self.opened.values_mut().filter(|o| o.owed) {
                o.owed = false;
                net.push(Net::Release { token: o.token });
            }
        }
        self.opened.retain(|_, o| o.expiry_hour > h);

        let expired: Vec<PacketId> = self
            .outbox
            .iter()
            .filter(|(_, p)| Packet::parse(&p.raw, now).is_none())
            .map(|(id, _)| *id)
            .collect();
        for id in expired {
            let p = self.outbox.remove(&id).unwrap();
            if let Some(c) = self.contacts.get_mut(&p.contact).filter(|c| c.spare_sent == Some(p.msg)) {
                c.spare_sent = None;
            }
            // Another device of theirs may well have it, so only the main one counts.
            if !p.silent() && self.contacts.get(&p.contact).is_some_and(|c| c.of.is_none()) {
                events.push(Event::Expired { contact: p.contact, id: p.msg });
            }
        }
        self.uploads.retain(|_, u| u.made_at + LIFETIME_HOURS as u64 * 3600 > now);
        self.after_upload.retain(|id, f| self.outbox.contains_key(id) && self.uploads.contains_key(f));

        if online {
            if reach == Reach::Internet {
                net.extend(self.due_downloads(now));
            }
            net.extend(self.internet_work(now, reach));
        }
        (self.pack(out), net, events)
    }

    /// Where messages for this phone arrive on these days, day by day.
    pub fn mailboxes(&self, days: std::ops::RangeInclusive<u64>) -> Vec<[u8; 16]> {
        let now = self.contacts.values().flat_map(|c| &c.epochs).map(|e| e.keys.recv);
        // Where contacts write first after they restored their backup.
        let spare = self.contacts.values().flat_map(|c| &c.given).map(|s| PairKeys::from_spare(s, false).recv);
        let keys: Vec<Key> = now.chain(spare).collect();
        days.flat_map(|d| keys.iter().map(move |k| mailbox(k, d))).collect()
    }

    fn internet_work(&mut self, now: u64, reach: Reach) -> Vec<Net> {
        let mut net = vec![];
        let today = now / DAY_SECS;
        let thin = reach == Reach::Satellite;
        if thin {
            if now < self.satellite_poll {
                return net;
            }
            self.satellite_poll = now + SATELLITE_POLL_SECS;
        }
        for (id, p) in &mut self.outbox {
            // Key changes, files and group lists wait for a better link.
            if thin && (p.silent() || p.raw.len() > SATELLITE_MAX_PACKET) {
                continue;
            }
            if p.posted {
                net.push(Net::Check { id: *id });
            }
            if p.post_at <= now && !self.after_upload.get(id).is_some_and(|f| self.uploads.contains_key(f)) {
                p.post_at = now + REPOST_SECS;
                let keys = self.contacts[&p.contact].send_keys();
                net.push(Net::Post { id: *id, mailbox: mailbox(&keys.send, today), raw: p.raw.clone(), alert: p.weight == Weight::Loud });
            }
        }
        for (id, u) in self.uploads.iter_mut().filter(|(_, u)| u.at <= now && !thin) {
            u.at = now + FILE_TIMEOUT_SECS;
            net.push(Net::Upload { id: *id, size: u.data.len(), readers: u.readers });
        }
        let days = today.saturating_sub(LIFETIME_HOURS as u64 / 24)..=today + 1;
        // One request for all. They come from one address, so the relay could
        // tell that they belong together anyway.
        let all = self.mailboxes(days);
        net.extend(all.chunks(MAX_ASK).map(|m| Net::Fetch { mailboxes: m.to_vec() }));
        net
    }

    // ---- Satellite modem (optional add-on hardware) ----

    /// Short texts not yet delivered, as frames for an Iridium modem. Each
    /// frame costs money, so the app calls this only when the user asks.
    pub fn satellite_frames(&mut self, now: u64) -> Vec<(PacketId, Vec<u8>)> {
        let today = now / DAY_SECS;
        self.outbox
            .iter()
            .filter(|(_, p)| !p.silent() && !p.posted)
            .filter_map(|(id, p)| {
                let to = mailbox(&self.contacts[&p.contact].send_keys().send, today);
                Some((*id, satellite::frame_packet(&to, &p.raw)?))
            })
            .collect()
    }

    /// True if this text would fit one satellite message to this contact.
    /// Checks a copy, so no key is used up.
    pub fn fits_satellite(&self, contact: ContactId, text: &str) -> bool {
        let Some(c) = self.contacts.get(&contact) else { return false };
        let l = letter(Body::Text { text: text.into(), reply_to: None }, None, None, 0);
        let plain = postcard::to_stdvec(&l).expect("serializable").len() + 4;
        let mut copy = Session::from_pickle(c.sessions[0].pickle());
        let Ok(m) = copy.encrypt(vec![0; plain]) else { return false };
        build(c.send_keys(), 0, &m.to_parts().1, 0).is_some_and(|(_, raw)| raw.len() <= satellite::MAX_PACKET)
    }

    /// Says so once for each text or file, and not for reactions and the like.
    pub fn on_posted(&mut self, id: PacketId) -> Option<Event> {
        let p = self.outbox.get_mut(&id)?;
        let first = !std::mem::replace(&mut p.posted, true);
        let (contact, id, loud) = (p.contact, p.msg, p.weight == Weight::Loud);
        let contact = self.who(contact);
        (first && loud && contact != ME).then_some(Event::Sent { contact, id })
    }

    /// From here on everything goes through another relay, which has none of
    /// what was posted to the last one.
    pub fn on_new_relay(&mut self, now: u64) {
        for p in self.outbox.values_mut() {
            (p.posted, p.post_at) = (false, now);
        }
    }

    /// Tries again much sooner than if the relay had lost it.
    pub fn on_post_failed(&mut self, id: PacketId, now: u64) {
        if let Some(p) = self.outbox.get_mut(&id) {
            p.post_at = p.post_at.min(now + INTERNET_DELAY_SECS);
        }
    }

    pub fn upload_data(&self, id: &BlobId) -> Option<&Vec<u8>> {
        self.uploads.get(id).map(|u| &u.data)
    }

    /// The message about it goes out at the next tick.
    pub fn on_uploaded(&mut self, id: &BlobId) {
        self.uploads.remove(id);
    }

    pub fn on_upload_failed(&mut self, id: &BlobId, now: u64) {
        if let Some(u) = self.uploads.get_mut(id) {
            u.at = now + FILE_RETRY_SECS;
        }
    }

    pub fn on_downloaded(&mut self, id: &BlobId, sealed: &[u8], now: u64) -> Option<Event> {
        let d = self.downloads.iter().position(|d| d.file.id() == *id)?;
        let Some(data) = self.downloads[d].file.open(sealed) else {
            self.on_download_failed(id, now);
            return None;
        };
        let file = self.downloads.remove(d).file;
        let warnings = scan::file(&file.name, &file.mime, Some(&data));
        Some(Event::FileReady { file, data, warnings })
    }

    pub fn on_download_failed(&mut self, id: &BlobId, now: u64) {
        if let Some(d) = self.downloads.iter_mut().find(|d| d.file.id() == *id) {
            // Up to half an hour, for a file that may be gone.
            d.at = now + (FILE_RETRY_SECS << d.fails.min(8));
            d.fails += 1;
        }
    }

    pub fn on_fetched(&mut self, raw: &[u8], now: u64) -> Vec<Event> {
        self.open_packet(raw, now)
    }

    pub fn on_token(&mut self, token: Token) -> (Bytes, Option<Event>) {
        let out = self.router.release(token);
        (self.pack(out), self.delivered(&token))
    }

    /// Encrypted files not uploaded yet. Save them beside `export()`.
    pub fn uploads(&self) -> impl Iterator<Item = (&BlobId, &Vec<u8>)> {
        self.uploads.iter().map(|(id, u)| (id, &u.data))
    }

    pub fn restore_upload(&mut self, id: BlobId, data: Vec<u8>, now: u64) {
        self.uploads.insert(id, Upload { data, made_at: now, at: now, readers: 0 });
    }

    /// Packets this phone carries for other people. Save them beside
    /// `export()`, which holds only its own.
    pub fn carried_for_others(&self) -> impl Iterator<Item = &Vec<u8>> {
        self.router.carried_for_others()
    }

    pub fn restore_carried(&mut self, raw: Vec<u8>, now: u64) {
        self.router.insert(raw, false, now);
    }

    pub fn is_admin(&self, group: &GroupId) -> bool {
        self.groups.get(group).is_some_and(|g| g.admin == self.me())
    }

    // ---- Storage ----

    /// Everything needed to restart, encrypted. Keep `key` in the phone's
    /// hardware-backed keystore.
    pub fn export(&self, key: &Key) -> Vec<u8> {
        let saved = Saved {
            name: self.name.clone(),
            account: self.account.pickle(),
            envelope: *self.envelope.to_bytes(),
            presence: self.presence,
            invites: self.invites.clone(),
            contacts: self
                .contacts
                .iter()
                .map(|(id, c)| {
                    let s = SavedContact {
                        name: c.name.clone(),
                        identity: c.identity.to_bytes(),
                        envelope: c.envelope.to_bytes(),
                        epochs: c.epochs.clone(),
                        sending: c.sending,
                        offer: c.offer.clone(),
                        last_change: c.last_change,
                        sessions: c.sessions.iter().map(Session::pickle).collect(),
                        presence: c.presence,
                        spare: c.spare.clone(),
                        given: c.given.clone(),
                        spare_sent: c.spare_sent,
                        restored: c.restored,
                        of: c.of,
                        stock: c.stock.clone(),
                        met: c.met.clone(),
                        gone: c.gone,
                        waiting: c.waiting.clone(),
                    };
                    (*id, s)
                })
                .collect(),
            next_contact: self.next_contact,
            outbox: self.outbox.iter().map(|(k, v)| (*k, v.clone())).collect(),
            opened: self.opened.iter().map(|(k, v)| (*k, v.clone())).collect(),
            downloads: self.downloads.iter().map(|d| d.file.clone()).collect(),
            groups: self.groups.iter().map(|(k, v)| (*k, v.clone())).collect(),
            early: self.early.clone(),
            next_device: self.next_device,
            main: self.main.clone(),
            linking: self.linking,
            unmet: self.unmet.clone(),
        };
        let plain = serde_json::to_vec(&saved).expect("serializable");
        let mut nonce = [0u8; 24];
        OsRng.fill_bytes(&mut nonce);
        let sealed =
            XChaCha20Poly1305::new(key.into()).encrypt(&nonce.into(), &plain[..]).expect("in-memory seal");
        [nonce.to_vec(), sealed].concat()
    }

    pub fn import(data: &[u8], key: &Key, now: u64) -> Result<Self, Error> {
        let (nonce, sealed) = data.split_at_checked(24).ok_or(Error::BadState)?;
        let nonce: [u8; 24] = nonce.try_into().unwrap();
        let plain =
            XChaCha20Poly1305::new(key.into()).decrypt(&nonce.into(), sealed).map_err(|_| Error::BadState)?;
        let s: Saved = serde_json::from_slice(&plain).map_err(|_| Error::BadState)?;
        let mut e = Self::new(&s.name);
        e.account = Account::from_pickle(s.account);
        e.envelope = Curve25519SecretKey::from_slice(&s.envelope);
        e.presence = s.presence;
        e.invites = s.invites.into_iter().collect();
        e.next_contact = s.next_contact;
        e.outbox = s.outbox.into_iter().collect();
        e.opened = s.opened.into_iter().collect();
        e.groups = s.groups.into_iter().collect();
        e.early = s.early;
        e.next_device = s.next_device.max(FIRST_DEVICE);
        e.main = s.main;
        e.linking = s.linking;
        e.unmet = s.unmet;
        for file in s.downloads {
            e.downloads.push(Download { file, at: 0, fails: 0 });
        }
        for (id, c) in s.contacts {
            e.contacts.insert(
                id,
                Contact {
                    name: c.name,
                    identity: Curve25519PublicKey::from_bytes(c.identity),
                    envelope: Curve25519PublicKey::from_bytes(c.envelope),
                    epochs: c.epochs,
                    sending: c.sending,
                    offer: c.offer,
                    last_change: c.last_change,
                    sessions: c.sessions.into_iter().map(Session::from_pickle).collect(),
                    presence: c.presence,
                    last_near: 0,
                    spare: c.spare,
                    given: c.given,
                    spare_sent: c.spare_sent,
                    restored: c.restored,
                    of: c.of,
                    stock: c.stock,
                    met: c.met,
                    gone: c.gone,
                    waiting: c.waiting,
                },
            );
        }
        for p in e.outbox.values() {
            e.router.insert(p.raw.clone(), true, now);
        }
        Ok(e)
    }

    /// Lets tests act as a dishonest group member.
    #[doc(hidden)]
    pub fn send_as_group_member_for_tests(&mut self, to: ContactId, g: GroupId, body: Body, now: u64) -> Bytes {
        self.send_all(&[to], letter(body, Some(g), None, now), now).unwrap_or_default()
    }

    /// Packets held for anyone, this phone's own included.
    pub fn carrying(&self) -> usize {
        self.router.carrying()
    }
}

/// Largest message body that still fits the biggest packet once encrypted.
pub const MAX_BODY: usize = 2800;

/// The only place that makes a `Message` event, so none skips the scan.
fn message(contact: ContactId, letter: Letter) -> Event {
    let warnings = match &letter.body {
        Body::Text { text, .. } | Body::Edit { text, .. } => scan::text(text),
        Body::File { file, caption } => [scan::text(caption), scan::file(&file.name, &file.mime, None)].concat(),
        Body::Profile { bio, .. } => scan::text(bio),
        _ => vec![],
    };
    Event::Message { contact, letter, warnings }
}

fn letter(body: Body, group: Option<GroupId>, vanish_secs: Option<u32>, now: u64) -> Letter {
    Letter { id: OsRng.r#gen(), sent_at: now, group, vanish_secs, body }
}

/// Who a card for a new contact says it is from.
pub fn card_name(invite: &str) -> Option<String> {
    parse_card(invite).ok().filter(|c| c.reply_to.is_none()).map(|c| c.name.chars().take(64).collect())
}

fn parse_card(text: &str) -> Result<Card, Error> {
    let raw = text.trim().strip_prefix(CARD_PREFIX).ok_or(Error::BadCard)?;
    postcard::from_bytes(&B64.decode(raw).map_err(|_| Error::BadCard)?).map_err(|_| Error::BadCard)
}

#[derive(Serialize, Deserialize)]
struct SavedContact {
    name: String,
    identity: [u8; 32],
    envelope: [u8; 32],
    epochs: Vec<Epoch>,
    sending: u32,
    offer: Option<PqOffer>,
    last_change: u64,
    sessions: Vec<SessionPickle>,
    presence: Option<Key>,
    #[serde(default)]
    spare: Option<Spare>,
    #[serde(default)]
    given: Vec<Key>,
    #[serde(default)]
    spare_sent: Option<MsgId>,
    #[serde(default)]
    restored: bool,
    #[serde(default)]
    of: Option<ContactId>,
    #[serde(default)]
    stock: Vec<[u8; 32]>,
    #[serde(default)]
    met: Vec<ContactId>,
    #[serde(default)]
    gone: bool,
    #[serde(default)]
    waiting: Vec<Letter>,
}

type BackupContact = (ContactId, String, [u8; 32], [u8; 32], Option<Spare>, Vec<Key>);

#[derive(Serialize, Deserialize)]
struct Backup {
    name: String,
    account: AccountPickle,
    envelope: Key,
    contacts: Vec<BackupContact>,
    next_contact: ContactId,
    groups: Vec<(GroupId, Group)>,
}

#[derive(Serialize, Deserialize)]
struct Saved {
    name: String,
    account: AccountPickle,
    envelope: Key,
    presence: Key,
    #[serde(with = "pairs")]
    invites: HashMap<[u8; 16], (Key, u64)>,
    contacts: Vec<(ContactId, SavedContact)>,
    next_contact: ContactId,
    outbox: Vec<(PacketId, Pending)>,
    opened: Vec<(PacketId, Opened)>,
    downloads: Vec<Attachment>,
    groups: Vec<(GroupId, Group)>,
    early: Vec<(ContactId, Letter)>,
    #[serde(default)]
    next_device: ContactId,
    #[serde(default)]
    main: Option<Main>,
    #[serde(default)]
    linking: Option<ContactId>,
    #[serde(default)]
    unmet: Vec<Letter>,
}

/// JSON cannot use byte arrays as map keys.
mod pairs {
    use super::*;
    type M = HashMap<[u8; 16], (Key, u64)>;
    pub fn serialize<S: serde::Serializer>(m: &M, s: S) -> Result<S::Ok, S::Error> {
        m.iter().collect::<Vec<_>>().serialize(s)
    }
    pub fn deserialize<'de, D: serde::Deserializer<'de>>(d: D) -> Result<M, D::Error> {
        Ok(Vec::<([u8; 16], (Key, u64))>::deserialize(d)?.into_iter().collect())
    }
}
