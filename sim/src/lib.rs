//! Simulated phones running the real engine, for tests.

use mesh_core::{Engine, Event, Net, Reach};
use mesh_relay::hex;
use std::collections::{BTreeSet, VecDeque};

pub const START: u64 = 1_800_000_000;

pub struct Phone {
    pub engine: Engine,
    pub pos: (f64, f64),
    pub online: bool,
    /// Online only through a carrier's satellite.
    pub satellite: bool,
    pub events: Vec<Event>,
}

pub struct World {
    pub now: u64,
    pub phones: Vec<Phone>,
    pub range: f64,
    links: BTreeSet<(usize, usize)>,
    /// Every byte sent over Bluetooth, as a passive listener would record it.
    pub air: Vec<Vec<u8>>,
    pub relay: Option<String>,
    /// Bytes each phone moved over the internet path.
    pub internet_bytes: Vec<usize>,
}

fn link_id(a: usize, b: usize) -> u64 {
    (a.min(b) * 100_000 + a.max(b)) as u64
}

impl World {
    pub fn new(names: &[&str]) -> Self {
        let phones = names
            .iter()
            .enumerate()
            .map(|(i, n)| Phone {
                engine: Engine::new(n),
                pos: (i as f64 * 1000.0, 0.0),
                online: false,
                satellite: false,
                events: vec![],
            })
            .collect();
        Self { now: START, phones, range: 30.0, links: BTreeSet::new(), air: vec![], relay: None, internet_bytes: vec![0; names.len()] }
    }

    /// Two people scan each other's codes. Returns (a's contact, b's contact).
    pub fn befriend(&mut self, a: usize, b: usize) -> (u64, u64) {
        let card = self.phones[a].engine.invite(self.now).unwrap();
        let (b_sees_a, reply) = self.phones[b].engine.accept(&card, self.now).unwrap();
        (self.phones[a].engine.finish(&reply, self.now).unwrap(), b_sees_a)
    }

    pub fn place(&mut self, i: usize, x: f64) {
        self.phones[i].pos = (x, 0.0);
        self.connect();
    }

    fn connect(&mut self) {
        for a in 0..self.phones.len() {
            for b in a + 1..self.phones.len() {
                let (p, q) = (self.phones[a].pos, self.phones[b].pos);
                let near = (p.0 - q.0).hypot(p.1 - q.1) <= self.range;
                let id = link_id(a, b);
                if near && self.links.insert((a, b)) {
                    self.phones[b].engine.link_up(id, false);
                    let out = self.phones[a].engine.link_up(id, true);
                    self.deliver(a, out);
                } else if !near && self.links.remove(&(a, b)) {
                    let (x, y) = (self.phones[a].engine.link_down(id), self.phones[b].engine.link_down(id));
                    self.deliver(a, x);
                    self.deliver(b, y);
                }
            }
        }
    }

    pub fn deliver(&mut self, from: usize, out: Vec<(u64, Vec<u8>)>) {
        let mut queue: VecDeque<_> = out.into_iter().map(|(l, b)| (from, l, b)).collect();
        while let Some((from, link, bytes)) = queue.pop_front() {
            let (a, b) = ((link / 100_000) as usize, (link % 100_000) as usize);
            if !self.links.contains(&(a, b)) {
                continue;
            }
            self.air.push(bytes.clone());
            let to = if from == a { b } else { a };
            let (out, events) = self.phones[to].engine.on_link(link, &bytes, self.now);
            self.phones[to].events.extend(events);
            queue.extend(out.into_iter().map(|(l, b)| (to, l, b)));
        }
    }

    pub fn run(&mut self, secs: u64) {
        for _ in 0..secs.div_ceil(5) {
            self.now += 5;
            for i in 0..self.phones.len() {
                let reach = match (&self.relay, self.phones[i].online, self.phones[i].satellite) {
                    (Some(_), true, true) => Reach::Satellite,
                    (Some(_), true, false) => Reach::Internet,
                    _ => Reach::Offline,
                };
                let (out, net, events) = self.phones[i].engine.tick(self.now, reach);
                self.phones[i].events.extend(events);
                self.deliver(i, out);
                for job in net {
                    self.internet(i, job);
                }
            }
        }
    }

    /// Real HTTP requests to a real relay process.
    fn internet(&mut self, i: usize, job: Net) {
        let url = self.relay.clone().unwrap();
        let now = self.now;
        let e = &mut self.phones[i].engine;
        let get = |path: String| {
            ureq::get(format!("{url}{path}")).call().ok()?.body_mut().read_to_vec().ok()
        };
        self.internet_bytes[i] += match &job {
            Net::Post { raw, .. } => raw.len(),
            Net::Upload { size, .. } => *size,
            _ => 0,
        };
        let mut events = vec![];
        let mut out = vec![];
        match job {
            Net::Post { id, mailbox, raw, .. } => {
                if ureq::put(format!("{url}/m/{}", hex(&mailbox))).send(&raw[..]).is_ok() {
                    e.on_posted(id);
                }
            }
            Net::Fetch { mailboxes } => {
                let answer = ureq::post(format!("{url}/m")).send(&mailboxes.concat()[..]);
                let body = answer.ok().and_then(|mut r| r.body_mut().read_to_vec().ok()).unwrap_or_default();
                let mut rest = &body[..];
                while rest.len() >= 2 {
                    let n = u16::from_be_bytes([rest[0], rest[1]]) as usize;
                    events.extend(e.on_fetched(&rest[2..2 + n], now));
                    rest = &rest[2 + n..];
                }
            }
            Net::Check { id } => {
                if let Some(t) = get(format!("/r/{}", hex(&id))).and_then(|t| t.try_into().ok()) {
                    let (o, ev) = e.on_token(t);
                    out = o;
                    events.extend(ev);
                }
            }
            Net::Release { token } => {
                let _ = ureq::post(format!("{url}/r")).send(&token[..]);
            }
            Net::Upload { id, readers, .. } => {
                let data = e.upload_data(&id).expect("just asked for").clone();
                if ureq::put(format!("{url}/f/{}?for={readers}", hex(&id))).send(&data[..]).is_ok() {
                    e.on_uploaded(&id);
                } else {
                    e.on_upload_failed(&id, now);
                }
            }
            Net::Download { id } => match get(format!("/f/{}", hex(&id))) {
                Some(d) => events.extend(e.on_downloaded(&id, &d, now)),
                None => e.on_download_failed(&id, now),
            },
        }
        self.phones[i].events.extend(events);
        self.deliver(i, out);
    }

    pub fn texts(&self, i: usize) -> Vec<String> {
        self.phones[i]
            .events
            .iter()
            .filter_map(|e| match e {
                Event::Message { letter, .. } => match &letter.body {
                    mesh_core::Body::Text { text, .. } => Some(text.clone()),
                    _ => None,
                },
                _ => None,
            })
            .collect()
    }
}
