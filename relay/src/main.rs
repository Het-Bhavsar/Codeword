use std::env::{args, var};
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

/// `mesh-relay [address]`. Hosts set PORT, and ADDRESS_HEADER names the header
/// in which their front door puts the caller's address. To cap what it costs,
/// STORE_MB is how much it holds and DAILY_MB how much it sends each day.
fn main() {
    let addr = args().nth(1).or_else(|| var("PORT").ok().map(|p| format!("0.0.0.0:{p}"))).unwrap_or_else(|| "127.0.0.1:8787".into());
    let server = tiny_http::Server::http(&addr).expect("cannot listen on that address");
    println!("relay listening on {addr}");
    let clock = || SystemTime::now().duration_since(UNIX_EPOCH).expect("clock before 1970").as_secs();
    let header = var("ADDRESS_HEADER").ok();
    let budget = mesh_relay::Budget::read(var("DAILY_MB").ok());
    let store = var("STORE_MB").map_or_else(|_| Default::default(), |m| mesh_relay::Store::new(m.parse::<usize>().expect("STORE_MB is not a number") << 20));
    mesh_relay::serve_behind(&server, &Arc::new(Mutex::new(store)), clock, header.as_deref(), &budget);
}
