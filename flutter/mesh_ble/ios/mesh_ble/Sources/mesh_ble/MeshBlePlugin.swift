import Flutter
import UIKit
import UserNotifications

/// Connects Dart to `MeshCore`. Holds no state that outlives the screens.
public class MeshBlePlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
  public static func register(with registrar: FlutterPluginRegistrar) {
    let plugin = MeshBlePlugin()
    let methods = FlutterMethodChannel(name: "mesh_ble", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(plugin, channel: methods)
    FlutterEventChannel(name: "mesh_ble/events", binaryMessenger: registrar.messenger()).setStreamHandler(plugin)
  }

  public func onListen(withArguments _: Any?, eventSink sink: @escaping FlutterEventSink) -> FlutterError? {
    MeshCore.shared.listen { sink($0) }
    return nil
  }

  public func onCancel(withArguments _: Any?) -> FlutterError? {
    MeshCore.shared.listen(nil)
    return nil
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let core = MeshCore.shared
    switch call.method {
    case "askPermissions":
      // iOS asks for Bluetooth itself when the radio starts.
      UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
        DispatchQueue.main.async { result(true) }
      }
    case "isSetUp": result(core.isSetUp)
    case "start":
      core.start(name: call.arguments as? String ?? "") { problem in
        result(problem.map { FlutterError(code: $0, message: nil, details: nil) })
      }
    case "stop":
      core.stop()
      result(nil)
    case "command": core.command(call.arguments as? String ?? "") { result($0) }
    case "sendFile":
      guard let a = call.arguments as? [Any], a.count == 2, let json = a[0] as? String,
        let file = a[1] as? FlutterStandardTypedData
      else { return result(FlutterError(code: "BadArguments", message: nil, details: nil)) }
      core.sendFile(json, file.data) { result($0) }
    case "openFile":
      core.openFile((call.arguments as? NSNumber)?.int64Value ?? 0) {
        result($0.map { FlutterStandardTypedData(bytes: $0) })
      }
    case "deleteFile":
      core.deleteFile((call.arguments as? NSNumber)?.int64Value ?? 0)
      result(nil)
    case "biometrics": result(Biometric.state())
    case "saveBiometric", "biometricPin":
      let a = call.arguments as? [String] ?? []
      let answer = { (pin: String?, problem: String?) in
        DispatchQueue.main.async {
          result(problem.map { FlutterError(code: $0, message: nil, details: nil) } ?? pin)
        }
      }
      if call.method == "saveBiometric", a.count == 3 {
        Biometric.save(pin: a[2], title: a[0], cancel: a[1]) { answer(nil, $0) }
      } else if call.method == "biometricPin", a.count == 2 {
        Biometric.read(title: a[0], cancel: a[1], done: answer)
      } else {
        answer(nil, "BadArguments")
      }
    case "clearBiometric":
      Biometric.clear()
      result(nil)
    case "log": core.readLog { result($0) }
    default: result(FlutterMethodNotImplemented)
    }
  }
}
