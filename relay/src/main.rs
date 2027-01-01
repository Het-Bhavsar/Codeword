use std::env::{args, var};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

/// `mesh-relay [address]`. Hosts set PORT, and ADDRESS_HEADER names the header
/// in which their front door puts the caller's address. DATA_DIR keeps waiting
/// messages through a restart. DAILY_MB caps how much it sends each day, and
/// STORE_MB how much it holds. With BUCKET and its keys, files go to that bucket,
/// BUCKET_MB at most. With APNS_KEY, APNS_KEY_ID, APNS_TEAM and APNS_APP it
/// wakes closed iPhones.
fn main() {
    let addr = args().nth(1).or_else(|| var("PORT").ok().map(|p| format!("0.0.0.0:{p}"))).unwrap_or_else(|| "127.0.0.1:8787".into());
    let clock = || SystemTime::now().duration_since(UNIX_EPOCH).expect("clock before 1970").as_secs();
    let max = var("STORE_MB").map_or(256, |m| m.parse::<usize>().expect("STORE_MB is not a number")) << 20;
    let mut store = match var("DATA_DIR") {
        Ok(d) => mesh_relay::Store::open(d.as_ref(), max, clock()).expect("cannot use DATA_DIR"),
        Err(_) => mesh_relay::Store::new(max),
    };
    store.max_bucket = var("BUCKET_MB").map_or(1024, |m| m.parse::<usize>().expect("BUCKET_MB is not a number")) << 20;
    let bucket = mesh_relay::bucket::Bucket::read(|k| var(k).ok().filter(|v| !v.is_empty()));
    if let Some(b) = &bucket {
        println!("files go to the bucket, and expire there: {}", b.expire_after(4, clock()));
    }
    let apple = mesh_relay::push::Apple::read(|k| var(k).ok().filter(|v| !v.trim().is_empty())).unwrap_or_else(|e| {
        // Messages matter more than notices, so go on without them.
        eprintln!("{e}");
        None
    });
    println!("wakes closed iPhones: {}", apple.is_some());
    let listener = TcpListener::bind(&addr).expect("cannot listen on that address");
    println!("relay listening on {addr}");
    let options = mesh_relay::Options {
        header: var("ADDRESS_HEADER").ok(),
        budget: mesh_relay::Budget::read(var("DAILY_MB").ok()),
        bucket,
        apple: apple.map(Arc::new),
        ..Default::default()
    };
    mesh_relay::serve(listener, Arc::new(Mutex::new(store)), clock, options);
}
