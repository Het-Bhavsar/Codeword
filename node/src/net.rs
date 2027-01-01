//! Turns the engine's internet work into plain requests to one relay. See
//! `relay/src/lib.rs` for the addresses.

use crate::{Action, Job, Node, hex};
use mesh_core::Net;

impl Node {
    pub(crate) fn request(&mut self, job: Net) -> Option<Action> {
        let relay = self.state.relay.as_ref()?;
        let (method, path, body) = match &job {
            Net::Post { mailbox, raw, .. } => ("PUT", format!("m/{}", hex(mailbox)), raw.clone()),
            Net::Fetch { mailboxes } => ("POST", "m".into(), mailboxes.concat()),
            Net::Check { id } => ("GET", format!("r/{}", hex(id)), vec![]),
            Net::Release { token } => ("POST", "r".into(), token.to_vec()),
            Net::PutBlob { id, data } => ("PUT", format!("b/{}", hex(id)), data.clone()),
            Net::GetBlob { id } => ("GET", format!("b/{}", hex(id)), vec![]),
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
            None => return vec![],
        };
        let Some(body) = body else {
            if let Net::PutBlob { id, .. } = job {
                self.engine.on_blob_failed(id);
            }
            return vec![];
        };
        let (mut out, mut events) = (vec![], vec![]);
        match job {
            Net::Post { id, .. } => self.engine.on_posted(id),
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
            Net::GetBlob { id } => events.extend(self.engine.on_blob_fetched(id, body)),
            Net::Release { .. } | Net::PutBlob { .. } => {}
        }
        self.finish_via(out, events, now, Some("internet"))
    }
}
