//! The recovery key: 24 words that open a backup of the account.
//!
//! The backup has the account, contacts and groups, and no messages. The phone
//! keeps the key made from the words, not the words, so it can keep the backup
//! current but cannot show the words again.

use bip39::{Language, Mnemonic};
use chacha20poly1305::{KeyInit, XChaCha20Poly1305, aead::Aead};
use mesh_core::crypto::{Key, mac};
use rand::{RngCore, rngs::OsRng};

const VERSION: u8 = 1;
/// Files grow in steps, so their size says little about how many contacts there are.
const STEP: usize = 32 * 1024;

pub fn new_words() -> (String, Key) {
    let mut secret = Key::default();
    OsRng.fill_bytes(&mut secret);
    let words = Mnemonic::from_entropy_in(Language::English, &secret).expect("32 bytes is a valid length");
    (words.to_string(), file_key(&secret))
}

/// Accepts numbering, commas and capitals, and the first four letters of a
/// word, which are enough to tell them all apart.
pub fn read_words(typed: &str) -> Option<Key> {
    let list = Language::English.word_list();
    let words: Option<Vec<&str>> = typed
        .to_lowercase()
        .split(|c: char| !c.is_ascii_lowercase())
        .filter(|w| !w.is_empty())
        .map(|w| {
            list.iter().find(|x| **x == w).or_else(|| list.iter().find(|x| w.len() == 4 && x.starts_with(w))).copied()
        })
        .collect();
    let m = Mnemonic::parse_in_normalized(Language::English, &words?.join(" ")).ok()?;
    Some(file_key(&m.to_entropy().try_into().ok()?))
}

fn file_key(secret: &Key) -> Key {
    mac(secret, &[b"recovery file v1"])
}

pub fn seal(key: &Key, backup: &[u8]) -> Vec<u8> {
    let mut plain = (backup.len() as u32).to_be_bytes().to_vec();
    plain.extend(backup);
    plain.resize(plain.len().next_multiple_of(STEP), 0);
    let mut nonce = [0u8; 24];
    OsRng.fill_bytes(&mut nonce);
    let sealed = XChaCha20Poly1305::new(key.into()).encrypt(&nonce.into(), &plain[..]).expect("in-memory seal");
    [vec![VERSION], nonce.to_vec(), sealed].concat()
}

pub fn open(key: &Key, file: &[u8]) -> Option<Vec<u8>> {
    let (nonce, sealed) = file.strip_prefix(&[VERSION])?.split_first_chunk::<24>()?;
    let plain = XChaCha20Poly1305::new(key.into()).decrypt(nonce.into(), sealed).ok()?;
    let (n, rest) = plain.split_first_chunk::<4>()?;
    rest.get(..u32::from_be_bytes(*n) as usize).map(<[u8]>::to_vec)
}
