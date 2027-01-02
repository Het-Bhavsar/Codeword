//! One person on several devices.
//!
//! Every device has keys of its own, and no message key is ever shared. To the
//! engine each of a person's extra devices is one more contact with `of` set
//! to the person it belongs to, or to `ME` for this person's own. Messages are
//! encrypted once for each device, so one that is removed reads nothing more.
//!
//! The phone that made the account is the main one. Only it adds people and
//! links devices. It introduces each device to each contact by giving both
//! ends the same fresh secret over the chats it already has with them, so
//! nobody has to scan anything again, and safety numbers stay the same.

use super::*;

/// Stands for this person in `Contact::of`.
pub const ME: ContactId = 0;
pub const MAX_DEVICES: usize = 4;
/// Numbers from here on are devices, so they never meet those of people.
pub(super) const FIRST_DEVICE: ContactId = 1 << 32;
/// One-time keys that a device leaves with the main phone.
const STOCK: usize = 60;

/// The account a linked device belongs to.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub(super) struct Main {
    pub identity: [u8; 32],
    pub envelope: [u8; 32],
}

/// The other end of an introduction. One side has `first`, a one-time key of
/// the other, and writes first. The other side waits for that.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Peer2 {
    pub(super) identity: [u8; 32],
    pub(super) envelope: [u8; 32],
    pub(super) secret: Key,
    pub(super) first: Option<[u8; 32]>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Device {
    pub id: ContactId,
    pub name: String,
    /// Has been in touch since it was linked.
    pub is_ready: bool,
    pub is_main: bool,
}

impl Engine {
    pub fn is_linked_device(&self) -> bool {
        self.main.is_some()
    }

    /// The identity that other people know this person by.
    pub(super) fn me(&self) -> [u8; 32] {
        self.main.as_ref().map_or_else(|| self.account.curve25519_key().to_bytes(), |m| m.identity)
    }

    /// The person behind a contact or one of their devices.
    pub(super) fn who(&self, endpoint: ContactId) -> ContactId {
        self.contacts.get(&endpoint).and_then(|c| c.of).unwrap_or(endpoint)
    }

    /// Everywhere a person reads their messages.
    pub(super) fn endpoints(&self, person: ContactId) -> Vec<ContactId> {
        self.contacts.iter().filter(|(id, c)| !c.gone && (**id == person || c.of == Some(person))).map(|(id, _)| *id).collect()
    }

    /// This person's other devices.
    pub fn devices(&self) -> Vec<Device> {
        self.endpoints(ME)
            .into_iter()
            .map(|id| {
                let c = &self.contacts[&id];
                let is_main = self.main.as_ref().is_some_and(|m| m.identity == c.identity.to_bytes());
                Device { id, name: c.name.clone(), is_ready: c.presence.is_some(), is_main }
            })
            .collect()
    }

    pub(super) fn only_main(&self) -> Result<(), Error> {
        if self.main.is_some() { Err(Error::NotMain) } else { Ok(()) }
    }

    /// On the main phone: reads the new device's invitation, and gives the
    /// answer for it to scan.
    pub fn link_device(&mut self, invite: &str, now: u64) -> Result<(ContactId, String), Error> {
        self.only_main()?;
        if self.endpoints(ME).len() >= MAX_DEVICES {
            return Err(Error::TooMany);
        }
        let (id, answer) = self.accept_as(invite, Some(ME), now)?;
        let hello = Body::Linked { envelope: Curve25519PublicKey::from(&self.envelope).to_bytes(), name: self.name.clone() };
        self.queue_auto(id, hello, now);
        for (g, group) in self.groups.clone() {
            self.mirror_to(&[id], ME, &letter(Body::GroupInfo { group }, Some(g), None, now), now);
        }
        Ok((id, answer))
    }

    /// On the new device: reads the main phone's answer. It has the account
    /// once `Event::Linked` comes.
    pub fn finish_link(&mut self, answer: &str, now: u64) -> Result<ContactId, Error> {
        if !self.contacts.is_empty() || self.main.is_some() {
            return Err(Error::NotEmpty);
        }
        self.finish_as(answer, Some(ME), now)
    }

    /// Takes a device off the account. It wipes itself when it hears of this.
    /// Everyone else stops writing to it as they hear.
    pub fn unlink(&mut self, device: ContactId, now: u64) -> Result<(), Error> {
        self.only_main()?;
        let c = self.contacts.get_mut(&device).filter(|c| c.of == Some(ME) && !c.gone).ok_or(Error::UnknownContact)?;
        c.gone = true;
        let identity = c.identity.to_bytes();
        // Nothing written for it earlier should still reach it.
        self.outbox.retain(|_, p| p.contact != device);
        self.queue_auto(device, Body::Unlinked, now);
        self.tell_all(Body::Gone { identity }, now);
        self.new_presence(now);
        Ok(())
    }

    /// To every device of everyone, this person's own included.
    fn tell_all(&mut self, body: Body, now: u64) {
        let all: Vec<ContactId> = self.contacts.iter().filter(|(_, c)| !c.gone).map(|(id, _)| *id).collect();
        for id in all {
            self.queue_auto(id, body.clone(), now);
        }
    }

    pub(super) fn new_presence(&mut self, now: u64) {
        self.presence = random_key();
        self.tell_all(Body::Presence { key: self.presence }, now);
    }

    /// Forgets a contact or device, and everything waiting to go to it.
    pub(super) fn drop_endpoint(&mut self, id: ContactId) {
        self.contacts.remove(&id);
        self.outbox.retain(|_, p| p.contact != id);
        self.early.retain(|(c, _)| *c != id);
        for c in self.contacts.values_mut() {
            c.met.retain(|m| *m != id);
        }
        for p in self.peers.values_mut().filter(|p| p.known == Some(id)) {
            p.known = None;
        }
    }

    /// Drops someone's extra devices, and lets this person's own know.
    pub(super) fn drop_devices_of(&mut self, person: ContactId, now: u64) {
        let extra: Vec<ContactId> = self.contacts.iter().filter(|(_, c)| c.of == Some(person)).map(|(id, _)| *id).collect();
        for id in extra {
            let identity = self.contacts[&id].identity.to_bytes();
            self.drop_endpoint(id);
            if self.main.is_none() {
                for d in self.endpoints(ME) {
                    self.queue_auto(d, Body::Gone { identity }, now);
                }
            }
        }
    }

    // ---- Introductions ----

    /// Runs on every tick of the main phone, and does what is still missing.
    pub(super) fn introduce(&mut self, now: u64) {
        let done: Vec<ContactId> = self
            .contacts
            .iter()
            .filter(|(id, c)| c.gone && !self.outbox.values().any(|p| p.contact == **id))
            .map(|(id, _)| *id)
            .collect();
        done.into_iter().for_each(|id| self.drop_endpoint(id));
        if self.main.is_some() {
            return;
        }
        let me = self.me();
        for d in self.endpoints(ME) {
            let missing: Vec<ContactId> = self
                .contacts
                .iter()
                .filter(|(id, c)| {
                    !c.gone
                        && !self.contacts[&d].met.contains(id)
                        && match c.of {
                            None => true,
                            // Own devices meet once, and not themselves.
                            Some(ME) => **id > d,
                            // Two people's extra devices: only one of the two
                            // main phones introduces them, or it would happen twice.
                            Some(p) => self.contacts.get(&p).is_some_and(|p| me < p.identity.to_bytes()),
                        }
                })
                .map(|(id, _)| *id)
                .collect();
            for x in missing {
                let Some(first) = self.contacts.get_mut(&d).unwrap().stock.pop() else { break };
                self.introduce_two(d, x, first, now);
            }
        }
    }

    fn introduce_two(&mut self, d: ContactId, x: ContactId, first: [u8; 32], now: u64) {
        self.contacts.get_mut(&d).unwrap().met.push(x);
        let secret = random_key();
        let card = |c: &Contact, first| Peer2 { identity: c.identity.to_bytes(), envelope: c.envelope.to_bytes(), secret, first };
        let (device, other) = (card(&self.contacts[&d], Some(first)), card(&self.contacts[&x], None));
        let (name, of) = (self.contacts[&x].name.clone(), self.contacts[&x].of);
        let to_x = if of == Some(ME) {
            Body::Endpoint { id: d, of, name: self.contacts[&d].name.clone(), peer: device }
        } else {
            Body::Device { peer: device }
        };
        self.queue_auto(x, to_x, now);
        self.queue_auto(d, Body::Endpoint { id: x, of, name, peer: other }, now);
    }

    fn meet(&mut self, id: ContactId, of: Option<ContactId>, name: String, p: Peer2, now: u64) {
        let identity = Curve25519PublicKey::from_bytes(p.identity);
        if identity == self.account.curve25519_key() {
            return;
        }
        // Met before: their phone was restored, so the old keys are dead.
        let known = self.contacts.iter().find(|(_, c)| c.identity == identity).map(|(id, _)| *id);
        let (id, presence) = match known {
            Some(k) if self.contacts[&k].of != of => return,
            Some(k) => (k, self.contacts[&k].presence),
            None if of.is_none() => (id, None),
            None => (self.new_device_id(), None),
        };
        let session = match p.first {
            None => None,
            Some(once) => {
                let once = Curve25519PublicKey::from_bytes(once);
                match self.account.create_outbound_session(SessionConfig::version_1(), identity, once) {
                    Ok(s) => Some(s),
                    Err(_) => return,
                }
            }
        };
        let writes = session.is_some();
        self.outbox.retain(|_, p| p.contact != id);
        let c = Contact {
            presence,
            of,
            ..Contact::new(
                name.chars().take(64).collect(),
                identity,
                Curve25519PublicKey::from_bytes(p.envelope),
                PairKeys::from_spare(&p.secret, writes),
                session,
            )
        };
        self.contacts.insert(id, c);
        self.queue_auto(id, Body::Presence { key: self.presence }, now);
    }

    pub(super) fn new_device_id(&mut self) -> ContactId {
        self.next_device += 1;
        self.next_device - 1
    }

    // ---- Receiving ----

    /// News from a contact's main phone about their other devices.
    pub(super) fn on_device(&mut self, from: ContactId, body: &Body, now: u64) {
        if self.contacts[&from].of.is_some() {
            return;
        }
        match body {
            Body::Device { peer } if self.endpoints(from).len() <= MAX_DEVICES && peer.first.is_some() => {
                let name = self.contacts[&from].name.clone();
                // Asked for a device id, because `of` is set.
                self.meet(0, Some(from), name, peer.clone(), now);
            }
            Body::Gone { identity } => {
                let gone = self.contacts.iter().find(|(_, c)| c.identity.as_bytes() == identity && c.of == Some(from)).map(|(id, _)| *id);
                if let Some(id) = gone {
                    self.drop_endpoint(id);
                    self.new_presence(now);
                }
            }
            _ => {}
        }
    }

    /// Anything from another device of this person.
    pub(super) fn on_own(&mut self, from: ContactId, l: Letter, now: u64) -> Vec<Event> {
        let identity = self.contacts[&from].identity.to_bytes();
        let from_main = self.main.as_ref().is_some_and(|m| m.identity == identity);
        match l.body {
            Body::Linked { envelope, name } if self.main.is_none() && self.linking == Some(from) => {
                self.linking = None;
                self.main = Some(Main { identity, envelope });
                self.contacts.get_mut(&from).unwrap().name = "Main phone".into();
                self.name = name.chars().take(64).collect();
                let keys = (0..STOCK).map(|_| self.new_one_time()).collect();
                self.queue_auto(from, Body::Stock(keys), now);
                vec![Event::Linked]
            }
            Body::Stock(keys) if self.main.is_none() => {
                let stock = &mut self.contacts.get_mut(&from).unwrap().stock;
                stock.extend(keys);
                stock.truncate(2 * STOCK);
                vec![]
            }
            Body::Endpoint { id, of, ref name, ref peer } if from_main => {
                match of {
                    // A contact's device. The main phone numbers people the
                    // same way on all devices, so this finds the person.
                    Some(p) if p != ME && !self.contacts.get(&p).is_some_and(|c| c.of.is_none()) => {
                        if self.unmet.len() < 500 {
                            self.unmet.push(l);
                        }
                        return vec![];
                    }
                    None if id == ME || id >= FIRST_DEVICE => return vec![],
                    _ => {}
                }
                let (name, peer) = (name.clone(), peer.clone());
                if peer.first.is_none() {
                    let key = self.new_one_time();
                    self.queue_auto(from, Body::Stock(vec![key]), now);
                }
                self.meet(id, of, name, peer, now);
                let mut events = vec![Event::PeopleChanged];
                for l in std::mem::take(&mut self.unmet) {
                    events.extend(self.on_own(from, l, now));
                }
                // They may have written before this device knew them.
                let held: Vec<Vec<u8>> = self.router.carried_for_others().cloned().collect();
                events.extend(held.iter().flat_map(|raw| self.open_packet(raw, now)));
                events
            }
            Body::Gone { identity } if from_main => {
                let Some(id) = self.contacts.iter().find(|(id, c)| c.identity.as_bytes() == &identity && **id != from).map(|(id, _)| *id)
                else {
                    return vec![];
                };
                self.drop_devices_of(id, now);
                self.drop_endpoint(id);
                self.new_presence(now);
                vec![Event::PeopleChanged]
            }
            Body::Unlinked if from_main => vec![Event::Unlinked],
            Body::Got { contact, id } => vec![Event::Delivered { contact, id }],
            Body::Share { data } => vec![Event::Shared { data }],
            Body::History { file } if from_main && file.is_sane() => {
                self.download(&file);
                vec![Event::History { file }]
            }
            Body::Mine { contact, body } => self.on_mine(contact, Letter { body: *body, ..l }),
            _ => vec![],
        }
    }

    /// Something this person did on another device.
    fn on_mine(&mut self, contact: ContactId, l: Letter) -> Vec<Event> {
        match (&l.body, l.group) {
            (Body::GroupInfo { group }, Some(id)) => {
                if self.groups.get(&id).is_some_and(|g| g.revision > group.revision) {
                    return vec![];
                }
                self.groups.insert(id, group.clone());
                vec![Event::GroupChanged { group: id }]
            }
            (Body::GroupLeave, Some(id)) => {
                self.groups.remove(&id);
                vec![Event::GroupChanged { group: id }]
            }
            (Body::File { file, .. }, _) if file.is_sane() => {
                self.download(&file.clone());
                vec![Event::Mine { contact, letter: l }]
            }
            _ => vec![Event::Mine { contact, letter: l }],
        }
    }

    // ---- Sending ----

    /// Shows this person's other devices what was sent from here.
    pub(super) fn mirror(&mut self, contact: ContactId, l: &Letter, now: u64) {
        self.mirror_to(&self.endpoints(ME), contact, l, now);
    }

    fn mirror_to(&mut self, to: &[ContactId], contact: ContactId, l: &Letter, now: u64) {
        for d in to {
            let copy = Letter { body: Body::Mine { contact, body: Box::new(l.body.clone()) }, ..l.clone() };
            if let Ok(out) = self.queue(*d, copy, now) {
                self.unsent.extend(out);
            }
        }
    }

    /// For the app's own use between this person's devices.
    pub fn share(&mut self, data: &str, now: u64) {
        for d in self.endpoints(ME) {
            self.queue_auto(d, Body::Share { data: data.into() }, now);
        }
    }

    /// The app's saved chats, for a device that was just linked.
    pub fn send_history(&mut self, device: ContactId, data: &[u8], now: u64) -> Result<(), Error> {
        self.only_main()?;
        if !self.endpoints(ME).contains(&device) {
            return Err(Error::UnknownContact);
        }
        let file = self.attach("history", "application/json", data, now)?;
        self.queue_auto(device, Body::History { file }, now);
        Ok(())
    }
}
