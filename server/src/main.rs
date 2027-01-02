//! A private Codeword server: one program for messages, files and usernames.
//! Only people who have its join code can use it, and it tells nobody else
//! anything. See README.md.

use codeword_directory::{Book, Directory};
use futures::StreamExt;
use mesh_relay::{Budget, Options, Store};
use rand::{RngCore, rngs::OsRng};
use rustls_acme::{AcmeConfig, caches::DirCache};
use serde::{Deserialize, Serialize};
use std::io::{BufRead, IsTerminal, Write};
use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const HELP: &str = "codeword-server: your own private server for Codeword

  codeword-server chat.example.com
      For a computer that the internet can reach under that name. It gets its
      own certificate from Let's Encrypt and listens on port 443.

  codeword-server --behind https://my-pc.example.ts.net
      For a computer at home, or behind another web server. Something else,
      such as Tailscale Funnel or Caddy, has that address and passes requests
      on to 127.0.0.1:8787.

  codeword-server
      Starts again with the same settings.

Options:
  --listen ADDRESS:PORT   where to listen
  --store-mb NUMBER       how much may wait on it at once, 512 if not given
  --data FOLDER           where to keep everything. If not given, the folder
                          codeword-data beside this program
  --agree                 you accept the terms of Let's Encrypt
  --code                  only shows the join code again
  --new-code              makes a new join code. The old one stops working";

/// What is asked once and then kept.
#[derive(Serialize, Deserialize)]
struct Settings {
    /// `https://`, the host and perhaps a port.
    address: String,
    /// Something else does the encryption.
    is_behind: bool,
    key: String,
    /// The person running this accepted the certificate authority's terms.
    has_agreed: bool,
    listen: Option<String>,
    store_mb: usize,
}

#[derive(Default)]
struct Args {
    address: Option<String>,
    is_behind: bool,
    has_agreed: bool,
    listen: Option<String>,
    store_mb: Option<usize>,
    data: Option<PathBuf>,
    only_code: bool,
    new_code: bool,
}

fn args(mut from: impl Iterator<Item = String>) -> Result<Args, String> {
    let mut a = Args::default();
    while let Some(x) = from.next() {
        let mut next = || from.next().ok_or(format!("{x} needs something after it"));
        match x.as_str() {
            "--behind" => a.is_behind = true,
            "--agree" => a.has_agreed = true,
            "--code" => a.only_code = true,
            "--new-code" => a.new_code = true,
            "--listen" => a.listen = Some(next()?),
            "--data" => a.data = Some(next()?.into()),
            "--store-mb" => a.store_mb = Some(next()?.parse().map_err(|_| "--store-mb needs a number")?),
            _ if x.starts_with('-') => return Err(format!("I don't know {x}")),
            _ if a.address.is_some() => return Err("Give one address only".into()),
            _ => a.address = Some(x),
        }
    }
    Ok(a)
}

/// `https://host` or `https://host:port`, in small letters.
fn tidy(address: &str) -> Result<String, String> {
    let a = address.trim().trim_end_matches('/').to_lowercase();
    if a.starts_with("http://") {
        return Err("The address has to start with https://, because phones refuse anything else".into());
    }
    let host = a.strip_prefix("https://").unwrap_or(&a);
    let (name, port) = host.split_once(':').unwrap_or((host, "443"));
    let fits = |c: char| c.is_ascii_alphanumeric() || c == '-' || c == '.';
    if !name.contains('.') || !name.chars().all(fits) || name.starts_with('.') || port.parse::<u16>().is_err() {
        return Err(format!("“{address}” is not an address like chat.example.com"));
    }
    Ok(format!("https://{host}"))
}

fn ask(question: &str) -> Result<String, String> {
    if !std::io::stdin().is_terminal() {
        return Err("Not set up yet. Start it with an address, or see --help".into());
    }
    print!("{question} ");
    let _ = std::io::stdout().flush();
    let mut line = String::new();
    std::io::stdin().lock().read_line(&mut line).map_err(|e| e.to_string())?;
    Ok(line.trim().into())
}

fn is_yes(answer: &str) -> bool {
    matches!(answer.to_lowercase().as_str(), "y" | "yes")
}

fn new_key() -> String {
    let mut b = [0; 16];
    OsRng.fill_bytes(&mut b);
    mesh_relay::hex(&b)
}

/// What is kept, changed by what was typed. Asks for what is still missing.
fn settle(a: &Args, kept: Option<Settings>) -> Result<Settings, String> {
    let mut s = match (kept, &a.address) {
        (Some(s), None) => s,
        (kept, typed) => {
            let (address, is_behind) = match typed {
                Some(t) => (tidy(t)?, a.is_behind),
                None => {
                    println!("Which address will people's phones use? For example chat.example.com.");
                    println!("No address of your own? See “At home” in the README.\n");
                    let address = tidy(&ask("Address:")?)?;
                    let own = ask("Should this program get the certificate for it by itself? If something else already answers at that address, say no. [y/n]")?;
                    (address, !is_yes(&own))
                }
            };
            let key = kept.map_or_else(new_key, |k| k.key);
            Settings { address, is_behind, key, has_agreed: false, listen: None, store_mb: 512 }
        }
    };
    if a.new_code {
        s.key = new_key();
    }
    s.listen = a.listen.clone().or(s.listen);
    s.store_mb = a.store_mb.unwrap_or(s.store_mb);
    s.has_agreed |= a.has_agreed;
    if !s.is_behind && !s.has_agreed {
        println!("The certificate comes from Let's Encrypt, which is free. Its terms: https://letsencrypt.org/repository/");
        s.has_agreed = is_yes(&ask("Do you accept them? [y/n]").map_err(|_| "Read the terms of Let's Encrypt, and add --agree if you accept them")?);
        if !s.has_agreed {
            return Err("Without them there is no certificate. Use --behind with something else that has one".into());
        }
    }
    Ok(s)
}

fn save(file: &Path, text: &str) -> Result<(), String> {
    let mut o = std::fs::OpenOptions::new();
    o.create(true).truncate(true).write(true);
    // The key is in there.
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut o, 0o600);
    o.open(file).and_then(|mut f| f.write_all(text.as_bytes())).map_err(|e| format!("Cannot write {}: {e}", file.display()))
}

/// The code as blocks, white around black as cameras expect it. Windows that
/// have a white background need to be told the colours.
fn picture(code: &str, has_colours: bool) -> Option<String> {
    use qrcode::render::unicode::Dense1x2::{Dark, Light};
    let drawn = qrcode::QrCode::new(code).ok()?.render().dark_color(Light).light_color(Dark).build();
    let (on, off) = if has_colours { ("\x1b[97;40m", "\x1b[0m") } else { ("", "") };
    Some(drawn.lines().map(|l| format!("{on}{l}{off}\n")).collect())
}

fn show(s: &Settings) {
    let code = format!("codeword-server:{}/{}", s.address, s.key);
    // Not into a log. Older windows of Windows would print the colours as text.
    if std::io::stdout().is_terminal() {
        println!("{}", picture(&code, !cfg!(windows)).unwrap_or_default());
    }
    println!("Join code: {code}\n");
    println!("On each phone: Codeword, Settings, Server, Use a private server. Or at the first start.");
    println!("Give it only to people who may use this server.\n");
}

fn listen(at: Option<&str>, is_behind: bool) -> Result<TcpListener, String> {
    let places: &[&str] = match at {
        Some(a) => &[a],
        None if is_behind => &["127.0.0.1:8787"],
        // The first takes both kinds of addresses, where the system allows it.
        None if cfg!(unix) => &["[::]:443", "0.0.0.0:443"],
        None => &["0.0.0.0:443"],
    };
    let mut why = String::new();
    for p in places {
        match TcpListener::bind(p) {
            Ok(l) => return Ok(l),
            Err(e) => {
                why = format!("Cannot listen on {p}: {e}");
                if e.kind() == std::io::ErrorKind::PermissionDenied && cfg!(unix) {
                    why += ". Ports below 1024 need more rights: see the README";
                }
            }
        }
    }
    Err(why)
}

/// Gets certificates, and new ones before they run out.
fn certificates(s: &Settings, data: &Path) -> Result<Arc<rustls::ServerConfig>, String> {
    let provider = Arc::new(rustls::crypto::aws_lc_rs::default_provider());
    let host = s.address.trim_start_matches("https://");
    if host.contains(':') {
        return Err("With its own certificate it has to use port 443, so leave the port out".into());
    }
    let cache = DirCache::new(data.join("certificates"));
    // Both only for trying it out without the real Let's Encrypt.
    let acme = if let Ok(root) = std::env::var("ACME_ROOT") {
        let pem = std::fs::read(&root).map_err(|e| format!("Cannot read {root}: {e}"))?;
        let mut roots = rustls::RootCertStore::empty();
        for c in rustls::pki_types::pem::PemObject::pem_slice_iter(&pem) {
            roots.add(c.map_err(|e| format!("{e:?}"))?).map_err(|e| e.to_string())?;
        }
        let client = rustls::ClientConfig::builder_with_provider(provider.clone());
        let client = client.with_safe_default_protocol_versions().map_err(|e| e.to_string())?.with_root_certificates(roots).with_no_client_auth();
        AcmeConfig::new_with_client_config([host], Arc::new(client))
    } else {
        AcmeConfig::new_with_provider([host], provider.clone())
    };
    let acme = match std::env::var("ACME_DIRECTORY") {
        Ok(d) => acme.directory(d),
        Err(_) => acme.directory_lets_encrypt(true),
    };
    let mut state = acme.cache(cache).state();
    let config = rustls::ServerConfig::builder_with_provider(provider).with_safe_default_protocol_versions().map_err(|e| e.to_string())?;
    let mut config = config.with_no_client_auth().with_cert_resolver(state.resolver());
    config.alpn_protocols = vec![b"http/1.1".to_vec(), b"acme-tls/1".to_vec()];
    std::thread::spawn(move || {
        futures::executor::block_on(async {
            while let Some(e) = state.next().await {
                match e {
                    Ok(e) => println!("certificate: {e:?}"),
                    Err(e) => eprintln!("No certificate yet: {e}. The address must lead to this computer, and port 443 must be open. Trying again soon."),
                }
            }
        });
    });
    Ok(Arc::new(config))
}

/// Says whether the address really leads here, as soon as it does.
fn check(url: String) {
    std::thread::spawn(move || {
        let web: ureq::Agent = ureq::Agent::config_builder().timeout_global(Some(Duration::from_secs(15))).build().into();
        for n in 0..40 {
            std::thread::sleep(Duration::from_secs(if n == 0 { 3 } else { 15 }));
            match web.get(&url).call().map(|mut r| r.body_mut().read_to_string().unwrap_or_default()) {
                Ok(t) if t.starts_with("Codeword") => return println!("Phones can reach this server."),
                Ok(_) => eprintln!("Something else answers at that address."),
                Err(e) if n == 3 => {
                    eprintln!("This computer cannot reach itself under that address: {e}");
                    eprintln!("Behind some home routers that is normal. Try it from a phone with Wi-Fi off.");
                }
                Err(_) => {}
            }
        }
    });
}

/// How many connections to take, so that files can still be opened.
fn connections() -> usize {
    const MOST: u64 = 4096;
    #[cfg(unix)]
    let most = rlimit::increase_nofile_limit(MOST + 128).unwrap_or(256).saturating_sub(128).clamp(64, MOST);
    #[cfg(not(unix))]
    let most = MOST;
    most as usize
}

fn clock() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs())
}

fn run() -> Result<(), String> {
    let a = args(std::env::args().skip(1))?;
    let beside = || Some(std::env::current_exe().ok()?.parent()?.join("codeword-data"));
    let data = a.data.clone().or_else(beside).unwrap_or_else(|| "codeword-data".into());
    let file = data.join("settings.json");
    let kept = match std::fs::read(&file) {
        Ok(t) => Some(serde_json::from_slice(&t).map_err(|e| format!("{} is damaged: {e}", file.display()))?),
        Err(_) => None,
    };
    if a.only_code {
        show(&kept.ok_or("Not set up yet")?);
        return Ok(());
    }
    let s = settle(&a, kept)?;
    // First, so that a second one cannot touch the files of the first.
    let listener = listen(s.listen.as_deref(), s.is_behind)?;
    std::fs::create_dir_all(data.join("messages")).map_err(|e| format!("Cannot use {}: {e}", data.display()))?;
    save(&file, &serde_json::to_string_pretty(&s).expect("plain"))?;
    let store = Store::open(&data.join("messages"), s.store_mb << 20, clock()).map_err(|e| format!("Cannot use {}: {e}", data.display()))?;
    let names = data.join("usernames");
    let names = Arc::new(Directory::new(Book::load(&names), Some(names), clock()));
    let n = names.clone();
    std::thread::spawn(move || {
        loop {
            std::thread::sleep(Duration::from_secs(2));
            n.save();
        }
    });
    let options = Options {
        // Only what stands in front may say who is calling.
        header: s.is_behind.then(|| "x-forwarded-for".into()),
        budget: Budget::new(u64::MAX),
        key: Some(s.key.clone()),
        names: Some(Arc::new(move |method: &str, path: &str, body: &[u8], who: &str, now| names.answer(method, path, body, who, now))),
        connections: connections(),
        // Enough for a big family or a small office behind one router.
        per_address: if s.is_behind { usize::MAX } else { 256 },
        tls: if s.is_behind { None } else { Some(certificates(&s, &data)?) },
        ..Default::default()
    };
    show(&s);
    println!("Listening on {}. Keep this running; stop it with Ctrl+C.", listener.local_addr().map_or_else(|_| "?".into(), |a| a.to_string()));
    check(format!("{}/{}/", s.address, s.key));
    mesh_relay::serve(listener, Arc::new(Mutex::new(store)), clock, options);
    Ok(())
}

fn main() {
    if std::env::args().any(|a| a == "--help" || a == "-h") {
        return println!("{HELP}");
    }
    rustls::crypto::aws_lc_rs::default_provider().install_default().expect("nothing chose one before");
    if let Err(e) = run() {
        eprintln!("{e}");
        // Opened with a double click, the window would vanish with the reason.
        if cfg!(windows) && std::env::args().len() == 1 {
            let _ = ask("Press Enter to close.");
        }
        std::process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_are_tidied_or_refused() {
        for ok in ["chat.example.com", " https://Chat.Example.com/ "] {
            assert_eq!(tidy(ok).unwrap(), "https://chat.example.com");
        }
        assert_eq!(tidy("https://pc.tail.ts.net:8443").unwrap(), "https://pc.tail.ts.net:8443");
        for bad in ["", "localhost", "http://chat.example.com", "chat.example.com/x", "a b.com", "chat.example.com:x"] {
            assert!(tidy(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn the_picture_is_black_on_white() {
        let code = format!("codeword-server:https://chat.example.com/{}", "a1".repeat(16));
        let p = picture(&code, false).unwrap();
        let first = p.lines().next().unwrap();
        assert!(first.chars().all(|c| c == '█'), "a white edge, drawn by lit blocks");
        assert_eq!(picture(&code, true).unwrap().matches("\x1b[97;40m").count(), p.lines().count());
    }

    #[test]
    fn settings_last_and_a_new_code_replaces_the_old_one() {
        let first = |a: &[&str]| args(a.iter().map(|s| s.to_string())).unwrap();
        let s = settle(&first(&["--behind", "https://pc.ts.net", "--store-mb", "99"]), None).unwrap();
        let (key, text) = (s.key.clone(), serde_json::to_string(&s).unwrap());
        assert!(s.is_behind && key.len() == 32);
        let again = settle(&first(&[]), serde_json::from_str(&text).unwrap()).unwrap();
        assert_eq!((&again.address, &again.key, again.store_mb), (&s.address, &key, 99));
        let moved = settle(&first(&["new.example.com", "--agree"]), serde_json::from_str(&text).unwrap()).unwrap();
        assert!(!moved.is_behind && moved.key == key, "the code changes only when asked");
        assert_ne!(settle(&first(&["--new-code"]), serde_json::from_str(&text).unwrap()).unwrap().key, key);
        assert!(args(["--nonsense".to_string()].into_iter()).is_err());
    }
}
