//! Locks new messages away on a phone whose PIN has not been entered.
//!
//! The running app holds only the public half, so it can add to the inbox but
//! not read it. The secret half is inside the PIN-locked vault. Opening it
//! takes breaking both X25519 and ML-KEM-1024.

use chacha20poly1305::{KeyInit, XChaCha20Poly1305, aead::Aead};
use mesh_core::crypto::{Key, PqSeed, mac, pq_lock, pq_public, pq_unlock};
use vodozemac::{Curve25519PublicKey, Curve25519SecretKey};

const CIPHERTEXT: usize = 1568;

pub fn new_secret() -> Key {
    *Curve25519SecretKey::new().to_bytes()
}

fn seed(secret: &Key) -> PqSeed {
    let half = |n: u8| mac(secret, &[b"sealed inbox ml-kem", &[n]]);
    [half(0), half(1)].concat().try_into().expect("two halves")
}

pub fn public(secret: &Key) -> Vec<u8> {
    let x = Curve25519PublicKey::from(&Curve25519SecretKey::from_slice(secret)).to_bytes();
    [x.to_vec(), pq_public(&seed(secret))].concat()
}

fn cipher(x: &[u8; 32], pq: &Key, head: &[u8], to: &[u8]) -> XChaCha20Poly1305 {
    XChaCha20Poly1305::new(&mac(&[*x, *pq].concat(), &[b"sealed inbox v2", head, to]).into())
}

pub fn seal(to: &[u8], plain: &[u8]) -> Option<Vec<u8>> {
    let (x, ek) = to.split_first_chunk::<32>()?;
    let once = Curve25519SecretKey::new();
    let shared = once.diffie_hellman(&Curve25519PublicKey::from_bytes(*x))?;
    let (ct, pq) = pq_lock(ek)?;
    let head = [Curve25519PublicKey::from(&once).to_bytes().to_vec(), ct].concat();
    // Each key seals one thing, so a fixed nonce is never used twice.
    let sealed = cipher(shared.as_bytes(), &pq, &head, to).encrypt(&[0u8; 24].into(), plain).ok()?;
    Some([head, sealed].concat())
}

pub fn open(secret: &Key, sealed: &[u8]) -> Option<Vec<u8>> {
    let (head, body) = sealed.split_at_checked(32 + CIPHERTEXT)?;
    let (once, ct) = head.split_first_chunk::<32>()?;
    let shared = Curve25519SecretKey::from_slice(secret).diffie_hellman(&Curve25519PublicKey::from_bytes(*once))?;
    let pq = pq_unlock(&seed(secret), ct)?;
    cipher(shared.as_bytes(), &pq, head, &public(secret)).decrypt(&[0u8; 24].into(), body).ok()
}
