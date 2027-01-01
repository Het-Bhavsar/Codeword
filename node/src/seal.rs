//! Locks new messages away on a phone whose PIN has not been entered.
//!
//! The running app holds only the public half, so it can add to the inbox but
//! not read it. The secret half is inside the PIN-locked vault.

use chacha20poly1305::{KeyInit, XChaCha20Poly1305, aead::Aead};
use mesh_core::crypto::{Key, mac};
use vodozemac::{Curve25519PublicKey, Curve25519SecretKey};

pub fn new_secret() -> Key {
    *Curve25519SecretKey::new().to_bytes()
}

pub fn public(secret: &Key) -> Key {
    Curve25519PublicKey::from(&Curve25519SecretKey::from_slice(secret)).to_bytes()
}

fn cipher(shared: &[u8; 32], once: &Key, to: &Key) -> XChaCha20Poly1305 {
    XChaCha20Poly1305::new(&mac(shared, &[b"sealed inbox v1", once, to]).into())
}

pub fn seal(to: &Key, plain: &[u8]) -> Option<Vec<u8>> {
    let once = Curve25519SecretKey::new();
    let once_public = Curve25519PublicKey::from(&once).to_bytes();
    let shared = once.diffie_hellman(&Curve25519PublicKey::from_bytes(*to))?;
    // Each key seals one thing, so a fixed nonce is never used twice.
    let sealed = cipher(shared.as_bytes(), &once_public, to).encrypt(&[0u8; 24].into(), plain).ok()?;
    Some([once_public.to_vec(), sealed].concat())
}

pub fn open(secret: &Key, sealed: &[u8]) -> Option<Vec<u8>> {
    let (once, body) = sealed.split_at_checked(32)?;
    let once: Key = once.try_into().ok()?;
    let shared = Curve25519SecretKey::from_slice(secret).diffie_hellman(&Curve25519PublicKey::from_bytes(once))?;
    cipher(shared.as_bytes(), &once, &public(secret)).decrypt(&[0u8; 24].into(), body).ok()
}
