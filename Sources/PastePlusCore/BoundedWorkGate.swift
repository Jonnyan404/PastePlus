import Foundation

/// A non-blocking admission gate for work items that retain large resources while queued.
public final class BoundedWorkGate: @unchecked Sendable {
    private let lock = NSLock()
    private let capacity: Int
    private var isOpen: Bool
    private var inFlight = 0

    public init(capacity: Int, initiallyOpen: Bool = false) {
        self.capacity = max(1, capacity)
        self.isOpen = initiallyOpen
    }

    public func open() {
        lock.lock()
        isOpen = true
        lock.unlock()
    }

    public func close() {
        lock.lock()
        isOpen = false
        lock.unlock()
    }

    public func tryAcquire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard isOpen, inFlight < capacity else { return false }
        inFlight += 1
        return true
    }

    public func release() {
        lock.lock()
        inFlight = max(0, inFlight - 1)
        lock.unlock()
    }

    public var inFlightCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return inFlight
    }
}
