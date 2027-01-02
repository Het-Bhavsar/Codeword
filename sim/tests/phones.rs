use mesh_core::attachment::Attachment;
use mesh_core::engine::{Error, MAX_BODY};
use mesh_core::packet::{Packet, SIZES};
use mesh_core::router::{Config, Frame, Router};
use mesh_core::vault::{self, Vault};
use mesh_core::{Body, Engine, Event, Net, Reach};
use mesh_relay::Store;
use mesh_sim::{START, World};
use std::sync::{Arc, Mutex, atomic::{AtomicU64, Ordering}};

fn text(s: &str) -> Body {
    Body::Text { text: s.into(), reply_to: None }
}

fn say(w: &mut World, from: usize, to: u64, s: &str) -> [u8; 8] {
    let now = w.now;
    let (id, out) = w.phones[from].engine.send(to, text(s), None, now).unwrap();
    w.deliver(from, out);
    id
}

fn delivered(w: &World, i: usize, id: [u8; 8]) -> usize {
    w.phones[i].events.iter().filter(|e| matches!(e, Event::Delivered { id: x, .. } if *x == id)).count()
}

fn contains(hay: &[u8], needle: &[u8]) -> bool {
    hay.windows(needle.len()).any(|w| w == needle)
}

/// Starts a real relay on a free port. Its clock follows the test's.
fn start_relay(w: &mut World) -> (Arc<Mutex<Store>>, Arc<AtomicU64>) {
    let server = tiny_server();
    w.relay = Some(format!("http://{}", server.local_addr().unwrap()));
    let store = Arc::new(Mutex::new(Store::default()));
    let clock = Arc::new(AtomicU64::new(w.now));
    let (s, c) = (store.clone(), clock.clone());
    std::thread::spawn(move || mesh_relay::serve(server, s, move || c.load(Ordering::SeqCst), mesh_relay::Options { hold: std::time::Duration::ZERO, ..Default::default() }));
    (store, clock)
}

fn tiny_server() -> std::net::TcpListener {
    std::net::TcpListener::bind("127.0.0.1:0").unwrap()
}

#[test]
fn two_phones_chat_over_bluetooth_both_ways() {
    let mut w = World::new(&["Asha", "Ben"]);
    let (ben, asha) = w.befriend(0, 1);
    w.place(0, 0.0);
    w.place(1, 20.0);
    let id = say(&mut w, 0, ben, "hello");
    say(&mut w, 1, asha, "hi back");
    w.run(20);
    say(&mut w, 0, ben, "again");
    w.run(20);
    assert_eq!(w.texts(1), ["hello", "again"]);
    assert_eq!(w.texts(0), ["hi back"]);
    assert_eq!(delivered(&w, 0, id), 1);
    assert_eq!(w.phones[0].engine.carrying(), 0, "delivered packets are deleted");
    assert_eq!(w.phones[1].engine.carrying(), 0);
}

#[test]
fn strangers_phones_relay_without_reading() {
    let mut w = World::new(&["Asha", "Ben", "R1", "R2", "R3"]);
    let (ben, _) = w.befriend(0, 1);
    for (i, x) in [(0, 0.0), (2, 25.0), (3, 50.0), (4, 75.0), (1, 100.0)] {
        w.place(i, x);
    }
    let id = say(&mut w, 0, ben, "through strangers");
    w.run(30);
    assert_eq!(w.texts(1), ["through strangers"]);
    assert_eq!(delivered(&w, 0, id), 1);
    for r in 2..5 {
        assert!(w.phones[r].events.is_empty());
        assert_eq!(w.phones[r].engine.carrying(), 0, "relays drop it once delivered");
    }
}

#[test]
fn a_passer_by_carries_a_message_between_places() {
    let mut w = World::new(&["Asha", "Ben", "Courier"]);
    let (ben, _) = w.befriend(0, 1);
    w.place(0, 0.0);
    w.place(1, 5000.0);
    w.place(2, 10.0);
    let id = say(&mut w, 0, ben, "carried");
    w.run(60);
    assert!(w.texts(1).is_empty());
    w.place(2, 2500.0);
    w.run(3600);
    w.place(2, 4990.0);
    w.run(20);
    assert_eq!(w.texts(1), ["carried"]);
    assert_eq!(delivered(&w, 0, id), 0);
    w.place(2, 10.0); // the courier walks back with the receipt
    w.run(20);
    assert_eq!(delivered(&w, 0, id), 1);
}

#[test]
fn undeliverable_messages_expire_and_say_so() {
    let mut w = World::new(&["Asha", "Ben"]);
    let (ben, _) = w.befriend(0, 1);
    let id = say(&mut w, 0, ben, "nobody here");
    w.now += 74 * 3600;
    w.run(5);
    assert!(w.phones[0].events.contains(&Event::Expired { contact: ben, id }));
    // At most the retried key change is left. Who starts it is random.
    assert!(w.phones[0].engine.carrying() <= 1);
}

#[test]
fn a_listener_learns_no_names_text_or_stable_ids() {
    let mut w = World::new(&["AshaSecretName", "BenSecretName", "Relay"]);
    let (ben, _) = w.befriend(0, 1);
    for (i, x) in [(0, 0.0), (2, 25.0), (1, 50.0)] {
        w.place(i, x);
    }
    w.run(20);
    for _ in 0..20 {
        say(&mut w, 0, ben, "the very same words");
    }
    w.run(20);
    assert_eq!(w.texts(1).len(), 20);
    let air = w.air.concat();
    for secret in ["the very same words", "AshaSecretName", "BenSecretName"] {
        assert!(!contains(&air, secret.as_bytes()));
    }
}

#[test]
fn even_a_relaying_attacker_sees_only_random_looking_packets() {
    let (mut a, mut b) = (Engine::new("Asha"), Engine::new("Ben"));
    let card = a.invite(START).unwrap();
    let (_, reply) = b.accept(&card, START).unwrap();
    let ben = a.finish(&reply, START).unwrap();
    let mut raws: Vec<Vec<u8>> = vec![];
    for i in 0..30 {
        a.send(ben, text(&"x".repeat(i * 20)), None, START).unwrap();
    }
    for job in a.tick(START, Reach::Internet).1 {
        if let Net::Post { raw, .. } = job {
            raws.push(raw);
        }
    }
    // 30 texts, the automatic presence message, and a key change if A starts it.
    assert!((31..=32).contains(&raws.len()));
    for (i, r) in raws.iter().enumerate() {
        assert!(SIZES.contains(&r.len()));
        for s in &raws[..i] {
            // No 6-byte run is shared after the version, hops and expiry.
            let (r, s) = (&r[6..], &s[6..]);
            assert!(!r.windows(6).any(|x| contains(s, x)), "two packets share visible bytes");
        }
    }
}

#[test]
fn beacons_rotate_and_only_contacts_recognise_them() {
    let mut w = World::new(&["Asha", "Ben", "Stranger"]);
    let (_, asha) = w.befriend(0, 1);
    w.befriend(1, 2);
    w.place(0, 0.0);
    w.place(1, 10.0);
    w.run(20);
    let seen: std::collections::HashSet<_> =
        (0..96).map(|i| w.phones[0].engine.beacon(START + i * 900)).collect();
    assert_eq!(seen.len(), 96, "a new beacon every 15 minutes");
    let (b, now) = (w.phones[0].engine.beacon(w.now), w.now);
    assert_eq!(w.phones[1].engine.on_beacon(b, now), Some(asha));
    assert_eq!(w.phones[2].engine.on_beacon(b, now), None);
}

#[test]
fn a_removed_contact_can_no_longer_follow_you() {
    let mut w = World::new(&["Asha", "Ben", "Cara"]);
    let (ben, _) = w.befriend(0, 1);
    w.befriend(0, 2);
    for i in 0..3 {
        w.place(i, i as f64 * 10.0);
    }
    w.run(20);
    let now = w.now;
    w.phones[0].engine.remove(ben, now).unwrap();
    w.place(0, 9000.0);
    w.place(0, 0.0);
    w.run(20);
    let (b, now) = (w.phones[0].engine.beacon(w.now), w.now);
    assert_eq!(w.phones[1].engine.on_beacon(b, now), None);
    assert!(w.phones[2].engine.on_beacon(b, now).is_some());
}

#[test]
fn tampered_packets_are_rejected_and_harmless() {
    let (mut a, mut b) = (Engine::new("Asha"), Engine::new("Ben"));
    let card = a.invite(START).unwrap();
    let (_, reply) = b.accept(&card, START).unwrap();
    let ben = a.finish(&reply, START).unwrap();
    a.send(ben, text("real"), None, START).unwrap();
    let raws: Vec<_> = a
        .tick(START, Reach::Internet)
        .1
        .into_iter()
        .filter_map(|n| if let Net::Post { raw, .. } = n { Some(raw) } else { None })
        .collect();
    for raw in &raws {
        for i in (6..raw.len()).step_by(7) {
            let mut bad = raw.clone();
            bad[i] ^= 1;
            assert_eq!(b.on_fetched(&bad, START), []);
        }
    }
    let got: Vec<_> = raws.iter().flat_map(|r| b.on_fetched(r, START)).collect();
    assert!(matches!(&got[..], [Event::Message { letter, .. }] if letter.body == text("real")));
    for r in &raws {
        assert_eq!(b.on_fetched(r, START), [], "replays are ignored");
    }
}

#[test]
fn cards_cannot_be_reused_or_forged() {
    let (mut a, mut b, mut c) = (Engine::new("A"), Engine::new("B"), Engine::new("C"));
    let card = a.invite(START).unwrap();
    let (b_sees_a, reply) = b.accept(&card, START).unwrap();
    let a_sees_b = a.finish(&reply, START).unwrap();
    assert_eq!(a.safety_number(a_sees_b), b.safety_number(b_sees_a));
    let (_, second) = c.accept(&card, START).unwrap();
    assert_eq!(a.finish(&second, START), Err(Error::UnknownInvite));
    let old = a.invite(START).unwrap();
    let (_, late) = c.accept(&old, START).unwrap();
    assert_eq!(a.finish(&late, START + 80 * 3600), Err(Error::UnknownInvite));
    for junk in ["", "mesh1:", "mesh1:AAAA", "hello"] {
        assert!(b.accept(junk, START).is_err());
    }
}

#[test]
fn restart_keeps_chats_and_needs_the_right_key() {
    let mut w = World::new(&["Asha", "Ben"]);
    let (ben, asha) = w.befriend(0, 1);
    say(&mut w, 0, ben, "sent before restart");
    let now = w.now;
    for i in 0..2 {
        let saved = w.phones[i].engine.export(&[7; 32]);
        assert!(!contains(&saved, b"Asha") && !contains(&saved, b"Ben"));
        assert!(Engine::import(&saved, &[8; 32], now).is_err());
        w.phones[i].engine = Engine::import(&saved, &[7; 32], now).unwrap();
    }
    w.place(0, 0.0);
    w.place(1, 10.0);
    w.run(20);
    say(&mut w, 1, asha, "reply after restart");
    w.run(20);
    assert_eq!(w.texts(1), ["sent before restart"]);
    assert_eq!(w.texts(0), ["reply after restart"]);
}

#[test]
fn internet_delivers_across_cities_and_the_relay_reads_nothing() {
    let mut w = World::new(&["Asha", "Ben"]);
    let (store, _) = start_relay(&mut w);
    let (ben, asha) = w.befriend(0, 1);
    w.phones[0].online = true;
    let id = say(&mut w, 0, ben, "far away"); // Ben is offline for now
    w.run(20);
    assert!(w.texts(1).is_empty());
    let held = store.lock().unwrap().everything();
    assert!(!held.is_empty());
    assert!(!contains(&held, b"far away") && !contains(&held, b"Asha"));
    w.phones[1].online = true;
    w.run(30);
    say(&mut w, 1, asha, "got it");
    w.run(30);
    assert_eq!(w.texts(1), ["far away"]);
    assert_eq!(w.texts(0), ["got it"]);
    assert_eq!(delivered(&w, 0, id), 1);
    assert!(store.lock().unwrap().everything().is_empty(), "relay deletes delivered messages");
}

#[test]
fn switches_from_internet_to_bluetooth_without_duplicates() {
    let mut w = World::new(&["Asha", "Ben"]);
    start_relay(&mut w);
    let (ben, _) = w.befriend(0, 1);
    w.phones[0].online = true;
    w.phones[1].online = true;
    say(&mut w, 0, ben, "one");
    w.run(30);
    w.relay = None; // the internet goes down for everyone
    say(&mut w, 0, ben, "two");
    w.run(60);
    assert_eq!(w.texts(1), ["one"]);
    w.place(0, 0.0);
    w.place(1, 20.0);
    w.run(20);
    start_relay(&mut w);
    say(&mut w, 0, ben, "three"); // now both routes are open
    w.run(120);
    assert_eq!(w.texts(1), ["one", "two", "three"]);
}

#[test]
fn photo_arrives_over_the_internet_intact() {
    let mut w = World::new(&["Asha", "Ben"]);
    let (store, _) = start_relay(&mut w);
    let (ben, _) = w.befriend(0, 1);
    w.phones[0].online = true;
    w.phones[1].online = true;
    let photo: Vec<u8> = (0..300_001u32).map(|i| (i * 7 % 251) as u8).collect();
    let now = w.now;
    let e = &mut w.phones[0].engine;
    let file = e.attach("cat.jpg", "image/jpeg", &photo, now).unwrap();
    e.send(ben, Body::File { file, caption: "look".into() }, None, now).unwrap();
    w.run(5);
    assert!(!contains(&store.lock().unwrap().everything(), &photo[..64]));
    w.run(60);
    let got = w.phones[1].events.iter().find_map(|e| match e {
        Event::FileReady { file, data, .. } => Some((file.name.clone(), data.clone())),
        _ => None,
    });
    assert!(got == Some(("cat.jpg".into(), photo)));
}

#[test]
fn damaged_files_are_refused() {
    let (file, sealed) = Attachment::encrypt("a", "b", &[9; 50_000]).unwrap();
    let piece = 32 * 1024 + 16;
    assert_eq!(sealed.len(), 2 * piece);
    assert_eq!(file.open(&sealed).unwrap(), [9; 50_000]);
    let mut bad = sealed.clone();
    bad[100] ^= 1;
    assert!(file.open(&bad).is_none());
    assert!(file.open(&[&sealed[piece..], &sealed[..piece]].concat()).is_none(), "pieces cannot be reordered");
    assert!(file.open(&sealed[..piece]).is_none(), "nothing can be cut off");
}

#[test]
fn length_limits_hold_for_first_and_later_messages() {
    let mut a = Engine::new("A");
    let mut b = Engine::new("B");
    let (_, reply) = b.accept(&a.invite(START).unwrap(), START).unwrap();
    let c = a.finish(&reply, START).unwrap();
    assert!(a.send(c, text(&"é".repeat((MAX_BODY - 20) / 2)), None, START).is_ok());
    assert_eq!(a.send(c, text(&"x".repeat(MAX_BODY + 1)), None, START).unwrap_err(), Error::TooLong);
}

#[test]
fn junk_from_other_phones_never_crashes_or_fills_memory() {
    use rand::{Rng, RngCore, SeedableRng, rngs::StdRng};
    let mut rng = StdRng::seed_from_u64(1);
    let mut r = Router::new(Config { max_bytes: 20_000, max_link_bytes_per_min: 1 << 30 });
    r.link_up(1);
    for _ in 0..20_000 {
        let mut junk = vec![0u8; rng.gen_range(0..400)];
        rng.fill_bytes(&mut junk);
        if let Some(b) = junk.first_mut() {
            *b %= 6;
        }
        if let Some(f) = Frame::decode(&junk) {
            r.on_frame(1, f, START);
        }
    }
    r.tick(START + 10);
    for i in 0..500u32 {
        let mut p = vec![0u8; 192];
        rng.fill_bytes(&mut p);
        p[0] = mesh_core::packet::VERSION;
        p[1] = 7;
        p[2..6].copy_from_slice(&((START / 3600) as u32 + 24).to_be_bytes());
        p[6..10].copy_from_slice(&i.to_be_bytes());
        let id = Packet::parse(&p, START).unwrap().id();
        r.on_frame(1, Frame::Data(p.clone()), START);
        assert!(!r.carries(&id), "unrequested packets are dropped");
        r.on_frame(1, Frame::Offer(vec![mesh_core::router::short(&p)]), START);
        r.on_frame(1, Frame::Data(p), START);
    }
    assert!(r.carrying() > 0 && r.carrying() * 192 <= 20_000);
}

/// Asha, Ben and Cara who all know each other, standing close together.
fn trio() -> (World, [[u64; 3]; 3]) {
    let mut w = World::new(&["Asha", "Ben", "Cara"]);
    let mut id = [[0; 3]; 3];
    for (a, b) in [(0, 1), (0, 2), (1, 2)] {
        (id[a][b], id[b][a]) = w.befriend(a, b);
    }
    for i in 0..3 {
        w.place(i, i as f64 * 10.0);
    }
    w.run(20);
    (w, id)
}

fn group_say(w: &mut World, from: usize, g: [u8; 16], s: &str) {
    let now = w.now;
    let (_, out) = w.phones[from].engine.send_group(g, text(s), None, now).unwrap();
    w.deliver(from, out);
}

#[test]
fn group_chat_works_offline_and_removal_sticks() {
    let (mut w, id) = trio();
    let now = w.now;
    let (g, out) = w.phones[0].engine.create_group("Trek", &[id[0][1], id[0][2]], now).unwrap();
    w.deliver(0, out);
    w.run(10);
    group_say(&mut w, 1, g, "from Ben");
    w.run(10);
    assert_eq!(w.texts(0), ["from Ben"]);
    assert_eq!(w.texts(2), ["from Ben"]);

    let now = w.now;
    assert_eq!(w.phones[1].engine.set_members(g, &[], now).unwrap_err(), Error::NotAdmin);
    let out = w.phones[0].engine.set_members(g, &[id[0][2]], now).unwrap();
    w.deliver(0, out);
    w.run(10);
    assert!(w.phones[1].engine.groups().is_empty());
    group_say(&mut w, 2, g, "without Ben");
    w.run(10);
    assert_eq!(w.texts(0), ["from Ben", "without Ben"]);
    assert!(w.texts(1).is_empty());

    let now = w.now;
    let out = w.phones[2].engine.leave_group(g, now).unwrap();
    w.deliver(2, out);
    w.run(10);
    assert_eq!(w.phones[0].engine.groups()[&g].members.len(), 1);
}

#[test]
fn outsiders_cannot_post_to_or_take_over_a_group() {
    let (mut w, id) = trio();
    let now = w.now;
    let (g, out) = w.phones[0].engine.create_group("Two", &[id[0][1]], now).unwrap();
    w.deliver(0, out);
    w.run(10);
    // Cara learns the group id and pretends to be a member, then the admin.
    let real = w.phones[0].engine.groups()[&g].clone();
    for body in [
        text("let me in"),
        Body::GroupInfo { group: mesh_core::engine::Group { revision: 99, name: "Stolen".into(), ..real.clone() } },
        Body::GroupInfo { group: mesh_core::engine::Group { revision: 99, admin: [0; 32], ..real.clone() } },
    ] {
        let now = w.now;
        let out = w.phones[2].engine.send_as_group_member_for_tests(id[2][1], g, body, now);
        w.deliver(2, out);
    }
    w.run(10);
    assert!(w.texts(1).is_empty());
    assert_eq!(w.phones[1].engine.groups()[&g], real);
}

#[test]
fn group_message_that_arrives_before_the_group_is_not_lost() {
    let (mut w, id) = trio();
    w.place(2, 9000.0); // Cara walks away
    let now = w.now;
    let (g, out) = w.phones[0].engine.create_group("Late", &[id[0][1], id[0][2]], now).unwrap();
    w.deliver(0, out);
    w.place(0, 5000.0); // Asha leaves at once, then Ben writes
    w.run(10);
    let now = w.now;
    let out = w.phones[1].engine.send_as_group_member_for_tests(id[1][2], g, text("early"), now);
    w.deliver(1, out);
    w.run(10);
    w.place(2, 20.0);
    w.run(30);
    w.place(0, 0.0);
    w.run(30);
    assert_eq!(w.texts(2), ["early"]);
}

#[test]
fn replies_reactions_edits_deletes_and_timers_arrive_as_sent() {
    let (mut w, id) = trio();
    let first = say(&mut w, 0, id[0][1], "typo");
    let bodies = [
        Body::Text { text: "reply".into(), reply_to: Some(first) },
        Body::Reaction { to: first, emoji: "👍".into() },
        Body::Edit { target: first, text: "fixed".into() },
        Body::Delete { target: first },
        Body::Read { up_to: first },
    ];
    for b in &bodies {
        let now = w.now;
        let (_, out) = w.phones[0].engine.send(id[0][1], b.clone(), Some(60), now).unwrap();
        w.deliver(0, out);
    }
    w.run(10);
    let got: Vec<_> = w.phones[1]
        .events
        .iter()
        .filter_map(|e| match e {
            Event::Message { letter, .. } if letter.vanish_secs == Some(60) => Some(letter.body.clone()),
            _ => None,
        })
        .collect();
    assert_eq!(got, bodies);
}

#[test]
fn pin_lock_decoy_and_panic_wipe() {
    let device = [3; 32];
    let mut e = Engine::new("Asha");
    e.invite(START).unwrap();
    let real = e.export(&[1; 32]);
    let mut v = Vault::create(&device, "4711", &real).unwrap();
    assert_eq!(v.open(&device, "4711").unwrap(), real);
    assert!(v.open(&device, "0000").is_none());
    assert!(v.open(&[4; 32], "4711").is_none(), "useless without this phone's hardware key");

    let before = v.as_bytes().len();
    v.set_decoy(&device, "4711", "1234", b"harmless").unwrap();
    assert_eq!(v.as_bytes().len(), before, "a decoy does not change the file size");
    assert_eq!(v.open(&device, "1234").unwrap(), b"harmless");
    assert_eq!(v.open(&device, "4711").unwrap(), real);
    assert!(v.set_decoy(&device, "4711", "4711", b"x").is_err(), "the two PINs must differ");

    // Saving from the decoy must not damage or reveal the real chats.
    v.save(&device, "1234", b"harmless, edited").unwrap();
    assert_eq!(v.open(&device, "4711").unwrap(), real);
    let mut v = Vault::from_bytes(v.as_bytes().to_vec()).unwrap();
    assert_eq!(v.open(&device, "1234").unwrap(), b"harmless, edited");

    v.wipe();
    assert!(v.open(&device, "4711").is_none() && v.open(&device, "1234").is_none());
    assert!(Vault::create(&device, "1", &vec![0; vault::SLOT]).is_err());
}

#[test]
fn keys_change_with_ml_kem_at_once_and_then_weekly_without_losing_messages() {
    let mut w = World::new(&["Asha", "Ben"]);
    let (ben, asha) = w.befriend(0, 1);
    w.place(0, 0.0);
    w.place(1, 10.0);
    w.run(60);
    assert_eq!(w.phones[0].engine.key_changes(ben), Some(1));
    assert_eq!(w.phones[1].engine.key_changes(asha), Some(1));
    let mut sent = vec![];
    for day in 0..16 {
        let t = format!("day {day}");
        say(&mut w, 0, ben, &t);
        say(&mut w, 1, asha, &t);
        sent.push(t);
        w.run(60);
        w.now += 24 * 3600;
    }
    w.run(60);
    assert_eq!(w.texts(0), sent);
    assert_eq!(w.texts(1), sent);
    assert_eq!(w.phones[0].engine.key_changes(ben), Some(3));
    assert_eq!(w.phones[1].engine.key_changes(asha), Some(3));
}

#[test]
fn a_lost_key_change_is_retried_and_chat_keeps_working() {
    let mut w = World::new(&["Asha", "Ben"]);
    let (ben, asha) = w.befriend(0, 1);
    // Apart for four days: every key change packet expires unseen.
    w.run(60);
    w.now += 4 * 24 * 3600;
    w.place(0, 0.0);
    w.place(1, 10.0);
    say(&mut w, 0, ben, "hi");
    say(&mut w, 1, asha, "hello");
    w.run(60);
    assert_eq!(w.texts(1), ["hi"]);
    assert_eq!(w.texts(0), ["hello"]);
    assert_eq!(w.phones[0].engine.key_changes(ben), Some(1));
    assert_eq!(w.phones[1].engine.key_changes(asha), Some(1));
}

#[test]
fn stealing_a_phones_keys_later_does_not_open_older_packets() {
    use mesh_core::crypto::{PairKeys, pq_answer, pq_finish, pq_offer};
    use mesh_core::packet::{Packet, build};
    let (a0, b0) = (PairKeys { send: [1; 32], recv: [2; 32] }, PairKeys { send: [2; 32], recv: [1; 32] });
    let (seed, ek) = pq_offer();
    let (ct, b1) = pq_answer(&b0, &ek).unwrap();
    let a1 = pq_finish(&a0, &seed, &ct).unwrap();
    assert!(a1.send == b1.recv && a1.recv == b1.send && a1.send != a0.send);
    let (_, old) = build(&a0, 1, b"old", START).unwrap();
    let (_, new) = build(&a1, 1, b"new", START).unwrap();
    assert!(Packet::parse(&old, START).unwrap().open(&b1).is_none());
    assert_eq!(Packet::parse(&new, START).unwrap().open(&b1).unwrap().2, b"new");
    // Knowing the old keys alone does not give the new ones.
    let (_, other) = pq_answer(&b0, &pq_offer().1).unwrap();
    assert!(Packet::parse(&new, START).unwrap().open(&other).is_none());
    assert!(pq_answer(&b0, &ek[1..]).is_none());
    assert!(pq_answer(&b0, &vec![0xff; ek.len()]).is_none(), "malformed keys are refused");
}

#[test]
fn a_waiting_group_message_from_someone_removed_does_no_harm() {
    for removed in [false, true] {
    let (mut w, id) = trio();
    let now = w.now;
    w.place(2, 10_000.0);
    w.run(30);
    let (g, out) = w.phones[2].engine.create_group("Trek", &[id[2][0], id[2][1]], now).unwrap();
    w.deliver(2, out);
    // Ben writes to a group that Asha has not heard of yet.
    let out = w.phones[1].engine.send_as_group_member_for_tests(id[1][0], g, text("early"), now);
    w.deliver(1, out);
    w.run(5);
    if removed {
        w.phones[0].engine.remove(id[0][1], now).unwrap();
    }
    w.place(2, 10.0);
    w.run(60);
    assert_eq!(w.phones[0].engine.groups().len(), 1);
    assert_eq!(w.texts(0).len(), !removed as usize);
    }
}

fn a_packet() -> Vec<u8> {
    let mut a = Engine::new("A");
    let mut b = Engine::new("B");
    let (_, reply) = b.accept(&a.invite(START).unwrap(), START).unwrap();
    let c = a.finish(&reply, START).unwrap();
    a.send(c, text("hi"), None, START).unwrap();
    a.tick(START + 60, Reach::Internet).1.into_iter().find_map(|n| if let Net::Post { raw, .. } = n { Some(raw) } else { None }).unwrap()
}

#[test]
fn a_forged_copy_cannot_keep_the_real_packet_out() {
    use mesh_core::router::short;
    let (real, mut fake) = (a_packet(), vec![]);
    fake.clone_from(&real);
    *fake.last_mut().unwrap() ^= 1;
    let id = Packet::parse(&real, START).unwrap().id();
    assert_eq!(id, Packet::parse(&fake, START).unwrap().id());
    let mut r = Router::new(Config::default());
    r.link_up(1);
    r.link_up(2);
    r.on_frame(1, Frame::Offer(vec![short(&fake)]), START);
    assert!(r.on_frame(1, Frame::Data(fake.clone()), START).1.is_some());
    let (out, _, _) = r.on_frame(2, Frame::Offer(vec![short(&real)]), START);
    assert_eq!(out, [(2, Frame::Want(vec![short(&real)]))]);
    let (_, packet, _) = r.on_frame(2, Frame::Data(real.clone()), START);
    assert_eq!((packet.unwrap()[2..].to_vec(), r.carrying()), (real[2..].to_vec(), 2));
    let mut fewer_hops = real.clone();
    fewer_hops[1] -= 1;
    assert_eq!(short(&fewer_hops), short(&real), "the same packet by another way is not new");
}

#[test]
fn one_neighbour_cannot_fill_the_memory_or_drain_the_radio() {
    let mut r = Router::new(Config::default());
    r.link_up(1);
    let (mut asked, mut n) = (0, 0u64);
    for minute in 0..3 {
        for _ in 0..2_000 {
            let ids = (0..500).map(|i| (n + i).to_be_bytes()).collect();
            n += 500;
            for (_, f) in r.on_frame(1, Frame::Offer(ids), START + minute).0 {
                if let Frame::Want(v) = f {
                    asked += v.len();
                }
            }
        }
    }
    assert_eq!(asked, 5_000);
    assert!(r.remembered() <= 30_000, "{}", r.remembered());

    let raw = a_packet();
    let s = mesh_core::router::short(&raw);
    r.insert(raw.clone(), true, START);
    let later = START + 120;
    let sent: usize = (0..200).map(|_| r.on_frame(1, Frame::Want(vec![s; 500]), later).0.len() * raw.len()).sum();
    assert!(sent > 0 && sent <= 1 << 20, "{sent}");
}

#[test]
fn nobody_can_change_the_header_and_replay() {
    use mesh_core::crypto::PairKeys;
    let (a, b) = (PairKeys { send: [1; 32], recv: [2; 32] }, PairKeys { send: [2; 32], recv: [1; 32] });
    let (_, raw) = mesh_core::packet::build(&a, 1, b"once", START).unwrap();
    assert!(Packet::parse(&raw, START).unwrap().open(&b).is_some());
    let mut later = raw.clone();
    later[5] += 1;
    assert!(Packet::parse(&later, START).unwrap().open(&b).is_none(), "a longer life would outlast the memory of having read it");
    let mut hop = raw;
    hop[1] -= 1;
    assert!(Packet::parse(&hop, START).unwrap().open(&b).is_some());
}
