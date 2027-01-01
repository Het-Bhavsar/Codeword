//! Wakes closed phones through Apple. The notice is the same for everyone:
//! "New message". Apple learns that a phone got something, and when. It
//! learns neither from whom nor what.

use base64::{Engine as _, engine::general_purpose::STANDARD, engine::general_purpose::URL_SAFE_NO_PAD as B64};
use http_body_util::{BodyExt, Full, Limited};
use hyper::{Request, body::Bytes};
use hyper_rustls::{HttpsConnector, HttpsConnectorBuilder};
use hyper_util::client::legacy::{Client, connect::HttpConnector};
use hyper_util::rt::TokioExecutor;
use p256::ecdsa::{Signature, SigningKey, signature::Signer};
use p256::pkcs8::DecodePrivateKey;
use std::sync::Mutex;
use std::time::Duration;

/// Phones with a build straight from Xcode are known to the second one only.
const HOSTS: [&str; 2] = ["https://api.push.apple.com", "https://api.sandbox.push.apple.com"];
/// Apple wants a new one each hour, and not more often than every 20 minutes.
const SIGNED_SECS: u64 = 45 * 60;
/// Apple drops the notice if the phone was off for longer than messages last.
const KEEP_SECS: u64 = 72 * 3600;
const PATIENCE: Duration = Duration::from_secs(20);
/// What one costs in outgoing traffic, roughly.
pub const COST: usize = 300;
const NOTICE: &str = r#"{"aps":{"alert":{"title":"New message"},"sound":"default","content-available":1}}"#;

#[derive(Debug, PartialEq)]
pub enum Sent {
    Yes,
    /// The app is gone from that phone.
    Gone,
    Failed(u16),
}

pub struct Apple {
    key: SigningKey,
    key_id: String,
    team: String,
    app: String,
    hosts: Vec<String>,
    signed: Mutex<(u64, String)>,
    client: Client<HttpsConnector<HttpConnector>, Full<Bytes>>,
}

impl Apple {
    /// From APNS_KEY (what is in the .p8 file), APNS_KEY_ID, APNS_TEAM and
    /// APNS_APP. None if one is missing, and an error if the key is damaged.
    pub fn read(var: impl Fn(&str) -> Option<String>) -> Result<Option<Self>, &'static str> {
        let (Some(key), Some(id), Some(team), Some(app)) = (var("APNS_KEY"), var("APNS_KEY_ID"), var("APNS_TEAM"), var("APNS_APP")) else {
            return Ok(None);
        };
        Self::new(&key, id.trim(), team.trim(), app.trim(), HOSTS.map(String::from).to_vec()).map(Some)
    }

    pub fn new(key: &str, key_id: &str, team: &str, app: &str, hosts: Vec<String>) -> Result<Self, &'static str> {
        // Pasting into a settings page can lose the line breaks.
        let body: String = key.replace("\\n", "").split("-----").filter(|p| !p.contains("PRIVATE KEY")).collect();
        let body: String = body.chars().filter(|c| !c.is_whitespace()).collect();
        let der = STANDARD.decode(body).map_err(|_| "APNS_KEY is not a .p8 key")?;
        let key = SigningKey::from_pkcs8_der(&der).map_err(|_| "APNS_KEY is not a .p8 key")?;
        // The notice holds no secret that a future computer could dig up.
        #[allow(deprecated)]
        let https = HttpsConnectorBuilder::new()
            .with_provider_and_webpki_roots(rustls::crypto::ring::default_provider())
            .map_err(|_| "no TLS")?
            .https_or_http().enable_http2().build();
        let client = Client::builder(TokioExecutor::new()).http2_only(true).build(https);
        Ok(Self { key, key_id: key_id.into(), team: team.into(), app: app.into(), hosts, signed: Mutex::default(), client })
    }

    fn pass(&self, now: u64) -> String {
        let mut s = self.signed.lock().unwrap();
        if s.1.is_empty() || now >= s.0 + SIGNED_SECS {
            let head = B64.encode(format!(r#"{{"alg":"ES256","kid":"{}"}}"#, self.key_id));
            let claims = B64.encode(format!(r#"{{"iss":"{}","iat":{now}}}"#, self.team));
            let text = format!("{head}.{claims}");
            let sig: Signature = self.key.sign(text.as_bytes());
            *s = (now, format!("{text}.{}", B64.encode(sig.to_bytes())));
        }
        s.1.clone()
    }

    pub async fn send(&self, token: &[u8], now: u64) -> Sent {
        let mut last = Sent::Failed(0);
        for host in &self.hosts {
            last = self.send_to(host, token, now).await;
            if last != Sent::Gone {
                break;
            }
        }
        last
    }

    async fn send_to(&self, host: &str, token: &[u8], now: u64) -> Sent {
        let req = Request::post(format!("{host}/3/device/{}", crate::hex(token)))
            .header("authorization", format!("bearer {}", self.pass(now)))
            .header("apns-topic", &self.app)
            .header("apns-push-type", "alert")
            .header("apns-priority", "10")
            .header("apns-expiration", (now + KEEP_SECS).to_string())
            // A newer one replaces the one on the screen.
            .header("apns-collapse-id", "message")
            .body(Full::new(Bytes::from_static(NOTICE.as_bytes())));
        let Ok(req) = req else { return Sent::Failed(0) };
        let Ok(Ok(r)) = tokio::time::timeout(PATIENCE, self.client.request(req)).await else { return Sent::Failed(0) };
        let code = r.status().as_u16();
        if code == 200 {
            return Sent::Yes;
        }
        let why = match tokio::time::timeout(PATIENCE, Limited::new(r.into_body(), 4096).collect()).await {
            Ok(Ok(b)) => String::from_utf8_lossy(&b.to_bytes()).into_owned(),
            _ => String::new(),
        };
        if code == 410 || why.contains("BadDeviceToken") { Sent::Gone } else { Sent::Failed(code) }
    }
}
