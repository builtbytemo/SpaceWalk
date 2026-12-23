import Foundation
import SpaceWalkCore

/// A JSON WebSocket that reports failures in plain words and never logs a key.
public final class Socket: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    public var onMessage: (@Sendable ([String: Any]) -> Void)?
    public var onClose: (@Sendable (ProviderFailure) -> Void)?
    private var task: URLSessionWebSocketTask!
    private var session: URLSession!
    private let lock = NSLock()
    private var opening: CheckedContinuation<Void, Error>?
    private var over = false
    let host: String, secret: String

    public init(_ address: String, headers: [String: String], secret: String) throws {
        var c = URLComponents(string: address)
        let local = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(c?.host ?? "")
        switch c?.scheme {
        case "https", "wss": c?.scheme = "wss"
        case "http" where local, "ws" where local: c?.scheme = "ws"
        default: throw ProviderFailure.badRequest("only https, or http on this Mac")
        }
        guard let u = c?.url, let h = u.host else { throw ProviderFailure.badRequest("bad address") }
        host = h
        self.secret = secret
        super.init()
        var r = URLRequest(url: u)
        r.timeoutInterval = 10
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil; cfg.httpCookieStorage = nil
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        task = session.webSocketTask(with: r)
        task.maximumMessageSize = 16 << 20
    }
    public func open() async throws {
        try await withCheckedThrowingContinuation { k in
            guard lock.withLock({ if over { return false }; opening = k; return true }) else {
                k.resume(throwing: CancellationError()); return
            }
            task.resume()
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) { [weak self] in self?.settle(.failure(ProviderFailure.timeout)) }
        }
        listen()
    }
    private func settle(_ r: Result<Void, Error>) {
        lock.lock(); let k = opening; opening = nil; lock.unlock()
        k?.resume(with: r)
    }
    private func listen() {
        task.receive { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let m):
                let d: Data
                switch m { case .string(let s): d = Data(s.utf8); case .data(let x): d = x; @unknown default: d = Data() }
                if let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { self.onMessage?(o) }
                self.listen()
            case .failure: self.fail(.offline(self.host))
            }
        }
    }
    private func fail(_ f: ProviderFailure) {
        settle(.failure(f))
        lock.lock(); let was = over; over = true; lock.unlock()
        if !was { onClose?(f); session.invalidateAndCancel() }
    }
    public func send(_ o: [String: Any]) {
        guard !lock.withLock({ over }), let d = try? JSONSerialization.data(withJSONObject: o) else { return }
        task.send(.string(String(decoding: d, as: UTF8.self))) { [weak self] e in if e != nil, let self { self.fail(.offline(self.host)) } }
    }
    public var isOpen: Bool { !lock.withLock { over } }
    public func close() {
        lock.lock(); over = true; lock.unlock()
        settle(.failure(CancellationError()))
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
    public func urlSession(_ s: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol p: String?) { settle(.success(())) }
    public func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError e: Error?) {
        switch (t.response as? HTTPURLResponse)?.statusCode {
        case 401, 403: fail(.badKey(host))
        case 429: fail(.rateLimited(retryAfter: nil))
        case .some(let c) where c >= 400: fail(c >= 500 ? .overloaded : .badRequest("\(host) answered \(c)"))
        default: fail(.offline(host))
        }
    }
    public func urlSession(_ s: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith code: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        fail(code.rawValue == 1008 ? .badKey(host) : .offline(host))
    }
}
