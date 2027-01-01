import Foundation
import Network
import Security
import UserNotifications

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// The engine and the radio, running with or without Flutter's screens.
public final class MeshCore: NSObject, MeshRadioListener {
  public static let shared = MeshCore()

  private static let tickSeconds: TimeInterval = 5
  private static let logBytes = 512 * 1024
  private static let answerBytes = 17 * 1024 * 1024
  /// The relay answers a wait only when there is news, 230 seconds at most.
  private static let waitSeconds: TimeInterval = 260

  private let queue = DispatchQueue(label: "mesh")
  private let folder: URL
  private var node: Node?
  private var radio: MeshRadio?
  private var timer: DispatchSourceTimer?
  private var lastTick = Date.distantPast
  private var pushToken: Data?
  private var listener: ((String) -> Void)?

  private let network = NWPathMonitor()
  private var online = false
  private let web: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 30
    // The usual ones name the iOS version and the person's language.
    c.httpAdditionalHeaders = ["User-Agent": "mesh", "Accept-Language": "*"]
    return URLSession(configuration: c)
  }()

  /// The account, sealed with the recovery key. Outside `folder`, because the
  /// phone's own backup may take this file and nothing else.
  let backup = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("account.meshbackup")

  /// Also true on a new phone, if the old one's backup was put back.
  var hasBackup: Bool { FileManager.default.fileExists(atPath: backup.path) }

  private func stored(_ name: String) -> URL { folder.appendingPathComponent(name) }
  private var logFile: URL { folder.appendingPathComponent("log.txt") }

  override private init() {
    var base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("mesh", isDirectory: true)
    try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    // A backup could bring back old keys, which must never be used twice.
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? base.setResourceValues(values)
    folder = base
    super.init()
    network.pathUpdateHandler = { [weak self] in self?.online = $0.status == .satisfied }
    network.start(queue: queue)
  }

  /// Call this from `application(_:didFinishLaunchingWithOptions:)`. iOS may
  /// have launched the app only to handle Bluetooth, with no screen.
  public func resume() {
    if isSetUp { start(name: "") { _ in } }
  }

  var isSetUp: Bool { FileManager.default.fileExists(atPath: stored("state").path) }

  // MARK: Waking a closed app

  /// From `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)`.
  public func canBeWoken(by token: Data) {
    queue.async {
      self.pushToken = token
      self.tellPush()
    }
  }

  /// Whether the relay may wake this phone through Apple.
  var wakes: Bool {
    get { UserDefaults.standard.object(forKey: "wakes") as? Bool ?? true }
    set {
      UserDefaults.standard.set(newValue, forKey: "wakes")
      queue.async { self.tellPush() }
    }
  }

  private func tellPush() {
    guard let n = node, let t = pushToken else { return }
    let hex = t.map { String(format: "%02x", $0) }.joined()
    run(n.command(#"{"cmd":"push","token":"\#(hex)","on":\#(wakes)}"#))
  }

  /// A notice from Apple came. iOS gives about 30 seconds to fetch the message.
  public func woken(done: @escaping () -> Void) {
    queue.async { self.note("woken") }
    resume()
    catchUp()
    queue.asyncAfter(deadline: .now() + 20) { DispatchQueue.main.async(execute: done) }
  }

  /// The person opened the app, so the notices have done their work.
  public func opened() {
    UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    catchUp()
  }

  /// Requests die while the app is asleep.
  private func catchUp() {
    queue.async {
      if let n = self.node { self.run(n.command(#"{"cmd":"woken"}"#)) }
      self.tick()
    }
  }

  /// Flutter, while its screens are running. Called on the main thread.
  func listen(_ f: ((String) -> Void)?) { queue.async { self.listener = f } }

  /// `done` gets nil if it worked, otherwise what went wrong.
  func start(name: String, done: @escaping (String?) -> Void) {
    queue.async {
      let problem = self.load(name)
      if problem == nil, self.radio == nil {
        self.radio = MeshRadio(queue: self.queue, listener: self)
        let t = DispatchSource.makeTimerSource(queue: self.queue)
        t.schedule(deadline: .now(), repeating: Self.tickSeconds)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        self.timer = t
      }
      DispatchQueue.main.async { done(problem) }
    }
  }

  /// Brings an account back from `file`, or from the backup on this phone.
  /// Call `start` next. `done` gets nil if it worked.
  func recover(_ words: String, _ file: Data?, done: @escaping (String?) -> Void) {
    queue.async {
      let problem = self.bringBack(words, file)
      DispatchQueue.main.async { done(problem) }
    }
  }

  private func bringBack(_ words: String, _ file: Data?) -> String? {
    if isSetUp || node != nil { return "AlreadySetUp" }
    guard let data = file ?? (try? Data(contentsOf: backup)) else { return "NoBackup" }
    Biometric.clear()
    guard let key = storageKey() else { return "KeyUnavailable" }
    node = Node(key: key, words: words, backup: data) { UInt64(Date().timeIntervalSince1970) }
    tellPush()
    return node == nil ? "WrongWords" : nil
  }

  func stop() { queue.async { self.halt() } }

  private func halt() {
    timer?.cancel()
    timer = nil
    radio?.stop()
    radio = nil
  }

  func command(_ json: String, done: @escaping (String) -> Void) {
    queue.async {
      let reply = self.node.flatMap { self.run($0.command(json)) } ?? #"{"error":"NotStarted"}"#
      DispatchQueue.main.async { done(reply) }
    }
  }

  func sendFile(_ json: String, _ file: Data, done: @escaping (String) -> Void) {
    queue.async {
      let reply = self.node.flatMap { self.run($0.command(json, file: file)) } ?? #"{"error":"NotStarted"}"#
      DispatchQueue.main.async { done(reply) }
    }
  }

  /// Gives nil if the file is gone or the app is locked.
  func openFile(_ number: Int64, done: @escaping (Data?) -> Void) {
    queue.async {
      let sealed = try? Data(contentsOf: self.stored("file_\(number)"))
      let data = sealed.flatMap { self.node?.openFile($0) }
      DispatchQueue.main.async { done(data) }
    }
  }

  func deleteFile(_ number: Int64) {
    queue.async { try? FileManager.default.removeItem(at: self.stored("file_\(number)")) }
  }

  func readLog(done: @escaping (String) -> Void) {
    queue.async {
      let text = (try? String(contentsOf: self.logFile, encoding: .utf8)) ?? ""
      DispatchQueue.main.async { done(text) }
    }
  }

  private func load(_ name: String) -> String? {
    if node != nil { return nil }
    var saved: [Data] = []
    if isSetUp {
      // Fails between a restart and the first unlock. The next launch retries.
      guard let state = try? Data(contentsOf: stored("state")), !state.isEmpty,
        let vault = try? Data(contentsOf: stored("vault"))
      else { return "StorageFailed" }
      // This one may be missing. It holds other people's messages.
      saved = [state, vault, (try? Data(contentsOf: stored("bulk"))) ?? Data()]
    }
    // The Keychain outlives a deleted app, and the old PIN is no use here.
    if !isSetUp { Biometric.clear() }
    guard let key = storageKey() else { return "KeyUnavailable" }
    // Never replace a file that cannot be read: it holds the only keys.
    node = Node(key: key, files: saved, name: name) { UInt64(Date().timeIntervalSince1970) }
    tellPush()
    return node == nil ? "Damaged" : nil
  }

  private func tick() {
    lastTick = Date()
    radio?.tick()
    if let n = node { run(n.tick(online: online)) }
  }

  private var waiting: [Action] = []
  private var running = false

  /// Carries out actions in the order the engine gave them, and returns the
  /// reply if there was one. A failed write can bring more actions in the
  /// middle, and those must wait or messages would arrive scrambled.
  @discardableResult
  private func run(_ actions: [Action]) -> String? {
    waiting += actions
    if running { return nil }
    running = true
    defer { running = false }
    var reply: String?
    while !waiting.isEmpty {
      switch waiting.removeFirst() {
      case .save(let name, let d):
        if !save(stored(name), d) {
          // Sending now could reuse a key after a restart.
          note("save_failed")
          waiting = []
          reply = #"{"error":"StorageFailed"}"#
        }
      case .saveBackup(let d):
        // Not worth stopping for: the next change tries again.
        if !save(backup, d) { note("backup_failed") }
      case .write(let link, let chunk): radio?.write(link, chunk)
      case .close(let link): radio?.close(link)
      case .http(let id, let method, let url, let body): request(id, method, url, body)
      case .wipe: wipe()
      case .event(let json): announce(json)
      case .reply(let json): reply = json
      }
    }
    return reply
  }

  private func save(_ file: URL, _ d: Data) -> Bool {
    // Readable while locked, once the phone was unlocked after a restart.
    let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    return (try? d.write(to: file, options: options)) != nil
  }

  /// The Keychain key goes first: without it, leftovers on the flash chip
  /// cannot be read.
  private func wipe() {
    SecItemDelete(Self.keyItem as CFDictionary)
    Biometric.clear()
    try? FileManager.default.removeItem(at: backup)
    let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    for f in files ?? [] { try? FileManager.default.removeItem(at: f) }
    waiting.removeAll { if case .reply = $0 { return false } else { return true } }
    node = nil
    halt()
  }

  private func request(_ id: UInt64, _ method: String, _ url: String, _ body: Data) {
    guard let asker = node else { return }
    var ask: URLRequest?
    if let u = URL(string: url) {
      ask = URLRequest(url: u)
      ask?.httpMethod = method
      if method != "GET" { ask?.httpBody = body }
      if url.hasSuffix("/w") { ask?.timeoutInterval = Self.waitSeconds }
    }
    let finish = { [weak self] (answer: Data?) in
      guard let self = self else { return }
      self.queue.async {
        // After a wipe, a new engine reuses the same numbers.
        if self.node === asker { self.run(asker.answered(id, answer)) }
      }
    }
    guard let ask = ask else { return finish(nil) }
    web.dataTask(with: ask) { data, response, _ in
      let ok = (response as? HTTPURLResponse)?.statusCode == 200
      finish(ok && (data?.count ?? 0) <= Self.answerBytes ? data : nil)
    }.resume()
  }

  private func announce(_ json: String) {
    let parsed = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
    let type = parsed?["type"] as? String ?? ""
    note("event_\(type)")
    if let f = listener {
      DispatchQueue.main.async { f(json) }
    }
    let isHelp = type == "help" && parsed?["what"] as? String == "call"
    // What this person wrote on another device is no news.
    let isNews = type == "message" && parsed?["mine"] as? Bool != true
      || type == "name" && parsed?["what"] as? String == "asked"
    // Apple has shown that one already.
    let isShown = parsed?["pushed"] as? Bool == true
    if isHelp || (isNews || type == "locked_message") && !isShown {
      // iOS shows this only when the app is not open. No text: a locked screen
      // would show it to anyone.
      let content = UNMutableNotificationContent()
      content.title = isHelp ? "Someone nearby calls for help" : "New message"
      content.sound = .default
      UNUserNotificationCenter.current().add(
        UNNotificationRequest(identifier: isHelp ? "help" : "message", content: content, trigger: nil))
    }
  }

  // MARK: Radio

  /// Timers stop while the app is suspended, but Bluetooth wakes it, so catch up.
  private func awake(_ f: (Node) -> [Action]) {
    if let n = node { run(f(n)) }
    if Date().timeIntervalSince(lastTick) > Self.tickSeconds { tick() }
  }

  func linkUp(_ link: UInt64, dialer: Bool, maxChunk: Int) {
    note("link_up_\(link)_\(dialer ? "dialed" : "answered")_\(maxChunk)")
    awake { $0.linkUp(link, dialer: dialer, maxChunk: maxChunk) }
  }

  func chunk(_ link: UInt64, _ data: Data) { awake { $0.chunk(link, data) } }

  func linkDown(_ link: UInt64) {
    note("link_down_\(link)")
    awake { $0.linkDown(link) }
  }

  func radio(_ what: String) {
    note(what)
    if let f = listener {
      DispatchQueue.main.async { f(#"{"id":0,"type":"radio","what":"\#(what)"}"#) }
    }
  }

  /// Times of radio events, to study locked phones. Holds no message text.
  private func note(_ what: String) {
    let text = Data("\(Int(Date().timeIntervalSince1970 * 1000)) \(what)\n".utf8)
    guard let h = try? FileHandle(forWritingTo: logFile) else {
      try? text.write(to: logFile)
      return
    }
    defer { try? h.close() }
    if let size = try? h.seekToEnd(), size > Self.logBytes { try? h.truncate(atOffset: 0) }
    try? h.write(contentsOf: text)
  }

  // MARK: Key

  private static let keyItem: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "mesh",
    kSecAttrAccount as String: "storage",
  ]

  private func storageKey() -> Data? {
    let base = Self.keyItem
    var found: CFTypeRef?
    let status = SecItemCopyMatching(
      base.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &found)
    if status == errSecSuccess { return found as? Data }
    // Any other error, such as a phone not yet unlocked, must not make a new key.
    guard status == errSecItemNotFound, !isSetUp else { return nil }
    var key = Data(count: 32)
    let made = key.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
    guard made == errSecSuccess else { return nil }
    let item = base.merging([
      kSecValueData as String: key,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]) { $1 }
    return SecItemAdd(item as CFDictionary, nil) == errSecSuccess ? key : nil
  }
}
