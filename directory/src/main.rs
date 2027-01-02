use codeword_directory::Directory;
use std::env::{args, var};
use std::time::{SystemTime, UNIX_EPOCH};

/// `codeword-directory [address]`. Hosts set PORT. ADDRESS_HEADER names the
/// header in which their front door puts the caller's address, and DATA_FILE is
/// where to keep everything. Without DATA_FILE, a restart forgets all names.
/// DAILY_MB caps how much it sends each day.
fn main() {
    let addr = args().nth(1).or_else(|| var("PORT").ok().map(|p| format!("0.0.0.0:{p}"))).unwrap_or_else(|| "127.0.0.1:8788".into());
    let file = var("DATA_FILE").ok().map(std::path::PathBuf::from);
    let book = file.as_deref().map(codeword_directory::Book::load).unwrap_or_default();
    let server = tiny_http::Server::http(&addr).expect("cannot listen on that address");
    println!("directory listening on {addr}");
    let clock = || SystemTime::now().duration_since(UNIX_EPOCH).expect("clock before 1970").as_secs();
    codeword_directory::serve(&server, &Directory::new(book, file, clock()), clock, var("ADDRESS_HEADER").ok().as_deref(), &mesh_relay::Budget::read(var("DAILY_MB").ok()));
}
