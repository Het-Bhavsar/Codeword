//! The username directory. It maps a slow hash of a name to a record that only
//! the name opens, and passes sealed requests to chat and their answers. It
//! has no list of names, no search and no accounts, and logs nothing.
//!
//! POST /n/put    reserve, renew or give up a name
//! POST /n/find   look one name up
//! POST /q/ask    leave a request for the owner of a name
//! POST /q/take   the owner collects requests
//! PUT  /a/{box}  answer a request      GET /a/{box}  collect the answer

use mesh_core::crypto::DAY_SECS;
use mesh_core::names::{BAD, FULL, Id, LETTER_SECS, MAX_LETTER, NONE, OK, Put, TAKEN, Take, Work, letter_id, read_work};
use mesh_relay::{Budget, Guard, REFUSED_WAIT, unhex};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};
use tiny_http::{Request, Response, Server};

/// A name that is not renewed lapses. Phones renew theirs every month.
pub const LAPSE: u64 = 365 * DAY_SECS;
/// A freed name rests, so that nobody quietly gets requests meant for its last owner.
pub const REST: u64 = 90 * DAY_SECS;
const MAX_NAMES: usize = 500_000;
const MAX_LETTERS: usize = 20;
const MAX_ANSWERS: usize = 20_000;
const MAX_WAITING: usize = 20_000;
const WORKERS: usize = 8;

#[derive(Serialize, Deserialize)]
struct Name {
    owner: [u8; 32],
    /// None while it rests.
    record: Option<Vec<u8>>,
    /// The signed time of the last change, so that an old one cannot be replayed.
    at: u64,
    /// Kept to the day.
    day: u64,
}

#[derive(Default, Serialize, Deserialize)]
pub struct Book {
    names: HashMap<Id, Name>,
    letters: HashMap<Id, Vec<(u64, Vec<u8>)>>,
    answers: HashMap<Id, (u64, Vec<u8>)>,
    #[serde(skip)]
    is_changed: bool,
}

impl Book {
    pub fn put(&mut self, p: &Put, now: u64) -> u8 {
        self.expire(&p.id, now);
        if let Some(n) = self.names.get(&p.id) {
            if n.owner != p.owner {
                return TAKEN;
            }
            if p.at <= n.at {
                // The same request again, as after a lost answer.
                return if p.at == n.at { OK } else { BAD };
            }
        } else if p.record.is_none() {
            return NONE;
        } else if self.names.len() >= MAX_NAMES {
            return FULL;
        }
        if p.record.is_some() {
            // One name for each install. The old one rests.
            for (_, n) in self.names.iter_mut().filter(|(id, n)| n.owner == p.owner && **id != p.id && n.record.is_some()) {
                (n.record, n.day) = (None, now / DAY_SECS);
            }
        } else {
            self.letters.remove(&p.id);
        }
        self.names.insert(p.id, Name { owner: p.owner, record: p.record.map(<[u8]>::to_vec), at: p.at, day: now / DAY_SECS });
        self.is_changed = true;
        OK
    }

    fn expire(&mut self, id: &Id, now: u64) {
        let Some(n) = self.names.get_mut(id) else { return };
        let age = now.saturating_sub(n.day * DAY_SECS);
        if n.record.is_some() && age > LAPSE {
            (n.record, n.day) = (None, n.day + LAPSE / DAY_SECS);
            self.is_changed = true;
        }
        if n.record.is_none() && now.saturating_sub(n.day * DAY_SECS) > REST {
            self.names.remove(id);
            self.letters.remove(id);
            self.is_changed = true;
        }
    }

    pub fn find(&mut self, id: &Id, now: u64) -> Option<&[u8]> {
        self.expire(id, now);
        self.names.get(id)?.record.as_deref()
    }

    pub fn ask(&mut self, id: Id, letter: &[u8], now: u64) -> u8 {
        if letter.is_empty() || letter.len() > MAX_LETTER {
            return BAD;
        }
        if self.find(&id, now).is_none() {
            return NONE;
        }
        let waiting: usize = self.letters.values().map(Vec::len).sum();
        let all = self.letters.entry(id).or_default();
        if all.iter().any(|(_, l)| l == letter) {
            return OK;
        }
        if all.len() >= MAX_LETTERS || waiting >= MAX_WAITING {
            return FULL;
        }
        all.push((now, letter.to_vec()));
        self.is_changed = true;
        OK
    }

    pub fn take(&mut self, t: &Take) -> Vec<u8> {
        let Some(all) = self.letters.get_mut(&t.id) else { return vec![] };
        let before = all.len();
        all.retain(|(_, l)| !t.done.contains(&letter_id(l)));
        self.is_changed |= all.len() != before;
        all.iter().flat_map(|(_, l)| [&(l.len() as u16).to_be_bytes()[..], l].concat()).collect()
    }

    pub fn owner(&self, id: &Id) -> Option<[u8; 32]> {
        self.names.get(id).filter(|n| n.record.is_some()).map(|n| n.owner)
    }

    pub fn answer(&mut self, to: Id, letter: Vec<u8>, now: u64) -> u8 {
        if letter.is_empty() || letter.len() > MAX_LETTER {
            return BAD;
        }
        match self.answers.get(&to) {
            Some((_, l)) => if *l == letter { OK } else { TAKEN },
            None if self.answers.len() >= MAX_ANSWERS => FULL,
            None => {
                self.answers.insert(to, (now, letter));
                self.is_changed = true;
                OK
            }
        }
    }

    pub fn answered(&self, to: &Id) -> Option<&[u8]> {
        self.answers.get(to).map(|a| &a.1[..])
    }

    pub fn clean(&mut self, now: u64) {
        for id in self.names.keys().copied().collect::<Vec<_>>() {
            self.expire(&id, now);
        }
        for all in self.letters.values_mut() {
            all.retain(|(t, _)| t + LETTER_SECS > now);
        }
        self.letters.retain(|_, l| !l.is_empty());
        self.answers.retain(|_, (t, _)| *t + LETTER_SECS > now);
        self.is_changed = true;
    }

    /// Everything the operator could read, for tests.
    pub fn everything(&self) -> Vec<u8> {
        postcard::to_stdvec(self).expect("serializable")
    }

    /// An empty one if there is no file yet. Stops if the file is damaged,
    /// because starting empty would give everybody's name away.
    pub fn load(file: &Path) -> Self {
        match std::fs::read(file) {
            Ok(d) => postcard::from_bytes(&d).expect("the directory's file is damaged"),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Self::default(),
            Err(e) => panic!("cannot read the directory's file: {e}"),
        }
    }
}

fn store(book: &Mutex<Book>, file: &Path) {
    let data = {
        let mut b = book.lock().unwrap();
        if !std::mem::take(&mut b.is_changed) {
            return;
        }
        b.everything()
    };
    let next = file.with_extension("new");
    let done = std::fs::File::create(&next)
        .and_then(|mut f| std::io::Write::write_all(&mut f, &data).and_then(|()| f.sync_all()))
        .and_then(|()| std::fs::rename(&next, file));
    if let Err(e) = done {
        eprintln!("could not save: {e}");
        book.lock().unwrap().is_changed = true;
    }
}

/// Runs until the program ends. Without a file, everything stays in memory.
/// The address of the caller. Behind a host's own front door it is in
/// `header`, which must be one that the front door always overwrites.
fn caller(req: &Request, header: Option<&str>) -> String {
    let told = header.and_then(|h| req.headers().iter().find(|x| x.field.as_str().as_str().eq_ignore_ascii_case(h)));
    match told {
        Some(h) => mesh_relay::caller(h.value.as_str()),
        None => req.remote_addr().map_or_else(String::new, |a| mesh_relay::caller(&a.ip().to_string())),
    }
}

/// The book and its limits, for any kind of server.
pub struct Directory {
    pub book: Mutex<Book>,
    file: Option<PathBuf>,
    /// For each internet address. Many people can share one at a mobile carrier.
    all: Mutex<Guard>,
    finds: Mutex<Guard>,
    puts: Mutex<Guard>,
    cleaned: AtomicU64,
}

impl Directory {
    pub fn new(book: Book, file: Option<PathBuf>, now: u64) -> Self {
        Self {
            book: Mutex::new(book),
            file,
            all: Mutex::new(Guard::new(600.0, 2.0)),
            finds: Mutex::new(Guard::new(60.0, 0.05)),
            puts: Mutex::new(Guard::new(20.0, 0.002)),
            cleaned: AtomicU64::new(now),
        }
    }

    /// Writes down what changed. Call every few seconds.
    pub fn save(&self) {
        if let Some(f) = &self.file {
            store(&self.book, f);
        }
    }

    pub fn answer(&self, method: &str, path: &str, body: &[u8], who: &str, now: u64) -> (u16, Vec<u8>) {
        let last = self.cleaned.load(Ordering::SeqCst);
        if now >= last + 3600 && self.cleaned.compare_exchange(last, now, Ordering::SeqCst, Ordering::SeqCst).is_ok() {
            self.book.lock().unwrap().clean(now);
            [&self.all, &self.finds, &self.puts].into_iter().for_each(|g| g.lock().unwrap().clean(now));
        }
        let own = match path {
            "/n/find" => Some(&self.finds),
            "/n/put" => Some(&self.puts),
            _ => None,
        };
        let ok = self.all.lock().unwrap().allows(who, 0, now) && own.is_none_or(|g| g.lock().unwrap().allows(who, 0, now));
        if !ok {
            return (429, vec![]);
        }
        handle(method, path, body, &self.book, now).map_or((400, vec![]), |b| (200, b))
    }
}

fn respond(budget: &Budget, req: Request, code: u16, body: Vec<u8>) {
    budget.count(body.len());
    let _ = req.respond(Response::from_data(body).with_status_code(code));
}

pub fn serve(server: &Server, d: &Directory, clock: impl Fn() -> u64 + Sync, header: Option<&str>, budget: &Budget) {
    std::thread::scope(|s| {
        s.spawn(|| {
            loop {
                std::thread::sleep(std::time::Duration::from_secs(2));
                d.save();
            }
        });
        for _ in 0..WORKERS {
            s.spawn(|| {
                for mut req in server.incoming_requests() {
                    let now = clock();
                    if budget.is_spent(now) {
                        std::thread::sleep(REFUSED_WAIT);
                        respond(budget, req, 503, vec![]);
                        continue;
                    }
                    let who = caller(&req, header);
                    let mut body = vec![];
                    let read = req.as_reader().take(MAX_BODY as u64).read_to_end(&mut body);
                    let (method, url) = (req.method().to_string(), req.url().to_string());
                    let (code, body) = if read.is_ok() { d.answer(&method, &url, &body, &who, now) } else { (400, vec![]) };
                    respond(budget, req, code, body);
                }
            });
        }
    });
}

const MAX_BODY: usize = MAX_LETTER + 200;

fn handle(method: &str, url: &str, body: &[u8], book: &Mutex<Book>, now: u64) -> Option<Vec<u8>> {
    if body.len() > MAX_BODY {
        return None;
    }
    if url == "/" {
        return Some(b"Codeword username directory. It has no list of names.".to_vec());
    }
    Some(match (method, url) {
        // Checked before taking the lock, because checking is the slow part.
        ("POST", "/n/put") => {
            let Some(p) = Put::read(body, now) else { return Some(vec![BAD]) };
            vec![book.lock().unwrap().put(&p, now)]
        }
        ("POST", "/n/find") => {
            let Some((id, _)) = read_work(Work::Find, body, now) else { return Some(vec![BAD]) };
            book.lock().unwrap().find(&id, now).map_or(vec![NONE], |r| [&[OK], r].concat())
        }
        ("POST", "/q/ask") => {
            let Some((id, letter)) = read_work(Work::Ask, body, now) else { return Some(vec![BAD]) };
            vec![book.lock().unwrap().ask(id, letter, now)]
        }
        ("POST", "/q/take") => {
            let mut b = book.lock().unwrap();
            let Some(t) = Take::read(body, |id| b.owner(id), now) else { return Some(vec![BAD]) };
            [vec![OK], b.take(&t)].concat()
        }
        (m, path) => {
            let to = unhex(path.strip_prefix("/a/")?)?;
            let mut b = book.lock().unwrap();
            match m {
                "PUT" => vec![b.answer(to, body.to_vec(), now)],
                "GET" => b.answered(&to).map_or(vec![NONE], |l| [&[OK], l].concat()),
                _ => return None,
            }
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use mesh_core::names::RECORD;

    const T: u64 = 1_800_000_000;

    fn put<'a>(owner: u8, name: u8, at: u64, record: Option<&'a [u8]>) -> Put<'a> {
        Put { id: [name; 16], owner: [owner; 32], at, record }
    }

    #[test]
    fn a_name_has_one_owner_rests_when_freed_and_lapses() {
        let (mut b, r) = (Book::default(), [7; RECORD]);
        assert_eq!(b.put(&put(1, 1, T, Some(&r)), T), OK);
        assert_eq!(b.put(&put(2, 1, T, Some(&r)), T), TAKEN);
        assert_eq!(b.put(&put(1, 1, T + 5, None), T + 5), OK);
        assert!(b.find(&[1; 16], T + 5).is_none());
        assert_eq!(b.put(&put(1, 1, T, Some(&r)), T + 9), BAD, "an old request again");
        assert_eq!(b.put(&put(2, 1, T + 9, Some(&r)), T + 80 * DAY_SECS), TAKEN, "it rests");
        assert_eq!(b.put(&put(2, 1, T + 9, Some(&r)), T + 92 * DAY_SECS), OK);
        let later = T + 92 * DAY_SECS + LAPSE + 2 * DAY_SECS;
        assert!(b.find(&[1; 16], later).is_none());
        assert_eq!(b.put(&put(3, 1, later, Some(&r)), later), TAKEN);
        assert_eq!(b.put(&put(3, 1, later, Some(&r)), later + REST), OK);
    }

    #[test]
    fn one_install_has_one_name() {
        let (mut b, r) = (Book::default(), [7; RECORD]);
        b.put(&put(1, 1, T, Some(&r)), T);
        b.put(&put(1, 2, T + 1, Some(&r)), T + 1);
        assert!(b.find(&[1; 16], T + 1).is_none() && b.find(&[2; 16], T + 1).is_some());
        assert_eq!(b.put(&put(1, 1, T + 2, Some(&r)), T + 2), OK, "and may go back");
    }

    #[test]
    fn requests_are_few_kept_for_days_and_only_for_real_names() {
        let (mut b, r) = (Book::default(), [7; RECORD]);
        assert_eq!(b.ask([1; 16], b"hi", T), NONE);
        b.put(&put(1, 1, T, Some(&r)), T);
        for i in 0..MAX_LETTERS as u8 {
            assert_eq!(b.ask([1; 16], &[i], T), OK);
        }
        assert_eq!(b.ask([1; 16], b"one more", T), FULL);
        let left = b.take(&Take { id: [1; 16], at: T, done: vec![letter_id(&[0])] });
        assert_eq!(left.len(), (MAX_LETTERS - 1) * 3);
        b.clean(T + LETTER_SECS);
        assert!(b.take(&Take { id: [1; 16], at: T, done: vec![] }).is_empty());
        assert!(b.find(&[1; 16], T).is_some());
    }

    #[test]
    fn it_comes_back_from_its_file() {
        let f = std::env::temp_dir().join(format!("codeword-directory-{}", std::process::id()));
        assert!(Book::load(&f).names.is_empty());
        let b = Mutex::new(Book::default());
        b.lock().unwrap().put(&put(1, 1, T, Some(&[7; RECORD])), T);
        store(&b, &f);
        assert_eq!(Book::load(&f).owner(&[1; 16]), Some([1; 32]));
        std::fs::remove_file(f).unwrap();
    }
}
