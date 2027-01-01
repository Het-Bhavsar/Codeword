// See CoreBluetooth.swift.
import Foundation

public enum LAPolicy { case deviceOwnerAuthenticationWithBiometrics }
public enum LABiometryType { case none, touchID, faceID, opticID }
public class LAContext: NSObject {
  public var biometryType: LABiometryType { fatalError() }
  public var interactionNotAllowed = false
  public var localizedReason = ""
  public var localizedCancelTitle: String?
  public var localizedFallbackTitle: String?
  public func canEvaluatePolicy(_: LAPolicy, error: UnsafeMutablePointer<NSError?>?) -> Bool { fatalError() }
  public func evaluatePolicy(_: LAPolicy, localizedReason: String, reply: @escaping (Bool, Error?) -> Void) {}
}
