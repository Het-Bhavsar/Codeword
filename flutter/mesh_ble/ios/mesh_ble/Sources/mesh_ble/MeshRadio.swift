import CoreBluetooth
import Foundation

protocol MeshRadioListener: AnyObject {
  func linkUp(_ link: UInt64, dialer: Bool, maxChunk: Int)
  func chunk(_ link: UInt64, _ data: Data)
  func linkDown(_ link: UInt64)
  func radio(_ what: String)
}

/// Finds nearby phones and keeps connections to them. It carries bytes and
/// knows nothing about messages. Everything runs on `queue`.
///
/// Every phone advertises, scans, dials and answers. The engine drops the
/// spare link when two phones dial each other.
///
/// In the background iOS hides the service id from anything but iPhones, so an
/// Android phone cannot find a locked iPhone. The locked iPhone has to find
/// the Android phone.
final class MeshRadio: NSObject {
  // These must match `MeshRadio.kt`.
  private static let service = CBUUID(string: "7C0E4B52-5D0F-4F0E-9A3C-3F6A8B21D9E4")
  /// The phone that dialled writes here.
  private static let inbox = CBUUID(string: "7C0E4B53-5D0F-4F0E-9A3C-3F6A8B21D9E4")
  /// The phone that answered notifies here.
  private static let outbox = CBUUID(string: "7C0E4B54-5D0F-4F0E-9A3C-3F6A8B21D9E4")

  private static let maxDials = 4
  private static let maxWaiting = 8
  private static let dialTimeout: TimeInterval = 20
  private static let retry: TimeInterval = 30
  /// After the engine closed a link, which is mostly for being a duplicate.
  private static let afterClose: TimeInterval = 600
  /// iOS reports each phone once per scan, so start afresh to see it again.
  private static let rescan: TimeInterval = 60
  private static let maxQueued = 256 * 1024
  /// The most one characteristic may hold, whatever the connection allows.
  private static let maxValue = 512

  private final class Line {
    let id: UInt64
    let peripheral: CBPeripheral?
    let central: CBCentral?
    var inbox: CBCharacteristic?
    var queue: [Data] = []
    var queued = 0
    init(id: UInt64, peripheral: CBPeripheral? = nil, central: CBCentral? = nil) {
      self.id = id
      self.peripheral = peripheral
      self.central = central
    }
  }

  private let queue: DispatchQueue
  private weak var listener: MeshRadioListener?
  private var central: CBCentralManager!
  private var answerer: CBPeripheralManager!
  private var outboxCharacteristic: CBMutableCharacteristic?
  private var lines: [UInt64: Line] = [:]
  /// When each call began. Also keeps the objects alive, which iOS requires.
  private var dialing: [CBPeripheral: Date] = [:]
  private var notBefore: [UUID: Date] = [:]
  private var nextLink: UInt64 = 1
  private var scanStarted = Date.distantPast

  /// Create this as soon as the app launches. iOS relaunches the app for
  /// Bluetooth only if managers with the same identifiers appear at once.
  init(queue: DispatchQueue, listener: MeshRadioListener) {
    self.queue = queue
    self.listener = listener
    super.init()
    central = CBCentralManager(
      delegate: self, queue: queue, options: [CBCentralManagerOptionRestoreIdentifierKey: "mesh.central"])
    answerer = CBPeripheralManager(
      delegate: self, queue: queue, options: [CBPeripheralManagerOptionRestoreIdentifierKey: "mesh.answerer"])
  }

  func stop() {
    if central.state == .poweredOn {
      central.stopScan()
      for p in dialing.keys { central.cancelPeripheralConnection(p) }
    }
    if answerer.state == .poweredOn {
      answerer.stopAdvertising()
      answerer.removeAllServices()
    }
    dialing.removeAll()
    for line in Array(lines.values) { drop(line) }
    central.delegate = nil
    answerer.delegate = nil
  }

  /// Call every few seconds.
  func tick() {
    let now = Date()
    notBefore = notBefore.filter { $0.value > now }
    for (p, since) in dialing where now.timeIntervalSince(since) > Self.dialTimeout && p.state == .connected {
      // Connected but not answering. A phone that is merely out of range
      // stays in the list, because iOS keeps trying even while locked.
      listener?.radio("dial_timeout")
      central.cancelPeripheralConnection(p)
    }
    // Phones change address, so old ones pile up. Keep the newest.
    let idle = dialing.filter { $0.key.state != .connected }.sorted { $0.value > $1.value }
    for (p, _) in idle.dropFirst(Self.maxWaiting) {
      dialing[p] = nil
      central.cancelPeripheralConnection(p)
    }
    if now.timeIntervalSince(scanStarted) > Self.rescan { scan() }
  }

  func write(_ link: UInt64, _ chunk: Data) {
    guard let line = lines[link] else { return }
    if line.queued + chunk.count > Self.maxQueued {
      // The other phone has stopped reading.
      drop(line)
      return
    }
    line.queue.append(chunk)
    line.queued += chunk.count
    pump(line)
  }

  /// Hangs up because the engine asked. Reports nothing back.
  func close(_ link: UInt64) {
    guard let line = lines.removeValue(forKey: link) else { return }
    if let p = line.peripheral {
      notBefore[p.identifier] = Date() + Self.afterClose
      central.cancelPeripheralConnection(p)
    }
  }

  private func scan() {
    guard central.state == .poweredOn else { return }
    scanStarted = Date()
    central.stopScan()
    central.scanForPeripherals(withServices: [Self.service])
  }

  private func dial(_ p: CBPeripheral) {
    guard dialing[p] == nil, !lines.values.contains(where: { $0.peripheral == p }) else { return }
    guard Date() >= notBefore[p.identifier] ?? .distantPast else { return }
    // Calls that wait for a phone to come back do not count.
    let busy = dialing.keys.filter { $0.state == .connected }.count + lines.values.filter { $0.peripheral != nil }.count
    guard busy < Self.maxDials else { return }
    notBefore[p.identifier] = Date() + Self.retry
    listener?.radio("dialing")
    p.delegate = self
    dialing[p] = Date()
    central.connect(p)
  }

  private func line(of p: CBPeripheral) -> Line? { lines.values.first { $0.peripheral == p } }
  private func line(of c: CBCentral) -> Line? { lines.values.first { $0.central?.identifier == c.identifier } }

  /// Sends until iOS says its buffer is full, then waits for its callback.
  private func pump(_ line: Line) {
    while let chunk = line.queue.first {
      if let p = line.peripheral {
        guard let inbox = line.inbox, p.canSendWriteWithoutResponse else { return }
        p.writeValue(chunk, for: inbox, type: .withoutResponse)
      } else if let c = line.central, let out = outboxCharacteristic {
        guard answerer.updateValue(chunk, for: out, onSubscribedCentrals: [c]) else { return }
      }
      line.queue.removeFirst()
      line.queued -= chunk.count
    }
  }

  /// Ends a link and tells the engine.
  private func drop(_ line: Line) {
    guard lines.removeValue(forKey: line.id) != nil else { return }
    if let p = line.peripheral, central.state == .poweredOn { central.cancelPeripheralConnection(p) }
    listener?.linkDown(line.id)
  }

  private func add(_ line: Line, maxChunk: Int) {
    lines[line.id] = line
    nextLink += 1
    listener?.linkUp(line.id, dialer: line.peripheral != nil, maxChunk: min(maxChunk, Self.maxValue))
  }
}

// MARK: - Finding and dialling others

extension MeshRadio: CBCentralManagerDelegate, CBPeripheralDelegate {
  func centralManager(_ c: CBCentralManager, willRestoreState state: [String: Any]) {
    listener?.radio("relaunched_central")
    for p in state[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? [] {
      // The encryption of the old link is gone, so connect again from scratch.
      p.delegate = self
      dialing[p] = Date()
    }
  }

  func centralManagerDidUpdateState(_ c: CBCentralManager) {
    guard c.state == .poweredOn else {
      listener?.radio(c.state == .unauthorized ? "no_permission" : "off")
      dialing.removeAll()
      for line in lines.values.filter({ $0.peripheral != nil }) { drop(line) }
      return
    }
    listener?.radio("on")
    for p in dialing.keys {
      if p.state == .connected { c.cancelPeripheralConnection(p) } else { c.connect(p) }
    }
    scan()
  }

  func centralManager(
    _ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber
  ) {
    dial(p)
  }

  func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
    dialing[p] = Date()
    p.discoverServices([Self.service])
  }

  func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
    listener?.radio("dial_failed")
    dialing[p] = nil
  }

  func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
    listener?.radio("hung_up")
    dialing[p] = nil
    if let line = line(of: p) { drop(line) }
    if Date() >= notBefore[p.identifier] ?? .distantPast {
      // This request has no time limit. iOS completes it, even while locked,
      // when the phone comes back in range with the same address.
      dialing[p] = Date()
      c.connect(p)
    }
  }

  func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
    guard let s = p.services?.first(where: { $0.uuid == Self.service }) else { return giveUp(p, "no_service") }
    p.discoverCharacteristics([Self.inbox, Self.outbox], for: s)
  }

  func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
    guard let out = s.characteristics?.first(where: { $0.uuid == Self.outbox }) else {
      return giveUp(p, "no_service")
    }
    p.setNotifyValue(true, for: out)
  }

  func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {
    guard error == nil, ch.isNotifying,
      let inbox = ch.service?.characteristics?.first(where: { $0.uuid == Self.inbox })
    else { return giveUp(p, "subscribe_failed") }
    guard dialing.removeValue(forKey: p) != nil else { return }
    let line = Line(id: nextLink, peripheral: p)
    line.inbox = inbox
    add(line, maxChunk: p.maximumWriteValueLength(for: .withoutResponse))
  }

  func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
    if let line = line(of: p), let value = ch.value { listener?.chunk(line.id, value) }
  }

  func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) {
    if let line = line(of: p) { pump(line) }
  }

  /// The other app was closed or its Bluetooth restarted.
  func peripheral(_ p: CBPeripheral, didModifyServices invalidated: [CBService]) {
    if invalidated.contains(where: { $0.uuid == Self.service }) { giveUp(p, "service_gone") }
  }

  private func giveUp(_ p: CBPeripheral, _ why: String) {
    listener?.radio(why)
    notBefore[p.identifier] = Date() + Self.retry
    central.cancelPeripheralConnection(p)
  }
}

// MARK: - Being found and answering

extension MeshRadio: CBPeripheralManagerDelegate {
  func peripheralManager(_ m: CBPeripheralManager, willRestoreState state: [String: Any]) {
    listener?.radio("relaunched_answerer")
  }

  func peripheralManagerDidUpdateState(_ m: CBPeripheralManager) {
    guard m.state == .poweredOn else {
      for line in lines.values.filter({ $0.central != nil }) { drop(line) }
      return
    }
    // Also clears what iOS restored, so phones that were connected dial again.
    m.removeAllServices()
    let out = CBMutableCharacteristic(type: Self.outbox, properties: .notify, value: nil, permissions: .readable)
    let inbox = CBMutableCharacteristic(
      type: Self.inbox, properties: .writeWithoutResponse, value: nil, permissions: .writeable)
    outboxCharacteristic = out
    let s = CBMutableService(type: Self.service, primary: true)
    s.characteristics = [inbox, out]
    m.add(s)
  }

  func peripheralManager(_ m: CBPeripheralManager, didAdd service: CBService, error: Error?) {
    guard error == nil else {
      listener?.radio("service_failed")
      return
    }
    if m.isAdvertising { m.stopAdvertising() }
    // Only the service id. A name would identify the phone.
    m.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [Self.service]])
  }

  func peripheralManagerDidStartAdvertising(_ m: CBPeripheralManager, error: Error?) {
    listener?.radio(error == nil ? "advertising" : "advertise_failed")
  }

  func peripheralManager(_ m: CBPeripheralManager, central c: CBCentral, didSubscribeTo ch: CBCharacteristic) {
    if let old = line(of: c) { drop(old) }
    add(Line(id: nextLink, central: c), maxChunk: c.maximumUpdateValueLength)
  }

  func peripheralManager(_ m: CBPeripheralManager, central c: CBCentral, didUnsubscribeFrom ch: CBCharacteristic) {
    if let line = line(of: c) { drop(line) }
  }

  func peripheralManager(_ m: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
    for r in requests {
      if let line = line(of: r.central), let value = r.value { listener?.chunk(line.id, value) }
    }
  }

  func peripheralManagerIsReady(toUpdateSubscribers m: CBPeripheralManager) {
    for line in Array(lines.values) where line.central != nil { pump(line) }
  }
}
