//! The C functions Swift calls and the JNI functions Kotlin calls.
//!
//! A call returns its actions as bytes, each one
//! `kind u8 | number u64 | length u32 | data`, big-endian. Kinds: 1 save state,
//! 2 write, 3 close, 4 event, 5 reply, 6 save vault, 7 save bulk, 8 save file,
//! 9 request (data = `method length u8 | method | url length u16 | url | body`),
//! 10 wipe, 11 contents of an opened file, 12 save backup, 13 request through
//! Tor (data as in 9), which must fail if Tor is not there.

use crate::{Action, Node};
use serde_json::Value;
use jni::{JNIEnv, objects::{JByteArray, JClass}, sys::{jbyteArray, jint, jlong}};
use std::{panic::{AssertUnwindSafe, catch_unwind}, sync::Mutex};

pub struct Handle(Mutex<Node>);

fn encode(actions: Vec<Action>) -> Vec<u8> {
    let mut out = vec![];
    for a in actions {
        let (kind, link, data) = match a {
            Action::Save(d) => (1u8, 0, d),
            Action::Write { link, chunk } => (2, link, chunk),
            Action::Close { link } => (3, link, vec![]),
            Action::Event(v) => (4, 0, v.to_string().into_bytes()),
            Action::Reply(v) => (5, 0, v.to_string().into_bytes()),
            Action::SaveVault(d) => (6, 0, d),
            Action::SaveBulk(d) => (7, 0, d),
            Action::SaveFile { file, sealed } => (8, file, sealed),
            Action::Http { id, method, url, body, tor } => {
                let head = [&[method.len() as u8], method.as_bytes(), &(url.len() as u16).to_be_bytes(), url.as_bytes()];
                (if tor { 13 } else { 9 }, id, [&head.concat()[..], &body].concat())
            }
            Action::Wipe => (10, 0, vec![]),
            Action::SaveRecovery(d) => (12, 0, d),
        };
        put(&mut out, kind, link, &data);
    }
    out
}

fn put(out: &mut Vec<u8>, kind: u8, number: u64, data: &[u8]) {
    out.push(kind);
    out.extend(number.to_be_bytes());
    out.extend((data.len() as u32).to_be_bytes());
    out.extend(data);
}

/// Splits `length u32 | first | rest`.
fn halves(data: &[u8]) -> Option<(&[u8], &[u8])> {
    let (n, rest) = data.split_first_chunk::<4>()?;
    rest.split_at_checked(u32::from_be_bytes(*n) as usize)
}

/// `files` is `length u32 | state | length u32 | vault | bulk`, or empty to make
/// a new identity. Null means they could not be read.
fn open(key: &[u8], files: &[u8], name: &str, now: u64) -> *mut Handle {
    let Ok(key) = key.try_into() else { return std::ptr::null_mut() };
    let node = catch_unwind(|| {
        if files.is_empty() {
            return Some(Node::create(name, key));
        }
        let (state, rest) = halves(files)?;
        let (vault, bulk) = halves(rest)?;
        Node::restore(state, vault, bulk, key, now)
    });
    boxed(node)
}

/// Null if the words or the file are wrong.
fn recover(key: &[u8], words: &[u8], file: &[u8], now: u64) -> *mut Handle {
    let Ok(key) = key.try_into() else { return std::ptr::null_mut() };
    boxed(catch_unwind(|| Node::recover(&String::from_utf8_lossy(words), file, key, now)))
}

fn boxed(node: std::thread::Result<Option<Node>>) -> *mut Handle {
    match node {
        Ok(Some(n)) => Box::into_raw(Box::new(Handle(Mutex::new(n)))),
        _ => std::ptr::null_mut(),
    }
}

/// Ops: 1 link up (data = dialer u8, max chunk u16), 2 chunk, 3 link down,
/// 4 tick (link = 1 if online), 5 command (data = JSON), 6 request done
/// (link = its number, data = 1 and the answer, or 0), 7 open a file (data = as
/// saved), 8 command with a file (data = `length u32 | JSON | file`).
///
/// A panic returns no actions. It also poisons the lock, so later calls return
/// none either, rather than carrying on with keys in an unknown state.
fn call(h: &Handle, op: u32, link: u64, now: u64, data: &[u8]) -> Vec<u8> {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(mut n) = h.0.lock() else { return vec![] };
        encode(match (op, data) {
            (1, [dialer, hi, lo]) => n.link_up(link, *dialer != 0, u16::from_be_bytes([*hi, *lo]) as usize, now),
            (2, chunk) => n.on_chunk(link, chunk, now),
            (3, _) => n.link_down(link, now),
            (4, _) => n.tick(now, link == 1),
            (5, json) => n.command(&parse(json), now),
            (6, [1, body @ ..]) => n.on_http(link, Some(body), now),
            (6, _) => n.on_http(link, None, now),
            (7, sealed) => {
                let mut out = vec![];
                if let Some(d) = n.open_file(sealed) {
                    put(&mut out, 11, 0, &d);
                }
                return out;
            }
            (8, data) => {
                let (json, file) = halves(data).unwrap_or_default();
                n.command_with(&parse(json), file, now)
            }
            _ => vec![],
        })
    }))
    .unwrap_or_default()
}

fn parse(json: &[u8]) -> Value {
    serde_json::from_slice(json).unwrap_or_default()
}

/// Turns a voice note into text. `data` is `length u32 | JSON | note`, and the
/// JSON has the paths `model` and `vad`, and `lang`. Takes seconds, and needs no
/// engine, so call it from its own thread. Returns JSON with `ok` or `error`.
fn write_out(data: &[u8]) -> Vec<u8> {
    let done = catch_unwind(|| {
        let (json, note) = halves(data)?;
        let j = parse(json);
        let text = |k: &str| j[k].as_str().unwrap_or_default();
        Some(mesh_voice::write_out(text("model").as_ref(), text("vad").as_ref(), text("lang"), note))
    });
    match done {
        Ok(Some(Ok(t))) => serde_json::json!({"ok": t}),
        Ok(Some(Err(e))) => serde_json::json!({"error": format!("{e:?}")}),
        _ => serde_json::json!({"error": "Audio"}),
    }
    .to_string()
    .into_bytes()
}

unsafe fn slice<'a>(p: *const u8, n: usize) -> &'a [u8] {
    if p.is_null() || n == 0 { &[] } else { unsafe { std::slice::from_raw_parts(p, n) } }
}

/// # Safety
/// Each pointer must be valid for its length.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mesh_open(
    key: *const u8, key_len: usize, files: *const u8, files_len: usize, name: *const u8, name_len: usize, now: u64,
) -> *mut Handle {
    let (k, f, n) = unsafe { (slice(key, key_len), slice(files, files_len), slice(name, name_len)) };
    open(k, f, &String::from_utf8_lossy(n), now)
}

/// # Safety
/// `h` must come from `mesh_open` and not be closed. Free the result with
/// `mesh_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mesh_call(
    h: *const Handle, op: u32, link: u64, now: u64, data: *const u8, len: usize, out_len: *mut usize,
) -> *mut u8 {
    let out = call(unsafe { &*h }, op, link, now, unsafe { slice(data, len) }).into_boxed_slice();
    unsafe { *out_len = out.len() };
    Box::into_raw(out) as *mut u8
}

/// # Safety
/// `data` must be valid for its length. Free the result with `mesh_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mesh_write_out(data: *const u8, len: usize, out_len: *mut usize) -> *mut u8 {
    let out = write_out(unsafe { slice(data, len) }).into_boxed_slice();
    unsafe { *out_len = out.len() };
    Box::into_raw(out) as *mut u8
}

/// # Safety
/// `p` and `len` must come from one `mesh_call` or `mesh_write_out`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mesh_free(p: *mut u8, len: usize) {
    drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(p, len)) });
}

/// # Safety
/// Each pointer must be valid for its length.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mesh_recover(
    key: *const u8, key_len: usize, words: *const u8, words_len: usize, file: *const u8, file_len: usize, now: u64,
) -> *mut Handle {
    unsafe { recover(slice(key, key_len), slice(words, words_len), slice(file, file_len), now) }
}

/// # Safety
/// `h` must come from `mesh_open` or `mesh_recover`, and must not be used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mesh_close(h: *mut Handle) {
    drop(unsafe { Box::from_raw(h) });
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_dev_meshchat_mesh_1ble_MeshNative_open<'a>(
    env: JNIEnv<'a>, _: JClass<'a>, key: JByteArray<'a>, files: JByteArray<'a>, name: JByteArray<'a>, now: jlong,
) -> jlong {
    let get = |a: &JByteArray| env.convert_byte_array(a).unwrap_or_default();
    open(&get(&key), &get(&files), &String::from_utf8_lossy(&get(&name)), now as u64) as jlong
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_dev_meshchat_mesh_1ble_MeshNative_recover<'a>(
    env: JNIEnv<'a>, _: JClass<'a>, key: JByteArray<'a>, words: JByteArray<'a>, file: JByteArray<'a>, now: jlong,
) -> jlong {
    let get = |a: &JByteArray| env.convert_byte_array(a).unwrap_or_default();
    recover(&get(&key), &get(&words), &get(&file), now as u64) as jlong
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_dev_meshchat_mesh_1ble_MeshNative_call<'a>(
    env: JNIEnv<'a>, _: JClass<'a>, h: jlong, op: jint, link: jlong, now: jlong, data: JByteArray<'a>,
) -> jbyteArray {
    let data = env.convert_byte_array(&data).unwrap_or_default();
    let out = call(unsafe { &*(h as *const Handle) }, op as u32, link as u64, now as u64, &data);
    env.byte_array_from_slice(&out).map(|a| a.into_raw()).unwrap_or(std::ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_dev_meshchat_mesh_1ble_MeshNative_writeOut<'a>(
    env: JNIEnv<'a>, _: JClass<'a>, data: JByteArray<'a>,
) -> jbyteArray {
    let out = write_out(&env.convert_byte_array(&data).unwrap_or_default());
    env.byte_array_from_slice(&out).map(|a| a.into_raw()).unwrap_or(std::ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_dev_meshchat_mesh_1ble_MeshNative_close<'a>(_: JNIEnv<'a>, _: JClass<'a>, h: jlong) {
    unsafe { mesh_close(h as *mut Handle) }
}
