//! Names in hex. Each has exactly one spelling: lower case, two digits a byte.

pub fn read<const N: usize>(s: &str) -> Option<[u8; N]> {
    read_all(s)?.try_into().ok()
}

pub fn read_all(s: &str) -> Option<Vec<u8>> {
    let digit = |b: u8| match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        _ => None,
    };
    let (pairs, rest) = s.as_bytes().as_chunks::<2>();
    rest.is_empty().then(|| pairs.iter().map(|[a, b]| Some(digit(*a)? << 4 | digit(*b)?)).collect())?
}
