import Foundation
import MeshNode

enum Action {
  /// `name` is the file to replace, such as `state`.
  case save(name: String, Data)
  case http(id: UInt64, method: String, url: String, body: Data)
  /// The sealed account, for a place that the phone backs up.
  case saveBackup(Data)
  case wipe
  case write(link: UInt64, chunk: Data)
  case close(link: UInt64)
  case event(String)
  case reply(String)
}

/// One Rust engine. Call it from a single queue. Its functions are in
/// `node/src/ffi.rs`.
final class Node {
  private let handle: OpaquePointer
  private let now: () -> UInt64

  /// State, vault and bulk. None makes a new identity. Nil means they could not
  /// be read.
  init?(key: Data, files: [Data], name: String, now: @escaping () -> UInt64) {
    let packed = files.isEmpty ? [] : Self.sized(files[0]) + Self.sized(files[1]) + [UInt8](files[2])
    let (k, f, n) = ([UInt8](key), packed, Array(name.utf8))
    guard let h = mesh_open(k, k.count, f, f.count, n, n.count, now()) else { return nil }
    handle = h
    self.now = now
  }

  /// Nil if the words do not open this backup.
  init?(key: Data, words: String, backup: Data, now: @escaping () -> UInt64) {
    let (k, w, f) = ([UInt8](key), Array(words.utf8), [UInt8](backup))
    guard let h = mesh_recover(k, k.count, w, w.count, f, f.count, now()) else { return nil }
    handle = h
    self.now = now
  }

  private static func sized(_ d: Data) -> [UInt8] {
    withUnsafeBytes(of: UInt32(d.count).bigEndian) { Array($0) } + [UInt8](d)
  }

  /// Text of a voice note, as JSON. Takes seconds, so not on the main queue.
  static func writeOut(_ json: String, _ note: Data) -> String {
    let data = sized(Data(json.utf8)) + [UInt8](note)
    var n = 0
    let p = mesh_write_out(data, data.count, &n)
    defer { mesh_free(p, n) }
    return String(decoding: UnsafeBufferPointer(start: p, count: n), as: UTF8.self)
  }

  deinit { mesh_close(handle) }

  func linkUp(_ link: UInt64, dialer: Bool, maxChunk: Int) -> [Action] {
    call(1, link, [dialer ? 1 : 0, UInt8(maxChunk >> 8 & 0xFF), UInt8(maxChunk & 0xFF)])
  }
  func chunk(_ link: UInt64, _ data: Data) -> [Action] { call(2, link, [UInt8](data)) }
  func linkDown(_ link: UInt64) -> [Action] { call(3, link) }
  func tick(online: Bool) -> [Action] { call(4, online ? 1 : 0) }
  func command(_ json: String) -> [Action] { call(5, 0, Array(json.utf8)) }
  func command(_ json: String, file: Data) -> [Action] { call(8, 0, Self.sized(Data(json.utf8)) + [UInt8](file)) }

  /// `answer` is nil if the request failed.
  func answered(_ id: UInt64, _ answer: Data?) -> [Action] { call(6, id, answer.map { [1] + [UInt8]($0) } ?? [0]) }

  /// Nil while the PIN has not been entered.
  func openFile(_ sealed: Data) -> Data? {
    let out = raw(7, 0, [UInt8](sealed))
    return out.count < 13 ? nil : Data(out[13...])
  }

  private func raw(_ op: UInt32, _ link: UInt64, _ data: [UInt8]) -> [UInt8] {
    var length = 0
    let out = mesh_call(handle, op, link, now(), data, data.count, &length)
    defer { mesh_free(out, length) }
    return Array(UnsafeBufferPointer(start: out, count: length))
  }

  private func call(_ op: UInt32, _ link: UInt64 = 0, _ data: [UInt8] = []) -> [Action] {
    let bytes = raw(op, link, data)
    var at = 0
    func number(_ size: Int) -> UInt64 {
      defer { at += size }
      return bytes[at..<at + size].reduce(0) { $0 << 8 | UInt64($1) }
    }
    var out: [Action] = []
    while at < bytes.count {
      let kind = number(1)
      let id = number(8)
      let size = Int(number(4))
      let body = Data(bytes[at..<at + size])
      at += size
      switch kind {
      case 1: out.append(.save(name: "state", body))
      case 6: out.append(.save(name: "vault", body))
      case 7: out.append(.save(name: "bulk", body))
      case 8: out.append(.save(name: "file_\(id)", body))
      // There is no Tor app to go through on an iPhone, and going around it would be worse than failing.
      case 13: out.append(.http(id: id, method: "", url: "", body: Data()))
      case 9:
        let b = [UInt8](body)
        let urlAt = 1 + Int(b[0]) + 2
        let bodyAt = urlAt + (Int(b[urlAt - 2]) << 8 | Int(b[urlAt - 1]))
        out.append(.http(
          id: id, method: String(decoding: b[1..<urlAt - 2], as: UTF8.self),
          url: String(decoding: b[urlAt..<bodyAt], as: UTF8.self), body: Data(b[bodyAt...])))
      case 10: out.append(.wipe)
      case 12: out.append(.saveBackup(body))
      case 2: out.append(.write(link: id, chunk: body))
      case 3: out.append(.close(link: id))
      case 4: out.append(.event(String(decoding: body, as: UTF8.self)))
      default: out.append(.reply(String(decoding: body, as: UTF8.self)))
      }
    }
    return out
  }
}
