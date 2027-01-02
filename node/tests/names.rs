//! Usernames, between phones that share only the internet.

use codeword_directory::{Book, Directory};
use mesh_core::names::{Id, Put, owner_of, stretch, lock_record};
use mesh_node::{Action, Node};
use serde_json::{Value, json};
use std::collections::VecDeque;
use std::sync::{Arc, atomic::{AtomicU64, Ordering::SeqCst}};

const T: u64 = 1_800_000_000;
const DAY: u64 = 24 * 3600;

struct Phone {
    node: Node,
    disk: [Vec<u8>; 2],
    backup: Vec<u8>,
    events: Vec<Value>,
}

struct Web {
    now: u64,
    clock: Arc<AtomicU64>,
    phones: Vec<Phone>,
    relay: String,
    names: String,
    book: &'static Directory,
    wire: Vec<u8>,
    sizes: Vec<(String, usize)>,
    is_down: bool,
}

fn http(method: &str, url: &str, body: &[u8]) -> Option<Vec<u8>> {
    let r = match method {
        "GET" => ureq::get(url).call(),
        "PUT" => ureq::put(url).send(body),
        _ => ureq::post(url).send(body),
    };
    r.ok()?.body_mut().read_to_vec().ok()
}

fn has(all: &[u8], s: &str) -> bool {
    all.windows(s.len()).any(|w| w == s.as_bytes())
}

impl Web {
    fn new(people: &[&str]) -> Self {
        let clock = Arc::new(AtomicU64::new(T));
        let book: &'static Directory = Box::leak(Box::new(Directory::new(Default::default(), None, T)));
        let (relay, names) = (std::net::TcpListener::bind("127.0.0.1:0").unwrap(), tiny_http::Server::http("127.0.0.1:0").unwrap());
        let (r, n) = (format!("http://{}", relay.local_addr().unwrap()), format!("http://{}", names.server_addr()));
        let (a, b) = (clock.clone(), clock.clone());
        std::thread::spawn(move || mesh_relay::serve(relay, Default::default(), move || a.load(SeqCst), mesh_relay::Options { hold: std::time::Duration::ZERO, ..Default::default() }));
        std::thread::spawn(move || codeword_directory::serve(&names, book, || b.load(SeqCst), None, &mesh_relay::Budget::new(u64::MAX)));
        let phones = people.iter().enumerate().map(|(i, p)| Phone { node: Node::create(p, [i as u8 + 1; 32]), disk: Default::default(), backup: vec![], events: vec![] });
        let mut w = Self { now: T, clock, phones: phones.collect(), relay: r, names: n, book, wire: vec![], sizes: vec![], is_down: false };
        for i in 0..people.len() {
            w.connect(i);
        }
        w
    }

    fn connect(&mut self, i: usize) {
        let (r, n) = (self.relay.clone(), self.names.clone());
        self.cmd(i, json!({"cmd": "set_relay", "url": r}));
        self.cmd(i, json!({"cmd": "name_server", "url": n}));
    }

    fn cmd(&mut self, i: usize, c: Value) -> Value {
        let a = self.phones[i].node.command(&c, self.now);
        self.run(i, a).expect("one reply")
    }

    fn run(&mut self, i: usize, actions: Vec<Action>) -> Option<Value> {
        let (mut reply, mut queue) = (None, VecDeque::from(actions));
        while let Some(a) = queue.pop_front() {
            match a {
                Action::Save(d) => self.phones[i].disk[0] = d,
                Action::SaveVault(d) => self.phones[i].disk[1] = d,
                Action::SaveRecovery(d) => self.phones[i].backup = d,
                Action::Http { id, method, url, body, .. } => {
                    self.wire.extend([url.as_bytes(), &body].concat());
                    self.sizes.push((url.clone(), body.len()));
                    let r = if self.is_down { None } else { http(method, &url, &body) };
                    self.wire.extend(r.iter().flatten());
                    queue.extend(self.phones[i].node.on_http(id, r.as_deref(), self.now));
                }
                Action::Event(v) => self.phones[i].events.push(v),
                Action::Reply(v) => reply = Some(v),
                _ => {}
            }
        }
        reply
    }

    fn wait(&mut self, secs: u64) {
        for _ in 0..secs.div_ceil(20) {
            self.now += 20;
            self.clock.store(self.now, SeqCst);
            for i in 0..self.phones.len() {
                let a = self.phones[i].node.tick(self.now, true);
                self.run(i, a);
            }
        }
    }

    /// What the phone was told since the last time.
    fn told(&mut self, i: usize) -> Vec<String> {
        let all = std::mem::take(&mut self.phones[i].events);
        all.iter().filter(|e| e["type"] == "name").map(|e| format!("{}{}", e["what"].as_str().unwrap(), if e["changed"] == true { "!" } else { "" })).collect()
    }

    fn reserve(&mut self, i: usize, name: &str) -> Vec<String> {
        self.cmd(i, json!({"cmd": "name_reserve", "name": name}));
        self.told(i)
    }

    fn find(&mut self, i: usize, name: &str) -> Vec<String> {
        self.cmd(i, json!({"cmd": "name_find", "name": name}));
        self.told(i)
    }

    fn names(&mut self, i: usize) -> Value {
        self.cmd(i, json!({"cmd": "names"}))["ok"].clone()
    }

    fn restart(&mut self, i: usize) {
        let p = &mut self.phones[i];
        p.node = Node::restore(&p.disk[0], &p.disk[1], &[], [i as u8 + 1; 32], self.now).unwrap();
    }
}

#[test]
fn strangers_meet_by_name_and_the_server_learns_nothing_readable() {
    let mut w = Web::new(&["Asha", "Ben"]);
    assert_eq!(w.reserve(0, "@Leela.2741"), ["reserved"]);
    assert_eq!(w.find(1, "leela.2742"), ["nobody"]);
    assert_eq!(w.find(1, "leela.2741"), ["found"]);
    let bad = w.cmd(1, json!({"cmd": "name_ask", "text": "see evil.com"}));
    assert_eq!(bad["error"], "HasLink");
    w.cmd(1, json!({"cmd": "name_ask", "text": "We met at the lake"}));
    assert_eq!(w.told(1), ["sent"]);
    w.restart(1);
    w.wait(60);
    assert_eq!(w.told(0), ["asked"]);
    w.restart(0);
    let asked = w.names(0)["asked"][0].clone();
    assert_eq!((&asked["name"], &asked["text"]), (&json!("Ben"), &json!("We met at the lake")));
    assert!(w.cmd(0, json!({"cmd": "contacts"}))["ok"].as_array().unwrap().is_empty(), "not before the yes");

    let ben = w.cmd(0, json!({"cmd": "name_accept", "id": asked["id"]}))["ok"]["contact"].clone();
    w.wait(120);
    assert_eq!(w.told(1), ["accepted"]);
    assert!(w.names(1)["asks"].as_array().unwrap().is_empty() && w.names(0)["asked"].as_array().unwrap().is_empty());
    w.cmd(0, json!({"cmd": "send", "contact": ben, "text": "hello Ben"}));
    w.wait(120);
    assert!(w.phones[1].events.iter().any(|e| e["text"] == "hello Ben" && e["name"] == "Asha"));
    let safety = |w: &mut Web, i| w.cmd(i, json!({"cmd": "contacts"}))["ok"][0]["safety"].clone();
    assert_eq!(safety(&mut w, 0), safety(&mut w, 1));

    let server = [w.wire.clone(), w.book.book.lock().unwrap().everything()].concat();
    for s in ["leela", "Leela", "2741", "Asha", "Ben", "lake", "hello", "BMSG"] {
        assert!(!has(&server, s), "{s}");
    }
}

#[test]
fn requests_look_alike_and_a_no_is_silent() {
    let mut w = Web::new(&["Asha", "B", "Somebody with quite a long name"]);
    w.reserve(0, "leela.2741");
    for (i, t) in [(1, ""), (2, "A much longer text, so that its size would show if it were not hidden by filling up.")] {
        w.find(i, "leela.2741");
        w.cmd(i, json!({"cmd": "name_ask", "text": t}));
    }
    let sizes: Vec<_> = w.sizes.iter().filter(|(u, _)| u.ends_with("/q/ask")).map(|s| s.1).collect();
    assert!(sizes.len() == 2 && sizes[0] == sizes[1], "{sizes:?}");
    w.wait(60);
    for _ in 0..2 {
        let id = w.names(0)["asked"][0]["id"].clone();
        w.cmd(0, json!({"cmd": "name_decline", "id": id}));
    }
    w.told(1);
    w.wait(300);
    assert!(w.told(1).is_empty() && w.names(1)["asks"].as_array().unwrap().len() == 1, "it just waits");
    assert!(w.names(0)["asked"].as_array().unwrap().is_empty(), "and does not come back");
    w.wait(3 * DAY);
    assert!(w.names(1)["asks"].as_array().unwrap().is_empty());
}

#[test]
fn a_name_has_one_owner_who_can_change_it_or_give_it_up() {
    let mut w = Web::new(&["Asha", "Ben"]);
    w.reserve(0, "leela.2741");
    assert_eq!(w.reserve(1, "leela.2741"), ["taken"]);
    assert_eq!(w.names(1)["mine"], Value::Null);
    assert_eq!(w.cmd(1, json!({"cmd": "name_reserve", "name": "leela"}))["error"], "BadName");
    w.wait(20);
    assert_eq!(w.reserve(0, "asha.5512"), ["reserved"]);
    assert_eq!(w.find(1, "leela.2741"), ["nobody"]);
    w.wait(20);
    w.cmd(0, json!({"cmd": "name_release"}));
    assert_eq!((w.told(0), w.names(0)["mine"].clone()), (vec!["released".into()], Value::Null));
    assert_eq!(w.find(1, "asha.5512"), ["nobody"]);
    assert_eq!(w.reserve(1, "asha.5512"), ["taken"], "it rests first");
}

#[test]
fn no_internet_is_said_and_requests_wait_for_it() {
    let mut w = Web::new(&["Asha", "Ben"]);
    w.is_down = true;
    assert_eq!(w.reserve(0, "leela.2741"), ["offline"]);
    w.is_down = false;
    w.wait(20);
    assert_eq!(w.reserve(0, "leela.2741"), ["reserved"]);
    w.find(1, "leela.2741");
    w.is_down = true;
    w.cmd(1, json!({"cmd": "name_ask", "text": "hi"}));
    assert_eq!(w.told(1), ["offline"]);
    w.restart(1);
    w.is_down = false;
    w.wait(120);
    assert_eq!(w.names(0)["asked"][0]["text"], "hi");
}

/// What a dishonest operator can do: hand out other keys for a name.
fn swap(w: &Web, name: &str) {
    let (id, key): (Id, _) = stretch(name);
    let theirs = [7u8; 32];
    let record = lock_record(&key, &id, &[5; mesh_core::names::PUBLIC]);
    let mut b = w.book.book.lock().unwrap();
    *b = Book::default();
    b.put(&Put { id, owner: owner_of(&theirs), at: w.now, record: Some(&record) }, w.now);
}

#[test]
fn swapped_keys_are_noticed_by_the_owner_and_by_those_who_asked_before() {
    let mut w = Web::new(&["Asha", "Ben"]);
    w.reserve(0, "leela.2741");
    w.find(1, "leela.2741");
    w.cmd(1, json!({"cmd": "name_ask", "text": ""}));
    w.wait(DAY + 3600);
    assert!(!w.told(0).contains(&"wrong".into()));
    w.told(1);
    swap(&w, "leela.2741");
    assert_eq!(w.find(1, "leela.2741"), ["found!"]);
    w.wait(DAY + 3600);
    assert!(w.told(0).contains(&"wrong".into()) && w.names(0)["wrong"] == true);
}

#[test]
fn it_is_off_without_a_server_and_then_sends_nothing() {
    let mut w = Web::new(&["Asha", "Ben"]);
    w.reserve(0, "leela.2741");
    w.cmd(0, json!({"cmd": "name_server", "url": ""}));
    w.sizes.clear();
    w.wait(2 * DAY / 10);
    let dir = w.names.clone();
    let from_ben = w.sizes.iter().filter(|(u, _)| u.starts_with(&dir)).count();
    assert_eq!(from_ben, 0);
    assert_eq!(w.names(0)["on"], false);
    assert_eq!(w.cmd(0, json!({"cmd": "name_find", "name": "a.bc"}))["error"], "NoDirectory");
}

#[test]
fn a_locked_phone_says_only_that_something_came() {
    let mut w = Web::new(&["Asha", "Ben"]);
    w.reserve(0, "leela.2741");
    w.cmd(0, json!({"cmd": "set_pin", "pin": "482915"}));
    w.cmd(0, json!({"cmd": "lock"}));
    w.phones[0].events.clear();
    w.find(1, "leela.2741");
    w.cmd(1, json!({"cmd": "name_ask", "text": "hi"}));
    w.wait(60);
    assert_eq!(w.phones[0].events, [json!({"id": 0, "type": "locked_message"})]);
    assert_eq!(w.cmd(0, json!({"cmd": "names"}))["error"], "Locked");
}

#[test]
fn a_recovered_phone_keeps_its_name() {
    let mut w = Web::new(&["Asha", "Ben"]);
    let words = w.cmd(0, json!({"cmd": "new_recovery"}))["ok"]["words"].as_str().unwrap().to_string();
    w.cmd(0, json!({"cmd": "keep_recovery", "words": words}));
    w.reserve(0, "leela.2741");
    let p = &mut w.phones[0];
    p.node = Node::recover(&words, &p.backup, [1; 32], T).unwrap();
    w.connect(0);
    assert_eq!(w.names(0)["mine"], "leela.2741");
    w.find(1, "leela.2741");
    w.cmd(1, json!({"cmd": "name_ask", "text": "hi again"}));
    w.wait(60);
    assert_eq!(w.names(0)["asked"][0]["text"], "hi again");
}

#[test]
fn junk_from_the_server_does_no_harm() {
    let mut w = Web::new(&["Asha"]);
    for (cmd, name) in [("name_reserve", "leela.2741"), ("name_find", "other.11"), ("name_reserve", "leela.2741")] {
        for junk in [&[][..], &[0], &[0, 9, 9], &[9; 5000]] {
            let a = w.phones[0].node.command(&json!({"cmd": cmd, "name": name}), T);
            for a in a {
                if let Action::Http { id, .. } = a {
                    w.phones[0].node.on_http(id, Some(junk), T);
                }
            }
        }
    }
    for t in 1..50 {
        for a in w.phones[0].node.tick(T + t * 60, true) {
            if let Action::Http { id, .. } = a {
                w.phones[0].node.on_http(id, Some(&[0, 0, 3, 1, 2, 3, 0]), T + t * 60);
            }
        }
    }
}

/// A private server, as in the `server` crate: everything in one place, behind a key.
fn private(clock: &Arc<AtomicU64>, key: &str) -> String {
    let at = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}/{key}", at.local_addr().unwrap());
    let (c, names) = (clock.clone(), Directory::new(Default::default(), None, T));
    let options = mesh_relay::Options {
        hold: std::time::Duration::ZERO,
        key: Some(key.into()),
        names: Some(Arc::new(move |m: &str, p: &str, b: &[u8], who: &str, now| names.answer(m, p, b, who, now))),
        ..Default::default()
    };
    std::thread::spawn(move || mesh_relay::serve(at, Default::default(), move || c.load(SeqCst), options));
    url
}

fn contact_by_name(w: &mut Web, owner: usize, other: usize, name: &str) -> (Value, Value) {
    assert_eq!(w.find(other, name), ["found"]);
    w.cmd(other, json!({"cmd": "name_ask", "text": ""}));
    w.wait(60);
    let asked = w.names(owner)["asked"][0]["id"].clone();
    let there = w.cmd(owner, json!({"cmd": "name_accept", "id": asked}))["ok"]["contact"].clone();
    w.wait(60);
    (there, w.cmd(other, json!({"cmd": "contacts"}))["ok"][0]["id"].clone())
}

#[test]
fn a_private_server_carries_everything_and_the_old_one_nothing() {
    let mut w = Web::new(&["Asha", "Ben"]);
    w.reserve(0, "leela.2741");
    let (ben, asha) = contact_by_name(&mut w, 0, 1, "leela.2741");
    // Something is on its way while both move over.
    w.cmd(0, json!({"cmd": "send", "contact": ben, "text": "sent before the move"}));
    let home = private(&w.clock, "0123456789abcdef0123456789abcdef");
    let old = (w.relay.clone(), w.names.clone());
    (w.relay, w.names) = (home.clone(), format!("{home}/names"));
    for i in [0, 1] {
        w.connect(i);
        w.restart(i);
    }
    let from = w.sizes.len();
    w.wait(60);
    w.cmd(1, json!({"cmd": "send", "contact": asha, "text": "hello from Ben"}));
    w.wait(60);
    let texts = |w: &Web, i: usize| w.phones[i].events.iter().filter(|e| e["type"] == "message").map(|e| e["text"].as_str().unwrap().to_string()).collect::<Vec<_>>();
    assert_eq!((texts(&w, 1), texts(&w, 0)), (vec!["sent before the move".to_string()], vec!["hello from Ben".to_string()]));
    assert!(w.sizes[from..].len() > 5 && w.sizes[from..].iter().all(|(u, _)| u.starts_with(&home)), "nothing goes to the old servers");
    w.told(0);
    // The name moved too, and is free to rest at the old place.
    let n = w.names(0);
    assert_eq!((&n["mine"], &n["wrong"]), (&json!("leela.2741"), &json!(false)));
    assert!(w.book.book.lock().unwrap().find(&stretch("leela.2741").0, w.now).is_none());
    let mut c = Web::new(&["Chitra"]);
    (c.relay, c.names) = (home.clone(), format!("{home}/names"));
    (c.now, c.clock) = (w.now, w.clock.clone());
    c.connect(0);
    assert_eq!(c.find(0, "leela.2741"), ["found"]);
    // Without the key there is nothing to see.
    let (host, _) = home.rsplit_once('/').unwrap();
    for path in ["", "/", "/m", "/0123456789abcdef0123456789abcdee/", "/0123456789abcdef0123456789abcdef1/", "/names/"] {
        assert!(http("GET", &format!("{host}{path}"), &[]).is_none(), "{path}");
    }
    assert!(http("GET", &format!("{home}/"), &[]).unwrap().starts_with(b"Codeword"));
    assert!(http("GET", &format!("{home}/names/"), &[]).unwrap().starts_with(b"Codeword"));
    // And back again.
    (w.relay, w.names) = old;
    (w.connect(0), w.connect(1));
    w.wait(60);
    w.cmd(0, json!({"cmd": "send", "contact": ben, "text": "home again"}));
    w.wait(60);
    assert!(texts(&w, 1).contains(&"home again".into()));
    assert!(w.book.book.lock().unwrap().find(&stretch("leela.2741").0, w.now).is_some());
}

#[test]
fn recovery_and_new_devices_stay_on_the_private_server() {
    let mut w = Web::new(&["Asha", "Tablet"]);
    let home = private(&w.clock, "0123456789abcdef0123456789abcdef");
    w.cmd(0, json!({"cmd": "set_relay", "url": home}));
    let card = w.cmd(1, json!({"cmd": "invite"}))["ok"]["card"].clone();
    let card = w.cmd(0, json!({"cmd": "link_device", "card": card}))["ok"]["card"].clone();
    assert_eq!(w.cmd(1, json!({"cmd": "finish_link", "card": card})), json!({"ok": {}}));
    assert_eq!(w.cmd(1, json!({"cmd": "status"}))["ok"]["relay"], home);
    w.wait(60);
    assert_eq!(w.cmd(1, json!({"cmd": "status"}))["ok"]["linked"], true, "they met there");

    let words = w.cmd(0, json!({"cmd": "new_recovery"}))["ok"]["words"].as_str().unwrap().to_string();
    w.cmd(0, json!({"cmd": "keep_recovery", "words": words}));
    w.wait(20);
    let p = &mut w.phones[0];
    p.node = Node::recover(&words, &p.backup, [1; 32], T).unwrap();
    assert_eq!(w.cmd(0, json!({"cmd": "status"}))["ok"]["relay"], home);
}
