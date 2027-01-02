//! Nodes joined by a pretend Bluetooth radio with the faults real ones have.

use mesh_node::{Action, Node};
use rand::{Rng, SeedableRng, rngs::StdRng};
use base64::{Engine as _, engine::general_purpose::STANDARD as B64};
use serde_json::{Value, json};
use std::collections::{BTreeMap, VecDeque};
use std::sync::{
    Arc,
    atomic::{AtomicU64, Ordering},
};

const T: u64 = 1_800_000_000;

fn http(method: &str, url: &str, body: &[u8]) -> Option<Vec<u8>> {
    let r = match method {
        "GET" => ureq::get(url).call(),
        "PUT" => ureq::put(url).send(body),
        _ => ureq::post(url).send(body),
    };
    r.ok()?.body_mut().read_to_vec().ok()
}

fn has(haystack: &[u8], needle: &str) -> bool {
    haystack.windows(needle.len()).any(|w| w == needle.as_bytes())
}

struct Phone {
    node: Node,
    key: [u8; 32],
    /// state, vault, bulk
    disk: [Vec<u8>; 3],
    files: BTreeMap<u64, Vec<u8>>,
    online: bool,
    events: Vec<Value>,
    backup: Vec<u8>,
    wiped: bool,
}

struct Air {
    /// This phone hears nothing any more once a move is at its last step.
    deaf: Option<usize>,
    now: u64,
    phones: Vec<Phone>,
    /// (phone, link) to (other phone, other link)
    wires: BTreeMap<(usize, u64), (usize, u64)>,
    next: u64,
    rng: StdRng,
    /// Chance that one chunk is lost.
    loss: f64,
    relay: Option<String>,
    /// Every request and answer, as the relay's operator sees them.
    wire: Vec<u8>,
    /// The relay's clock follows this world's.
    clock: Arc<AtomicU64>,
    requests: usize,
    tor: bool,
    /// Every piece that went over Bluetooth, as a listener nearby hears it.
    radio: Vec<u8>,
    /// Everything any phone ever wrote to its storage.
    written: Vec<u8>,
    /// This phone's app dies, or its storage fills up, at its action of this number.
    fault: Option<(usize, usize, bool)>,
    done: [usize; 4],
    /// Chance that the relay changes what it gives back.
    lies: f64,
}

impl Air {
    fn new(names: &[&str]) -> Self {
        let phones = names
            .iter()
            .enumerate()
            .map(|(i, n)| {
                let key = [i as u8 + 1; 32];
                Phone { node: Node::create(n, key), key, disk: Default::default(), files: BTreeMap::new(), online: false, events: vec![], backup: vec![], wiped: false }
            })
            .collect();
        Self { now: T, phones, wires: BTreeMap::new(), next: 1, rng: StdRng::seed_from_u64(7), loss: 0.0, deaf: None, relay: None, wire: vec![], clock: Arc::new(T.into()), requests: 0, tor: false, radio: vec![], written: vec![], fault: None, done: [0; 4], lies: 0.0 }
    }

    fn cmd(&mut self, i: usize, c: Value) -> Value {
        let a = self.phones[i].node.command(&c, self.now);
        let may_die = self.fault.is_some();
        self.run(i, a).or_else(|| may_die.then(|| json!({"error": "Died"}))).expect("one reply")
    }

    fn befriend(&mut self, a: usize, b: usize) -> u64 {
        let card = self.cmd(a, json!({"cmd": "invite"}))["ok"]["card"].clone();
        let reply = self.cmd(b, json!({"cmd": "accept", "card": card}))["ok"]["card"].clone();
        self.cmd(a, json!({"cmd": "finish", "card": reply}))["ok"]["contact"].as_u64().unwrap()
    }

    /// Returns the dialler's link number.
    fn dial(&mut self, a: usize, b: usize, chunk: usize) -> u64 {
        let (x, y) = (self.next, self.next + 1);
        self.next += 2;
        self.wires.insert((a, x), (b, y));
        self.wires.insert((b, y), (a, x));
        let up = self.phones[b].node.link_up(y, false, chunk, self.now);
        self.run(b, up);
        let up = self.phones[a].node.link_up(x, true, chunk, self.now);
        self.run(a, up);
        x
    }

    fn cut(&mut self, i: usize, link: u64) {
        if let Some((j, other)) = self.wires.remove(&(i, link)) {
            self.wires.remove(&(j, other));
            let a = self.phones[i].node.link_down(link, self.now);
            self.run(i, a);
            let b = self.phones[j].node.link_down(other, self.now);
            self.run(j, b);
        }
    }

    fn run(&mut self, i: usize, actions: Vec<Action>) -> Option<Value> {
        let mut reply = None;
        let mut queue: VecDeque<_> = actions.into_iter().map(|a| (i, a)).collect();
        while let Some((i, a)) = queue.pop_front() {
            // What the real phone does once its engine is gone.
            if self.phones[i].wiped && !matches!(a, Action::Event(_) | Action::Reply(_)) {
                continue;
            }
            self.done[i] += 1;
            if let Some((who, at, dies)) = self.fault
                && who == i
                && !self.phones[i].wiped
                && self.done[i] >= at
                && (dies || matches!(a, Action::Save(_) | Action::SaveVault(_) | Action::SaveFile { .. }))
            {
                self.fault = None;
                queue.retain(|(j, _)| *j != i);
                if dies {
                    self.restart(i);
                }
                continue;
            }
            if let Action::Save(d) | Action::SaveVault(d) | Action::SaveRecovery(d) | Action::SaveBulk(d) | Action::SaveFile { sealed: d, .. } = &a {
                self.written.extend(d);
            }
            match a {
                Action::Save(d) => self.phones[i].disk[0] = d,
                Action::SaveVault(d) => self.phones[i].disk[1] = d,
                Action::SaveRecovery(d) => self.phones[i].backup = d,
                Action::SaveBulk(d) => self.phones[i].disk[2] = d,
                Action::SaveFile { file, sealed } => drop(self.phones[i].files.insert(file, sealed)),
                Action::Wipe => {
                    self.phones[i].disk = Default::default();
                    self.phones[i].files.clear();
                    self.phones[i].wiped = true;
                }
                Action::Http { id, method, url, body, tor } => {
                    assert_eq!(tor, self.tor);
                    self.wire.extend([url.as_bytes(), &body].concat());
                    self.requests += 1;
                    let is_deaf = self.deaf == Some(i) && url.contains("/l/") && self.is_at_the_end(i);
                    let mut answer = if is_deaf { None } else { http(method, &url, &body) };
                    if let Some(b) = answer.as_mut().filter(|b| method == "GET" && !b.is_empty() && self.lies > 0.0 && self.rng.gen_bool(self.lies)) {
                        let at = self.rng.gen_range(0..b.len());
                        b[at] ^= 1 << self.rng.gen_range(0..8);
                    }
                    self.wire.extend(answer.iter().flatten());
                    let more = self.phones[i].node.on_http(id, answer.as_deref(), self.now);
                    queue.extend(more.into_iter().map(|a| (i, a)));
                }
                Action::Event(v) => self.phones[i].events.push(v),
                Action::Reply(v) => reply = Some(v),
                Action::Close { link } => self.cut(i, link),
                Action::Write { link, chunk } => {
                    self.radio.extend(&chunk);
                    if let Some(&(j, other)) = self.wires.get(&(i, link))
                        && !self.rng.gen_bool(self.loss)
                    {
                        let more = self.phones[j].node.on_chunk(other, &chunk, self.now);
                        queue.extend(more.into_iter().map(|a| (j, a)));
                    }
                }
            }
        }
        reply
    }

    fn wait(&mut self, secs: u64) {
        for _ in 0..secs.div_ceil(5) {
            self.now += 5;
            self.clock.store(self.now, Ordering::SeqCst);
            for i in 0..self.phones.len() {
                if self.phones[i].wiped {
                    continue;
                }
                let a = {
                    let p = &mut self.phones[i];
                    p.node.tick(self.now, p.online)
                };
                self.run(i, a);
            }
        }
    }

    fn texts(&self, i: usize) -> Vec<String> {
        self.phones[i].events.iter().filter_map(|e| e["text"].as_str().map(String::from)).collect()
    }

    /// The app was killed and started again from its files.
    fn restart(&mut self, i: usize) {
        for (_, link) in self.wires.keys().filter(|w| w.0 == i).copied().collect::<Vec<_>>() {
            self.cut(i, link);
        }
        let p = &mut self.phones[i];
        p.node = Node::restore(&p.disk[0], &p.disk[1], &p.disk[2], p.key, self.now).unwrap();
    }

    fn start_relay(&mut self) {
        let server = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", server.local_addr().unwrap());
        let (clock, sweep) = (self.clock.clone(), std::time::Duration::from_millis(50));
        std::thread::spawn(move || mesh_relay::serve(server, Default::default(), move || clock.load(Ordering::SeqCst), mesh_relay::Options { hold: std::time::Duration::ZERO, sweep, ..Default::default() }));
        for i in 0..self.phones.len() {
            self.phones[i].online = true;
            self.cmd(i, json!({"cmd": "set_relay", "url": format!("{url}/")}));
        }
        self.relay = Some(url);
    }

    fn links(&self, i: usize) -> usize {
        self.wires.keys().filter(|(p, _)| *p == i).count()
    }
}

#[test]
fn every_request_asks_for_tor_once_it_is_on() {
    let mut air = Air::new(&["Asha", "Ben"]);
    let ben = air.befriend(0, 1);
    air.start_relay();
    for i in 0..2 {
        air.cmd(i, json!({"cmd": "set_tor", "on": true}));
        assert_eq!(air.cmd(i, json!({"cmd": "status"}))["ok"]["tor"], true);
    }
    air.tor = true;
    air.cmd(0, json!({"cmd": "send", "contact": ben, "text": "hi"}));
    air.wait(60);
    assert!(air.requests > 2);
    assert!(air.phones[1].events.iter().any(|e| e["text"] == "hi"));
}

#[test]
fn text_crosses_every_chunk_size_and_is_receipted() {
    // 20 is the smallest Bluetooth allows, 512 the largest.
    for chunk in [20, 182, 244, 509, 512] {
        let mut air = Air::new(&["Asha", "Ben"]);
        let ben = air.befriend(0, 1);
        air.dial(0, 1, chunk);
        let long = "नमस्ते ".repeat(100);
        air.cmd(0, json!({"cmd": "send", "contact": ben, "text": long}));
        air.wait(600);
        assert_eq!(air.texts(1), [long], "chunk {chunk}");
        assert!(air.phones[0].events.iter().any(|e| e["type"] == "delivered"), "chunk {chunk}");
        assert!(air.phones[1].events.iter().any(|e| e["type"] == "nearby" && e["name"] == "Asha"));
    }
}

#[test]
fn both_dialling_at_once_leaves_one_link() {
    for _ in 0..20 {
        let mut air = Air::new(&["Asha", "Ben"]);
        let ben = air.befriend(0, 1);
        air.dial(0, 1, 182);
        air.dial(1, 0, 182);
        air.wait(5);
        assert_eq!((air.links(0), air.links(1)), (1, 1));
        air.cmd(0, json!({"cmd": "send", "contact": ben, "text": "once"}));
        air.wait(30);
        assert_eq!(air.texts(1), ["once"]);
    }
}

#[test]
fn a_redial_replaces_the_dead_link() {
    let mut air = Air::new(&["Asha", "Ben"]);
    let ben = air.befriend(0, 1);
    let old = air.dial(0, 1, 182);
    let new = air.dial(0, 1, 182);
    assert!(!air.wires.contains_key(&(0, old)) && air.wires.contains_key(&(0, new)));
    air.cmd(0, json!({"cmd": "send", "contact": ben, "text": "hi"}));
    air.wait(30);
    assert_eq!(air.texts(1), ["hi"]);
}

#[test]
fn lost_chunks_end_the_link_and_redialling_delivers() {
    let mut air = Air::new(&["Asha", "Ben"]);
    let ben = air.befriend(0, 1);
    air.loss = 0.02;
    for n in 0..20 {
        air.cmd(0, json!({"cmd": "send", "contact": ben, "text": n.to_string()}));
    }
    let mut dials = 0;
    for _ in 0..200 {
        if air.links(0) == 0 {
            air.dial(0, 1, 182);
            dials += 1;
        }
        air.wait(10);
    }
    let mut got: Vec<u32> = air.texts(1).iter().map(|t| t.parse().unwrap()).collect();
    got.sort();
    assert_eq!(got, (0..20).collect::<Vec<_>>());
    assert!(dials > 1, "the faults were never exercised");
}

#[test]
fn a_silent_stranger_is_cut_off() {
    let mut air = Air::new(&["Asha", "Ben"]);
    let up = air.phones[0].node.link_up(900, true, 182, air.now);
    assert!(matches!(up.last(), Some(Action::Write { .. })));
    let mut closed = false;
    for _ in 0..6 {
        air.now += 5;
        closed |= air.phones[0].node.tick(air.now, false).contains(&Action::Close { link: 900 });
    }
    assert!(closed);
    // Garbage in place of a handshake.
    air.phones[1].node.link_up(901, false, 182, air.now);
    let a = air.phones[1].node.on_chunk(901, &[0, 1, 2, 3], air.now);
    assert!(a.contains(&Action::Write { link: 901, chunk: vec![0] }));
}

#[test]
fn a_restart_keeps_contacts_unread_messages_and_unsent_ones() {
    let mut air = Air::new(&["Asha", "Ben"]);
    let ben = air.befriend(0, 1);
    air.dial(0, 1, 182);
    air.cmd(0, json!({"cmd": "send", "contact": ben, "text": "first"}));
    let link = *air.wires.keys().next().unwrap();
    air.cut(link.0, link.1);
    air.cmd(0, json!({"cmd": "send", "contact": ben, "text": "second"}));
    for i in 0..2 {
        let p = &air.phones[i];
        let wrong = Node::restore(&p.disk[0], &p.disk[1], &p.disk[2], [9; 32], air.now);
        assert!(wrong.is_none(), "wrong key must fail");
        air.restart(i);
    }
    let pending = air.cmd(1, json!({"cmd": "pending"}));
    assert_eq!(pending["ok"][0]["text"], "first");
    let id = pending["ok"][0]["id"].clone();
    air.cmd(1, json!({"cmd": "ack", "up_to": id}));
    assert_eq!(air.cmd(1, json!({"cmd": "pending"}))["ok"], json!([]));
    air.dial(1, 0, 182);
    air.wait(60);
    assert_eq!(air.texts(1), ["first", "second"]);
}

#[test]
fn a_third_phone_carries_a_message_it_cannot_read() {
    let mut air = Air::new(&["Asha", "Ben", "Carrier"]);
    let ben = air.befriend(0, 1);
    air.cmd(0, json!({"cmd": "send", "contact": ben, "text": "via someone"}));
    let l = air.dial(0, 2, 182);
    air.wait(20);
    air.cut(0, l);
    air.dial(2, 1, 182);
    air.wait(30);
    assert_eq!(air.texts(1), ["via someone"]);
    assert!(air.texts(2).is_empty());
}

#[test]
fn a_bad_command_gets_an_error() {
    let mut air = Air::new(&["Asha"]);
    assert_eq!(air.cmd(0, json!({"cmd": "send", "contact": 5, "text": "x"}))["error"], "UnknownContact");
    assert_eq!(air.cmd(0, json!({"cmd": "accept", "card": "nonsense"}))["error"], "BadCard");
    assert_eq!(air.cmd(0, json!(7))["error"], "UnknownCommand");
}

#[test]
fn a_locked_phone_still_receives_and_opens_it_after_the_pin() {
    let mut air = Air::new(&["Asha", "Ben"]);
    let ben = air.befriend(0, 1);
    assert_eq!(air.cmd(1, json!({"cmd": "lock"}))["error"], "NoPin");
    assert_eq!(air.cmd(1, json!({"cmd": "set_pin", "pin": "12"}))["error"], "BadPin");
    air.cmd(1, json!({"cmd": "save_chats", "chats": "old chats"}));
    air.cmd(1, json!({"cmd": "set_pin", "pin": "246810"}));
    air.cmd(1, json!({"cmd": "lock"}));
    // Killed and restarted by the system, with nobody there to type the PIN.
    air.restart(1);

    air.dial(0, 1, 182);
    air.cmd(0, json!({"cmd": "send", "contact": ben, "text": "secret plan"}));
    air.wait(60);
    assert!(air.phones[0].events.iter().any(|e| e["type"] == "delivered"), "the receipt must not wait for the PIN");
    assert!(air.texts(1).is_empty());
    assert!(air.phones[1].events.iter().all(|e| *e == json!({"id": 0, "type": "locked_message"})));
    for c in ["pending", "contacts", "load_chats", "invite", "groups"] {
        assert_eq!(air.cmd(1, json!({"cmd": c}))["error"], "Locked", "{c}");
    }

    air.restart(1);
    assert_eq!(air.cmd(1, json!({"cmd": "unlock", "pin": "000000"}))["error"], "WrongPin");
    assert!(air.cmd(1, json!({"cmd": "unlock", "pin": "246810"}))["ok"].is_object());
    let pending = air.cmd(1, json!({"cmd": "pending"}));
    assert!(pending["ok"].as_array().unwrap().iter().any(|e| e["text"] == "secret plan"));
    assert_eq!(air.cmd(1, json!({"cmd": "load_chats"}))["ok"]["chats"], "old chats");
}

#[test]
fn guessing_pins_gets_slower_even_across_restarts() {
    let mut air = Air::new(&["Asha"]);
    for bad in ["24681", "2468101", "24681a", ""] {
        assert_eq!(air.cmd(0, json!({"cmd": "set_pin", "pin": bad}))["error"], "BadPin");
    }
    air.cmd(0, json!({"cmd": "set_pin", "pin": "246810"}));
    assert!(air.cmd(0, json!({"cmd": "check_pin", "pin": "246810"}))["ok"].is_object());
    // Two of the free tries go while unlocked, and count all the same.
    for _ in 0..2 {
        assert_eq!(air.cmd(0, json!({"cmd": "check_pin", "pin": "111111"}))["error"], "WrongPin");
    }
    air.cmd(0, json!({"cmd": "lock"}));
    for _ in 0..3 {
        assert_eq!(air.cmd(0, json!({"cmd": "unlock", "pin": "111111"}))["error"], "WrongPin");
    }
    air.restart(0);
    assert_eq!(air.cmd(0, json!({"cmd": "unlock", "pin": "246810"}))["error"], "Wait");
    assert!((28..=30).contains(&air.cmd(0, json!({"cmd": "status"}))["ok"]["wait_secs"].as_u64().unwrap()));
    air.now += 30;
    assert!(air.cmd(0, json!({"cmd": "unlock", "pin": "246810"}))["ok"].is_object());
}

#[test]
fn the_decoy_shows_nothing_and_cannot_harm_the_real_chats() {
    let mut air = Air::new(&["Asha", "Ben"]);
    let ben = air.befriend(0, 1);
    air.cmd(1, json!({"cmd": "save_chats", "chats": "real"}));
    air.cmd(1, json!({"cmd": "set_pin", "pin": "246810"}));
    assert_eq!(air.cmd(1, json!({"cmd": "set_decoy", "pin": "246810"}))["error"], "SamePin");
    air.cmd(1, json!({"cmd": "set_decoy", "pin": "135790"}));
    air.cmd(1, json!({"cmd": "lock"}));
    air.cmd(1, json!({"cmd": "unlock", "pin": "135790"}));

    air.dial(0, 1, 182);
    air.cmd(0, json!({"cmd": "send", "contact": ben, "text": "for real eyes"}));
    air.wait(60);
    assert_eq!(air.cmd(1, json!({"cmd": "status"}))["ok"]["has_pin"], true, "or the decoy gives itself away");
    assert!(air.phones[1].events.is_empty(), "{:?}", air.phones[1].events);
    assert_eq!(air.cmd(1, json!({"cmd": "contacts"}))["ok"], json!([]));
    assert_eq!(air.cmd(1, json!({"cmd": "pending"}))["ok"], json!([]));
    assert_eq!(air.cmd(1, json!({"cmd": "load_chats"}))["ok"]["chats"], "");
    assert!(air.cmd(1, json!({"cmd": "invite"}))["ok"]["card"].is_string());
    // Things the person forcing the unlock might try.
    air.cmd(1, json!({"cmd": "save_chats", "chats": "fake"}));
    assert!(air.cmd(1, json!({"cmd": "set_decoy", "pin": "999999"}))["ok"].is_object());
    // Guessing the real PIN here must look like any other change.
    assert!(air.cmd(1, json!({"cmd": "set_pin", "pin": "246810"}))["ok"].is_object());
    assert_eq!(air.cmd(1, json!({"cmd": "set_pin", "pin": "777777"}))["error"], "Wait");
    air.wait(60);
    assert!(air.cmd(1, json!({"cmd": "set_pin", "pin": "777777"}))["ok"].is_object());

    air.cmd(1, json!({"cmd": "lock"}));
    air.restart(1);
    air.cmd(1, json!({"cmd": "unlock", "pin": "246810"}));
    assert_eq!(air.cmd(1, json!({"cmd": "load_chats"}))["ok"]["chats"], "real");
    assert!(air.cmd(1, json!({"cmd": "pending"})).to_string().contains("for real eyes"));
}

#[test]
fn a_crash_while_setting_the_pin_loses_nothing() {
    let mut air = Air::new(&["Asha"]);
    air.cmd(0, json!({"cmd": "save_chats", "chats": "kept"}));
    let before = air.phones[0].disk[0].clone();
    air.cmd(0, json!({"cmd": "set_pin", "pin": "246810"}));
    // The vault reached the disk and the state did not.
    air.phones[0].disk[0] = before;
    air.restart(0);
    air.cmd(0, json!({"cmd": "unlock", "pin": "246810"}));
    assert_eq!(air.cmd(0, json!({"cmd": "load_chats"}))["ok"]["chats"], "kept");
}

#[test]
fn wipe_works_while_locked_and_leaves_nothing() {
    let mut air = Air::new(&["Asha"]);
    air.cmd(0, json!({"cmd": "set_pin", "pin": "246810"}));
    air.cmd(0, json!({"cmd": "lock"}));
    assert!(air.cmd(0, json!({"cmd": "wipe"}))["ok"].is_object());
    assert!(air.phones[0].disk.iter().all(Vec::is_empty));
}

#[test]
fn a_carrier_that_restarts_still_delivers() {
    let mut air = Air::new(&["Asha", "Ben", "Carrier"]);
    let ben = air.befriend(0, 1);
    air.cmd(0, json!({"cmd": "send", "contact": ben, "text": "via someone"}));
    air.dial(0, 2, 182);
    air.wait(70);
    air.restart(2);
    assert!(air.cmd(2, json!({"cmd": "status"}))["ok"]["carrying"].as_u64().unwrap() > 0);
    air.dial(2, 1, 182);
    air.wait(30);
    assert_eq!(air.texts(1), ["via someone"]);
}

#[test]
fn groups_work_through_the_bridge() {
    let mut air = Air::new(&["Asha", "Ben", "Chitra"]);
    let (ben, chitra) = (air.befriend(0, 1), air.befriend(0, 2));
    air.befriend(1, 2);
    air.dial(0, 1, 182);
    air.dial(0, 2, 182);
    let g = air.cmd(0, json!({"cmd": "create_group", "name": "Trek", "members": [ben, chitra]}))["ok"]["group"].clone();
    air.wait(30);
    let seen = air.cmd(1, json!({"cmd": "groups"}))["ok"][0].clone();
    assert_eq!((&seen["name"], &seen["admin"], &seen["strangers"]), (&json!("Trek"), &json!(false), &json!(0)));
    air.cmd(1, json!({"cmd": "send", "group": g, "text": "camp at 6"}));
    air.wait(60);
    for i in [0, 2] {
        let e = air.phones[i].events.iter().find(|e| e["text"] == "camp at 6").expect("arrived");
        assert_eq!((&e["group"], &e["name"]), (&g, &json!("Ben")));
    }
    let refused = air.cmd(1, json!({"cmd": "set_members", "group": g, "members": []}));
    assert_eq!(refused["error"], "NotAdmin");
    air.cmd(0, json!({"cmd": "set_members", "group": g, "members": [chitra]}));
    air.wait(60);
    assert_eq!(air.cmd(1, json!({"cmd": "groups"}))["ok"], json!([]));
    assert_eq!(air.cmd(0, json!({"cmd": "send", "group": "zz", "text": "x"}))["error"], "UnknownGroup");
}

#[test]
fn a_photo_crosses_the_relay_survives_a_restart_and_stays_sealed_while_locked() {
    let mut air = Air::new(&["Asha", "Ben"]);
    let ben = air.befriend(0, 1);
    let photo: Vec<u8> = b"\xff\xd8\xff visible-marker ".iter().copied().cycle().take(100_000).collect();
    let send = json!({"cmd": "send_file", "contact": ben, "name": "hill.jpg", "mime": "image/jpeg", "caption": "view"});
    let a = air.phones[0].node.command_with(&send, &photo, air.now);
    assert_eq!(air.run(0, a).unwrap()["error"], "NoRelay");
    air.start_relay();
    air.cmd(1, json!({"cmd": "set_pin", "pin": "246810"}));
    air.cmd(1, json!({"cmd": "lock"}));
    let a = air.phones[0].node.command_with(&send, &photo, air.now);
    let sent = air.run(0, a).unwrap();
    // Killed before anything was uploaded.
    air.restart(0);
    air.wait(120);

    let (no, sealed) = air.phones[1].files.iter().next().map(|(n, s)| (*n, s.clone())).expect("file arrived");
    assert!(!has(&sealed, "visible-marker") && air.phones[1].node.open_file(&sealed).is_none());
    air.cmd(1, json!({"cmd": "unlock", "pin": "246810"}));
    assert_eq!(air.phones[1].node.open_file(&sealed).unwrap(), photo);
    let pending = air.cmd(1, json!({"cmd": "pending"}));
    let find = |t: &str| pending["ok"].as_array().unwrap().iter().find(|e| e["type"] == t).unwrap().clone();
    assert_eq!((&find("message")["file"]["id"], &find("message")["text"]), (&sent["ok"]["file"], &json!("view")));
    assert_eq!((&find("file")["file"], &find("file")["stored"]), (&sent["ok"]["file"], &json!(no)));
    for secret in ["visible-marker", "hill.jpg", "Asha", "view"] {
        assert!(!has(&air.wire, secret), "the relay saw {secret}");
    }
}

#[test]
fn a_relay_that_sends_junk_does_no_harm() {
    let mut air = Air::new(&["Asha", "Ben"]);
    air.befriend(0, 1);
    air.cmd(0, json!({"cmd": "set_relay", "url": "https://relay.example"}));
    for answer in [None, Some(&[][..]), Some(&[255; 1000]), Some(&[0, 5, 1, 2])] {
        air.now += 15;
        for a in air.phones[0].node.tick(air.now, true) {
            if let Action::Http { id, .. } = a {
                air.phones[0].node.on_http(id, answer, air.now);
            }
        }
    }
    assert!(air.cmd(0, json!({"cmd": "contacts"}))["ok"].is_array());
}

#[test]
fn replies_reactions_edits_deletes_and_read_marks_arrive() {
    let mut air = Air::new(&["Asha", "Ben"]);
    let ben = air.befriend(0, 1);
    air.dial(0, 1, 182);
    air.wait(70);
    assert_eq!(air.cmd(0, json!({"cmd": "status"}))["ok"]["nearby"], json!([ben]));
    let first = air.cmd(0, json!({"cmd": "send", "contact": ben, "text": "tea?"}))["ok"]["msg"].clone();
    air.cmd(0, json!({"cmd": "send", "contact": ben, "text": "now?", "to": first}));
    for c in [json!({"cmd": "react", "emoji": "👍"}), json!({"cmd": "edit", "text": "chai?"}), json!({"cmd": "delete"}), json!({"cmd": "read"})] {
        let mut c = c;
        c["contact"] = json!(ben);
        assert_eq!(air.cmd(0, c.clone())["error"], "UnknownMessage");
        c["to"] = first.clone();
        assert!(air.cmd(0, c)["ok"].is_object());
    }
    air.wait(60);
    let seen = |t: &str| air.phones[1].events.iter().find(|e| e["type"] == t && e["text"] != "tea?").unwrap().clone();
    assert_eq!((&seen("message")["reply_to"], &seen("message")["text"]), (&first, &json!("now?")));
    assert_eq!((&seen("reaction")["to"], &seen("reaction")["emoji"]), (&first, &json!("👍")));
    assert_eq!((&seen("edit")["to"], &seen("edit")["text"]), (&first, &json!("chai?")));
    assert_eq!((&seen("delete")["to"], &seen("read")["to"]), (&first, &first));
    assert_eq!(seen("message")["via"], "bluetooth");
    let receipt = air.phones[0].events.iter().find(|e| e["type"] == "delivered").unwrap();
    assert_eq!(receipt["via"], "bluetooth");
}

#[test]
fn the_sender_keeps_a_copy_of_a_sent_file() {
    let mut air = Air::new(&["Asha", "Ben"]);
    let ben = air.befriend(0, 1);
    air.start_relay();
    let send = json!({"cmd": "send_file", "contact": ben, "name": "a.jpg", "mime": "image/jpeg", "caption": ""});
    let a = air.phones[0].node.command_with(&send, b"picture", air.now);
    let r = air.run(0, a).unwrap();
    let number = r["ok"]["stored"].as_u64().unwrap();
    let sealed = air.phones[0].files[&number].clone();
    air.restart(0);
    assert_eq!(air.phones[0].node.open_file(&sealed).unwrap(), b"picture");
}

impl Air {
    fn new_recovery(&mut self, i: usize) -> String {
        let words = self.cmd(i, json!({"cmd": "new_recovery"}))["ok"]["words"].as_str().unwrap().to_string();
        assert_eq!(words.split(' ').count(), 24);
        assert!(self.cmd(i, json!({"cmd": "keep_recovery", "words": words}))["ok"].is_object());
        words
    }

    /// The phone is gone. Only the words and the backup file are left.
    fn recover(&mut self, i: usize, words: &str, backup: &[u8]) -> bool {
        for (_, link) in self.wires.keys().filter(|w| w.0 == i).copied().collect::<Vec<_>>() {
            self.cut(i, link);
        }
        let Some(node) = Node::recover(words, backup, [99; 32], self.now) else { return false };
        self.phones[i].node = node;
        self.phones[i].key = [99; 32];
        self.phones[i].events.clear();
        true
    }

    fn has_event(&self, i: usize, kind: &str) -> bool {
        self.phones[i].events.iter().any(|e| e["type"] == kind)
    }
}

#[test]
fn a_lost_phone_comes_back_with_its_contacts_and_groups_and_the_old_one_is_cut_off() {
    let mut air = Air::new(&["Asha", "Ben", "Thief"]);
    let ben = air.befriend(0, 1);
    let words = air.new_recovery(0);
    air.dial(0, 1, 182);
    air.wait(60);
    air.cmd(0, json!({"cmd": "create_group", "name": "Trip", "members": [ben]}));
    air.cmd(1, json!({"cmd": "send", "contact": 1, "text": "from before"}));
    air.wait(60);
    let safety = air.cmd(1, json!({"cmd": "contacts"}))["ok"][0].clone();
    assert_eq!((&safety["quantum"], &safety["recoverable"]), (&json!(true), &json!(true)));

    let (old_disk, old_key) = (air.phones[0].disk.clone(), air.phones[0].key);
    let backup = air.phones[0].backup.clone();
    assert!(!has(&backup, "Ben") && backup.len() % (32 * 1024) < 64, "says nothing about what is inside");
    let other = air.new_recovery(1);
    assert!(!air.recover(0, &other, &backup), "someone else's key");
    // As people write it down: numbered, in capitals, cut to four letters.
    let typed: String =
        words.split(' ').enumerate().map(|(n, w)| format!("{}. {}\n", n + 1, &w.to_uppercase()[..w.len().min(4)])).collect();
    assert!(air.recover(0, &typed, &backup));

    // Sent before Ben hears about the new phone, so the app must say it failed.
    air.cmd(1, json!({"cmd": "send", "contact": 1, "text": "lost on the way"}));
    air.phones[1].events.clear();
    air.dial(0, 1, 182);
    air.wait(60);
    assert!(air.has_event(1, "restored") && air.has_event(1, "expired"));
    assert!(!air.texts(0).iter().any(|t| t == "from before"), "messages are not in the backup");
    assert_eq!(air.cmd(0, json!({"cmd": "groups"}))["ok"][0]["name"], "Trip");
    air.cmd(0, json!({"cmd": "send", "contact": ben, "text": "new phone"}));
    air.cmd(1, json!({"cmd": "send", "contact": 1, "text": "welcome back"}));
    air.wait(60);
    assert!(air.texts(1).contains(&"new phone".into()) && air.texts(0).contains(&"welcome back".into()));
    let now = air.cmd(1, json!({"cmd": "contacts"}))["ok"][0].clone();
    assert_eq!(now, safety, "same person, same safety number, quantum-proof and recoverable again");

    // The old phone turns up in someone else's hands.
    air.phones[2].node = Node::restore(&old_disk[0], &old_disk[1], &old_disk[2], old_key, air.now).unwrap();
    air.dial(2, 1, 182);
    air.cmd(2, json!({"cmd": "send", "contact": ben, "text": "send me money"}));
    air.cmd(1, json!({"cmd": "send", "contact": 1, "text": "only for the new phone"}));
    air.wait(120);
    assert!(!air.texts(1).contains(&"send me money".into()));
    assert!(!air.texts(2).contains(&"only for the new phone".into()));

    // The used key still opens the old file, but its way back in is spent.
    air.cmd(1, json!({"cmd": "ack", "up_to": 9999}));
    air.phones[1].events.clear();
    assert!(air.recover(2, &words, &backup));
    air.dial(2, 1, 182);
    air.cmd(2, json!({"cmd": "send", "contact": ben, "text": "me again"}));
    air.wait(120);
    assert!(!air.has_event(1, "restored") && air.texts(1).is_empty());
}

#[test]
fn recovery_works_over_the_internet_alone() {
    let mut air = Air::new(&["Asha", "Ben"]);
    let ben = air.befriend(0, 1);
    air.start_relay();
    let words = air.new_recovery(0);
    for p in &mut air.phones {
        p.online = true;
    }
    air.wait(300);
    let backup = air.phones[0].backup.clone();
    assert!(air.recover(0, &words, &backup));
    let relay = air.relay.clone().unwrap();
    air.cmd(0, json!({"cmd": "set_relay", "url": relay}));
    air.wait(120);
    assert!(air.has_event(1, "restored"));
    air.cmd(0, json!({"cmd": "send", "contact": ben, "text": "new phone"}));
    air.cmd(1, json!({"cmd": "send", "contact": 1, "text": "welcome back"}));
    air.wait(120);
    assert!(air.texts(1).contains(&"new phone".into()) && air.texts(0).contains(&"welcome back".into()));
}

#[test]
fn recovery_works_twice_and_when_both_people_lose_their_phones() {
    let mut air = Air::new(&["Asha", "Ben"]);
    air.befriend(0, 1);
    let (a, b) = (air.new_recovery(0), air.new_recovery(1));
    air.dial(0, 1, 182);
    air.wait(60);
    let (fa, fb) = (air.phones[0].backup.clone(), air.phones[1].backup.clone());
    assert!(air.recover(0, &a, &fa) && air.recover(1, &b, &fb));
    let chat = |air: &mut Air, hello: &str| {
        air.wait(60);
        air.cmd(0, json!({"cmd": "send", "contact": 1, "text": hello}));
        air.cmd(1, json!({"cmd": "send", "contact": 1, "text": hello}));
        air.wait(60);
        assert!(air.texts(0).contains(&hello.into()) && air.texts(1).contains(&hello.into()), "{hello}");
    };
    air.dial(0, 1, 182);
    chat(&mut air, "both new");
    let a = air.new_recovery(0);
    let file = air.phones[0].backup.clone();
    assert!(air.recover(0, &a, &file));
    air.dial(0, 1, 182);
    chat(&mut air, "and again");
}

#[test]
fn a_contact_who_never_connected_must_be_added_again_after_recovery() {
    let mut air = Air::new(&["Asha", "Ben"]);
    air.befriend(0, 1);
    let words = air.new_recovery(0);
    let file = air.phones[0].backup.clone();
    assert!(air.recover(0, &words, &file));
    let pending = air.cmd(0, json!({"cmd": "pending"}));
    assert_eq!((&pending["ok"][0]["type"], &pending["ok"][0]["name"]), (&json!("lost_contact"), &json!("Ben")));
    assert_eq!(air.cmd(0, json!({"cmd": "contacts"}))["ok"], json!([]));
}

#[test]
fn recovery_words_must_be_confirmed_and_hide_from_the_decoy() {
    let mut air = Air::new(&["Asha"]);
    let first = air.new_recovery(0);
    let file = air.phones[0].backup.clone();
    air.cmd(0, json!({"cmd": "new_recovery"}));
    assert_eq!(air.cmd(0, json!({"cmd": "keep_recovery", "words": first}))["error"], "WrongWords");
    assert_eq!(air.phones[0].backup, file, "the old key works until the new one is confirmed");
    air.cmd(0, json!({"cmd": "set_pin", "pin": "246810"}));
    air.cmd(0, json!({"cmd": "set_decoy", "pin": "135790"}));
    air.cmd(0, json!({"cmd": "lock"}));
    assert_eq!(air.cmd(0, json!({"cmd": "new_recovery"}))["error"], "Locked");
    air.cmd(0, json!({"cmd": "unlock", "pin": "135790"}));
    assert_eq!(air.cmd(0, json!({"cmd": "status"}))["ok"]["has_recovery"], true);
    air.new_recovery(0);
    assert_eq!(air.phones[0].backup, file, "the decoy must not replace the real backup");
}

#[test]
fn a_bio_and_picture_reach_a_contact_without_counting_as_a_message() {
    let mut air = Air::new(&["Asha", "Ben", "Cara"]);
    let ben = air.befriend(0, 1);
    air.dial(0, 1, 182);
    air.dial(1, 2, 182);
    let part = |n: u8, size: usize| B64.encode(vec![n; size]);
    let send = |part: u8, picture: String| json!({"cmd": "send_profile", "contact": ben, "revision": 3, "part": part, "of": 2, "bio": "Hills & tea", "picture": picture});
    assert_eq!(air.cmd(0, send(2, part(1, 10)))["error"], "TooBig");
    assert_eq!(air.cmd(0, send(0, part(1, 2201)))["error"], "TooBig");
    assert_eq!(air.cmd(0, send(0, "?".into()))["error"], "BadPicture");
    let ids: Vec<Value> = (0..2).map(|n| air.cmd(0, send(n, part(n, 2200)))["ok"]["msg"].clone()).collect();
    air.wait(60);
    let got: Vec<_> = air.phones[1].events.iter().filter(|e| e["type"] == "profile").collect();
    assert_eq!(got.len(), 2);
    for e in got {
        assert_eq!((&e["revision"], &e["of"], &e["bio"]), (&json!(3), &json!(2), &json!("Hills & tea")));
        assert_eq!(e["picture"], part(e["part"].as_u64().unwrap() as u8, 2200));
    }
    assert!(!air.phones[1].events.iter().any(|e| e["type"] == "message"));
    assert!(!air.phones[2].events.iter().any(|e| e["type"] == "profile"), "a stranger in range gets nothing");
    for id in ids {
        assert!(air.phones[0].events.iter().any(|e| e["type"] == "delivered" && e["msg"] == id));
    }
}

#[test]
fn a_tapped_link_is_checked_again() {
    let mut air = Air::new(&["Asha"]);
    let bad = air.cmd(0, json!({"cmd": "link", "text": "http://paypa1.com.evil.net/"}));
    assert_eq!((&bad["ok"]["owner"], &bad["ok"]["warnings"][0]["level"]), (&json!("evil.net"), &json!("Danger")));
    assert_eq!(air.cmd(0, json!({"cmd": "link", "text": "example.org"}))["ok"]["warnings"], json!([]));
    assert_eq!(air.cmd(0, json!({"cmd": "link", "text": "file:///etc/hosts"}))["error"], "NotALink");
}

fn calls(air: &mut Air, i: usize) -> Vec<Value> {
    air.cmd(i, json!({"cmd": "helps"}))["ok"]["calls"].as_array().unwrap().clone()
}

#[test]
fn a_call_for_help_reaches_strangers_through_strangers_even_when_locked() {
    let mut air = Air::new(&["Asha", "Ben", "Cy", "Late"]);
    air.cmd(2, json!({"cmd": "set_pin", "pin": "123456"}));
    air.cmd(2, json!({"cmd": "lock"}));
    air.dial(0, 1, 180);
    air.dial(1, 2, 180);
    air.cmd(0, json!({"cmd": "help_call", "reason": 2, "name": "Asha", "place": "Red house\nby the river"}));
    for i in [1, 2] {
        let got = calls(&mut air, i);
        assert_eq!((got.len(), &got[0]["name"], &got[0]["reason"]), (1, &json!("Asha"), &json!(2)));
        assert_eq!(got[0]["place"], "Red house by the river");
        assert_eq!(air.phones[i].events.iter().filter(|e| e["type"] == "help").count(), 1, "once each");
    }
    // Someone who comes into range later hears it too.
    air.dial(3, 2, 180);
    let id = calls(&mut air, 3)[0]["id"].clone();
    air.cmd(3, json!({"cmd": "help_come", "call": id, "name": "Late"}));
    air.cmd(3, json!({"cmd": "help_come", "call": id, "name": "Late"}));
    assert_eq!(calls(&mut air, 0)[0]["coming"], json!(["Late"]));
    assert_eq!(calls(&mut air, 0)[0]["mine"], true);

    air.cmd(0, json!({"cmd": "help_over"}));
    assert!((0..4).all(|i| calls(&mut air, i).is_empty()));
}

#[test]
fn a_call_ends_by_itself_and_one_phone_cannot_flood_the_others() {
    let mut air = Air::new(&["Asha", "Ben", "Cy"]);
    air.dial(0, 1, 180);
    air.dial(1, 2, 180);
    for _ in 0..30 {
        air.cmd(0, json!({"cmd": "help_call", "reason": 0, "name": "x", "place": ""}));
    }
    assert!(air.phones[2].events.iter().filter(|e| e["what"] == "call").count() <= 10);
    air.wait(31 * 60);
    assert!((0..3).all(|i| calls(&mut air, i).is_empty()));
    air.cmd(0, json!({"cmd": "help_call", "reason": 0, "name": "x", "place": ""}));
    assert_eq!(calls(&mut air, 2).len(), 1, "a real call gets through again");
}

#[test]
fn the_decoy_can_call_for_help_without_the_real_name() {
    let mut air = Air::new(&["Asha", "Ben"]);
    air.cmd(0, json!({"cmd": "set_pin", "pin": "123456"}));
    air.cmd(0, json!({"cmd": "set_decoy", "pin": "654321"}));
    air.cmd(0, json!({"cmd": "lock"}));
    air.cmd(0, json!({"cmd": "unlock", "pin": "654321"}));
    air.dial(0, 1, 180);
    air.cmd(0, json!({"cmd": "help_call", "reason": 1, "name": "", "place": ""}));
    assert_eq!(calls(&mut air, 1)[0]["name"], "");
}

impl Air {
    /// Makes phone `new` a device of phone `main`.
    fn link(&mut self, main: usize, new: usize) -> u64 {
        let card = self.cmd(new, json!({"cmd": "invite"}))["ok"]["card"].clone();
        let r = self.cmd(main, json!({"cmd": "link_device", "card": card}))["ok"].clone();
        assert_eq!(self.cmd(new, json!({"cmd": "finish_link", "card": r["card"]})), json!({"ok": {}}));
        r["device"].as_u64().unwrap()
    }

    fn say(&mut self, i: usize, to: u64, text: &str) -> String {
        self.cmd(i, json!({"cmd": "send", "contact": to, "text": text}))["ok"]["msg"].as_str().unwrap().into()
    }

    fn got(&self, i: usize, text: &str) -> Vec<Value> {
        self.phones[i].events.iter().filter(|e| e["text"] == text).cloned().collect()
    }
}

#[test]
fn a_linked_device_sees_and_sends_everything_as_the_same_person() {
    // Asha and her tablet, Ben and his laptop, all talking through the relay.
    let mut air = Air::new(&["Asha", "Ben", "Tablet", "Laptop"]);
    air.start_relay();
    let ben = air.befriend(0, 1);
    air.wait(60);
    air.link(0, 2);
    air.link(1, 3);
    air.wait(300);
    let people = air.cmd(2, json!({"cmd": "contacts"}))["ok"].clone();
    assert_eq!(people.as_array().unwrap().len(), 1, "a device is not a contact: {people}");
    assert_eq!(people, {
        let mut p = air.cmd(0, json!({"cmd": "contacts"}))["ok"].clone();
        p[0]["recoverable"] = json!(false);
        p
    }, "same number, name and safety number");
    assert_eq!(air.cmd(2, json!({"cmd": "status"}))["ok"]["name"], "Asha");

    // From one tablet to all four.
    let id = air.say(2, ben, "from the tablet");
    air.wait(120);
    for i in [1, 3] {
        let got = air.got(i, "from the tablet");
        assert_eq!((got.len(), &got[0]["contact"], &got[0]["mine"]), (1, &json!(1), &Value::Null), "phone {i}");
    }
    let copy = air.got(0, "from the tablet");
    assert_eq!((copy.len(), &copy[0]["mine"], &copy[0]["contact"], &copy[0]["msg"]), (1, &json!(true), &json!(ben), &json!(id)));
    assert!(air.got(2, "from the tablet").is_empty());
    for i in [0, 2] {
        assert!(air.phones[i].events.iter().any(|e| e["type"] == "delivered" && e["msg"] == id.as_str() && e["contact"] == ben), "{i}");
    }

    air.say(3, 1, "from the laptop");
    air.wait(120);
    assert!([0, 2].iter().all(|i| air.got(*i, "from the laptop").len() == 1));
    assert_eq!(air.got(1, "from the laptop")[0]["mine"], true);

    let before = air.requests;
    air.wait(600);
    assert!(air.requests - before <= 4 * 41, "one request at a time when nothing happens");
    // And after restarts.
    for i in 0..4 {
        air.restart(i);
        air.phones[i].events.clear();
    }
    air.say(0, ben, "again");
    air.wait(120);
    assert!((1..4).all(|i| air.got(i, "again").len() == 1));
}

#[test]
fn people_groups_and_files_reach_a_linked_device() {
    let mut air = Air::new(&["Asha", "Tablet", "Ben", "Cy"]);
    air.start_relay();
    air.link(0, 1);
    air.wait(60);
    // Added after linking.
    let (ben, cy) = (air.befriend(0, 2), air.befriend(0, 3));
    air.befriend(2, 3);
    let g = air.cmd(0, json!({"cmd": "create_group", "name": "Trip", "members": [ben, cy]}))["ok"]["group"].clone();
    air.wait(300);
    let groups = air.cmd(1, json!({"cmd": "groups"}))["ok"].clone();
    assert_eq!((&groups[0]["name"], &groups[0]["members"], &groups[0]["strangers"]), (&json!("Trip"), &json!([ben, cy]), &json!(0)));
    air.cmd(1, json!({"cmd": "send", "group": g, "text": "hi all"}));
    air.wait(120);
    for i in [0, 2, 3] {
        let got = air.got(i, "hi all");
        assert_eq!((got.len(), got.first().map(|e| &e["group"])), (1, Some(&g)), "phone {i}");
    }
    assert_eq!(air.got(0, "hi all")[0]["mine"], true);

    let file = vec![7u8; 90_000];
    let a = air.phones[2].node.command_with(&json!({"cmd": "send_file", "contact": 1, "name": "a.bin", "mime": "x/y", "caption": "look"}), &file, air.now);
    air.run(2, a);
    let a = air.phones[0].node.command_with(&json!({"cmd": "send_file", "contact": ben, "name": "b.bin", "mime": "x/y", "caption": "mine"}), &file, air.now);
    air.run(0, a);
    air.wait(200);
    let stored: Vec<u64> = air.phones[1].events.iter().filter(|e| e["type"] == "file").map(|e| e["stored"].as_u64().unwrap()).collect();
    assert_eq!(stored.len(), 2, "one from Ben, and the one sent from the phone");
    for s in stored {
        let sealed = air.phones[1].files[&s].clone();
        assert_eq!(air.phones[1].node.open_file(&sealed).unwrap(), file);
    }

    // Old chats come over as one sealed file.
    let d = air.cmd(0, json!({"cmd": "devices"}))["ok"][0].clone();
    assert_eq!((&d["name"], &d["ready"]), (&json!("Tablet"), &json!(true)));
    air.cmd(0, json!({"cmd": "send_history", "device": d["id"], "chats": "{\"old\": 1}"}));
    air.cmd(0, json!({"cmd": "share", "data": "hidden c1"}));
    air.wait(60);
    let h = air.phones[1].events.iter().find(|e| e["type"] == "history").unwrap()["file"].clone();
    let s = air.phones[1].events.iter().find(|e| e["type"] == "file" && e["file"] == h).unwrap()["stored"].as_u64().unwrap();
    let sealed = air.phones[1].files[&s].clone();
    assert_eq!(air.phones[1].node.open_file(&sealed).unwrap(), b"{\"old\": 1}");
    assert!(air.phones[1].events.iter().any(|e| e["data"] == "hidden c1"));

    // Only the main phone changes who is on the account.
    for c in [json!({"cmd": "invite"}), json!({"cmd": "new_recovery"}), json!({"cmd": "remove", "contact": ben}), json!({"cmd": "unlink", "device": d["id"]})] {
        assert_eq!(air.cmd(1, c)["error"], "NotMain");
    }
    air.cmd(0, json!({"cmd": "remove", "contact": ben}));
    air.wait(60);
    assert_eq!(air.cmd(1, json!({"cmd": "contacts"}))["ok"].as_array().unwrap().len(), 1);
}

#[test]
fn a_removed_device_is_wiped_even_while_locked_and_gets_nothing_more() {
    let mut air = Air::new(&["Asha", "Ben", "Tablet"]);
    air.start_relay();
    let ben = air.befriend(0, 1);
    let d = air.link(0, 2);
    air.wait(300);
    air.cmd(2, json!({"cmd": "set_pin", "pin": "123456"}));
    air.cmd(2, json!({"cmd": "lock"}));
    air.cmd(0, json!({"cmd": "unlink", "device": d}));
    assert_eq!(air.cmd(0, json!({"cmd": "devices"}))["ok"], json!([]));
    air.say(0, ben, "without the tablet");
    air.wait(120);
    assert!(air.phones[2].disk.iter().all(Vec::is_empty));
    assert!(air.phones[2].events.iter().any(|e| e["type"] == "unlinked"));
    // Nobody writes to it any more.
    let carried = air.cmd(1, json!({"cmd": "status"}))["ok"]["carrying"].clone();
    air.phones[2].online = false;
    air.say(1, 1, "secret");
    air.wait(200);
    assert_eq!(air.got(0, "secret").len(), 1);
    assert_eq!(air.cmd(1, json!({"cmd": "status"}))["ok"]["carrying"], carried, "nothing waits for the tablet");
}

#[test]
fn a_linked_device_works_over_bluetooth_alone_and_through_a_lost_phone() {
    let mut air = Air::new(&["Asha", "Ben", "Tablet", "New phone"]);
    let ben = air.befriend(0, 1);
    air.link(0, 2);
    air.dial(0, 2, 180);
    air.dial(0, 1, 180);
    air.wait(120);
    air.say(2, ben, "no internet");
    air.wait(30);
    assert_eq!(air.got(1, "no internet").len(), 1);
    assert_eq!(air.cmd(1, json!({"cmd": "status"}))["ok"]["nearby"], json!([1]));
    assert_eq!(air.cmd(0, json!({"cmd": "status"}))["ok"]["nearby"], json!([ben]));

    // Ben loses his phone. His new one meets the tablet again.
    let words = air.cmd(1, json!({"cmd": "new_recovery"}))["ok"]["words"].clone();
    air.cmd(1, json!({"cmd": "keep_recovery", "words": words}));
    let backup = air.phones[1].backup.clone();
    for (_, link) in air.wires.keys().filter(|w| w.0 == 1).copied().collect::<Vec<_>>() {
        air.cut(1, link);
    }
    air.phones[3].node = Node::recover(words.as_str().unwrap(), &backup, [4; 32], air.now).unwrap();
    air.dial(3, 0, 180);
    air.wait(120);
    air.say(3, 1, "new phone");
    air.say(2, ben, "welcome back");
    air.wait(30);
    assert_eq!((air.got(2, "new phone").len(), air.got(0, "new phone").len()), (1, 1));
    assert_eq!(air.got(3, "welcome back").len(), 1);
}

/// Every kind of thing the app sends, over Bluetooth and through the relay,
/// must be unreadable on the air, at the relay and in storage.
#[test]
fn nothing_readable_leaves_or_is_stored() {
    let mut air = Air::new(&["NameAsha", "NameBen", "NameTablet"]);
    let ben = air.befriend(0, 1);
    // Bluetooth only at first.
    air.dial(0, 1, 182);
    air.wait(30);
    let kinds = |air: &mut Air, how: &str| {
        let m = air.say(0, ben, &format!("text-{how}"));
        air.wait(60);
        air.cmd(1, json!({"cmd": "react", "contact": 1, "to": m, "emoji": format!("react-{how}")}));
        air.cmd(0, json!({"cmd": "edit", "contact": ben, "to": m, "text": format!("edit-{how}")}));
        let picture = B64.encode(format!("picture-{how}"));
        let sent = air.cmd(0, json!({"cmd": "send_profile", "contact": ben, "revision": how.len(), "part": 0, "of": 1, "bio": format!("bio-{how}"), "picture": picture}));
        assert!(sent["ok"].is_object(), "{sent}");
        let g = air.cmd(0, json!({"cmd": "create_group", "name": format!("group-{how}"), "members": [ben]}))["ok"]["group"].clone();
        air.wait(60);
        air.cmd(1, json!({"cmd": "send", "group": g, "text": format!("ingroup-{how}")}));
        air.wait(120);
    };
    kinds(&mut air, "near");
    let heard = air.radio.len();
    assert!(heard > 5_000 && air.wire.is_empty());

    // Then only through the relay, with a file and a linked tablet.
    for (_, link) in air.wires.keys().filter(|w| w.0 == 0).copied().collect::<Vec<_>>() {
        air.cut(0, link);
    }
    air.start_relay();
    air.wait(60);
    kinds(&mut air, "relay");
    let tablet = air.link(0, 2);
    air.wait(120);
    air.cmd(0, json!({"cmd": "share", "data": "shared-settings"}));
    let r = air.cmd(0, json!({"cmd": "send_history", "device": tablet, "chats": "old-chats ".repeat(50)}));
    assert!(r["ok"].is_object(), "{r}");
    let note = b"voice-note ".repeat(5_000);
    let c = json!({"cmd": "send_file", "contact": ben, "name": "file-name.m4a", "mime": "audio/mp4", "caption": "caption-words"});
    let a = air.phones[0].node.command_with(&c, &note, air.now);
    air.run(0, a);
    air.wait(300);
    assert!(air.radio.len() == heard && air.wire.len() > 50_000);

    // All of it did arrive, readable, on the phones it was meant for.
    let got = [0, 1, 2].map(|i| json!(air.phones[i].events).to_string()).concat();
    let mut secrets = vec!["NameAsha", "NameBen", "shared-settings", "file-name.m4a", "caption-words"];
    for s in ["text", "react", "edit", "bio", "group", "ingroup"] {
        secrets.extend([format!("{s}-near"), format!("{s}-relay")].map(|s| &*s.leak()));
    }
    for s in &secrets {
        assert!(got.contains(s), "{s} never arrived");
    }
    assert!(air.phones[1].files.values().any(|f| air.phones[1].node.open_file(f).is_some_and(|f| f == note)));
    assert!(air.phones[2].events.iter().any(|e| e["type"] == "history"), "the old chats never arrived");

    secrets.extend(["NameTablet", "picture-near", "picture-relay", "voice-note", "old-chats"]);
    for s in secrets {
        for (place, bytes) in [("the air", &air.radio), ("the relay", &air.wire), ("storage", &air.written)] {
            for form in [s.to_string(), B64.encode(&s[..s.len() / 3 * 3])] {
                assert!(!has(bytes, &form), "{s} can be read in {place}");
            }
        }
    }
}

// ---- Moving to a new phone ----

const PIN: &str = "246810";

impl Air {
    fn file(&mut self, i: usize, c: Value, file: &[u8]) -> Value {
        let a = self.phones[i].node.command_with(&c, file, self.now);
        let may_die = self.fault.is_some();
        self.run(i, a).or_else(|| may_die.then(|| json!({"error": "Died"}))).expect("one reply")
    }

    /// What the two people with the phones do: each scans the other.
    fn scan_both(&mut self, old: usize, new: usize) {
        let card = self.cmd(new, json!({"cmd": "move_in"}))["ok"]["card"].clone();
        let card = self.cmd(old, json!({"cmd": "move_out", "pin": PIN, "card": card}))["ok"]["card"].clone();
        let r = self.cmd(new, json!({"cmd": "move_scan", "card": card}));
        assert!(r["ok"].is_object(), "{r}");
    }

    fn moving(&mut self, i: usize) -> Value {
        if self.phones[i].wiped {
            return json!("wiped");
        }
        self.cmd(i, json!({"cmd": "move_status"}))["ok"]["moving"].clone()
    }

    /// What the old phone's screen does once the new one is there.
    fn give_all(&mut self, i: usize) -> bool {
        let files: Vec<(u64, Vec<u8>)> = {
            let p = &self.phones[i];
            p.files.iter().filter_map(|(n, s)| Some((*n, p.node.open_file(s)?))).collect()
        };
        let r = self.cmd(i, json!({"cmd": "move_begin", "bytes": files.iter().map(|f| f.1.len()).sum::<usize>()}));
        r["ok"].is_object()
            && files.iter().all(|(n, d)| self.file(i, json!({"cmd": "move_file", "number": n}), d)["ok"].is_object())
            && self.cmd(i, json!({"cmd": "move_finish"}))["ok"].is_object()
    }

    /// Two friends, where the first one has a PIN, a chat, a file and a group.
    fn with_a_life(names: &[&str]) -> (Self, u64) {
        let mut air = Air::new(names);
        let ben = air.befriend(0, 1);
        air.start_relay();
        air.cmd(0, json!({"cmd": "set_pin", "pin": PIN}));
        air.cmd(1, json!({"cmd": "set_pin", "pin": "135790"}));
        air.cmd(1, json!({"cmd": "send", "contact": 1, "text": "hello"}));
        air.wait(60);
        air.cmd(0, json!({"cmd": "create_group", "name": "Trip", "members": [ben]}));
        air.cmd(0, json!({"cmd": "save_chats", "chats": "all-my-chats"}));
        (air, ben)
    }

    fn is_someone(&mut self, i: usize) -> bool {
        !self.phones[i].wiped
            && self.moving(i).is_null()
            && self.cmd(i, json!({"cmd": "contacts"}))["ok"].as_array().is_some_and(|c| !c.is_empty())
    }
}

#[test]
fn everything_moves_to_a_new_phone_and_the_old_one_is_erased() {
    let (mut air, ben) = Air::with_a_life(&["NameAsha", "NameBen", "New"]);
    air.cmd(2, json!({"cmd": "set_relay", "url": ""}));
    let photo = b"photo-of-ben ".repeat(400_000);
    let c = json!({"cmd": "send_file", "contact": 1, "name": "a.jpg", "mime": "image/jpeg", "caption": ""});
    air.file(1, c, &photo);
    air.wait(60);
    let small = air.file(0, json!({"cmd": "send_file", "contact": ben, "name": "b", "mime": "x/y", "caption": ""}), b"small-file")["ok"]["stored"].as_u64();
    air.wait(60);
    let words = air.new_recovery(0);
    let safety = air.cmd(0, json!({"cmd": "contacts"}))["ok"].clone();
    // On its way out, with a file not uploaded yet, when the move begins.
    air.phones[0].online = false;
    air.wait(5);
    air.cmd(0, json!({"cmd": "send", "contact": ben, "text": "said before moving"}));
    air.file(0, json!({"cmd": "send_file", "contact": ben, "name": "c", "mime": "x/y", "caption": "late"}), b"late-file");
    air.phones[0].online = true;
    air.wire.clear();
    air.written.clear();

    let card = air.cmd(2, json!({"cmd": "move_in"}))["ok"]["card"].clone();
    for (pin, card, why) in [("111111", &card, "WrongPin"), (PIN, &json!("move1:abc"), "BadCard"), (PIN, &json!("mesh1:abc"), "BadCard")] {
        assert_eq!(air.cmd(0, json!({"cmd": "move_out", "pin": pin, "card": card}))["error"], why);
    }
    assert_eq!(air.cmd(1, json!({"cmd": "move_in"}))["error"], "NotNew");
    air.scan_both(0, 2);
    air.wait(10);
    assert_eq!(air.moving(0)["step"], "ready");
    // From now on the old phone holds still, and Ben's words wait for the new one.
    assert_eq!(air.cmd(0, json!({"cmd": "send", "contact": ben, "text": "x"}))["error"], "Moving");
    air.cmd(1, json!({"cmd": "send", "contact": 1, "text": "said while moving"}));
    air.dial(0, 1, 182);
    assert_eq!(air.links(0), 0);
    assert!(air.give_all(0));
    air.wait(60);
    assert!(air.phones[0].wiped && air.phones[0].files.is_empty());
    assert!(air.phones[0].events.iter().any(|e| e["what"] == "gone") && air.phones[2].events.iter().any(|e| e["what"] == "arrived"));

    // The same person in every way, also after a restart.
    for _ in 0..2 {
        assert_eq!(air.cmd(2, json!({"cmd": "contacts"}))["ok"], safety);
        assert_eq!(air.cmd(2, json!({"cmd": "groups"}))["ok"][0]["name"], "Trip");
        assert_eq!(air.cmd(2, json!({"cmd": "load_chats"}))["ok"]["chats"], "all-my-chats");
        let status = air.cmd(2, json!({"cmd": "status"}))["ok"].clone();
        assert_eq!((&status["name"], &status["has_pin"], &status["has_recovery"], &status["moving"]), (&json!("NameAsha"), &json!(true), &json!(true), &Value::Null));
        air.wait(5);
        air.restart(2);
        assert_eq!(air.cmd(2, json!({"cmd": "load_chats"}))["error"], "Locked");
        assert_eq!(air.cmd(2, json!({"cmd": "unlock", "pin": "111111"}))["error"], "WrongPin");
        assert!(air.cmd(2, json!({"cmd": "unlock", "pin": PIN}))["ok"].is_object());
    }
    let p = &air.phones[2];
    assert!(p.files.values().any(|f| p.node.open_file(f).unwrap() == photo));
    assert_eq!(p.node.open_file(&p.files[&small.unwrap()]).unwrap(), b"small-file");
    air.wait(120);
    assert!(air.texts(2).contains(&"said while moving".into()));
    assert!(air.texts(1).contains(&"said before moving".into()) && air.texts(1).contains(&"late".into()));
    air.cmd(1, json!({"cmd": "unlock", "pin": "135790"}));
    assert!(air.phones[1].files.values().any(|f| air.phones[1].node.open_file(f).unwrap() == b"late-file"));
    air.cmd(1, json!({"cmd": "send", "contact": 1, "text": "still you?"}));
    air.cmd(2, json!({"cmd": "send", "contact": ben, "text": "still me"}));
    air.wait(60);
    assert!(air.texts(2).contains(&"still you?".into()) && air.texts(1).contains(&"still me".into()));
    assert!(!air.has_event(1, "restored") && !air.has_event(1, "unreadable"), "Ben notices nothing");

    for s in ["photo-of-ben", "small-file", "late-file", "all-my-chats", "NameAsha", "NameBen", "Trip", PIN] {
        assert!(!has(&air.wire, s) && !has(&air.written, s), "{s} can be read");
    }
    // The recovery key still works for the moved account.
    let backup = air.phones[2].backup.clone();
    assert!(!backup.is_empty() && air.recover(0, &words, &backup));
}

/// At every single step, either phone dies or runs out of room. Afterwards
/// exactly one of them has the account, and it works.
#[test]
fn a_move_cut_off_anywhere_never_loses_or_doubles_the_account() {
    let cases = [(true, 0), (true, 2), (false, 0), (false, 2)].map(|(dies, who)| {
        std::thread::spawn(move || {
            let mut ends = [0, 0];
            for at in 1.. {
                let (mut air, ben) = Air::with_a_life(&["Asha", "Ben", "New"]);
                air.file(1, json!({"cmd": "send_file", "contact": 1, "name": "a", "mime": "x/y", "caption": ""}), b"a file");
                air.wait(60);
                air.scan_both(0, 2);
                air.fault = Some((who, air.done[who] + at, dies));
                for round in 0..24 {
                    if air.moving(0)["step"] == "ready" && air.cmd(0, json!({"cmd": "status"}))["ok"]["locked"] == false {
                        air.give_all(0);
                    }
                    air.wait(5);
                    // As the app says when nothing moves any more.
                    if round == 12 && !dies && air.fault.is_none() {
                        for i in [0, 2] {
                            if !air.phones[i].wiped {
                                air.restart(i);
                            }
                        }
                    }
                }
                let what = format!("phone {who}, dies {dies}, action {at}");
                if air.fault.is_some() {
                    break;
                }
                for (i, pin) in [(0, PIN), (2, PIN)] {
                    if !air.phones[i].wiped {
                        air.cmd(i, json!({"cmd": "unlock", "pin": pin}));
                    }
                }
                if !air.phones[0].wiped && air.moving(0)["step"] != "shows" && !air.moving(0).is_null() {
                    // The new phone started over, so the person calls it off here.
                    let r = air.cmd(0, json!({"cmd": "move_cancel"}));
                    assert!(r["ok"].is_object(), "{what}: {r} {}", air.moving(2));
                }
                air.cmd_if_there(0, json!({"cmd": "move_cancel"}));
                let have = [air.is_someone(0), air.is_someone(2)];
                assert!(have[0] != have[1], "{what}: {have:?} {} {}", air.moving(0), air.moving(2));
                let i = if have[0] { 0 } else { 2 };
                ends[i / 2] += 1;
                air.wait(300);
                air.cmd(1, json!({"cmd": "send", "contact": 1, "text": "are you there?"}));
                air.cmd(i, json!({"cmd": "send", "contact": ben, "text": "I am"}));
                air.wait(60);
                assert!(air.texts(i).contains(&"are you there?".into()) && air.texts(1).contains(&"I am".into()), "{what}");
                let p = &air.phones[i];
                assert!(p.files.values().any(|f| p.node.open_file(f).is_some_and(|f| f == b"a file")), "{what}");
            }
            ends
        })
    });
    let all: Vec<[i32; 2]> = cases.into_iter().map(|c| c.join().unwrap()).collect();
    let ends = all.iter().fold([0, 0], |a, e| [a[0] + e[0], a[1] + e[1]]);
    println!("{all:?}");
    assert!(ends[0] > 10 && ends[1] > 10, "{ends:?}");
}

impl Air {
    fn cmd_if_there(&mut self, i: usize, c: Value) {
        if !self.phones[i].wiped {
            self.cmd(i, c);
        }
    }
}

#[test]
fn nobody_else_can_take_part_in_a_move() {
    let (mut air, _) = Air::with_a_life(&["Asha", "Ben", "New", "Thief"]);
    // The thief photographs the old phone's screen and is first.
    let thief = air.cmd(3, json!({"cmd": "move_in"}))["ok"]["card"].clone();
    let card = air.cmd(2, json!({"cmd": "move_in"}))["ok"]["card"].clone();
    let answer = air.cmd(0, json!({"cmd": "move_out", "pin": PIN, "card": card}))["ok"]["card"].clone();
    air.cmd(3, json!({"cmd": "move_scan", "card": answer}));
    air.wait(60);
    assert_eq!(air.moving(0)["step"], "shows", "the thief's phone is not the one that was scanned");
    // And the relay changes some of what passes through.
    air.lies = 0.3;
    air.cmd(2, json!({"cmd": "move_scan", "card": answer}));
    while air.moving(0)["step"] != "ready" {
        air.wait(5);
    }
    assert!(air.give_all(0));
    air.wait(900);
    air.lies = 0.0;
    air.wait(60);
    assert!(air.phones[0].wiped && air.is_someone(2) && !air.is_someone(3));
    assert_eq!(air.cmd(2, json!({"cmd": "load_chats"}))["ok"]["chats"], "all-my-chats");

    // The old phone was shown the thief's code, and the thief never saw the answer.
    let card = air.cmd(1, json!({"cmd": "move_out", "pin": "135790", "card": thief}));
    assert!(card["ok"].is_object());
    air.wait(700);
    assert!(air.moving(1).is_null() && air.is_someone(1), "the offer runs out by itself");
    air.cmd(1, json!({"cmd": "send", "contact": 1, "text": "nothing happened"}));
    air.wait(60);
    assert!(air.texts(2).contains(&"nothing happened".into()));
}

#[test]
fn a_move_called_off_changes_nothing() {
    let (mut air, ben) = Air::with_a_life(&["Asha", "Ben", "New"]);
    air.scan_both(0, 2);
    air.wait(10);
    air.cmd(0, json!({"cmd": "move_begin", "bytes": 0}));
    assert!(air.cmd(0, json!({"cmd": "move_cancel"}))["ok"].is_object());
    air.cmd(0, json!({"cmd": "send", "contact": ben, "text": "I stay"}));
    air.wait(120);
    assert!(air.texts(1).contains(&"I stay".into()) && !air.is_someone(2));
    // The new phone starts afresh, and then it works.
    air.scan_both(0, 2);
    air.wait(10);
    assert!(air.give_all(0));
    air.wait(60);
    assert!(air.phones[0].wiped && air.is_someone(2));
}

#[test]
fn the_decoy_cannot_give_the_real_account_away() {
    let (mut air, _) = Air::with_a_life(&["Asha", "Ben", "New"]);
    air.cmd(0, json!({"cmd": "set_decoy", "pin": "999000"}));
    air.cmd(0, json!({"cmd": "lock"}));
    air.cmd(0, json!({"cmd": "unlock", "pin": "999000"}));
    air.cmd(0, json!({"cmd": "set_relay", "url": "http://127.0.0.1:9"}));
    let card = air.cmd(2, json!({"cmd": "move_in"}))["ok"]["card"].clone();
    assert_eq!(air.cmd(0, json!({"cmd": "move_out", "pin": PIN, "card": card}))["error"], "WrongPin");
    let r = air.cmd(0, json!({"cmd": "move_out", "pin": "999000", "card": card}));
    // It looks as it always does, and then nothing comes of it.
    air.cmd(2, json!({"cmd": "move_scan", "card": r["ok"]["card"]}));
    assert_eq!(air.moving(0)["step"], "shows");
}

// ---- Moving, with a relay that loses things at the worst moment ----

impl Air {
    fn is_at_the_end(&mut self, i: usize) -> bool {
        let p = &mut self.phones[i];
        p.node.command(&json!({"cmd": "move_status"}), self.now).iter().any(|a| matches!(a, Action::Reply(v) if ["last", "sent"].iter().any(|s| v["ok"]["moving"]["step"] == *s)))
    }

    /// The last thing that was uploaded disappears.
    fn lose_last_piece(&mut self) {
        // Sealed bytes can look like the start of one by chance.
        let is_one = |w: &[u8]| w.starts_with(b"/u/") && w[3..].iter().all(u8::is_ascii_hexdigit);
        let at = self.wire.windows(35).rposition(is_one).unwrap() + 3;
        let id: Vec<u8> = (0..16).map(|i| u8::from_str_radix(std::str::from_utf8(&self.wire[at + i * 2..at + i * 2 + 2]).unwrap(), 16).unwrap()).collect();
        http("POST", &format!("{}/d", self.relay.as_ref().unwrap()), &id).unwrap();
    }

    /// Everything is over, except that phone `deaf` has not heard the last word.
    fn until_the_end(&mut self, deaf: usize, size: usize) {
        self.cmd(2, json!({"cmd": "set_relay", "url": ""}));
        self.file(1, json!({"cmd": "send_file", "contact": 1, "name": "a", "mime": "x/y", "caption": ""}), &vec![7; 1000]);
        self.wait(60);
        self.deaf = Some(deaf);
        self.scan_both(0, 2);
        self.wait(10);
        assert!(self.cmd(0, json!({"cmd": "move_begin", "bytes": size}))["ok"].is_object());
        for n in 0..size.div_ceil(8 << 20) {
            assert!(self.file(0, json!({"cmd": "move_file", "number": 1000 + n}), &vec![n as u8; 8 << 20])["ok"].is_object());
        }
        assert!(self.cmd(0, json!({"cmd": "move_finish"}))["ok"].is_object());
        self.wait(120);
        assert_eq!(self.moving(0)["step"], "sent", "{}", self.moving(2));
    }

    fn both_restart(&mut self) {
        for i in [0, 2] {
            self.restart(i);
            self.cmd(i, json!({"cmd": "unlock", "pin": PIN}));
        }
    }

    fn has_moved(&mut self, ben: u64, what: &str) {
        assert!(self.phones[0].wiped, "{what}: {}", self.moving(0));
        assert!(self.is_someone(2), "{what}: {}", self.moving(2));
        self.cmd(1, json!({"cmd": "send", "contact": 1, "text": "are you there?"}));
        self.cmd(2, json!({"cmd": "send", "contact": ben, "text": "I am"}));
        self.wait(120);
        assert!(self.texts(2).contains(&"are you there?".into()) && self.texts(1).contains(&"I am".into()), "{what}");
    }
}

#[test]
fn a_move_survives_losing_its_last_words() {
    // Who misses the last word, whether both restart, and how much there is to move.
    let cases = [(2, false, 0), (2, true, 0), (2, true, 72 << 20), (0, false, 0), (0, true, 0), (0, true, 72 << 20)].map(|(deaf, restarts, size)| {
        std::thread::spawn(move || {
            let what = format!("phone {deaf} misses it, restart {restarts}, {size} bytes");
            let (mut air, ben) = Air::with_a_life(&["Asha", "Ben", "New"]);
            air.until_the_end(deaf, size);
            air.lose_last_piece();
            air.deaf = None;
            if restarts {
                air.both_restart();
            }
            air.wait(1200);
            air.has_moved(ben, &what);
        })
    });
    cases.into_iter().for_each(|c| c.join().unwrap());
}

#[test]
fn a_move_waits_for_a_phone_that_is_off_for_days() {
    for deaf in [2, 0] {
        let (mut air, ben) = Air::with_a_life(&["Asha", "Ben", "New"]);
        air.until_the_end(deaf, 0);
        // The other one stays on. This one comes back after the relay forgot everything of then.
        for _ in 0..8 {
            air.now += 12 * 3600;
            air.clock.store(air.now, Ordering::SeqCst);
            std::thread::sleep(std::time::Duration::from_millis(150));
            air.wait(30);
        }
        air.deaf = None;
        air.restart(deaf);
        air.wait(600);
        air.has_moved(ben, &format!("phone {deaf} was off"));
    }
}

#[test]
fn a_phone_can_move_on_while_it_still_tells_the_one_before() {
    let (mut air, _) = Air::with_a_life(&["Asha", "Ben", "New", "Newer"]);
    air.until_the_end(0, 0);
    assert!(air.is_someone(2));
    // Called off first: it goes back to telling.
    let card = air.cmd(3, json!({"cmd": "move_in"}))["ok"]["card"].clone();
    assert!(air.cmd(2, json!({"cmd": "move_out", "pin": PIN, "card": card}))["ok"].is_object());
    assert!(air.cmd(2, json!({"cmd": "move_cancel"}))["ok"].is_object());
    air.scan_both(2, 3);
    air.wait(20);
    assert_eq!(air.moving(2)["step"], "ready");
    assert!(air.give_all(2));
    air.wait(300);
    assert!(air.phones[2].wiped && air.is_someone(3));
    air.deaf = None;
    air.wait(300);
    assert!(air.phones[0].wiped, "it heard from the one in the middle before");
}

#[test]
fn a_new_phone_stops_telling_after_a_month() {
    let (mut air, ben) = Air::with_a_life(&["Asha", "Ben", "New"]);
    air.until_the_end(0, 0);
    air.deaf = None;
    air.wait(60);
    air.now += 31 * 86400;
    air.clock.store(air.now, Ordering::SeqCst);
    air.wait(60);
    let before = air.wire.windows(3).filter(|w| w == b"/u/").count();
    air.wait(7200);
    assert_eq!(air.wire.windows(3).filter(|w| w == b"/u/").count(), before);
    air.restart(2);
    air.cmd(2, json!({"cmd": "unlock", "pin": PIN}));
    air.has_moved(ben, "a month later");
}
