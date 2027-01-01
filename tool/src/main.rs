use codeword_mcp::Tool;
use std::{
    io::{self, BufRead, Write},
    path::PathBuf,
    sync::{Arc, Mutex},
    time::Duration,
};

const HELP: &str = "codeword-mcp add RELAY   connect to your phone: paste its code, then give the answer to the phone
codeword-mcp             run, for an AI tool that starts it

Everything is kept in $CODEWORD_MCP_DIR, or ~/.codeword-mcp. It is not encrypted there.";

fn main() -> io::Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let dir = std::env::var_os("CODEWORD_MCP_DIR").map(PathBuf::from).or_else(|| Some(std::env::home_dir()?.join(".codeword-mcp")));
    let dir = dir.ok_or_else(|| io::Error::other("set CODEWORD_MCP_DIR"))?;
    match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        [] => serve(Tool::open(dir)?),
        ["add", relay] => {
            eprintln!("Paste the code from your phone, then press Enter:");
            let mut code = String::new();
            io::stdin().lock().read_line(&mut code)?;
            let answer = Tool::open(dir)?.add(relay, code.trim())?;
            eprintln!("\nPaste this into the app, where you got the code:\n");
            println!("{answer}");
            Ok(())
        }
        _ => {
            eprintln!("{HELP}");
            Ok(())
        }
    }
}

fn serve(tool: Tool) -> io::Result<()> {
    let tool = Arc::new(Mutex::new(tool));
    let other = tool.clone();
    std::thread::spawn(move || {
        loop {
            if let Err(e) = other.lock().unwrap().tick() {
                eprintln!("{e}");
            }
            std::thread::sleep(Duration::from_secs(5));
        }
    });
    for line in io::stdin().lock().lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        if let Some(a) = tool.lock().unwrap().answer(&line) {
            let mut out = io::stdout().lock();
            writeln!(out, "{a}")?;
            out.flush()?;
        }
    }
    Ok(())
}
