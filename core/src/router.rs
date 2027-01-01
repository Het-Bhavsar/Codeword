//! Moves opaque packets between phones. It never knows who a packet is for.
//!
//! Plain flooding pushes the whole packet to every neighbour, including those
//! that already have it. Here a phone offers an 8-byte short id, and only phones
//! that lack the packet ask for it. Phones also carry packets and offer them to
//! people they meet later. Once the recipient reveals a packet's token, every
//! phone that hears it drops its copy.

use crate::crypto::{PacketId, Token, id_of};
use crate::packet::{Packet, hour};
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

pub type LinkId = u64;
type Short = [u8; 8];

const ASK_AGAIN_SECS: u64 = 8;
/// A released or dropped id is remembered this long so it is not fetched again.
const MAX_REMEMBERED: usize = 20_000;
/// Keeps one frame under Noise's 65,535-byte limit.
const MAX_IDS_PER_FRAME: usize = 500;

#[derive(Clone, Debug, PartialEq)]
pub enum Frame {
    Offer(Vec<Short>),
    Want(Vec<Short>),
    Data(Vec<u8>),
    Release(Vec<Token>),
    /// The sender's current beacon. Handled by the engine, not the router.
    Hello([u8; 8]),
    /// A call for help, see `help`. Handled by the engine too.
    Help(Vec<u8>),
}

impl Frame {
    pub fn encode(&self) -> Vec<u8> {
        match self {
            Frame::Offer(v) => [&[1u8][..], &v.concat()].concat(),
            Frame::Want(v) => [&[2u8][..], &v.concat()].concat(),
            Frame::Data(p) => [&[3u8][..], p].concat(),
            Frame::Release(v) => [&[4u8][..], &v.concat()].concat(),
            Frame::Hello(b) => [&[5u8][..], b].concat(),
            Frame::Help(raw) => [&[6u8][..], raw].concat(),
        }
    }

    pub fn decode(raw: &[u8]) -> Option<Self> {
        fn items<const N: usize>(b: &[u8]) -> Option<Vec<[u8; N]>> {
            let ok = b.len().is_multiple_of(N) && b.len() / N <= MAX_IDS_PER_FRAME;
            ok.then(|| b.chunks(N).map(|c| c.try_into().unwrap()).collect())
        }
        let (kind, rest) = raw.split_first()?;
        Some(match kind {
            1 => Frame::Offer(items(rest)?),
            2 => Frame::Want(items(rest)?),
            3 => Frame::Data(rest.to_vec()),
            4 => Frame::Release(items(rest)?),
            5 => Frame::Hello(rest.try_into().ok()?),
            6 => Frame::Help(rest.to_vec()),
            _ => return None,
        })
    }
}

pub type Out = Vec<(LinkId, Frame)>;

struct Carried {
    raw: Vec<u8>,
    expiry_hour: u32,
    /// How many neighbours were seen holding it. Common packets go first when
    /// space runs out.
    copies: u32,
    mine: bool,
    added: u64,
}

#[derive(Default)]
struct Peer {
    has: HashSet<Short>,
    window: u64,
    received: usize,
}

pub struct Config {
    pub max_bytes: usize,
    /// Most packet bytes accepted from one neighbour per minute.
    pub max_link_bytes_per_min: usize,
}

impl Default for Config {
    fn default() -> Self {
        Self { max_bytes: 4 << 20, max_link_bytes_per_min: 1 << 20 }
    }
}

pub struct Router {
    config: Config,
    carried: BTreeMap<Short, Carried>,
    bytes: usize,
    links: BTreeMap<LinkId, Peer>,
    wanted: HashMap<Short, (LinkId, u64)>,
    released: HashMap<Short, (Token, u32)>,
    /// Seen but no longer carried, without a token.
    dropped: HashMap<Short, u32>,
}

fn short(id: &PacketId) -> Short {
    id[..8].try_into().unwrap()
}

impl Router {
    pub fn new(config: Config) -> Self {
        Self {
            config,
            carried: BTreeMap::new(),
            bytes: 0,
            links: BTreeMap::new(),
            wanted: HashMap::new(),
            released: HashMap::new(),
            dropped: HashMap::new(),
        }
    }

    pub fn carrying(&self) -> usize {
        self.carried.len()
    }

    pub fn carries(&self, id: &PacketId) -> bool {
        self.carried.contains_key(&short(id))
    }

    /// True once this phone has held, dropped or released the packet.
    pub fn has_seen(&self, id: &PacketId) -> bool {
        self.knows(&short(id))
    }

    pub fn link_up(&mut self, link: LinkId) -> Out {
        self.links.insert(link, Peer::default());
        let ids: Vec<Short> =
            self.carried.iter().filter(|(_, c)| c.raw[1] > 0).map(|(s, _)| *s).collect();
        ids.chunks(MAX_IDS_PER_FRAME).map(|c| (link, Frame::Offer(c.to_vec()))).collect()
    }

    pub fn link_down(&mut self, link: LinkId) -> Out {
        self.links.remove(&link);
        let lost: Vec<Short> =
            self.wanted.iter().filter(|(_, w)| w.0 == link).map(|(s, _)| *s).collect();
        let mut out = Out::new();
        for s in lost {
            let asked_at = self.wanted.remove(&s).unwrap().1;
            out.extend(self.ask_any(s, asked_at));
        }
        out
    }

    fn ask_any(&mut self, s: Short, now: u64) -> Option<(LinkId, Frame)> {
        let link = *self.links.iter().find(|(_, p)| p.has.contains(&s))?.0;
        self.wanted.insert(s, (link, now));
        Some((link, Frame::Want(vec![s])))
    }

    /// Adds a packet written on this phone, or fetched from a relay.
    pub fn insert(&mut self, raw: Vec<u8>, mine: bool, now: u64) -> Out {
        self.store(raw, mine, now).map(|s| self.offer(s)).unwrap_or_default()
    }

    fn store(&mut self, raw: Vec<u8>, mine: bool, now: u64) -> Option<Short> {
        let p = Packet::parse(&raw, now)?;
        let (s, expiry_hour) = (short(&p.id()), p.expiry_hour());
        if self.knows(&s) {
            return None;
        }
        self.bytes += raw.len();
        let copies = self.links.values().filter(|l| l.has.contains(&s)).count() as u32;
        self.carried.insert(s, Carried { raw, expiry_hour, copies, mine, added: now });
        while self.bytes > self.config.max_bytes {
            let victim = self
                .carried
                .iter()
                .filter(|(_, c)| !c.mine)
                .max_by_key(|(_, c)| (c.copies, std::cmp::Reverse(c.added)))
                .map(|(s, _)| *s);
            let Some(v) = victim else { break };
            let expiry = self.forget(&v).unwrap();
            remember(&mut self.dropped, v, expiry);
        }
        self.carried.contains_key(&s).then_some(s)
    }

    fn knows(&self, s: &Short) -> bool {
        self.carried.contains_key(s) || self.released.contains_key(s) || self.dropped.contains_key(s)
    }

    fn forget(&mut self, s: &Short) -> Option<u32> {
        let c = self.carried.remove(s)?;
        self.bytes -= c.raw.len();
        Some(c.expiry_hour)
    }

    fn offer(&self, s: Short) -> Out {
        if self.carried[&s].raw[1] == 0 {
            return vec![];
        }
        self.links
            .iter()
            .filter(|(_, p)| !p.has.contains(&s))
            .map(|(l, _)| (*l, Frame::Offer(vec![s])))
            .collect()
    }

    /// Reveals that a packet reached its recipient.
    pub fn release(&mut self, token: Token) -> Out {
        let s = short(&id_of(&token));
        if self.released.contains_key(&s) {
            return vec![];
        }
        // Ignoring tokens for unknown packets stops made-up ones spreading.
        let Some(expiry) = self.forget(&s).or_else(|| self.dropped.remove(&s)) else {
            return vec![];
        };
        remember(&mut self.released, s, (token, expiry));
        self.wanted.remove(&s);
        self.links
            .iter()
            .filter(|(_, p)| p.has.contains(&s))
            .map(|(l, _)| (*l, Frame::Release(vec![token])))
            .collect()
    }

    /// Handles one frame. Also returns any packet this phone had not seen, and
    /// tokens heard, so the engine can check whether they concern its user.
    pub fn on_frame(&mut self, link: LinkId, frame: Frame, now: u64) -> (Out, Option<Vec<u8>>, Vec<Token>) {
        let mut out = Out::new();
        if !self.links.contains_key(&link) {
            return (out, None, vec![]);
        }
        match frame {
            Frame::Hello(_) | Frame::Help(_) => {}
            Frame::Offer(ids) => {
                let (mut want, mut done) = (vec![], vec![]);
                for s in ids {
                    self.links.get_mut(&link).unwrap().has.insert(s);
                    if let Some(c) = self.carried.get_mut(&s) {
                        c.copies += 1;
                    } else if let Some((token, _)) = self.released.get(&s) {
                        done.push(*token);
                    } else if !self.dropped.contains_key(&s) && !self.wanted.contains_key(&s) {
                        self.wanted.insert(s, (link, now));
                        want.push(s);
                    }
                }
                if !want.is_empty() {
                    out.push((link, Frame::Want(want)));
                }
                if !done.is_empty() {
                    out.push((link, Frame::Release(done)));
                }
            }
            Frame::Want(ids) => {
                for s in ids {
                    let Some(c) = self.carried.get(&s).filter(|c| c.raw[1] > 0) else { continue };
                    self.links.get_mut(&link).unwrap().has.insert(s);
                    out.push((link, Frame::Data(c.raw.clone())));
                }
            }
            Frame::Data(mut raw) => {
                let peer = self.links.get_mut(&link).unwrap();
                if peer.window != now / 60 {
                    (peer.window, peer.received) = (now / 60, 0);
                }
                peer.received += raw.len();
                if peer.received > self.config.max_link_bytes_per_min {
                    return (out, None, vec![]);
                }
                let Some(p) = Packet::parse(&raw, now) else { return (out, None, vec![]) };
                let s = short(&p.id());
                // Only accept what was asked for.
                if self.wanted.get(&s).is_none_or(|w| w.0 != link) {
                    return (out, None, vec![]);
                }
                self.wanted.remove(&s);
                raw[1] = raw[1].min(10).saturating_sub(1);
                if let Some(s) = self.store(raw.clone(), false, now) {
                    out.extend(self.offer(s));
                }
                return (out, Some(raw), vec![]);
            }
            Frame::Release(tokens) => {
                for t in &tokens {
                    out.extend(self.release(*t).into_iter().filter(|(l, _)| *l != link));
                }
                return (out, None, tokens);
            }
        }
        (out, None, vec![])
    }

    /// Call every few seconds. Drops expired packets and repeats lost requests.
    pub fn tick(&mut self, now: u64) -> Out {
        let h = hour(now);
        let old: Vec<Short> =
            self.carried.iter().filter(|(_, c)| c.expiry_hour <= h).map(|(s, _)| *s).collect();
        for s in old {
            self.forget(&s);
        }
        self.released.retain(|_, (_, e)| *e > h);
        self.dropped.retain(|_, e| *e > h);
        let late: Vec<(Short, LinkId)> = self
            .wanted
            .iter()
            .filter(|(_, w)| now >= w.1 + ASK_AGAIN_SECS)
            .map(|(s, w)| (*s, w.0))
            .collect();
        let mut out = Out::new();
        for (s, link) in late {
            self.wanted.remove(&s);
            // Stop trusting a neighbour that offered a packet and never sent it.
            if let Some(p) = self.links.get_mut(&link) {
                p.has.remove(&s);
            }
            out.extend(self.ask_any(s, now));
        }
        out
    }
}

/// Inserts while keeping the map bounded.
fn remember<V>(map: &mut HashMap<Short, V>, s: Short, v: V) {
    if map.len() >= MAX_REMEMBERED
        && let Some(k) = map.keys().next().copied()
    {
        map.remove(&k);
    }
    map.insert(s, v);
}

/// Ids carried, for tests and debug screens.
impl Router {
    /// Packets carried for other people, to keep through a restart.
    pub fn carried_for_others(&self) -> impl Iterator<Item = &Vec<u8>> {
        self.carried.values().filter(|c| !c.mine).map(|c| &c.raw)
    }

    pub fn carried_ids(&self) -> BTreeSet<Short> {
        self.carried.keys().copied().collect()
    }
}
