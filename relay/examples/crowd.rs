//! Many pretend phones against one relay on this computer. Never point it at
//! a server that costs money.
//!
//! crowd poll 127.0.0.1:8787 SECONDS             how many requests a second the old way
//! crowd wait 127.0.0.1:8787 SECONDS PHONES PER_SECOND   phones that wait, and messages among them

use mesh_core::crypto::id_of;
use rand::{Rng, RngCore, rngs::OsRng};
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering::SeqCst};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpSocket, TcpStream};

/// 20 contacts, 5 days each.
const MAILBOXES: usize = 100;

fn random() -> [u8; 16] {
    let mut b = [0; 16];
    OsRng.fill_bytes(&mut b);
    b
}

async fn ask(s: &mut TcpStream, method: &str, path: &str, body: &[u8]) -> Option<Vec<u8>> {
    let mut all = format!("{method} {path} HTTP/1.1\r\nhost: x\r\ncontent-length: {}\r\n\r\n", body.len()).into_bytes();
    all.extend(body);
    s.write_all(&all).await.ok()?;
    let mut got = Vec::with_capacity(512);
    loop {
        if let Some(end) = got.windows(4).position(|w| w == b"\r\n\r\n") {
            let head = String::from_utf8_lossy(&got[..end]).to_lowercase();
            if !head.starts_with("http/1.1 200") {
                return None;
            }
            let len: usize = head.lines().find_map(|l| l.strip_prefix("content-length: "))?.parse().ok()?;
            while got.len() < end + 4 + len {
                if s.read_buf(&mut got).await.ok()? == 0 {
                    return None;
                }
            }
            return Some(got.split_off(end + 4));
        }
        if s.read_buf(&mut got).await.ok()? == 0 {
            return None;
        }
    }
}

/// Each pretend neighbourhood has its own address, as real ones do.
async fn connect(to: &str, i: usize) -> Option<TcpStream> {
    let s = TcpSocket::new_v4().ok()?;
    s.bind(format!("127.1.{}.{}:0", i / 200 % 250, i % 200 + 1).parse().unwrap()).ok()?;
    s.connect(to.parse().unwrap()).await.ok()
}

#[tokio::main]
async fn main() {
    let a: Vec<String> = std::env::args().collect();
    let (to, secs) = (a[2].clone(), a[3].parse::<u64>().unwrap());
    let end = Instant::now() + Duration::from_secs(secs);
    if a[1] == "poll" {
        let n = Arc::new(AtomicU64::new(0));
        let all: Vec<_> = (0..256)
            .map(|i| {
                let (n, to) = (n.clone(), to.clone());
                tokio::spawn(async move {
                    let body: Vec<u8> = (0..MAILBOXES).flat_map(|_| random()).collect();
                    let mut k = i;
                    while Instant::now() < end {
                        // The relay allows each address only so much.
                        let Some(mut s) = connect(&to, k).await else { continue };
                        k += 256;
                        for _ in 0..200 {
                            if Instant::now() >= end || ask(&mut s, "POST", "/m", &body).await.is_none() {
                                break;
                            }
                            n.fetch_add(1, SeqCst);
                        }
                    }
                })
            })
            .collect();
        for t in all {
            let _ = t.await;
        }
        let rate = n.load(SeqCst) / secs;
        println!("{rate} requests a second, so {} phones that ask every 15 seconds", rate * 15);
        return;
    }
    let (phones, rate): (usize, u64) = (a[4].parse().unwrap(), a[5].parse().unwrap());
    let sent: Arc<Mutex<HashMap<[u8; 16], Instant>>> = Arc::default();
    let late: Arc<Mutex<Vec<f64>>> = Arc::default();
    let (ready, lost) = (Arc::new(AtomicU64::new(0)), Arc::new(AtomicU64::new(0)));
    let boxes: Arc<Vec<[u8; 16]>> = Arc::new((0..phones).map(|_| random()).collect());
    for i in 0..phones {
        let (to, sent, late, ready, lost, mine) = (to.clone(), sent.clone(), late.clone(), ready.clone(), lost.clone(), boxes[i]);
        tokio::spawn(async move {
            let mut head = [random(), [0; 16]].concat();
            head.truncate(8);
            let mut names = (MAILBOXES as u16).to_be_bytes().to_vec();
            names.extend(mine);
            names.extend((1..MAILBOXES).flat_map(|_| random()));
            let mut since = [0; 8];
            let mut is_first = true;
            loop {
                let Some(mut s) = connect(&to, i).await else {
                    lost.fetch_add(1, SeqCst);
                    tokio::time::sleep(Duration::from_secs(1)).await;
                    continue;
                };
                if std::mem::take(&mut is_first) {
                    ready.fetch_add(1, SeqCst);
                }
                while let Some(got) = ask(&mut s, "POST", "/w", &[&head[..], &since, &names].concat()).await {
                    since = got[..8].try_into().unwrap();
                    let mut rest = &got[8..];
                    while let Some((n, more)) = rest.split_first_chunk::<2>() {
                        let (raw, more) = more.split_at(u16::from_be_bytes(*n) as usize);
                        rest = more;
                        if let Some(t) = sent.lock().unwrap().remove(&raw[6..22]) {
                            late.lock().unwrap().push(t.elapsed().as_secs_f64() * 1000.0);
                        }
                        // The pretend token is in the clear, behind the header.
                        let _ = ask(&mut s, "POST", "/r", &raw[30..46]).await;
                    }
                }
                lost.fetch_add(1, SeqCst);
            }
        });
        if i % 50 == 0 {
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    }
    while ready.load(SeqCst) < phones as u64 {
        tokio::time::sleep(Duration::from_millis(200)).await;
    }
    tokio::time::sleep(Duration::from_secs(3)).await;
    println!("{phones} phones wait, {} broken connections so far", lost.load(SeqCst));
    let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs();
    let expiry = ((now / 3600) as u32 + 72).to_be_bytes();
    let end = Instant::now() + Duration::from_secs(secs);
    let mut total = 0;
    let mut tick = tokio::time::interval(Duration::from_millis(20));
    while Instant::now() < end {
        tick.tick().await;
        for _ in 0..rate / 50 {
            total += 1;
            let token = random();
            let id = id_of(&token);
            let mut raw = vec![mesh_core::packet::VERSION, 0];
            raw.extend(expiry);
            raw.extend(id);
            raw.extend([0; 8]);
            raw.extend(token);
            raw.resize(768, 7);
            let (to, sent) = (to.clone(), sent.clone());
            let mailbox = boxes[OsRng.gen_range(0..phones)];
            let i = OsRng.gen_range(0..50_000);
            tokio::spawn(async move {
                let Some(mut s) = connect(&to, i).await else { return };
                sent.lock().unwrap().insert(id, Instant::now());
                let hex: String = mailbox.iter().map(|b| format!("{b:02x}")).collect();
                let _ = ask(&mut s, "PUT", &format!("/m/{hex}"), &raw).await;
            });
        }
    }
    tokio::time::sleep(Duration::from_secs(2)).await;
    let mut l = late.lock().unwrap().clone();
    l.sort_by(f64::total_cmp);
    let p = |q: f64| l.get((l.len() as f64 * q) as usize).copied().unwrap_or(f64::NAN);
    println!("{total} messages sent, {} arrived, half within {:.1} ms, 99% within {:.1} ms, {} broken connections", l.len(), p(0.5), p(0.99), lost.load(SeqCst));
}
