// Stand-ins for the parts of Apple's CoreBluetooth the plugin uses, so its
// Swift can be type-checked on Linux. Written from Apple's documentation by
// hand. Passing here does not replace a build in Xcode.
import Foundation

public let CBCentralManagerOptionRestoreIdentifierKey = ""
public let CBPeripheralManagerOptionRestoreIdentifierKey = ""
public let CBCentralManagerRestoredStatePeripheralsKey = ""
public let CBAdvertisementDataServiceUUIDsKey = ""
public enum CBManagerState: Int { case unknown, resetting, unsupported, unauthorized, poweredOff, poweredOn }
public enum CBPeripheralState: Int { case disconnected, connecting, connected, disconnecting }
public enum CBCharacteristicWriteType: Int { case withResponse, withoutResponse }
public struct CBCharacteristicProperties: OptionSet {
  public let rawValue: UInt
  public init(rawValue: UInt) { self.rawValue = rawValue }
  public static let writeWithoutResponse = Self(rawValue: 4), notify = Self(rawValue: 16)
}
public struct CBAttributePermissions: OptionSet {
  public let rawValue: UInt
  public init(rawValue: UInt) { self.rawValue = rawValue }
  public static let readable = Self(rawValue: 1), writeable = Self(rawValue: 2)
}
open class CBUUID: NSObject { public init(string: String) {} }
open class CBAttribute: NSObject { public var uuid: CBUUID { fatalError() } }
open class CBService: CBAttribute { public var characteristics: [CBCharacteristic]? { fatalError() } }
open class CBMutableService: CBService {
  public init(type: CBUUID, primary: Bool) {}
  public override var characteristics: [CBCharacteristic]? { get { fatalError() } set {} }
}
open class CBCharacteristic: CBAttribute {
  public var service: CBService? { fatalError() }
  public var value: Data? { fatalError() }
  public var isNotifying: Bool { fatalError() }
}
open class CBMutableCharacteristic: CBCharacteristic {
  public init(type: CBUUID, properties: CBCharacteristicProperties, value: Data?, permissions: CBAttributePermissions) {}
}
open class CBPeer: NSObject { public var identifier: UUID { fatalError() } }
open class CBCentral: CBPeer { public var maximumUpdateValueLength: Int { fatalError() } }
open class CBPeripheral: CBPeer {
  public weak var delegate: CBPeripheralDelegate?
  public var state: CBPeripheralState { fatalError() }
  public var services: [CBService]? { fatalError() }
  public var canSendWriteWithoutResponse: Bool { fatalError() }
  public func maximumWriteValueLength(for: CBCharacteristicWriteType) -> Int { fatalError() }
  public func discoverServices(_: [CBUUID]?) {}
  public func discoverCharacteristics(_: [CBUUID]?, for: CBService) {}
  public func setNotifyValue(_: Bool, for: CBCharacteristic) {}
  public func writeValue(_: Data, for: CBCharacteristic, type: CBCharacteristicWriteType) {}
}
open class CBATTRequest: NSObject {
  public var central: CBCentral { fatalError() }
  public var value: Data?
}
open class CBManager: NSObject { public var state: CBManagerState { fatalError() } }
open class CBCentralManager: CBManager {
  public weak var delegate: CBCentralManagerDelegate?
  public init(delegate: CBCentralManagerDelegate?, queue: DispatchQueue?, options: [String: Any]? = nil) {}
  public func scanForPeripherals(withServices: [CBUUID]?, options: [String: Any]? = nil) {}
  public func stopScan() {}
  public func connect(_: CBPeripheral, options: [String: Any]? = nil) {}
  public func cancelPeripheralConnection(_: CBPeripheral) {}
}
open class CBPeripheralManager: CBManager {
  public weak var delegate: CBPeripheralManagerDelegate?
  public var isAdvertising: Bool { fatalError() }
  public init(delegate: CBPeripheralManagerDelegate?, queue: DispatchQueue?, options: [String: Any]? = nil) {}
  public func add(_: CBMutableService) {}
  public func removeAllServices() {}
  public func startAdvertising(_: [String: Any]?) {}
  public func stopAdvertising() {}
  public func updateValue(_: Data, for: CBMutableCharacteristic, onSubscribedCentrals: [CBCentral]?) -> Bool { fatalError() }
}
public protocol CBCentralManagerDelegate: NSObjectProtocol {
  func centralManagerDidUpdateState(_ central: CBCentralManager)
}
public protocol CBPeripheralDelegate: NSObjectProtocol {}
public protocol CBPeripheralManagerDelegate: NSObjectProtocol {
  func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager)
}
