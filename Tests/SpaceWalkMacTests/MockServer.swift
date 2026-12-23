import CryptoKit
import Foundation
import Network

/// A provider on 127.0.0.1 that says exactly what a test tells it to. HTTP, server-sent events and WebSocket.
final class MockServer: @unchecked Sendable {
    struct Req: @unchecked Sendable { var path = "", headers: [String: String] = [:], body = Data(); var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] } }
    enum Reply { case events([String], gapMs: Double = 0, cut: Bool = false), status(Int, String, [String: String] = [:]), hang, json(String) }
    let listener: NWListener
    private let q = DispatchQueue(label: "mock")
    private let lock = NSLock()
    private var _requests: [Req] = [], _messages: [[String: Any]] = [], _open = 0
    var requests: [Req] { lock.lock(); defer { lock.unlock() }; return _requests }
    var messages: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return _messages }
    var openConnections: Int { lock.lock(); defer { lock.unlock() }; return _open }
    var reply: (Req, Int) -> Reply = { _, _ in .status(500, "") }
    /// For WebSockets: what to answer to each message.
    var onSocket: (([String: Any], @escaping ([String: Any]) -> Void, @escaping () -> Void) -> Void)?
    var port: UInt16 { listener.port!.rawValue }
    var base: String { "http://127.0.0.1:\(port)/v1" }

    init() throws {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
        let up = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { up.signal() } }
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            self.lock.withLock { self._open += 1 }
            var gone = false
            c.stateUpdateHandler = { s in switch s { case .cancelled, .failed: if !gone { gone = true; self.lock.withLock { self._open -= 1 } }; default: break } }
            c.start(queue: self.q)
            self.read(c, Data())
        }
        listener.start(queue: q)
        up.wait()
    }
    deinit { listener.cancel() }

    private func read(_ c: NWConnection, _ had: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] d, _, end, err in
            guard let self, err == nil else { c.cancel(); return }
            var buf = had; buf.append(d ?? Data())
            guard let split = buf.range(of: Data("\r\n\r\n".utf8)) else { end ? c.cancel() : self.read(c, buf); return }
            let head = String(decoding: buf[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            var r = Req(); r.path = head[0].split(separator: " ").dropFirst().first.map(String.init) ?? ""
            for h in head.dropFirst() { let p = h.split(separator: ":", maxSplits: 1); r.headers[p[0].lowercased()] = p.count > 1 ? p[1].trimmingCharacters(in: .whitespaces) : "" }
            r.body = Data(buf[split.upperBound...])
            if r.body.count < Int(r.headers["content-length"] ?? "0") ?? 0 { end ? c.cancel() : self.read(c, buf); return }
            if let k = r.headers["sec-websocket-key"] {
                let a = Data(Insecure.SHA1.hash(data: Data((k + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
                self.lock.withLock { self._requests.append(r) }
                if case .status(let code, let b, _) = self.reply(r, self.requests.count), code != 500 { self.raw(c, "HTTP/1.1 \(code) X\r\nContent-Length: \(b.utf8.count)\r\nConnection: close\r\n\r\n\(b)", close: true); return }
                self.raw(c, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(a)\r\n\r\n")
                self.frames(c, r.body)
                return
            }
            if r.path.hasSuffix("/models") { self.raw(c, "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}", close: true); return }
            let n = self.lock.withLock { self._requests.append(r); return self._requests.count }
            switch self.reply(r, n) {
            case .hang: break
            case .status(let code, let b, let h): self.raw(c, "HTTP/1.1 \(code) X\r\nContent-Length: \(b.utf8.count)\r\n\(h.map { "\($0): \($1)\r\n" }.joined())Connection: close\r\n\r\n\(b)", close: true)
            case .json(let b): self.raw(c, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(b.utf8.count)\r\nConnection: close\r\n\r\n\(b)", close: true)
            case .events(let e, let gap, let cut):
                self.raw(c, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\(cut ? "Content-Length: 999999\r\n" : "")Connection: close\r\n\r\n")
                for (i, x) in e.enumerated() { self.q.asyncAfter(deadline: .now() + gap * Double(i) / 1000) { self.raw(c, "data: \(x)\n\n", close: i == e.count - 1) } }
            }
        }
    }
    private func raw(_ c: NWConnection, _ s: String, close: Bool = false) { c.send(content: Data(s.utf8), contentContext: close ? .finalMessage : .defaultMessage, isComplete: true, completion: .contentProcessed { _ in if close { self.q.asyncAfter(deadline: .now() + 0.05) { c.cancel() } } }) }

    private func frames(_ c: NWConnection, _ had: Data) {
        var b = [UInt8](had)
        while b.count >= 2 {
            var n = Int(b[1] & 127), at = 2
            if n == 126 { guard b.count >= 4 else { break }; n = Int(b[2]) << 8 | Int(b[3]); at = 4 } else if n == 127 { guard b.count >= 10 else { break }; n = b[2..<10].reduce(0) { $0 << 8 | Int($1) }; at = 10 }
            let masked = b[1] & 128 != 0
            guard b.count >= at + (masked ? 4 : 0) + n else { break }
            let m = masked ? Array(b[at..<at + 4]) : [0, 0, 0, 0]; if masked { at += 4 }
            let body = Data((0..<n).map { b[at + $0] ^ m[$0 % 4] }), op = b[0] & 15
            b.removeFirst(at + n)
            if op == 8 { c.cancel(); return }
            guard op == 1, let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { continue }
            lock.withLock { _messages.append(o) }
            onSocket?(o, { [weak self] a in self?.frame(c, a) }, { c.cancel() })
        }
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] d, _, end, err in
            if err != nil || (end && d == nil) { c.cancel(); return }
            self?.frames(c, Data(b) + (d ?? Data()))
        }
    }
    private func frame(_ c: NWConnection, _ o: [String: Any]) {
        let d = try! JSONSerialization.data(withJSONObject: o)
        var f = Data([0x81])
        if d.count < 126 { f.append(UInt8(d.count)) } else { f.append(126); f.append(UInt8(d.count >> 8)); f.append(UInt8(d.count & 255)) }
        c.send(content: f + d, completion: .contentProcessed { _ in })
    }
}
