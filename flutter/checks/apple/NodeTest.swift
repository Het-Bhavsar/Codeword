// Runs the real Rust engine through the plugin's Swift bridge: two phones add
// each other and one message crosses.
import Foundation

@main struct NodeTest {
  static func main() {
    func node(_ b: UInt8, _ name: String) -> Node {
      Node(key: Data(repeating: b, count: 32), files: [], name: name) { 1_800_000_000 }!
    }
    var disk: [String: Data] = [:]
    var asked: [String] = []
    let phones = [node(1, "Asha"), node(2, "Ben")]
    var got: [String] = []
    func run(_ from: Int, _ actions: [Action]) -> [String: Any] {
      var reply: [String: Any] = [:]
      // First in, first out, as on a real link.
      var queue = actions.map { (from, $0) }
      while !queue.isEmpty {
        let (i, a) = queue.removeFirst()
        switch a {
        case .write(_, let chunk): queue += phones[1 - i].chunk(7, chunk).map { (1 - i, $0) }
        case .event(let j): got.append("\(i) \(j)")
        case .reply(let j): reply = try! JSONSerialization.jsonObject(with: Data(j.utf8)) as! [String: Any]
        case .save(let name, let d): if i == 1 { disk[name] = d }
        case .saveBackup(let d): disk["backup"] = d
        case .http(_, let method, let url, let body): asked.append("\(method) \(url) \(body.count)")
        default: break
        }
      }
      return reply["ok"] as? [String: Any] ?? [:]
    }
    let card = run(0, phones[0].command(#"{"cmd":"invite"}"#))["card"]!
    let reply = run(1, phones[1].command(#"{"cmd":"accept","card":"\#(card)"}"#))["card"]!
    _ = run(0, phones[0].command(#"{"cmd":"finish","card":"\#(reply)"}"#))
    _ = run(1, phones[1].linkUp(7, dialer: false, maxChunk: 182))
    _ = run(0, phones[0].linkUp(7, dialer: true, maxChunk: 182))
    _ = run(0, phones[0].command(#"{"cmd":"send","contact":1,"text":"નમસ્તે from Swift"}"#))
    precondition(got.contains { $0.hasPrefix("1 ") && $0.contains("નમસ્તે from Swift") }, "\(got)")
    precondition(Node(key: Data(repeating: 1, count: 32), files: [Data([1]), Data([2]), Data()], name: "") { 0 } == nil)

    _ = run(1, phones[1].command(#"{"cmd":"set_pin","pin":"246810"}"#))
    let again = Node(key: Data(repeating: 2, count: 32), files: [disk["state"]!, disk["vault"]!, Data()], name: "") { 1_800_000_000 }!
    precondition(run(1, again.command(#"{"cmd":"status"}"#))["locked"] as? Bool == true)
    precondition(run(1, again.command(#"{"cmd":"unlock","pin":"246810"}"#)).isEmpty)
    precondition(run(1, again.command(#"{"cmd":"status"}"#))["locked"] as? Bool == false)

    let words = run(0, phones[0].command(#"{"cmd":"new_recovery"}"#))["words"] as! String
    _ = run(0, phones[0].command(#"{"cmd":"keep_recovery","words":"\#(words)"}"#))
    precondition(Node(key: Data(repeating: 3, count: 32), words: words + " x", backup: disk["backup"]!) { 0 } == nil)
    precondition(Node(key: Data(repeating: 3, count: 32), words: words, backup: disk["backup"]!) { 0 } != nil)

    _ = run(0, phones[0].command(#"{"cmd":"set_relay","url":"https://relay.example"}"#))
    let file = Data(repeating: 7, count: 50_000)
    let sent = run(0, phones[0].command(
      #"{"cmd":"send_file","contact":1,"name":"a.bin","mime":"x/y","caption":""}"#, file: file))
    precondition(sent["file"] is String)
    _ = run(0, phones[0].tick(online: true))
    precondition(asked.contains { $0.hasPrefix("PUT https://relay.example/b/") }, "\(asked)")
    precondition(phones[0].answered(999, nil).isEmpty && phones[0].openFile(Data([1, 2])) == nil)
    let wiped = phones[0].command(#"{"cmd":"wipe"}"#)
    if case .wipe = wiped[0] {} else { preconditionFailure() }
    print("Swift bridge: message, PIN, recovery, file and wipe work")
  }
}
