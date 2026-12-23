import Foundation

public enum Clock {
    /// Monotonic milliseconds since boot, shared by every process on this Mac (the lab app stamps with the same clock).
    public static func ms() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
}

/// The one door between plans and the Mac. Every synthetic event and every
/// Accessibility action passes through here with the token it was planned under.
///
/// Stop, freeze and corrections flip state under a short lock on whatever
/// thread noticed them (the event tap, the speech callback, a click), so they
/// work with the main thread busy or the network hung.
public final class DispatchGate: @unchecked Sendable {
    public struct Token: Equatable, Sendable {
        public let epoch: Int      // new after every stop or resume
        public let revision: Int   // new after every correction
    }
    public enum Closed: Error, Equatable { case stopped, frozen, stale }
    public struct Entry: Sendable { public let at: Double; public let token: Token; public let what: String }

    private let lock = NSLock()
    private var epoch = 0
    private var revision = 0
    private var stopped = false
    private var frozen = false
    private var log: [Entry] = []
    private var closures: [(at: Double, epoch: Int)] = []
    /// Runs right after the gate closes, on the closing thread: lets go of held keys and buttons.
    public var onClose: (() -> Void)?

    public init() {}

    public var token: Token { lock.withLock { Token(epoch: epoch, revision: revision) } }
    public var isOpen: Bool { lock.withLock { !stopped && !frozen } }
    public var isFrozen: Bool { lock.withLock { frozen } }
    public var entries: [Entry] { lock.withLock { log } }

    /// Post one quick event while holding the lock: once `stop` or `freeze` returns, nothing more can be posted.
    public func post<T>(_ t: Token, _ what: String, _ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        try check(t)
        record(t, what)
        return try body()
    }

    /// Admit one call that may block (an Accessibility action). Refused after a stop; one already admitted is a single step in flight.
    public func admit(_ t: Token, _ what: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try check(t)
        record(t, what)
    }
    public func valid(_ t: Token) -> Bool { lock.withLock { (try? check(t)) != nil } }

    private func check(_ t: Token) throws {
        if stopped { throw Closed.stopped }
        if frozen { throw Closed.frozen }
        if t.epoch != epoch || t.revision != revision { throw Closed.stale }
    }
    private func record(_ t: Token, _ what: String) {
        log.append(Entry(at: Clock.ms(), token: t, what: what))
        if log.count > 5000 { log.removeFirst(1000) }
    }

    @discardableResult public func stop() -> Double { close { stopped = true } }
    @discardableResult public func freeze() -> Double { close { frozen = true } }
    private func close(_ change: () -> Void) -> Double {
        lock.lock()
        change()
        epoch += 1
        let at = Clock.ms()
        closures.append((at, epoch))
        lock.unlock()
        onClose?()
        return at
    }
    /// Only an explicit resume or a new request reopens. Work planned before stays stale.
    public func open() {
        lock.withLock { stopped = false; frozen = false; epoch += 1 }
    }
    /// The user changed their mind: work planned for the old wording is stale.
    public func revise() { lock.withLock { revision += 1 } }

    /// When it first shut after `t`. Later closings only tidy up.
    public func closed(after t: Double) -> Double? { lock.withLock { closures.first { $0.at >= t }?.at } }

    /// Dispatches that carry a token older than a closure that happened before them. Must be empty.
    public var staleDispatches: [Entry] {
        lock.withLock { log.filter { e in closures.contains { $0.at < e.at && e.token.epoch < $0.epoch } } }
    }
}

extension NSLock {
    @discardableResult func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock(); defer { unlock() }
        return try body()
    }
}
