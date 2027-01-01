//! A pretend modem that follows Iridium's AT commands. No real modem or
//! satellite has been used.

use mesh_core::satellite::{MAX_DOWN, MAX_UP, Frame, frame_packet, frame_release, read_frame, session};
use mesh_core::{Body, Event, Net, Reach};
use mesh_relay::Store;
use mesh_sim::World;
use std::collections::VecDeque;
use std::io::{self, Read, Write};
use std::sync::{Arc, Mutex};

#[derive(Default)]
struct Modem {
    input: Vec<u8>,
    output: VecDeque<u8>,
    loading: Option<usize>,
    up: Vec<u8>,
    down: VecDeque<Vec<u8>>,
    reached: Vec<Vec<u8>>,
    no_sky: bool,
    corrupt: bool,
}

fn sum(b: &[u8]) -> [u8; 2] {
    b.iter().fold(0u16, |s, x| s.wrapping_add(*x as u16)).to_be_bytes()
}

impl Modem {
    fn say(&mut self, s: &[u8]) {
        self.output.extend(s);
    }
    fn step(&mut self) -> bool {
        if let Some(n) = self.loading {
            if self.input.len() < n + 2 {
                return false;
            }
            let data: Vec<u8> = self.input.drain(..n + 2).collect();
            let ok = sum(&data[..n]) == data[n..];
            self.up = data[..n].to_vec();
            self.loading = None;
            self.say(if ok { b"\r\n0\r\n\r\nOK\r\n" } else { b"\r\n2\r\n\r\nOK\r\n" });
            return true;
        }
        let Some(i) = self.input.iter().position(|b| *b == b'\r') else { return false };
        let cmd = String::from_utf8(self.input.drain(..=i).collect()).unwrap();
        match cmd.trim() {
            "ATE0" | "AT&K0" => self.say(b"\r\nOK\r\n"),
            "AT+SBDD0" => {
                self.up.clear();
                self.say(b"\r\n0\r\n\r\nOK\r\n");
            }
            "AT+SBDIX" if self.no_sky => self.say(b"\r\n+SBDIX: 32, 5, 2, 0, 0, 0\r\n\r\nOK\r\n"),
            "AT+SBDIX" => {
                if !self.up.is_empty() {
                    self.reached.push(self.up.clone());
                }
                let (got, len) = self.down.front().map_or((0, 0), |d| (1, d.len()));
                let left = self.down.len().saturating_sub(1);
                self.say(format!("\r\n+SBDIX: 0, 5, {got}, 1, {len}, {left}\r\n\r\nOK\r\n").as_bytes());
            }
            "AT+SBDRB" => {
                let d = self.down.pop_front().unwrap();
                let mut c = sum(&d);
                c[1] ^= self.corrupt as u8;
                self.say(&[&(d.len() as u16).to_be_bytes()[..], &d, &c, b"\r\nOK\r\n"].concat());
            }
            c => {
                let n = c.strip_prefix("AT+SBDWB=").unwrap().parse().unwrap();
                self.loading = Some(n);
                self.say(b"\r\nREADY\r\n");
            }
        }
        true
    }
}

impl Write for Modem {
    fn write(&mut self, b: &[u8]) -> io::Result<usize> {
        self.input.extend(b);
        while self.step() {}
        Ok(b.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

impl Read for Modem {
    fn read(&mut self, b: &mut [u8]) -> io::Result<usize> {
        if self.output.is_empty() {
            return Err(io::ErrorKind::TimedOut.into());
        }
        let n = b.len().min(self.output.len());
        for x in &mut b[..n] {
            *x = self.output.pop_front().unwrap();
        }
        Ok(n)
    }
}

fn text(s: &str) -> Body {
    Body::Text { text: s.into(), reply_to: None }
}

/// Two people who have already chatted, now far apart.
fn apart() -> (World, u64, u64) {
    let mut w = World::new(&["Asha", "Ben"]);
    let (ben, asha) = w.befriend(0, 1);
    w.place(0, 0.0);
    w.place(1, 10.0);
    w.run(60);
    w.place(1, 90_000.0);
    w.run(200);
    (w, ben, asha)
}

#[test]
fn a_text_goes_up_by_modem_and_the_reply_comes_down() {
    let (mut w, ben, asha) = apart();
    let mut relay = Store::default();
    let mut modem = Modem::default();
    let now = w.now;
    w.phones[0].engine.send(ben, text("Stuck at the pass, all safe"), None, now).unwrap();
    for (_, f) in w.phones[0].engine.satellite_frames(now) {
        assert!(f.len() <= MAX_DOWN);
        assert!(session(&mut modem, Some(&f)).unwrap().sent);
    }
    assert_eq!(modem.reached.len(), 1, "only the text is sent and paid for");
    assert!(relay.satellite(&modem.reached[0], now));

    // Ben has ordinary internet.
    let collect = |w: &mut World, i: usize, relay: &Store| {
        for job in w.phones[i].engine.tick(now, Reach::Internet).1 {
            if let Net::Fetch { mailboxes } = job {
                for raw in mailboxes.iter().flat_map(|m| relay.list(m)) {
                    let ev = w.phones[i].engine.on_fetched(raw, now);
                    w.phones[i].events.extend(ev);
                }
            }
        }
    };
    collect(&mut w, 1, &relay);
    assert_eq!(w.texts(1), ["Stuck at the pass, all safe"]);

    w.phones[1].engine.send(asha, text("Help is coming"), None, now).unwrap();
    for (_, f) in w.phones[1].engine.satellite_frames(now) {
        modem.down.push_back(f);
    }
    for job in w.phones[1].engine.tick(now + 10, Reach::Internet).1 {
        if let Net::Release { token } = job {
            modem.down.push_back(frame_release(&token));
        }
    }
    let mut delivered = 0;
    loop {
        let s = session(&mut modem, None).unwrap();
        match read_frame(&s.received.unwrap()).unwrap() {
            Frame::Packet { raw, .. } => {
                let ev = w.phones[0].engine.on_fetched(&raw, now);
                w.phones[0].events.extend(ev);
            }
            Frame::Release(t) => {
                delivered += matches!(w.phones[0].engine.on_token(t).1, Some(Event::Delivered { .. })) as u32
            }
        }
        if s.waiting == 0 {
            break;
        }
    }
    assert_eq!(w.texts(0), ["Help is coming"]);
    assert_eq!(delivered, 1);
}

#[test]
fn modem_trouble_is_reported_and_never_shown_as_sent() {
    let frame = frame_packet(&[1; 16], &[2; 252]).unwrap();
    let mut m = Modem { no_sky: true, ..Default::default() };
    assert!(!session(&mut m, Some(&frame)).unwrap().sent);
    let mut m = Modem { corrupt: true, down: vec![frame.clone()].into(), ..Default::default() };
    assert_eq!(session(&mut m, None).unwrap().received, None);
    assert!(session(&mut Modem::default(), Some(&[0; MAX_UP + 1])).is_err());
    assert!(frame_packet(&[1; 16], &[2; 384]).is_none());
    struct Dead;
    impl Read for Dead {
        fn read(&mut self, _: &mut [u8]) -> io::Result<usize> {
            Ok(0)
        }
    }
    impl Write for Dead {
        fn write(&mut self, b: &[u8]) -> io::Result<usize> {
            Ok(b.len())
        }
        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }
    assert!(session(&mut Dead, None).is_err());
    for junk in [&[][..], &[9], &[1, 2], &[2; 5]] {
        assert_eq!(read_frame(junk), None);
    }
}

#[test]
fn the_app_can_say_beforehand_whether_a_text_fits() {
    let (mut w, ben, _) = apart();
    let fits = (0..300).take_while(|n| w.phones[0].engine.fits_satellite(ben, &"x".repeat(*n))).count() - 1;
    println!("longest satellite text: {fits} characters");
    assert!(fits >= 60);
    for (n, want) in [(fits, 1), (fits + 40, 1)] {
        let now = w.now;
        w.phones[0].engine.send(ben, text(&"x".repeat(n)), None, now).unwrap();
        assert_eq!(w.phones[0].engine.satellite_frames(now).len(), want, "{n}");
    }
}

#[test]
fn carrier_satellite_sends_short_texts_and_holds_back_the_rest() {
    let store = Arc::new(Mutex::new(Store::default()));
    let server = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}", server.local_addr().unwrap());
    let s = store.clone();
    std::thread::spawn(move || mesh_relay::serve(server, s, || mesh_sim::START + 1000, mesh_relay::Options { hold: std::time::Duration::ZERO, ..Default::default() }));
    let (mut w, ben, _) = apart();
    w.relay = Some(url);
    w.phones[0].online = true;
    w.phones[0].satellite = true;
    w.phones[1].online = true;
    let now = w.now;
    let e = &mut w.phones[0].engine;
    let file = e.attach("a.jpg", "image/jpeg", &[0xff; 50_000], now).unwrap();
    e.send(ben, text("short"), None, now).unwrap();
    e.send(ben, text(&"long ".repeat(400)), None, now).unwrap();
    e.send(ben, Body::File { file, caption: String::new() }, None, now).unwrap();
    w.run(200);
    assert_eq!(w.texts(1), ["short"]);
    assert!(w.internet_bytes[0] < 2000, "used {} bytes", w.internet_bytes[0]);
    w.phones[0].satellite = false;
    w.run(400);
    assert_eq!(w.texts(1).len(), 2, "the rest follows on a normal connection");
    assert!(w.phones[1].events.iter().any(|e| matches!(e, Event::FileReady { .. })));
}
