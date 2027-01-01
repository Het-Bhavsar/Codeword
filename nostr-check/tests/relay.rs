use mesh_core::crypto::id_of;
use mesh_core::nostr::{Incoming, post, read, release, subscribe};
use mesh_core::{Body, Engine, Event, Net, Reach};
use nostr_relay_builder::MockRelay;
use std::time::{SystemTime, UNIX_EPOCH};
use tungstenite::{Message, connect};

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs()
}

#[test]
fn another_nostr_library_accepts_our_events() {
    let mut authors = vec![];
    for raw in [post(&[1; 16], &[7; 3072], now()), release(&[9; 16], now())] {
        let v: serde_json::Value = serde_json::from_str(&raw).unwrap();
        let e = nostr::Event::from_json(v[1].to_string()).unwrap();
        e.verify().expect("id and signature are valid");
        authors.push(e.pubkey);
    }
    assert_ne!(authors[0], authors[1], "each event has its own throwaway key");
}

/// Sends requests and returns everything the relay stored that matches.
fn talk(url: &str, send: &[String]) -> Vec<Incoming> {
    let (mut ws, _) = connect(url).unwrap();
    let mut got = vec![];
    for s in send {
        ws.send(Message::text(s.clone())).unwrap();
        loop {
            let m = ws.read().unwrap().into_text().unwrap_or_default().to_string();
            got.extend(read(&m));
            if m.starts_with("[\"OK\"") {
                assert!(m.contains("true"), "{m}");
                break;
            }
            if m.starts_with("[\"EOSE\"") {
                break;
            }
        }
    }
    got
}

#[tokio::test(flavor = "multi_thread")]
async fn a_chat_and_its_receipt_cross_a_real_nostr_relay() {
    let relay = MockRelay::run().await.unwrap();
    let url = relay.url().await.to_string();
    tokio::task::spawn_blocking(move || {
        let t = now();
        let (mut a, mut b) = (Engine::new("Asha"), Engine::new("Ben"));
        let card = a.invite(t).unwrap();
        let (_, reply) = b.accept(&card, t).unwrap();
        let ben = a.finish(&reply, t).unwrap();
        a.send(ben, Body::Text { text: "over nostr".into(), reply_to: None }, None, t).unwrap();

        let mut sent = vec![];
        for n in a.tick(t, Reach::Internet).1 {
            if let Net::Post { id, mailbox, raw, .. } = n {
                assert!(!post(&mailbox, &raw, t).contains("Asha"));
                talk(&url, &[post(&mailbox, &raw, t)]);
                sent.push(id);
            }
        }
        let boxes: Vec<_> =
            b.tick(t, Reach::Internet).1.into_iter().filter_map(|n| if let Net::Fetch { mailboxes } = n { Some(mailboxes) } else { None }).flatten().collect();
        let mut texts = vec![];
        for i in talk(&url, &[subscribe("x", &boxes, &[])]) {
            let Incoming::Packet(raw) = i else { continue };
            for e in b.on_fetched(&raw, t) {
                if let Event::Message { letter, .. } = e {
                    texts.push(letter.body);
                }
            }
        }
        assert_eq!(texts, [Body::Text { text: "over nostr".into(), reply_to: None }]);

        for n in b.tick(t + 10, Reach::Internet).1 {
            if let Net::Release { token } = n {
                talk(&url, &[release(&token, t)]);
            }
        }
        let mut delivered = 0;
        for i in talk(&url, &[subscribe("y", &[], &sent)]) {
            let Incoming::Release(token) = i else { continue };
            assert!(sent.contains(&id_of(&token)));
            delivered += a.on_token(token).1.is_some() as u32;
        }
        assert_eq!(delivered, 1);
    })
    .await
    .unwrap();
}
