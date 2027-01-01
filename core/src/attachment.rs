//! Photos, voice notes and files. Each file gets its own random key, is cut
//! into equal padded pieces and encrypted. The chat message carries only the
//! key and file details, so a relay stores pieces it cannot read or link.

use crate::crypto::{Key, mac};
use chacha20poly1305::{ChaCha20Poly1305, KeyInit, aead::Aead};
use rand::{RngCore, rngs::OsRng};
use serde::{Deserialize, Serialize};

pub const PIECE: usize = 32 * 1024;
pub const MAX_FILE: usize = 16 << 20;
pub type BlobId = [u8; 16];

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Attachment {
    pub key: Key,
    pub name: String,
    pub mime: String,
    pub size: u32,
}

fn nonce(i: u32) -> chacha20poly1305::Nonce {
    let mut n = [0u8; 12];
    n[8..].copy_from_slice(&i.to_be_bytes());
    n.into()
}

impl Attachment {
    pub fn encrypt(name: &str, mime: &str, data: &[u8]) -> Option<(Self, Vec<(BlobId, Vec<u8>)>)> {
        if data.is_empty() || data.len() > MAX_FILE {
            return None;
        }
        let mut key = Key::default();
        OsRng.fill_bytes(&mut key);
        let a = Self { key, name: name.into(), mime: mime.into(), size: data.len() as u32 };
        let cipher = ChaCha20Poly1305::new(&key.into());
        let pieces = data
            .chunks(PIECE)
            .enumerate()
            .map(|(i, c)| {
                let mut padded = c.to_vec();
                padded.resize(PIECE, 0);
                (a.blob_id(i as u32), cipher.encrypt(&nonce(i as u32), &padded[..]).expect("in-memory seal"))
            })
            .collect();
        Some((a, pieces))
    }

    pub fn pieces(&self) -> u32 {
        self.size.div_ceil(PIECE as u32)
    }

    pub fn is_sane(&self) -> bool {
        self.size > 0 && self.size as usize <= MAX_FILE
    }

    /// Where a piece is stored. Unguessable without the key.
    pub fn blob_id(&self, i: u32) -> BlobId {
        mac(&self.key, &[b"piece", &i.to_be_bytes()])[..16].try_into().unwrap()
    }

    /// Checks and decrypts one piece.
    pub fn open(&self, i: u32, sealed: &[u8]) -> Option<Vec<u8>> {
        let mut plain = ChaCha20Poly1305::new(&self.key.into()).decrypt(&nonce(i), sealed).ok()?;
        plain.truncate((self.size as usize).checked_sub(i as usize * PIECE)?.min(PIECE));
        Some(plain)
    }
}
