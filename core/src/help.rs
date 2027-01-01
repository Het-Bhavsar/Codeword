//! Calls for help. Unlike everything else here these are public on purpose:
//! every phone in range reads them, shows them and passes them on.
//!
//! Each call has a key of its own, made for that call and then thrown away. It
//! lets only the caller end the call, and says nothing about who they are. The
//! name is whatever they typed, so nobody should trust it.

use crate::router::LinkId;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use vodozemac::{Ed25519PublicKey, Ed25519SecretKey, Ed25519Signature};

/// How long a call lasts, unless it is ended before.
pub const LIFE_SECS: u64 = 30 * 60;
/// How wrong another phone's clock may be.
const CLOCK_SECS: u64 = 10 * 60;
const MAX_HOPS: u8 = 8;
const MAX_NAME: usize = 64;
const MAX_PLACE: usize = 240;
const MAX_RAW: usize = 512;
/// Most notices a phone keeps and passes on at once.
const MAX_HELD: usize = 40;
/// Most new notices taken from one neighbour in ten minutes, so that one bad
/// phone cannot fill everyone's screen.
const MAX_PER_LINK: u32 = 10;

pub type CallId = [u8; 32];

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub enum Kind {
    Call,
    /// The caller is fine now.
    Over,
    /// Someone is on their way to this call.
    Coming(CallId),
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Notice {
    pub id: CallId,
    pub at: u64,
    pub kind: Kind,
    /// What is wrong, from a list in the app.
    pub reason: u8,
    pub name: String,
    pub place: String,
}

struct Held {
    notice: Notice,
    signed: Vec<u8>,
    hops: u8,
    mine: bool,
}

#[derive(Default)]
pub struct Board {
    held: BTreeMap<CallId, Held>,
    /// The key of this phone's own call.
    key: Option<Ed25519SecretKey>,
    taken: BTreeMap<LinkId, (u64, u32)>,
}

fn sign(key: &Ed25519SecretKey, n: &Notice) -> Vec<u8> {
    let mut raw = postcard::to_stdvec(n).expect("serializable");
    raw.splice(0..0, key.sign(&raw).to_bytes());
    raw
}

fn open(signed: &[u8], now: u64) -> Option<Notice> {
    let (sig, raw) = signed.split_at_checked(64)?;
    let n: Notice = postcard::from_bytes(raw).ok()?;
    let fits = n.name.len() <= MAX_NAME && n.place.len() <= MAX_PLACE;
    let current = n.at <= now + CLOCK_SECS && now < n.at.checked_add(LIFE_SECS)?;
    let key = Ed25519PublicKey::from_slice(&n.id).ok()?;
    (fits && current && key.verify(raw, &Ed25519Signature::from_slice(sig).ok()?).is_ok()).then_some(n)
}

/// Cuts at a whole letter.
fn cut(s: &str, max: usize) -> String {
    let clean: String = s.chars().map(|c| if c.is_control() { ' ' } else { c }).collect();
    let mut end = clean.len().min(max);
    while !clean.is_char_boundary(end) {
        end -= 1;
    }
    clean[..end].trim().into()
}

impl Board {
    /// Starts a call, and ends an earlier one. Send both results to everyone.
    pub fn call(&mut self, reason: u8, name: &str, place: &str, now: u64) -> Vec<Vec<u8>> {
        let mut out: Vec<_> = self.over(now).into_iter().collect();
        let key = Ed25519SecretKey::new();
        out.push(self.add(&key, Kind::Call, reason, name, place, now));
        self.key = Some(key);
        out
    }

    fn add(&mut self, key: &Ed25519SecretKey, kind: Kind, reason: u8, name: &str, place: &str, now: u64) -> Vec<u8> {
        let notice = Notice {
            id: *key.public_key().as_bytes(),
            at: now,
            kind,
            reason,
            name: cut(name, MAX_NAME),
            place: cut(place, MAX_PLACE),
        };
        let signed = sign(key, &notice);
        let raw = [&[MAX_HOPS][..], &signed].concat();
        self.held.insert(notice.id, Held { notice, signed, hops: MAX_HOPS, mine: true });
        raw
    }

    /// Ends this phone's own call.
    pub fn over(&mut self, now: u64) -> Option<Vec<u8>> {
        let key = self.key.take()?;
        let was = self.held.get(key.public_key().as_bytes())?.notice.clone();
        Some(self.add(&key, Kind::Over, was.reason, &was.name, "", now.max(was.at)))
    }

    /// Tells the caller that someone is on their way.
    pub fn coming(&mut self, call: CallId, name: &str, now: u64) -> Option<Vec<u8>> {
        let open = self.held.get(&call).is_some_and(|h| h.notice.kind == Kind::Call && !h.mine);
        let told = self.held.values().any(|h| h.mine && h.notice.kind == Kind::Coming(call));
        (open && !told).then(|| self.add(&Ed25519SecretKey::new(), Kind::Coming(call), 0, name, "", now))
    }

    /// Gives what to pass on, and the notice if it is news.
    pub fn on_frame(&mut self, link: LinkId, raw: &[u8], now: u64) -> Option<(Option<Vec<u8>>, Notice)> {
        let (hops, signed) = raw.split_first().filter(|_| raw.len() <= MAX_RAW)?;
        let notice = open(signed, now)?;
        let old = self.held.get(&notice.id);
        // The first version counts, and only its end may replace it.
        if old.is_some_and(|h| h.mine || h.notice.kind != Kind::Call || notice.kind != Kind::Over) {
            return None;
        }
        if old.is_none() {
            let t = self.taken.entry(link).or_default();
            if now >= t.0 + 600 {
                *t = (now, 0);
            }
            t.1 += 1;
            if t.1 > MAX_PER_LINK || self.held.len() >= MAX_HELD {
                return None;
            }
        }
        let hops = hops.saturating_sub(1).min(MAX_HOPS - 1);
        let pass = (hops > 0).then(|| [&[hops][..], signed].concat());
        self.held.insert(notice.id, Held { notice: notice.clone(), signed: signed.to_vec(), hops, mine: false });
        Some((pass, notice))
    }

    /// For a phone that has just come into range.
    pub fn all(&self) -> Vec<Vec<u8>> {
        self.held.values().filter(|h| h.hops > 0).map(|h| [&[h.hops][..], &h.signed].concat()).collect()
    }

    pub fn tick(&mut self, now: u64) {
        self.held.retain(|_, h| now < h.notice.at + LIFE_SECS);
        self.taken.retain(|_, t| now < t.0 + 600);
        if self.key.as_ref().is_some_and(|k| !self.held.contains_key(k.public_key().as_bytes())) {
            self.key = None;
        }
    }

    /// Calls going on: the notice, whether it is this phone's own, and the
    /// names of those on their way.
    pub fn open_calls(&self) -> Vec<(&Notice, bool, Vec<&str>)> {
        self.held
            .values()
            .filter(|h| h.notice.kind == Kind::Call)
            .map(|h| {
                let to = Kind::Coming(h.notice.id);
                let who = self.held.values().filter(|c| c.notice.kind == to).map(|c| c.notice.name.as_str()).collect();
                (&h.notice, h.mine, who)
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const T: u64 = 1_800_000_000;

    #[test]
    fn only_the_caller_can_end_or_change_a_call() {
        let (mut a, mut b) = (Board::default(), Board::default());
        let raw = a.call(1, "Asha", "Roof", T).remove(0);
        let (pass, n) = b.on_frame(1, &raw, T).unwrap();
        assert_eq!((pass.unwrap()[0], n.kind), (MAX_HOPS - 1, Kind::Call));
        assert!(b.on_frame(2, &raw, T).is_none(), "the same again is no news");

        let other = Ed25519SecretKey::new();
        let forged = Notice { kind: Kind::Over, ..n.clone() };
        assert!(b.on_frame(2, &[&[8][..], &sign(&other, &forged)].concat(), T).is_none());
        let mut bent = raw.clone();
        *bent.last_mut().unwrap() ^= 1;
        assert!(Board::default().on_frame(1, &bent, T).is_none());

        let end = a.over(T + 5).unwrap();
        assert_eq!(b.on_frame(1, &end, T + 5).unwrap().1.kind, Kind::Over);
        assert!(b.on_frame(1, &raw, T + 6).is_none(), "an old copy does not bring it back");
        assert!(b.open_calls().is_empty());
    }

    #[test]
    fn old_far_future_and_oversized_notices_are_dropped() {
        let raw = Board::default().call(0, &"é".repeat(90), &"x".repeat(900), T).remove(0);
        assert!(raw.len() <= MAX_RAW);
        let n = Board::default().on_frame(1, &raw, T).unwrap().1;
        assert_eq!((n.name.chars().count(), n.place.len()), (32, 240));
        assert!(Board::default().on_frame(1, &raw, T + LIFE_SECS).is_none());
        assert!(Board::default().on_frame(1, &raw, T - CLOCK_SECS - 1).is_none());
        for cut in 0..raw.len() {
            assert!(Board::default().on_frame(1, &raw[..cut], T).is_none());
        }
        // The last phone in the chain reads it and passes nothing on.
        let last = [&[1][..], &raw[1..]].concat();
        assert!(Board::default().on_frame(1, &last, T).unwrap().0.is_none());
    }
}
