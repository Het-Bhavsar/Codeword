import Flutter
import UIKit
import UniformTypeIdentifiers
import UserNotifications

/// Connects Dart to `MeshCore`. Holds no state that outlives the screens.
public class MeshBlePlugin: NSObject, FlutterPlugin, FlutterStreamHandler, UIDocumentPickerDelegate {
  private static let backupBytes = 4 * 1024 * 1024

  /// Waiting for a place or a file, and whether it is to save to.
  private var picking: (done: FlutterResult, exports: Bool)?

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
    case "writeOut":
      guard let a = call.arguments as? [Any], a.count == 2, let json = a[0] as? String,
        let note = a[1] as? FlutterStandardTypedData
      else { return result(FlutterError(code: "BadArguments", message: nil, details: nil)) }
      DispatchQueue.global(qos: .userInitiated).async {
        let text = Node.writeOut(json, note.data)
        DispatchQueue.main.async { result(text) }
      }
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
    case "hasBackup": result(core.hasBackup)
    case "recover":
      guard let a = call.arguments as? [Any], a.count == 2, let words = a[0] as? String
      else { return result(FlutterError(code: "BadArguments", message: nil, details: nil)) }
      core.recover(words, (a[1] as? FlutterStandardTypedData)?.data) { problem in
        result(problem.map { FlutterError(code: $0, message: nil, details: nil) })
      }
    case "exportBackup":
      guard core.hasBackup else { return result(FlutterError(code: "NoBackup", message: nil, details: nil)) }
      pick(UIDocumentPickerViewController(forExporting: [core.backup], asCopy: true), exports: true, result)
    case "pickBackup":
      pick(UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true), exports: false, result)
    case "wakes": result(core.wakes)
    case "setWakes":
      core.wakes = call.arguments as? Bool ?? true
      result(nil)
    case "stayAwake":
      UIApplication.shared.isIdleTimerDisabled = call.arguments as? Bool ?? false
      result(nil)
    case "log": core.readLog { result($0) }
    default: result(FlutterMethodNotImplemented)
    }
  }

  // MARK: The recovery file

  private func pick(_ picker: UIDocumentPickerViewController, exports: Bool, _ result: @escaping FlutterResult) {
    let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
    var top = windows.first { $0.isKeyWindow }?.rootViewController
    while let next = top?.presentedViewController { top = next }
    guard let screen = top, picking == nil else {
      return result(FlutterError(code: "CannotAsk", message: nil, details: nil))
    }
    picking = (result, exports)
    picker.delegate = self
    screen.present(picker, animated: true)
  }

  public func documentPickerWasCancelled(_: UIDocumentPickerViewController) {
    guard let p = picking else { return }
    picking = nil
    p.done(p.exports ? false : nil)
  }

  public func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let p = picking else { return }
    picking = nil
    if p.exports { return p.done(true) }
    guard let url = urls.first,
      let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.backupBytes,
      let d = try? Data(contentsOf: url)
    else { return p.done(FlutterError(code: "StorageFailed", message: nil, details: nil)) }
    p.done(FlutterStandardTypedData(bytes: d))
  }
}
