//! Reads one link per line and counts how many the scanner flags.
use mesh_core::scan::{Level, text};
fn main() {
    let (mut n, mut danger, mut any) = (0, 0, 0);
    for l in std::io::stdin().lines().map_while(Result::ok) {
        let worst = text(&l).into_iter().map(|f| f.level).max();
        n += 1;
        danger += (worst == Some(Level::Danger)) as u32;
        any += worst.is_some() as u32;
        if std::env::args().len() > 1 && worst == Some(Level::Danger) {
            println!("{l} {:?}", text(&l)[0].reason);
        }
    }
    println!("links {n}  danger {danger}  any warning {any}");
}
