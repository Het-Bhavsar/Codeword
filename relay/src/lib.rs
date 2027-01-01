//! A mailbox relay. It stores encrypted packets and file pieces under random
//! names for 72 hours, keeps everything in memory and logs nothing. It has no
//! accounts and cannot tell who a mailbox belongs to.
//!
//! PUT  /m/{mailbox}   store a packet      GET /m/{mailbox}  list its packets
//! POST /r             reveal a token      GET /r/{id}       fetch a token
//! PUT  /b/{id}        store a file piece  GET /b/{id}       fetch a file piece

use mesh_core::attachment::PIECE;
use mesh_core::crypto::{PacketId, Token, id_of};
use mesh_core::satellite;
use mesh_core::packet::{LIFETIME_HOURS, Packet, SIZES};
use std::collections::{BTreeMap, HashMap};
use std::io::Read;
use std::sync::{Arc, Mutex};
use tiny_http::{Method, Request, Response, Server};

const MAX_PER_MAILBOX: usize = 200;
const MAX_BYTES: usize = 1 << 30;
const LIFETIME: u64 = LIFETIME_HOURS as u64 * 3600;
type Name = [u8; 16];

#[derive(Default)]
pub struct Store {
    mail: HashMap<Name, BTreeMap<PacketId, (Vec<u8>, u64)>>,
    at: HashMap<PacketId, Name>,
    tokens: HashMap<PacketId, (Token, u64)>,
    blobs: HashMap<Name, (Vec<u8>, u64)>,
    bytes: usize,
}

impl Store {
    pub fn put(&mut self, mailbox: Name, raw: Vec<u8>, now: u64) -> bool {
        let Some(id) = Packet::parse(&raw, now).map(|p| p.id()) else { return false };
        if self.tokens.contains_key(&id) || self.at.contains_key(&id) {
            return true;
        }
        let used = self.mail.get(&mailbox).map_or(0, BTreeMap::len);
        if used >= MAX_PER_MAILBOX || self.bytes + raw.len() > MAX_BYTES {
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
        if data.len() != PIECE + 16 || self.bytes + data.len() > MAX_BYTES || self.blobs.contains_key(&id) {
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

fn unhex(s: &str) -> Option<Name> {
    if s.len() != 32 || !s.is_ascii() {
        return None;
    }
    let mut out = Name::default();
    for (i, o) in out.iter_mut().enumerate() {
        *o = u8::from_str_radix(&s[i * 2..i * 2 + 2], 16).ok()?;
    }
    Some(out)
}

pub fn serve(server: &Server, store: &Arc<Mutex<Store>>, clock: impl Fn() -> u64) {
    let mut cleaned = clock();
    for mut req in server.incoming_requests() {
        let now = clock();
        if now >= cleaned + 600 {
            store.lock().unwrap().clean(now);
            cleaned = now;
        }
        let (code, body) = handle(&mut req, store, now).unwrap_or((400, vec![]));
        let _ = req.respond(Response::from_data(body).with_status_code(code));
    }
}

fn handle(req: &mut Request, store: &Mutex<Store>, now: u64) -> Option<(u16, Vec<u8>)> {
    let limit = (PIECE + 16).max(SIZES[SIZES.len() - 1]) as u64 + 1;
    let mut body = vec![];
    req.as_reader().take(limit).read_to_end(&mut body).ok()?;
    let url = req.url().to_string();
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
