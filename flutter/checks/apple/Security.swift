// See CoreBluetooth.swift.
import Foundation

public typealias CFTypeRef = AnyObject
public typealias CFDictionary = NSDictionary
public let kSecClass = "", kSecClassGenericPassword = "", kSecAttrService = "", kSecAttrAccount = ""
public let kSecReturnData = "", kSecValueData = "", kSecAttrAccessible = ""
public let kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly = ""
public let errSecSuccess: Int32 = 0, errSecItemNotFound: Int32 = -25300
public let kSecRandomDefault: OpaquePointer? = nil
public func SecItemCopyMatching(_: CFDictionary, _: UnsafeMutablePointer<CFTypeRef?>?) -> Int32 { fatalError() }
public func SecItemAdd(_: CFDictionary, _: UnsafeMutablePointer<CFTypeRef?>?) -> Int32 { fatalError() }
public func SecRandomCopyBytes(_: OpaquePointer?, _: Int, _: UnsafeMutableRawPointer) -> Int32 { fatalError() }

public let kSecUseAuthenticationContext = "", kSecAttrAccessControl = ""
public let kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly = ""
public let errSecInteractionNotAllowed: Int32 = -25308
public class SecAccessControl {}
public struct SecAccessControlCreateFlags: OptionSet {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let biometryCurrentSet = SecAccessControlCreateFlags(rawValue: 8)
}
public func SecAccessControlCreateWithFlags(
  _: AnyObject?, _: Any, _: SecAccessControlCreateFlags, _: UnsafeMutablePointer<AnyObject?>?
) -> SecAccessControl? { fatalError() }

@discardableResult public func SecItemDelete(_: CFDictionary) -> Int32 { fatalError() }
