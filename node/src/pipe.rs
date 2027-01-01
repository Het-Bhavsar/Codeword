//! Cuts messages into pieces that fit one Bluetooth write, and joins them.
//!
//! Each piece starts with one byte: the top bit says more pieces follow, and
//! the other seven count pieces. Bluetooth keeps order but an app's own write
//! can be refused when buffers are full, and the count reveals that.

const MORE: u8 = 0x80;
const MAX_MESSAGE: usize = 65_535;

pub struct Splitter {
    room: usize,
    seq: u8,
}

impl Splitter {
    pub fn new(max_chunk: usize) -> Self {
        Self { room: max_chunk.max(20) - 1, seq: 0 }
    }

    pub fn split(&mut self, message: &[u8]) -> Vec<Vec<u8>> {
        let n = message.len().div_ceil(self.room);
        message
            .chunks(self.room)
            .enumerate()
            .map(|(i, part)| {
                let head = self.seq | if i + 1 < n { MORE } else { 0 };
                self.seq = (self.seq + 1) & !MORE;
                [&[head], part].concat()
            })
            .collect()
    }
}

#[derive(Debug, PartialEq)]
pub struct Broken;

#[derive(Default)]
pub struct Joiner {
    seq: u8,
    buf: Vec<u8>,
}

impl Joiner {
    pub fn push(&mut self, chunk: &[u8]) -> Result<Option<Vec<u8>>, Broken> {
        let (head, part) = chunk.split_first().ok_or(Broken)?;
        if part.is_empty() || head & !MORE != self.seq || self.buf.len() + part.len() > MAX_MESSAGE {
            return Err(Broken);
        }
        self.seq = (self.seq + 1) & !MORE;
        self.buf.extend_from_slice(part);
        Ok((head & MORE == 0).then(|| std::mem::take(&mut self.buf)))
    }
}
