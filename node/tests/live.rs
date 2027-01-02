//! Phones in real time, each with its own clock and several requests at once,
//! as in the app. Runs against a relay made here, or a real one:
//! `LIVE_RELAY=https://… LIVE_NAMES=https://… cargo test -p mesh-node --test live -- --nocapture`

use mesh_node::{Action, Node};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs()
}

#[derive(Default)]
struct Seen {
    events: Vec<(Instant, Value)>,
    files: BTreeMap<u64, Vec<u8>>,
    requests: usize,
    wire: Vec<u8>,
}

struct Inner {
    node: Mutex<Node>,
    seen: Mutex<Seen>,
    bell: Condvar,
    web: ureq::Agent,
}

#[derive(Clone)]
struct Phone(Arc<Inner>);

impl Phone {
    fn new(name: &str, key: u8, relay: &str) -> Self {
        let web = ureq::Agent::config_builder().timeout_global(Some(Duration::from_secs(260))).build().into();
        let p = Self(Arc::new(Inner { node: Mutex::new(Node::create(name, [key; 32])), seen: Mutex::default(), bell: Condvar::new(), web }));
        p.cmd(json!({"cmd": "set_relay", "url": relay}));
        let q = p.clone();
        std::thread::spawn(move || {
            loop {
                let a = q.0.node.lock().unwrap().tick(now(), true);
                q.run(a);
                std::thread::sleep(Duration::from_secs(5));
            }
        });
        p
    }

    fn run(&self, actions: Vec<Action>) -> Option<Value> {
        let mut reply = None;
        for a in actions {
            match a {
                Action::Http { id, method, url, body, .. } => {
                    let p = self.clone();
                    let mut s = self.0.seen.lock().unwrap();
                    s.requests += 1;
                    s.wire.extend([url.as_bytes(), &body].concat());
                    std::thread::spawn(move || {
                        let r = match method {
                            "GET" => p.0.web.get(&url).call(),
                            "PUT" => p.0.web.put(&url).send(&body[..]),
                            _ => p.0.web.post(&url).send(&body[..]),
                        };
                        let answer = r.ok().and_then(|mut r| r.body_mut().read_to_vec().ok());
                        p.0.seen.lock().unwrap().wire.extend(answer.iter().flatten());
                        let a = p.0.node.lock().unwrap().on_http(id, answer.as_deref(), now());
                        p.run(a);
                    });
                }
                Action::Event(v) => {
                    self.0.seen.lock().unwrap().events.push((Instant::now(), v));
                    self.0.bell.notify_all();
                }
                Action::SaveFile { file, sealed } => drop(self.0.seen.lock().unwrap().files.insert(file, sealed)),
                Action::Reply(v) => reply = Some(v),
                _ => {}
            }
        }
        reply
    }

    fn cmd(&self, c: Value) -> Value {
        self.cmd_with(c, &[])
    }

    fn cmd_with(&self, c: Value, file: &[u8]) -> Value {
        let a = self.0.node.lock().unwrap().command_with(&c, file, now());
        let r = self.run(a).expect("a reply");
        assert!(r["error"].is_null(), "{c}: {r}");
        r["ok"].clone()
    }

    fn until(&self, what: &str, ok: impl Fn(&Value) -> bool) -> (Instant, Value) {
        let end = Instant::now() + Duration::from_secs(60);
        let mut s = self.0.seen.lock().unwrap();
        loop {
            if let Some(e) = s.events.iter().find(|e| ok(&e.1)) {
                return e.clone();
            }
            let left = end.saturating_duration_since(Instant::now());
            assert!(!left.is_zero(), "no {what} within a minute: {:?}", s.events);
            s = self.0.bell.wait_timeout(s, left).unwrap().0;
        }
    }

    fn told(&self, what: &str) -> Value {
        self.until(what, |e| e["type"] == "name" && e["what"] == what).1
    }
}

fn servers() -> (String, String) {
    if let Ok(r) = std::env::var("LIVE_RELAY") {
        return (r, std::env::var("LIVE_NAMES").unwrap());
    }
    let relay = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let names = tiny_http::Server::http("127.0.0.1:0").unwrap();
    let urls = (format!("http://{}", relay.local_addr().unwrap()), format!("http://{}", names.server_addr()));
    std::thread::spawn(move || mesh_relay::serve(relay, Default::default(), now, Default::default()));
    std::thread::spawn(move || codeword_directory::serve(&names, &codeword_directory::Directory::new(Default::default(), None, now()), now, None, &mesh_relay::Budget::new(u64::MAX)));
    urls
}

#[test]
fn strangers_meet_by_name_then_chat_and_share_a_photo() {
    let (relay, names) = servers();
    let (asha, ben) = (Phone::new("Ashalata", 1, &relay), Phone::new("Benjamin", 2, &relay));
    for p in [&asha, &ben] {
        p.cmd(json!({"cmd": "name_server", "url": names}));
    }
    let name = format!("testben.{:06}", rand::random::<u32>() % 1_000_000);
    ben.cmd(json!({"cmd": "name_reserve", "name": name}));
    ben.told("reserved");
    asha.cmd(json!({"cmd": "name_find", "name": name}));
    asha.told("found");
    asha.cmd(json!({"cmd": "name_ask", "name": name}));
    asha.told("sent");
    println!("{} reserved, found and asked", name);
    let asked = (0..90).find_map(|_| {
        // The real app looks once a minute.
        let n = ben.cmd(json!({"cmd": "names"}));
        std::thread::sleep(Duration::from_secs(1));
        n["asked"].as_array().and_then(|r| r.first().cloned())
    });
    println!("the request: {asked:?}");
    let (to_ben, to_asha) = match asked {
        Some(r) => {
            ben.cmd(json!({"cmd": "name_accept", "id": r["id"]}));
            (contact(&asha), contact(&ben))
        }
        None => panic!("the request did not come"),
    };

    let big: Vec<u8> = (0..700_000u32).map(|i| (i.wrapping_mul(i) >> 7) as u8).collect();
    for (from, to, who, text) in [(&asha, &ben, to_ben, "hello over the relay"), (&ben, &asha, to_asha, "and back again")] {
        let t = Instant::now();
        let id = from.cmd(json!({"cmd": "send", "contact": who, "text": text}))["msg"].clone();
        let sent = from.until("tick", |e| e["type"] == "sent" && e["msg"] == id).0;
        let at = to.until("text", |e| e["text"] == text).0;
        let got = from.until("receipt", |e| e["type"] == "delivered" && e["msg"] == id).0;
        println!("one tick after {:?}, text there after {:?}, two ticks after {:?}", sent - t, at - t, got - t);
        assert_eq!(from.0.seen.lock().unwrap().events.iter().filter(|e| e.1["type"] == "sent" && e.1["msg"] == id).count(), 1);
    }
    let t = Instant::now();
    asha.cmd_with(json!({"cmd": "send_file", "contact": to_ben, "name": "chat.png", "mime": "image/png", "caption": "a photo"}), &big);
    let (at, _) = ben.until("photo", |e| e["type"] == "file");
    println!("photo of {} bytes there after {:?}", big.len(), at - t);
    let sealed = ben.0.seen.lock().unwrap().files.values().next_back().unwrap().clone();
    assert!(ben.0.node.lock().unwrap().open_file(&sealed).unwrap() == big);
    std::thread::sleep(Duration::from_secs(3));
    for p in [&asha, &ben] {
        let s = p.0.seen.lock().unwrap();
        println!("{} requests, {} bytes", s.requests, s.wire.len());
        // Long names, because three letters turn up in random bytes by chance.
        for words in ["hello over", "and back", "chat.png", "a photo", "Ashalata", "Benjamin", "testben"] {
            assert!(!s.wire.windows(words.len()).any(|w| w == words.as_bytes()), "{words} could be read");
        }
    }
}

fn contact(p: &Phone) -> u64 {
    let end = Instant::now() + Duration::from_secs(60);
    while Instant::now() < end {
        if let Some(id) = p.cmd(json!({"cmd": "contacts"}))[0]["id"].as_u64() {
            return id;
        }
        std::thread::sleep(Duration::from_millis(200));
    }
    panic!("no contact");
}

#[test]
fn everything_moves_to_a_new_phone() {
    let (relay, _) = servers();
    let (old, new) = (Phone::new("Movinganna", 3, &relay), Phone::new("Blankphone", 4, &relay));
    old.cmd(json!({"cmd": "set_pin", "pin": "482913"}));
    old.cmd(json!({"cmd": "save_chats", "chats": "every chat of mine"}));
    let card = new.cmd(json!({"cmd": "move_in"}))["card"].clone();
    let card = old.cmd(json!({"cmd": "move_out", "pin": "482913", "card": card}))["card"].clone();
    let start = Instant::now();
    new.cmd(json!({"cmd": "move_scan", "card": card}));
    let wait = |p: &Phone, what: &str, secs: u64, ok: &dyn Fn(&Value) -> bool| {
        let end = Instant::now() + Duration::from_secs(secs);
        loop {
            // Each command also asks for what is next.
            let m = p.cmd(json!({"cmd": "move_status"}))["moving"].clone();
            if ok(&m) {
                return;
            }
            assert!(Instant::now() < end, "never {what}: {m}");
            new.cmd(json!({"cmd": "move_status"}));
            std::thread::sleep(Duration::from_millis(500));
        }
    };
    wait(&old, "ready", 40, &|m| m["step"] == "ready");
    let photo: Vec<u8> = (0..9u32 << 20).map(|i| (i.wrapping_mul(2_654_435_761) >> 24) as u8).collect();
    old.cmd(json!({"cmd": "move_begin", "bytes": photo.len()}));
    old.cmd_with(json!({"cmd": "move_file", "number": 50}), &photo);
    old.cmd(json!({"cmd": "move_finish"}));
    let gone = |p: &Phone, what: &str| p.0.seen.lock().unwrap().events.iter().any(|e| e.1["type"] == "move" && e.1["what"] == what);
    let end = Instant::now() + Duration::from_secs(90);
    while !gone(&old, "gone") {
        assert!(Instant::now() < end, "the old phone never heard the end: {}", new.cmd(json!({"cmd": "move_status"})));
        let a = old.0.node.lock().unwrap().tick(now(), true);
        old.run(a);
        new.cmd(json!({"cmd": "move_status"}));
        std::thread::sleep(Duration::from_millis(500));
    }
    println!("moved 9 MB in {:?}", start.elapsed());
    assert!(gone(&new, "arrived"));
    assert_eq!(new.cmd(json!({"cmd": "load_chats"}))["chats"], "every chat of mine");
    assert_eq!(new.cmd(json!({"cmd": "status"}))["name"], "Movinganna");
    let sealed = new.0.seen.lock().unwrap().files[&50].clone();
    assert!(new.0.node.lock().unwrap().open_file(&sealed).unwrap() == photo);
    for p in [&old, &new] {
        let s = p.0.seen.lock().unwrap();
        assert!(!s.wire.windows(18).any(|w| w == b"every chat of mine"));
    }
}
