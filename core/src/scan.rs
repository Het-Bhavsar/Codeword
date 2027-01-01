//! Checks every received message and file for known tricks, on this phone only.
//! Nothing is uploaded and nothing is reported to anyone.
//!
//! These are fixed rules, each with a reason the app can show. They miss
//! threats that use none of these tricks, so "no findings" must never be shown
//! as "safe".

use psl::{List, Psl};
use url::{Host, Url};

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Level {
    /// Worth a second look. Plenty of honest links do this too.
    Caution,
    /// Rarely honest. Ask before opening.
    Danger,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Reason {
    HiddenUser,
    LookalikeLetters,
    NamesABrandItIsNot,
    RunsCode,
    DownloadsAProgram,
    BareAddress,
    ShortenedLink,
    FreeHosting,
    Program,
    DisguisedName,
    NotWhatItClaims,
    ArchiveWithProgram,
    LockedArchive,
    Macros,
    WebPage,
    ActivePdf,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Finding {
    pub level: Level,
    pub reason: Reason,
    /// The link or file name it is about.
    pub about: String,
}

const PROGRAMS: &[&str] = &[
    "apk", "apks", "xapk", "aab", "ipa", "mobileconfig", "exe", "msi", "msix", "scr", "com", "pif", "bat", "cmd",
    "ps1", "vbs", "vbe", "js", "jse", "wsf", "hta", "lnk", "reg", "jar", "dll", "cpl", "iso", "img", "vhd", "dmg",
    "pkg", "command", "sh", "deb", "rpm", "appimage", "desktop", "url", "chm", "xll",
];
/// `com` and a few more also end web addresses or ordinary paths.
const NOT_IN_LINKS: &[&str] = &["com", "js", "url", "img", "sh", "command", "desktop"];

/// Names often faked, from different countries. Extend it freely: the rule is
/// about the trick, and a name missing here only means one less check.
const BRANDS: &[&str] = &[
    "paypal", "apple", "icloud", "google", "gmail", "microsoft", "office365", "outlook", "amazon", "netflix",
    "facebook", "instagram", "whatsapp", "telegram", "linkedin", "airbnb", "booking", "dhl", "fedex", "usps", "ups",
    "metamask", "coinbase", "binance", "trezor", "ledger", "kraken", "visa", "mastercard", "hsbc", "chase",
    "wellsfargo", "santander", "barclays", "hdfcbank", "icicibank", "onlinesbi", "paytm", "phonepe", "roblox",
    "steam", "spotify", "adobe", "dropbox", "docusign", "alibaba", "mercadolibre", "mpesa", "att", "xfinity",
];
/// Real domains whose names contain a brand without being that brand's own.
const GENUINE: &[&str] = &[
    "googleapis.com", "googleusercontent.com", "googleapps.com", "googleweblight.com", "dns.google",
    "cdninstagram.com", "fbcdn.net", "live.com", "amazonaws.com", "amazonpay.com", "microsofttranslator.com",
    "microsoftonline.com", "applemusic.com", "whatsapp.net", "steampowered.com", "steamcommunity.com",
    "paypalobjects.com",
];
const SHORTENERS: &[&str] = &[
    "bit.ly", "tinyurl.com", "t.co", "goo.gl", "is.gd", "v.gd", "ow.ly", "cutt.ly", "rb.gy", "rebrand.ly",
    "shorturl.at", "t.ly", "tiny.cc", "buff.ly", "s.id", "qrco.de", "linktr.ee", "l.ead.me",
];

pub fn text(s: &str) -> Vec<Finding> {
    let mut found = vec![];
    for word in s.split(|c: char| c.is_whitespace() || "<>\"|`".contains(c)) {
        let w = word.trim_start_matches(['(', '[', '{', '\'', '*', '_', '~']);
        let w = w.trim_end_matches(['.', ',', ')', ']', '}', '!', '?', ';', ':', '\'', '*', '_', '~']);
        if let Some(l) = link(w) {
            found.extend(l);
        }
    }
    found
}

/// `None` when the word is not a link.
fn link(w: &str) -> Option<Vec<Finding>> {
    let lower = w.to_lowercase();
    let mut out = vec![];
    let mut add = |level, reason| out.push(Finding { level, reason, about: w.to_string() });
    if lower.starts_with("javascript:") || lower.starts_with("data:text/html") || lower.starts_with("intent:") {
        add(Level::Danger, Reason::RunsCode);
        return Some(out);
    }
    let url = if let Some(i) = lower.find("://") {
        // Text stuck to the front, as in "seehttps://", still counts.
        let start = ["https", "http"].iter().find(|s| lower[..i].ends_with(**s)).map(|s| i - s.len())?;
        Url::parse(lower.get(start..)?).ok()?
    } else {
        // Bare "example.com/x". The ending must be a real one, so that
        // "wait.what" stays text.
        let host = lower.split(['/', '?', '#', ':']).next()?;
        let known = List.suffix(host.as_bytes()).is_some_and(|s| s.is_known());
        (known && host.contains('.') && !host.contains('@')).then(|| Url::parse(&format!("http://{lower}")).ok())??
    };
    if !url.username().is_empty() || url.password().is_some() {
        add(Level::Danger, Reason::HiddenUser);
    }
    let file = url.path_segments().and_then(|mut p| p.next_back()).unwrap_or("");
    if ext(file).is_some_and(|e| PROGRAMS.contains(&&*e) && !NOT_IN_LINKS.contains(&&*e)) {
        add(Level::Danger, Reason::DownloadsAProgram);
    }
    let host = match url.host()? {
        Host::Domain(d) => d.trim_end_matches('.').to_string(),
        _ => {
            add(Level::Caution, Reason::BareAddress);
            return Some(out);
        }
    };
    let (shown, _) = idna::domain_to_unicode(&host);
    if shown.split('.').any(mixes_alphabets) {
        add(Level::Danger, Reason::LookalikeLetters);
    }
    let Some(domain) = List.domain(host.as_bytes()) else { return Some(out) };
    let registered = std::str::from_utf8(domain.as_bytes()).unwrap_or("");
    let owner = registered.split('.').next().unwrap_or("");
    let plain = undisguise(&host);
    if !GENUINE.contains(&registered) && !BRANDS.contains(&owner) {
        let parts: Vec<&str> = plain.split(['.', '-']).collect();
        if parts.iter().any(|p| BRANDS.contains(p)) {
            add(Level::Danger, Reason::NamesABrandItIsNot);
        } else if parts.iter().any(|p| BRANDS.iter().any(|b| b.len() >= 6 && p.contains(b))) {
            // Often a fake, but "outlookindia.com" is a real magazine.
            add(Level::Caution, Reason::NamesABrandItIsNot);
        }
    }
    if SHORTENERS.contains(&registered) {
        add(Level::Caution, Reason::ShortenedLink);
    }
    if domain.suffix().typ() == Some(psl::Type::Private) {
        add(Level::Caution, Reason::FreeHosting);
    }
    Some(out)
}

/// The address to open for a link in a message, and its host in two parts: what
/// anyone can put in front, and the name that someone really registered.
pub fn owner(link: &str) -> Option<(String, String, String)> {
    let link = link.trim();
    let lower = link.to_lowercase();
    let full = if lower.starts_with("https://") || lower.starts_with("http://") {
        link.to_string()
    } else if lower.contains("://") {
        return None;
    } else {
        format!("https://{link}")
    };
    let url = Url::parse(&full).ok()?;
    let host = match url.host()? {
        Host::Domain(d) => d.trim_end_matches('.').to_string(),
        other => return Some((url.to_string(), String::new(), other.to_string())),
    };
    let owned = List.domain(host.as_bytes()).and_then(|d| std::str::from_utf8(d.as_bytes()).ok())?.to_string();
    let front = host.strip_suffix(&owned).unwrap_or("").to_string();
    Some((url.to_string(), front, owned))
}

/// Undoes digit swaps such as "paypa1" and "g00gle".
fn undisguise(host: &str) -> String {
    host.chars()
        .map(|c| match c {
            '0' => 'o',
            '1' => 'l',
            '3' => 'e',
            '5' => 's',
            c => c,
        })
        .collect()
}

/// Latin mixed with Cyrillic or Greek in one name is how lookalikes are made.
fn mixes_alphabets(label: &str) -> bool {
    let has = |f: fn(char) -> bool| label.chars().any(f);
    let latin = has(|c| c.is_ascii_alphabetic());
    let greek = has(|c| ('\u{370}'..='\u{3ff}').contains(&c));
    let cyrillic = has(|c| ('\u{400}'..='\u{52f}').contains(&c));
    // A whole word of Cyrillic letters that all look Latin is also a fake.
    let twins = cyrillic && label.chars().all(|c| "асеорхуіјѕһԁԛԝӏ-".contains(c));
    [latin, greek, cyrillic].iter().filter(|b| **b).count() > 1 || twins
}

fn ext(name: &str) -> Option<String> {
    name.rsplit_once('.').map(|(_, e)| e.trim().to_lowercase())
}

fn has(data: &[u8], needle: &[u8]) -> bool {
    data.windows(needle.len()).any(|w| w == needle)
}

fn is_program(data: &[u8]) -> bool {
    let magics: [&[u8]; 8] = [
        b"MZ",
        b"\x7fELF",
        b"dex\n",
        b"\xfe\xed\xfa\xce",
        b"\xfe\xed\xfa\xcf",
        b"\xcf\xfa\xed\xfe",
        b"\xce\xfa\xed\xfe",
        b"#!",
    ];
    magics.iter().any(|m| data.starts_with(m))
}

/// What a file's first bytes say it is, for types people expect to be harmless.
fn kind(data: &[u8]) -> Option<&'static str> {
    Some(match data {
        [0xff, 0xd8, 0xff, ..] => "jpg",
        [0x89, b'P', b'N', b'G', ..] => "png",
        [b'G', b'I', b'F', b'8', ..] => "gif",
        [b'%', b'P', b'D', b'F', ..] => "pdf",
        [b'R', b'I', b'F', b'F', _, _, _, _, b'W', b'E', b'B', b'P', ..] => "webp",
        _ => return None,
    })
}

/// Names and lock flags from a zip's directory. Nothing is unpacked, so a zip
/// bomb does no harm here.
fn zip_entries(data: &[u8]) -> Vec<(String, bool)> {
    let mut out = vec![];
    let mut i = 0;
    while i + 46 <= data.len() && out.len() < 10_000 {
        if data[i..i + 4] != *b"PK\x01\x02" {
            i += 1;
            continue;
        }
        let n = u16::from_le_bytes([data[i + 28], data[i + 29]]) as usize;
        let name = data.get(i + 46..i + 46 + n).unwrap_or_default();
        out.push((String::from_utf8_lossy(name).to_lowercase(), data[i + 8] & 1 == 1));
        i += 46 + n;
    }
    out
}

/// Run on the name alone when a file is announced, and again with its data.
pub fn file(name: &str, mime: &str, data: Option<&[u8]>) -> Vec<Finding> {
    let mut out: Vec<Finding> = vec![];
    let mut add = |level, reason| {
        if !out.iter().any(|f| f.reason == reason) {
            out.push(Finding { level, reason, about: name.to_string() });
        }
    };
    let e = ext(name).unwrap_or_default();
    let program = PROGRAMS.contains(&&*e);
    if program {
        add(Level::Danger, Reason::Program);
    }
    // Right-to-left marks turn "gpj.apk" into "kpa.jpg" on screen.
    let flips = |c: char| matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}' | '\u{200e}' | '\u{200f}');
    let inner = name.rsplit_once('.').and_then(|(stem, _)| ext(stem));
    let double = program && inner.is_some_and(|i| (2..=4).contains(&i.len()) && !PROGRAMS.contains(&&*i));
    if name.contains(flips) || double || name.contains("     ") {
        add(Level::Danger, Reason::DisguisedName);
    }
    if ["html", "htm", "xhtml", "shtml", "mht", "svg"].contains(&&*e) || mime.starts_with("text/html") {
        add(Level::Danger, Reason::WebPage);
    }
    if ["docm", "xlsm", "pptm", "dotm", "xlam"].contains(&&*e) {
        add(Level::Danger, Reason::Macros);
    }
    let Some(data) = data else { return out };

    if is_program(data) {
        add(Level::Danger, Reason::Program);
    }
    let claims = match &*e {
        "jpeg" => "jpg",
        e => e,
    };
    let harmless = ["jpg", "png", "gif", "pdf", "webp"];
    if harmless.contains(&claims) && kind(data) != Some(claims) {
        // Phones often save one picture type under another's name.
        let picture = kind(data).is_some_and(|k| k != "pdf") && claims != "pdf";
        if !picture {
            add(Level::Danger, Reason::NotWhatItClaims);
        }
    }
    if data.starts_with(b"PK") {
        let entries = zip_entries(data);
        if entries.iter().any(|(n, _)| n == "androidmanifest.xml" || n == "classes.dex") {
            add(Level::Danger, Reason::Program);
        } else if entries.iter().any(|(n, _)| ext(n).is_some_and(|e| PROGRAMS.contains(&&*e))) {
            add(Level::Danger, Reason::ArchiveWithProgram);
        }
        if entries.iter().any(|(n, _)| n.ends_with("vbaproject.bin")) {
            add(Level::Danger, Reason::Macros);
        }
        if entries.iter().any(|(_, locked)| *locked) {
            add(Level::Caution, Reason::LockedArchive);
        }
    }
    // Old Office files: their directory names are stored as UTF-16.
    if data.starts_with(&[0xd0, 0xcf, 0x11, 0xe0]) && has(data, b"V\0B\0A\0") {
        add(Level::Danger, Reason::Macros);
    }
    if data.starts_with(b"%PDF") && [&b"/JavaScript"[..], b"/JS", b"/Launch", b"/EmbeddedFile"].iter().any(|n| has(data, n)) {
        add(Level::Caution, Reason::ActivePdf);
    }
    let head = String::from_utf8_lossy(&data[..data.len().min(1024)]).to_lowercase();
    if head.contains("<html") || head.contains("<script") || head.contains("<!doctype html") {
        add(Level::Danger, Reason::WebPage);
    }
    out
}
