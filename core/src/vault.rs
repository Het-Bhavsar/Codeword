//! The file that holds a phone's chats, locked by a PIN. It has two slots of
//! equal size. One holds the real chats; the other holds a decoy or random
//! bytes, and the two cases look the same.
//!
//! This helps against someone who does not know the app. The app is open
//! source, so a determined person can still suspect a decoy exists.

use crate::crypto::{Key, mac};
use argon2::{Algorithm, Argon2, Params, Version};
use chacha20poly1305::{KeyInit, XChaCha20Poly1305, aead::Aead};
use rand::{Rng, RngCore, rngs::OsRng};

pub const SLOT: usize = 4 << 20;
const SALT: usize = 16;
const NONCE: usize = 24;
const OVERHEAD: usize = NONCE + 16;

#[derive(Debug, PartialEq)]
pub enum VaultError {
    WrongPin,
    SamePin,
    TooBig,
    Damaged,
}

pub struct Vault(Vec<u8>);

impl Vault {
    /// `device` is a secret from the phone's hardware keystore. A PIN alone is
    /// short enough to guess, so the file must be useless off the phone.
    pub fn create(device: &Key, pin: &str, data: &[u8]) -> Result<Self, VaultError> {
        let mut v = Self(vec![0; SALT + 2 * SLOT]);
        v.wipe();
        let slot = OsRng.gen_range(0..2);
        v.write(slot, &v.key(device, pin), data)?;
        Ok(v)
    }

    pub fn from_bytes(raw: Vec<u8>) -> Result<Self, VaultError> {
        (raw.len() == SALT + 2 * SLOT).then_some(Self(raw)).ok_or(VaultError::Damaged)
    }

    pub fn as_bytes(&self) -> &[u8] {
        &self.0
    }

    fn key(&self, device: &Key, pin: &str) -> Key {
        let params = Params::new(64 * 1024, 3, 1, Some(32)).expect("valid settings");
        let mut out = Key::default();
        Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
            .hash_password_into(pin.as_bytes(), &self.0[..SALT], &mut out)
            .expect("valid settings");
        mac(device, &[b"vault", &out])
    }

    fn slot(i: usize) -> std::ops::Range<usize> {
        SALT + i * SLOT..SALT + (i + 1) * SLOT
    }

    fn read(&self, key: &Key) -> Option<(usize, Vec<u8>)> {
        // Always tries both slots, so timing does not show which one opened.
        let found = [0, 1].map(|i| {
            let (nonce, sealed) = self.0[Self::slot(i)].split_at(NONCE);
            let nonce: [u8; NONCE] = nonce.try_into().unwrap();
            Some((i, XChaCha20Poly1305::new(key.into()).decrypt(&nonce.into(), sealed).ok()?))
        });
        let (i, mut plain) = found.into_iter().flatten().next()?;
        let len = u32::from_be_bytes(plain[..4].try_into().unwrap()) as usize;
        plain.drain(..4);
        plain.truncate(len);
        Some((i, plain))
    }

    fn write(&mut self, i: usize, key: &Key, data: &[u8]) -> Result<(), VaultError> {
        let room = SLOT - OVERHEAD;
        if data.len() + 4 > room {
            return Err(VaultError::TooBig);
        }
        let mut plain = (data.len() as u32).to_be_bytes().to_vec();
        plain.extend(data);
        plain.resize(room, 0);
        let mut nonce = [0u8; NONCE];
        OsRng.fill_bytes(&mut nonce);
        let sealed = XChaCha20Poly1305::new(key.into()).encrypt(&nonce.into(), &plain[..]).expect("in-memory seal");
        self.0[Self::slot(i)].copy_from_slice(&[&nonce[..], &sealed].concat());
        Ok(())
    }

    pub fn open(&self, device: &Key, pin: &str) -> Option<Vec<u8>> {
        self.read(&self.key(device, pin)).map(|(_, d)| d)
    }

    /// Saves into whichever slot this PIN opens.
    pub fn save(&mut self, device: &Key, pin: &str, data: &[u8]) -> Result<(), VaultError> {
        let key = self.key(device, pin);
        let (i, _) = self.read(&key).ok_or(VaultError::WrongPin)?;
        self.write(i, &key, data)
    }

    /// Gives the slot this PIN opens a new PIN. The other slot is untouched.
    pub fn change_pin(&mut self, device: &Key, pin: &str, new: &str) -> Result<(), VaultError> {
        let (i, data) = self.read(&self.key(device, pin)).ok_or(VaultError::WrongPin)?;
        let key = self.key(device, new);
        if self.read(&key).is_some() {
            return Err(VaultError::SamePin);
        }
        self.write(i, &key, &data)
    }

    /// Fills the second slot with harmless content behind another PIN.
    pub fn set_decoy(&mut self, device: &Key, pin: &str, decoy: &str, data: &[u8]) -> Result<(), VaultError> {
        if pin == decoy {
            return Err(VaultError::SamePin);
        }
        let (real, _) = self.read(&self.key(device, pin)).ok_or(VaultError::WrongPin)?;
        self.write(1 - real, &self.key(device, decoy), data)
    }

    /// Panic wipe. The app must also delete the keystore secret, because flash
    /// storage can keep old copies of a file.
    pub fn wipe(&mut self) {
        OsRng.fill_bytes(&mut self.0);
    }
}
