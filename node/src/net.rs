//! Turns the engine's internet work into plain requests to one relay. See
//! `relay/src/lib.rs` for the addresses.

use crate::{Action, Job, NET_EVERY_SECS, Node, hex};
use mesh_core::Net;
use mesh_core::attachment::BlobId;
use mesh_core::crypto::{PacketId, Token, id_of};
use rand::{RngCore, rngs::OsRng};

/// The relay takes 4096 names in one wait. Nobody needs more, but see `wait_for_news`.
const MAX_MAILBOXES: usize = 3000;
const MAX_NAMES: usize = 4000;
/// The relay answers after 230 seconds at the latest. Longer than that and the
/// connection is dead, as happens when a phone changes networks.
const DEAD_SECS: u64 = 270;
const MAX_PAUSE_SECS: u64 = 60;

/// One request that the relay holds until something arrives, in place of
/// asking again and again.
pub(crate) struct Wait {
    /// Made up at each start, so the relay can drop this phone's older wait.
    phone: [u8; 8],
    request: Option<u64>,
    asked_at: u64,
    since: u64,
    mailboxes: Vec<[u8; 16]>,
    ids: Vec<PacketId>,
    fails: u32,
    not_before: u64,
}

impl Wait {
    pub(crate) fn new() -> Self {
        let mut phone = [0; 8];
        OsRng.fill_bytes(&mut phone);
        Self { phone, request: None, asked_at: 0, since: 0, mailboxes: vec![], ids: vec![], fails: 0, not_before: 0 }
    }

    /// Asks anew at the next chance.
    pub(crate) fn give_up(&mut self) {
        (self.request, self.fails, self.not_before) = (None, 0, 0);
    }

    /// Forgets the one that is out. Its answer is still read if it comes.
    pub(crate) fn stop(&mut self) {
        self.request = None;
    }
}

/// Days ahead for which the relay may wake this phone, if nobody opens the app.
const PUSH_DAYS: u64 = 14;

/// What the relay needs to wake this phone through Apple. The phone gives the
/// token anew at each start, so nothing of this is stored.
#[derive(Default)]
pub(crate) struct Push {
    /// None until the phone says.
    token: Option<Vec<u8>>,
    /// Whether the person wants to be woken.
    on: bool,
    /// What the relay was last told. None if it may not have heard.
    told: Option<Vec<[u8; 16]>>,
    asked: Option<(u64, Vec<[u8; 16]>)>,
    not_before: u64,
    works: bool,
}

impl Push {
    /// Whether the relay wakes this phone for what comes over the internet.
    pub(crate) fn works(&self) -> bool {
        self.works
    }

    /// For a relay that does not know this phone yet.
    pub(crate) fn forget(&mut self) {
        *self = Self { token: self.token.take(), on: self.on, ..Self::default() };
    }

    pub(crate) fn set(&mut self, token: Option<Vec<u8>>, on: bool) {
        if (&self.token, self.on) != (&token, on) {
            *self = Self { token, on, ..Self::default() };
        }
    }
}

impl Node {
    /// Tells the relay which mailboxes to watch for this phone, whenever
    /// that changes.
    pub(crate) fn ask_for_waking(&mut self, now: u64) -> Option<Action> {
        if self.push.token.is_none() || now < self.push.not_before {
            return None;
        }
        let today = now / 86400;
        let days = today.saturating_sub(1)..=today + PUSH_DAYS;
        let mut all = if self.push.on { self.engine.mailboxes(days) } else { vec![] };
        // With very many contacts, fewer days ahead.
        all.truncate(MAX_NAMES);
        if self.push.told.as_ref() == Some(&all) {
            return None;
        }
        self.tell_waking(all, now)
    }

    /// Before everything is deleted here.
    pub(crate) fn stop_waking(&mut self, now: u64) -> Option<Action> {
        self.tell_waking(vec![], now)
    }

    /// Everything from here on goes to `url`. The last relay hears only that it
    /// need not wake this phone any more, and its late answers are ignored.
    pub(crate) fn use_relay(&mut self, url: Option<String>, now: u64) -> Option<Action> {
        if url == self.state.relay {
            return None;
        }
        let bye = self.stop_waking(now);
        self.requests.retain(|_, j| !matches!(j, Job::Net(_) | Job::Wait | Job::File { .. } | Job::Push));
        self.wait = Wait::new();
        self.push.forget();
        self.engine.on_new_relay(now);
        self.state.relay = url;
        bye
    }

    fn tell_waking(&mut self, mailboxes: Vec<[u8; 16]>, now: u64) -> Option<Action> {
        let (relay, token) = (self.state.relay.as_ref()?, self.push.token.as_ref()?);
        let id = self.next_request;
        self.next_request += 1;
        let body = [&[token.len() as u8][..], token, &mailboxes.concat()].concat();
        let a = Action::Http { id, method: "POST", url: format!("{relay}/p"), body, tor: self.state.tor };
        self.requests.insert(id, Job::Push);
        // If no answer comes, the next try is after this.
        (self.push.told, self.push.asked, self.push.not_before) = (None, Some((id, mailboxes)), now + DEAD_SECS);
        Some(a)
    }

    fn on_waking(&mut self, id: u64, ok: bool, now: u64) {
        let p = &mut self.push;
        let Some((_, told)) = p.asked.take_if(|a| a.0 == id) else { return };
        // No network, or a relay that cannot do it. Asks again later.
        p.not_before = if ok { 0 } else { now + 15 * 60 };
        p.works = ok && !told.is_empty();
        p.told = ok.then_some(told);
    }

    /// Takes the questions about mailboxes and receipts out of `jobs`, and
    /// asks them in one request that the relay holds, unless one is already out.
    pub(crate) fn wait_for_news(&mut self, jobs: &mut Vec<Net>, now: u64) -> Option<Action> {
        let (mut mailboxes, mut ids) = (vec![], vec![]);
        jobs.retain_mut(|j| match j {
            Net::Fetch { mailboxes: m } if mailboxes.len() + m.len() <= MAX_MAILBOXES => {
                mailboxes.append(m);
                false
            }
            Net::Check { id } => {
                ids.push(*id);
                false
            }
            _ => true,
        });
        // With hundreds of contacts, the rest goes the old way.
        ids.truncate(MAX_NAMES - mailboxes.len());
        let w = &mut self.wait;
        let covered = mailboxes == w.mailboxes && ids.iter().all(|i| w.ids.contains(i));
        if w.request.is_some() && covered && now < w.asked_at + DEAD_SECS {
            return None;
        }
        if now < w.not_before {
            return None;
        }
        if mailboxes.iter().any(|m| !w.mailboxes.contains(m)) {
            // A new mailbox may hold something older than the last news.
            w.since = 0;
        }
        (w.mailboxes, w.ids) = (mailboxes, ids);
        self.ask_for_news(now)
    }

    fn ask_for_news(&mut self, now: u64) -> Option<Action> {
        let relay = self.state.relay.as_ref()?;
        let w = &mut self.wait;
        if w.mailboxes.is_empty() {
            return None;
        }
        let count = (w.mailboxes.len() as u16).to_be_bytes();
        let body = [&w.phone[..], &w.since.to_be_bytes(), &count, &w.mailboxes.concat(), &w.ids.concat()].concat();
        let id = self.next_request;
        self.next_request += 1;
        (w.request, w.asked_at) = (Some(id), now);
        self.requests.insert(id, Job::Wait);
        Some(Action::Http { id, method: "POST", url: format!("{relay}/w"), body, tor: self.state.tor })
    }

    fn on_news(&mut self, id: u64, body: Option<&[u8]>, now: u64) -> Vec<Action> {
        let is_newest = self.wait.request == Some(id);
        if is_newest {
            self.wait.request = None;
        }
        let Some((since, mut rest)) = body.and_then(|b| b.split_first_chunk::<8>()) else {
            if is_newest {
                self.wait.not_before = now + (5 << self.wait.fails.min(4)).min(MAX_PAUSE_SECS);
                self.wait.fails += 1;
            }
            return vec![];
        };
        let is_empty = rest.is_empty();
        let (mut out, mut events) = (vec![], vec![]);
        while let Some((n, more)) = rest.split_first_chunk::<2>() {
            let n = u16::from_be_bytes(*n) as usize;
            let Some((data, more)) = more.split_at_checked(if n == 0 { 16 } else { n }) else { break };
            rest = more;
            if n == 0 {
                let token: Token = data.try_into().expect("16 bytes");
                self.wait.ids.retain(|i| *i != id_of(&token));
                let (o, e) = self.engine.on_token(token);
                out.extend(o);
                events.extend(e);
            } else {
                events.extend(self.engine.on_fetched(data, now));
            }
        }
        let mut actions = self.finish_via(out, events, now, Some("internet"));
        if is_newest {
            self.wait.fails = 0;
            self.wait.since = u64::from_be_bytes(*since);
            // An older one is still out, so that one reached the relay last and ended this one.
            let was_overtaken = self.requests.values().any(|j| matches!(j, Job::Wait));
            if !is_empty {
                // A message about a photo has come, so fetch the photo now. This
                // also asks for what is next.
                actions.extend(self.exchange(now));
            } else if now < self.wait.asked_at + 60 && !was_overtaken {
                // Something on the way does not let the relay hold on to it.
                self.wait.not_before = now + NET_EVERY_SECS;
            } else {
                actions.extend(self.ask_for_news(now));
            }
        }
        actions
    }

    /// Lets the relay delete a file that is now stored here.
    fn say_done(&mut self, file: &BlobId) -> Option<Action> {
        let url = format!("{}/d", self.state.relay.as_ref()?);
        let id = self.next_request;
        self.next_request += 1;
        self.requests.insert(id, Job::Done);
        Some(Action::Http { id, method: "POST", url, body: file.to_vec(), tor: self.state.tor })
    }

    /// The relay said where: in its bucket, or with the relay itself.
    fn move_file(&mut self, to: BlobId, is_upload: bool, place: &[u8]) -> Option<Action> {
        let place = std::str::from_utf8(place).ok()?;
        let url = match place.strip_prefix('/') {
            Some(path) => format!("{}/{path}", self.state.relay.as_ref()?),
            None if place.starts_with("https://") => place.into(),
            None => return None,
        };
        let (method, body) = if is_upload { ("PUT", self.engine.upload_data(&to)?.clone()) } else { ("GET", vec![]) };
        let id = self.next_request;
        self.next_request += 1;
        self.requests.insert(id, Job::File { id: to, is_upload });
        Some(Action::Http { id, method, url, body, tor: self.state.tor })
    }

    fn on_file(&mut self, id: BlobId, is_upload: bool, body: Option<&[u8]>, now: u64) -> Vec<Action> {
        match (is_upload, body) {
            (true, Some(_)) => {
                self.engine.on_uploaded(&id);
                // The message about it can go now.
                self.exchange(now)
            }
            (true, None) => {
                self.engine.on_upload_failed(&id, now);
                vec![]
            }
            (false, Some(data)) => {
                let Some(e) = self.engine.on_downloaded(&id, data, now) else { return vec![] };
                let mut actions = self.finish_via(vec![], vec![e], now, Some("internet"));
                // After the actions that store it here.
                actions.extend(self.say_done(&id));
                actions
            }
            (false, None) => {
                self.engine.on_download_failed(&id, now);
                vec![]
            }
        }
    }

    pub(crate) fn request(&mut self, job: Net) -> Option<Action> {
        let relay = self.state.relay.as_ref()?;
        let (method, path, body) = match &job {
            Net::Post { mailbox, raw, alert, .. } => ("PUT", format!("m/{}{}", hex(mailbox), if *alert { "?alert" } else { "" }), raw.clone()),
            Net::Fetch { mailboxes } => ("POST", "m".into(), mailboxes.concat()),
            Net::Check { id } => ("GET", format!("r/{}", hex(id)), vec![]),
            Net::Release { token } => ("POST", "r".into(), token.to_vec()),
            // First where to. Then comes `move_file`.
            Net::Upload { id, size, readers } => ("POST", format!("u/{}", hex(id)), [&(*size as u32).to_be_bytes()[..], &[*readers]].concat()),
            Net::Download { id } => ("GET", format!("l/{}", hex(id)), vec![]),
        };
        let id = self.next_request;
        self.next_request += 1;
        let url = format!("{relay}/{path}");
        self.requests.insert(id, Job::Net(job));
        Some(Action::Http { id, method, url, body, tor: self.state.tor })
    }

    /// `body` is `None` if there was no answer or its status was not 200.
    pub fn on_http(&mut self, id: u64, body: Option<&[u8]>, now: u64) -> Vec<Action> {
        let job = match self.requests.remove(&id) {
            Some(Job::Net(j)) => j,
            Some(Job::Name(j)) => return self.on_directory(j, body, now),
            Some(Job::Wait) => return self.on_news(id, body, now),
            Some(Job::Move(session, j)) => return self.on_moving(session, j, body, now),
            Some(Job::Done) => return vec![],
            Some(Job::Push) => {
                self.on_waking(id, body.is_some(), now);
                return vec![];
            }
            Some(Job::File { id, is_upload }) => return self.on_file(id, is_upload, body, now),
            None => return vec![],
        };
        let Some(body) = body else {
            match job {
                Net::Upload { id, .. } => self.engine.on_upload_failed(&id, now),
                Net::Download { id } => self.engine.on_download_failed(&id, now),
                Net::Post { id, .. } => self.engine.on_post_failed(id, now),
                _ => {}
            }
            return vec![];
        };
        let (mut out, mut events) = (vec![], vec![]);
        match job {
            Net::Post { id, .. } => {
                events.extend(self.engine.on_posted(id));
                // Once all are there, ask at once to hear when they arrive.
                if !self.requests.values().any(|j| matches!(j, Job::Net(Net::Post { .. }))) {
                    let mut actions = self.finish(out, events, now);
                    actions.extend(self.exchange(now));
                    return actions;
                }
            }
            Net::Fetch { .. } => {
                let mut rest = body;
                while let Some((n, more)) = rest.split_first_chunk::<2>() {
                    let Some((raw, more)) = more.split_at_checked(u16::from_be_bytes(*n) as usize) else { break };
                    events.extend(self.engine.on_fetched(raw, now));
                    rest = more;
                }
            }
            Net::Check { .. } => {
                if let Ok(token) = body.try_into() {
                    let (o, e) = self.engine.on_token(token);
                    out = o;
                    events.extend(e);
                }
            }
            Net::Upload { id, .. } | Net::Download { id } => return self.move_file(id, matches!(job, Net::Upload { .. }), body).into_iter().collect(),
            Net::Release { .. } => {}
        }
        self.finish_via(out, events, now, Some("internet"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_wait_that_was_overtaken_is_asked_again_at_once() {
        for other in [true, false] {
            let mut n = Node::create("Asha", [1; 32]);
            n.state.relay = Some("http://relay".into());
            (n.wait.mailboxes, n.wait.request, n.wait.asked_at) = (vec![[1; 16]], Some(900), 1000);
            if other {
                n.requests.insert(899, Job::Wait);
            }
            let asked = n.on_news(900, Some(&[0; 8]), 1001);
            assert_eq!(asked.iter().filter(|a| matches!(a, Action::Http { url, .. } if url.ends_with("/w"))).count(), usize::from(other));
            assert_eq!(n.wait.not_before, if other { 0 } else { 1001 + NET_EVERY_SECS });
        }
    }
}
