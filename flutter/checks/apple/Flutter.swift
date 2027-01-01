// See CoreBluetooth.swift.
@_exported import Foundation

public protocol FlutterBinaryMessenger {}
public typealias FlutterResult = (Any?) -> Void
public typealias FlutterEventSink = (Any?) -> Void
public let FlutterMethodNotImplemented = NSObject()
open class FlutterError: NSObject { public init(code: String, message: String?, details: Any?) {} }
open class FlutterStandardTypedData: NSObject {
  public let data: Data
  public init(bytes: Data) { data = bytes }
}
open class FlutterMethodCall: NSObject {
  public var method: String { fatalError() }
  public var arguments: Any? { fatalError() }
}
open class FlutterMethodChannel: NSObject { public init(name: String, binaryMessenger: FlutterBinaryMessenger) {} }
open class FlutterEventChannel: NSObject {
  public init(name: String, binaryMessenger: FlutterBinaryMessenger) {}
  public func setStreamHandler(_: FlutterStreamHandler?) {}
}
public protocol FlutterStreamHandler: NSObjectProtocol {
  func onListen(withArguments: Any?, eventSink: @escaping FlutterEventSink) -> FlutterError?
  func onCancel(withArguments: Any?) -> FlutterError?
}
public protocol FlutterPluginRegistrar {
  func messenger() -> FlutterBinaryMessenger
  func addMethodCallDelegate(_: FlutterPlugin, channel: FlutterMethodChannel)
}
public protocol FlutterPlugin: NSObjectProtocol { static func register(with registrar: FlutterPluginRegistrar) }
