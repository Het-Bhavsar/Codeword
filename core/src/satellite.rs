//! Optional support for Iridium Short Burst Data modems such as RockBLOCK 9603.
//!
//! The user brings the hardware and the airtime plan, and the app keeps this
//! off until they turn it on. Some countries ban these modems without a
//! licence, India among them.
//!
//! One modem message carries at most 340 bytes up and 270 down, so only the two
//! smallest packets fit. A key change (3 KB) does not: contacts must have
//! chatted over Bluetooth or the internet first.

use crate::crypto::Token;
use std::io::{self, Read, Write};

pub const MAX_UP: usize = 340;
pub const MAX_DOWN: usize = 270;
const PACKET_HEADER: usize = 17;
/// The same frame must also fit on its way down.
pub const MAX_PACKET: usize = MAX_DOWN - PACKET_HEADER;

#[derive(Debug, PartialEq)]
pub enum Frame {
    Packet { mailbox: [u8; 16], raw: Vec<u8> },
    Release(Token),
}

/// `None` when the packet is too big for one message.
pub fn frame_packet(mailbox: &[u8; 16], raw: &[u8]) -> Option<Vec<u8>> {
    (raw.len() <= MAX_PACKET).then(|| [&[1u8][..], mailbox, raw].concat())
}

pub fn frame_release(token: &Token) -> Vec<u8> {
    [&[2u8][..], token].concat()
}

pub fn read_frame(b: &[u8]) -> Option<Frame> {
    match b.split_first()? {
        (1, rest) => {
            let (m, raw) = rest.split_at_checked(16)?;
            Some(Frame::Packet { mailbox: m.try_into().ok()?, raw: raw.to_vec() })
        }
        (2, rest) => Some(Frame::Release(rest.try_into().ok()?)),
        _ => None,
    }
}

#[derive(Debug, PartialEq)]
pub struct Session {
    pub sent: bool,
    pub received: Option<Vec<u8>>,
    /// Messages still waiting at the satellite operator.
    pub waiting: u32,
}

fn sum(b: &[u8]) -> [u8; 2] {
    b.iter().fold(0u16, |s, x| s.wrapping_add(*x as u16)).to_be_bytes()
}

fn bad(why: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, why.to_string())
}

/// Reads up to the line `end`, and returns the lines before it.
fn lines_until<P: Read>(port: &mut P, end: &str) -> io::Result<Vec<String>> {
    let (mut line, mut lines, mut total) = (vec![], vec![], 0);
    loop {
        let mut b = [0u8; 1];
        port.read_exact(&mut b)?;
        total += 1;
        if total > 1000 {
            return Err(bad("modem talks nonsense"));
        }
        // Lines end in CR LF. Stopping at the CR would leave the LF in front of
        // the binary data that follows some replies.
        if b[0] != b'\n' {
            line.push(b[0]);
            continue;
        }
        let text = String::from_utf8_lossy(&std::mem::take(&mut line)).trim().to_string();
        if text == end {
            return Ok(lines);
        }
        if text == "ERROR" {
            return Err(bad("modem refused the command"));
        }
        if !text.is_empty() {
            lines.push(text);
        }
    }
}

/// One satellite session: sends a frame if given and collects one if waiting.
/// Needs a clear view of the sky. When `sent` is false, wait and try again.
pub fn session<P: Read + Write>(port: &mut P, frame: Option<&[u8]>) -> io::Result<Session> {
    // No echo and no flow control.
    port.write_all(b"ATE0\r")?;
    lines_until(port, "OK")?;
    port.write_all(b"AT&K0\r")?;
    lines_until(port, "OK")?;
    match frame {
        Some(f) if f.is_empty() || f.len() > MAX_UP => return Err(bad("frame does not fit")),
        Some(f) => {
            port.write_all(format!("AT+SBDWB={}\r", f.len()).as_bytes())?;
            lines_until(port, "READY")?;
            port.write_all(&[f, &sum(f)].concat())?;
            if lines_until(port, "OK")?.last().map(String::as_str) != Some("0") {
                return Err(bad("modem did not accept the frame"));
            }
        }
        // An old frame left in the modem would be sent, and paid for, again.
        None => {
            port.write_all(b"AT+SBDD0\r")?;
            lines_until(port, "OK")?;
        }
    }
    port.write_all(b"AT+SBDIX\r")?;
    let reply = lines_until(port, "OK")?;
    let f: Vec<u32> = reply
        .iter()
        .find_map(|l| l.strip_prefix("+SBDIX:"))
        .ok_or_else(|| bad("no session result"))?
        .split(',')
        .map(|n| n.trim().parse().map_err(|_| bad("bad session result")))
        .collect::<io::Result<_>>()?;
    let [up, _, down, _, _, waiting] = f[..] else { return Err(bad("bad session result")) };
    let received = if down == 1 {
        port.write_all(b"AT+SBDRB\r")?;
        let mut len = [0u8; 2];
        port.read_exact(&mut len)?;
        let n = u16::from_be_bytes(len) as usize;
        if n > MAX_DOWN {
            return Err(bad("message too long"));
        }
        let (mut data, mut check) = (vec![0u8; n], [0u8; 2]);
        port.read_exact(&mut data)?;
        port.read_exact(&mut check)?;
        lines_until(port, "OK")?;
        // A damaged frame is dropped. The sender retries without a receipt.
        (sum(&data) == check).then_some(data)
    } else {
        None
    };
    Ok(Session { sent: frame.is_some() && up <= 4, received, waiting })
}
