//! Moves opaque packets between phones. It never knows who a packet is for.
//!
//! Plain flooding pushes the whole packet to every neighbour, including those
//! that already have it. Here a phone offers an 8-byte short id, and only phones
//! that lack the packet ask for it. Phones also carry packets and offer them to
//! people they meet later. Once the recipient reveals a packet's token, every
//! phone that hears it drops its copy.
//!
//! The short id covers the whole packet. So a changed copy that reuses a real
//! packet's id is just another packet, and cannot keep the real one out.

use crate::crypto::{PacketId, Token, id_of};
use crate::packet::{Packet, hour};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

pub type LinkId = u64;
type Short = [u8; 8];

const ASK_AGAIN_SECS: u64 = 8;
/// A released or dropped id is remembered this long so it is not fetched again.
const MAX_REMEMBERED: usize = 20_000;
/// Keeps one frame under Noise's 65,535-byte limit.
const MAX_IDS_PER_FRAME: usize = 500;
/// More than `max_bytes` of the smallest packets. What a neighbour offers
/// beyond this is ignored.
const MAX_OFFERS_PER_LINK: usize = 25_000;
const MAX_WANTED_PER_LINK: usize = 5_000;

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

    /// As sent, without the kind.
    fn len(&self) -> usize {
        match self {
            Frame::Offer(v) | Frame::Want(v) => v.len() * 8,
            Frame::Release(v) => v.len() * 16,
            Frame::Data(b) | Frame::Help(b) => b.len(),
            Frame::Hello(b) => b.len(),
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
    id: PacketId,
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
    sent: usize,
}

impl Peer {
    fn start_minute(&mut self, now: u64) {
        if self.window != now / 60 {
            (self.window, self.received, self.sent) = (now / 60, 0, 0);
        }
    }
}

pub struct Config {
    pub max_bytes: usize,
    /// Most bytes accepted from one neighbour per minute, and given to it.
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
    /// What is in `carried` and `dropped`, by packet id. Nearly always one each.
    copies_of: HashMap<PacketId, Vec<Short>>,
    bytes: usize,
    links: BTreeMap<LinkId, Peer>,
    wanted: HashMap<Short, (LinkId, u64)>,
    released: HashMap<Short, (Token, u32)>,
    /// Seen but no longer carried, without a token.
    dropped: HashMap<Short, (PacketId, u32)>,
}

fn unlist(copies_of: &mut HashMap<PacketId, Vec<Short>>, id: &PacketId, s: &Short) {
    if let Some(all) = copies_of.get_mut(id) {
        all.retain(|x| x != s);
        if all.is_empty() {
            copies_of.remove(id);
        }
    }
}

/// Of all but the hop count, which changes on the way.
pub fn short(raw: &[u8]) -> Short {
    Sha256::new().chain_update(&raw[..1]).chain_update(&raw[2..]).finalize()[..8].try_into().unwrap()
}

impl Router {
    pub fn new(config: Config) -> Self {
        Self {
            config,
            carried: BTreeMap::new(),
            copies_of: HashMap::new(),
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
        self.copies_of.get(id).is_some_and(|all| all.iter().any(|s| self.carried.contains_key(s)))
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
        let (s, id, expiry_hour) = (short(&raw), p.id(), p.expiry_hour());
        if self.knows(&s) {
            return None;
        }
        self.bytes += raw.len();
        let copies = self.links.values().filter(|l| l.has.contains(&s)).count() as u32;
        self.carried.insert(s, Carried { raw, id, expiry_hour, copies, mine, added: now });
        self.copies_of.entry(id).or_default().push(s);
        while self.bytes > self.config.max_bytes {
            let victim = self
                .carried
                .iter()
                .filter(|(_, c)| !c.mine)
                .max_by_key(|(_, c)| (c.copies, std::cmp::Reverse(c.added)))
                .map(|(s, _)| *s);
            let Some(v) = victim else { break };
            let gone = self.forget(&v).unwrap();
            self.copies_of.entry(gone.0).or_default().push(v);
            if let Some((old, (id, _))) = remember(&mut self.dropped, v, gone) {
                unlist(&mut self.copies_of, &id, &old);
            }
        }
        self.carried.contains_key(&s).then_some(s)
    }

    fn knows(&self, s: &Short) -> bool {
        self.carried.contains_key(s) || self.released.contains_key(s) || self.dropped.contains_key(s)
    }

    fn forget(&mut self, s: &Short) -> Option<(PacketId, u32)> {
        let c = self.carried.remove(s)?;
        self.bytes -= c.raw.len();
        unlist(&mut self.copies_of, &c.id, s);
        Some((c.id, c.expiry_hour))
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
        let id = id_of(&token);
        let all = self.copies_of.remove(&id).unwrap_or_default();
        // Ignoring tokens for unknown packets stops made-up ones spreading.
        for s in &all {
            let Some((_, expiry)) = self.forget(s).or_else(|| self.dropped.remove(s)) else { continue };
            remember(&mut self.released, *s, (token, expiry));
        }
        self.links
            .iter()
            .filter(|(_, p)| all.iter().any(|s| p.has.contains(s)))
            .map(|(l, _)| (*l, Frame::Release(vec![token])))
            .collect()
    }

    /// Handles one frame. Also returns any packet this phone had not seen, and
    /// tokens heard, so the engine can check whether they concern its user.
    pub fn on_frame(&mut self, link: LinkId, frame: Frame, now: u64) -> (Out, Option<Vec<u8>>, Vec<Token>) {
        let mut out = Out::new();
        let max = self.config.max_link_bytes_per_min;
        let Some(peer) = self.links.get_mut(&link) else { return (out, None, vec![]) };
        peer.start_minute(now);
        peer.received += frame.len();
        if peer.received > max {
            return (out, None, vec![]);
        }
        match frame {
            Frame::Hello(_) | Frame::Help(_) => {}
            Frame::Offer(ids) => {
                let (mut want, mut done) = (vec![], vec![]);
                let mut asked = self.wanted.values().filter(|w| w.0 == link).count();
                for s in ids {
                    let has = &mut self.links.get_mut(&link).unwrap().has;
                    if has.len() >= MAX_OFFERS_PER_LINK && !has.contains(&s) {
                        continue;
                    }
                    has.insert(s);
                    if let Some(c) = self.carried.get_mut(&s) {
                        c.copies += 1;
                    } else if let Some((token, _)) = self.released.get(&s) {
                        done.push(*token);
                    } else if !self.dropped.contains_key(&s)
                        && !self.wanted.contains_key(&s)
                        && asked < MAX_WANTED_PER_LINK
                    {
                        asked += 1;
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
                    let peer = self.links.get_mut(&link).unwrap();
                    peer.sent += c.raw.len();
                    if peer.sent > max {
                        break;
                    }
                    peer.has.insert(s);
                    out.push((link, Frame::Data(c.raw.clone())));
                }
            }
            Frame::Data(mut raw) => {
                if Packet::parse(&raw, now).is_none() {
                    return (out, None, vec![]);
                }
                let s = short(&raw);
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
        let copies_of = &mut self.copies_of;
        self.dropped.retain(|s, (id, e)| {
            let keep = *e > h;
            if !keep {
                unlist(copies_of, id, s);
            }
            keep
        });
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

/// Inserts while keeping the map bounded. Returns what had to go.
fn remember<V>(map: &mut HashMap<Short, V>, s: Short, v: V) -> Option<(Short, V)> {
    let full = map.len() >= MAX_REMEMBERED;
    let old = full.then(|| map.keys().next().copied()).flatten().and_then(|k| map.remove_entry(&k));
    map.insert(s, v);
    old
}

/// Ids carried, for tests and debug screens.
impl Router {
    /// Packets carried for other people, to keep through a restart.
    pub fn carried_for_others(&self) -> impl Iterator<Item = &Vec<u8>> {
        self.carried.values().filter(|c| !c.mine).map(|c| &c.raw)
    }

    /// How many ids this phone keeps in memory about its neighbours.
    pub fn remembered(&self) -> usize {
        self.wanted.len() + self.links.values().map(|p| p.has.len()).sum::<usize>()
    }

    pub fn carried_ids(&self) -> BTreeSet<Short> {
        self.carried.keys().copied().collect()
    }
}
