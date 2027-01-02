//! What the app's screens can ask for.

use crate::{Action, Node, Opened, file_id, hex, is_address, recovery, seal};

/// Between the main phone's answer to a new device and the relay they share,
/// which is in base64 because the app's codes hold no other signs.
const RELAY_MARK: &str = "::";
use base64::{Engine as _, engine::general_purpose::{STANDARD as B64, URL_SAFE_NO_PAD}};
use mesh_core::engine::{GroupId, MAX_BODY};
use mesh_core::{Body, vault::VaultError};
use serde_json::{Value, json};

const PIN_DIGITS: usize = 6;
/// After this many wrong PINs in a row, each further try has to wait.
const FREE_TRIES: u32 = 5;
const LONGEST_WAIT_SECS: u64 = 3600;
/// Of a profile picture in one message. Each passes through other people's
/// phones, so the whole picture is small too.
pub(crate) const PICTURE_PART: usize = 2200;
pub(crate) const PICTURE_PARTS: u64 = 5;
pub(crate) const BIO_BYTES: usize = 480;
/// Someone shown the decoy could otherwise guess the real PIN by changing the
/// decoy's to each possible one.
const PIN_CHANGE_SECS: u64 = 60;

type Bytes = Vec<(u64, Vec<u8>)>;

fn why(e: impl std::fmt::Debug) -> String {
    format!("{e:?}")
}

fn unhex<const N: usize>(s: &str) -> Option<[u8; N]> {
    mesh_core::hex::read(s)
}

fn group_id(s: &str) -> Result<GroupId, String> {
    unhex(s).ok_or("UnknownGroup".into())
}

fn is_pin(s: &str) -> bool {
    s.len() == PIN_DIGITS && s.bytes().all(|b| b.is_ascii_digit())
}

impl Node {
    /// Runs one command from the app. Always gives exactly one `Reply`.
    pub fn command(&mut self, c: &Value, now: u64) -> Vec<Action> {
        self.command_with(c, &[], now)
    }

    /// `file` goes with the command `send_file`.
    pub fn command_with(&mut self, c: &Value, file: &[u8], now: u64) -> Vec<Action> {
        let cmd = c["cmd"].as_str().unwrap_or_default();
        if cmd == "wipe" {
            let stop = self.stop_waking(now);
            return stop.into_iter().chain([Action::Wipe, Action::Reply(json!({"ok": {}}))]).collect();
        }
        let reply = |r: Result<Value, String>| {
            Action::Reply(match r {
                Ok(v) => json!({"ok": v}),
                Err(e) => json!({"error": e}),
            })
        };
        if let Some(r) = self.lock_command(cmd, c, now) {
            let mut actions = self.save(now);
            actions.push(reply(r));
            return actions;
        }
        if cmd == "push" {
            // From the phone itself, also while locked.
            let t = c["token"].as_str().unwrap_or_default();
            let token = mesh_core::hex::read_all(t);
            self.push.set(token.filter(|t| (16..=100).contains(&t.len())), c["on"] == true);
            let mut actions = if self.online { self.exchange(now) } else { vec![] };
            actions.push(reply(Ok(json!({}))));
            return actions;
        }
        if cmd == "woken" {
            // The phone was asleep, so the request that waits may be long dead.
            self.wait.give_up();
            let mut actions = if self.online { self.exchange(now) } else { vec![] };
            actions.push(reply(Ok(json!({}))));
            return actions;
        }
        if cmd == "move_out"
            && let Some(Err(e)) = self.lock_command("check_pin", c, now)
        {
            let mut actions = self.save(now);
            actions.push(reply(Err(e)));
            return actions;
        }
        // The last steps also work while locked, and after a restart.
        let is_open = self.unlocked.is_some() || matches!(cmd, "move_status" | "move_cancel");
        if is_open
            && self.decoy.is_none()
            && let Some((r, mut actions)) = self.move_command(cmd, c, file, now)
        {
            actions.push(reply(r));
            return actions;
        }
        if self.is_still() && !matches!(cmd, "status" | "contacts" | "groups" | "devices" | "names" | "pending" | "helps") {
            return vec![reply(Err("Moving".into()))];
        }
        if let Some((v, out)) = self.help_command(cmd, c, now) {
            let mut actions = self.finish(out, vec![], now);
            actions.push(reply(Ok(v)));
            return actions;
        }
        if self.unlocked.is_none() && cmd != "status" {
            return vec![reply(Err("Locked".into()))];
        }
        if let Some(d) = self.decoy.as_mut() {
            // Everything looks normal, and nothing reaches the real node.
            let mut actions = d.command_with(c, file, now);
            actions.retain(|a| matches!(a, Action::Reply(_)));
            return actions;
        }
        if let Some((r, then)) = self.name_command(cmd, c, now) {
            let mut actions = if cmd == "names" { vec![] } else { self.save(now) };
            actions.extend(then);
            actions.push(reply(r));
            return actions;
        }
        let mut out = vec![];
        let mut then = None;
        let mut result = self.chat_command(cmd, c, file, &mut out, &mut then, now);
        let mut actions = vec![];
        if let ("send_file", Ok(r)) = (cmd, &mut result) {
            // The sender's own copy, kept like a received one.
            let number = self.state.next_event;
            self.state.next_event += 1;
            if let Some(sealed) = seal::seal(&self.state.inbox_public, file) {
                r["stored"] = json!(number);
                actions.push(Action::SaveFile { file: number, sealed });
            }
            actions.extend(self.save_bulk());
        }
        if !matches!(cmd, "status" | "contacts" | "groups" | "pending" | "devices") {
            actions.extend(self.save(now));
        }
        actions.extend(then);
        actions.extend(self.finish(out, vec![], now));
        if self.can_wait && matches!(cmd, "send" | "send_file" | "react" | "edit" | "delete") {
            // Off it goes, without waiting for the next tick.
            actions.extend(self.exchange(now));
        }
        actions.push(reply(result));
        actions
    }

    /// Calls for help work while locked, and for real even with the decoy open.
    /// The name comes from the app, so the decoy does not show the real one.
    fn help_command(&mut self, cmd: &str, c: &Value, now: u64) -> Option<(Value, Bytes)> {
        let text = |k: &str| c[k].as_str().unwrap_or_default();
        let out = match cmd {
            "help_call" => self.engine.call_for_help(c["reason"].as_u64().unwrap_or_default() as u8, text("name"), text("place"), now),
            "help_over" => self.engine.end_call(now),
            "help_come" => unhex(text("call")).map(|id| self.engine.come_to(id, text("name"), now)).unwrap_or_default(),
            "helps" => vec![],
            _ => return None,
        };
        let calls: Vec<Value> = self
            .engine
            .calls_for_help()
            .into_iter()
            .map(|(n, mine, coming)| {
                json!({"id": hex(&n.id), "at": n.at, "reason": n.reason, "name": n.name, "place": n.place,
                    "mine": mine, "coming": coming})
            })
            .collect();
        Some((json!({"calls": calls}), out))
    }

    /// Commands about the PIN and the vault, which work on either slot.
    fn lock_command(&mut self, cmd: &str, c: &Value, now: u64) -> Option<Result<Value, String>> {
        let text = |k: &str| c[k].as_str().unwrap_or_default();
        let done = |r: Result<(), VaultError>| r.map(|_| json!({})).map_err(why);
        if cmd == "unlock" {
            return Some(self.enter_pin(text("pin"), now));
        }
        let (pin, opened) = match cmd {
            "lock" | "check_pin" | "set_pin" | "set_decoy" | "save_chats" | "load_chats" => match self.unlocked.clone() {
                Some(u) => u,
                None => return Some(Err("Locked".into())),
            },
            _ => return None,
        };
        Some(match cmd {
            "lock" if !self.state.has_pin => Err("NoPin".into()),
            "lock" => {
                self.unlocked = None;
                self.decoy = None;
                Ok(json!({}))
            }
            // Guessing here must be as slow as at the lock.
            "check_pin" if now < self.state.try_again_at => Err("Wait".into()),
            "check_pin" if text("pin") == pin => {
                self.state.wrong_pins = 0;
                Ok(json!({}))
            }
            "check_pin" => Err(self.wrong_pin(now)),
            "set_pin" | "set_decoy" if !is_pin(text("pin")) => Err("BadPin".into()),
            "set_pin" if now < self.state.pin_changed_at + PIN_CHANGE_SECS => Err("Wait".into()),
            "set_pin" => {
                self.state.pin_changed_at = now;
                let new = text("pin").to_string();
                let r = self.vault.change_pin(&self.key, &pin, &new);
                if opened.decoy && matches!(r, Err(VaultError::SamePin)) {
                    // Saying so would give away the real PIN.
                    return Some(Ok(json!({})));
                }
                if r.is_ok() {
                    self.vault_changed = true;
                    self.state.has_pin = true;
                    self.unlocked = Some((new, opened));
                }
                done(r)
            }
            "set_decoy" if !self.state.has_pin => Err("NoPin".into()),
            // Doing it would overwrite the real chats, and refusing would show
            // that this is the decoy.
            "set_decoy" if opened.decoy => Ok(json!({})),
            "set_decoy" => {
                let fake = Opened { inbox: seal::new_secret(), decoy: true, chats: String::new() };
                let plain = postcard::to_stdvec(&fake).expect("serializable");
                self.vault_changed = true;
                done(self.vault.set_decoy(&self.key, &pin, text("pin"), &plain))
            }
            "save_chats" => {
                let new = Opened { chats: text("chats").into(), ..opened };
                let plain = postcard::to_stdvec(&new).expect("serializable");
                let r = self.vault.save(&self.key, &pin, &plain);
                if r.is_ok() {
                    self.vault_changed = true;
                    self.unlocked = Some((pin, new));
                }
                done(r)
            }
            _ => Ok(json!({"chats": opened.chats})),
        })
    }

    fn wrong_pin(&mut self, now: u64) -> String {
        self.state.wrong_pins = self.state.wrong_pins.saturating_add(1);
        if let Some(extra) = self.state.wrong_pins.checked_sub(FREE_TRIES) {
            self.state.try_again_at = now + (30u64 << extra.min(10)).min(LONGEST_WAIT_SECS);
        }
        "WrongPin".into()
    }

    fn enter_pin(&mut self, pin: &str, now: u64) -> Result<Value, String> {
        if now < self.state.try_again_at {
            return Err("Wait".into());
        }
        let Some(opened) = self.open_vault(pin) else {
            return Err(self.wrong_pin(now));
        };
        self.state.wrong_pins = 0;
        self.state.try_again_at = 0;
        self.decoy = opened.decoy.then(|| {
            let mut d = Node::create(self.engine.name(), self.key);
            d.state.has_pin = true;
            d.state.recovery = self.state.recovery;
            // Commands that ask for the PIN again work here too.
            d.unlocked.as_mut().expect("new").0 = pin.into();
            Box::new(d)
        });
        self.unlocked = Some((pin.into(), opened));
        Ok(json!({}))
    }

    fn chat_command(&mut self, cmd: &str, c: &Value, file: &[u8], out: &mut Bytes, then: &mut Option<Action>, now: u64) -> Result<Value, String> {
        let text = |k: &str| c[k].as_str().unwrap_or_default();
        let contact = c["contact"].as_u64().unwrap_or_default();
        let members: Vec<u64> = c["members"].as_array().into_iter().flatten().filter_map(Value::as_u64).collect();
        let vanish = c["vanish_secs"].as_u64().map(|v| v as u32);
        Ok(match cmd {
            "status" => json!({
                "links": self.lines.keys().filter(|l| self.engine.is_ready(**l)).count(),
                "carrying": self.engine.carrying(),
                "locked": self.unlocked.is_none(),
                "has_pin": self.state.has_pin,
                "has_recovery": self.state.recovery.is_some(),
                "moving": self.move_status(now),
                "wait_secs": self.state.try_again_at.saturating_sub(now),
                "relay": self.state.relay,
                "tor": self.state.tor,
                // Whether the relay wakes this phone through Apple.
                "woken": self.push.works(),
                "online": self.online,
                "name": self.engine.name(),
                "nearby": self.engine.nearby(),
                // Whether this device belongs to the account of another phone.
                "linked": self.engine.is_linked_device(),
            }),
            // Other devices of this person. The new one shows an `invite`, the
            // main phone answers, and the new one reads that.
            "link_device" => {
                let (id, card) = self.engine.link_device(text("card").trim(), now).map_err(why)?;
                // Both have to use the same relay, or they would never meet on the internet.
                let relay = self.state.relay.as_ref().map(|r| format!("{RELAY_MARK}{}", URL_SAFE_NO_PAD.encode(r))).unwrap_or_default();
                json!({"device": id, "card": card + &relay})
            }
            "finish_link" => {
                let (card, relay) = text("card").trim().split_once(RELAY_MARK).unwrap_or((text("card").trim(), ""));
                let relay = URL_SAFE_NO_PAD.decode(relay).ok().and_then(|r| String::from_utf8(r).ok()).ok_or("BadCard")?;
                if !relay.is_empty() && !is_address(&relay) {
                    return Err("BadCard".into());
                }
                self.engine.finish_link(card, now).map_err(why)?;
                if !relay.is_empty() {
                    *then = self.use_relay(Some(relay), now);
                }
                json!({})
            }
            "devices" => self
                .engine
                .devices()
                .into_iter()
                .map(|d| json!({"id": d.id, "name": d.name, "ready": d.is_ready, "main": d.is_main}))
                .collect(),
            "unlink" => {
                self.engine.unlink(c["device"].as_u64().unwrap_or_default(), now).map_err(why)?;
                json!({})
            }
            "share" => {
                if text("data").len() > MAX_BODY / 2 {
                    return Err("TooLong".into());
                }
                self.engine.share(text("data"), now);
                json!({})
            }
            "send_history" => {
                if self.state.relay.is_none() {
                    return Err("NoRelay".into());
                }
                self.engine.send_history(c["device"].as_u64().unwrap_or_default(), text("chats").as_bytes(), now).map_err(why)?;
                json!({})
            }
            "invite" => json!({"card": self.engine.invite(now).map_err(why)?}),
            "accept" => {
                let (id, card) = self.engine.accept(text("card").trim(), now).map_err(why)?;
                json!({"contact": id, "card": card})
            }
            "finish" => json!({"contact": self.engine.finish(text("card").trim(), now).map_err(why)?}),
            "remove" => {
                self.engine.remove(contact, now).map_err(why)?;
                json!({})
            }
            "contacts" => self
                .engine
                .contacts()
                .map(|(id, n)| json!({"id": id, "name": n, "safety": self.engine.safety_number(id),
                    "quantum": self.engine.key_changes(id).is_some_and(|n| n > 0), "recoverable": self.engine.is_recoverable(id)}))
                .collect(),
            "send" | "send_file" | "react" | "edit" | "delete" | "read" => {
                let to = unhex(text("to"));
                let about = to.ok_or("UnknownMessage");
                let body = if cmd == "send" {
                    Body::Text { text: text("text").into(), reply_to: to }
                } else if cmd == "react" {
                    // An empty one takes the reaction back.
                    Body::Reaction { to: about?, emoji: text("emoji").chars().take(16).collect() }
                } else if cmd == "edit" {
                    Body::Edit { target: about?, text: text("text").into() }
                } else if cmd == "delete" {
                    Body::Delete { target: about? }
                } else if cmd == "read" {
                    Body::Read { up_to: about? }
                } else {
                    // Checked before the file is queued, or it would upload for nothing.
                    if text("caption").len() + text("name").len() + text("mime").len() > MAX_BODY / 2 {
                        return Err("TooLong".into());
                    }
                    if self.state.relay.is_none() {
                        return Err("NoRelay".into());
                    }
                    if c["group"].is_null() && !self.engine.contacts().any(|(id, _)| id == contact) {
                        return Err("UnknownContact".into());
                    }
                    if !c["group"].is_null() {
                        self.engine.reachable(&group_id(text("group"))?).map_err(why)?;
                    }
                    let file = self.engine.attach(text("name"), text("mime"), file, now).map_err(why)?;
                    Body::File { file, caption: text("caption").into() }
                };
                let sent_file = if let Body::File { file, .. } = &body { Some(file_id(file)) } else { None };
                let (id, o) = if c["group"].is_null() {
                    self.engine.send(contact, body, vanish, now)
                } else {
                    self.engine.send_group(group_id(text("group"))?, body, vanish, now)
                }
                .map_err(why)?;
                *out = o;
                json!({"msg": hex(&id), "file": sent_file, "sent_at": now})
            }
            "send_profile" => {
                let (part, of) = (c["part"].as_u64().unwrap_or(0), c["of"].as_u64().unwrap_or(0));
                let picture = B64.decode(text("picture")).map_err(|_| "BadPicture")?;
                if part >= of || of > PICTURE_PARTS || picture.len() > PICTURE_PART || text("bio").len() > BIO_BYTES {
                    return Err("TooBig".into());
                }
                let body = Body::Profile {
                    revision: c["revision"].as_u64().unwrap_or_default() as u32,
                    part: part as u8,
                    of: of as u8,
                    bio: text("bio").into(),
                    pad: vec![0; 800usize.saturating_sub(picture.len())],
                    picture,
                };
                let (id, o) = self.engine.send(contact, body, None, now).map_err(why)?;
                *out = o;
                json!({"msg": hex(&id)})
            }
            "groups" => self
                .engine
                .groups()
                .iter()
                .map(|(id, g)| {
                    let known = self.engine.reachable(id).unwrap_or_default();
                    // Less one for this phone. They must swap cards before
                    // they can read each other.
                    let strangers = g.members.len().saturating_sub(known.len() + 1);
                    json!({"id": hex(id), "name": g.name, "admin": self.engine.is_admin(id),
                        "members": known, "strangers": strangers})
                })
                .collect(),
            "create_group" => {
                let (id, o) = self.engine.create_group(text("name"), &members, now).map_err(why)?;
                *out = o;
                json!({"group": hex(&id)})
            }
            "set_members" => {
                *out = self.engine.set_members(group_id(text("group"))?, &members, now).map_err(why)?;
                json!({})
            }
            "leave_group" => {
                *out = self.engine.leave_group(group_id(text("group"))?, now).map_err(why)?;
                json!({})
            }
            "pending" => {
                let key = self.inbox_key().expect("checked by the caller");
                let open = |s: &Vec<u8>| serde_json::from_slice::<Value>(&seal::open(key, s)?).ok();
                self.state.inbox.iter().filter_map(|(_, s)| open(s)).collect()
            }
            "ack" => {
                let up_to = c["up_to"].as_u64().unwrap_or_default();
                self.state.inbox.retain(|(id, _)| *id > up_to);
                json!({})
            }
            // Shown once. The one before keeps working until this one is kept.
            "new_recovery" if self.engine.is_linked_device() => return Err("NotMain".into()),
            "new_recovery" => {
                let (words, key) = recovery::new_words();
                self.new_recovery = Some(key);
                json!({"words": words})
            }
            "keep_recovery" => {
                let same = recovery::read_words(text("words")).filter(|k| self.new_recovery == Some(*k));
                self.state.recovery = Some(same.ok_or("WrongWords")?);
                self.new_recovery = None;
                self.saved_backup = Default::default();
                json!({})
            }
            "link" => {
                let (url, front, owner) = mesh_core::scan::owner(text("text")).ok_or("NotALink")?;
                json!({"url": url, "front": front, "owner": owner, "warnings": crate::warned(&mesh_core::scan::text(text("text")))})
            }
            "set_relay" => {
                let url = text("url").trim().trim_end_matches('/');
                if !url.is_empty() && !is_address(url) {
                    return Err("BadAddress".into());
                }
                *then = self.use_relay((!url.is_empty()).then(|| url.into()), now);
                json!({})
            }
            "set_tor" => {
                self.state.tor = c["on"] == true;
                json!({})
            }
            _ => return Err("UnknownCommand".into()),
        })
    }

    /// Opens what `SaveFile` stored. `None` while locked.
    pub fn open_file(&self, sealed: &[u8]) -> Option<Vec<u8>> {
        seal::open(self.inbox_key()?, sealed)
    }
}
