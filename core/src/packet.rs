//! The packet other people's phones and relays carry. Apart from the first six
//! bytes, all of it looks random to anyone but the two contacts.
//!
//! version(1) hops(1) expiry_hour(4) id(16) tag(8) sealed(..)

use crate::crypto::{PacketId, PairKeys, Token, address_tag, id_of, open, seal};
use rand::{Rng, RngCore, rngs::OsRng};

/// 2 covers the version and the expiry with the seal.
pub const VERSION: u8 = 2;
const HEADER: usize = 30;
const SEAL_OVERHEAD: usize = 16;
/// token(16) olm_type(1) length(2)
const INNER_HEADER: usize = 19;
/// Every packet on the air is exactly one of these sizes.
/// The first two fit one Iridium message, see `satellite`.
pub const SIZES: [usize; 6] = [192, 252, 384, 768, 1536, 3072];
pub const LIFETIME_HOURS: u32 = 72;

pub fn hour(now: u64) -> u32 {
    (now / 3600) as u32
}

pub struct Packet<'a>(&'a [u8]);

impl<'a> Packet<'a> {
    /// Accepts only well-formed, unexpired packets with a sane expiry.
    pub fn parse(raw: &'a [u8], now: u64) -> Option<Self> {
        let p = (SIZES.contains(&raw.len()) && raw[0] == VERSION).then_some(Self(raw))?;
        let h = hour(now);
        (p.expiry_hour() > h && p.expiry_hour() <= h + LIFETIME_HOURS + 1).then_some(p)
    }
    pub fn hops(&self) -> u8 {
        self.0[1]
    }
    pub fn expiry_hour(&self) -> u32 {
        u32::from_be_bytes(self.0[2..6].try_into().unwrap())
    }
    pub fn id(&self) -> PacketId {
        self.0[6..22].try_into().unwrap()
    }
    pub fn tag(&self) -> [u8; 8] {
        self.0[22..30].try_into().unwrap()
    }

    /// Returns the release token, the ratchet message type and its bytes.
    pub fn open(&self, keys: &PairKeys) -> Option<(Token, usize, Vec<u8>)> {
        let id = self.id();
        if self.tag() != address_tag(&keys.recv, &id) {
            return None;
        }
        let inner = open(&keys.recv, &id, &fixed(self.expiry_hour()), &self.0[HEADER..])?;
        let token: Token = inner.get(..16)?.try_into().ok()?;
        let len = u16::from_be_bytes(inner.get(17..19)?.try_into().ok()?) as usize;
        let body = inner.get(INNER_HEADER..INNER_HEADER + len)?.to_vec();
        (id_of(&token) == id).then_some((token, inner[16] as usize, body))
    }
}

/// The part of the header that nobody may change on the way. Hops count down.
fn fixed(expiry_hour: u32) -> [u8; 5] {
    let [a, b, c, d] = expiry_hour.to_be_bytes();
    [VERSION, a, b, c, d]
}

/// Wraps a ratchet message. `None` means it is too long for one packet.
pub fn build(keys: &PairKeys, kind: usize, body: &[u8], now: u64) -> Option<(Token, Vec<u8>)> {
    let need = HEADER + SEAL_OVERHEAD + INNER_HEADER + body.len();
    let size = *SIZES.iter().find(|s| **s >= need)?;
    let mut token = Token::default();
    OsRng.fill_bytes(&mut token);
    let id = id_of(&token);
    let mut inner = vec![0u8; size - HEADER - SEAL_OVERHEAD];
    inner[..16].copy_from_slice(&token);
    inner[16] = kind as u8;
    inner[17..19].copy_from_slice(&(body.len() as u16).to_be_bytes());
    inner[INNER_HEADER..INNER_HEADER + body.len()].copy_from_slice(body);

    let mut raw = Vec::with_capacity(size);
    // A random starting hop count hides who sent a packet first.
    raw.extend([VERSION, OsRng.gen_range(7..=10)]);
    let expiry_hour = hour(now) + LIFETIME_HOURS;
    raw.extend(expiry_hour.to_be_bytes());
    raw.extend(id);
    raw.extend(address_tag(&keys.send, &id));
    raw.extend(seal(&keys.send, &id, &fixed(expiry_hour), &inner));
    Some((token, raw))
}
