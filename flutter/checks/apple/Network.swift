// See CoreBluetooth.swift.
import Dispatch

public struct NWPath {
  public enum Status { case satisfied, unsatisfied, requiresConnection }
  public var status: Status { fatalError() }
}
public final class NWPathMonitor {
  public init() {}
  public var pathUpdateHandler: (@Sendable (NWPath) -> Void)?
  public func start(queue: DispatchQueue) {}
}
