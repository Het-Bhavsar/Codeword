//! Encrypts one Bluetooth connection with throwaway Noise NN keys. Neither side
//! learns who the other is. A passive listener cannot see which packets a phone
//! holds; someone who connects and takes part still can.

use snow::{Builder, HandshakeState, TransportState};

const PATTERN: &str = "Noise_NN_25519_ChaChaPoly_SHA512";

enum State {
    Handshake(Box<HandshakeState>),
    Ready(Box<TransportState>),
    Dead,
}

pub struct Link(State);

impl Link {
    /// The side that opened the connection. Send the returned bytes first.
    pub fn dial() -> Result<(Self, Vec<u8>), snow::Error> {
        let mut hs = Builder::new(PATTERN.parse()?).build_initiator()?;
        let mut buf = [0u8; 128];
        let n = hs.write_message(&[], &mut buf)?;
        Ok((Self(State::Handshake(Box::new(hs))), buf[..n].to_vec()))
    }

    pub fn answer() -> Result<Self, snow::Error> {
        Ok(Self(State::Handshake(Box::new(Builder::new(PATTERN.parse()?).build_responder()?))))
    }

    /// Completes the handshake. Returns bytes to send back, if any.
    pub fn handshake(&mut self, msg: &[u8]) -> Result<Option<Vec<u8>>, snow::Error> {
        let State::Handshake(mut hs) = std::mem::replace(&mut self.0, State::Dead) else {
            return Err(snow::Error::State(snow::error::StateProblem::HandshakeAlreadyFinished));
        };
        let mut buf = [0u8; 128];
        hs.read_message(msg, &mut buf)?;
        let reply = if hs.is_handshake_finished() {
            None
        } else {
            let n = hs.write_message(&[], &mut buf)?;
            Some(buf[..n].to_vec())
        };
        self.0 = State::Ready(Box::new(hs.into_transport_mode()?));
        Ok(reply)
    }

    pub fn is_ready(&self) -> bool {
        matches!(self.0, State::Ready(_))
    }

    pub fn seal(&mut self, frame: &[u8]) -> Option<Vec<u8>> {
        let State::Ready(t) = &mut self.0 else { return None };
        let mut out = vec![0u8; frame.len() + 16];
        let n = t.write_message(frame, &mut out).ok()?;
        out.truncate(n);
        Some(out)
    }

    pub fn open(&mut self, sealed: &[u8]) -> Option<Vec<u8>> {
        let State::Ready(t) = &mut self.0 else { return None };
        let mut out = vec![0u8; sealed.len()];
        let n = t.read_message(sealed, &mut out).ok()?;
        out.truncate(n);
        Some(out)
    }
}
