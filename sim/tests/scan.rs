use mesh_core::scan::{Level, Reason, file, text};
use mesh_core::{Body, Event};
use mesh_sim::World;

fn reasons(s: &str) -> Vec<Reason> {
    text(s).into_iter().map(|f| f.reason).collect()
}

#[test]
fn tricky_links_are_flagged() {
    for (s, want) in [
        ("https://google.com@evil.example.net/x", Reason::HiddenUser),
        ("login at http://pаypal.com now", Reason::LookalikeLetters),
        ("https://xn--pypal-4ve.com/", Reason::LookalikeLetters),
        ("https://аррӏе.com", Reason::LookalikeLetters),
        ("https://paypal.com.account-check.ru/login", Reason::NamesABrandItIsNot),
        ("secure-paypa1.com/login", Reason::NamesABrandItIsNot),
        ("(https://files.example.com/Update.APK).", Reason::DownloadsAProgram),
        ("javascript:alert(1)", Reason::RunsCode),
        ("http://192.168.4.1/login", Reason::BareAddress),
        ("bit.ly/3xYz", Reason::ShortenedLink),
        ("https://my-wallet.pages.dev", Reason::FreeHosting),
    ] {
        assert!(reasons(s).contains(&want), "{s}: {:?}", text(s));
    }
}

#[test]
fn ordinary_messages_are_left_alone() {
    for s in [
        "hey, are you coming at 5.30? wait.what",
        "https://www.google.com/maps/place/Ahmedabad and https://en.wikipedia.org/wiki/Apple",
        "https://support.apple.com/en-in https://amazon.co.uk/dp/B0 https://apple.google.com",
        "mail me at someone@example.com",
        "https://пример.рф https://münchen.de https://उदाहरण.भारत",
        "pineapple.com grapple.org",
        "नमस्ते 👋 1.5kg, v2.0.1, e.g. this",
        "",
    ] {
        assert!(text(s).is_empty(), "{s}: {:?}", text(s));
    }
}

fn zip(names: &[(&str, bool)]) -> Vec<u8> {
    let mut z = b"PK\x03\x04".to_vec();
    for (n, locked) in names {
        let mut h = vec![0u8; 46];
        h[..4].copy_from_slice(b"PK\x01\x02");
        h[8] = *locked as u8;
        h[28] = n.len() as u8;
        z.extend(h);
        z.extend(n.as_bytes());
    }
    z
}

#[test]
fn dangerous_files_are_flagged_and_normal_ones_are_not() {
    let jpg = [0xff, 0xd8, 0xff, 0xe0, 0, 0];
    for (name, data, want) in [
        ("invoice.pdf.exe", b"MZ".to_vec(), Reason::DisguisedName),
        ("photo\u{202e}gpj.apk", vec![], Reason::DisguisedName),
        ("photo.jpg", b"MZ\x90".to_vec(), Reason::Program),
        ("photo.jpg", b"hello".to_vec(), Reason::NotWhatItClaims),
        ("app.zip", zip(&[("AndroidManifest.xml", false)]), Reason::Program),
        ("docs.zip", zip(&[("a/readme.txt", false), ("a/run.bat", false)]), Reason::ArchiveWithProgram),
        ("secret.zip", zip(&[("a.txt", true)]), Reason::LockedArchive),
        ("list.docx", zip(&[("word/vbaProject.bin", false)]), Reason::Macros),
        ("login.html", b"<html>".to_vec(), Reason::WebPage),
        ("bill.txt", b"<!DOCTYPE HTML><script>".to_vec(), Reason::WebPage),
        ("form.pdf", b"%PDF-1.7 /OpenAction /JavaScript".to_vec(), Reason::ActivePdf),
    ] {
        let got = file(name, "", Some(&data));
        assert!(got.iter().any(|f| f.reason == want), "{name}: {got:?}");
    }
    for (name, data) in [
        ("photo.jpeg", jpg.to_vec()),
        ("photo.png", jpg.to_vec()),
        ("cv.pdf", b"%PDF-1.7 hello".to_vec()),
        ("list.docx", zip(&[("word/document.xml", false)])),
        ("v1.2 notes.txt", b"hi".to_vec()),
        ("voice.ogg", b"OggS".to_vec()),
    ] {
        assert_eq!(file(name, "", Some(&data)), [], "{name}");
    }
    // Truncated or hostile archives must not crash it.
    let z = zip(&[("AndroidManifest.xml", false)]);
    for i in 0..z.len() {
        file("x.zip", "", Some(&z[..i]));
    }
}

#[test]
fn every_received_message_and_edit_is_scanned() {
    let mut w = World::new(&["Asha", "Ben"]);
    let (ben, _) = w.befriend(0, 1);
    w.place(0, 0.0);
    w.place(1, 10.0);
    w.run(20);
    let bad = "https://google.com@evil.example.net".to_string();
    let now = w.now;
    let e = &mut w.phones[0].engine;
    let f = e.attach("bill.pdf.apk", "application/pdf", b"x", now).unwrap();
    let mut out = vec![];
    for b in [
        Body::Text { text: bad.clone(), reply_to: None },
        Body::Edit { target: [0; 8], text: bad.clone() },
        Body::File { file: f, caption: bad },
    ] {
        out.extend(e.send(ben, b, None, now).unwrap().1);
    }
    w.deliver(0, out);
    w.run(10);
    let worst: Vec<_> = w.phones[1]
        .events
        .iter()
        .filter_map(|e| match e {
            Event::Message { warnings, .. } => Some(warnings.iter().map(|f| f.level).max()),
            _ => None,
        })
        .collect();
    assert_eq!(worst, [Some(Level::Danger); 3]);
}

#[test]
fn a_link_is_split_at_the_name_someone_registered() {
    use mesh_core::scan::owner;
    let parts = |l: &str| owner(l).map(|(_, front, own)| (front, own));
    let is = |a: &str, b: &str| Some((a.to_string(), b.to_string()));
    assert_eq!(parts("https://mybank.com.login-check.example.com/x"), is("mybank.com.login-check.", "example.com"));
    assert_eq!(parts("www.bbc.co.uk"), is("www.", "bbc.co.uk"));
    assert_eq!(parts("https://paypal.com@evil.net/"), is("", "evil.net"));
    assert_eq!(parts("http://10.0.0.1/a"), is("", "10.0.0.1"));
    assert_eq!(owner("example.com/Path").unwrap().0, "https://example.com/Path");
    assert_eq!((owner("javascript://x.com/%0aalert(1)"), owner("intent://x.com"), owner("")), (None, None, None));
}
