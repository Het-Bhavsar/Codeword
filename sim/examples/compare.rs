//! Compares three ways to spread the same packets between moving phones.
//! Simulated walking and links, so read the results as relative, not as what
//! real phones will reach.

use mesh_core::crypto::PairKeys;
use mesh_core::packet::{Packet, build};
use mesh_core::router::{Config, Frame, Out, Router};
use rand::{Rng, SeedableRng, rngs::StdRng};
use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};

const PHONES: usize = 60;
const RANGE: f64 = 30.0;
const LINK_BYTES_PER_SEC: usize = 20_000;
const SECS: u64 = 2 * 3600;
const SEND_UNTIL: u64 = 3600;
const START: u64 = 1_800_000_000;
/// Encryption and framing per transfer.
const FRAME_COST: usize = 16;

#[derive(Clone, Copy, PartialEq)]
enum How {
    /// Pass on at once to everyone in range, up to 7 hops. Nothing is kept.
    Flood,
    /// Keep every packet and push all of them to everyone met.
    Push,
    Ours,
}

struct Node {
    router: Router,
    seen: HashSet<[u8; 16]>,
    kept: Vec<Vec<u8>>,
}

fn run(how: How, side: f64, messages: usize, seed: u64) -> (f64, u64, f64) {
    let mut rng = StdRng::seed_from_u64(seed);
    let mut pos: Vec<(f64, f64)> = (0..PHONES).map(|_| (rng.gen_range(0.0..side), rng.gen_range(0.0..side))).collect();
    let mut goal = pos.clone();
    let mut plan: Vec<(u64, usize, usize)> = (0..messages)
        .map(|_| {
            let a = rng.gen_range(0..PHONES);
            (rng.gen_range(0..SEND_UNTIL), a, (a + rng.gen_range(1..PHONES)) % PHONES)
        })
        .collect();
    plan.sort();
    let mut plan = VecDeque::from(plan);
    let mut nodes: Vec<Node> = (0..PHONES)
        .map(|_| Node { router: Router::new(Config::default()), seen: HashSet::new(), kept: vec![] })
        .collect();
    // Waiting frames, per direction.
    let mut links: BTreeMap<(usize, usize), VecDeque<Frame>> = BTreeMap::new();
    let mut want: HashMap<[u8; 16], (usize, [u8; 16], u64)> = HashMap::new();
    let (mut bytes, mut delays) = (0u64, vec![]);
    let keys = PairKeys { send: [1; 32], recv: [2; 32] };
    let lid = |a: usize, b: usize| (a.min(b) * 1000 + a.max(b)) as u64;
    fn enqueue(links: &mut BTreeMap<(usize, usize), VecDeque<Frame>>, from: usize, out: Out) {
        for (l, f) in out {
            let (x, y) = ((l / 1000) as usize, (l % 1000) as usize);
            if let Some(q) = links.get_mut(&(from, if from == x { y } else { x })) {
                q.push_back(f);
            }
        }
    }
    for s in 0..SECS {
        let now = START + s;
        for i in 0..PHONES {
            let (dx, dy) = (goal[i].0 - pos[i].0, goal[i].1 - pos[i].1);
            let d = dx.hypot(dy);
            if d < 1.5 {
                // People stop now and then.
                if rng.gen_bool(0.01) {
                    goal[i] = (rng.gen_range(0.0..side), rng.gen_range(0.0..side));
                }
            } else {
                pos[i] = (pos[i].0 + dx / d * 1.3, pos[i].1 + dy / d * 1.3);
            }
        }
        for a in 0..PHONES {
            for b in a + 1..PHONES {
                let near = (pos[a].0 - pos[b].0).hypot(pos[a].1 - pos[b].1) <= RANGE;
                let up = links.contains_key(&(a, b));
                if near && !up {
                    links.insert((a, b), VecDeque::new());
                    links.insert((b, a), VecDeque::new());
                    for (x, y) in [(a, b), (b, a)] {
                        match how {
                            How::Ours => {
                                let out = nodes[x].router.link_up(lid(a, b));
                                enqueue(&mut links, x, out);
                            }
                            How::Push => links.get_mut(&(x, y)).unwrap().extend(nodes[x].kept.iter().cloned().map(Frame::Data)),
                            How::Flood => {}
                        }
                    }
                } else if !near && up {
                    links.remove(&(a, b));
                    links.remove(&(b, a));
                    for x in [a, b] {
                        let out = nodes[x].router.link_down(lid(a, b));
                        enqueue(&mut links, x, out);
                    }
                }
            }
        }
        while plan.front().is_some_and(|p| p.0 == s) {
            let (_, a, b) = plan.pop_front().unwrap();
            let (token, raw) = build(&keys, 1, &[0; 200], now).unwrap();
            let id = Packet::parse(&raw, now).unwrap().id();
            want.insert(id, (b, token, now));
            if how == How::Ours {
                let out = nodes[a].router.insert(raw, true, now);
                enqueue(&mut links, a, out);
            } else {
                nodes[a].seen.insert(id);
                nodes[a].kept.push(raw.clone());
                for (_, q) in links.iter_mut().filter(|((x, _), _)| *x == a) {
                    q.push_back(Frame::Data(raw.clone()));
                }
            }
        }
        for i in 0..PHONES {
            if how == How::Ours {
                let out = nodes[i].router.tick(now);
                enqueue(&mut links, i, out);
            }
        }
        let keys: Vec<_> = links.keys().copied().collect();
        for (a, b) in keys {
            let mut room = LINK_BYTES_PER_SEC;
            while let Some(f) = links.get_mut(&(a, b)).and_then(|q| q.pop_front()) {
                let n = f.encode().len() + FRAME_COST;
                bytes += n as u64;
                let got = if how == How::Ours {
                    let (out, packet, _) = nodes[b].router.on_frame(lid(a, b), f, now);
                    enqueue(&mut links, b, out);
                    packet
                } else {
                    let Frame::Data(mut raw) = f else { unreachable!() };
                    let id = Packet::parse(&raw, now).unwrap().id();
                    if !nodes[b].seen.insert(id) {
                        None
                    } else {
                        let whole = raw.clone();
                        raw[1] = raw[1].min(7) - 1;
                        if how == How::Push {
                            nodes[b].kept.push(raw.clone());
                        }
                        if how == How::Push || raw[1] > 0 {
                            for (_, q) in links.iter_mut().filter(|((x, y), _)| *x == b && *y != a) {
                                q.push_back(Frame::Data(raw.clone()));
                            }
                        }
                        Some(whole)
                    }
                };
                if let Some(raw) = got {
                    let id = Packet::parse(&raw, now).unwrap().id();
                    if want.get(&id).is_some_and(|w| w.0 == b) {
                        let (_, token, sent) = want.remove(&id).unwrap();
                        delays.push(now - sent);
                        if how == How::Ours {
                            let out = nodes[b].router.release(token);
                            enqueue(&mut links, b, out);
                        }
                    }
                }
                room = room.saturating_sub(n);
                if room == 0 {
                    break;
                }
            }
        }
    }
    delays.sort();
    let mid = delays.get(delays.len() / 2).copied().unwrap_or(0);
    (delays.len() as f64 / messages as f64, mid, bytes as f64 / 1e6)
}

fn main() {
    let places = [("crowded, 120 m square", 120.0), ("spread out, 500 m square", 500.0)];
    let hows = [("flood", How::Flood), ("store and push", How::Push), ("ours", How::Ours)];
    std::thread::scope(|sc| {
        let mut jobs = vec![];
        for (place, side) in places {
            for (name, how) in hows {
                let runs: Vec<_> = (1..=3).map(|seed| sc.spawn(move || run(how, side, 300, seed))).collect();
                jobs.push((place, name, runs));
            }
        }
        for (place, name, runs) in jobs {
            let r: Vec<_> = runs.into_iter().map(|j| j.join().unwrap()).collect();
            let avg = |f: fn(&(f64, u64, f64)) -> f64| r.iter().map(f).sum::<f64>() / 3.0;
            println!(
                "{place:26} {name:15} delivered {:5.1}%  median wait {:5.0} s  {:8.1} MB sent",
                avg(|x| x.0) * 100.0, avg(|x| x.1 as f64), avg(|x| x.2)
            );
        }
    });
}
