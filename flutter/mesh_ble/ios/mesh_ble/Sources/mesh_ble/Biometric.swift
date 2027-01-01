import Foundation
import LocalAuthentication
import Security

/// Keeps the PIN in the Keychain so that only the face or finger enrolled now
/// opens it. Enrolling another one makes iOS drop it.
enum Biometric {
  static let item: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "mesh",
    kSecAttrAccount as String: "biometric",
  ]

  /// Nil if this phone has none set up, or it is not allowed for this app.
  static func state() -> [Any]? {
    let c = LAContext()
    guard c.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return nil }
    let name: String
    switch c.biometryType {
    case .faceID: name = "Face ID"
    case .touchID: name = "Touch ID"
    default: name = ""
    }
    // Looks without asking for a face.
    let quiet = LAContext()
    quiet.interactionNotAllowed = true
    let found = SecItemCopyMatching(
      item.merging([kSecUseAuthenticationContext as String: quiet, kSecReturnData as String: true]) { $1 }
        as CFDictionary, nil)
    return [name, found == errSecSuccess || found == errSecInteractionNotAllowed]
  }

  static func clear() { SecItemDelete(item as CFDictionary) }

  /// `done` gets what went wrong, or nil. Called on any thread.
  static func save(pin: String, title: String, cancel: String, done: @escaping (String?) -> Void) {
    clear()
    let c = LAContext()
    c.localizedCancelTitle = cancel
    c.localizedFallbackTitle = ""
    c.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: title) { ok, _ in
      guard ok else { return done("Cancelled") }
      guard
        let access = SecAccessControlCreateWithFlags(
          nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, nil)
      else { return done("Failed") }
      let new = item.merging([
        kSecValueData as String: Data(pin.utf8),
        kSecAttrAccessControl as String: access,
      ]) { $1 }
      done(SecItemAdd(new as CFDictionary, nil) == errSecSuccess ? nil : "Failed")
    }
  }

  /// `done` gets the PIN, or nil and what went wrong. Called on any thread.
  static func read(title: String, cancel: String, done: @escaping (String?, String?) -> Void) {
    let c = LAContext()
    c.localizedReason = title
    c.localizedCancelTitle = cancel
    c.localizedFallbackTitle = ""
    // The call waits for the person, so it must not hold up the screens.
    DispatchQueue.global(qos: .userInitiated).async {
      var found: CFTypeRef?
      let status = SecItemCopyMatching(
        item.merging([kSecUseAuthenticationContext as String: c, kSecReturnData as String: true]) { $1 }
          as CFDictionary, &found)
      if status == errSecSuccess, let d = found as? Data, let pin = String(data: d, encoding: .utf8) {
        return done(pin, nil)
      }
      done(nil, status == errSecItemNotFound ? "Changed" : "Cancelled")
    }
  }
}
