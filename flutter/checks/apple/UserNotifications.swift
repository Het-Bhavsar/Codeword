// See CoreBluetooth.swift.
import Foundation

public struct UNAuthorizationOptions: OptionSet {
  public let rawValue: UInt
  public init(rawValue: UInt) { self.rawValue = rawValue }
  public static let sound = Self(rawValue: 2), alert = Self(rawValue: 4)
}
open class UNNotificationSound: NSObject { public class var `default`: UNNotificationSound { fatalError() } }
open class UNNotificationContent: NSObject {}
open class UNMutableNotificationContent: UNNotificationContent {
  public override init() {}
  public var title = ""
  public var sound: UNNotificationSound?
}
open class UNNotificationTrigger: NSObject {}
open class UNNotificationRequest: NSObject {
  public init(identifier: String, content: UNNotificationContent, trigger: UNNotificationTrigger?) {}
}
open class UNUserNotificationCenter: NSObject {
  public class func current() -> UNUserNotificationCenter { fatalError() }
  public func requestAuthorization(options: UNAuthorizationOptions, completionHandler: @escaping (Bool, Error?) -> Void) {}
  public func removeAllDeliveredNotifications() {}
  public func add(_: UNNotificationRequest, withCompletionHandler: ((Error?) -> Void)? = nil) {}
}
