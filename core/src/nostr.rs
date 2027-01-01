//! Lets packets travel over public Nostr relays. Nostr is used only as a
//! noticeboard: every event is signed with a key made for it and thrown away,
//! and its content is a packet that is already encrypted. Nostr's own private
//! messages are not used.
//!
//! A relay may ignore the expiry date and keep a packet for good. It stays
//! unreadable, but it cannot be recalled.

use crate::crypto::{PacketId, Token, id_of};
use base64::{Engine as _, engine::general_purpose::STANDARD as B64};
use k256::schnorr::SigningKey;
use rand::{RngCore, rngs::OsRng};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

/// Ordinary stored events in a range no published standard claims.
pub const PACKET_KIND: u16 = 7368;
pub const RELEASE_KIND: u16 = 7369;
const KEEP_SECS: u64 = 73 * 3600;

pub fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

fn event(kind: u16, tag: &[u8; 16], content: &str, now: u64) -> String {
    let mut secret = [0u8; 32];
    let key = loop {
        OsRng.fill_bytes(&mut secret);
        if let Ok(k) = SigningKey::from_slice(&secret) {
            break k;
        }
    };
    let pubkey = hex(&key.verifying_key().to_bytes());
    let tags = json!([["m", hex(tag)], ["expiration", (now + KEEP_SECS).to_string()]]);
    // Base64 and hex need no JSON escaping, so this is the canonical form.
    let id = Sha256::digest(json!([0, pubkey, now, kind, tags, content]).to_string());
    let mut aux = [0u8; 32];
    OsRng.fill_bytes(&mut aux);
    let sig = key.sign_raw(&id, &aux).expect("valid key");
    json!(["EVENT", {
        "id": hex(&id), "pubkey": pubkey, "created_at": now, "kind": kind,
        "tags": tags, "content": content, "sig": hex(&sig.to_bytes()),
    }])
    .to_string()
}

pub fn post(mailbox: &[u8; 16], raw: &[u8], now: u64) -> String {
    event(PACKET_KIND, mailbox, &B64.encode(raw), now)
}

pub fn release(token: &Token, now: u64) -> String {
    event(RELEASE_KIND, &id_of(token), &hex(token), now)
}

/// Asks for these mailboxes and for receipts of these packets.
pub fn subscribe(name: &str, mailboxes: &[[u8; 16]], sent: &[PacketId]) -> String {
    let list = |v: &[[u8; 16]]| v.iter().map(|m| hex(m)).collect::<Vec<_>>();
    json!(["REQ", name,
        {"kinds": [PACKET_KIND], "#m": list(mailboxes)},
        {"kinds": [RELEASE_KIND], "#m": list(sent)}])
    .to_string()
}

#[derive(Debug, PartialEq)]
pub enum Incoming {
    Packet(Vec<u8>),
    Release(Token),
}

/// Reads a relay's message. The signature is not checked because it proves
/// nothing here: the packet and the token each prove themselves.
pub fn read(message: &str) -> Option<Incoming> {
    let v: Value = serde_json::from_str(message).ok()?;
    if v.get(0)? != "EVENT" {
        return None;
    }
    let e = v.get(2)?;
    let content = e.get("content")?.as_str()?;
    match e.get("kind")?.as_u64()? as u16 {
        PACKET_KIND => B64.decode(content).ok().map(Incoming::Packet),
        RELEASE_KIND if content.len() == 32 && content.is_ascii() => {
            let mut t = Token::default();
            for (i, b) in t.iter_mut().enumerate() {
                *b = u8::from_str_radix(&content[2 * i..2 * i + 2], 16).ok()?;
            }
            Some(Incoming::Release(t))
        }
        _ => None,
    }
}
