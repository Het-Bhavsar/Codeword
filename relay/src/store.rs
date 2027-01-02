//! What the relay holds. Packets stay in memory. Files go to a bucket,
//! or else to disk if there is one. Every change is also written to a log, so a restart loses
//! nothing. All of it was encrypted on the phones.

use mesh_core::attachment::{MAX_SEALED, PIECE};
use mesh_core::crypto::{PacketId, Token, id_of};
use mesh_core::packet::{LIFETIME_HOURS, Packet};
use mesh_core::satellite;
use std::collections::{BTreeMap, BTreeSet, HashMap, VecDeque};
use std::fs::{File, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use tokio::sync::Notify;

const MAX_PER_MAILBOX: usize = 200;
const MAX_BYTES: usize = 256 << 20;
const MAX_ANSWER: usize = 2 << 20;
/// How long a phone that never opens the app again is still woken.
const PUSH_LIFETIME: u64 = 14 * 86400;
/// Mailboxes of all phones that want to be woken.
const MAX_PUSH_NAMES: usize = 500_000;
/// The notice says the same each time, so one is enough for a burst.
const PUSH_GAP: u64 = 3;
/// A phone has this long to start putting a file into the bucket. Until then
/// its room stays taken, even if the phone says that the file arrived.
pub const ADDRESS_SECS: u64 = 120;
/// How much longer a slow upload may take.
const UPLOAD_SECS: u64 = 900;
/// Something uploaded very slowly can turn up after its file was deleted. So it
/// is deleted once more, this long after.
const AGAIN_SECS: u64 = 3600;
/// How soon to look whether it did.
const LOOK_SECS: u64 = 60;
/// How much room one caller can take in an hour. What arrived no longer counts.
const BUCKET_PER_CALLER: usize = 256 << 20;
/// Nobody can promise more than this part of the bucket without uploading it.
const UNSEEN_PART: usize = 8;
/// Nor have more than this part of it waiting for others to fetch,
const STORED_PART: usize = 4;
/// nor more than this part of the packets, and of what closed phones wait for.
const MEMORY_PART: usize = 8;
/// How many files one caller can promise at once.
const MAX_PROMISES: usize = 1000;
const CALLER_SECS: u64 = 3600;
const LIFETIME: u64 = LIFETIME_HOURS as u64 * 3600;
/// The log is written afresh once it is this much bigger than what it describes.
const SLACK: u64 = 32 << 20;
pub type Name = [u8; 16];

struct Mail {
    raw: Vec<u8>,
    at: u64,
    seq: u64,
    by: Option<u64>,
}

/// What one caller takes. Callers are numbers that mean nothing outside this
/// process, and are never on disk.
#[derive(Default, Clone, Copy, PartialEq, Debug)]
struct Takes {
    /// Bytes in the bucket, those of the last hour, and those only promised.
    stored: usize,
    recent: usize,
    unseen: usize,
    /// How many files are only promised.
    promises: usize,
    /// Bytes of packets, and of files that are not in the bucket.
    memory: usize,
    /// Mailboxes that closed phones wait for.
    names: usize,
}

type Callers = HashMap<u64, Takes>;

fn count(callers: &mut Callers, who: Option<u64>, change: impl FnOnce(&mut Takes)) {
    let Some(who) = who else { return };
    let t = callers.entry(who).or_default();
    change(t);
    if *t == Takes::default() {
        callers.remove(&who);
    }
}

enum Place {
    Memory(Vec<u8>),
    Disk,
    Bucket,
}

struct StoredFile {
    place: Place,
    size: usize,
    at: u64,
    /// How many more phones will fetch it. 0 if the sender did not say.
    left: u8,
    /// Only promised so far: when to look for it in the bucket.
    look: Option<u64>,
    /// Who takes this room. Unknown after a restart.
    by: Option<u64>,
    /// Whether it counts for the last hour.
    is_recent: bool,
    /// The address for uploading it works until then.
    open_until: u64,
    /// Everyone has it. It only takes room until that address runs out.
    is_over: bool,
}

impl StoredFile {
    /// For the log. None if it is only in memory.
    fn entry(&self, id: &Name) -> Option<Vec<u8>> {
        let place = match self.place {
            Place::Memory(_) => return None,
            Place::Disk => 0,
            Place::Bucket => 1,
        };
        Some([&id[..], &(self.size as u32).to_be_bytes(), &[self.left, place]].concat())
    }
}

fn is_file_size(n: usize) -> bool {
    n > 0 && n <= MAX_SEALED && n % (PIECE + 16) == 0
}

struct Disk {
    dir: PathBuf,
    log: File,
    written: u64,
}

pub struct Store {
    max_bytes: usize,
    mail: HashMap<Name, BTreeMap<PacketId, Mail>>,
    /// The mailboxes that hold a packet. Packet ids can be overheard over
    /// Bluetooth and mailboxes cannot, so each mailbox has its own copy.
    at: HashMap<PacketId, Vec<Name>>,
    tokens: HashMap<PacketId, (Token, u64)>,
    files: HashMap<Name, StoredFile>,
    bytes: usize,
    pub max_bucket: usize,
    in_bucket: usize,
    gone: Vec<Name>,
    /// To delete from the bucket once more, and when.
    again: VecDeque<(u64, Name)>,
    takes: Callers,
    /// Goes up with each packet, also across restarts.
    seq: u64,
    disk: Option<Disk>,
    /// Who waits for which mailbox or token.
    waits: BTreeSet<(Name, u64)>,
    waiters: HashMap<u64, Arc<Notify>>,
    /// The newest wait of each phone. It replaces the one before.
    newest: HashMap<[u8; 8], u64>,
    next_wait: u64,
    /// Phones to wake when something comes, and for which mailboxes.
    pushes: HashMap<u64, Push>,
    push_of: HashMap<Vec<u8>, u64>,
    push_names: BTreeSet<(Name, u64)>,
    next_push: u64,
}

struct Push {
    token: Vec<u8>,
    names: Vec<Name>,
    at: u64,
    last: u64,
    by: Option<u64>,
}

impl Default for Store {
    fn default() -> Self {
        Self::new(MAX_BYTES)
    }
}

impl Store {
    /// Holds at most this many bytes of packets and files, in memory only.
    pub fn new(max_bytes: usize) -> Self {
        Self {
            max_bytes,
            mail: HashMap::new(),
            at: HashMap::new(),
            tokens: HashMap::new(),
            files: HashMap::new(),
            bytes: 0,
            max_bucket: MAX_BYTES,
            in_bucket: 0,
            gone: vec![],
            again: VecDeque::new(),
            takes: HashMap::new(),
            seq: 0,
            disk: None,
            waits: BTreeSet::new(),
            waiters: HashMap::new(),
            newest: HashMap::new(),
            next_wait: 0,
            pushes: HashMap::new(),
            push_of: HashMap::new(),
            push_names: BTreeSet::new(),
            next_push: 0,
        }
    }

    /// Keeps everything in `dir` too, and reads back what is there.
    pub fn open(dir: &Path, max_bytes: usize, now: u64) -> io::Result<Self> {
        std::fs::create_dir_all(dir.join("files"))?;
        let mut s = Self::new(max_bytes);
        // Above every number given out before the restart.
        s.seq = now * 1_000_000;
        let path = dir.join("log");
        let old = std::fs::read(&path).or_else(|e| if e.kind() == io::ErrorKind::NotFound { Ok(vec![]) } else { Err(e) })?;
        let mut rest = &old[..];
        // A crash can leave half an entry at the end.
        while let Some((op, at, data, more)) = entry(rest) {
            match op {
                b'P' if data.len() > 16 => s.insert(data[..16].try_into().expect("16 bytes"), data[16..].to_vec(), None, at),
                b'R' => {
                    if let Ok(token) = data.try_into() {
                        s.take(&id_of(&token));
                        s.tokens.insert(id_of(&token), (token, at));
                    }
                }
                b'F' if data.len() == 22 => {
                    let id: Name = data[..16].try_into().expect("16 bytes");
                    let size = u32::from_be_bytes(data[16..20].try_into().expect("4 bytes")) as usize;
                    let place = if data[21] == 1 { Place::Bucket } else { Place::Disk };
                    if let Some(f) = s.files.get_mut(&id) {
                        f.left = data[20];
                    } else if matches!(place, Place::Bucket) || dir.join("files").join(hex(&id)).exists() {
                        // Whether it was ever uploaded is not in the log.
                        let look = matches!(place, Place::Bucket).then_some(now);
                        s.add_file(id, StoredFile { place, size, at, left: data[20], look, by: None, is_recent: false, open_until: 0, is_over: false });
                    }
                }
                b'T' => {
                    if let Some((token, names)) = read_push(data) {
                        s.set_push(token, names, None, at);
                    }
                }
                b'D' => {
                    if let Ok(id) = data.try_into() {
                        s.forget_file(&id, at);
                    }
                }
                _ => {}
            }
            rest = more;
        }
        let log = OpenOptions::new().create(true).append(true).open(&path)?;
        s.disk = Some(Disk { dir: dir.into(), log, written: u64::MAX / 2 });
        s.clean(now);
        // Files that the log no longer knows.
        for f in std::fs::read_dir(dir.join("files"))? {
            let f = f?;
            if f.file_name().to_str().and_then(unhex).is_none_or(|id| !s.files.contains_key(&id)) {
                std::fs::remove_file(f.path())?;
            }
        }
        Ok(s)
    }

    fn note(&mut self, op: u8, now: u64, parts: &[&[u8]]) {
        let Some(d) = &mut self.disk else { return };
        let e = pack(op, now, parts);
        d.written += e.len() as u64;
        // With a full disk it still works, until the next restart.
        if let Err(e) = d.log.write_all(&e) {
            eprintln!("cannot write the log: {}", e.kind());
        }
    }

    /// Writes the log afresh, without what is gone.
    fn compact(&mut self) -> io::Result<()> {
        let Some(dir) = self.disk.as_ref().map(|d| d.dir.clone()) else { return Ok(()) };
        let new = dir.join("log.new");
        let mut out = io::BufWriter::new(File::create(&new)?);
        for (mailbox, packets) in &self.mail {
            for m in packets.values() {
                out.write_all(&pack(b'P', m.at, &[mailbox, &m.raw]))?;
            }
        }
        for (token, at) in self.tokens.values() {
            out.write_all(&pack(b'R', *at, &[token]))?;
        }
        for (id, f) in &self.files {
            if let Some(e) = f.entry(id) {
                out.write_all(&pack(b'F', f.at, &[&e]))?;
            }
        }
        for p in self.pushes.values() {
            out.write_all(&pack(b'T', p.at, &[&[p.token.len() as u8], &p.token, p.names.as_flattened()]))?;
        }
        let f = out.into_inner()?;
        f.sync_all()?;
        let written = f.metadata()?.len();
        std::fs::rename(&new, dir.join("log"))?;
        let log = OpenOptions::new().append(true).open(dir.join("log"))?;
        self.disk = Some(Disk { dir, log, written });
        Ok(())
    }

    pub fn put(&mut self, mailbox: Name, raw: Vec<u8>, now: u64) -> bool {
        self.put_from(None, mailbox, raw, now)
    }

    /// Whether this caller may take so much more memory.
    fn has_room(&self, who: Option<u64>, size: usize) -> bool {
        let taken = who.and_then(|w| self.takes.get(&w)).map_or(0, |t| t.memory);
        self.bytes + size <= self.max_bytes && (who.is_none() || taken + size <= self.max_bytes / MEMORY_PART)
    }

    /// `who` is any number for the caller.
    pub fn put_from(&mut self, who: Option<u64>, mailbox: Name, raw: Vec<u8>, now: u64) -> bool {
        let Some(id) = Packet::parse(&raw, now).map(|p| p.id()) else { return false };
        if self.tokens.contains_key(&id) || self.holds(&mailbox, &id) {
            return true;
        }
        let used = self.mail.get(&mailbox).map_or(0, BTreeMap::len);
        if used >= MAX_PER_MAILBOX || !self.has_room(who, raw.len()) {
            return false;
        }
        self.note(b'P', now, &[&mailbox, &raw]);
        self.insert(mailbox, raw, who, now);
        self.wake(&mailbox);
        true
    }

    fn holds(&self, mailbox: &Name, id: &PacketId) -> bool {
        self.mail.get(mailbox).is_some_and(|m| m.contains_key(id))
    }

    /// Whether this packet has been in this mailbox before.
    pub fn knows(&self, mailbox: &Name, raw: &[u8]) -> bool {
        raw.get(6..22).and_then(|i| i.try_into().ok()).is_some_and(|id: PacketId| self.holds(mailbox, &id) || self.tokens.contains_key(&id))
    }

    fn insert(&mut self, mailbox: Name, raw: Vec<u8>, by: Option<u64>, at: u64) {
        let id: PacketId = raw[6..22].try_into().expect("checked before it was stored");
        self.seq += 1;
        self.bytes += raw.len();
        count(&mut self.takes, by, |t| t.memory += raw.len());
        self.at.entry(id).or_default().push(mailbox);
        self.mail.entry(mailbox).or_default().insert(id, Mail { raw, at, seq: self.seq, by });
    }

    pub fn list(&self, mailbox: &Name) -> Vec<&[u8]> {
        self.mail.get(mailbox).into_iter().flat_map(BTreeMap::values).map(|m| &m.raw[..]).collect()
    }

    /// Deletes the packet. Only its recipient can know the token.
    pub fn release(&mut self, token: Token, now: u64) {
        let id = id_of(&token);
        if self.take(&id) {
            self.note(b'R', now, &[&token]);
            self.tokens.insert(id, (token, now));
            self.wake(&id);
        }
    }

    fn take(&mut self, id: &PacketId) -> bool {
        let Some(mailboxes) = self.at.remove(id) else { return false };
        for m in mailboxes {
            self.take_from(&m, id);
        }
        true
    }

    fn take_from(&mut self, mailbox: &Name, id: &PacketId) {
        let packets = self.mail.get_mut(mailbox).expect("indexed");
        let m = packets.remove(id).expect("indexed");
        self.bytes -= m.raw.len();
        count(&mut self.takes, m.by, |t| t.memory -= m.raw.len());
        if packets.is_empty() {
            self.mail.remove(mailbox);
        }
    }

    pub fn token(&self, id: &PacketId) -> Option<Token> {
        self.tokens.get(id).map(|t| t.0)
    }

    /// A frame that came down from a satellite modem through its operator.
    pub fn satellite(&mut self, frame: &[u8], now: u64) -> bool {
        match satellite::read_frame(frame) {
            Some(satellite::Frame::Packet { mailbox, raw }) => self.put(mailbox, raw, now),
            Some(satellite::Frame::Release(t)) => {
                self.release(t, now);
                true
            }
            None => false,
        }
    }

    // ---- Files, which only pass through ----

    /// `left` phones will fetch it. After the last one it is deleted.
    pub fn put_file(&mut self, id: Name, data: Vec<u8>, left: u8, now: u64) -> bool {
        self.put_file_from(None, id, data, left, now)
    }

    pub fn put_file_from(&mut self, who: Option<u64>, id: Name, data: Vec<u8>, left: u8, now: u64) -> bool {
        if !is_file_size(data.len()) || !self.has_room(who, data.len()) || self.files.contains_key(&id) {
            return false;
        }
        let size = data.len();
        let place = match &self.disk {
            Some(d) if std::fs::write(d.dir.join("files").join(hex(&id)), &data).is_ok() => Place::Disk,
            _ => Place::Memory(data),
        };
        self.add_file(id, StoredFile { place, size, at: now, left, look: None, by: who, is_recent: false, open_until: 0, is_over: false });
        self.note_file(&id);
        true
    }

    /// Makes room for a file that the phone itself puts in the bucket. True
    /// again for the same file, whose answer may have got lost. `who` is any
    /// number for the caller.
    pub fn expect_file(&mut self, id: Name, size: usize, left: u8, who: u64, now: u64) -> bool {
        if let Some(f) = self.files.get_mut(&id) {
            // Nothing stays longer because someone asks again.
            let until = now + ADDRESS_SECS;
            if f.size != size || !matches!(f.place, Place::Bucket) || until > f.at + LIFETIME {
                return false;
            }
            f.open_until = until;
            if std::mem::take(&mut f.is_over) {
                f.left = left;
                self.note_file(&id);
            }
            return true;
        }
        let t = self.takes.get(&who).copied().unwrap_or_default();
        let is_greedy = t.recent + size > BUCKET_PER_CALLER
            || t.unseen + size > self.max_bucket / UNSEEN_PART
            || t.stored + size > self.max_bucket / STORED_PART
            || t.promises >= MAX_PROMISES;
        if !is_file_size(size) || is_greedy || self.in_bucket + size > self.max_bucket {
            return false;
        }
        self.add_file(id, StoredFile { place: Place::Bucket, size, at: now, left, look: Some(now + LOOK_SECS), by: Some(who), is_recent: true, open_until: now + ADDRESS_SECS, is_over: false });
        self.note_file(&id);
        true
    }

    fn add_file(&mut self, id: Name, f: StoredFile) {
        let in_bucket = matches!(f.place, Place::Bucket);
        *(if in_bucket { &mut self.in_bucket } else { &mut self.bytes }) += f.size;
        count(&mut self.takes, f.by, |t| {
            if in_bucket {
                t.stored += f.size;
                t.recent += if f.is_recent { f.size } else { 0 };
                t.unseen += if f.look.is_some() { f.size } else { 0 };
                t.promises += usize::from(f.look.is_some());
            } else {
                t.memory += f.size;
            }
        });
        self.files.insert(id, f);
    }

    /// Promised files to look for in the bucket now, the longest due first.
    pub fn to_look(&self, now: u64, max: usize) -> Vec<Name> {
        let due = self.files.iter().filter(|(_, f)| !f.is_over).filter_map(|(id, f)| Some((f.look.filter(|t| *t <= now)?, *id)));
        let mut due: Vec<_> = due.collect();
        due.sort_unstable();
        due.into_iter().take(max).map(|(_, id)| id).collect()
    }

    /// What was found there. None if the bucket did not answer.
    pub fn looked(&mut self, id: &Name, found: Option<bool>, now: u64) {
        let Some(f) = self.files.get_mut(id).filter(|f| f.look.is_some()) else { return };
        match found {
            Some(true) => {
                f.look = None;
                count(&mut self.takes, f.by, |t| {
                    t.unseen -= f.size;
                    t.promises -= 1;
                });
            }
            Some(false) if f.open_until + UPLOAD_SECS <= now => {
                self.forget_file(id, now);
                self.note(b'D', now, &[id]);
            }
            // Less and less often, or promises that are never kept take all the time.
            _ => f.look = Some(now + (now - f.at).clamp(LOOK_SECS, UPLOAD_SECS)),
        }
    }

    /// What is older than an hour counts only as stored, unless it may still be on its way.
    pub fn forget_callers(&mut self, now: u64) {
        for f in self.files.values_mut().filter(|f| f.is_recent && f.at + CALLER_SECS <= now && f.open_until <= now && f.look.is_none()) {
            f.is_recent = false;
            count(&mut self.takes, f.by, |t| t.recent -= f.size);
        }
    }

    fn note_file(&mut self, id: &Name) {
        let f = &self.files[id];
        let (at, e) = (f.at, f.entry(id));
        if let Some(e) = e {
            self.note(b'F', at, &[&e]);
        }
    }

    pub fn file(&self, id: &Name) -> Option<Vec<u8>> {
        match (&self.files.get(id)?.place, &self.disk) {
            (Place::Memory(d), _) => Some(d.clone()),
            (Place::Disk, Some(d)) => std::fs::read(d.dir.join("files").join(hex(id))).ok(),
            _ => None,
        }
    }

    /// Whether it is in the bucket. None if there is no such file.
    pub fn is_in_bucket(&self, id: &Name) -> Option<bool> {
        self.files.get(id).filter(|f| !f.is_over).map(|f| matches!(f.place, Place::Bucket))
    }

    /// A phone has the whole file. The names cannot be guessed, so only those
    /// who got the message can say this.
    pub fn done(&mut self, id: &Name, now: u64) {
        let Some(f) = self.files.get_mut(id).filter(|f| f.left > 0) else { return };
        f.left -= 1;
        if f.left == 0 {
            f.is_over = f.open_until > now;
            if !f.is_over {
                self.forget_file(id, now);
            }
            self.note(b'D', now, &[id]);
        } else {
            self.note_file(id);
        }
    }

    /// Lets go of files that are over, once nobody can upload them again, and of old ones.
    pub fn close(&mut self, now: u64) {
        let over = self.files.iter().filter(|(_, f)| f.is_over && f.open_until <= now || f.at + LIFETIME <= now);
        let over: Vec<Name> = over.map(|(id, _)| *id).collect();
        for id in over {
            self.forget_file(&id, now);
        }
        while self.again.front().is_some_and(|(t, _)| *t <= now) {
            let (_, id) = self.again.pop_front().expect("just seen");
            if !self.files.contains_key(&id) {
                self.gone.push(id);
            }
        }
    }

    fn forget_file(&mut self, id: &Name, now: u64) {
        let Some(f) = self.files.remove(id) else { return };
        let in_bucket = matches!(f.place, Place::Bucket);
        *(if in_bucket { &mut self.in_bucket } else { &mut self.bytes }) -= f.size;
        count(&mut self.takes, f.by, |t| {
            if in_bucket {
                t.stored -= f.size;
                t.recent -= if f.is_recent { f.size } else { 0 };
                t.unseen -= if f.look.is_some() { f.size } else { 0 };
                t.promises -= usize::from(f.look.is_some());
            } else {
                t.memory -= f.size;
            }
        });
        match (f.place, &self.disk) {
            (Place::Disk, Some(d)) => drop(std::fs::remove_file(d.dir.join("files").join(hex(id)))),
            (Place::Bucket, _) => {
                self.gone.push(*id);
                if f.open_until + AGAIN_SECS > now {
                    self.again.push_back((now + AGAIN_SECS, *id));
                }
            }
            _ => {}
        }
    }

    /// What should now be deleted from the bucket.
    pub fn take_gone(&mut self) -> Vec<Name> {
        std::mem::take(&mut self.gone)
    }

    // ---- Waiting ----

    fn wake(&self, name: &Name) {
        for (_, w) in self.waits.range((*name, 0)..=(*name, u64::MAX)) {
            self.waiters[w].notify_one();
        }
    }

    /// Everything newer than `since` in these mailboxes, and the tokens of
    /// `ids`. Starts with the number to ask from next time. None if there is nothing.
    pub fn news(&self, since: u64, mailboxes: &[Name], ids: &[Name]) -> Option<Vec<u8>> {
        let mut new: Vec<&Mail> = mailboxes.iter().filter_map(|m| self.mail.get(m)).flat_map(BTreeMap::values).filter(|m| m.seq > since).collect();
        new.sort_by_key(|m| m.seq);
        let mut out = vec![0; 8];
        for t in ids.iter().filter_map(|i| self.tokens.get(i)) {
            out.extend([0, 0]);
            out.extend(t.0);
        }
        let mut upto = self.seq;
        for (i, m) in new.iter().enumerate() {
            if out.len() + m.raw.len() + 2 > MAX_ANSWER {
                // The rest comes next time.
                upto = new[i - 1].seq;
                break;
            }
            out.extend((m.raw.len() as u16).to_be_bytes());
            out.extend(&m.raw);
        }
        out[..8].copy_from_slice(&upto.to_be_bytes());
        (out.len() > 8).then_some(out)
    }

    /// Ends the wait that this phone had before.
    pub fn wait(&mut self, phone: [u8; 8], names: &[Name]) -> (u64, Arc<Notify>) {
        let n = self.next_wait;
        self.next_wait += 1;
        if let Some(w) = self.newest.insert(phone, n).and_then(|old| self.waiters.get(&old)) {
            w.notify_one();
        }
        let bell = Arc::new(Notify::new());
        self.waiters.insert(n, bell.clone());
        self.waits.extend(names.iter().map(|m| (*m, n)));
        (n, bell)
    }

    pub fn stop_waiting(&mut self, phone: [u8; 8], wait: u64, names: &[Name]) {
        self.waiters.remove(&wait);
        for m in names {
            self.waits.remove(&(*m, wait));
        }
        if self.newest.get(&phone) == Some(&wait) {
            self.newest.remove(&phone);
        }
    }

    pub fn waiting(&self) -> usize {
        self.waiters.len()
    }

    // ---- Waking closed phones ----

    /// From now on, wakes the phone with this token for these mailboxes only.
    /// For none at all, it forgets the token.
    pub fn push(&mut self, token: &[u8], names: &[Name], now: u64) -> bool {
        self.push_from(None, token, names, now)
    }

    pub fn push_from(&mut self, who: Option<u64>, token: &[u8], names: &[Name], now: u64) -> bool {
        let old = self.push_of.get(token).map(|n| &self.pushes[n]);
        let of = |who: u64| self.takes.get(&who).map_or(0, |t| t.names) - old.filter(|p| p.by == Some(who)).map_or(0, |p| p.names.len());
        if self.push_names.len() - old.map_or(0, |p| p.names.len()) + names.len() > MAX_PUSH_NAMES
            || who.is_some_and(|w| of(w) + names.len() > MAX_PUSH_NAMES / MEMORY_PART)
        {
            return false;
        }
        self.set_push(token, names, who, now);
        self.note(b'T', now, &[&[token.len() as u8], token, names.as_flattened()]);
        true
    }

    fn set_push(&mut self, token: &[u8], names: &[Name], by: Option<u64>, at: u64) {
        let mut last = 0;
        if let Some(n) = self.push_of.remove(token) {
            let old = self.pushes.remove(&n).expect("indexed");
            last = old.last;
            count(&mut self.takes, old.by, |t| t.names -= old.names.len());
            for m in old.names {
                self.push_names.remove(&(m, n));
            }
        }
        if !names.is_empty() {
            let n = self.next_push;
            self.next_push += 1;
            self.push_names.extend(names.iter().map(|m| (*m, n)));
            self.push_of.insert(token.into(), n);
            self.pushes.insert(n, Push { token: token.into(), names: names.into(), at, last, by });
            count(&mut self.takes, by, |t| t.names += names.len());
        }
    }

    /// Whom to wake for something new in this mailbox.
    pub fn to_wake(&mut self, mailbox: &Name, now: u64) -> Vec<Vec<u8>> {
        let phones: Vec<u64> = self.push_names.range((*mailbox, 0)..=(*mailbox, u64::MAX)).map(|p| p.1).collect();
        let mut out = vec![];
        for n in phones {
            let p = self.pushes.get_mut(&n).expect("indexed");
            if now >= p.last + PUSH_GAP {
                p.last = now;
                out.push(p.token.clone());
            }
        }
        out
    }

    pub fn clean(&mut self, now: u64) {
        let old: Vec<Vec<u8>> = self.pushes.values().filter(|p| p.at + PUSH_LIFETIME <= now).map(|p| p.token.clone()).collect();
        for t in old {
            self.set_push(&t, &[], None, now);
        }
        let old: Vec<(Name, PacketId)> = self
            .mail
            .iter()
            .flat_map(|(to, all)| all.iter().filter(|(_, m)| m.at + LIFETIME <= now).map(|(id, _)| (*to, *id)))
            .collect();
        for (to, id) in old {
            self.take_from(&to, &id);
            let all = self.at.get_mut(&id).expect("indexed");
            all.retain(|m| *m != to);
            if all.is_empty() {
                self.at.remove(&id);
            }
        }
        self.tokens.retain(|_, (_, t)| *t + LIFETIME > now);
        self.close(now);
        let live: u64 = self.mail.values().flat_map(BTreeMap::values).map(|m| m.raw.len() as u64 + 29).sum();
        let live = live + self.pushes.values().map(|p| (p.names.len() * 16 + p.token.len() + 14) as u64).sum::<u64>();
        if self.disk.as_ref().is_some_and(|d| d.written > live + SLACK)
            && let Err(e) = self.compact()
        {
            eprintln!("cannot write the log: {}", e.kind());
        }
    }

    /// Everything the operator could read, for tests.
    pub fn everything(&self) -> Vec<u8> {
        let mut all: Vec<u8> = self.mail.iter().flat_map(|(m, ps)| [&m[..], &ps.values().flat_map(|p| p.raw.clone()).collect::<Vec<_>>()].concat()).collect();
        all.extend(self.files.keys().flat_map(|id| [&id[..], &self.file(id).unwrap_or_default()].concat()));
        all
    }
}

/// Length(1) token, then mailboxes.
pub fn read_push(b: &[u8]) -> Option<(&[u8], &[Name])> {
    let (n, rest) = b.split_first()?;
    let (token, rest) = rest.split_at_checked(*n as usize)?;
    let (names, more) = rest.as_chunks();
    (more.is_empty() && (16..=100).contains(&token.len())).then_some((token, names))
}

fn pack(op: u8, at: u64, parts: &[&[u8]]) -> Vec<u8> {
    let data = parts.concat();
    [&[op][..], &at.to_be_bytes(), &(data.len() as u32).to_be_bytes(), &data].concat()
}

fn entry(b: &[u8]) -> Option<(u8, u64, &[u8], &[u8])> {
    let (head, rest) = b.split_first_chunk::<13>()?;
    let len = u32::from_be_bytes(head[9..].try_into().expect("4 bytes")) as usize;
    let (data, rest) = rest.split_at_checked(len)?;
    Some((head[0], u64::from_be_bytes(head[1..9].try_into().expect("8 bytes")), data, rest))
}

pub fn hex(b: &[u8]) -> String {
    b.iter().map(|b| format!("{b:02x}")).collect()
}

pub fn unhex(s: &str) -> Option<Name> {
    mesh_core::hex::read(s)
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW: u64 = 1_800_000_000;

    fn packet(token: u8) -> Vec<u8> {
        let mut raw = vec![mesh_core::packet::VERSION, 0];
        raw.extend(((NOW / 3600) as u32 + 70).to_be_bytes());
        raw.extend(id_of(&[token; 16]));
        raw.resize(192, token);
        raw
    }

    #[test]
    fn a_restart_loses_nothing_even_after_a_crash_in_the_middle() {
        let dir = std::env::temp_dir().join(format!("relay-store-{}", std::process::id()));
        let mut s = Store::open(&dir, MAX_BYTES, NOW).unwrap();
        for i in 1..=3 {
            assert!(s.put([9; 16], packet(i), NOW));
        }
        s.release([2; 16], NOW);
        assert!(s.push(&[5; 32], &[[8; 16]], NOW) && s.push(&[5; 32], &[[9; 16], [7; 16]], NOW));
        assert!(s.push(&[6; 32], &[[8; 16]], NOW) && s.push(&[6; 32], &[], NOW));
        for (id, left) in [(1, 2), (2, 1), (3, 0)] {
            assert!(s.put_file([id; 16], vec![id; PIECE + 16], left, NOW));
        }
        assert!(s.expect_file([4; 16], PIECE + 16, 1, 1, NOW) && s.expect_file([4; 16], PIECE + 16, 1, 1, NOW));
        assert!(!s.expect_file([5; 16], PIECE, 1, 1, NOW) && !s.expect_file([5; 16], MAX_SEALED * 17, 1, 1, NOW), "odd sizes are refused");
        s.done(&[1; 16], NOW);
        s.done(&[2; 16], NOW);
        let (before, bytes) = (s.news(0, &[[9; 16]], &[]).unwrap(), s.bytes);
        drop(s);
        // Half an entry, and a piece that the log never heard of.
        OpenOptions::new().append(true).open(dir.join("log")).unwrap().write_all(&[b'P', 0, 0]).unwrap();
        std::fs::write(dir.join("files").join(hex(&[7; 16])), [1]).unwrap();
        for round in 0..2 {
            let mut s = Store::open(&dir, MAX_BYTES, NOW + 5 + round).unwrap();
            assert_eq!(s.list(&[9; 16]).iter().map(|p| p[40]).collect::<std::collections::BTreeSet<_>>(), [1, 3].into());
            assert_eq!(s.token(&id_of(&[2; 16])), Some([2; 16]));
            assert_eq!(s.to_wake(&[9; 16], NOW), [vec![5; 32]]);
            assert!(s.to_wake(&[8; 16], NOW).is_empty(), "the newer list replaced it, and the other phone said stop");
            assert_eq!(s.file(&[1; 16]).unwrap(), vec![1; PIECE + 16]);
            assert!(s.file(&[2; 16]).is_none() && s.file(&[3; 16]).is_some() && s.file(&[7; 16]).is_none());
            assert_eq!(s.bytes, bytes);
            assert!(s.news(0, &[[9; 16]], &[]).unwrap()[..8] > before[..8], "a phone must not think it has seen them");
            assert_eq!((s.is_in_bucket(&[4; 16]), s.in_bucket), (Some(true), PIECE + 16));
            if round == 1 {
                s.done(&[4; 16], NOW);
                assert_eq!((s.take_gone(), s.in_bucket), (vec![[4; 16]], 0));
                s.done(&[1; 16], NOW);
                assert!(s.file(&[1; 16]).is_none());
                s.clean(NOW + LIFETIME);
                assert_eq!((s.bytes, std::fs::read_dir(dir.join("files")).unwrap().count()), (0, 0));
            }
        }
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_copied_id_cannot_keep_a_packet_out_of_another_mailbox() {
        let mut s = Store::new(MAX_BYTES);
        let (mine, other) = ([1; 16], [2; 16]);
        let (real, mut fake) = (packet(5), packet(5));
        fake[100] ^= 1;
        assert!(s.put(other, fake.clone(), NOW) && !s.knows(&mine, &real) && s.put(mine, real.clone(), NOW + 60));
        assert!(s.knows(&mine, &real) && s.put(mine, real.clone(), NOW + 60));
        assert_eq!((s.list(&mine), s.bytes), (vec![&real[..]], 384));
        s.clean(NOW + LIFETIME);
        assert_eq!((s.list(&mine), s.list(&other).len(), s.bytes), (vec![&real[..]], 0, 192));
        assert!(s.put(other, fake, NOW + 61));
        s.release([5; 16], NOW + 62);
        assert_eq!((s.list(&mine).len(), s.list(&other).len(), s.bytes, s.at.len()), (0, 0, 0, 0));
        assert!(unhex(&"0a".repeat(16)).is_some());
        for odd in ["+a".repeat(16), "0A".repeat(16), "0a".repeat(15), "é".repeat(16)] {
            assert!(unhex(&odd).is_none(), "one name must have one spelling");
        }
    }

    #[test]
    fn news_come_once_and_wake_only_whom_they_concern() {
        let mut s = Store::new(MAX_BYTES);
        let (a, b) = ([1; 16], [2; 16]);
        let id = id_of(&[5; 16]);
        let (_, bell_a) = s.wait([1; 8], &[a, id]);
        let (wb, bell_b) = s.wait([2; 8], &[b]);
        let rung = |n: &Notify| {
            use std::future::Future;
            std::pin::pin!(n.notified()).poll(&mut std::task::Context::from_waker(std::task::Waker::noop())).is_ready()
        };
        s.put(b, packet(5), NOW);
        assert!(!rung(&bell_a) && rung(&bell_b));
        let n = s.news(0, &[b], &[]).unwrap();
        assert_eq!(n.len(), 8 + 2 + 192);
        assert!(s.news(u64::from_be_bytes(n[..8].try_into().unwrap()), &[b], &[]).is_none());
        s.release([5; 16], NOW);
        assert!(rung(&bell_a), "the sender hears that it arrived");
        assert_eq!(s.news(u64::MAX, &[a], &[id]).unwrap()[8..], [&[0, 0][..], &[5; 16]].concat());
        // The same phone asks again. Its old request ends.
        let _again = s.wait([2; 8], &[b]);
        assert!(rung(&bell_b));
        s.stop_waiting([2; 8], wb, &[b]);
        assert_eq!((s.waiting(), s.waits.len()), (2, 3));
    }

    #[test]
    fn nobody_can_block_the_bucket_with_promises() {
        let id = |n: u32| -> Name { [&n.to_be_bytes()[..], &[0; 12]].concat().try_into().unwrap() };
        let mut s = Store::new(MAX_BYTES);
        s.max_bucket = 1 << 30;
        let mut n = 0;
        // One caller promises all it can, and sends nothing.
        while s.expect_file(id(n), MAX_SEALED, 1, 7, NOW) {
            n += 1;
        }
        assert!(s.in_bucket <= s.max_bucket / UNSEEN_PART && n > 5);
        assert!(s.expect_file(id(1_000_000), MAX_SEALED, 1, 8, NOW), "others can still send");
        // That other file did arrive.
        assert!(s.to_look(NOW + LOOK_SECS - 1, 99).is_empty());
        for look in [LOOK_SECS, ADDRESS_SECS + UPLOAD_SECS] {
            for i in s.to_look(NOW + look, 9999) {
                s.looked(&i, Some(i == id(1_000_000)), NOW + look);
            }
        }
        assert_eq!((s.in_bucket, s.files.len(), s.takes.len()), (MAX_SEALED, 1, 1));
        assert_eq!((s.takes[&8].unseen, s.takes[&8].promises), (0, 0));
        // A bucket that does not answer deletes nothing.
        assert!(s.expect_file(id(5), MAX_SEALED, 1, 7, NOW));
        s.looked(&id(5), None, NOW + 2 * UPLOAD_SECS);
        assert!(s.is_in_bucket(&id(5)).is_some());
        s.done(&id(5), NOW + 2 * UPLOAD_SECS);

        // Real uploads are limited by the hour, but not those that were fetched.
        let mut held = 0;
        for i in 10..2000 {
            if !s.expect_file(id(i), MAX_SEALED, 1, 9, NOW) {
                break;
            }
            s.looked(&id(i), Some(true), NOW);
            held += MAX_SEALED;
        }
        assert!(held <= BUCKET_PER_CALLER && held > BUCKET_PER_CALLER / 2);
        s.forget_callers(NOW + CALLER_SECS);
        assert_eq!(s.takes[&9], Takes { stored: held, ..Default::default() });
        for i in 10..2000 {
            s.done(&id(i), NOW + CALLER_SECS);
        }
        assert_eq!(s.takes.len(), 1);
        for i in 3000..4000 {
            let now = NOW + CALLER_SECS + u64::from(i) * 8;
            s.close(now);
            assert!(s.expect_file(id(i), 64 * (PIECE + 16), 1, 9, now), "a long move goes on");
            s.done(&id(i), now + 1);
        }
        s.close(NOW + 99_999);
        assert_eq!((s.takes.len(), s.takes[&8].stored), (1, MAX_SEALED));
    }

    #[test]
    fn a_file_takes_room_as_long_as_it_can_still_be_uploaded() {
        let id = |n: u32| -> Name { [&n.to_be_bytes()[..], &[0; 12]].concat().try_into().unwrap() };
        let mut s = Store::new(MAX_BYTES);
        s.max_bucket = 1 << 30;
        // Promised, and at once said to have arrived.
        let mut n = 0;
        while s.expect_file(id(n), MAX_SEALED, 1, 7, NOW) {
            s.done(&id(n), NOW);
            n += 1;
        }
        assert!((n as usize) * MAX_SEALED <= BUCKET_PER_CALLER && s.in_bucket == n as usize * MAX_SEALED);
        assert!(s.is_in_bucket(&id(0)).is_none() && s.take_gone().is_empty() && s.to_look(NOW + 99, 99).is_empty());
        // A new address for the first one keeps it longer, and it counts once.
        assert!(s.expect_file(id(0), MAX_SEALED, 1, 7, NOW + 100));
        assert!(s.is_in_bucket(&id(0)).is_some());
        s.done(&id(0), NOW + 101);
        s.close(NOW + ADDRESS_SECS - 1);
        assert_eq!(s.files.len(), n as usize);
        s.close(NOW + ADDRESS_SECS);
        assert_eq!((s.files.len(), s.take_gone().len(), s.in_bucket), (1, n as usize - 1, MAX_SEALED));
        s.close(NOW + 100 + ADDRESS_SECS);
        assert_eq!((s.files.len(), s.take_gone(), s.in_bucket, s.takes.len()), (0, vec![id(0)], 0, 0));
        // What was uploaded very slowly is deleted too, unless the name is in use again.
        assert!(s.expect_file(id(1), MAX_SEALED, 1, 7, NOW + AGAIN_SECS));
        s.close(NOW + 100 + ADDRESS_SECS + AGAIN_SECS);
        let again = s.take_gone();
        assert!(again.len() == n as usize - 1 && !again.contains(&id(1)));

        // Asking again and again for a file that never comes does not hide it.
        for t in (0..9 * CALLER_SECS).step_by(100) {
            let now = NOW + 2 * CALLER_SECS + t;
            assert!(s.expect_file(id(5000), MAX_SEALED, 1, 9, now));
            s.looked(&id(5000), Some(false), now);
            s.forget_callers(now);
            let all = MAX_SEALED;
            assert_eq!(s.takes[&9], Takes { stored: all, recent: all, unseen: all, promises: 1, ..Default::default() });
        }
        // Nor does it keep the file any longer, also if everyone had it in between.
        let end = NOW + 2 * CALLER_SECS + LIFETIME;
        for t in (9 * CALLER_SECS..2 * LIFETIME).step_by(100) {
            let now = NOW + 2 * CALLER_SECS + t;
            if now >= end {
                break;
            }
            assert_eq!(s.expect_file(id(5000), MAX_SEALED, 1, 9, now), now + ADDRESS_SECS <= end);
            s.done(&id(5000), now);
            s.close(now);
        }
        s.close(end);
        assert!(s.files.is_empty() && s.takes.is_empty() && s.in_bucket == 0);
    }

    /// As the relay does it every 30 seconds.
    fn sweep(s: &mut Store, now: u64, is_there: impl Fn(&Name) -> bool) -> Vec<Name> {
        let all = s.to_look(now, 300);
        for id in &all {
            s.looked(id, Some(is_there(id)), now);
        }
        s.close(now);
        if now % 600 == 0 {
            s.clean(now);
            s.forget_callers(now);
        }
        all
    }

    #[test]
    fn one_patient_caller_cannot_fill_the_relay() {
        let id = |n: u32| -> Name { [&n.to_be_bytes()[..], &[0; 12]].concat().try_into().unwrap() };
        let mut s = Store::new(1 << 20);
        s.max_bucket = 1 << 30;
        let (mut n, mut raw) = (0, packet(5));
        for t in (0..10 * 86400).step_by(30) {
            let now = NOW + t;
            while s.expect_file(id(n), MAX_SEALED, 1, 7, now) {
                n += 1;
            }
            if t % 90 == 0 {
                for i in 0..n {
                    s.expect_file(id(i), MAX_SEALED, 1, 7, now);
                }
            }
            sweep(&mut s, now, |_| true);
            assert!(s.in_bucket <= s.max_bucket / STORED_PART);
            assert!(s.files.values().all(|f| f.at + LIFETIME > now), "nothing stays longer");
        }
        // The same with packets.
        let mut n = 0u32;
        loop {
            raw[30..34].copy_from_slice(&n.to_be_bytes());
            raw[6..10].copy_from_slice(&n.to_be_bytes());
            if !s.put_from(Some(7), id(n), raw.clone(), NOW) {
                break;
            }
            n += 1;
        }
        assert_eq!(s.bytes, s.max_bytes / MEMORY_PART / 192 * 192);
        raw[6] = 99;
        assert!(s.put_from(Some(8), id(n), raw, NOW), "others can still write");
        // And with closed phones.
        let names: Vec<Name> = (0..MAX_PUSH_NAMES as u32 / 80).map(id).collect();
        let more = (0..99).filter(|t| s.push_from(Some(7), &[*t; 32], &names, NOW)).count();
        assert_eq!(more, 10);
        assert!(s.push_from(Some(7), &[0; 32], &names, NOW), "instead of its own");
        assert!(s.push_from(Some(8), &[200; 32], &names, NOW));
        s.clean(NOW + 20 * 86400);
        assert!(s.takes.is_empty() && s.bytes == 0);
    }

    #[test]
    fn promises_do_not_hide_what_others_upload() {
        let id = |n: u32| -> Name { [&n.to_be_bytes()[..], &[0; 12]].concat().try_into().unwrap() };
        let mut s = Store::new(MAX_BYTES);
        s.max_bucket = 1 << 30;
        let mut n = 0;
        for who in 0..4 {
            while s.expect_file(id(n), PIECE + 16, 1, who, NOW) {
                n += 1;
            }
        }
        assert_eq!(n as usize, 4 * MAX_PROMISES);
        let real = |i: &Name| i[0] == 9;
        for i in 0..20 {
            assert!(s.expect_file(id((9 << 24) + i), PIECE + 16, 1, 100 + u64::from(i), NOW));
        }
        let mut seen = 0;
        for t in (30..1200).step_by(30) {
            for i in 0..n {
                s.expect_file(id(i), PIECE + 16, 1, 0, NOW + t);
            }
            seen += sweep(&mut s, NOW + t, real).iter().filter(|i| real(i)).count();
        }
        assert_eq!(seen, 20);
    }

    #[test]
    fn a_restart_forgets_what_was_over_and_keeps_what_was_sent_again() {
        let dir = std::env::temp_dir().join(format!("relay-over-{}", std::process::id()));
        let mut s = Store::open(&dir, MAX_BYTES, NOW).unwrap();
        for i in [1, 2] {
            assert!(s.expect_file([i; 16], PIECE + 16, 1, 7, NOW));
            s.done(&[i; 16], NOW + 1);
        }
        assert!(s.expect_file([2; 16], PIECE + 16, 1, 7, NOW + 2));
        let mut s = Store::open(&dir, MAX_BYTES, NOW + 3).unwrap();
        assert!(s.is_in_bucket(&[1; 16]).is_none() && s.is_in_bucket(&[2; 16]) == Some(true));
        assert_eq!(s.in_bucket, PIECE + 16);
        assert!(s.take_gone().contains(&[1; 16]));
        std::fs::remove_dir_all(dir).unwrap();
    }
}
