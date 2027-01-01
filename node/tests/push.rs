//! Closed iPhones are woken: two phones, a real relay, and a stand-in for Apple.

use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD as B64};
use hyper::{Request, Response, body::Incoming, service::service_fn};
use hyper_util::rt::{TokioExecutor, TokioIo};
use mesh_node::{Action, Node};
use mesh_relay::push::Apple;
use p256::ecdsa::{Signature, SigningKey, signature::Verifier};
use p256::pkcs8::{EncodePrivateKey, LineEnding};
use serde_json::{Value, json};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

type Notices = Arc<Mutex<Vec<(String, Vec<(String, String)>, String)>>>;

/// Knows only tokens that end in `knows`. Says the app is gone for those in 99.
fn apple(knows: &'static str) -> (String, Notices) {
    let notices: Notices = Arc::default();
    let (n, l) = (notices.clone(), std::net::TcpListener::bind("127.0.0.1:0").unwrap());
    let url = format!("http://{}", l.local_addr().unwrap());
    l.set_nonblocking(true).unwrap();
    std::thread::spawn(move || {
        tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap().block_on(async move {
            let l = tokio::net::TcpListener::from_std(l).unwrap();
            while let Ok((s, _)) = l.accept().await {
                let n = n.clone();
                let answer = service_fn(move |r: Request<Incoming>| {
                    let n = n.clone();
                    async move {
                        let path = r.uri().path().to_string();
                        let heads = r.headers().iter().map(|(k, v)| (k.to_string(), v.to_str().unwrap().to_string())).collect();
                        let body = http_body_util::BodyExt::collect(r.into_body()).await.unwrap().to_bytes();
                        let (code, why) = if path.ends_with("99") {
                            (410, r#"{"reason":"Unregistered"}"#)
                        } else if path.ends_with(knows) {
                            (200, "")
                        } else {
                            (400, r#"{"reason":"BadDeviceToken"}"#)
                        };
                        n.lock().unwrap().push((path, heads, String::from_utf8(body.to_vec()).unwrap()));
                        let mut r = Response::new(why.to_string());
                        *r.status_mut() = hyper::StatusCode::from_u16(code).unwrap();
                        Ok::<_, std::convert::Infallible>(r)
                    }
                });
                tokio::spawn(hyper::server::conn::http2::Builder::new(TokioExecutor::new()).serve_connection(TokioIo::new(s), answer));
            }
        })
    });
    (url, notices)
}

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs()
}

struct Phone {
    node: Node,
    events: Vec<Value>,
    asked: Vec<String>,
}

impl Phone {
    fn new(name: &str, key: u8, relay: &str) -> Self {
        let mut p = Self { node: Node::create(name, [key; 32]), events: vec![], asked: vec![] };
        p.node.can_wait = false;
        p.cmd(json!({"cmd": "set_relay", "url": relay}));
        p
    }

    fn run(&mut self, actions: Vec<Action>) -> Value {
        let (mut queue, mut reply) = (std::collections::VecDeque::from(actions), Value::Null);
        while let Some(a) = queue.pop_front() {
            match a {
                Action::Http { id, method, url, body, .. } => {
                    self.asked.push(url.clone());
                    let r = match method {
                        "GET" => ureq::get(&url).call(),
                        "PUT" => ureq::put(&url).send(&body[..]),
                        _ => ureq::post(&url).send(&body[..]),
                    };
                    let answer = r.ok().and_then(|mut r| r.body_mut().read_to_vec().ok());
                    queue.extend(self.node.on_http(id, answer.as_deref(), now()));
                }
                Action::Event(v) => self.events.push(v),
                Action::Reply(v) => reply = v,
                _ => {}
            }
        }
        reply
    }

    fn cmd(&mut self, c: Value) -> Value {
        let a = self.node.command(&c, now());
        let r = self.run(a);
        assert!(r["error"].is_null(), "{c}: {r}");
        r["ok"].clone()
    }

    /// `later` seconds from now, so each tick asks the relay.
    fn tick(&mut self, later: u64) {
        let a = self.node.tick(now() + later, true);
        self.run(a);
    }
}

fn until(notices: &Notices, n: usize) {
    let end = Instant::now() + Duration::from_secs(5);
    while notices.lock().unwrap().len() < n {
        assert!(Instant::now() < end, "{} of {n} notices", notices.lock().unwrap().len());
        std::thread::sleep(Duration::from_millis(5));
    }
}

#[test]
fn a_closed_iphone_hears_of_a_message_and_apple_learns_nothing_else() {
    let (store, test) = (apple("01"), apple("02"));
    let key = SigningKey::random(&mut rand::rngs::OsRng);
    let pem = key.to_pkcs8_pem(LineEnding::LF).unwrap().replace('\n', " ");
    let apns = Apple::new(&pem, "KEYID", "TEAM", "app.test", vec![store.0, test.0]).unwrap();
    let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let relay = format!("http://{}", l.local_addr().unwrap());
    let options = mesh_relay::Options { apple: Some(Arc::new(apns)), ..Default::default() };
    std::thread::spawn(move || mesh_relay::serve(l, Default::default(), now, options));

    let (mut asha, mut ben) = (Phone::new("Ashalata", 1, &relay), Phone::new("Benjamin", 2, &relay));
    let card = asha.cmd(json!({"cmd": "invite"}))["card"].clone();
    let answer = ben.cmd(json!({"cmd": "accept", "card": card}))["card"].clone();
    let friend = asha.cmd(json!({"cmd": "finish", "card": answer}))["contact"].clone();
    let token = |last: &str| "ab".repeat(31) + last;
    ben.cmd(json!({"cmd": "push", "token": token("02"), "on": true}));
    for t in [0, 20, 40] {
        asha.tick(t);
        ben.tick(t);
    }
    assert!(ben.asked.iter().filter(|u| u.ends_with("/p")).count() <= 2, "only when something changed");

    let send = |asha: &mut Phone, text: &str, t| {
        let id = asha.cmd(json!({"cmd": "send", "contact": friend, "text": text}))["msg"].clone();
        asha.tick(t);
        id
    };
    let first = send(&mut asha, "a secret", 60);
    // The first address does not know this phone, as with builds from Xcode.
    until(&store.1, 1);
    until(&test.1, 1);
    let (path, heads, body) = test.1.lock().unwrap()[0].clone();
    assert_eq!(path, format!("/3/device/{}", token("02")));
    assert_eq!(body, r#"{"aps":{"alert":{"title":"New message"},"sound":"default","content-available":1}}"#);
    let head = |k: &str| heads.iter().find(|h| h.0 == k).unwrap().1.clone();
    assert_eq!((head("apns-topic"), head("apns-push-type")), ("app.test".into(), "alert".into()));
    let pass = head("authorization").strip_prefix("bearer ").unwrap().to_string();
    let (text, sig) = pass.rsplit_once('.').unwrap();
    key.verifying_key().verify(text.as_bytes(), &Signature::from_slice(&B64.decode(sig).unwrap()).unwrap()).unwrap();
    let claims: Value = serde_json::from_slice(&B64.decode(text.split('.').nth(1).unwrap()).unwrap()).unwrap();
    assert_eq!(claims["iss"], "TEAM");

    // The app shows no second notice of its own.
    ben.tick(80);
    assert!(ben.events.iter().any(|e| e["text"] == "a secret" && e["pushed"] == true), "{:?}", ben.events);

    // A reaction and a receipt are no reason to wake anyone.
    std::thread::sleep(Duration::from_secs(4));
    asha.cmd(json!({"cmd": "react", "contact": friend, "to": first, "emoji": "👍"}));
    asha.tick(100);
    ben.tick(120);
    asha.tick(140);
    std::thread::sleep(Duration::from_millis(200));
    assert_eq!(test.1.lock().unwrap().len(), 1);

    // Switched off. Then an app that was deleted.
    ben.cmd(json!({"cmd": "push", "token": token("02"), "on": false}));
    ben.tick(160);
    send(&mut asha, "quiet", 180);
    std::thread::sleep(Duration::from_millis(200));
    assert_eq!(test.1.lock().unwrap().len(), 1);
    ben.cmd(json!({"cmd": "push", "token": token("99"), "on": true}));
    ben.tick(200);
    std::thread::sleep(Duration::from_secs(4));
    send(&mut asha, "gone", 220);
    until(&test.1, 2);
    std::thread::sleep(Duration::from_secs(4));
    send(&mut asha, "still gone", 240);
    std::thread::sleep(Duration::from_millis(200));
    assert_eq!(test.1.lock().unwrap().len(), 2, "forgotten after Apple said so");

    // Deleting everything also tells the relay.
    ben.cmd(json!({"cmd": "push", "token": token("02"), "on": true}));
    ben.tick(260);
    let before = ben.asked.len();
    ben.cmd(json!({"cmd": "wipe"}));
    assert!(ben.asked[before..].iter().any(|u| u.ends_with("/p")));
}
