//! A storage bucket that speaks S3. Phones send files to it and fetch them
//! from it directly, with addresses that the relay signs for one file each.

use hmac::{Hmac, Mac};
use md5::Md5;
use sha2::{Digest, Sha256};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::time::Duration;

/// How long a signed address works.
const SECS: u64 = 3600;
/// For uploads it is shorter, because the room is kept free until then.
const UPLOAD: u64 = crate::store::UPLOAD_SECS - 300;

pub struct Bucket {
    host: String,
    region: String,
    key: String,
    secret: String,
    gone: Sender<String>,
}

fn hmac(key: &[u8], data: &str) -> Vec<u8> {
    let mut m = Hmac::<Sha256>::new_from_slice(key).expect("any length");
    m.update(data.as_bytes());
    m.finalize().into_bytes().to_vec()
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|b| format!("{b:02x}")).collect()
}

/// `20130524T000000Z`
fn stamp(now: u64) -> String {
    // Howard Hinnant's days-to-date.
    let z = (now / 86400) as i64 + 719_468;
    let era = z / 146_097;
    let doe = z % 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let (d, m) = (doy - (153 * mp + 2) / 5 + 1, if mp < 10 { mp + 3 } else { mp - 9 });
    let y = yoe + era * 400 + i64::from(m <= 2);
    format!("{y:04}{m:02}{d:02}T{:02}{:02}{:02}Z", now / 3600 % 24, now / 60 % 60, now % 60)
}

impl Bucket {
    /// From BUCKET, ENDPOINT, REGION, ACCESS_KEY_ID and SECRET_ACCESS_KEY.
    pub fn read(get: impl Fn(&str) -> Option<String>) -> Option<Self> {
        let must = |k: &str| get(k).unwrap_or_else(|| panic!("{k} is missing"));
        let bucket = get("BUCKET")?;
        let host = must("ENDPOINT").trim_start_matches("https://").trim_end_matches('/').to_string();
        let (gone, work) = channel();
        let b = Self { host: format!("{bucket}.{host}"), region: must("REGION"), key: must("ACCESS_KEY_ID"), secret: must("SECRET_ACCESS_KEY"), gone };
        std::thread::spawn(move || delete(&work));
        Some(b)
    }

    fn sign(&self, method: &str, path: &str, query: &str, length: Option<usize>, secs: u64, now: u64) -> String {
        let (time, headers) = (stamp(now), if length.is_some() { "content-length;host" } else { "host" });
        let scope = format!("{}/{}/s3/aws4_request", &time[..8], self.region);
        let credential = format!("{}/{scope}", self.key).replace('/', "%2F");
        let mut q = format!(
            "X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential={credential}&X-Amz-Date={time}&X-Amz-Expires={secs}&X-Amz-SignedHeaders={}",
            headers.replace(';', "%3B")
        );
        if !query.is_empty() {
            q = format!("{q}&{query}=");
        }
        let length = length.map_or_else(String::new, |n| format!("content-length:{n}\n"));
        let request = format!("{method}\n{path}\n{q}\n{length}host:{}\n\n{headers}\nUNSIGNED-PAYLOAD", self.host);
        let text = format!("AWS4-HMAC-SHA256\n{time}\n{scope}\n{}", hex(&Sha256::digest(request)));
        let key = [&self.region, "s3", "aws4_request"].iter().fold(hmac(format!("AWS4{}", self.secret).as_bytes(), &time[..8]), |k, part| hmac(&k, part));
        format!("https://{}{path}?{q}&X-Amz-Signature={}", self.host, hex(&hmac(&key, &text)))
    }

    /// Takes exactly `size` bytes, because the length is signed too.
    pub fn upload(&self, name: &str, size: usize, now: u64) -> String {
        self.sign("PUT", &format!("/f/{name}"), "", Some(size), UPLOAD, now)
    }

    pub fn download(&self, name: &str, now: u64) -> String {
        self.sign("GET", &format!("/f/{name}"), "", None, SECS, now)
    }

    /// Whether each of these was uploaded. None if the bucket did not say.
    pub fn look(&self, names: &[String], now: u64) -> Vec<Option<bool>> {
        let web = agent();
        let look = |n: &String| match web.head(self.sign("HEAD", &format!("/f/{n}"), "", None, SECS, now)).call() {
            Ok(_) => Some(true),
            Err(ureq::Error::StatusCode(404)) => Some(false),
            Err(e) => {
                eprintln!("the bucket did not say whether a file is there: {e}");
                None
            }
        };
        names.iter().map(look).collect()
    }

    /// In its own time, on another thread.
    pub fn delete(&self, name: &str, now: u64) {
        let _ = self.gone.send(self.sign("DELETE", &format!("/f/{name}"), "", None, SECS, now));
    }

    /// Should the relay ever lose track of a file, the bucket itself deletes it.
    pub fn expire_after(&self, days: u32, now: u64) -> bool {
        let rule = format!("<LifecycleConfiguration><Rule><ID>old</ID><Filter><Prefix></Prefix></Filter><Status>Enabled</Status><Expiration><Days>{days}</Days></Expiration></Rule></LifecycleConfiguration>");
        let md5 = base64(&Md5::digest(&rule));
        let url = self.sign("PUT", "/", "lifecycle", None, SECS, now);
        agent().put(url).header("content-md5", md5).send(&rule).is_ok()
    }
}

fn base64(b: &[u8]) -> String {
    const A: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::new();
    for c in b.chunks(3) {
        let n = c.iter().fold(0u32, |n, b| n << 8 | u32::from(*b)) << (8 * (3 - c.len()));
        out.extend((0..4).map(|i| if i > c.len() { '=' } else { A[(n >> (18 - 6 * i) & 63) as usize] as char }));
    }
    out
}

fn agent() -> ureq::Agent {
    ureq::Agent::config_builder().timeout_global(Some(Duration::from_secs(20))).build().into()
}

fn delete(work: &Receiver<String>) {
    let web = agent();
    for url in work {
        if web.delete(url).call().is_err() {
            // It goes when it expires.
            eprintln!("could not delete a file from the bucket");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The example in Amazon's own documentation of signed addresses.
    #[test]
    fn signs_like_the_documentation() {
        let b = Bucket {
            host: "examplebucket.s3.amazonaws.com".into(),
            region: "us-east-1".into(),
            key: "AKIAIOSFODNN7EXAMPLE".into(),
            secret: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY".into(),
            gone: channel().0,
        };
        let url = b.sign("GET", "/test.txt", "", None, 86400, 1_369_353_600);
        assert!(url.ends_with("X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404"), "{url}");
        assert_eq!(base64(b"hell"), "aGVsbA==");
        assert_eq!(stamp(1_798_817_045), "20270101T152405Z");
    }
}
