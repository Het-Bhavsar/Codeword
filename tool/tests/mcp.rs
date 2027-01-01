//! The real program, a phone, and a relay between them.

use mesh_node::{Action, Node};
use serde_json::{Value, json};
use std::{
    io::{BufRead, BufReader, Write},
    process::{Command, Stdio},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs()
}

struct Phone {
    node: Node,
    texts: Vec<String>,
    /// The phone asks every 15 seconds. This one's clock runs ahead instead.
    ahead: u64,
}

impl Phone {
    fn run(&mut self, actions: Vec<Action>) -> Value {
        let mut reply = Value::Null;
        for a in actions {
            match a {
                Action::Reply(v) => reply = v["ok"].clone(),
                Action::Event(e) if e["type"] == "message" => self.texts.push(e["text"].as_str().unwrap().into()),
                Action::Http { id, url, body, method, .. } => {
                    let r = match method {
                        "GET" => ureq::get(&url).call(),
                        "PUT" => ureq::put(&url).send(&body[..]),
                        _ => ureq::post(&url).send(&body[..]),
                    };
                    let d = r.ok().and_then(|mut r| r.body_mut().read_to_vec().ok());
                    let more = self.node.on_http(id, d.as_deref(), now() + self.ahead);
                    self.run(more);
                }
                _ => {}
            }
        }
        reply
    }
    fn cmd(&mut self, c: Value) -> Value {
        let a = self.node.command(&c, now() + self.ahead);
        self.run(a)
    }
    fn until(&mut self, mut done: impl FnMut(&mut Self) -> bool) {
        let from = Instant::now();
        while !done(self) {
            assert!(from.elapsed() < Duration::from_secs(60), "took too long");
            self.ahead += 5;
            let a = self.node.tick(now() + self.ahead, true);
            self.run(a);
            std::thread::sleep(Duration::from_millis(300));
        }
    }
}

#[test]
fn a_tool_reads_what_is_shared_and_writes_only_to_its_owner() {
    let server = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let relay = format!("http://{}", server.local_addr().unwrap());
    std::thread::spawn(move || mesh_relay::serve(server, Default::default(), now, mesh_relay::Options { hold: std::time::Duration::ZERO, ..Default::default() }));
    let dir = std::env::temp_dir().join(format!("codeword-mcp-{}", std::process::id()));
    let mut phone = Phone { node: Node::create("Asha", [7; 32]), texts: vec![], ahead: 0 };
    phone.cmd(json!({"cmd": "set_relay", "url": relay}));
    let card = phone.cmd(json!({"cmd": "invite"}))["card"].as_str().unwrap().to_string();

    let program = || {
        let mut c = Command::new(env!("CARGO_BIN_EXE_codeword-mcp"));
        c.env("CODEWORD_MCP_DIR", &dir).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null());
        c
    };
    let mut add = program().args(["add", &relay]).spawn().unwrap();
    writeln!(add.stdin.take().unwrap(), "{card}").unwrap();
    let out = add.wait_with_output().unwrap();
    assert!(out.status.success());
    let tool = phone.cmd(json!({"cmd": "finish", "card": String::from_utf8(out.stdout).unwrap()}))["contact"].as_u64().unwrap();

    // A fresh start, as an AI tool does it, from what was saved.
    let mut run = program().spawn().unwrap();
    let (mut to, mut from) = (run.stdin.take().unwrap(), BufReader::new(run.stdout.take().unwrap()));
    let mut ask = |method: &str, params: Value| -> Value {
        writeln!(to, "{}", json!({"jsonrpc": "2.0", "method": "notifications/initialized"})).unwrap();
        writeln!(to, "{}", json!({"jsonrpc": "2.0", "id": 5, "method": method, "params": params})).unwrap();
        let mut line = String::new();
        from.read_line(&mut line).unwrap();
        let r: Value = serde_json::from_str(&line).unwrap();
        assert_eq!(r["id"], 5);
        r
    };
    let r = ask("initialize", json!({"protocolVersion": "2025-03-26"}));
    assert_eq!(r["result"]["protocolVersion"], "2025-03-26");
    assert_eq!(ask("tools/list", json!({}))["result"]["tools"].as_array().unwrap().len(), 2);
    assert_eq!(ask("rubbish", json!({}))["error"]["code"], -32601);

    let shared = json!({"chat": "Ben", "from": "Ben", "text": "Dinner at eight?", "at": 5}).to_string();
    phone.cmd(json!({"cmd": "send", "contact": tool, "text": shared}));
    let read = json!({"name": "read_shared_chats", "arguments": {"chat": "Ben"}});
    phone.until(|_| ask("tools/call", read.clone())["result"]["content"][0]["text"].as_str().unwrap().contains("Dinner at eight?"));
    let none = ask("tools/call", json!({"name": "read_shared_chats", "arguments": {"chat": "Zoya"}}));
    assert!(none["result"]["content"][0]["text"].as_str().unwrap().starts_with("Nothing"));

    let r = ask("tools/call", json!({"name": "write_to_owner", "arguments": {"text": "Put it in your calendar?"}}));
    assert_eq!(r["result"]["isError"], false, "{r}");
    phone.until(|p| p.texts == ["Put it in your calendar?"]);
    assert_eq!(ask("tools/call", json!({"name": "write_to_owner", "arguments": {}}))["result"]["isError"], true);

    // A second copy would break the keys.
    assert!(!program().status().unwrap().success());
    drop(ask);
    drop(to);
    assert!(run.wait().unwrap().success());
    std::fs::remove_dir_all(dir).unwrap();
}
