use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

fn main() {
    let addr = std::env::args().nth(1).unwrap_or_else(|| "127.0.0.1:8787".into());
    let server = tiny_http::Server::http(&addr).expect("cannot listen on that address");
    println!("relay listening on {addr}");
    let clock = || SystemTime::now().duration_since(UNIX_EPOCH).expect("clock before 1970").as_secs();
    mesh_relay::serve(&server, &Arc::new(Mutex::new(mesh_relay::Store::default())), clock);
}
