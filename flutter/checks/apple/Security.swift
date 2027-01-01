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

@discardableResult public func SecItemDelete(_: CFDictionary) -> Int32 { fatalError() }
