//! Key derivation and the outer envelope. Message encryption itself is the
//! Double Ratchet from `vodozemac`; nothing here replaces it.

use chacha20poly1305::{ChaCha20Poly1305, KeyInit, aead::{Aead, Payload}};
use hkdf::Hkdf;
use libcrux_ml_kem::mlkem1024;
use rand::{RngCore, rngs::OsRng};
use hmac::{Hmac, Mac};
use sha2::{Digest, Sha512};
use vodozemac::{Curve25519PublicKey, Curve25519SecretKey};

pub type Key = [u8; 32];
pub type Token = [u8; 16];
pub type PacketId = [u8; 16];

/// A beacon and a presence key are both tied to a 15-minute slot.
pub const BEACON_SLOT_SECS: u64 = 15 * 60;
pub const DAY_SECS: u64 = 24 * 3600;

/// HMAC-SHA-512, cut to the 32 bytes that keys use.
pub fn mac(key: &[u8], parts: &[&[u8]]) -> [u8; 32] {
    mac64(key, parts)[..32].try_into().unwrap()
}

fn mac64(key: &[u8], parts: &[&[u8]]) -> [u8; 64] {
    let mut m = <Hmac<Sha512> as Mac>::new_from_slice(key).expect("hmac takes any key length");
    for p in parts {
        m.update(&(p.len() as u32).to_be_bytes());
        m.update(p);
    }
    m.finalize().into_bytes().into()
}

/// Packet id = hash of a secret token that travels inside the envelope.
/// Revealing the token proves the recipient opened the packet.
pub fn id_of(token: &Token) -> PacketId {
    let h = Sha512::digest([b"mesh packet id v1".as_slice(), token].concat());
    h[..16].try_into().unwrap()
}

/// Keys two contacts share. `send` and `recv` are swapped on the other side.
#[derive(Clone, serde::Serialize, serde::Deserialize)]
pub struct PairKeys {
    pub send: Key,
    pub recv: Key,
}

impl PairKeys {
    /// Mixes an X25519 exchange with the random secrets in both contact cards.
    /// Cards swapped in person never cross a network, so a recorded envelope
    /// stays closed even if X25519 is broken later.
    pub fn derive(
        mine: &Curve25519SecretKey,
        theirs: &Curve25519PublicKey,
        my_secret: &Key,
        their_secret: &Key,
    ) -> Option<Self> {
        let dh = mine.diffie_hellman(theirs)?;
        let me = Curve25519PublicKey::from(mine).to_bytes();
        let them = theirs.to_bytes();
        let (salt, info) = if me < them {
            ([*my_secret, *their_secret].concat(), [me, them].concat())
        } else {
            ([*their_secret, *my_secret].concat(), [them, me].concat())
        };
        let hk = Hkdf::<Sha512>::new(Some(&salt), dh.as_bytes());
        let mut out = [0u8; 64];
        hk.expand(&[b"mesh pair v1".as_slice(), &info].concat(), &mut out).ok()?;
        let low: Key = out[..32].try_into().unwrap();
        let high: Key = out[32..].try_into().unwrap();
        Some(if me < them { Self { send: low, recv: high } } else { Self { send: high, recv: low } })
    }

    /// For a chat restored from a backup. The spare's secret already crossed a
    /// post-quantum channel, and the next key change adds a fresh one.
    pub fn from_spare(secret: &Key, restored: bool) -> Self {
        let (a, b) = (mac(secret, &[b"spare from restored"]), mac(secret, &[b"spare to restored"]));
        if restored { Self { send: a, recv: b } } else { Self { send: b, recv: a } }
    }

    /// Next keys = HKDF(these keys, ML-KEM secret). Both inputs matter, so the
    /// result is never weaker than the keys it replaces.
    fn next(&self, secret: &Key, ek: &[u8], ct: &[u8], low_sends: bool) -> Self {
        let (low, high) = if low_sends { (&self.send, &self.recv) } else { (&self.recv, &self.send) };
        let hk = Hkdf::<Sha512>::new(Some(&[*low, *high].concat()), secret);
        let info = [b"mesh pq step v1".as_slice(), &Sha512::digest(ek), &Sha512::digest(ct)].concat();
        let mut out = [0u8; 64];
        hk.expand(&info, &mut out).expect("valid length");
        let low: Key = out[..32].try_into().unwrap();
        let high: Key = out[32..].try_into().unwrap();
        if low_sends { Self { send: low, recv: high } } else { Self { send: high, recv: low } }
    }
}

// ---- Post-quantum key change: ML-KEM-1024 (FIPS 203, category 5) ----

pub type PqSeed = [u8; 64];

fn random<const N: usize>() -> [u8; N] {
    let mut b = [0u8; N];
    OsRng.fill_bytes(&mut b);
    b
}

/// Returns a seed to keep and a public key to send.
pub fn pq_offer() -> (PqSeed, Vec<u8>) {
    let seed = random();
    (seed, mlkem1024::generate_key_pair(seed).pk().to_vec())
}

pub fn pq_public(seed: &PqSeed) -> Vec<u8> {
    mlkem1024::generate_key_pair(*seed).pk().to_vec()
}

/// Names a public key, so an answer to an older one is not mixed up with it.
pub fn pq_name(ek: &[u8]) -> [u8; 16] {
    Sha512::digest(ek)[..16].try_into().unwrap()
}

/// Makes a secret that only the holder of the seed behind `ek` can get back.
pub fn pq_lock(ek: &[u8]) -> Option<(Vec<u8>, Key)> {
    let key = mlkem1024::MlKem1024PublicKey::try_from(ek).ok()?;
    if !mlkem1024::validate_public_key(&key) {
        return None;
    }
    let (ct, secret) = mlkem1024::encapsulate(&key, random());
    Some((ct.as_slice().to_vec(), secret))
}

pub fn pq_unlock(seed: &PqSeed, ct: &[u8]) -> Option<Key> {
    let sealed = mlkem1024::MlKem1024Ciphertext::try_from(ct).ok()?;
    Some(mlkem1024::decapsulate(mlkem1024::generate_key_pair(*seed).private_key(), &sealed))
}

/// The answering side. Returns the ciphertext to send and the next keys.
pub fn pq_answer(now: &PairKeys, ek: &[u8]) -> Option<(Vec<u8>, PairKeys)> {
    let (ct, secret) = pq_lock(ek)?;
    let keys = now.next(&secret, ek, &ct, false);
    Some((ct, keys))
}

/// The offering side.
pub fn pq_finish(now: &PairKeys, seed: &PqSeed, ct: &[u8]) -> Option<PairKeys> {
    Some(now.next(&pq_unlock(seed, ct)?, &pq_public(seed), ct, true))
}

/// Lets the recipient spot its own packet. It depends on the random packet id,
/// so two packets between the same people share nothing visible.
pub fn address_tag(key: &Key, id: &PacketId) -> [u8; 8] {
    mac(key, &[b"tag", id])[..8].try_into().unwrap()
}

/// Relay mailbox for one direction of one conversation on one day.
pub fn mailbox(key: &Key, day: u64) -> [u8; 16] {
    mac(key, &[b"mailbox", &day.to_be_bytes()])[..16].try_into().unwrap()
}

/// What a phone broadcasts over Bluetooth. Only contacts hold `presence`.
pub fn beacon(presence: &Key, slot: u64) -> [u8; 8] {
    mac(presence, &[b"beacon", &slot.to_be_bytes()])[..8].try_into().unwrap()
}

/// Each packet gets its own key, so the fixed nonce is never reused.
fn envelope(key: &Key, id: &PacketId) -> ChaCha20Poly1305 {
    ChaCha20Poly1305::new(&mac(key, &[b"envelope", id]).into())
}

/// `seen` is not hidden, but cannot be changed either.
pub fn seal(key: &Key, id: &PacketId, seen: &[u8], plain: &[u8]) -> Vec<u8> {
    envelope(key, id).encrypt(&[0u8; 12].into(), Payload { msg: plain, aad: seen }).expect("in-memory seal")
}

pub fn open(key: &Key, id: &PacketId, seen: &[u8], sealed: &[u8]) -> Option<Vec<u8>> {
    envelope(key, id).decrypt(&[0u8; 12].into(), Payload { msg: sealed, aad: seen }).ok()
}

/// 60 digits two people can compare to rule out a swapped contact card.
pub fn safety_number(a: &[u8], b: &[u8]) -> String {
    let (x, y) = if a < b { (a, b) } else { (b, a) };
    let h = mac64(b"mesh safety number v1", &[x, y]);
    h[..60]
        .chunks(5)
        .map(|c| {
            let n = c.iter().fold(0u64, |n, b| n << 8 | *b as u64);
            format!("{:05}", n % 100_000)
        })
        .collect::<Vec<_>>()
        .join(" ")
}
