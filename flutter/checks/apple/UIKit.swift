// See CoreBluetooth.swift.
@_exported import Foundation

open class UIResponder: NSObject {}
open class UIViewController: UIResponder {
  public var presentedViewController: UIViewController? { nil }
  public func present(_: UIViewController, animated: Bool) {}
}
open class UIWindow: UIResponder {
  public var isKeyWindow: Bool { false }
  public var rootViewController: UIViewController?
}
open class UIScene: UIResponder {}
open class UIWindowScene: UIScene { public var windows: [UIWindow] { [] } }
open class UIApplication: UIResponder {
  public static let shared = UIApplication()
  public var connectedScenes: Set<UIScene> { [] }
}
public struct UTType { public static let item = UTType() }
public protocol UIDocumentPickerDelegate: NSObjectProtocol {
  func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt: [URL])
  func documentPickerWasCancelled(_: UIDocumentPickerViewController)
}
open class UIDocumentPickerViewController: UIViewController {
  public weak var delegate: UIDocumentPickerDelegate?
  public init(forExporting: [URL], asCopy: Bool) {}
  public init(forOpeningContentTypes: [UTType], asCopy: Bool) {}
}
