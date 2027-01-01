//! Usernames: what phones and the directory server say to each other.
//!
//! The server never gets a name. It gets a slow hash of it, and a record that
//! only the name opens. Common names can still be guessed and tried, so this
//! hides names from a glance and not from someone determined.

use crate::crypto::{Key, mac};
use argon2::{Algorithm, Argon2, Params, Version};
use chacha20poly1305::{KeyInit, XChaCha20Poly1305, aead::{Aead, Payload}};
use rand::{RngCore, rngs::OsRng};
use sha2::{Digest, Sha256};
use vodozemac::{Ed25519PublicKey, Ed25519SecretKey, Ed25519Signature};

/// Public keys to seal a request with: X25519, then ML-KEM-1024.
pub const PUBLIC: usize = 32 + 1568;
pub const RECORD: usize = 24 + PUBLIC + 16;
/// The most a sealed request or answer may be.
pub const MAX_LETTER: usize = 6000;
pub const LETTER_SECS: u64 = 70 * 3600;

/// One answer of the server, in front of anything else it returns. Every
/// answer has status 200, so that a phone can tell "no" from "no internet".
pub const OK: u8 = 0;
pub const TAKEN: u8 = 1;
pub const BAD: u8 = 2;
pub const NONE: u8 = 3;
pub const FULL: u8 = 4;

pub type Id = [u8; 16];

/// `leela.27`: a letter, then up to 19 letters or digits, a dot, and 2 to 6
/// digits. Nothing but a to z, so no letter can pass for another alphabet's.
pub fn tidy(typed: &str) -> Option<String> {
    let s = typed.trim().trim_start_matches('@').to_ascii_lowercase();
    let (word, digits) = s.split_once('.')?;
    let ok = (3..=20).contains(&word.len())
        && word.as_bytes()[0].is_ascii_lowercase()
        && word.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit())
        && (2..=6).contains(&digits.len())
        && digits.bytes().all(|b| b.is_ascii_digit());
    ok.then_some(s)
}

/// Where the server keeps a name, and the key to its record. Slow on purpose.
pub fn stretch(name: &str) -> (Id, Key) {
    let mut out = [0u8; 64];
    let params = Params::new(64 * 1024, 3, 1, Some(64)).expect("valid");
    Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
        .hash_password_into(name.as_bytes(), b"codeword names v1", &mut out)
        .expect("valid sizes");
    let id = mac(&out, &[b"name id"])[..16].try_into().expect("16 of 32");
    (id, mac(&out, &[b"name record"]))
}

pub fn lock_record(key: &Key, id: &Id, public: &[u8]) -> Vec<u8> {
    let mut nonce = [0u8; 24];
    OsRng.fill_bytes(&mut nonce);
    let sealed = XChaCha20Poly1305::new(key.into()).encrypt(&nonce.into(), Payload { msg: public, aad: id }).expect("in-memory seal");
    [nonce.to_vec(), sealed].concat()
}

pub fn open_record(key: &Key, id: &Id, record: &[u8]) -> Option<Vec<u8>> {
    let (nonce, sealed) = record.split_first_chunk::<24>()?;
    let public = XChaCha20Poly1305::new(key.into()).decrypt(nonce.into(), Payload { msg: sealed, aad: id }).ok()?;
    (public.len() == PUBLIC).then_some(public)
}

// ---- Work, so that taking or trying many names costs something ----

/// What the work is for, and how many zero bits it needs.
#[derive(Clone, Copy, PartialEq)]
pub enum Work {
    Put = 20,
    Find = 16,
    Ask = 18,
}

fn is_enough(work: Work, id: &Id, hour: u64, nonce: u64) -> bool {
    let h = Sha256::new()
        .chain_update(b"codeword work v1")
        .chain_update([work as u8])
        .chain_update(id)
        .chain_update(hour.to_be_bytes())
        .chain_update(nonce.to_be_bytes())
        .finalize();
    u32::from_be_bytes(h[..4].try_into().expect("4 of 32")).leading_zeros() >= work as u32
}

pub fn do_work(work: Work, id: &Id, now: u64) -> [u8; 8] {
    (0u64..).find(|n| is_enough(work, id, now / 3600, *n)).expect("some number fits").to_be_bytes()
}

/// Good for about an hour either way, as phones' clocks differ.
pub fn has_work(work: Work, id: &Id, nonce: &[u8; 8], now: u64) -> bool {
    let (h, n) = (now / 3600, u64::from_be_bytes(*nonce));
    (h.saturating_sub(1)..=h + 1).any(|h| is_enough(work, id, h, n))
}

// ---- Requests. Each is the body of one POST ----

fn signed(secret: &Key, what: &[u8], body: Vec<u8>) -> Vec<u8> {
    let s = Ed25519SecretKey::from_slice(secret).sign(&[what, &body].concat());
    [body, s.to_bytes().to_vec()].concat()
}

fn check(owner: &[u8; 32], what: &[u8], body: &[u8], signature: &[u8; 64]) -> bool {
    let Ok(k) = Ed25519PublicKey::from_slice(owner) else { return false };
    Ed25519Signature::from_slice(signature).is_ok_and(|s| k.verify(&[what, body].concat(), &s).is_ok())
}

pub fn owner_of(secret: &Key) -> [u8; 32] {
    *Ed25519SecretKey::from_slice(secret).public_key().as_bytes()
}

const PUT: &[u8] = b"codeword name put v1";
const TAKE: &[u8] = b"codeword name take v1";

/// Reserves or renews a name. Without a record, it gives the name up.
pub struct Put<'a> {
    pub id: Id,
    pub owner: [u8; 32],
    pub at: u64,
    pub record: Option<&'a [u8]>,
}

impl<'a> Put<'a> {
    pub fn write(id: &Id, secret: &Key, record: Option<&[u8]>, now: u64) -> Vec<u8> {
        let head = [&id[..], &owner_of(secret), &now.to_be_bytes(), &do_work(Work::Put, id, now), record.unwrap_or(&[])];
        signed(secret, PUT, head.concat())
    }

    pub fn read(body: &'a [u8], now: u64) -> Option<Self> {
        let (rest, signature) = body.split_last_chunk::<64>()?;
        let (id, r) = rest.split_first_chunk::<16>()?;
        let (owner, r) = r.split_first_chunk::<32>()?;
        let (at, r) = r.split_first_chunk::<8>()?;
        let (work, record) = r.split_first_chunk::<8>()?;
        let at = u64::from_be_bytes(*at);
        let ok = at.abs_diff(now) < 3600
            && (record.is_empty() || record.len() == RECORD)
            && has_work(Work::Put, id, work, now)
            && check(owner, PUT, rest, signature);
        ok.then_some(Self { id: *id, owner: *owner, at, record: (!record.is_empty()).then_some(record) })
    }
}

/// The owner collects requests, and names those that are dealt with.
pub struct Take {
    pub id: Id,
    pub at: u64,
    pub done: Vec<Id>,
}

impl Take {
    pub fn write(id: &Id, secret: &Key, done: &[Id], now: u64) -> Vec<u8> {
        signed(secret, TAKE, [&id[..], &now.to_be_bytes(), &done.concat()].concat())
    }

    /// The caller looks up the owner of the name.
    pub fn read(body: &[u8], owner: impl Fn(&Id) -> Option<[u8; 32]>, now: u64) -> Option<Self> {
        let (rest, signature) = body.split_last_chunk::<64>()?;
        let (id, r) = rest.split_first_chunk::<16>()?;
        let (at, r) = r.split_first_chunk::<8>()?;
        let at = u64::from_be_bytes(*at);
        let ok = at.abs_diff(now) < 3600 && r.len() % 16 == 0 && r.len() <= 16 * 64 && check(&owner(id)?, TAKE, rest, signature);
        ok.then(|| Self { id: *id, at, done: r.chunks_exact(16).map(|c| c.try_into().expect("16 bytes")).collect() })
    }
}

/// `id | work | rest`, for looking a name up and for asking to chat.
pub fn with_work(work: Work, id: &Id, rest: &[u8], now: u64) -> Vec<u8> {
    [&id[..], &do_work(work, id, now), rest].concat()
}

pub fn read_work(work: Work, body: &[u8], now: u64) -> Option<(Id, &[u8])> {
    let (id, r) = body.split_first_chunk::<16>()?;
    let (nonce, rest) = r.split_first_chunk::<8>()?;
    has_work(work, id, nonce, now).then_some((*id, rest))
}

/// Names a letter, so that it can be marked as dealt with.
pub fn letter_id(sealed: &[u8]) -> Id {
    Sha256::digest(sealed)[..16].try_into().expect("16 of 32")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_plain_names_pass() {
        assert_eq!(tidy(" @Leela.27 ").as_deref(), Some("leela.27"));
        for bad in ["leela", "leela.2", "le.27", "1eela.27", "lee la.27", "leelа.27", "leela.27.3", "leela.1234567", ".27", "averyveryverylongname.27"] {
            assert_eq!(tidy(bad), None, "{bad}");
        }
    }

    #[test]
    fn a_record_opens_only_with_its_own_name() {
        let ((id, key), (other, wrong)) = (stretch("leela.27"), stretch("leela.28"));
        let public = vec![5u8; PUBLIC];
        let r = lock_record(&key, &id, &public);
        assert_eq!(r.len(), RECORD);
        assert_eq!(open_record(&key, &id, &r), Some(public));
        assert_eq!(open_record(&wrong, &id, &r), None);
        assert_eq!(open_record(&key, &other, &r), None, "moved to another name");
    }

    #[test]
    fn requests_need_work_a_signature_and_the_right_time() {
        let (id, me, now) = ([3; 16], [9; 32], 1_800_000_000);
        let put = Put::write(&id, &me, Some(&[1; RECORD]), now);
        assert!(Put::read(&put, now + 60).is_some_and(|p| p.owner == owner_of(&me)));
        assert!(Put::read(&put, now + 3 * 3600).is_none());
        for i in [0, 20, 50, 58, 80, put.len() - 1] {
            let mut bad = put.clone();
            bad[i] ^= 1;
            assert!(Put::read(&bad, now).is_none(), "byte {i}");
        }
        let take = Take::write(&id, &me, &[[4; 16]], now);
        assert_eq!(Take::read(&take, |_| Some(owner_of(&me)), now).unwrap().done, [[4; 16]]);
        assert!(Take::read(&take, |_| Some(owner_of(&[8; 32])), now).is_none());
        assert!(Take::read(&put, |_| Some(owner_of(&me)), now).is_none(), "one kind is not another");
        let find = with_work(Work::Find, &id, &[], now);
        assert!(read_work(Work::Find, &find, now).is_some() && read_work(Work::Ask, &find, now).is_none());
    }
}
